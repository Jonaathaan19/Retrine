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
