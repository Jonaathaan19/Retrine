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
