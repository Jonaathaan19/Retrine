static NSString *sSetPage, *sSetInteraction;
static SPTPlayerTrack *sLastArrival;
static NSMutableSet *sKnownOccurrences;
static SPTPlayerState *sProjectionInput, *sProjection;
static SPTPlayerTrack *sReportedTrack;
static NSArray *sReportedFuture, *sReportedReverse, *sReportedPhysical, *sShownRows;
static SGDJPlaybackIntent *sReportedIntent;
static SGDJIntentPhase sReportedPhase;
static SPTPlayerTrack *sReportedTarget, *sReportedPrepared;
static SGDJProof *sReportedProof;
static NSString *sReportedSeenUID;
static BOOL sReportedJump, sReportedAmbiguous;
static SPTPlayerState *sReportRedraw;
static os_unfair_lock sPreviousLock = OS_UNFAIR_LOCK_INIT;
static __weak id sPreviousPlayer;
static SPTPlayerTrack *sPreviousTarget;
static NSString *sAcceptedRevision;
static SPTPlayerTrack *sAcceptedTrack;
static SPTPlayerTrack *sStaleAttemptTrack;
static NSString *sStaleAttemptRevision;
static NSUInteger sStaleAttemptSession, sStaleAttemptEpoch;
static BOOL sWasPaused;
@class SGDJSourceReceipt, SGDJRenderReceipt;
static SGDJSourceReceipt *sSource;
static BOOL validSource(SGDJSourceReceipt *source);
static BOOL validRender(SGDJRenderReceipt *receipt);
static SGDJRenderReceipt *envelopeReceipt(id envelope);
static NSArray *acceptedPhysical(SPTPlayerState *state);
static uint64_t sProjectedPublication;
static void publishPlayable(void);
static BOOL needsQueueRecovery(void);
static void redrawInvalidEnvelope(void) {
    if (sDJActive && validSource(sSource) &&
        !validRender(envelopeReceipt([(NSObject *)sSource valueForKey:@"envelope"]))) redrawSources();
}
static NSString *reportRevision(SPTPlayerState *state) {
    return [state respondsToSelector:NSSelectorFromString(@"queueRevision")] ? [state valueForKey:@"queueRevision"] : nil;
}

static NSString *usableID(id value) { return [value isKindOfClass:NSString.class] && [value length] ? value : nil; }
static void setPreviousTarget(id player,SPTPlayerTrack *target) {
    os_unfair_lock_lock(&sPreviousLock);
    sPreviousPlayer = player; sPreviousTarget = target;
    os_unfair_lock_unlock(&sPreviousLock);
}
static SPTPlayerTrack *takePreviousTarget(id player) {
    SPTPlayerTrack *target = nil;
    os_unfair_lock_lock(&sPreviousLock);
    if (sPreviousPlayer == player) {
        target = sPreviousTarget; sPreviousTarget = nil; sPreviousPlayer = nil;
    }
    os_unfair_lock_unlock(&sPreviousLock);
    return target;
}
static void clearSetRows(void) {
    forgetOrder();
    sQueue = sInjected = @[];
    sHandPrefix = @[];
    sAheadContext = nil;
    [sHidden removeAllObjects]; [sPlayedBefore removeAllObjects]; [sPlayed removeAllObjects];
    [sVoiced removeAllObjects]; [sCarded removeAllObjects]; [sCardTracks removeAllObjects];
    sLastArrival = nil; takePreviousTarget(sessionPlayer); sProjectionInput = sProjection = nil;
    sStaleAttemptTrack = nil; sStaleAttemptRevision = nil;
    sReportSnapshotValid = NO;
    sReportedTrack = nil; sReportedFuture = sReportedReverse = sReportedPhysical = sShownRows = nil;
    sReportedIntent = nil; sReportedTarget = sReportedPrepared = nil; sReportedProof = nil; sReportedSeenUID = nil;
    invalidateProjection();
}
static void reduceSetLanding(void) {
    abandonIntent(NO);
    clearSetRows();
    ++sSetEpoch;
    [sFailedPreparations removeAllObjects];
    [sRetryableTokens removeAllObjects];
}
static BOOL observeSet(SPTPlayerState *state) {
    SPTPlayerTrack *t = state.track;
    if (isCoreQueued(t)) return NO;
    if (!t.UID.length || (!isDJTrack(t) && !isCardRow(t))) { sSetDeterminate = NO; return NO; }
    NSString *page = usableID(t.metadata[@"page_instance_id"]), *interaction = usableID(t.metadata[@"interaction_id"]);
    NSString *key = trackKey(t);
    BOOL different = (page && sSetPage && ![page isEqual:sSetPage]) ||
                     (interaction && sSetInteraction && ![interaction isEqual:sSetInteraction]);
    BOOL landed = different && ![sKnownOccurrences containsObject:key];
    BOOL comparable = (sSetPage && page) || (sSetInteraction && interaction);
    if ((sSetPage || sSetInteraction) && !comparable && ![sKnownOccurrences containsObject:key]) {
        sSetDeterminate = NO;
        return NO;
    }
    if (landed) {
        reduceSetLanding();
        sSetPage = page; sSetInteraction = interaction;
    } else {
        if (!sSetPage) sSetPage = page;
        if (!sSetInteraction) sSetInteraction = interaction;
    }
    sSetDeterminate = (page || interaction) &&
        (comparable || (page && [page isEqual:sSetPage]) || (interaction && [interaction isEqual:sSetInteraction]));
    [sKnownOccurrences addObject:key];
    for (SPTPlayerTrack *past in state.reverse) if (past.UID.length) [sKnownOccurrences addObject:trackKey(past)];
    for (SPTPlayerTrack *next in state.future) {
        if ([SGURIString(next.URI) isEqual:@"spotify:delimiter"]) break;
        if (next.UID.length && !isCoreQueued(next) &&
            ((page && [page isEqual:next.metadata[@"page_instance_id"]]) ||
             (interaction && [interaction isEqual:next.metadata[@"interaction_id"]])) &&
            (!page || !next.metadata[@"page_instance_id"] || [page isEqual:next.metadata[@"page_instance_id"]]) &&
            (!interaction || !next.metadata[@"interaction_id"] || [interaction isEqual:next.metadata[@"interaction_id"]]))
            [sKnownOccurrences addObject:trackKey(next)];
    }
    return landed;
}
static BOOL equalField(id a, id b) { return a == b || [a isEqual:b]; }
static BOOL equalRow(SPTPlayerTrack *a, SPTPlayerTrack *b) {
    return a == b || (a && b && equalField(a.UID,b.UID) && equalField(SGURIString(a.URI),SGURIString(b.URI)) &&
        equalField(a.metadata,b.metadata) && equalField(a.provider,b.provider) &&
        equalField(a.trackTitle,b.trackTitle) && equalField(a.artistName,b.artistName) && equalField(a.artistURI,b.artistURI));
}
static BOOL equalRows(NSArray *rows, NSArray *snapshot) {
    if (rows == snapshot) return YES;
    if (rows.count != snapshot.count) return NO;
    for (NSUInteger i = 0; i < rows.count; i++) if (!equalRow(rows[i],snapshot[i])) return NO;
    return YES;
}
static SPTPlayerTrack *snapshotRow(SPTPlayerTrack *row) {
    SPTPlayerTrack *copy = [row copy];
    NSDictionary *metadata = row.metadata, *frozen = [metadata copy];
    if (frozen != metadata) [copy setValue:frozen forKey:@"metadata"];
    return copy;
}
static NSArray *snapshotRows(NSArray *rows) {
    if (!rows.count) return @[];
    NSMutableArray *snapshot = [NSMutableArray arrayWithCapacity:rows.count];
    for (SPTPlayerTrack *row in rows) [snapshot addObject:snapshotRow(row)];
    return snapshot;
}
static BOOL sameReportedIntent(void) {
    return sIntent == sReportedIntent && (!sIntent ||
        (sIntent.phase == sReportedPhase && sIntent.jump == sReportedJump &&
        equalRow(sIntent.target,sReportedTarget) && equalRow(sIntent.prepared,sReportedPrepared) &&
        sIntent.proof == sReportedProof && equalField(sIntent.proof.seenUID,sReportedSeenUID) &&
        sIntent.proof.ambiguous == sReportedAmbiguous));
}
static void snapshotIntent(void) {
    sReportedIntent = sIntent;
    sReportedPhase = sIntent.phase; sReportedJump = sIntent.jump;
    sReportedTarget = snapshotRow(sIntent.target); sReportedPrepared = snapshotRow(sIntent.prepared);
    sReportedProof = sIntent.proof; sReportedSeenUID = sIntent.proof.seenUID; sReportedAmbiguous = sIntent.proof.ambiguous;
}
static BOOL sameReportedRows(SPTPlayerState *state) {
    return equalRow(state.track,sReportedTrack) && equalRows(state.future,sReportedFuture) && equalRows(state.reverse,sReportedReverse);
}
static BOOL updateProjection(SPTPlayerState *raw, NSArray *physical) {
    BOOL reportRedraw = sReportRedraw && sReportRedraw == raw;
    sReportRedraw = nil; // Consume before delivering the envelope: reader callbacks may edit or report again.
    BOOL cachedReport = sReportSnapshotValid && sameReportedIntent() && (reportRedraw || sameReportedRows(raw));
    if (reportRedraw && cachedReport && equalRows(physical,sReportedPhysical)) return NO;
    sReportSnapshotValid = NO;
    sProjectionRetry = nil;
    sProjectionInput = raw;
    if (!sDJActive || !sSetDeterminate) { sProjection = raw; return NO; }
    NSUInteger prefix = sHandPrefix.count;
    NSArray *rows = projectedRows(raw,physical);
    SPTPlayerState *copy = [raw copy];
    [copy setValue:rows forKey:@"future"];
    sProjection = copy;
    BOOL changed = prefix != sHandPrefix.count || !equalRows(rows,sShownRows);
    if (changed) sShownRows = snapshotRows(rows);
    if (changed) { invalidateProjection(); SGPlayerProjectionChanged(); }
    if (cachedReport && (reportRedraw || !changed)) { sReportedPhysical = snapshotRows(physical); sReportSnapshotValid = YES; }
    return changed;
}
static SPTPlayerState *djLens(id source, SPTPlayerState *raw) {
    if (!NSThread.isMainThread || !source || source != sessionPlayer || !SGIsDJSession(raw) ||
        ![sessionContext isEqual:SGURIString(raw.contextURI)] || !sSetDeterminate ||
        !sameTrack(raw.track,sProjection.track)) return raw;
    if (raw != sProjectionInput && (![raw.future isEqual:sProjectionInput.future] ||
        ![raw.track.metadata isEqual:sProjection.track.metadata])) return raw;
    SPTPlayerState *copy = [raw copy];
    [copy setValue:sProjection.future forKey:@"future"];
    return copy;
}
static void leaveDJ(void) {
    os_unfair_lock_lock(&sIngressLock);
    sDJActive = NO;
    ++sQueueSessionGeneration;
    os_unfair_lock_unlock(&sIngressLock);
    cancelDJTransition(); clearSetRows(); clearSavedSession();
    hideNextDJSet(sQueuePageView);
    for (UIView *view in sAvatarViews.allObjects) [view removeFromSuperview];
    [sAvatarViews removeAllObjects]; sCardAvatar = nil; sCardTitle = sCardAvatarURL = nil;
    [sNamed removeAllObjects]; [sArtists removeAllObjects]; [sNameAsked removeAllObjects]; [sNameFailed removeAllObjects];
    sWrapper = nil; sSetDeterminate = NO; sessionPlayer = nil; sessionContext = nil;
    sAcceptedRevision = nil; sAcceptedTrack = nil;
    publishPlayable();
}
@interface SGDJHistory : NSObject <SGPlayerStateObserver>
@end
@implementation SGDJHistory
- (void)playerStateDidReport:(SPTPlayerState *)state {
    id<SPTPlayer> source;
    if (!SGCurrentPlayerPublication(state,&source)) return;
    uint64_t publication = SGPlayerPublicationSerial();
    NSString *context = source && isDJSession(state) ? SGURIString(state.contextURI) : nil;
    if (sDJActive && (source != sessionPlayer || ![sessionContext isEqual:context])) leaveDJ();
    if (!sDJActive && source) adoptSiblingRetirements(source);
    if (!context) return;
    BOOL entering = !sDJActive;
    os_unfair_lock_lock(&sIngressLock);
    sQueueDomain = SGPlayerPublishedSourceEpoch();
    if (!sDJActive) {
        sessionPlayer = source; sDJActive = YES; ++sQueueSessionGeneration;
    }
    os_unfair_lock_unlock(&sIngressLock);
    if (entering) {
        sessionContext = context;
        ++sSetEpoch; sSetPage = sSetInteraction = nil;
        sKnownOccurrences = [NSMutableSet set]; sFailedPreparations = [NSMutableDictionary dictionary];
        sRetryableTokens = [NSMutableSet set]; sPreparationDisabled = NO; sWasPaused = state.isPaused;
        sPlayed = [NSMutableArray array]; restoreSession(state); drawNewSegmentButtonSoon(sQueuePageView);
    }
    BOOL wasDeterminate = sSetDeterminate;
    BOOL sameReport = sReportSnapshotValid && (!sProjectionRetry || sProjectionRetry.timeIntervalSinceNow > 0) &&
        sameReportedRows(state);
    BOOL landed = !sameReport && observeSet(state);
    BOOL determinacyChanged = wasDeterminate != sSetDeterminate;
    NSUInteger epoch = sSetEpoch, session = sQueueSessionGeneration;
    BOOL (^current)(void) = ^{ return (BOOL)(source == sessionPlayer && publication == SGPlayerPublicationSerial() &&
        session == sQueueSessionGeneration && epoch == sSetEpoch); };
    if (determinacyChanged) {
        invalidateProjection();
        if (!current()) { redrawInvalidEnvelope(); return; }
    }
    BOOL paused = state.isPaused && !sWasPaused;
    sWasPaused = state.isPaused;
    BOOL intentUnchanged = sameReport && sameReportedIntent();
    BOOL intended = sIntent && (sameTrack(state.track,sIntent.target) || carries(state.track,sIntent.proof));
    SPTPlayerTrack *jump = nil;
    if (!sSetDeterminate && !isCoreQueued(state.track)) abandonIntent(NO);
    else jump = acceptArrival(state);
    BOOL preparedJump = jump != nil;
    BOOL skipRemoved = NO;
    if (!sameTrack(sLastArrival,state.track)) {
        SPTPlayerTrack *target = takePreviousTarget(source);
        BOOL backward = target && sameTrack(target,state.track);
        if (backward && isDJTrack(sLastArrival) && !isCoreQueued(sLastArrival) && !isHidden(sLastArrival)) {
            NSString *uid = originalOf(sLastArrival).UID;
            NSUInteger index = playedIndex(uid);
            if (index != NSNotFound) [sPlayed removeObjectAtIndex:index];
            if (uid) [sPlayedBefore removeObject:uid];
        }
        BOOL hidden = isHidden(state.track);
        SPTPlayerTrack *paired = state.future.firstObject;
        BOOL knownVoice = isCardRow(state.track) && hidden && sameTrack(state.track,[sCardTracks objectForKey:state.track.UID]) &&
            [state.track.UID isEqual:paired.UID] && ([sSetPage isEqual:paired.metadata[@"page_instance_id"]] ||
                [sSetInteraction isEqual:paired.metadata[@"interaction_id"]]);
        skipRemoved = sLastArrival && !backward && !intended && !state.isPaused && !sSkip && (sSetDeterminate || knownVoice) &&
            (isDJTrack(state.track) || (isCardRow(state.track) && hidden)) && !isCoreQueued(state.track) &&
            !manualPrefix(acceptedPhysical(state)) && !manualPrefix(state.future) && (hidden || wasPlayed(state.track.UID));
        sLastArrival = [state.track copy];
        if (!skipRemoved && isDJTrack(state.track) && !isCoreQueued(state.track) && sSetDeterminate &&
            !sIntent && !sSkip && playedIndex(state.track.UID) == NSNotFound) [sPlayed addObject:state.track];
    }
    NSArray *physical = acceptedPhysical(state);
    BOOL changed = NO;
    if (intentUnchanged && sReportSnapshotValid && sameReportedIntent() && ((physical == state.future && sReportedPhysical == sReportedFuture) ||
        equalRows(physical,sReportedPhysical))) {
        sProjectionInput = state; // djLens overlays the cached rows on this report's clock.
    } else {
        changed = updateProjection(state,physical);
        saveSession();
        if (sSetDeterminate && current()) {
            sReportedTrack = snapshotRow(state.track);
            sReportedFuture = snapshotRows(state.future);
            sReportedReverse = snapshotRows(state.reverse);
            sReportedPhysical = physical == state.future ? sReportedFuture : snapshotRows(physical);
            snapshotIntent();
            sReportSnapshotValid = YES;
        }
    }
    if (skipRemoved && !jump) jump = wantedNext() ?: coreNextUnplayed(state);
    SGDJPlaybackIntent *planned = sIntent;
    if (landed) { SGDJPickCancel(); finishSegment(sSkip,YES); }
    BOOL setChanged = landed || determinacyChanged;
    if (!current()) {
        if (setChanged || changed) redrawInvalidEnvelope();
        return;
    }
    sProjectedPublication = publication;
    publishPlayable();
    if (setChanged) SGPlayerProjectionChanged();
    NSString *revision = reportRevision(state);
    BOOL identityChanged = !equalField(sAcceptedRevision,revision) || !sameTrack(sAcceptedTrack,state.track);
    if (identityChanged) { sAcceptedRevision = [revision copy]; sAcceptedTrack = [state.track copy]; }
    if (setChanged || changed || (identityChanged && needsQueueRecovery())) {
        sReportRedraw = state;
        redrawSources();
        sReportRedraw = nil;
    }
    if (!current()) return;
    if (paused && !sSkip) SGDJPickCancel();
    if (jump || skipRemoved) {
        if (planned != sIntent || state.isPaused || sPickingSegment || prefixHasPriority()) return;
        if (preparedJump) {
            NSUInteger at = indexIn(state.future,jump);
            if (planned.phase != SGDJAwaitJump || !sameTrack(planned.prepared,jump) ||
                at == NSNotFound || !carries(state.future[at],planned.proof)) return;
            planned.phase = SGDJAwaitLanding;
            skipForward(state.future[at]); return;
        }
        if (jump && indexIn(state.future,jump) == NSNotFound) advanceTo(jump,YES);
        else skipForward(jump);
        return;
    }
    driveSegment(state);
    if (current() && !sIntent) queueAhead();
}
- (void)playerStateDidChange:(SPTPlayerState *)state {}
@end
