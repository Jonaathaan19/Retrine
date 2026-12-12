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
