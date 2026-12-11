// Speed and Pitch (SpeedPitchMenu.x draws them), both done on Spotify's audio, under either look, and the
// record of Spotify's outputs that every processor of its sound follows (SpeedPitch.h).
//
// Spotify's player takes a speed only for podcasts: for songs its restrictions refuse it (device test,
// 2026-09-18: the slider read "Unavailable here"), its own music speed being a per track setting kept on
// playlist items. So speed, like pitch, is done to the sound, by SGTimePitch between Spotify's mixer and
// its speaker unit.
//
// Spotify's audio (AudioUnitDriver2 in the binary) is a chain of units it wires with MakeConnection:
// converter (fed by its decoder through a render callback), EQ, mixer, RemoteIO. Its import of
// AudioUnitSetProperty is rebound (Core/SGRebind.h), and the call connecting a mixer to a RemoteIO unit's
// input is answered by a render callback of this file's instead, which pulls the mixer itself. At normal
// speed and pitch the callback passes the mixer's sound straight through. Otherwise it renders the time and
// pitch unit, which pulls the mixer for rate times the frames it hands back, so Spotify's decoder is drained
// that much faster: the song plays faster or slower, at its own pitch unless Pitch moves it. Switching the
// unit in or out skips or repeats its 93 ms, so it stays in for a moment after both return to normal, and a
// finger dragging across normal does not switch it back and forth.
//
// Spotify keeps a chain per sample rate: a local file at another rate gets a second one, and both can be
// alive and running at once. So every RemoteIO unit has its own record (Output): the mixer and bus feeding
// it, that mixer's largest slice, a sample time of its own, and its two formats. Each unit's callback pulls
// only its own mixer; one pulling another's would drain it twice as fast, and the song would speed up. The
// processors (this file's unit, Sing's stage, the audio effects, Music Haptics) are on one output only, the
// music's: the one Spotify started or connected last, since a new chain is started for the song about to
// play. A unit Spotify never connected (one it feeds with a callback of its own, such as voice search) gets
// them only when no connected one runs. And an output that has had no sound for a second gives them up to
// a connected one that has: a chain left running and fed again without a new start (going back to a
// streamed song after a local file, or the end of a crossfade) is still found. AudioOutputUnitStop and
// AudioComponentInstanceDispose are rebound too: a stopped unit gives the processors up, and a disposed one
// is forgotten, after its render in progress is over, so nothing ever pulls a disposed mixer.
//
// The callback stands in for Spotify's connection only when it can: Spotify's side of the unit float, a
// buffer per channel, 32-bit, one or two channels, and the mixer's output the same rate, layout and
// channels. Otherwise Spotify's own connection is put back and its sound passes untouched (a mixer at
// another rate than the unit would play fast or slow through the callback, where Spotify's own connection
// refuses it). This is checked when Spotify connects, starts and changes a format, and the callback takes
// over again once the formats agree.
//
// Spotify's clock keeps running at its own speed between the player's reports: -[SPTPlayerState position]
// is positionAsOfTimestamp minus timeIntervalSinceNow times [self playbackSpeed] (disassembly,
// 0x1057735ec), so playbackSpeed is hooked to include this speed. From the moment the speed leaves 1x,
// -position counts its own clock: Spotify's position then, plus the song the mixer has handed over since
// (sg_clock). A seek, skip, stop, new track or stall (SGSpeedObserver) hands the clock back to Spotify's, and
// away from 1x takes Spotify's next report as the new start.
//
// When the music's output was never connected, pitch falls back to the way it first shipped: a render notify
// on the RemoteIO unit runs each finished buffer through a unit working in place; speed is then unavailable.
// Those buffers are in the unit's output format, the hardware's, not the one Spotify hands the unit
// (harness/audio-effects/sim), so the fallback's unit is made for that one.
//
// SpeedPitchSongs restores explicit choices through the admitted setters below.
//
// The music's render notify also scales each finished buffer by the gain SGPlayerSetGain asks for (the sleep
// timer's fade), in the chain or not.
//
// Threading: the render callbacks and the notify run on each unit's render thread and touch only atomics,
// their own output's record and the units. Spotify connects, starts, stops and disposes on its audio thread;
// the record changes under sg_outputsLock, there and on sg_outputsQueue (format changes, the silence check).
// A change waits for a render in progress to end; a render never waits. Everything else is main thread.
#import <AudioToolbox/AudioToolbox.h>
#import <mach/mach_time.h>
#import <os/lock.h>
#import <pthread.h>
#import <stdatomic.h>
#import "Core/SGCore.h"
#import "Core/SGAudioInline.h"
#import "Headers/SPTPlayer.h"
#import "PlayerState.h"
#import "SpeedPitch.h"
#import "SpeedPitchSongs.h"
#import "SGMixerLimit.h"
#import "SGTimePitch.h"
#import "SGRenderGate.h"
#import "SGOutputControl.h"
#import "SGPCMRead.h"
#import "Shared/Lossless/SGAnchor.h"
#import "Shared/AudioEffects/AudioEffects.h"

#if TARGET_OS_SIMULATOR
// Audio-only hosts do not link PlayerState's Connect observer.
#import <dlfcn.h>
#define SGClockPublication(symbol) ((__typeof__(&symbol))dlsym(RTLD_DEFAULT, #symbol))
#else
#define SGClockPublication(symbol) (&symbol)
#endif

// The unit stays in this long after speed and pitch both came back to normal.
static const double kOffAfter = 1.5;
// An output silent this long gives the processors up to a connected one that is not; one started or connected
// this recently counts as having sound.
static const double kSilentFor = 1;
// How often the outputs are checked for that while two or more run.
static const double kCheckEvery = 0.5;

enum { kMaxOutputs = 8, kMaxWatchers = 5 }; // Effects, Haptics, Sing, sleep timer and Fluid

#pragma mark - shared between the threads

typedef struct { float speed, pitch; BOOL follows; } PitchTuple;
static PitchTuple sg_accepted = {1, 0, YES};
NSNotificationName const SGPlayerSpeedDidChangeNotification = @"spotifyglass.player.speedChanged";
static atomic_uint sg_speedBits;             // realized rate for the playback clock
static atomic_uint sg_semitoneBits;          // accepted slider value, including manual deferral

typedef struct {
    atomic_uint_fast64_t rateBits;
    atomic_uint flags, channels, bytes;
    atomic_bool known;
} Format;

// The low word is the notification generation. The high word freezes the first unverified native frame (+1).
typedef unsigned __int128 FormatIngress;
_Static_assert(__atomic_always_lock_free(sizeof(FormatIngress), 0), "format ingress must be lock-free");
typedef struct {
    uint64_t generation, startFrame;
    double rate;
} NativeInterval;

typedef struct { uint64_t order, at; } OutputEvent;

typedef struct SGRunCall {
    bool isStart;
    struct SGRunCall *next;
    OutputEvent priorEvent;
    uint64_t markedOrder;
} SGRunCall;

// A RemoteIO unit of Spotify's. A slot whose unit is NULL is free; slots are used again, never freed, since a
// render thread may hold one.
typedef struct {
    _Atomic(AudioUnit) unit;
    // What Spotify connected to it, NULL when nothing is; `taken` while this file's callback stands in for that
    // connection, pulling it in chunks no larger than its own largest slice.
    _Atomic(AudioUnit) source;
    UInt32 sourceBus;
    atomic_bool taken;
    atomic_uint chunk;
    #if SG_DRIVER
    SGAnchorRing anchor;
    #endif
    Float64 sourceTime;                      // its render thread only
    // Spotify's side (input scope, element 0), which the callback fills, and the hardware's (output scope),
    // which render notifies get.
    Format client, hardware;
    _Atomic(FormatIngress) formatIngress;
    atomic_uint_fast64_t formatVerified, nativeFrames;
    uint64_t nativeBase;                    // under sg_clockLock
    double nativeRate;
    NSMutableData *nativeIntervals;
    uint64_t recordedFormats, discardedGeneration;
    atomic_bool running, busy;
    SGOutputPublication outputPublication;
    SGOutputSettings outputSettings;         // last complete snapshot, render-owned
    SGOutputEnvelope outputEnvelope;         // render-owned, never shared between units
    float sleepGain;                        // render-owned slew toward the global sleep level
    float balanceLeft, balanceRight;        // gains last heard from this unit
    float bufferBalance;                    // target when this buffer began, even across handoff
    atomic_bool sleepStarting;              // next render starts at the global level, not a saved level
    BOOL musicBuffer;                       // ownership at this buffer's pre-render
    BOOL filledMusic;
    BOOL controlledMusic;                   // previous buffer's output-control ownership
    uint64_t settledControlGen;             // render-owned: last settled sg_controlGen for settledMusic
    BOOL settledMusic;
    atomic_uint_fast64_t loudAt;             // host time of its last rendered buffer with sound
    // Under sg_outputsLock: when Spotify last started or connected it, as an order and as a host time,
    // and whether its notify and listener are on.
    OutputEvent event;
    bool baseRunning;
    SGRunCall *pending;
    atomic_uint_fast64_t unitGeneration;
    BOOL listened, runningListened, runningCheckDeferred, notified, notifyAttempted, needsConnection;
} Output;

static Output sg_outputs[kMaxOutputs];
static atomic_bool multipleRunningOutputs;
static _Atomic(Output *) sg_music;           // the output carrying the processors
static SGRenderGate sg_processing;
static pthread_mutex_t sg_processingChanges = PTHREAD_MUTEX_INITIALIZER;
static pthread_mutex_t sg_outputsLock = PTHREAD_RECURSIVE_MUTEX_INITIALIZER;
static dispatch_queue_t sg_outputsQueue;
static SGPlayerOutputWatcher sg_watchers[kMaxWatchers];
static BOOL sg_reachable;                    // Spotify's AudioOutputUnitStart could be rebound or hooked
static BOOL sg_observesDisposal;
static _Atomic(SGPlayerOutputEffects) sg_outputEffects;
static _Atomic(SGPlayerOutputProcessor) sg_outputReader;
static uint64_t sg_muteGeneration;
static _Atomic uint64_t sg_muteUntilNS;
static _Atomic(void *) sg_muteSignal;

enum {
    kWorkFeedPitch      = 1u << 0,
    kWorkPostPitch      = 1u << 1,
    kWorkStage          = 1u << 2,
    kWorkSourceSelector = 1u << 3,
    kWorkSourceObserve  = 1u << 4,
    kWorkClock          = 1u << 5,
    kWorkEffects        = 1u << 6,
    kWorkReader         = 1u << 7,
    kWorkHoldMute       = 1u << 8,
    kWorkDJMute         = 1u << 9,
    kWorkMetering       = 1u << 10,
};
enum {
    kWorkFeedGateMask = kWorkFeedPitch | kWorkStage | kWorkSourceSelector,
    kWorkFeedMask     = kWorkFeedGateMask | kWorkSourceObserve | kWorkClock,
    kWorkPostGateMask = kWorkPostPitch | kWorkEffects | kWorkReader,
    kWorkPostMask     = kWorkPostGateMask | kWorkClock | kWorkHoldMute | kWorkDJMute | kWorkMetering,
};
static atomic_uint sg_workMask;
static atomic_uint_fast64_t sg_controlGen = 1;
static os_unfair_lock sg_stageLock = OS_UNFAIR_LOCK_INIT;
static os_unfair_lock sg_outputProcLock = OS_UNFAIR_LOCK_INIT;
static os_unfair_lock sg_muteLock = OS_UNFAIR_LOCK_INIT;
static os_unfair_lock sg_sourceLock = OS_UNFAIR_LOCK_INIT;

static inline void setWorkBit(unsigned bit, BOOL on) {
    if (on) atomic_fetch_or_explicit(&sg_workMask, bit, memory_order_release);
    else atomic_fetch_and_explicit(&sg_workMask, ~bit, memory_order_release);
}

static inline void bumpControlGen(void) {
    atomic_fetch_add_explicit(&sg_controlGen, 1, memory_order_release);
}

static void ensureMuteSignal(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dispatch_queue_t q = dispatch_queue_create("spotifyglass.player.muteExpired",
            dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));
        dispatch_source_t source = dispatch_source_create(DISPATCH_SOURCE_TYPE_DATA_OR, 0, 0, q);
        dispatch_source_set_event_handler(source, ^{
            os_unfair_lock_lock(&sg_muteLock);
            if (atomic_load_explicit(&sg_muteUntilNS, memory_order_acquire) == 0)
                atomic_fetch_and_explicit(&sg_workMask, ~kWorkDJMute, memory_order_release);
            os_unfair_lock_unlock(&sg_muteLock);
        });
        dispatch_resume(source);
        // Retained for process lifetime so render threads read a raw pointer without ARC retain/release.
        atomic_store_explicit(&sg_muteSignal, (__bridge_retained void *)source, memory_order_release);
    });
}

static void signalMuteExpired(void) {
    void *signal = atomic_load_explicit(&sg_muteSignal, memory_order_acquire);
    if (signal) dispatch_source_merge_data((__bridge dispatch_source_t)signal, 1);
}

uint64_t SGPlayerArmDJMute(NSTimeInterval seconds) {
    ensureMuteSignal();
    os_unfair_lock_lock(&sg_muteLock);
    uint64_t until = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + (uint64_t)(seconds * NSEC_PER_SEC);
    if (!until && seconds > 0) until = 1;
    atomic_store_explicit(&sg_muteUntilNS, until, memory_order_release);
    atomic_fetch_or_explicit(&sg_workMask, kWorkDJMute, memory_order_release);
    uint64_t gen = ++sg_muteGeneration;
    os_unfair_lock_unlock(&sg_muteLock);
    return gen;
}

void SGPlayerEndDJMute(uint64_t token) {
    os_unfair_lock_lock(&sg_muteLock);
    if (token == sg_muteGeneration) {
        atomic_store_explicit(&sg_muteUntilNS, 0, memory_order_release);
        atomic_fetch_and_explicit(&sg_workMask, ~kWorkDJMute, memory_order_release);
    }
    os_unfair_lock_unlock(&sg_muteLock);
}
// Under sg_outputsLock. Coefficients are made off render for each hardware rate.
static double sg_outputGain = 1, sg_outputThreshold = INFINITY, sg_outputReleaseMS = 100;
// The timer publishes the process-wide fade level through SGPlayerSetGain.
// Outputs only read it; no output can overwrite it during a start or handoff.
static atomic_uint sg_sleepLevelBits;
static atomic_bool sg_holdMuted;
static _Atomic float sg_balanceTarget;      // signed fraction; NaN is instantaneous master bypass

typedef struct {
    Output *output;
    AudioUnit device, source;
    double rate;
    UInt32 channels, bytes, flags, bus;
    BOOL pull;
} PitchRoute;
static SGRenderGate sg_dspGate;
static SGTimePitch *sg_dspUnit;
static enum { Bypassed, Active, NeutralGrace } sg_realized;
static PitchRoute sg_bound;
static PitchTuple sg_verified;
static BOOL sg_verifiedVarispeed;
static uint64_t sg_revision;
enum { kSourceInterestSelector = 1, kSourceInterestObserver = 2 };
static _Atomic(SGPlayerStage) sg_stage;
static _Atomic(SGPlayerSourceSelector) sg_sourceSelector;
static _Atomic(SGPlayerSourceInvalidated) sg_sourceObserver;
static _Atomic(void *) sg_sourceSignal;
static atomic_uint sg_sourceInterests;
static atomic_uint_fast64_t sg_sourceEpoch = 1;
// Packed (lifetime << 5) | (sawSilence << 4) | (interested << 3) | (firstSounding << 2) | SGPlayerSourceState; lifetime starts at 1.
enum {
    kSourceClassStateMask    = 3ULL,
    kSourceClassFirstSound   = 1ULL << 2,
    kSourceClassInterested   = 1ULL << 3,
    kSourceClassSawSilence   = 1ULL << 4,
    kSourceClassTokenShift   = 4,
    kSourceClassLifeShift    = 5,
};
static atomic_uint_fast64_t sg_sourceClass = (1ULL << kSourceClassLifeShift) | SGPlayerSourceStateUnknown;
static BOOL sg_selectorActive;
static BOOL sg_observerActive;

static void ensureSourceSignal(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dispatch_queue_t q = dispatch_queue_create("spotifyglass.player.sourceInvalidated",
            dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));
        dispatch_source_t source = dispatch_source_create(DISPATCH_SOURCE_TYPE_DATA_OR, 0, 0, q);
        dispatch_source_set_event_handler(source, ^{
            SGPlayerSourceInvalidated observer = atomic_load(&sg_sourceObserver);
            if (observer) observer();
        });
        dispatch_resume(source);
        // Retained for process lifetime so render threads read a raw pointer without ARC retain/release.
        atomic_store_explicit(&sg_sourceSignal, (__bridge_retained void *)source, memory_order_release);
    });
}

static void signalSourceObserver(void) {
    if (!atomic_load_explicit(&sg_sourceObserver, memory_order_seq_cst)) return;
    void *signal = atomic_load_explicit(&sg_sourceSignal, memory_order_acquire);
    if (signal) dispatch_source_merge_data((__bridge dispatch_source_t)signal, 1);
}

static void notifySourceInvalidated(void) {
    atomic_fetch_add_explicit(&sg_sourceEpoch, 1, memory_order_seq_cst);
    signalSourceObserver();
}

static void setSourceClassInterested(BOOL on) {
    uint64_t cur = atomic_load_explicit(&sg_sourceClass, memory_order_acquire), next;
    do {
        uint64_t life = cur >> kSourceClassLifeShift;
        if (on) {
            if (cur & kSourceClassInterested) return;
            next = (life << kSourceClassLifeShift) | kSourceClassInterested | (uint64_t)SGPlayerSourceStateUnknown;
        } else {
            if (!(cur & kSourceClassInterested)) return;
            next = ((life + 1) << kSourceClassLifeShift) | (uint64_t)SGPlayerSourceStateUnknown;
        }
    } while (!atomic_compare_exchange_weak_explicit(&sg_sourceClass, &cur, next,
                                                    memory_order_seq_cst, memory_order_acquire));
}

static void resetSourceClassificationIfInterested(void) {
    uint64_t cur = atomic_load_explicit(&sg_sourceClass, memory_order_acquire);
    while (cur & kSourceClassInterested) {
        uint64_t life = (cur >> kSourceClassLifeShift) + 1;
        uint64_t next = (life << kSourceClassLifeShift) | kSourceClassInterested | (uint64_t)SGPlayerSourceStateUnknown;
        if (atomic_compare_exchange_weak_explicit(&sg_sourceClass, &cur, next,
                                                  memory_order_seq_cst, memory_order_acquire))
            break;
    }
}

static void syncSourceDemandLocked(void) {
    BOOL hasSelector = sg_selectorActive && atomic_load_explicit(&sg_sourceSelector, memory_order_relaxed) != NULL;
    BOOL hasObserver = sg_observerActive && atomic_load_explicit(&sg_sourceObserver, memory_order_relaxed) != NULL;
    unsigned interests = (hasSelector ? kSourceInterestSelector : 0) | (hasObserver ? kSourceInterestObserver : 0);
    unsigned prev = atomic_exchange_explicit(&sg_sourceInterests, interests, memory_order_seq_cst);
    if (prev == 0 && interests != 0) setSourceClassInterested(YES);
    // Keep kWorkSourceObserve set whenever kWorkSourceSelector is set.
    if (interests) atomic_fetch_or_explicit(&sg_workMask, kWorkSourceObserve, memory_order_seq_cst);
    if (hasSelector) atomic_fetch_or_explicit(&sg_workMask, kWorkSourceSelector, memory_order_seq_cst);
    else atomic_fetch_and_explicit(&sg_workMask, ~kWorkSourceSelector, memory_order_seq_cst);
    if (!interests) atomic_fetch_and_explicit(&sg_workMask, ~kWorkSourceObserve, memory_order_seq_cst);
    if (prev != 0 && interests == 0) setSourceClassInterested(NO);
}

uint64_t SGPlayerSourceEpoch(void) { return atomic_load(&sg_sourceEpoch); }
SGPlayerSourceState SGPlayerSourceStatus(uint64_t *lifetime) {
    uint64_t cur = atomic_load_explicit(&sg_sourceClass, memory_order_acquire);
    if (lifetime) *lifetime = cur >> kSourceClassTokenShift;
    return (SGPlayerSourceState)(cur & kSourceClassStateMask);
}
uint64_t SGPlayerConsumeFirstSounding(void) {
    uint64_t cur = atomic_load_explicit(&sg_sourceClass, memory_order_acquire);
    while ((cur & kSourceClassFirstSound) && !(cur & kSourceClassSawSilence)) {
        uint64_t next = cur & ~kSourceClassFirstSound;
        if (atomic_compare_exchange_weak_explicit(&sg_sourceClass, &cur, next,
                                                  memory_order_seq_cst, memory_order_acquire))
            return cur >> kSourceClassTokenShift;
    }
    return 0;
}
BOOL SGPlayerSourceSilent(void) { return SGPlayerSourceStatus(NULL) == SGPlayerSourceStateSilent; }
void SGPlayerInvalidateSource(void) { notifySourceInvalidated(); }
void SGPlayerSetSourceSelector(SGPlayerSourceSelector selector) {
    SGPlayerInvalidateSource();
    os_unfair_lock_lock(&sg_sourceLock);
    atomic_store_explicit(&sg_sourceSelector, selector, memory_order_release);
    sg_selectorActive = selector != NULL;
    syncSourceDemandLocked();
    os_unfair_lock_unlock(&sg_sourceLock);
}
void SGPlayerSetSourceSelectorActive(BOOL active) {
    os_unfair_lock_lock(&sg_sourceLock);
    sg_selectorActive = active && atomic_load_explicit(&sg_sourceSelector, memory_order_relaxed) != NULL;
    syncSourceDemandLocked();
    os_unfair_lock_unlock(&sg_sourceLock);
}
void SGPlayerSetSourceInvalidatedObserver(SGPlayerSourceInvalidated observer) {
    if (observer) ensureSourceSignal();
    os_unfair_lock_lock(&sg_sourceLock);
    if (observer) {
        atomic_store_explicit(&sg_sourceObserver, observer, memory_order_seq_cst);
        sg_observerActive = YES;
        syncSourceDemandLocked();
    } else {
        sg_observerActive = NO;
        syncSourceDemandLocked();
        atomic_store_explicit(&sg_sourceObserver, NULL, memory_order_seq_cst);
    }
    os_unfair_lock_unlock(&sg_sourceLock);
}

static double sg_secondsPerTick;
static OSStatus (*sg_setProperty)(AudioUnit, AudioUnitPropertyID, AudioUnitScope, AudioUnitElement, const void *, UInt32);

static Output *music(void) {
    return atomic_load(&sg_music);
}

BOOL SGPlayerBeginProcessing(AudioUnit unit) {
    Output *output = music();
    if (!output || atomic_load(&output->unit) != unit) return NO;
    if (!SGRenderGateEnter(&sg_processing)) return NO;
    output = music();
    if (output && atomic_load(&output->unit) == unit) return YES;
    SGRenderGateLeave(&sg_processing);
    return NO;
}

void SGPlayerEndProcessing(void) {
    SGRenderGateLeave(&sg_processing);
}

void SGPlayerSetOutputEffects(SGPlayerOutputEffects effects) {
    os_unfair_lock_lock(&sg_outputProcLock);
    if (effects) {
        atomic_store_explicit(&sg_outputEffects, effects, memory_order_release);
        setWorkBit(kWorkEffects, YES);
    } else {
        setWorkBit(kWorkEffects, NO);
        atomic_store_explicit(&sg_outputEffects, NULL, memory_order_release);
    }
    os_unfair_lock_unlock(&sg_outputProcLock);
}

void SGPlayerSetOutputReader(SGPlayerOutputProcessor reader) {
    os_unfair_lock_lock(&sg_outputProcLock);
    if (reader) {
        atomic_store_explicit(&sg_outputReader, reader, memory_order_release);
        setWorkBit(kWorkReader, YES);
    } else {
        setWorkBit(kWorkReader, NO);
        atomic_store_explicit(&sg_outputReader, NULL, memory_order_release);
    }
    os_unfair_lock_unlock(&sg_outputProcLock);
}

void SGPlayerSetOutputProcessing(SGPlayerOutputEffects effects, SGPlayerOutputProcessor reader) {
    SGPlayerSetOutputEffects(effects);
    SGPlayerSetOutputReader(reader);
}

// Control side only. There is no deadline: a returned barrier proves that the
// last reader, including a post-render notify, has actually left.
static void closeProcessing(void) {
    pthread_mutex_lock(&sg_processingChanges);
    SGRenderGateClose(&sg_processing);
    while (!SGRenderGateIdle(&sg_processing)) usleep(100);
}

static void openProcessing(void) {
    SGRenderGateOpen(&sg_processing);
    pthread_mutex_unlock(&sg_processingChanges);
}

// Song time from the selected mixer's pulls, or from sounding hardware frames on a native 1× route.
static _Atomic uint64_t sg_playedMicros;
static os_unfair_lock sg_clockLock = OS_UNFAIR_LOCK_INIT;

static uint64_t verifiedNativeEnd(FormatIngress ingress, uint64_t frames) {
    uint64_t boundary = ingress >> 64;
    return boundary ? boundary - 1 : frames;
}

static BOOL readScope(AudioUnit unit, AudioUnitScope scope, AudioStreamBasicDescription *format);

static void invalidateFormat(Output *output, AudioUnit notifyingUnit, double rate) {
    FormatIngress old = atomic_load(&output->formatIngress), next;
    NativeInterval event;
    do {
        event.startFrame = atomic_load(&output->nativeFrames);
        event.generation = (uint64_t)old + 1;
        uint64_t boundary = (old >> 64) ?: event.startFrame + 1;
        next = ((FormatIngress)boundary << 64) | event.generation;
    } while (!atomic_compare_exchange_weak(&output->formatIngress, &old, next));
    if (notifyingUnit) {
        AudioStreamBasicDescription hardware;
        readScope(notifyingUnit, kAudioUnitScope_Output, &hardware);
        rate = (uint64_t)atomic_load(&output->formatIngress) == event.generation ? hardware.mSampleRate : 0;
    }
    event.rate = rate;
    os_unfair_lock_lock(&sg_clockLock);
    ++output->recordedFormats;
    if (event.generation > output->discardedGeneration && (!notifyingUnit || notifyingUnit == atomic_load(&output->unit))) {
        if (!output->nativeIntervals) output->nativeIntervals = [NSMutableData data];
        NSMutableData *intervals = output->nativeIntervals;
        const NativeInterval *list = intervals.bytes;
        NSUInteger count = intervals.length / sizeof event, i = count;
        // Listener reads can complete out of order. Only the last change at a frame has a duration.
        while (i && list[i-1].generation > event.generation) --i;
        if (i == count || list[i].startFrame != event.startFrame) {
            BOOL replace = i && list[i-1].startFrame == event.startFrame;
            [intervals replaceBytesInRange:NSMakeRange((i - replace) * sizeof event, replace ? sizeof event : 0)
                                 withBytes:&event length:sizeof event];
        }
    }
    os_unfair_lock_unlock(&sg_clockLock);
}

static double verifiedNativeSeconds(Output *output, uint64_t end) {
    return output->nativeRate > 0 && end > output->nativeBase ? (end - output->nativeBase) / output->nativeRate : 0;
}

static double playedSecondsLocked(void) {
    double seconds = atomic_load_explicit(&sg_playedMicros, memory_order_acquire) / 1e6;
    for (int i = 0; i < kMaxOutputs; ++i) {
        Output *output = &sg_outputs[i];
        uint64_t frames = atomic_load(&output->nativeFrames);
        seconds += verifiedNativeSeconds(output, MIN(frames, verifiedNativeEnd(atomic_load(&output->formatIngress), frames)));
    }
    return seconds;
}

static double playedSeconds(void) {
    os_unfair_lock_lock(&sg_clockLock);
    double seconds = playedSecondsLocked();
    os_unfair_lock_unlock(&sg_clockLock);
    return seconds;
}

static void verifyFormat(Output *output, uint64_t generation, double rate) {
    if (!(rate > 0)) return;
    os_unfair_lock_lock(&sg_clockLock);
    FormatIngress ingress = atomic_load(&output->formatIngress);
    uint64_t frames = atomic_load(&output->nativeFrames);
    uint64_t end = verifiedNativeEnd(ingress, frames);
    if (output->recordedFormats == generation && (uint64_t)ingress == generation &&
        atomic_compare_exchange_strong(&output->formatIngress, &ingress, (FormatIngress)generation)) {
        double seconds = verifiedNativeSeconds(output, end);
        uint64_t start = MAX(end, output->nativeBase);
        double intervalRate = 0;
        const NativeInterval *list = output->nativeIntervals.bytes;
        for (NSUInteger i = 0; i < output->nativeIntervals.length / sizeof *list; ++i) {
            if (intervalRate > 0) {
                uint64_t boundary = MIN(frames, MAX(start, list[i].startFrame));
                seconds += (boundary - start) / intervalRate;
                start = boundary;
            }
            intervalRate = list[i].rate;
        }
        seconds += (frames - start) / (intervalRate > 0 ? intervalRate : rate);
        output->nativeIntervals = nil;
        atomic_fetch_add(&sg_playedMicros, (uint64_t)(seconds * 1e6));
        output->nativeBase = frames;
        output->nativeRate = rate;
        atomic_store(&output->formatVerified, generation);
    }
    os_unfair_lock_unlock(&sg_clockLock);
}

// Keep verified elapsed time; unverified frames cannot cross an anchor or output lifetime.
static void discardPendingNativeLocked(Output *output) {
    uint64_t frames = atomic_load(&output->nativeFrames);
    uint64_t end = MIN(frames, verifiedNativeEnd(atomic_load(&output->formatIngress), frames));
    atomic_fetch_add(&sg_playedMicros, (uint64_t)(verifiedNativeSeconds(output, end) * 1e6));
    output->nativeBase = frames;
    output->nativeIntervals = nil;
    output->discardedGeneration = (uint64_t)atomic_load(&output->formatIngress);
}

// Whether the music's output is fed through this file's callback.
static BOOL tapped(void) {
    Output *output = music();
    return output && atomic_load(&output->taken);
}

static double rateOf(Format *format) {
    uint64_t bits = atomic_load_explicit(&format->rateBits, memory_order_relaxed);
    double rate;
    memcpy(&rate, &bits, sizeof rate);
    return rate;
}

static void countPlayed(UInt32 frames, Format *format) {
    double rate = rateOf(format);
    if (rate > 0) atomic_fetch_add_explicit(&sg_playedMicros, (uint64_t)(frames * 1e6 / rate), memory_order_release);
}

static float loadFloat(atomic_uint *slot) {
    uint32_t bits = atomic_load(slot);
    float value;
    memcpy(&value, &bits, sizeof value);
    return value;
}

static double seconds(uint64_t ticks) {
    return ticks * sg_secondsPerTick;
}

#pragma mark - the render thread: the chain

static void silence(AudioBufferList *data) {
    for (UInt32 b = 0; b < data->mNumberBuffers; b++) if (data->mBuffers[b].mData) memset(data->mBuffers[b].mData, 0, data->mBuffers[b].mDataByteSize);
}

#if SG_DRIVER
// Runs of silence from the music's mixer (speed-rebuffer test): written on the render thread only, read by
// SGSpeedProbeSilence on main. A run is reported once it ends.
static _Atomic uint64_t sg_runStart, sg_runFrames, sg_lastRunHost, sg_lastRunFrames, sg_runs;
static _Atomic uint64_t sg_runRateBits;

static void noteSilence(bool silent, UInt32 frames, double rate, uint64_t host) {
    uint64_t start = atomic_load_explicit(&sg_runStart, memory_order_relaxed);
    if (silent) {
        if (!start) atomic_store_explicit(&sg_runStart, host, memory_order_relaxed);
        atomic_fetch_add_explicit(&sg_runFrames, frames, memory_order_relaxed);
    } else if (start) {
        uint64_t bits;
        memcpy(&bits, &rate, sizeof bits);
        atomic_store_explicit(&sg_runRateBits, bits, memory_order_relaxed);
        atomic_store_explicit(&sg_lastRunHost, start, memory_order_relaxed);
        atomic_store_explicit(&sg_lastRunFrames, atomic_load_explicit(&sg_runFrames, memory_order_relaxed), memory_order_relaxed);
        atomic_fetch_add_explicit(&sg_runs, 1, memory_order_release);
        atomic_store_explicit(&sg_runStart, 0, memory_order_relaxed);
        atomic_store_explicit(&sg_runFrames, 0, memory_order_relaxed);
    }
}

uint64_t SGSpeedProbeSilence(uint64_t *host, double *ms, bool *silentNow) {
    uint64_t runs = atomic_load_explicit(&sg_runs, memory_order_acquire);
    uint64_t bits = atomic_load_explicit(&sg_runRateBits, memory_order_relaxed);
    double rate;
    memcpy(&rate, &bits, sizeof rate);
    *host = atomic_load_explicit(&sg_lastRunHost, memory_order_relaxed);
    *ms = rate > 0 ? atomic_load_explicit(&sg_lastRunFrames, memory_order_relaxed) * 1000.0 / rate : 0;
    *silentNow = atomic_load_explicit(&sg_runStart, memory_order_relaxed) != 0;
    return runs;
}
#endif

static BOOL hasSound(Format *format, AudioUnitRenderActionFlags flags, const AudioBufferList *data);

static void classifySelectedSlice(BOOL sliceSilent, uint64_t expectedLife) {
    uint64_t cur = atomic_load_explicit(&sg_sourceClass, memory_order_acquire);
    if (!(cur & kSourceClassInterested)) return;
    uint64_t life = cur >> kSourceClassLifeShift;
    if (life != expectedLife) return;
    SGPlayerSourceState st = (SGPlayerSourceState)(cur & kSourceClassStateMask);
    if (sliceSilent) {
        if (st == SGPlayerSourceStateSilent) return;
        uint64_t next = (life << kSourceClassLifeShift) | kSourceClassInterested | kSourceClassSawSilence | (uint64_t)SGPlayerSourceStateSilent;
        if (atomic_compare_exchange_strong_explicit(&sg_sourceClass, &cur, next,
                                                    memory_order_seq_cst, memory_order_acquire))
            notifySourceInvalidated();
        return;
    }
    if (st == SGPlayerSourceStateSounding) return;
    if (st == SGPlayerSourceStateUnknown) {
        uint64_t next = (life << kSourceClassLifeShift) | kSourceClassInterested | kSourceClassFirstSound | (uint64_t)SGPlayerSourceStateSounding;
        if (atomic_compare_exchange_strong_explicit(&sg_sourceClass, &cur, next,
                                                    memory_order_seq_cst, memory_order_acquire))
            signalSourceObserver();
        return;
    }
    uint64_t next = (life << kSourceClassLifeShift) | kSourceClassInterested | kSourceClassSawSilence | (uint64_t)SGPlayerSourceStateSounding;
    if (atomic_compare_exchange_strong_explicit(&sg_sourceClass, &cur, next,
                                                memory_order_seq_cst, memory_order_acquire))
        notifySourceInvalidated();
}

// The output's mixer's next `frames` frames into `data`, in chunks of at most its largest slice, each with a
// sample time of the output's own, so Spotify's units never see a time twice (an AU renders a time it has
// seen from cache). With `sounding`, it stops at the first chunk marked silent (SGPlayerPull).
static OSStatus pullSource(Output *output, AudioUnit source, const AudioTimeStamp *outputTime, UInt32 frames, AudioBufferList *data, UInt32 *sounding, BOOL processing, AudioUnitRenderActionFlags *delivered, uint32_t pullWork) {
    if (!frames) {
        if (sounding) *sounding = 0;
        return noErr;
    }
    enum { kMaxBuffers = 8 };
    UInt32 chunk = atomic_load_explicit(&output->chunk, memory_order_relaxed);
    if (data->mNumberBuffers > kMaxBuffers) chunk = frames;
    for (UInt32 b = 0; b < data->mNumberBuffers; b++) if (!data->mBuffers[b].mData) chunk = frames;
    UInt32 bytesPerFrame[kMaxBuffers];
    for (UInt32 b = 0; b < data->mNumberBuffers && b < kMaxBuffers; b++) bytesPerFrame[b] = data->mBuffers[b].mDataByteSize / frames;
    if (sounding) *sounding = frames;

    uint64_t sourceLifeBefore = 0;
    if (pullWork & kWorkSourceObserve) {
        uint64_t cls = atomic_load_explicit(&sg_sourceClass, memory_order_acquire);
        if (cls & kSourceClassInterested) sourceLifeBefore = cls >> kSourceClassLifeShift;
    }
    BOOL silent = YES;
    for (UInt32 done = 0; done < frames;) {
        UInt32 count = MIN(chunk, frames - done);
        struct { AudioBufferList list; AudioBuffer more[kMaxBuffers - 1]; } part;
        AudioBufferList *target = data;
        if (count != frames) {
            part.list.mNumberBuffers = data->mNumberBuffers;
            for (UInt32 b = 0; b < data->mNumberBuffers; b++) {
                part.list.mBuffers[b] = (AudioBuffer){data->mBuffers[b].mNumberChannels, count * bytesPerFrame[b],
                                                      (char *)data->mBuffers[b].mData + done * bytesPerFrame[b]};
            }
            target = &part.list;
        }
        AudioTimeStamp time = outputTime ? *outputTime : (AudioTimeStamp){0};
        time.mSampleTime = output->sourceTime;
        time.mFlags |= kAudioTimeStampSampleTimeValid;
        AudioUnitRenderActionFlags flags = 0;
        SGPlayerSourceSelector selector = ((pullWork & kWorkSourceSelector) && processing)
            ? atomic_load_explicit(&sg_sourceSelector, memory_order_acquire) : NULL;
        uint64_t epoch = (pullWork & kWorkSourceObserve) ? SGPlayerSourceEpoch() : 0;
        double sourceFrame = output->sourceTime;
        #if SG_DRIVER
        uint64_t anchorHost = mach_absolute_time();
        #endif
        OSStatus status = AudioUnitRender(source, &flags, &time, output->sourceBus, count, target);
        output->sourceTime += count;
        // This counter advances through silent/error pulls, whereas the recording may not. Once a
        // native stall occurs, a future playback owner must establish a fresh recording/frame anchor.
        // Conservatively invalidate even natural silence; never resume an external cursor by guessing.
        // Edge-trigger on silence entry and sound return so sustained silence neither plays stale PCM
        // nor wakes observers per slice.
        if (sourceLifeBefore && output == music()) {
            classifySelectedSlice(status != noErr || (flags & kAudioUnitRenderAction_OutputIsSilence) != 0, sourceLifeBefore);
        }
        #if SG_DRIVER
        if (processing) {
            // Silent as flagged, or as heard: every sample of the first channel under -80 dBFS.
            bool quiet = status == noErr && !(flags & kAudioUnitRenderAction_OutputIsSilence) && target->mBuffers[0].mData;
            const float *samples = target->mBuffers[0].mData;
            for (UInt32 i = 0; quiet && i < count; i++) if (fabsf(samples[i]) > 1e-4f) quiet = false;
            noteSilence((flags & kAudioUnitRenderAction_OutputIsSilence) || status != noErr || quiet, count, rateOf(&output->client), anchorHost);
        }
        if (processing) {
            double rate = rateOf(&output->client);
            // About ten samples per second at the current speed. Sing's refill may burst.
            double speed = MAX(0.25, loadFloat(&sg_speedBits));
            unsigned every = (unsigned)MAX(1, round(rate * speed / (10.0 * count)));
            SGAnchorRing *ring = &output->anchor;
            if (++ring->pulls >= every || ring->lastEpoch != epoch) {
                SGAnchorSample sample = {sourceFrame, rate, anchorHost, epoch,
                    (uint64_t)(uintptr_t)atomic_load(&output->unit), count, status,
                    (flags & kAudioUnitRenderAction_OutputIsSilence) != 0};
                if (SGAnchorPush(ring, sample)) {
                    ring->pulls = 0;
                    ring->lastEpoch = epoch;
                }
            }
        }
        #endif
        if (status != noErr) return status;
        // Asked to stop at silence: Spotify has none of its sound from here on yet, so the rest is not rendered.
        if ((flags & kAudioUnitRenderAction_OutputIsSilence) && sounding) {
            *sounding = done;
            for (UInt32 b = 0; b < data->mNumberBuffers; b++) {
                UInt32 per = data->mBuffers[b].mDataByteSize / frames;
                if (data->mBuffers[b].mData) memset((char *)data->mBuffers[b].mData + done * per, 0, (frames - done) * per);
            }
            return noErr;
        }
        // A flagged slice may still hold samples from an earlier render.
        if (flags & kAudioUnitRenderAction_OutputIsSilence) {
            silence(target);
        } else {
            silent = NO;
            if ((atomic_load_explicit(&sg_workMask, memory_order_acquire) & kWorkClock) && output == music())
                countPlayed(count, &output->client);
        }
        if (selector) {
            // Keep output ownership based on Spotify's original samples, not the replacement's sound.
            if (atomic_load_explicit(&multipleRunningOutputs, memory_order_relaxed)
                && atomic_load_explicit(&output->running, memory_order_relaxed)
                && atomic_load_explicit(&output->source, memory_order_relaxed)
                && hasSound(&output->client, flags, target))
                atomic_store_explicit(&output->loudAt, mach_absolute_time(), memory_order_relaxed);
            if (!(flags & kAudioUnitRenderAction_OutputIsSilence)
                && atomic_load_explicit(&sg_sourceSelector, memory_order_acquire) == selector
                && SGPlayerSourceEpoch() == epoch)
                selector(atomic_load(&output->unit), epoch, sourceFrame, rateOf(&output->client), count, target);
        }
        done += count;
    }
    if (silent && delivered) *delivered |= kAudioUnitRenderAction_OutputIsSilence;
    return noErr;
}

void SGPlayerSetStage(SGPlayerStage stage) {
    os_unfair_lock_lock(&sg_stageLock);
    if (stage) {
        atomic_store_explicit(&sg_stage, stage, memory_order_release);
        setWorkBit(kWorkStage, YES);
    } else {
        setWorkBit(kWorkStage, NO);
        atomic_store_explicit(&sg_stage, NULL, memory_order_release);
    }
    os_unfair_lock_unlock(&sg_stageLock);
}

typedef struct {
    Output *output;
    AudioUnit source;
    const AudioTimeStamp *time;
    AudioBufferList *destination;
    UInt32 frames;
    AudioUnitRenderActionFlags *flags;
    uint32_t pullWork;
} MixerPull;

static OSStatus pullMixer(void *context, UInt32 frames, AudioBufferList *data, UInt32 *sounding) {
    MixerPull *mixer = context;
    // A drained Sing engine wraps the destination lanes in a fresh list; read-ahead pulls into private lanes.
    BOOL direct = mixer->flags && !sounding && frames == mixer->frames;
    if (direct && data != mixer->destination) {
        direct = data->mNumberBuffers == mixer->destination->mNumberBuffers;
        for (UInt32 b = 0; direct && b < data->mNumberBuffers; ++b)
            direct = data->mBuffers[b].mData == mixer->destination->mBuffers[b].mData;
    }
    return pullSource(mixer->output, mixer->source, mixer->time, frames, data, sounding, YES, direct ? mixer->flags : NULL, mixer->pullWork);
}

// The music's mixer's sound, through the stage when one is set.
static OSStatus pullChain(Output *output, AudioUnit source, const AudioTimeStamp *time, UInt32 frames, AudioBufferList *data, AudioUnitRenderActionFlags *flags, uint32_t pullWork) {
    SGPlayerStage stage = (pullWork & kWorkStage) ? atomic_load_explicit(&sg_stage, memory_order_acquire) : NULL;
    if (!stage) return pullSource(output, source, time, frames, data, NULL, YES, flags, pullWork);
    MixerPull mixer = {output, source, time, data, frames, flags, pullWork};
    return stage(frames, data, pullMixer, &mixer);
}

// Whether the time and pitch unit pulled the mixer during the render under way. The music's render thread only.
static bool sg_unitPulled;

// The time and pitch unit's input. It renders only on the music's output, and a change of music takes the
// unit out first (disengage), so the music here is the output rendering it.
static OSStatus pullForUnit(void *context, UInt32 frames, AudioBufferList *data) {
    sg_unitPulled = true;
    Output *output = music();
    AudioUnit source = output ? atomic_load(&output->source) : NULL;
    if (!source) {
        silence(data);
        return noErr;
    }
    uint32_t work = atomic_load_explicit(&sg_workMask, memory_order_acquire);
    #if SG_DRIVER
    work |= kWorkSourceObserve;
    #endif
    return pullChain(output, source, NULL, frames, data, NULL, work);
}

static BOOL fitsUnit(const AudioBufferList *data, UInt32 frames, SGTimePitch *unit) {
    if (data->mNumberBuffers != SGTimePitchChannels(unit) || frames > kSGTimePitchMaxFrames) return NO;
    for (UInt32 b = 0; b < data->mNumberBuffers; b++) {
        if (!data->mBuffers[b].mData || data->mBuffers[b].mDataByteSize < frames * sizeof(float)) return NO;
    }
    return YES;
}

// A RemoteIO unit's input, in place of Spotify's connection from its mixer. `refCon` is its Output.
static BOOL verifiedFormat(Output *output) {
    uint64_t verified = atomic_load(&output->formatVerified);
    return verified == atomic_load(&output->formatIngress);
}

static OSStatus feed(void *refCon, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *timestamp, UInt32 bus,
                     UInt32 frames, AudioBufferList *data) {
    Output *output = refCon;
    atomic_store(&output->busy, true);
    AudioUnit source = atomic_load(&output->source);
    OSStatus status = noErr;
    *flags &= ~kAudioUnitRenderAction_OutputIsSilence;
    if (!source) {
        silence(data);
        *flags |= kAudioUnitRenderAction_OutputIsSilence;
    } else {
        uint32_t work = atomic_load_explicit(&sg_workMask, memory_order_acquire);
        #if SG_DRIVER
        work |= kWorkSourceObserve;
        #endif
        BOOL needGate = (work & kWorkFeedGateMask) != 0;
        #if SG_DRIVER
        needGate = YES;
        #endif
        if (!needGate) {
            output->filledMusic = output == atomic_load_explicit(&sg_music, memory_order_relaxed);
            status = pullSource(output, source, timestamp, frames, data, NULL, NO, flags, work & (kWorkClock | kWorkSourceObserve));
        } else if (!SGPlayerBeginProcessing(atomic_load(&output->unit))) {
            // Another chain, or a control-side handoff: native sound, no shared stage.
            status = pullSource(output, source, timestamp, frames, data, NULL, NO, flags, work & (kWorkClock | kWorkSourceObserve));
        } else {
            BOOL consumed = NO;
            output->filledMusic = YES;
            status = -1;
            if ((work & kWorkFeedPitch) && SGRenderGateEnter(&sg_dspGate)) {
                if (sg_dspUnit && sg_bound.pull && sg_bound.output == output && verifiedFormat(output) && fitsUnit(data, frames, sg_dspUnit)) {
                    sg_unitPulled = false;
                    status = SGTimePitchRender(sg_dspUnit, frames, data);
                    consumed = sg_unitPulled;
                }
                SGRenderGateLeave(&sg_dspGate);
            }
            if (status != noErr && consumed) {
                // The failed render took the mixer's sound already: a second pull would skip a buffer of the song,
                // so this one is silent instead.
                silence(data);
                *flags |= kAudioUnitRenderAction_OutputIsSilence;
                status = noErr;
            } else if (status != noErr) {
                if (work & kWorkStage) status = pullChain(output, source, timestamp, frames, data, flags, work);
                else status = pullSource(output, source, timestamp, frames, data, NULL, YES, flags, work);
            }
            SGPlayerEndProcessing();
        }
    }
    atomic_store_explicit(&output->busy, false, memory_order_release);
    return status;
}

#pragma mark - the render thread: in place, the fallback

static float sg_scratch[kSGTimePitchMaxChannels][kSGTimePitchMaxFrames];

static inline void writeSample(void *data, UInt32 index, float value, UInt32 bytes, BOOL isFloat, UInt32 fraction) {
    if (bytes == 4 && isFloat) {
        ((float *)data)[index] = value;
        return;
    }
    if (bytes == 4) {
        double scale = fraction ? (double)(1u << fraction) : 2147483648.0;
        ((int32_t *)data)[index] = (int32_t)llrint(fmax(-2147483648.0, fmin(value * scale, 2147483647.0)));
    } else {
        ((int16_t *)data)[index] = (int16_t)lrintf(fmaxf(-32768, fminf(value * 32768, 32767)));
    }
}

static BOOL shiftsSampleWidth(UInt32 bytes) { return bytes == 2 || bytes == 4; }

static void shiftInPlace(SGTimePitch *unit, Format *hardware, AudioUnitRenderActionFlags *flags, UInt32 frames, AudioBufferList *data) {
    UInt32 formatFlags = atomic_load_explicit(&hardware->flags, memory_order_relaxed);
    UInt32 bytes = atomic_load_explicit(&hardware->bytes, memory_order_relaxed);
    UInt32 channels = SGTimePitchChannels(unit);
    BOOL isFloat = (formatFlags & kAudioFormatFlagIsFloat) != 0;
    BOOL split = (formatFlags & kAudioFormatFlagIsNonInterleaved) != 0;
    UInt32 fraction = (formatFlags & kLinearPCMFormatFlagsSampleFractionMask) >> kLinearPCMFormatFlagsSampleFractionShift;
    if (frames > kSGTimePitchMaxFrames || !shiftsSampleWidth(bytes)) return;
    if (split ? data->mNumberBuffers != channels : data->mNumberBuffers != 1 || data->mBuffers[0].mNumberChannels != channels) return;
    for (UInt32 b = 0; b < data->mNumberBuffers; b++) {
        if (!data->mBuffers[b].mData || data->mBuffers[b].mDataByteSize < frames * bytes * (split ? 1 : channels)) return;
    }
    // Silence still goes through, so the sound the unit holds plays out rather than coming back later.
    BOOL silent = (*flags & kAudioUnitRenderAction_OutputIsSilence) != 0;

    float *lanes[kSGTimePitchMaxChannels];
    BOOL direct = split && isFloat && bytes == 4 && !silent;
    for (UInt32 c = 0; c < channels; c++) {
        if (direct) {
            lanes[c] = data->mBuffers[c].mData;
            continue;
        }
        lanes[c] = sg_scratch[c];
        const void *source = data->mBuffers[split ? c : 0].mData;
        for (UInt32 i = 0; i < frames; i++) {
            lanes[c][i] = silent ? 0 : SGPCMReadSample(source, split ? i : i * channels + c, bytes, isFloat, fraction);
        }
    }
    if (!SGTimePitchProcess(unit, lanes, frames) || direct) return;
    for (UInt32 c = 0; c < channels; c++) {
        void *target = data->mBuffers[split ? c : 0].mData;
        for (UInt32 i = 0; i < frames; i++) writeSample(target, split ? i : i * channels + c, lanes[c][i], bytes, isFloat, fraction);
    }
    *flags &= ~kAudioUnitRenderAction_OutputIsSilence;
}

// Whether a buffer in `format` holds sound: float over -80 dB, so a mixer's noise floor is not taken for
// music, and in any other format anything but zeros.
static BOOL hasSound(Format *format, AudioUnitRenderActionFlags flags, const AudioBufferList *data) {
    if (flags & kAudioUnitRenderAction_OutputIsSilence) return NO;
    BOOL floats = (atomic_load_explicit(&format->flags, memory_order_relaxed) & kAudioFormatFlagIsFloat)
                  && atomic_load_explicit(&format->bytes, memory_order_relaxed) == 4;
    for (UInt32 b = 0; b < data->mNumberBuffers; b++) {
        const uint32_t *words = data->mBuffers[b].mData;
        UInt32 count = words ? data->mBuffers[b].mDataByteSize / sizeof *words : 0;
        for (UInt32 i = 0; i < count; i++) {
            if (floats ? fabsf(((const float *)words)[i]) > 1e-4f : words[i] != 0) return YES;
        }
    }
    return NO;
}

#pragma mark - the render thread: the gain

// Each continuing output slews toward the timer's global fade level. A new
// stream starts at that level directly; no output transfers an envelope.
static const double kGainSlew = 0.5;
static const double kBalanceSlewSeconds = 0.020;

static void scaleSample(void *data, UInt32 at, UInt32 bytes, BOOL isFloat, float scale) {
    if (scale == 1) return;
    if (bytes == 4 && isFloat) ((float *)data)[at] *= scale;
    else if (bytes == 4) ((int32_t *)data)[at] = (int32_t)llrint(fmax(-2147483648.0, fmin(2147483647.0, ((int32_t *)data)[at] * (double)scale)));
    else ((int16_t *)data)[at] = (int16_t)lrintf(fmaxf(-32768, fminf(32767, ((int16_t *)data)[at] * scale)));
}

// Always runs, including when shared effects are unavailable during handoff.
// Envelopes are per-output. Only admitted effects use the shared scratch lanes;
// their float headroom survives mandatory control and is quantized at the end.
static void applyOutputControl(Output *output, AudioUnitRenderActionFlags *flags, UInt32 frames, AudioBufferList *data,
                               BOOL musicBuffer, SGPlayerOutputEffects effects) {
    uint64_t genBefore = atomic_load_explicit(&sg_controlGen, memory_order_acquire);
    Format *hardware = &output->hardware;
    UInt32 bytes = atomic_load_explicit(&hardware->bytes, memory_order_relaxed);
    double rate = rateOf(hardware);
    if ((bytes != 2 && bytes != 4) || rate <= 0) { output->settledControlGen = 0; return; }
    UInt32 formatFlags = atomic_load_explicit(&hardware->flags, memory_order_relaxed);
    BOOL isFloat = (formatFlags & kAudioFormatFlagIsFloat) != 0;
    BOOL split = (formatFlags & kAudioFormatFlagIsNonInterleaved) != 0;
    UInt32 channels = atomic_load_explicit(&hardware->channels, memory_order_relaxed);
    if (!channels || (split ? data->mNumberBuffers != channels
        : data->mNumberBuffers != 1 || data->mBuffers[0].mNumberChannels != channels)) { output->settledControlGen = 0; return; }
    for (UInt32 b = 0; b < data->mNumberBuffers; b++) {
        if (!data->mBuffers[b].mData || data->mBuffers[b].mDataByteSize / bytes / (split ? 1 : channels) < frames) { output->settledControlGen = 0; return; }
    }
    BOOL complete = SGOutputRead(&output->outputPublication, &output->outputSettings);
    SGOutputSettings settings = musicBuffer ? output->outputSettings : (SGOutputSettings){1, INFINITY, 0};
    // A newly selected output starts at the configured gain, not at its former
    // nonmusic unity level. Setting changes within one stream still ramp.
    BOOL beginsMusic = musicBuffer && !output->controlledMusic;
    if (beginsMusic)
        output->outputEnvelope = (SGOutputEnvelope){settings.gain, 1};
    if (settings.threshold == INFINITY) output->outputEnvelope.limiter = 1;
    output->controlledMusic = musicBuffer;
    float from = output->outputEnvelope.gain, step = (settings.gain - from) / frames;
    BOOL starting = atomic_load_explicit(&output->sleepStarting, memory_order_relaxed) &&
                    atomic_exchange(&output->sleepStarting, false);
    float target = loadFloat(&sg_sleepLevelBits);
    float sleepFrom = starting || beginsMusic ? target : output->sleepGain;
    float most = (float)(frames / (kGainSlew * rate));
    float sleepTo = sleepFrom + fmaxf(-most, fminf(target - sleepFrom, most));
    output->sleepGain = sleepTo;
    float balance = musicBuffer && channels >= 2
        ? (output->musicBuffer ? output->bufferBalance : atomic_load_explicit(&sg_balanceTarget, memory_order_relaxed)) : 0;
    BOOL bypassBalance = isnan(balance);
    if (bypassBalance) balance = 0;
    float leftTo = 1 - fmaxf(balance, 0), rightTo = 1 + fminf(balance, 0);
    BOOL resetBalance = !musicBuffer || beginsMusic || starting || bypassBalance;
    float leftFrom = resetBalance ? leftTo : output->balanceLeft, rightFrom = resetBalance ? rightTo : output->balanceRight;
    BOOL balancing = balance != 0 || leftFrom != 1 || rightFrom != 1;
    float leftStep = 0, rightStep = 0;
    if (leftFrom != leftTo || rightFrom != rightTo) {
        float span = (float)(frames / (rate * kBalanceSlewSeconds));
        leftTo = fmaxf(leftFrom - span, fminf(leftFrom + span, leftTo));
        rightTo = fmaxf(rightFrom - span, fminf(rightFrom + span, rightTo));
        leftStep = (leftTo - leftFrom) / frames;
        rightStep = (rightTo - rightFrom) / frames;
    }
    output->balanceLeft = leftTo;
    output->balanceRight = rightTo;
    BOOL neutral = from == 1 && settings.gain == 1 && settings.threshold == INFINITY
        && output->outputEnvelope.limiter == 1 && sleepFrom == 1 && sleepTo == 1 && !balancing;
    if (!neutral || effects) {
        UInt32 fraction = (formatFlags & kLinearPCMFormatFlagsSampleFractionMask) >> kLinearPCMFormatFlagsSampleFractionShift;
        BOOL silent = (*flags & kAudioUnitRenderAction_OutputIsSilence) != 0;
        BOOL loud = !silent;
        for (UInt32 done = 0; done < frames;) {
            UInt32 count = MIN(frames - done, (UInt32)kSGTimePitchMaxFrames);
            BOOL direct = split && isFloat && bytes == 4 && channels >= 2;
            float *left = NULL, *right = NULL;
            BOOL processed = NO;
            if (effects) {
                // Only an admitted callback uses the shared scratch lanes. The
                // in-place pitch stage has finished with them before this stage.
                left = direct ? (float *)data->mBuffers[0].mData + done : sg_scratch[0];
                right = direct ? (float *)data->mBuffers[1].mData + done : sg_scratch[1];
                if (!direct || silent) for (UInt32 j = 0; j < count; ++j) {
                    UInt32 at = split ? done + j : (done + j) * channels;
                    left[j] = silent ? 0 : SGPCMReadSample(data->mBuffers[0].mData, at, bytes, isFloat, fraction);
                    right[j] = channels < 2 ? left[j] : silent ? 0
                        : SGPCMReadSample(data->mBuffers[split ? 1 : 0].mData, split ? done + j : at + 1, bytes, isFloat, fraction);
                }
                processed = effects(left, right, count, rate);
            }
            if (neutral && (!processed || (direct && !silent))) {
                done += count;
                continue;
            }
            for (UInt32 j = 0; j < count; ++j) {
                UInt32 i = done + j, at = split ? i : i * channels;
                float l = processed ? left[j] : silent ? 0 : SGPCMReadSample(data->mBuffers[0].mData, at, bytes, isFloat, fraction);
                float r = processed ? right[j] : channels < 2 ? l : silent ? 0
                    : SGPCMReadSample(data->mBuffers[split ? 1 : 0].mData, split ? i : at + 1, bytes, isFloat, fraction);
                if (processed && channels == 1) l = r = 0.5f * (l + r);
                float balL = 1, balR = 1;
                if (balancing) {
                    balL = leftFrom + leftStep * (i + 1);
                    balR = rightFrom + rightStep * (i + 1);
                    l *= balL;
                    r *= balR;
                }
                float gain = from == settings.gain ? from : from + step * (i + 1);
                float scale = neutral ? 1 : SGOutputFrameScale(&output->outputEnvelope, settings, gain, l, r);
                float sleep = sleepFrom + (sleepTo - sleepFrom) * (i + 1) / frames;
                if (processed) {
                    l *= scale * sleep;
                    r *= scale * sleep;
                    writeSample(data->mBuffers[0].mData, at, l, bytes, isFloat, fraction);
                    if (channels > 1) writeSample(data->mBuffers[split ? 1 : 0].mData, split ? i : at + 1, r, bytes, isFloat, fraction);
                    loud = loud || l != 0 || r != 0;
                }
                if (!silent) for (UInt32 c = processed ? 2 : 0; c < channels; ++c) {
                    float channelScale = c < 2 ? scale : 1;
                    if (balancing && c < 2) channelScale *= c == 0 ? balL : balR;
                    scaleSample(data->mBuffers[split ? c : 0].mData, split ? i : at + c, bytes, isFloat, channelScale * sleep);
                }
            }
            done += count;
        }
        if (loud) *flags &= ~kAudioUnitRenderAction_OutputIsSilence;
        output->outputEnvelope.gain = settings.gain;
    }
    BOOL balanceMatchesLive = YES;
    if (musicBuffer && channels >= 2 && output->musicBuffer) {
        float liveBalance = atomic_load_explicit(&sg_balanceTarget, memory_order_relaxed);
        balanceMatchesLive = isnan(liveBalance) ? bypassBalance : (!bypassBalance && liveBalance == balance);
    }
    BOOL settledNow = complete && !effects && balanceMatchesLive
        && output->outputEnvelope.gain == 1 && output->outputEnvelope.limiter == 1
        && settings.gain == 1 && settings.threshold == INFINITY
        && output->sleepGain == 1 && target == 1
        && output->balanceLeft == 1 && output->balanceRight == 1 && balance == 0
        && atomic_load_explicit(&sg_controlGen, memory_order_acquire) == genBefore;
    if (settledNow) {
        output->settledControlGen = genBefore;
        output->settledMusic = musicBuffer;
    } else {
        output->settledControlGen = 0;
    }
}

// On every started output, `refCon` its Output: notes when it has sound, and shifts the pitch on the music's
// when it is not fed by the callback.
static OSStatus rendered(void *refCon, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *timestamp, UInt32 bus,
                         UInt32 frames, AudioBufferList *data) {
    Output *output = refCon;
    if (bus != 0) return noErr;
    if (*flags & kAudioUnitRenderAction_PreRender) {
        output->bufferBalance = atomic_load_explicit(&sg_balanceTarget, memory_order_relaxed);
        output->musicBuffer = output == atomic_load_explicit(&sg_music, memory_order_relaxed);
        output->filledMusic = NO;
    }
    if (!(*flags & kAudioUnitRenderAction_PostRender) || !data || !data->mNumberBuffers || !frames) return noErr;
    uint32_t work = atomic_load_explicit(&sg_workMask, memory_order_acquire);
    BOOL isMusic = output == atomic_load_explicit(&sg_music, memory_order_relaxed);
    BOOL musicBuffer = output->musicBuffer || isMusic;
    uint64_t controlGen = atomic_load_explicit(&sg_controlGen, memory_order_acquire);
    BOOL controlSettled = (output->settledControlGen == controlGen) && (output->settledMusic == musicBuffer);
    if (!(work & kWorkPostMask) && controlSettled) return noErr;
    if (!(work & (kWorkPostMask & ~kWorkClock)) && controlSettled
        && atomic_load_explicit(&output->taken, memory_order_acquire)) return noErr;
    if ((work & kWorkMetering)
        && atomic_load_explicit(&output->running, memory_order_relaxed)
        && atomic_load_explicit(&output->source, memory_order_relaxed)) {
        BOOL sourceMetered = (work & kWorkSourceSelector)
                             && atomic_load_explicit(&output->taken, memory_order_relaxed)
                             && output == music()
                             && atomic_load_explicit(&sg_sourceSelector, memory_order_relaxed);
        if (!sourceMetered && hasSound(&output->hardware, *flags, data))
            atomic_store_explicit(&output->loudAt, mach_absolute_time(), memory_order_relaxed);
    }
    BOOL needAdmission = (work & kWorkPostGateMask) != 0
                         || ((work & kWorkClock) && !atomic_load_explicit(&output->taken, memory_order_acquire));
    BOOL admitted = needAdmission && SGPlayerBeginProcessing(atomic_load(&output->unit));
    musicBuffer = output->musicBuffer || output == music() || admitted;
    if (admitted && !atomic_load(&output->taken)) {
        if ((work & kWorkClock) && !(*flags & kAudioUnitRenderAction_OutputIsSilence))
            atomic_fetch_add(&output->nativeFrames, frames);
        if ((work & kWorkPostPitch) && SGRenderGateEnter(&sg_dspGate)) {
            if (sg_dspUnit && !sg_bound.pull && sg_bound.output == output && verifiedFormat(output))
                shiftInPlace(sg_dspUnit, &output->hardware, flags, frames, data);
            SGRenderGateLeave(&sg_dspGate);
        }
    }
    SGPlayerOutputEffects effects = (admitted && (work & kWorkEffects))
        ? atomic_load_explicit(&sg_outputEffects, memory_order_acquire) : NULL;
    if (!controlSettled || effects || output->settledMusic != musicBuffer)
        applyOutputControl(output, flags, frames, data, musicBuffer, effects);
    work = atomic_load_explicit(&sg_workMask, memory_order_acquire);
    BOOL muted = (work & kWorkHoldMute) && atomic_load_explicit(&sg_holdMuted, memory_order_acquire);
    if (work & kWorkDJMute) {
        uint64_t until = atomic_load_explicit(&sg_muteUntilNS, memory_order_acquire);
        if (until && (musicBuffer || output->filledMusic)) {
            if (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) < until) muted = YES;
            else if (atomic_compare_exchange_strong_explicit(&sg_muteUntilNS, &until, 0,
                                                             memory_order_acq_rel, memory_order_relaxed)) {
                signalMuteExpired();
            }
        }
    }
    if (muted) {
        silence(data);
        *flags |= kAudioUnitRenderAction_OutputIsSilence;
    }
    if (work & kWorkReader) {
        if (!admitted) admitted = SGPlayerBeginProcessing(atomic_load(&output->unit));
        if (admitted) {
            SGPlayerOutputProcessor reader = atomic_load_explicit(&sg_outputReader, memory_order_acquire);
            if (reader) reader(flags, frames, data);
        }
    }
    if (admitted) SGPlayerEndProcessing();
    return noErr;
}

#pragma mark - the outputs (sg_outputsLock)

static BOOL isRemoteIO(AudioUnit unit) {
    AudioComponentDescription description = {0};
    if (!unit || AudioComponentGetDescription(AudioComponentInstanceGetComponent(unit), &description) != noErr) return NO;
    return description.componentType == kAudioUnitType_Output && description.componentSubType == kAudioUnitSubType_RemoteIO;
}

static Output *outputOf(AudioUnit unit) {
    for (int i = 0; unit && i < kMaxOutputs; i++) if (atomic_load(&sg_outputs[i].unit) == unit) return &sg_outputs[i];
    return NULL;
}

static Output *outputFor(AudioUnit unit) {
    Output *output = outputOf(unit);
    for (int i = 0; !output && i < kMaxOutputs; i++) {
        if (atomic_load(&sg_outputs[i].unit)) continue;
        output = &sg_outputs[i];
        atomic_store(&output->source, NULL);
        atomic_store(&output->taken, false);
        atomic_store(&output->running, false);
        atomic_store(&output->chunk, 1024);
        atomic_store(&output->loudAt, 0);
        output->sourceTime = 0;
        output->outputSettings = (SGOutputSettings){1, INFINITY, 0};
        output->outputEnvelope = (SGOutputEnvelope){1, 1};
        output->sleepGain = 1;
        atomic_store(&output->sleepStarting, true);
        output->musicBuffer = NO;
        output->filledMusic = NO;
        output->controlledMusic = NO;
        output->settledControlGen = 0;
        output->settledMusic = NO;
        SGOutputPublish(&output->outputPublication, output->outputSettings);
        output->event = (OutputEvent){0};
        output->baseRunning = false;
        output->pending = NULL;
        atomic_fetch_add(&output->unitGeneration, 1);
        output->listened = output->runningListened = output->runningCheckDeferred = output->notified = output->notifyAttempted = output->needsConnection = NO;
        atomic_store(&output->unit, unit);
        bumpControlGen();
    }
    if (!output) {
        static int logged;
        if (logged++ < 3) SGLog(@"audio: more than %d outputs at once, %p is left as Spotify made it", kMaxOutputs, unit);
    }
    return output;
}

// Waits for the output's render in progress, if any, to end.
static void waitFor(Output *output) {
    for (int i = 0; i < 400 && atomic_load(&output->busy); i++) usleep(250);
}

static void invalidateDSPLocked(void);
static void closeDSP(void);
static PitchRoute currentRouteLocked(void);
static BOOL sameRoute(PitchRoute a, PitchRoute b);
static void retireFormatLocked(void);
static void updateChecking(void);

static BOOL readScope(AudioUnit unit, AudioUnitScope scope, AudioStreamBasicDescription *format) {
    UInt32 size = sizeof *format;
    OSStatus status = AudioUnitGetProperty(unit, kAudioUnitProperty_StreamFormat, scope, 0, format, &size);
    if (status != noErr || format->mFormatID != kAudioFormatLinearPCM || format->mSampleRate <= 0) {
        *format = (AudioStreamBasicDescription){0};
    }
    return status == noErr;
}

static BOOL storeFormat(Format *into, const AudioStreamBasicDescription *format, BOOL known) {
    if (known == atomic_load(&into->known) && rateOf(into) == format->mSampleRate &&
        atomic_load(&into->flags) == format->mFormatFlags && atomic_load(&into->channels) == format->mChannelsPerFrame &&
        atomic_load(&into->bytes) == format->mBitsPerChannel / 8) return NO;
    atomic_store(&into->known, known);
    uint64_t bits;
    memcpy(&bits, &format->mSampleRate, sizeof bits);
    atomic_store(&into->rateBits, bits);
    atomic_store(&into->flags, format->mFormatFlags);
    atomic_store(&into->channels, format->mChannelsPerFrame);
    atomic_store(&into->bytes, format->mBitsPerChannel / 8);
    return YES;
}

static PitchRoute pitchRoute(Output *output, BOOL pull, double rate, UInt32 channels, UInt32 bytes, UInt32 flags) {
    return (PitchRoute){output, atomic_load(&output->unit), atomic_load(&output->source), rate, channels,
        bytes, flags, output->sourceBus, pull};
}

static void publishOutput(Output *output) {
    double rate = rateOf(&output->hardware);
    SGOutputSettings settings = {(float)sg_outputGain, (float)sg_outputThreshold,
        rate > 0 ? (float)exp(-1000 / (sg_outputReleaseMS * rate)) : 0};
    SGOutputPublish(&output->outputPublication, settings);
}

void SGPlayerSetOutputControl(BOOL on, double gainDB, double thresholdDB, double releaseMS) {
    pthread_mutex_lock(&sg_outputsLock);
    sg_outputGain = on ? pow(10, gainDB / 20) : 1;
    sg_outputThreshold = on ? pow(10, fmin(thresholdDB, 0) / 20) : INFINITY;
    sg_outputReleaseMS = fmax(releaseMS, 0.1);
    for (int i = 0; i < kMaxOutputs; ++i)
        if (atomic_load(&sg_outputs[i].unit)) publishOutput(&sg_outputs[i]);
    bumpControlGen();
    pthread_mutex_unlock(&sg_outputsLock);
}

static NSString *formatText(const AudioStreamBasicDescription *format) {
    if (format->mFormatID != kAudioFormatLinearPCM) return @"not linear PCM";
    return [NSString stringWithFormat:@"%.0f Hz, %u ch, %u-bit %@%@", format->mSampleRate, (unsigned)format->mChannelsPerFrame,
            (unsigned)format->mBitsPerChannel, (format->mFormatFlags & kAudioFormatFlagIsFloat) ? @"float" : @"integer",
            (format->mFormatFlags & kAudioFormatFlagIsNonInterleaved) ? @" split" : @" interleaved"];
}

// Why the callback cannot stand in for the connection to the client format `client`, nil when it can.
static NSString *refusal(Output *output, const AudioStreamBasicDescription *client) {
    BOOL canonical = client->mFormatID == kAudioFormatLinearPCM && (client->mFormatFlags & kAudioFormatFlagIsFloat)
                     && (client->mFormatFlags & kAudioFormatFlagIsNonInterleaved) && client->mBitsPerChannel == 32
                     && client->mChannelsPerFrame >= 1 && client->mChannelsPerFrame <= kSGTimePitchMaxChannels;
    if (!canonical) return [NSString stringWithFormat:@"Spotify's side is %@, not float split 1 or 2 ch", formatText(client)];
    AudioStreamBasicDescription mixer = {0};
    UInt32 size = sizeof mixer;
    AudioUnit source = atomic_load(&output->source);
    if (AudioUnitGetProperty(source, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, output->sourceBus, &mixer, &size) != noErr)
        return @"its mixer format is unknown";
    UInt32 layout = kAudioFormatFlagIsFloat | kAudioFormatFlagIsNonInterleaved;
    if (mixer.mSampleRate != client->mSampleRate || (mixer.mFormatFlags & layout) != (client->mFormatFlags & layout)
        || mixer.mChannelsPerFrame != client->mChannelsPerFrame || mixer.mBitsPerChannel != client->mBitsPerChannel) {
        return [NSString stringWithFormat:@"its mixer gives %@ for %@", formatText(&mixer), formatText(client)];
    }
    return nil;
}

// Reads both formats and the mixer's slice, and puts in the callback or Spotify's own connection, whichever
// the formats allow. Answers why Spotify's connection is kept, nil when the callback feeds the output.
static NSString *settle(Output *output, AudioStreamBasicDescription *client, AudioStreamBasicDescription *hardware, BOOL *changed, OSStatus *connectionStatus) {
    uint64_t generation = atomic_load(&output->formatIngress);
    AudioUnit unit = atomic_load(&output->unit);
    BOOL clientKnown = readScope(unit, kAudioUnitScope_Input, client);
    BOOL hardwareKnown = readScope(unit, kAudioUnitScope_Output, hardware);
    if (!(hardware->mSampleRate > 0) && verifiedFormat(output)) invalidateFormat(output, NULL, 0);
    AudioUnit source = atomic_load(&output->source);
    UInt32 slice = 0, size = sizeof slice;
    if (source && AudioUnitGetProperty(source, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &slice, &size) == noErr && slice >= 256) {
        atomic_store(&output->chunk, slice);
    }
    NSString *why = source ? refusal(output, client) : @"not connected";
    BOOL take = !why;
    const AudioStreamBasicDescription *active = take ? client : hardware;
    PitchRoute proposed = pitchRoute(output, take, active->mSampleRate, active->mChannelsPerFrame,
                                     active->mBitsPerChannel / 8, active->mFormatFlags);
    BOOL changing = sg_dspUnit && sg_bound.output == output &&
        (!sameRoute(sg_bound, proposed) || (connectionStatus && !take) || output->needsConnection);
    if (changing) closeDSP();
    BOOL clientChanged = storeFormat(&output->client, client, clientKnown);
    BOOL hardwareChanged = storeFormat(&output->hardware, hardware, hardwareKnown);
    publishOutput(output);
    bumpControlGen();
    BOOL wasTaken = atomic_load(&output->taken);
    if (source && take && !wasTaken) {
        AURenderCallbackStruct callback = {feed, output};
        if (!sg_setProperty(unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &callback, sizeof callback))
            atomic_store(&output->taken, true);
        else why = @"the callback could not be set";
    }
    OSStatus status = noErr;
    if (source && why && (wasTaken || connectionStatus || output->needsConnection)) {
        AudioUnitConnection connection = {source, output->sourceBus, 0};
        status = sg_setProperty(unit, kAudioUnitProperty_MakeConnection, kAudioUnitScope_Input, 0, &connection, sizeof connection);
        if (!status) atomic_store(&output->taken, false);
        waitFor(output);
    }
    output->needsConnection = status != noErr;
    if (connectionStatus) *connectionStatus = status;
    if (status) {
        if (verifiedFormat(output)) invalidateFormat(output, NULL, hardware->mSampleRate);
    } else if (hardware->mSampleRate > 0) verifyFormat(output, generation, hardware->mSampleRate);
    if (changing) {
        if (status || !sameRoute(sg_bound, currentRouteLocked())) retireFormatLocked();
        SGRenderGateOpen(&sg_dspGate);
    }
    if (changed) *changed = clientChanged || hardwareChanged || wasTaken != atomic_load(&output->taken);
    return why;
}

static void markEvent(Output *output) {
    static uint64_t order;
    output->event = (OutputEvent){++order, mach_absolute_time()};
}

static NSString *describe(Output *output) {
    if (!output) return @"none";
    return [NSString stringWithFormat:@"%p (%.0f Hz)", atomic_load(&output->unit), rateOf(&output->client)];
}

static void tellWatchers(void) {
    Output *output = music();
    AudioUnit unit = output ? atomic_load(&output->unit) : NULL;
    for (int i = 0; i < kMaxWatchers; i++) if (sg_watchers[i]) sg_watchers[i](unit);
}

static void applyToFormat(void);

// The output that should carry the processors, Spotify's newest of the best kind: running and connected
// with sound in the last second, then running and connected, then running and fed by Spotify itself, then
// connected but not started, so speed can be chosen before Spotify starts it.
static Output *choose(void) {
    uint64_t now = mach_absolute_time();
    Output *best = NULL;
    int bestRank = -1;
    for (int i = 0; i < kMaxOutputs; i++) {
        Output *output = &sg_outputs[i];
        if (!atomic_load(&output->unit)) continue;
        BOOL connected = atomic_load(&output->source) != NULL, running = atomic_load(&output->running);
        if (!running && !connected) continue;
        BOOL sounds = seconds(now - MAX(atomic_load(&output->loudAt), output->event.at)) < kSilentFor;
        int rank = running * 4 + connected * 2 + (running && connected && sounds);
        if (rank > bestRank || (rank == bestRank && output->event.order > best->event.order)) {
            best = output;
            bestRank = rank;
        }
    }
    Output *previous = music();
    // A paused direct output has no mixer connection to keep it selected. Keep its live pitch unit until handoff.
    return best ?: (previous && sg_dspUnit && sg_bound.output == previous && !sg_bound.pull &&
                    sg_bound.device == atomic_load(&previous->unit) ? previous : NULL);
}

// Hands the processors to the output that should have them; the watchers are told when they moved, or when
// `always` (a start of the music's output, a format change on it).
static void reselect(BOOL always, NSString *why) {
    Output *previous = music(), *next = choose();
    if (next == previous && !always) return;
    if (next != previous) invalidateDSPLocked();
    closeProcessing();
    if (next != previous) {
        if (previous) {
            os_unfair_lock_lock(&sg_clockLock);
            discardPendingNativeLocked(previous);
            os_unfair_lock_unlock(&sg_clockLock);
        }
        // The newest now, so it keeps the processors through a tie with the one it took them from.
        if (next) markEvent(next);
        if (next) atomic_store(&next->sleepStarting, true);
        atomic_store(&sg_music, next);
        bumpControlGen();
        SGLog(@"audio: the processors move from %@ to %@%@", describe(previous), describe(next), why ? [@", " stringByAppendingString:why] : @"");
    }
    resetSourceClassificationIfInterested();
    SGPlayerInvalidateSource();
    tellWatchers();
    openProcessing();
    applyToFormat();
}

static void checkSilence(void) {
    pthread_mutex_lock(&sg_outputsLock);
    if (atomic_load(&multipleRunningOutputs)) reselect(NO, [NSString stringWithFormat:@"its output silent for %.0f s while another has sound", kSilentFor]);
    pthread_mutex_unlock(&sg_outputsLock);
}

static void formatChanged(void *refCon, AudioUnit unit, AudioUnitPropertyID property, AudioUnitScope scope, AudioUnitElement element) {
    if (property != kAudioUnitProperty_StreamFormat || element != 0) return;
    if (scope != kAudioUnitScope_Input && scope != kAudioUnitScope_Output) return;
    // Off the thread setting it: settling may set the unit's connection, which is not done from inside its own listener.
    Output *output = refCon;
    if (atomic_load(&output->unit) != unit) return;
    invalidateFormat(output, unit, 0);
    if (output == music()) SGPlayerInvalidateSource();
    dispatch_async(sg_outputsQueue, ^{
        pthread_mutex_lock(&sg_outputsLock);
        AudioUnit current = atomic_load(&output->unit);
        if (current && (current == unit || !verifiedFormat(output))) {
            AudioStreamBasicDescription client, hardware;
            BOOL changed;
            settle(output, &client, &hardware, &changed, NULL);
            SGLog(@"audio: output %p's format changed: Spotify's side %@, the hardware's %@", unit, formatText(&client), formatText(&hardware));
            if (changed) reselect(output == music(), nil);
            else if (output == music()) applyToFormat();
        }
        pthread_mutex_unlock(&sg_outputsLock);
    });
}

#pragma mark - Spotify's audio thread

// A format or slice Spotify sets on a mixer feeding an output: settled again, the output's own listener
// covering its side.
static void sourceChanged(AudioUnit unit, Output *settled) {
    pthread_mutex_lock(&sg_outputsLock);
    for (int i = 0; i < kMaxOutputs; i++) {
        Output *output = &sg_outputs[i];
        AudioUnit outputUnit = atomic_load(&output->unit);
        if (!outputUnit || output == settled || atomic_load(&output->source) != unit) continue;
        if (output == music()) SGPlayerInvalidateSource();
        dispatch_async(sg_outputsQueue, ^{
            pthread_mutex_lock(&sg_outputsLock);
            AudioStreamBasicDescription client, hardware;
            if (atomic_load(&output->unit) == outputUnit && atomic_load(&output->source) == unit) {
                settle(output, &client, &hardware, NULL, NULL);
                if (output == music()) applyToFormat();
            }
            pthread_mutex_unlock(&sg_outputsLock);
        });
    }
    pthread_mutex_unlock(&sg_outputsLock);
}

static BOOL alreadySet(AudioUnit unit, AudioUnitScope scope, AudioUnitElement element, const void *data, UInt32 size) {
    if (!data || size != sizeof(AudioStreamBasicDescription)) return NO;
    AudioStreamBasicDescription a, b;
    memcpy(&b, data, sizeof b);
    if (AudioUnitGetProperty(unit, kAudioUnitProperty_StreamFormat, scope, element, &a, &size)) return NO;
    return a.mSampleRate == b.mSampleRate && a.mFormatID == b.mFormatID && a.mFormatFlags == b.mFormatFlags &&
        a.mBytesPerPacket == b.mBytesPerPacket && a.mFramesPerPacket == b.mFramesPerPacket &&
        a.mBytesPerFrame == b.mBytesPerFrame && a.mChannelsPerFrame == b.mChannelsPerFrame && a.mBitsPerChannel == b.mBitsPerChannel;
}

static OSStatus setProperty(AudioUnit unit, AudioUnitPropertyID property, AudioUnitScope scope, AudioUnitElement element,
                            const void *data, UInt32 size) {
    if (property != kAudioUnitProperty_MakeConnection || scope != kAudioUnitScope_Input || element != 0 || !data
        || size < sizeof(AudioUnitConnection) || !isRemoteIO(unit)) {
        // Invalidate before applying a format change: Core Audio's listener may arrive later. Even
        // setting the same format conservatively invalidates a prepared source's negotiated contract.
        Output *settled = NULL;
        BOOL format = property == kAudioUnitProperty_StreamFormat;
        if (format) {
            pthread_mutex_lock(&sg_outputsLock);
            Output *current = music();
            if (current && (unit == atomic_load(&current->unit) || unit == atomic_load(&current->source))) {
                SGPlayerInvalidateSource();
                if (!alreadySet(unit, scope, element, data, size)) invalidateFormat(current, NULL, 0);
                settled = current;
            }
        }
        OSStatus status = sg_setProperty(unit, property, scope, element, data, size);
        if (settled) {
            AudioStreamBasicDescription client, hardware;
            BOOL changed;
            settle(settled, &client, &hardware, &changed, NULL);
            if (changed) reselect(YES, nil);
            else applyToFormat();
        }
        if (format) pthread_mutex_unlock(&sg_outputsLock);
        if (status == noErr && (format || property == kAudioUnitProperty_MaximumFramesPerSlice)) sourceChanged(unit, settled);
        return status;
    }
    const AudioUnitConnection *connection = data;
    SGPlayerInvalidateSource();
    pthread_mutex_lock(&sg_outputsLock);
    Output *output = outputFor(unit);
    if (!output) {
        pthread_mutex_unlock(&sg_outputsLock);
        return sg_setProperty(unit, property, scope, element, data, size);
    }
    if (!connection->sourceAudioUnit) {
        if (output == music()) invalidateDSPLocked();
        BOOL wasTaken = atomic_exchange(&output->taken, false);
        atomic_store(&output->source, NULL);
        updateChecking();
        waitFor(output);
        if (wasTaken) {
            AURenderCallbackStruct none = {0};
            sg_setProperty(unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &none, sizeof none);
        }
        SGLog(@"audio: Spotify disconnected output %p", unit);
        OSStatus status = sg_setProperty(unit, property, scope, element, data, size);
        reselect(output == music(), @"its output disconnected");
        pthread_mutex_unlock(&sg_outputsLock);
        return status;
    }
    // A new mixer: the old one's render, if any, ends first, and the new one's time starts at 0.
    BOOL newSource = atomic_load(&output->source) != connection->sourceAudioUnit || output->sourceBus != connection->sourceOutputNumber;
    if (newSource) {
        if (output == music()) invalidateDSPLocked();
        atomic_store(&output->taken, false);
        atomic_store(&output->source, NULL);
        updateChecking();
        waitFor(output);
        output->sourceBus = connection->sourceOutputNumber;
        output->sourceTime = 0;
        atomic_store(&output->source, connection->sourceAudioUnit);
        updateChecking();
    }
    markEvent(output);
    AudioStreamBasicDescription client, hardware;
    // Spotify's connection is made too only when the callback cannot stand in for it.
    BOOL formatChanged;
    OSStatus status;
    NSString *why = settle(output, &client, &hardware, &formatChanged, &status);
    SGLog(@"audio: Spotify connects mixer %p (bus %u) to output %p, %@%@", connection->sourceAudioUnit, (unsigned)connection->sourceOutputNumber,
          unit, formatText(&client), why ? [@"; its own connection kept: " stringByAppendingString:why] : @"; fed through the mod's callback");
    reselect(output == music() && (newSource || formatChanged), @"Spotify connected it last");
    pthread_mutex_unlock(&sg_outputsLock);
    return status;
}

static OSStatus (*sg_startOutput)(AudioUnit unit);

// The silence check, a couple of times a second while two connected outputs run, as choose() only uses sound
// to break ties between connected running outputs. Under sg_outputsLock, after any running or connection change.
static void updateChecking(void) {
    static dispatch_source_t timer;   // kept for good: a source must not be released while suspended
    int contenders = 0;
    for (int i = 0; i < kMaxOutputs; i++) {
        contenders += atomic_load(&sg_outputs[i].unit)
            && atomic_load(&sg_outputs[i].running)
            && atomic_load(&sg_outputs[i].source);
    }
    BOOL checking = contenders > 1;
    if (atomic_exchange(&multipleRunningOutputs, checking) == checking) return;
    setWorkBit(kWorkMetering, checking);
    if (!timer) {
        timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, sg_outputsQueue);
        dispatch_source_set_event_handler(timer, ^{
            checkSilence();
        });
    }
    if (!checking) {
        dispatch_suspend(timer);
        return;
    }
    uint64_t every = (uint64_t)(kCheckEvery * NSEC_PER_SEC);
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, (int64_t)every), every, NSEC_PER_SEC / 10);
    dispatch_resume(timer);
}

static BOOL publishRunning(Output *output) {
    bool running = output->baseRunning;
    for (SGRunCall *p = output->pending; !running && p; p = p->next) running = p->isStart;
    if (atomic_exchange(&output->running, running) == running) return NO;
    updateChecking();
    return YES;
}

static void checkOutputRunning(Output *output, AudioUnit unit, uint64_t unitGen) {
    pthread_mutex_lock(&sg_outputsLock);
    if (!sg_observesDisposal || atomic_load(&output->unit) != unit || atomic_load(&output->unitGeneration) != unitGen) {
        pthread_mutex_unlock(&sg_outputsLock);
        return;
    }
    if (output->pending) {
        output->runningCheckDeferred = YES;
        pthread_mutex_unlock(&sg_outputsLock);
        return;
    }
    UInt32 live = 0, size = sizeof live;
    OSStatus status = AudioUnitGetProperty(unit, kAudioOutputUnitProperty_IsRunning, kAudioUnitScope_Global, 0, &live, &size);
    if (status != noErr || size != sizeof live) {
        pthread_mutex_unlock(&sg_outputsLock);
        return;
    }
    bool isRunning = live != 0;
    if (output->baseRunning != isRunning) {
        output->baseRunning = isRunning;
        if (isRunning) {
            markEvent(output);
            atomic_store(&output->sleepStarting, true);
            bumpControlGen();
        }
        if (publishRunning(output)) {
            reselect(music() == output, isRunning ? @"its output resumed" : @"its output is no longer running");
            if (!isRunning)
                SGLog(@"audio: output %p is no longer running (Spotify's side %.0f Hz); the processors are on %@",
                      unit, rateOf(&output->client), describe(music()));
        }
    }
    pthread_mutex_unlock(&sg_outputsLock);
}

static void runningChanged(void *refCon, AudioUnit unit, AudioUnitPropertyID property, AudioUnitScope scope, AudioUnitElement element) {
    if (property != kAudioOutputUnitProperty_IsRunning || scope != kAudioUnitScope_Global || element != 0) return;
    Output *output = refCon;
    if (atomic_load(&output->unit) != unit) return;
    uint64_t unitGen = atomic_load(&output->unitGeneration);
    dispatch_async(sg_outputsQueue, ^{
        checkOutputRunning(output, unit, unitGen);
    });
}

static void admitRun(Output *output, SGRunCall *call) {
    call->next = output->pending;
    output->pending = call;
    if (call->isStart) {
        call->priorEvent = output->event;
        publishRunning(output);
    }
}

static void finishRun(Output *output, SGRunCall *call, OSStatus status) {
    pthread_mutex_lock(&sg_outputsLock);
    SGRunCall **link = &output->pending;
    OutputEvent *event = &output->event;
    while (*link && *link != call) {
        // A newer start holds the prior event that would become visible if it failed.
        if ((*link)->isStart) event = &(*link)->priorEvent;
        link = &(*link)->next;
    }
    if (*link) {
        uint64_t order = output->event.order;
        SGRunCall *keep = status == noErr ? NULL : call->next;
        if (status == noErr) output->baseRunning = call->isStart;
        // Failed starts and starts superseded by a stop lose their marks, not later connections or handoffs.
        if (status != noErr || !call->isStart) {
            for (SGRunCall *p = call; p != keep; p = p->next) {
                if (p->isStart && event->order == p->markedOrder) *event = p->priorEvent;
            }
        }
        *link = keep;
        if (publishRunning(output) || output->event.order != order) {
            reselect(music() == output, call->isStart ? @"its starts settled" : @"its output stopped");
            if (!call->isStart && status == noErr)
                SGLog(@"audio: output %p stopped (Spotify's side %.0f Hz); the processors are on %@", atomic_load(&output->unit), rateOf(&output->client), describe(music()));
        }
    }
    AudioUnit deferredUnit = NULL;
    uint64_t deferredGen = 0;
    if (!output->pending && output->runningCheckDeferred) {
        output->runningCheckDeferred = NO;
        deferredUnit = atomic_load(&output->unit);
        deferredGen = atomic_load(&output->unitGeneration);
    }
    pthread_mutex_unlock(&sg_outputsLock);
    if (deferredUnit) {
        dispatch_async(sg_outputsQueue, ^{
            checkOutputRunning(output, deferredUnit, deferredGen);
        });
    }
}

static OSStatus startOutput(AudioUnit unit) {
    if (!isRemoteIO(unit)) return sg_startOutput(unit);
    pthread_mutex_lock(&sg_outputsLock);
    Output *output = outputFor(unit);
    SGRunCall call = {.isStart = true};
    if (output) {
        admitRun(output, &call);
        AudioStreamBasicDescription client, hardware;
        NSString *why = settle(output, &client, &hardware, NULL, NULL);
        markEvent(output);
        atomic_store(&output->sleepStarting, true);
        bumpControlGen();
        output->notifyAttempted = YES;
        if (!output->notified) output->notified = AudioUnitAddRenderNotify(unit, rendered, output) == noErr;
        if (!output->listened)
            output->listened = AudioUnitAddPropertyListener(unit, kAudioUnitProperty_StreamFormat, formatChanged, output) == noErr;
        if (sg_observesDisposal && !output->runningListened)
            output->runningListened = AudioUnitAddPropertyListener(unit, kAudioOutputUnitProperty_IsRunning, runningChanged, output) == noErr;
        // Every start of the music's output is told, so what holds sound from before the pause starts over.
        reselect(music() == output, @"Spotify started it last");
        call.markedOrder = output->event.order;
        AudioUnit source = atomic_load(&output->source);
        SGLog(@"audio: output %p started: Spotify's side %@, the hardware's %@, %@; the processors are on %@", unit, formatText(&client),
              formatText(&hardware), !source ? @"fed by Spotify itself" : why ? [NSString stringWithFormat:@"mixer %p through Spotify's connection (%@)", source, why]
              : [NSString stringWithFormat:@"mixer %p through the mod's callback", source], music() == output ? @"this one" : describe(music()));
    }
    pthread_mutex_unlock(&sg_outputsLock);
    OSStatus status = sg_startOutput(unit);
    if (output) finishRun(output, &call, status);
    return status;
}

static OSStatus (*sg_stopOutput)(AudioUnit unit);

static OSStatus stopOutput(AudioUnit unit) {
    pthread_mutex_lock(&sg_outputsLock);
    Output *output = outputOf(unit);
    SGRunCall call = {.isStart = false};
    if (output) {
        admitRun(output, &call);
        if (output == music()) SGPlayerInvalidateSource();
    }
    pthread_mutex_unlock(&sg_outputsLock);
    OSStatus status = sg_stopOutput(unit);
    if (output) finishRun(output, &call, status);
    return status;
}

static OSStatus (*sg_dispose)(AudioComponentInstance unit);

// Every output fed by the unit loses it, and the unit's own output is forgotten, before it goes; renders in
// progress end first.
static OSStatus disposeUnit(AudioComponentInstance unit) {
    SGPlayerInvalidateSource();
    pthread_mutex_lock(&sg_outputsLock);
    BOOL changed = NO, selected = NO;
    for (int i = 0; i < kMaxOutputs; i++) {
        Output *output = &sg_outputs[i];
        AudioUnit outputUnit = atomic_load(&output->unit);
        if (!outputUnit) continue;
        if (outputUnit == unit) {
            if (output == music()) { invalidateDSPLocked(); selected = YES; }
            output->pending = NULL;
            output->runningCheckDeferred = NO;
            output->baseRunning = false;
            publishRunning(output);
            atomic_store(&output->source, NULL);
            updateChecking();
            waitFor(output);
            atomic_fetch_add(&output->unitGeneration, 1);
            atomic_store(&output->unit, NULL);
            if (output != music()) {
                os_unfair_lock_lock(&sg_clockLock);
                discardPendingNativeLocked(output);
                os_unfair_lock_unlock(&sg_clockLock);
            }
            SGLog(@"audio: output %p disposed (Spotify's side %.0f Hz)", unit, rateOf(&output->client));
            changed = YES;
        } else if (atomic_load(&output->source) == unit) {
            if (output == music()) { invalidateDSPLocked(); selected = YES; }
            atomic_store(&output->source, NULL);
            updateChecking();
            waitFor(output);
            SGLog(@"audio: mixer %p disposed, output %p plays silence until Spotify connects another", unit, outputUnit);
            changed = YES;
        }
    }
    if (changed) {
        reselect(selected, @"a unit disposed");
    }
    // Under the lock, so its slot is not used again while its last render may still be running.
    OSStatus status = sg_dispose(unit);
    pthread_mutex_unlock(&sg_outputsLock);
    return status;
}

#pragma mark - engaging the unit

static PitchRoute currentRouteLocked(void) {
    Output *output = music();
    if (!output) return (PitchRoute){0};
    BOOL pull = atomic_load(&output->taken);
    Format *format = pull ? &output->client : &output->hardware;
    return pitchRoute(output, pull, rateOf(format), atomic_load(&format->channels), atomic_load(&format->bytes), atomic_load(&format->flags));
}

static BOOL sameRoute(PitchRoute a, PitchRoute b) {
    return a.output == b.output && a.device == b.device && a.source == b.source && a.rate == b.rate &&
        a.channels == b.channels && a.bytes == b.bytes && a.flags == b.flags && a.bus == b.bus && a.pull == b.pull;
}

static BOOL usableFormat(PitchRoute r) {
    return r.device && isfinite(r.rate) && r.rate > 0 && r.channels && r.channels <= kSGTimePitchMaxChannels &&
        (r.pull ? r.source && r.bytes == sizeof(float) && (r.flags & kAudioFormatFlagIsFloat) &&
                  (r.flags & kAudioFormatFlagIsNonInterleaved) : shiftsSampleWidth(r.bytes));
}

static void closeDSP(void) {
    SGRenderGateClose(&sg_dspGate);
    while (!SGRenderGateIdle(&sg_dspGate)) usleep(100);
}

static void syncDSPWorkLocked(void) {
    setWorkBit(kWorkFeedPitch, sg_dspUnit && sg_bound.pull);
    setWorkBit(kWorkPostPitch, sg_dspUnit && !sg_bound.pull);
}

static void retireLocked(void) {
    SGTimePitchFree(sg_dspUnit);
    sg_dspUnit = NULL;
    sg_bound = (PitchRoute){0};
    sg_realized = Bypassed;
    syncDSPWorkLocked();
    ++sg_revision;
}

#pragma mark - the calls

double SGPlayerSpeed(void) {
    pthread_mutex_lock(&sg_outputsLock);
    float value = sg_accepted.speed;
    pthread_mutex_unlock(&sg_outputsLock);
    return value;
}

BOOL SGPlayerSpeedAllowed(void) {
    pthread_mutex_lock(&sg_outputsLock);
    PitchRoute route = currentRouteLocked();
    BOOL allowed = route.pull && usableFormat(route) && verifiedFormat(route.output);
    pthread_mutex_unlock(&sg_outputsLock);
    return allowed;
}

// The position Spotify counted in the last -position on this thread, before the own clock and before Sing's lead.
@interface SGPitchAnchor : NSObject {
@public
    double raw, played, lead, held, stamp;
    NSString *track;
    uint64_t generation;
}
@end
@implementation SGPitchAnchor
@end
static _Thread_local SGPitchAnchor *__unsafe_unretained sg_sampling;

// The own clock (see the top), in what is heard: `on` while it counts, from `position` song seconds heard when
// `played` was playedSeconds() and Sing held `lead` ahead, for `track`. `armed` takes the first report stamped at or
// after `notBefore` as its start. What it hands back is in Spotify's terms, a report's own lead on top, which Sing's
// -position (outside this one) takes off again: a report after the lead was built carries all of it, one before it none.
static struct {
    BOOL on, armed;
    CFAbsoluteTime notBefore;
    double position, played, lead;
} sg_clock;

// Sing's -position asks [self position] again for the raw one, and its readers below may too, so this hook may run
// inside itself; only the outer one corrects.
static _Thread_local BOOL sg_correcting;

// Sing's lead (Shared/Sing): what it holds ahead now, and a report's correction. 0 without Sing.
static SGPlayerHeldLead sg_heldLead;
static SGPlayerLeadOf sg_leadOf;

void SGPlayerSetLeadReaders(SGPlayerHeldLead held, SGPlayerLeadOf of) {
    sg_heldLead = held;
    sg_leadOf = of;
}

static double heldLeadNow(void) {
    return sg_heldLead ? sg_heldLead() : 0;
}

static double leadOfState(SPTPlayerState *state) {
    if (!sg_leadOf || !state) return 0;
    BOOL was = sg_correcting;
    sg_correcting = YES;
    double lead = sg_leadOf(state);
    sg_correcting = was;
    return lead;
}
// The newest report seen, to tell a seek from elsewhere (another device over Connect) by its position: one
// further than kSeekGap from where the report before would be by then, both made since the speed last changed
// (sg_speedChangedAt). A false stall moves it 1.2 s at most.
static struct {
    CFAbsoluteTime stamp;
    double asOf, speed;
} sg_lastReport;
static CFAbsoluteTime sg_speedChangedAt;
static const double kSeekGap = 3;
static NSString *sg_clockTrack;
static atomic_uint_fast64_t sg_clockGeneration;
static atomic_bool sg_remoteClock;

static NSString *trackOf(SPTPlayerState *state) {
    return [state.track.URI description];
}

static int sg_clockProvisional;

static void syncClockWorkLocked(void) {
    if (sg_clock.on || sg_clock.armed || sg_clockProvisional > 0)
        atomic_fetch_or_explicit(&sg_workMask, kWorkClock, memory_order_seq_cst);
    else
        atomic_fetch_and_explicit(&sg_workMask, ~kWorkClock, memory_order_seq_cst);
}

// Away from 1x, Spotify's next report from now starts the own clock over.
static void clockDiscontinuityLocked(void) {
    for (int i = 0; i < kMaxOutputs; ++i) discardPendingNativeLocked(&sg_outputs[i]);
    ++sg_clockGeneration;
}

static void rearmClockLocked(void) {
    clockDiscontinuityLocked();
    sg_clock = (typeof(sg_clock)){.armed = !sg_remoteClock && loadFloat(&sg_speedBits) != 1, .notBefore = CFAbsoluteTimeGetCurrent()};
    syncClockWorkLocked();
}

static void rearmClock(void) {
    os_unfair_lock_lock(&sg_clockLock);
    rearmClockLocked();
    os_unfair_lock_unlock(&sg_clockLock);
}

static SGPitchAnchor *sampleAnchor(void) {
    SGPitchAnchor *a = [SGPitchAnchor new];
    os_unfair_lock_lock(&sg_clockLock);
    a->generation = sg_clockGeneration;
    os_unfair_lock_unlock(&sg_clockLock);
    a->raw = -1;
    SPTPlayerState *state = SGPlayerState();
    sg_sampling = a;
    [state position];
    sg_sampling = nil;
    a->track = trackOf(state);
    a->stamp = state.timestamp.timeIntervalSinceReferenceDate;
    a->lead = leadOfState(state);
    a->held = heldLeadNow();
    return a;
}

static BOOL publishClockLocked(SGPitchAnchor *anchor, BOOL releaseProvisional) {
    float rate = sg_dspUnit ? sg_verified.speed : 1;
    os_unfair_lock_lock(&sg_clockLock);
    BOOL changed = rate != loadFloat(&sg_speedBits);
    if (changed) {
        BOOL invalidated = anchor && anchor->generation != sg_clockGeneration;
        if (rate != 1 && (!sg_clock.on || invalidated || (anchor && ![anchor->track isEqual:sg_clockTrack]))) {
            if (anchor && anchor->raw >= 0 && !invalidated && anchor->stamp >= sg_clock.notBefore) {
                sg_clock = (typeof(sg_clock)){.on = YES, .position = anchor->raw - anchor->lead,
                    .played = anchor->played, .lead = anchor->held};
                sg_clockTrack = anchor->track;
            } else {
                sg_clock = (typeof(sg_clock)){.armed = YES, .notBefore = CFAbsoluteTimeGetCurrent()};
            }
        } else if (rate == 1 && !sg_clock.on) {
            sg_clock = (typeof(sg_clock)){.notBefore = sg_clock.notBefore};
        }
        ++sg_clockGeneration;
        sg_speedChangedAt = CFAbsoluteTimeGetCurrent();
        storeFloat(&sg_speedBits, rate);
    }
    if (releaseProvisional) --sg_clockProvisional;
    syncClockWorkLocked();
    os_unfair_lock_unlock(&sg_clockLock);
    return changed;
}

static void speedChanged(void) {
    SGMixerLimitSetSpeed(loadFloat(&sg_speedBits));
    [NSNotificationCenter.defaultCenter postNotificationName:SGPlayerSpeedDidChangeNotification object:nil];
}

static BOOL sg_rateNoticePending;
static void retireFormatLocked(void) {
    retireLocked();
    sg_rateNoticePending |= publishClockLocked(nil, NO);
}

static void invalidateDSPLocked(void) {
    closeDSP();
    retireFormatLocked();
    SGRenderGateOpen(&sg_dspGate);
}

static void endGrace(uint64_t revision, PitchRoute route, PitchTuple intent) {
    pthread_mutex_lock(&sg_outputsLock);
    if (revision == sg_revision && sg_realized == NeutralGrace && sg_verified.speed == 1 && sg_verified.pitch == 0 &&
        sg_accepted.speed == intent.speed && sg_accepted.pitch == intent.pitch && sg_accepted.follows == intent.follows &&
        sameRoute(route, currentRouteLocked())) {
        closeDSP();
        retireLocked();
        SGRenderGateOpen(&sg_dspGate);
    }
    pthread_mutex_unlock(&sg_outputsLock);
}

typedef enum { SpeedEdit, PitchRestore, PitchEdit, FollowsEdit, Reconcile, Seek } PitchAction;
typedef enum { Rejected, Applied, DeferredManualPitch, AwaitSeekReturn } PitchResult;
static NSUInteger sg_seeksAwaitingReturn;

static SGRateResult program(SGTimePitch *unit, PitchTuple tuple, BOOL forceReset, BOOL *attemptedReset) {
    SGRateResult result = SGTimePitchSetRate(unit, tuple.speed);
    if (result != SGRateApplied) return result;
    if (!SGTimePitchSetSemitones(unit, tuple.pitch)) return SGRateRejected;
    SGTimePitchSetFollows(unit, tuple.follows);
    if (forceReset || SGTimePitchSwitchPending(unit)) {
        *attemptedReset = YES;
        if (!SGTimePitchReset(unit)) return SGRateRejected;
    }
    return SGRateApplied;
}

static PitchResult realizeLocked(PitchAction action, PitchTuple candidate) {
    if (sg_seeksAwaitingReturn) {
        if (action != Seek) return Rejected;
        ++sg_seeksAwaitingReturn;
        return AwaitSeekReturn;
    }
    PitchRoute route = currentRouteLocked();
    BOOL formatOK = usableFormat(route);
    BOOL ready = formatOK && (route.pull || route.output->notified);
    BOOL verified = !route.output || verifiedFormat(route.output);
    PitchTuple physical = candidate;
    if (!route.pull) physical.speed = 1;
    BOOL neutral = physical.speed == 1 && physical.pitch == 0;
    if (action == Seek) {
        if (!neutral && ready && verified && sg_dspUnit && sameRoute(route, sg_bound) && SGTimePitchReset(sg_dspUnit)) return Applied;
        retireLocked();
        if (candidate.speed == 1 && candidate.pitch == 0) return Applied;
        ++sg_seeksAwaitingReturn;
        return AwaitSeekReturn;
    }
    if (!verified) return Rejected;
    if (sg_dspUnit && !sameRoute(route, sg_bound)) retireLocked();
    if (!ready && sg_dspUnit) retireLocked();
    if (action == SpeedEdit && !route.pull) return Rejected;
    if (!ready) {
        if (action == FollowsEdit) return Applied;
        if (action == PitchEdit && sg_reachable && (!route.output || (!route.pull && !route.output->notifyAttempted &&
            !atomic_load(&route.output->running) && (formatOK || !atomic_load(&route.output->hardware.known))))) return DeferredManualPitch;
        return Rejected;
    }
    if (neutral && (!sg_dspUnit || (route.pull && physical.follows && !SGTimePitchHasVarispeed(sg_dspUnit)))) {
        retireLocked();
        return Applied;
    }
    if (neutral && sg_realized == NeutralGrace && physical.follows == sg_verified.follows &&
        candidate.speed == sg_accepted.speed && candidate.pitch == sg_accepted.pitch) return Applied;
    SGTimePitch *unit = sg_dspUnit ?: SGTimePitchCreate(route.rate, route.channels, route.pull ? pullForUnit : NULL, NULL);
    if (!unit) return Rejected;
    BOOL reset = NO;
    SGRateResult status = program(unit, physical, !sg_dspUnit, &reset);
    if (status != SGRateApplied) {
        if (!sg_dspUnit) SGTimePitchFree(unit);
        else if (neutral || status == SGRateUncertain || program(unit, sg_verified, reset, &reset) != SGRateApplied ||
                 SGTimePitchUsesVarispeed(unit) != sg_verifiedVarispeed)
            retireLocked();
        return neutral ? Applied : Rejected;
    }
    sg_bound = route;
    sg_verified = physical;
    sg_verifiedVarispeed = SGTimePitchUsesVarispeed(unit);
    sg_dspUnit = unit;
    sg_realized = neutral ? NeutralGrace : Active;
    syncDSPWorkLocked();
    uint64_t revision = ++sg_revision;
    if (neutral) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kOffAfter * NSEC_PER_SEC)),
        dispatch_get_main_queue(), ^{ endGrace(revision, route, candidate); });
    return Applied;
}

static PitchResult transact(PitchAction action, float value) {
    SGPitchAnchor *anchor = nil;
    BOOL provisionalClock = action != Seek && loadFloat(&sg_speedBits) == 1 && (action == SpeedEdit ? value : SGPlayerSpeed()) != 1;
    if (provisionalClock) {
        os_unfair_lock_lock(&sg_clockLock);
        ++sg_clockProvisional;
        syncClockWorkLocked();
        os_unfair_lock_unlock(&sg_clockLock);
        anchor = sampleAnchor();
    }
    pthread_mutex_lock(&sg_outputsLock);
    PitchTuple candidate = sg_accepted;
    if (action == Reconcile && sg_dspUnit && sameRoute(sg_bound, currentRouteLocked()) && verifiedFormat(sg_bound.output)) {
        // The published unit already realizes the accepted tuple. A start or slice change needs no DSP gap.
        BOOL changed = sg_rateNoticePending;
        sg_rateNoticePending = NO;
        if (provisionalClock) {
            os_unfair_lock_lock(&sg_clockLock);
            --sg_clockProvisional;
            syncClockWorkLocked();
            os_unfair_lock_unlock(&sg_clockLock);
        }
        pthread_mutex_unlock(&sg_outputsLock);
        if (changed) speedChanged();
        return Applied;
    }
    if (action == SpeedEdit) candidate.speed = value;
    if (action == PitchEdit || action == PitchRestore) candidate.pitch = value;
    if (action == FollowsEdit) candidate.follows = value != 0;
    closeDSP();
    if (action == Seek) rearmClock();
    Output *output = music();
    FormatIngress formatGen = output ? atomic_load(&output->formatIngress) : 0;
    PitchResult result = realizeLocked(action, candidate);
    if (output && atomic_load(&output->formatIngress) != formatGen) {
        retireLocked();
        if (action != Seek) result = Rejected;
        else if (result == Applied && (candidate.speed != 1 || candidate.pitch != 0)) {
            ++sg_seeksAwaitingReturn;
            result = AwaitSeekReturn;
        }
    }
    if (result == Applied || result == DeferredManualPitch) {
        sg_accepted = candidate;
        storeFloat(&sg_semitoneBits, candidate.pitch);
    }
    BOOL changed = publishClockLocked(anchor, provisionalClock) || sg_rateNoticePending;
    sg_rateNoticePending = NO;
    SGRenderGateOpen(&sg_dspGate);
    pthread_mutex_unlock(&sg_outputsLock);
    if (changed) {
        if (NSThread.isMainThread) speedChanged();
        else dispatch_async(dispatch_get_main_queue(), ^{ speedChanged(); });
    }
    return result;
}

static BOOL handBack(void) { return transact(Seek, 0) == AwaitSeekReturn; }

static void seekReturned(BOOL needsRecovery) {
    if (!needsRecovery) return;
    pthread_mutex_lock(&sg_outputsLock);
    BOOL ready = --sg_seeksAwaitingReturn == 0;
    pthread_mutex_unlock(&sg_outputsLock);
    if (ready) applyToFormat();
}

static void applyToFormat(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        transact(Reconcile, 0);
        [NSNotificationCenter.defaultCenter postNotificationName:SGSpeedPitchOutputReady object:nil];
    });
}

BOOL SGTrySetPlayerSpeed(double speed) {
    return transact(SpeedEdit, (float)speed) == Applied;
}

void SGSetPlayerSpeed(double speed) {
    SGTrySetPlayerSpeed(speed);
}

float SGPlayerPitch(void) {
    return loadFloat(&sg_semitoneBits);
}

BOOL SGTrySetPlayerPitch(float semitones) {
    return transact(PitchRestore, semitones) == Applied;
}

BOOL SGAcceptManualPlayerPitch(float semitones) {
    return transact(PitchEdit, semitones) != Rejected;
}

void SGSetPlayerPitch(float semitones) {
    SGAcceptManualPlayerPitch(semitones);
}

BOOL SGPlayerPitchFollowsSpeed(void) {
    pthread_mutex_lock(&sg_outputsLock);
    BOOL follows = sg_accepted.follows;
    pthread_mutex_unlock(&sg_outputsLock);
    return follows;
}

BOOL SGSetPlayerPitchFollowsSpeed(BOOL follows) {
    if (transact(FollowsEdit, follows) != Applied) return NO;
    SGSetEnabled(SGKeyPitchFollowsSpeed, follows);
    SGSpeedPitchSongValuesChanged(@"follows");
    return YES;
}

BOOL SGPlayerPitchAvailable(void) {
    return sg_reachable || tapped();
}

void SGPlayerSetGain(float gain) {
    if (!sg_reachable) {
        static int logged;
        if (logged++ < 1) SGLog(@"audio: Spotify's output was not reached, the gain cannot apply");
    }
    unsigned bits = SGOutputBits(fmaxf(0, fminf(gain, 1)));
    if (atomic_exchange(&sg_sleepLevelBits, bits) != bits) bumpControlGen();
}

void SGPlayerSetHoldMuted(BOOL muted) {
    os_unfair_lock_lock(&sg_muteLock);
    if (muted) {
        atomic_store_explicit(&sg_holdMuted, true, memory_order_release);
        setWorkBit(kWorkHoldMute, YES);
    } else {
        setWorkBit(kWorkHoldMute, NO);
        atomic_store_explicit(&sg_holdMuted, false, memory_order_release);
    }
    os_unfair_lock_unlock(&sg_muteLock);
}

AudioUnit SGPlayerMusicOutput(void) {
    Output *output = music();
    return output ? atomic_load(&output->unit) : NULL;
}

BOOL SGPlayerMusicOutputRunning(void) {
    Output *output = music();
    return output && atomic_load(&output->running);
}

BOOL SGPlayerMusicClientFormat(AudioStreamBasicDescription *format) {
    pthread_mutex_lock(&sg_outputsLock);
    AudioUnit unit = SGPlayerMusicOutput();
    UInt32 size = sizeof *format;
    BOOL read = unit && AudioUnitGetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, format, &size) == noErr;
    pthread_mutex_unlock(&sg_outputsLock);
    return read;
}

// Inline hooks see framework and tweak calls too. Until the complete lifecycle is installed,
// even Spotify calls pass through; a partially installed hook must not acquire an output.
// MSHookFunction may patch before returning its trampoline. During that window the operation
// fails explicitly: no wait, no false success and no call to the now-patched symbol (recursion).
static atomic_bool sg_inlineReady;
#define SG_INLINE_SPOTIFY (atomic_load_explicit(&sg_inlineReady, memory_order_acquire) && \
                          SGCalledFromMainExecutable(__builtin_return_address(0)))

static OSStatus inlineSetProperty(AudioUnit, AudioUnitPropertyID, AudioUnitScope, AudioUnitElement, const void *, UInt32);
static OSStatus inlineStartOutput(AudioUnit);
static OSStatus inlineStopOutput(AudioUnit);
static OSStatus inlineDisposeUnit(AudioComponentInstance);
enum { kInlineStop, kInlineDispose, kInlineStart, kInlineProperty };
static SGInlineHook sg_inlineHooks[] = {
    {.function = (void *)AudioOutputUnitStop, .replacement = (void *)inlineStopOutput, .original = (void **)&sg_stopOutput},
    {.function = (void *)AudioComponentInstanceDispose, .replacement = (void *)inlineDisposeUnit, .original = (void **)&sg_dispose},
    {.function = (void *)AudioOutputUnitStart, .replacement = (void *)inlineStartOutput, .original = (void **)&sg_startOutput},
    {.function = (void *)AudioUnitSetProperty, .replacement = (void *)inlineSetProperty, .original = (void **)&sg_setProperty},
};

static OSStatus inlineSetProperty(AudioUnit unit, AudioUnitPropertyID property, AudioUnitScope scope,
                                  AudioUnitElement element, const void *data, UInt32 size) {
    SG_AUDIO_INLINE_ORIGINAL(original, &sg_inlineHooks[kInlineProperty], __typeof__(sg_setProperty));
    return SG_INLINE_SPOTIFY ? setProperty(unit, property, scope, element, data, size)
                            : original(unit, property, scope, element, data, size);
}

static OSStatus inlineStartOutput(AudioUnit unit) {
    SG_AUDIO_INLINE_ORIGINAL(original, &sg_inlineHooks[kInlineStart], __typeof__(sg_startOutput));
    return SG_INLINE_SPOTIFY ? startOutput(unit) : original(unit);
}

static OSStatus inlineStopOutput(AudioUnit unit) {
    SG_AUDIO_INLINE_ORIGINAL(original, &sg_inlineHooks[kInlineStop], __typeof__(sg_stopOutput));
    return SG_INLINE_SPOTIFY ? stopOutput(unit) : original(unit);
}

static OSStatus inlineDisposeUnit(AudioComponentInstance unit) {
    SG_AUDIO_INLINE_ORIGINAL(original, &sg_inlineHooks[kInlineDispose], __typeof__(sg_dispose));
    return SG_INLINE_SPOTIFY ? disposeUnit(unit) : original(unit);
}

static BOOL hookInline(void) {
    if (!SGHookFunctionsInline(sg_inlineHooks, kInlineProperty)) return NO;
    SGHookFunctionInline(&sg_inlineHooks[kInlineProperty]);
    atomic_store_explicit(&sg_inlineReady, true, memory_order_release);
    SGLog(@"audio: Spotify's output reached through the jailbreak's hooks (speed %@)", sg_setProperty ? @"too" : @"not");
    return YES;
}

// Synchronous launch installation, not lazy playback work: our unconditional %ctor calls this
// before %init. AudioEffects and Sing may get here first through SGPlayerWatchMusicOutput.
// Music Haptics registers a demand watcher only while listening.
// Supported launch injection therefore precedes Spotify's output creation/start: there is no
// live Spotify Stop/Dispose to lose during trampoline publication. The error guard is only a
// last resort for foreign callers; late injection into an already-playing process is unsupported.
static void rebind(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        mach_timebase_info_data_t timebase;
        mach_timebase_info(&timebase);
        sg_secondsPerTick = (double)timebase.numer / timebase.denom / 1e9;
        sg_outputsQueue = dispatch_queue_create("spotifyglass.outputs", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));
        // Choose one installation mechanism, so a writable speed slot cannot take over before
        // a read-only lifecycle slot fails. Non-jailbroken installs keep the original rebind path.
        if (SGJailbroken()) {
            sg_reachable = hookInline();
            sg_observesDisposal = sg_reachable; // disposal is one of the required lifecycle hooks
            if (!sg_reachable) SGLog(@"audio: the jailbreak's output hooks did not all take, its output cannot be reached");
            else if (!sg_setProperty) SGLog(@"redesign speed: AudioUnitSetProperty could not be hooked, the menu offers pitch only");
            else SGMixerLimitInstall();
            return;
        }
        if (!SGRebindImport("AudioUnitSetProperty", setProperty, (void **)&sg_setProperty) || !sg_setProperty) {
            sg_setProperty = NULL;
            SGLog(@"redesign speed: Spotify does not import AudioUnitSetProperty, the menu offers pitch only");
        }
        sg_reachable = SGRebindImport("AudioOutputUnitStart", startOutput, (void **)&sg_startOutput) && sg_startOutput;
        if (!sg_reachable) {
            SGLog(@"audio: Spotify does not import AudioOutputUnitStart, its output cannot be reached");
            return;
        }
        if (!SGRebindImport("AudioOutputUnitStop", stopOutput, (void **)&sg_stopOutput) || !sg_stopOutput) sg_stopOutput = AudioOutputUnitStop;
        sg_observesDisposal = SGRebindImport("AudioComponentInstanceDispose", disposeUnit, (void **)&sg_dispose) && sg_dispose;
        if (!sg_observesDisposal) {
            sg_dispose = AudioComponentInstanceDispose;
            SGLog(@"audio: Spotify does not import AudioComponentInstanceDispose, a disposed output is not seen");
        }
        if (sg_setProperty) SGMixerLimitInstall();
    });
}

static BOOL setWatcher(SGPlayerOutputWatcher watcher, BOOL on, BOOL replay) {
    if (!watcher) return NO;
    rebind();
    // A demand watcher retains its unit to detach the render notify later.
    if (!sg_reachable || (replay && !sg_observesDisposal)) return NO;
    pthread_mutex_lock(&sg_outputsLock);
    int slot = -1;
    for (int i = 0; i < kMaxWatchers; i++) {
        if (sg_watchers[i] == watcher) { slot = i; break; }
        if (on && slot < 0 && !sg_watchers[i]) slot = i;
    }
    if (slot >= 0) {
        sg_watchers[slot] = on ? watcher : NULL;
        // A screen can open mid-song. Its first/last callback needs the same unit
        // lifetime guarantee as a route-change callback, not an unlocked snapshot.
        if (replay) watcher(on ? SGPlayerMusicOutput() : NULL);
    }
    pthread_mutex_unlock(&sg_outputsLock);
    return slot >= 0;
}

BOOL SGPlayerWatchMusicOutput(SGPlayerOutputWatcher watcher) {
    return setWatcher(watcher, YES, NO);
}

BOOL SGPlayerSetDemandWatcher(SGPlayerOutputWatcher watcher, BOOL on) {
    return setWatcher(watcher, on, YES);
}

#pragma mark - Spotify's clock


%hook SPTPlayerState
- (double)playbackSpeed {
    double speed = %orig;
    if (atomic_load(&sg_remoteClock)) return speed;
    float ours = loadFloat(&sg_speedBits);
    return ours > 0 && ours != 1 ? speed * ours : speed;
}

- (double)position {
    if (sg_correcting) return %orig;
    uint64_t generation = atomic_load(&sg_clockGeneration);
    sg_correcting = YES;
    double position = %orig;
    sg_correcting = NO;
    if (sg_sampling) {
        sg_sampling->raw = position;
        sg_sampling->played = playedSeconds();
        return position;
    }
    if (position < 0 || atomic_load(&sg_remoteClock)) return position;
    CFAbsoluteTime stamp = self.timestamp.timeIntervalSinceReferenceDate;
    if (!(atomic_load(&sg_workMask) & kWorkClock)) {
        os_unfair_lock_lock(&sg_clockLock);
        BOOL alreadySeen = !sg_clock.on && !sg_clock.armed && stamp <= sg_lastReport.stamp;
        os_unfair_lock_unlock(&sg_clockLock);
        if (alreadySeen) return position;
    }
    // Spotify's own, from the position it counted: Sing's positionAsOfTimestamp has its lead taken off, which
    // turning Sing on or off would show as a seek.
    double speed = self.isPaused ? 0 : self.playbackSpeed, asOf = position - (CFAbsoluteTimeGetCurrent() - stamp) * speed;
    NSString *track = nil;
    double lead = 0, held = 0, played = 0;
    os_unfair_lock_lock(&sg_clockLock);
    if (generation != sg_clockGeneration) {
        os_unfair_lock_unlock(&sg_clockLock);
        return position;
    }
    // Keep the lock on the idle path: a newly started clock must never see an unread track.
    // Only the active path needs Spotify and Sing's readers, which may reenter this hook.
    if (sg_clock.on || sg_clock.armed) {
        os_unfair_lock_unlock(&sg_clockLock);
        track = trackOf(self);
        lead = leadOfState(self);
        held = heldLeadNow();
        os_unfair_lock_lock(&sg_clockLock);
        if (generation != sg_clockGeneration) {
            os_unfair_lock_unlock(&sg_clockLock);
            return position;
        }
        played = playedSecondsLocked();
    }
    BOOL seeked = NO;
    if (stamp > sg_lastReport.stamp) {
        if (sg_lastReport.stamp > sg_speedChangedAt) seeked = fabs(asOf - (sg_lastReport.asOf + (stamp - sg_lastReport.stamp) * sg_lastReport.speed)) > kSeekGap;
        sg_lastReport = (typeof(sg_lastReport)){stamp, asOf, speed};
    }
    BOOL seekedAway = sg_clock.on && seeked;
    if (seeked && !sg_clock.on) ++sg_clockGeneration;
    if (seekedAway || (sg_clock.on && ![track isEqualToString:sg_clockTrack])) {
        clockDiscontinuityLocked();
        sg_clock = (typeof(sg_clock)){.armed = loadFloat(&sg_speedBits) != 1};
        syncClockWorkLocked();
    }
    if (!sg_clock.on && sg_clock.armed && stamp >= sg_clock.notBefore) {
        sg_clock = (typeof(sg_clock)){.on = YES, .position = position - lead, .played = played, .lead = held};
        sg_clockTrack = track;
        syncClockWorkLocked();
    }
    // Paused too: the paused report is as far behind. Heard is what was pulled less what Sing holds ahead of it.
    if (sg_clock.on) position = sg_clock.position + (played - sg_clock.played) - (held - sg_clock.lead) + lead;
    os_unfair_lock_unlock(&sg_clockLock);
    if (seekedAway) SGLog(@"speed: Spotify moved to %.1f s without a seek here; its clock starts over", asOf);
    return position;
}
%end

%hook SPTEsperantoPlayer
- (id)seekTo:(double)position relative:(long long)relative options:(id)options creatorTimestampPositionMs:(double)creator {
    BOOL recover = handBack();
    id result = %orig;
    seekReturned(recover);
    return result;
}
- (id)skipToNextTrackWithOptions:(id)options track:(id)track loggingParams:(id)params {
    BOOL recover = handBack();
    id result = %orig;
    seekReturned(recover);
    return result;
}
- (id)skipToPreviousTrackWithOptions:(id)options track:(id)track loggingParams:(id)params {
    BOOL recover = handBack();
    id result = %orig;
    seekReturned(recover);
    return result;
}
- (id)stop {
    BOOL recover = handBack();
    id result = %orig;
    seekReturned(recover);
    return result;
}
%end

// Above 1.2x, unless SGMixerLimit.m reached Spotify's mixer limit, Spotify's core cannot keep up and stalls: the
// driver queue empties, the mixer hands over zeros and the core reports speed 0 at the place it stopped, then
// resumes from there (notes/speed-rebuffer.md). Its clock is right and the own one, which counted the zeros, is
// ahead. Each stall report hands the clock back to Spotify's, and the report that resumes starts it over at the
// right place.
@interface SGSpeedObserver : NSObject <SGPlayerStateObserver>
@end

@implementation SGSpeedObserver
- (void)playerStateDidChange:(SPTPlayerState *)state {
    static NSString *lastTrack;
    NSString *track = trackOf(state);
    if (track != lastTrack && ![track isEqual:lastTrack]) {
        lastTrack = [track copy];
        os_unfair_lock_lock(&sg_clockLock);
        clockDiscontinuityLocked();
        os_unfair_lock_unlock(&sg_clockLock);
    }
}
- (void)playerStateDidReport:(SPTPlayerState *)state {
    if (loadFloat(&sg_speedBits) == 1 || !state.isPlaying || state.isPaused) return;
    BOOL buffering = [state respondsToSelector:NSSelectorFromString(@"isBuffering")] && [[state valueForKey:@"isBuffering"] boolValue];
    if (buffering || state.playbackSpeed == 0) rearmClock();
}
@end

%ctor {
    sg_accepted.follows = SGEnabled(SGKeyPitchFollowsSpeed);
    storeFloat(&sg_speedBits, 1);
    storeFloat(&sg_sleepLevelBits, 1);
    [NSNotificationCenter.defaultCenter addObserverForName:SGOutputBalanceDidChange object:nil queue:nil usingBlock:^(NSNotification *note) {
        atomic_store_explicit(&sg_balanceTarget, note.object ? [note.object floatValue] / 100 : NAN, memory_order_relaxed);
        bumpControlGen();
    }];
    NSNotificationName const *location = SGClockPublication(SGPlayerPlaybackLocationDidChangeNotification);
    BOOL (*isRemote)(void) = SGClockPublication(SGPlayerPlaybackIsRemote);
    if (location && isRemote) [NSNotificationCenter.defaultCenter addObserverForName:*location object:nil queue:nil usingBlock:^(NSNotification *note) {
        BOOL remote = isRemote();
        os_unfair_lock_lock(&sg_clockLock);
        if (remote != sg_remoteClock) {
            atomic_store(&sg_remoteClock, remote);
            rearmClockLocked();
        }
        os_unfair_lock_unlock(&sg_clockLock);
    }];
    rebind();
    %init;
    SGRequireClasses(@[@"SPTPlayerState"]);
    dispatch_async(dispatch_get_main_queue(), ^{
        static SGSpeedObserver *observer;
        observer = [SGSpeedObserver new];
        SGAddPlayerStateObserver(observer);
    });
}

#if SG_DRIVER
bool SGPlayerAnchorRead(SGAnchorSample *latest, unsigned *dropped) {
    bool found = false;
    *dropped = 0;
    for (unsigned i = 0; i < kMaxOutputs; ++i) {
        SGAnchorSample sample;
        while (SGAnchorPop(&sg_outputs[i].anchor, &sample)) {
            if (!found || sample.host >= latest->host) *latest = sample;
            found = true;
        }
        *dropped += atomic_load_explicit(&sg_outputs[i].anchor.dropped, memory_order_relaxed);
    }
    return found;
}

double SGPlayerAnchorLatency(bool *engaged) {
    pthread_mutex_lock(&sg_outputsLock);
    *engaged = sg_realized != Bypassed;
    double latency = *engaged ? SGTimePitchLatency(sg_dspUnit) : 0;
    pthread_mutex_unlock(&sg_outputsLock);
    return latency;
}
#endif
