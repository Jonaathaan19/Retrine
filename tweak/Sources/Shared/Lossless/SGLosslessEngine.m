// The anchor comes from the sound itself: a few seconds of Spotify's own output are matched against the file by
// cross-correlation, so Spotify's position reports (1.2 s off after a false stall at 1.5x) only narrow the search.
//
// The file is never decoded whole. The search runs on a copy at 1/16 of the rate (about 2 MB for a 3 minute song)
// and is made exact on a short window read at full rate. Playback reads from a ring that a worker fills ahead of
// where Spotify plays; a block the ring does not hold yet keeps Spotify's sound.
#import "SGLossless.h"
#import "SGLosslessFileGeneration.h"
#import "Core/SGCore.h"
#import "Shared/Player/SpeedPitch.h"
#import <Accelerate/Accelerate.h>
#import <AudioToolbox/AudioToolbox.h>
#import <stdatomic.h>

enum { kIdle, kArmed, kFull };
enum { kCoarse = 16 };                      // decimation for the coarse search
enum { kRing = 1 << 19 };                   // frames the ring holds, about 12 s at 44.1 kHz
enum { kChunk = 8192 };                     // frames per read
static const double kAnchorSeconds = 4, kCheckSeconds = 1, kHintWindow = 8;
static const float kMinMatch = 0.8f;        // normalized correlation below this is another recording or master
_Static_assert(ATOMIC_LLONG_LOCK_FREE == 2 && ATOMIC_INT_LOCK_FREE == 2, "render atomics must be lock-free");

#pragma mark - capture (render thread writes while armed)

static float *sg_cap;
static _Atomic uint32_t sg_capLength;
static _Atomic uint32_t sg_capFill;
static _Atomic int sg_capState;
// Render calls inside capture(): record() changes the length and fill only once none is.
static atomic_uint sg_capturing;
static uint64_t sg_capStart, sg_capEpoch, sg_capNext;
static AudioUnit sg_capUnit;
static double sg_capRate;

static void capture(AudioUnit output, uint64_t epoch, double sourceFrame, double rate, UInt32 frames, AudioBufferList *data) {
    if (atomic_load(&sg_capState) != kArmed) return;
    const float *l = data->mBuffers[0].mData, *r = data->mBuffers[1].mData;
    uint32_t fill = atomic_load(&sg_capFill), length = atomic_load(&sg_capLength);
    if (fill && ((uint64_t)sourceFrame != sg_capNext || epoch != sg_capEpoch || output != sg_capUnit)) fill = 0;
    if (fill >= length) return;
    if (!fill) { sg_capStart = (uint64_t)sourceFrame; sg_capEpoch = epoch; sg_capUnit = output; sg_capRate = rate; }
    UInt32 n = MIN(frames, length - fill);
    for (UInt32 i = 0; i < n; i++) sg_cap[fill + i] = 0.5f * (l[i] + r[i]);
    sg_capNext = (uint64_t)sourceFrame + frames;
    atomic_store(&sg_capFill, fill + n);
    if (fill + n == length) atomic_store(&sg_capState, kFull);
}

#pragma mark - the ring (owned by the anchor queue, borrowed by the writer and admitted readers)

static float (*sg_ring)[kRing];
// File frames [start, end) are in the ring, frame f at f % kRing. The writer moves both forward only.
static _Atomic uint64_t sg_ringStart, sg_ringEnd;
// Where the render thread reads, so the writer never overwrites it.
static _Atomic uint64_t sg_readAt;

static bool ringRead(uint64_t at, UInt32 frames, float *l, float *r) {
    atomic_store_explicit(&sg_readAt, at, memory_order_relaxed);
    // fill publishes the new start before the end on a skip. Reading end first
    // cannot combine the old start with the new end and admit the skipped gap.
    uint64_t end = atomic_load(&sg_ringEnd);
#ifdef SG_RING_READ_INTERLEAVE
    SG_RING_READ_INTERLEAVE();
#endif
    uint64_t start = atomic_load(&sg_ringStart);
    if (at < start || at > end || frames > end - at || frames > kRing) return false;
    uint64_t i = at % kRing;
    UInt32 first = (UInt32)MIN((uint64_t)frames, kRing - i);
    memcpy(l, sg_ring[0] + i, first * sizeof(float));
    memcpy(r, sg_ring[1] + i, first * sizeof(float));
    memcpy(l + first, sg_ring[0], (frames - first) * sizeof(float));
    memcpy(r + first, sg_ring[1], (frames - first) * sizeof(float));
    return true;
}

#pragma mark - what plays (set off render only while no reader is admitted)

static _Atomic uint64_t sg_anchorEpoch;
static atomic_bool sg_eof;
static atomic_uint sg_readers;
static uint64_t sg_playSource, sg_playAsset;
static AudioUnit sg_playUnit;
static double sg_playRate;
static _Atomic uint32_t sg_gainBits;
static _Atomic uint64_t sg_replaced;

static void selector(AudioUnit output, uint64_t epoch, double sourceFrame, double rate, UInt32 frames, AudioBufferList *data) {
    if (data->mNumberBuffers != 2 || !data->mBuffers[0].mData || !data->mBuffers[1].mData
        || data->mBuffers[0].mDataByteSize < frames * sizeof(float) || data->mBuffers[1].mDataByteSize < frames * sizeof(float)) return;
    atomic_fetch_add(&sg_capturing, 1);
    capture(output, epoch, sourceFrame, rate, frames, data);
    atomic_fetch_sub(&sg_capturing, 1);
    atomic_fetch_add(&sg_readers, 1);
    if (epoch && atomic_load(&sg_anchorEpoch) == epoch && epoch == SGPlayerSourceEpoch() && output == sg_playUnit
        && rate == sg_playRate && sourceFrame >= sg_playSource) {
        uint64_t at = sg_playAsset + ((uint64_t)sourceFrame - sg_playSource);
        float *l = data->mBuffers[0].mData, *r = data->mBuffers[1].mData;
        if (ringRead(at, frames, l, r)) {
            uint32_t bits = atomic_load(&sg_gainBits);
            float gain;
            memcpy(&gain, &bits, sizeof gain);
            for (UInt32 i = 0; i < frames; ++i) { l[i] *= gain; r[i] *= gain; }
            atomic_fetch_add_explicit(&sg_replaced, frames, memory_order_relaxed);
        }
    }
    atomic_fetch_sub(&sg_readers, 1);
}

// Off render: no reader is inside the play fields after this returns.
static void quiesce(void) {
    while (atomic_load(&sg_readers)) usleep(100);
}

#pragma mark - the file

typedef struct {
    ExtAudioFileRef file;
    double fileRate, rate;
    uint64_t frames;                        // at the client rate
} Reader;

static void closeReader(Reader *reader) {
    if (reader->file) ExtAudioFileDispose(reader->file);
    *reader = (Reader){0};
}

static BOOL openReader(Reader *reader, NSString *path, double rate, NSString **error) {
    closeReader(reader);
    ExtAudioFileRef file;
    if (ExtAudioFileOpenURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], &file)) { *error = @"the file does not open"; return NO; }
    AudioStreamBasicDescription source = {0};
    UInt32 size = sizeof source;
    SInt64 frames = 0;
    OSStatus status = ExtAudioFileGetProperty(file, kExtAudioFileProperty_FileDataFormat, &size, &source);
    size = sizeof frames;
    if (!status) status = ExtAudioFileGetProperty(file, kExtAudioFileProperty_FileLengthFrames, &size, &frames);
    BOOL lossless = source.mFormatID == kAudioFormatFLAC || source.mFormatID == kAudioFormatAppleLossless;
    AudioStreamBasicDescription client = {rate, kAudioFormatLinearPCM,
        kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved, 4, 1, 4, 2, 32, 0};
    if (!status && lossless && source.mChannelsPerFrame == 2 && frames > 0)
        status = ExtAudioFileSetProperty(file, kExtAudioFileProperty_ClientDataFormat, sizeof client, &client);
    if (status || !lossless || source.mChannelsPerFrame != 2 || frames <= 0) {
        ExtAudioFileDispose(file);
        *error = @"not stereo FLAC or ALAC";
        return NO;
    }
    *reader = (Reader){file, source.mSampleRate, rate, (uint64_t)floor(frames * rate / source.mSampleRate)};
    return YES;
}

// Only a successful read with zero frames means EOF.
static OSStatus readAt(Reader *reader, uint64_t at, UInt32 count, float *l, float *r, BOOL seek, UInt32 *frames) {
    *frames = 0;
    OSStatus status = seek ? ExtAudioFileSeek(reader->file, (SInt64)llround(at * reader->fileRate / reader->rate)) : noErr;
    if (status) return status;
    struct { AudioBufferList list; AudioBuffer second; } buffers = {{2, {{1, count * 4, l}}}, {1, count * 4, r}};
    *frames = count;
    return ExtAudioFileRead(reader->file, frames, &buffers.list);
}

// Mono of file frames [from, from + count), silence outside the file. The caller frees it.
static float *readMono(Reader *reader, int64_t from, uint32_t count) {
    float *mono = calloc(count, sizeof(float)), *l = malloc(kChunk * sizeof(float)), *r = malloc(kChunk * sizeof(float));
    if (!mono || !l || !r) { free(mono); free(l); free(r); return NULL; }
    int64_t at = MAX(from, 0);
    BOOL seek = YES;
    while (at < from + count && (uint64_t)at < reader->frames) {
        UInt32 want = (UInt32)MIN((int64_t)kChunk, from + count - at);
        UInt32 got;
        if (readAt(reader, at, want, l, r, seek, &got)) { free(mono); mono = NULL; break; }
        if (!got) break;
        seek = NO;
        for (UInt32 i = 0; i < got; i++) mono[at - from + i] = 0.5f * (l[i] + r[i]);
        at += got;
    }
    free(l); free(r);
    return mono;
}

#pragma mark - the anchor's queue owns these

static dispatch_queue_t sg_queue;
static NSString *sg_path;
static NSArray *sg_fileGeneration;
static Reader sg_reader;                    // for searches and checks
static float *sg_coarse;                    // the file's mono at 1/kCoarse of the rate
static uint64_t sg_coarseCount;
static _Atomic uint64_t sg_generation;
static uint64_t sg_reservedEpoch;
static dispatch_semaphore_t sg_wake;
static dispatch_group_t sg_writer;
static BOOL sg_observingSource;
static BOOL sg_waiting;
static uint64_t sg_waitingLifetime, sg_waitSerial;
static BOOL (^sg_waitCallback)(uint64_t lifetime);
NSNotificationName const SGLosslessWriterFailed = @"spotifyglass.lossless.writerFailed";
NSNotificationName const SGLosslessSourceDidChange = @"spotifyglass.lossless.sourceChanged";

static dispatch_queue_t queue(void);
static void retire(BOOL release, BOOL keepSelector);
static void sourceInvalidated(void);
static dispatch_queue_t control(void) {
    static dispatch_queue_t owner;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ owner = dispatch_queue_create("spotifyglass.lossless.control", DISPATCH_QUEUE_SERIAL); });
    return owner;
}

static void syncSourceObserver(void) {
    BOOL want = sg_reservedEpoch != 0 || sg_waiting;
    if (want == sg_observingSource) return;
    sg_observingSource = want;
    SGPlayerSetSourceInvalidatedObserver(want ? sourceInvalidated : NULL);
}

static void clearWaitLocked(void) {
    sg_waiting = NO;
    ++sg_waitSerial;
    sg_waitingLifetime = 0;
    sg_waitCallback = nil;
}

static void sourceInvalidated(void) {
    __block BOOL (^wake)(uint64_t) = nil;
    __block uint64_t wakeLife = 0;
    __block uint64_t wakeSerial = 0;
    dispatch_sync(control(), ^{
        if (sg_reservedEpoch && sg_reservedEpoch != SGPlayerSourceEpoch()) {
            retire(NO, NO);
        }
        uint64_t soundedLife = SGPlayerConsumeFirstSounding();
        if (sg_waiting) {
            uint64_t curLife = 0;
            SGPlayerSourceState st = SGPlayerSourceStatus(&curLife);
            if (sg_waitCallback && soundedLife && soundedLife == sg_waitingLifetime
                && st == SGPlayerSourceStateSounding && curLife == soundedLife) {
                wake = sg_waitCallback;
                wakeLife = soundedLife;
                wakeSerial = sg_waitSerial;
                sg_waitCallback = nil;
            } else if ((curLife >> 1) != (sg_waitingLifetime >> 1)) {
                clearWaitLocked();
            } else if (st == SGPlayerSourceStateSilent) {
                sg_waitingLifetime = curLife;
                sg_waitCallback = nil;
            } else if (sg_waitCallback && (st != SGPlayerSourceStateUnknown || curLife != sg_waitingLifetime)) {
                sg_waitingLifetime = curLife;
                sg_waitCallback = nil;
            }
        }
        syncSourceObserver();
    });
    if (wake) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!wake(wakeLife)) {
                dispatch_sync(control(), ^{
                    if (sg_waiting && sg_waitSerial == wakeSerial) {
                        clearWaitLocked();
                        syncSourceObserver();
                    }
                });
            }
        });
    }
}

BOOL SGLosslessCurrent(uint64_t token, uint64_t epoch) {
    return token && token == atomic_load(&sg_generation) && epoch == SGPlayerSourceEpoch();
}

static void drop(void) {
    closeReader(&sg_reader);
    free(sg_coarse);
    sg_coarse = NULL;
    sg_coarseCount = 0;
    sg_path = nil;
    sg_fileGeneration = nil;
}

static BOOL load(NSString *path, double rate, NSString **error) {
    NSArray *generation = SGLosslessFileGeneration(path);
    if (sg_coarse && [sg_path isEqualToString:path] && sg_reader.rate == rate && [generation isEqual:sg_fileGeneration]) return YES;
    drop();
    CFAbsoluteTime start = CFAbsoluteTimeGetCurrent();
    if (!generation) { *error = @"could not identify the file"; return NO; }
    if (!openReader(&sg_reader, path, rate, error)) return NO;
    if (![generation isEqual:SGLosslessFileGeneration(path)]) { *error = @"the file changed during open"; drop(); return NO; }
    sg_coarseCount = sg_reader.frames / kCoarse;
    sg_coarse = calloc(sg_coarseCount + 1, sizeof(float));
    float *l = malloc(kChunk * sizeof(float)), *r = malloc(kChunk * sizeof(float));
    if (!sg_coarse || !l || !r) { free(l); free(r); drop(); *error = @"not enough memory for the file"; return NO; }
    float sum = 0;
    uint64_t at = 0;
    BOOL seek = YES;
    OSStatus status;
    for (UInt32 got; !(status = readAt(&sg_reader, at, kChunk, l, r, seek, &got)) && got; at += got) {
        seek = NO;
        for (UInt32 i = 0; i < got; i++) {
            uint64_t f = at + i;
            sum += 0.5f * (l[i] + r[i]);
            if (f % kCoarse == kCoarse - 1) {
                if (f / kCoarse < sg_coarseCount) sg_coarse[f / kCoarse] = sum / kCoarse;
                sum = 0;
            }
        }
    }
    free(l); free(r);
    if (status) { *error = @"could not decode the search copy"; drop(); return NO; }
    sg_path = path;
    sg_fileGeneration = generation;
    SGLog(@"lossless: read %@, %llu frames at %.0f Hz in %.2f s", path.lastPathComponent, at, rate, CFAbsoluteTimeGetCurrent() - start);
    if (at + kChunk < sg_reader.frames) { *error = @"the file ended early"; drop(); return NO; }
    return YES;
}

static float dot(const float *a, const float *b, vDSP_Length n) {
    float d;
    vDSP_dotpr(a, 1, b, 1, &d, n);
    return d;
}

// Normalized correlation of `capture` against `window` (both n long), and the gain that maps the file onto it.
static float match(const float *capture, float ss, const float *window, vDSP_Length n, float *gain) {
    float cc = dot(capture, window, n), aa = dot(window, window, n);
    if (gain) *gain = aa > 0 ? cc / aa : 0;
    return aa > 0 && ss > 0 ? cc / sqrtf(aa * ss) : 0;
}

// The file frame within [from, to] whose following frames best match the capture, read at full rate.
static uint64_t refine(int64_t from, int64_t to, float *score, float *gain) {
    from = MAX(from, 0);
    to = MAX(from, MIN(to, (int64_t)sg_reader.frames - (int64_t)sg_capLength));
    uint32_t span = (uint32_t)(to - from) + sg_capLength;
    float *window = readMono(&sg_reader, from, span);
    uint64_t best = from;
    *score = -2;
    if (!window) return best;
    float ss = dot(sg_cap, sg_cap, sg_capLength);
    for (int64_t lag = from; lag <= to; lag++) {
        float s = match(sg_cap, ss, window + (lag - from), sg_capLength, NULL);
        if (s > *score) { *score = s; best = lag; }
    }
    match(sg_cap, ss, window + (best - from), sg_capLength, gain);
    free(window);
    return best;
}

// Coarse search of file frames [from, to), then exact around the winner.
static uint64_t search(uint64_t from, uint64_t to, float *score, float *gain) {
    uint64_t lo = from / kCoarse, hi = MIN(to / kCoarse, sg_coarseCount);
    vDSP_Length capN = sg_capLength / kCoarse;
    if (hi <= lo || hi - lo <= capN) { *score = 0; return 0; }
    vDSP_Length fileN = hi - lo, lags = fileN - capN + 1, batch = MIN(lags, kChunk);
    float *cap = malloc(capN * sizeof(float)), *corr = malloc(batch * sizeof(float));
    if (!cap || !corr) { free(cap); free(corr); *score = 0; return 0; }
    float filter[kCoarse], one = 1.0f / kCoarse;
    vDSP_vfill(&one, filter, 1, kCoarse);
    vDSP_desamp(sg_cap, kCoarse, filter, cap, capN, kCoarse);
    const float *file = sg_coarse + lo;
    double running = 0;
    for (vDSP_Length i = 0; i < capN; i++) running += (double)file[i] * file[i];
    vDSP_Length coarse = 0;
    float best = -INFINITY;
    for (vDSP_Length i = 0; i < lags; i++) {
        vDSP_Length slot = i % batch;
        if (!slot) vDSP_conv(file + i, 1, cap, 1, corr, 1, MIN(batch, lags - i), capN);
        float s = running > 1e-9 ? corr[slot] / sqrtf((float)running) : 0;
        if (s > best) { best = s; coarse = i; }
        if (i + capN < fileN) running += (double)file[i + capN] * file[i + capN] - (double)file[i] * file[i];
    }
    free(cap); free(corr);
    int64_t center = (int64_t)(lo + coarse) * kCoarse;
    return refine(center - 2 * kCoarse, center + 2 * kCoarse, score, gain);
}

// Records `seconds` of Spotify's sound in one unbroken run; NO after the timeout.
static BOOL record(double seconds, uint64_t token, uint64_t epoch, NSString **error) {
    atomic_store(&sg_capState, kIdle);
    // A render call that saw the last recording armed (one that timed out) would carry its fill into this one.
    while (atomic_load(&sg_capturing)) usleep(100);
    sg_capLength =(uint32_t)(MIN(seconds, kAnchorSeconds) * MIN(sg_capRate > 0 ? sg_capRate : 44100, 96000));
    sg_cap = malloc(sg_capLength * sizeof(float));
    if (!sg_cap) { *error = @"not enough memory to record"; return NO; }
    atomic_store(&sg_capFill, 0);
    atomic_store(&sg_capState, kArmed);
    for (int i = 0; i < (int)(seconds * 20) + 60 && atomic_load(&sg_capState) != kFull && SGLosslessCurrent(token, epoch); i++) usleep(50000);
    if (atomic_load(&sg_capState) == kFull) return YES;
    atomic_store(&sg_capState, kIdle);
    *error = @"Spotify's sound did not run unbroken long enough";
    return NO;
}

#pragma mark - the writer

static OSStatus append(Reader *reader, uint64_t *end, BOOL seek, float *l, float *r, UInt32 *got) {
    OSStatus status = readAt(reader, *end, kChunk, l, r, seek, got);
    if (status || !*got) return status;
    uint64_t i = *end % kRing;
    UInt32 first = (UInt32)MIN((uint64_t)*got, kRing - i);
    memcpy(sg_ring[0] + i, l, first * sizeof(float));
    memcpy(sg_ring[1] + i, r, first * sizeof(float));
    memcpy(sg_ring[0], l + first, (*got - first) * sizeof(float));
    memcpy(sg_ring[1], r + first, (*got - first) * sizeof(float));
    *end += *got;
    if (*end > kRing && sg_ringStart < *end - kRing) atomic_store(&sg_ringStart, *end - kRing);
    atomic_store(&sg_ringEnd, *end);
    return noErr;
}

static void fill(Reader reader, uint64_t end, uint64_t token, uint64_t epoch, dispatch_semaphore_t wake, float *l, float *r) {
    BOOL seek = NO, parked = NO;
    OSStatus status = noErr;
    double rate = reader.rate;
    while (SGLosslessCurrent(token, epoch)) {
        uint64_t reading = MAX(atomic_load_explicit(&sg_readAt, memory_order_relaxed), atomic_load(&sg_ringStart));
        if (reading > end + (uint64_t)rate) {
            // Spotify plays ahead of what the ring holds: start again where it plays.
            uint64_t next = reading + (uint64_t)(rate / 4);
            if (next >= reader.frames) { atomic_store(&sg_eof, true); break; }
            end = next;
            atomic_store(&sg_ringStart, end);
            atomic_store(&sg_ringEnd, end);
            seek = YES;
        }
        if (end + kChunk > reading + kRing - kChunk) parked = YES;
        uint64_t buffered = end > reading ? end - reading : 0;
        // Half a ring remains for burst pulls, scheduling and decode; source invalidations signal wake via retire().
        const uint64_t lowWater = kRing / 2;
        if (parked && buffered > lowWater) {
            double seconds = (buffered - lowWater) / rate;
            dispatch_semaphore_wait(wake, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)));
            continue;
        }
        parked = NO;
        UInt32 got;
        status = append(&reader, &end, seek, l, r, &got);
        if (status) break;
        if (!got) { atomic_store(&sg_eof, true); break; }
        seek = NO;
    }
    free(l); free(r);
    closeReader(&reader);
    if (status) dispatch_async(control(), ^{
        if (!SGLosslessCurrent(token, epoch)) return;
        retire(YES, NO);
        syncSourceObserver();
        dispatch_async(dispatch_get_main_queue(), ^{
            [NSNotificationCenter.defaultCenter postNotificationName:SGLosslessWriterFailed object:@(token)];
        });
    });
}

#pragma mark - anchor, check, stop

static void stopPlaying(void) {
    quiesce();
    if (sg_writer) dispatch_group_wait(sg_writer, DISPATCH_TIME_FOREVER);
    sg_writer = nil;
    free(sg_ring);
    sg_ring = NULL;
}

// Control orders invalidation and commit; reclamation is serialized behind any unfinished search.
static void retire(BOOL release, BOOL keepSelector) {
    atomic_store(&sg_anchorEpoch, 0);
    atomic_fetch_add(&sg_generation, 1);
    sg_reservedEpoch = 0;
    if (!keepSelector) SGPlayerSetSourceSelectorActive(NO);
    if (sg_wake) dispatch_semaphore_signal(sg_wake);
    sg_wake = nil;
    dispatch_async(queue(), ^{ stopPlaying(); if (release) drop(); });
}

SGPlayerSourceState SGLosslessObserveSource(uint64_t *lifetime, BOOL (^onFirstSounding)(uint64_t lifetime)) {
    __block SGPlayerSourceState state = SGPlayerSourceStateUnknown;
    __block uint64_t life = 0;
    dispatch_sync(control(), ^{
        sg_waiting = YES;
        ++sg_waitSerial;
        sg_waitingLifetime = 0;
        sg_waitCallback = nil;
        syncSourceObserver();
        state = SGPlayerSourceStatus(&life);
        if (state == SGPlayerSourceStateUnknown) {
            sg_waitingLifetime = life;
            sg_waitCallback = [onFirstSounding copy];
        } else {
            SGPlayerConsumeFirstSounding();
            sg_waitingLifetime = life;
        }
    });
    if (lifetime) *lifetime = life;
    return state;
}

void SGLosslessStopObservingSource(void) {
    dispatch_sync(control(), ^{
        if (!sg_waiting) return;
        clearWaitLocked();
        syncSourceObserver();
    });
}

uint64_t SGLosslessReserve(uint64_t *epoch) {
    __block uint64_t token = 0;
    dispatch_sync(control(), ^{
        static dispatch_once_t once;
        dispatch_once(&once, ^{ SGPlayerSetSourceSelector(selector); });
        clearWaitLocked();
        retire(NO, YES);
        SGPlayerSetSourceSelectorActive(YES);
        token = sg_generation;
        *epoch = sg_reservedEpoch = SGPlayerSourceEpoch();
        syncSourceObserver();
    });
    return token;
}

static NSDictionary *anchor(uint64_t token, uint64_t epoch, NSString *path, double hint, NSString **error) {
    if (!SGLosslessCurrent(token, epoch)) { *error = @"attempt replaced"; return nil; }
    if (!record(kAnchorSeconds, token, epoch, error)) return nil;
    double rate = sg_capRate;
    if (!load(path, rate, error)) return nil;
    if (sg_reader.frames <= sg_capLength) { *error = @"the file is shorter than the capture"; return nil; }

    CFAbsoluteTime start = CFAbsoluteTimeGetCurrent();
    uint64_t from = 0, to = sg_reader.frames;
    if (hint >= 0) {
        from = (uint64_t)MAX(0, (hint - kHintWindow) * rate);
        to = (uint64_t)((hint + kHintWindow + kAnchorSeconds) * rate);
        if (from + sg_capLength >= sg_reader.frames) { *error = @"Spotify plays past the end of the file"; return nil; }
    }
    float score, gain = 0;
    uint64_t lag = search(from, to, &score, &gain);
    double took = CFAbsoluteTimeGetCurrent() - start;
    SGLog(@"lossless: match %.4f at file %.3f s (hint %.1f s), gain %.3f, search %.2f s", score, lag / rate, hint, gain, took);
    if (score < kMinMatch) { *error = [NSString stringWithFormat:@"no match (%.3f)", score]; return nil; }
    if (sg_capEpoch != epoch || !SGLosslessCurrent(token, epoch)) { *error = @"the source changed while matching"; return nil; }
    // The writer's buffers, before the anchor is called good: a writer that could not start would leave it live
    // and empty, Spotify's sound playing and no new anchor asked for until the source changes.
    float *l = malloc(kChunk * sizeof(float)), *r = malloc(kChunk * sizeof(float));
    if (!l || !r) { free(l); free(r); *error = @"not enough memory for the writer"; return nil; }
    sg_ring = calloc(2, sizeof *sg_ring);
    if (!sg_ring) { free(l); free(r); *error = @"not enough memory for the ring"; return nil; }

    Reader reader = {0};
    uint64_t now = lag + (sg_capNext - sg_capStart), end = now;
    UInt32 got;
    atomic_store(&sg_ringStart, now);
    atomic_store(&sg_readAt, now);
    atomic_store(&sg_eof, false);
    BOOL opened = openReader(&reader, path, rate, error);
    if (opened && ![sg_fileGeneration isEqual:SGLosslessFileGeneration(path)]) { *error = @"the matched file was replaced"; opened = NO; }
    if (!opened || append(&reader, &end, YES, l, r, &got) || !got) {
        if (opened) *error = @"could not decode the first span";
        closeReader(&reader); free(l); free(r); free(sg_ring); sg_ring = NULL;
        return nil;
    }
    uint32_t bits;
    memcpy(&bits, &gain, sizeof bits);
    atomic_store(&sg_gainBits, bits);
    sg_playSource = sg_capStart;
    sg_playAsset = lag;
    sg_playUnit = sg_capUnit;
    sg_playRate = rate;
    __block BOOL committed = NO;
    dispatch_sync(control(), ^{
        if (sg_reservedEpoch != epoch || !SGLosslessCurrent(token, epoch)) return;
        dispatch_semaphore_t wake = sg_wake = dispatch_semaphore_create(0);
        dispatch_group_t group = sg_writer = dispatch_group_create();
        dispatch_group_enter(group);
        NSThread *writer = [[NSThread alloc] initWithBlock:^{
            fill(reader, end, token, epoch, wake, l, r);
            dispatch_group_leave(group);
        }];
        writer.qualityOfService = NSQualityOfServiceUserInitiated;
        writer.name = @"spotifyglass.lossless.writer";
        atomic_store(&sg_anchorEpoch, epoch);
        [writer start];
        committed = YES;
    });
    if (!committed) {
        closeReader(&reader); free(l); free(r); free(sg_ring); sg_ring = NULL;
        *error = @"attempt replaced"; return nil;
    }
    return @{@"rate" : @(rate), @"file_frame" : @(lag), @"file_seconds" : @(lag / rate), @"match" : @(score),
             @"gain" : @(gain), @"search_s" : @(took)};
}

static NSDictionary *check(NSString **error) {
    uint64_t epoch = atomic_load(&sg_anchorEpoch);
    if (!sg_reader.file || !epoch) { *error = @"nothing anchored"; return nil; }
    NSMutableDictionary *result = [@{@"replaced_s" : @(atomic_load(&sg_replaced) / sg_reader.rate),
                                     @"epoch_current" : @(epoch == SGPlayerSourceEpoch())} mutableCopy];
    if (!record(kCheckSeconds, sg_generation, epoch, error)) return nil;
    if (sg_capUnit != sg_playUnit || sg_capEpoch != epoch) {
        result[@"note"] = @"the source changed since the anchor: Spotify plays its own sound again";
        return result;
    }
    int64_t expected = (int64_t)sg_playAsset + (int64_t)(sg_capStart - sg_playSource);
    if (expected + sg_capLength > sg_reader.frames) {
        result[@"note"] = @"past the end of the file";
        return result;
    }
    float score;
    uint64_t found = refine(expected - 2048, expected + 2048, &score, NULL);
    if (score == -2) { *error = @"could not read the check window"; return nil; }
    result[@"offset_frames"] = @((int64_t)found - expected);
    result[@"match"] = @(score);
    result[@"file_seconds"] = @(expected / sg_reader.rate);
    return result;
}

static dispatch_queue_t queue(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sg_queue = dispatch_queue_create("spotifyglass.lossless", DISPATCH_QUEUE_SERIAL);
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidReceiveMemoryWarningNotification object:nil queue:nil
            usingBlock:^(NSNotification *note) {
                dispatch_async(sg_queue, ^{
                    if (!SGLosslessPlaying()) drop();
                    else { free(sg_coarse); sg_coarse = NULL; sg_coarseCount = 0; }
                });
            }];
    });
    return sg_queue;
}

static void releaseCapture(void) {
    atomic_store(&sg_capState, kIdle);
    while (atomic_load(&sg_capturing)) usleep(100);
    free(sg_cap);
    sg_cap = NULL;
}

NSDictionary *SGLosslessAnchor(NSString *path, double hintSeconds, NSString **error) {
    uint64_t epoch;
    uint64_t token = SGLosslessReserve(&epoch);
    return SGLosslessAnchorReserved(token, epoch, path, hintSeconds, error);
}

NSDictionary *SGLosslessAnchorReserved(uint64_t token, uint64_t epoch, NSString *path, double hintSeconds, NSString **error) {
    __block NSDictionary *result;
    __block NSString *failure;
    dispatch_sync(queue(), ^{ NSString *e; result = anchor(token, epoch, path, hintSeconds, &e); releaseCapture(); failure = e; });
    *error = failure;
    return result;
}

NSDictionary *SGLosslessCheck(NSString **error) {
    __block NSDictionary *result;
    __block NSString *failure;
    dispatch_sync(queue(), ^{ NSString *e; result = check(&e); releaseCapture(); failure = e; });
    *error = failure;
    return result;
}

void SGLosslessStop(BOOL release) {
    dispatch_sync(control(), ^{
        clearWaitLocked();
        retire(release, NO);
        syncSourceObserver();
    });
}

void SGLosslessCancel(uint64_t token, BOOL release) {
    dispatch_sync(control(), ^{
        if (token && token == sg_generation) {
            retire(release, NO);
            syncSourceObserver();
        } else if (release && !token && !sg_reservedEpoch) dispatch_async(queue(), ^{ drop(); });
    });
}

void SGLosslessSourceChanged(void) {
    dispatch_sync(control(), ^{
        if (sg_reservedEpoch && sg_reservedEpoch != SGPlayerSourceEpoch()) {
            retire(NO, NO);
            syncSourceObserver();
        }
    });
}

BOOL SGLosslessPlaying(void) {
    uint64_t epoch = atomic_load(&sg_anchorEpoch);
    return epoch && epoch == SGPlayerSourceEpoch() && !(atomic_load(&sg_eof) && sg_readAt >= sg_ringEnd);
}
