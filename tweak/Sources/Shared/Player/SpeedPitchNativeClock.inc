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
