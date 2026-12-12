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
