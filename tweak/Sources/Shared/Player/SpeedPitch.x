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
#import "Shared/Player/SpeedPitchSource.inc"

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

#import "Shared/Player/SpeedPitchNativeClock.inc"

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

#import "Shared/Player/SpeedPitchPull.inc"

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

#import "Shared/Player/SpeedPitchRender.inc"

#import "Shared/Player/SpeedPitchOutputs.inc"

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

#import "Shared/Player/SpeedPitchSelection.inc"

#import "Shared/Player/SpeedPitchLifecycle.inc"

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

#import "Shared/Player/SpeedPitchClock.inc"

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

#import "Shared/Player/SpeedPitchInline.inc"

// Synchronous launch installation, not lazy playback work: our unconditional %ctor calls this
// before %init. AudioEffects and Sing may get here first through SGPlayerWatchMusicOutput.
// Music Haptics registers a demand watcher only while listening.
// Supported launch injection therefore precedes Spotify's output creation/start: there is no
// live Spotify Stop/Dispose to lose during trampoline publication. The error guard is only a
// last resort for foreign callers; late injection into an already-playing process is unsupported.
#import "Shared/Player/SpeedPitchBinding.inc"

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
