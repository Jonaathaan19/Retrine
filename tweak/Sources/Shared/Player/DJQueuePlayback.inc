static NSString *const kDJCopyRequest = @"retrine_dj_queue_request";
static const NSTimeInterval kIdentitySeconds = 1.5, kLandingSeconds = 8;
static NSUInteger sSetEpoch;
static BOOL sAdvancing, sInternalDJPause;
static BOOL sPreparationDisabled;
static NSMutableDictionary *sFailedPreparations;
static NSMutableSet *sRetryableTokens;
static NSArray *sHandPrefix;
static void redrawSources(void);
static void invalidateProjection(void);
static void cancelDJTransition(void);
static void drawNewSegmentButton(UIView *page);
static void reduceSetLanding(void);

@protocol SGDJPhysicalPlayer <NSObject>
- (void)fetchQueue:(void (^)(id))reply on:(dispatch_queue_t)queue;
- (id)setQueue:(id)queue options:(id)options loggingParams:(id)params;
@end

static NSArray *physicalTracks(id queue) { return [queue valueForKey:@"nextTracks"] ?: @[]; }
static id revisionOf(id queue) {
    return [queue respondsToSelector:NSSelectorFromString(@"revision")] ? [queue valueForKey:@"revision"] : nil;
}
static id physicalEdit(id queue,NSArray *tracks) {
    id copy = [queue copy];
    [copy setValue:[tracks copy] forKey:@"nextTracks"];
    return copy;
}

@class SGDJLedger;
@interface SGDJProof : NSObject
@property(nonatomic,weak) SGDJLedger *ledger;
@property NSString *token, *uri, *seenUID, *targetKey;
@property BOOL ambiguous;
@property id submittedRevision, preObservationRevision;
@property CFTimeInterval expires;
@end
@implementation SGDJProof
@end

@interface SGDJLedger : NSObject
@property NSMutableDictionary<NSString *,SGDJProof *> *requests;
@property id lastReadRevision, deliveryRevision;
@property BOOL fetching;
@end
@implementation SGDJLedger
@end
static NSMapTable<id,SGDJLedger *> *sRetirements;
static SGDJLedger *retirementLedger(id player) {
    if (!sRetirements) sRetirements = [NSMapTable weakToStrongObjectsMapTable];
    SGDJLedger *ledger = [sRetirements objectForKey:player];
    if (!ledger) {
        ledger = [SGDJLedger new]; ledger.requests = [NSMutableDictionary dictionary];
        [sRetirements setObject:ledger forKey:player];
    }
    return ledger;
}
@interface SGDJPhysicalIngress : NSObject {
@public _Atomic uint64_t sequence;
    _Atomic NSUInteger pending;
}
@end
@implementation SGDJPhysicalIngress
@end
static SGDJPhysicalIngress *physicalIngress(id player) {
    static char key;
    SGDJPhysicalIngress *clock = objc_getAssociatedObject(player,&key);
    if (!clock && player) @synchronized (SGDJPhysicalIngress.class) {
        clock = objc_getAssociatedObject(player,&key);
        if (!clock) { clock = [SGDJPhysicalIngress new]; objc_setAssociatedObject(player,&key,clock,OBJC_ASSOCIATION_RETAIN); }
    }
    return clock;
}

typedef NS_ENUM(NSUInteger, SGDJIntentPhase) { SGDJAwaitIdentity, SGDJAwaitAnchor, SGDJAwaitJump, SGDJAwaitLanding };
@interface SGDJPlaybackIntent : NSObject
@property id player, command;
@property NSUInteger session, epoch;
@property uint64_t publication, mute;
@property SGDJIntentPhase phase;
@property SPTPlayerTrack *target, *anchor, *prepared;
@property SGDJProof *proof;
@property BOOL jump;
@property CFTimeInterval deadline;
@property NSTimer *timer;
@end
@implementation SGDJPlaybackIntent
@end
static SGDJPlaybackIntent *sIntent;

static BOOL carries(SPTPlayerTrack *track, SGDJProof *proof) {
    return isCoreQueued(track) && [proof.token isEqual:track.metadata[kDJCopyRequest]];
}

// Seeing the same token on different UIDs in successive observations is just as ambiguous as
// seeing both in one queue. Current and future are separate occurrences, even for a repeated URI.
static SPTPlayerTrack *observeProof(SGDJProof *proof, SPTPlayerTrack *current, NSArray *future) {
    if (!proof || proof.ambiguous) return nil;
    SPTPlayerTrack *found = nil;
    for (SPTPlayerTrack *track in current ? [@[current] arrayByAddingObjectsFromArray:future ?: @[]] : future) {
        if (!carries(track,proof)) continue;
        if (found || !track.UID.length || ![proof.uri isEqual:SGURIString(track.URI)] ||
            (proof.seenUID && ![proof.seenUID isEqual:track.UID])) {
            proof.ambiguous = YES;
            return nil;
        }
        proof.seenUID = track.UID;
        found = track;
    }
    return found;
}

static BOOL samePlayback(id a,id b);
static BOOL ownsRetirements(id player,SGDJLedger *ledger) {
    id publisher = SGPublishedPlayer();
    return [sRetirements objectForKey:player] == ledger && SGPlayerPublishedSourceEpoch() &&
        (player == publisher || !samePlayback(player,publisher));
}
static void retireOnFreshRead(id<SGDJPhysicalPlayer> player, SGDJLedger *ledger) {
    if (!ownsRetirements(player,ledger)) return;
    for (SGDJProof *proof in ledger.requests.allValues)
        if (!proof.seenUID && CACurrentMediaTime() >= proof.expires) [ledger.requests removeObjectForKey:proof.token];
    if (ledger.fetching || !ledger.requests.count || ![player respondsToSelector:@selector(fetchQueue:on:)]) return;
    SGDJPhysicalIngress *clock = physicalIngress(player);
    uint64_t delivery = atomic_load(&clock->sequence);
    NSMutableSet *observedBeforeFetch = [NSMutableSet set];
    for (SGDJProof *p in ledger.requests.allValues) if (p.seenUID) [observedBeforeFetch addObject:p.token];
    ledger.fetching = YES;
    [player fetchQueue:^(id queue) {
        ledger.fetching = NO;
        if (!ownsRetirements(player,ledger)) return;
        if (delivery != atomic_load(&clock->sequence)) { retireOnFreshRead(player,ledger); return; }
        id revision = revisionOf(queue);
        if (!revision || ![player respondsToSelector:@selector(setQueue:options:loggingParams:)]) return;
        ledger.lastReadRevision = revision;
        SPTPlayerTrack *current = [queue valueForKey:@"track"];
        NSArray *next = physicalTracks(queue);
        NSMutableArray *left = [next mutableCopy];
        NSMutableArray *retiring = [NSMutableArray array];
        BOOL refetch = NO;
        for (SGDJProof *proof in ledger.requests.allValues) {
            if (proof.seenUID && ![observedBeforeFetch containsObject:proof.token]) {
                proof.preObservationRevision = revision; refetch = YES; continue;
            }
            if (!proof.seenUID && CACurrentMediaTime() >= proof.expires) { [ledger.requests removeObjectForKey:proof.token]; continue; }
            SPTPlayerTrack *match = observeProof(proof,current,next);
            if (proof.ambiguous) { [ledger.requests removeObjectForKey:proof.token]; continue; }
            if (!match || sameTrack(match,current)) {
                BOOL absent = proof.seenUID && ![revision isEqual:proof.submittedRevision] &&
                    ![revision isEqual:proof.preObservationRevision];
                if (!match && absent) {
                    for (SPTPlayerTrack *track in current ? [@[current] arrayByAddingObjectsFromArray:next] : next)
                        if ([proof.seenUID isEqual:track.UID] && [proof.uri isEqual:SGURIString(track.URI)]) { absent = NO; break; }
                }
                if (match || absent) {
                    [ledger.requests removeObjectForKey:proof.token];
                    if ([sFailedPreparations[proof.targetKey] isEqual:proof.token]) [sRetryableTokens addObject:proof.token];
                }
                continue;
            }
            if ([revision isEqual:proof.submittedRevision]) continue;
            [left removeObjectIdenticalTo:match];
            [retiring addObject:proof];
        }
        if (left.count != next.count) {
            id edit = physicalEdit(queue,left);
            if (!ownsRetirements(player,ledger)) return;
            if (delivery != atomic_load(&clock->sequence)) {
                retireOnFreshRead(player,ledger); return;
            }
            for (SGDJProof *p in retiring) p.submittedRevision = revision;
            [player setQueue:edit options:nil loggingParams:nil];
        }
        if (refetch) retireOnFreshRead(player,ledger);
    } on:dispatch_get_main_queue()];
}

static void adoptSiblingRetirements(id publisher) {
    for (id old in sRetirements.keyEnumerator.allObjects) {
        if (old == publisher || !samePlayback(old,publisher)) continue;
        SGDJLedger *prior = [sRetirements objectForKey:old];
        [sRetirements removeObjectForKey:old];
        if (!prior.requests.count) continue;
        SGDJLedger *ledger = retirementLedger(publisher);
        for (SGDJProof *proof in prior.requests.allValues) {
            ledger.requests[proof.token] = proof; proof.ledger = ledger;
        }
        [prior.requests removeAllObjects];
        ledger.lastReadRevision = ledger.deliveryRevision = nil;
        dispatch_async(dispatch_get_main_queue(),^{
            if (!ledger.lastReadRevision) retireOnFreshRead(publisher,ledger);
        });
    }
}
static void abandonIntent(BOOL failed);
static void observeRetirements(id player, id queue) {
    SGDJLedger *ledger = [sRetirements objectForKey:player];
    if (!ledger.requests.count) return;
    for (SGDJProof *proof in ledger.requests.allValues) {
        if (!proof.seenUID && CACurrentMediaTime() >= proof.expires) [ledger.requests removeObjectForKey:proof.token];
        else observeProof(proof,[queue valueForKey:@"track"],physicalTracks(queue));
    }
    id rev = revisionOf(queue);
    if (!rev || [rev isEqual:ledger.deliveryRevision]) return;
    ledger.deliveryRevision = rev;
    if (![rev isEqual:ledger.lastReadRevision]) retireOnFreshRead(player,ledger);
}

static void abandonIntent(BOOL failed) {
    SGDJPlaybackIntent *intent = sIntent;
    if (!intent) return;
    SGDJLedger *ledger = nil;
    if (intent.proof && !intent.proof.ambiguous) {
        ledger = retirementLedger(intent.player);
        intent.proof.ledger = ledger;
        ledger.requests[intent.proof.token] = intent.proof;
        intent.proof.expires = CACurrentMediaTime()+kLandingSeconds;
    }
    if (failed && intent.proof) sFailedPreparations[intent.proof.targetKey] = intent.proof.token;
    sIntent = nil;
    [intent.timer invalidate];
    if (intent.mute) SGPlayerEndDJMute(intent.mute);
    if (ledger) {
        id player = intent.player;
        NSString *token = intent.proof.token;
        SGDJProof *proof = intent.proof;
        dispatch_async(dispatch_get_main_queue(),^{
            if (ledger.requests[token] && !ledger.lastReadRevision) retireOnFreshRead(player,ledger);
        });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(kLandingSeconds*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
            if (!proof.seenUID) [proof.ledger.requests removeObjectForKey:token];
        });
        ledger.lastReadRevision = ledger.deliveryRevision = nil;
    }
}

static id skipForward(SPTPlayerTrack *to) {
    sAdvancing = YES;
    @try {
        id<SPTPlayer> p = queuePlayer();
        return to ? [p skipToNextTrackWithOptions:nil track:to] : [p skipToNextTrackWithOptions:nil];
    } @finally { sAdvancing = NO; }
}
static BOOL canMuteDJLocally(void) {
    return !SGPlayerPlaybackIsRemote() && SGPlayerMusicOutput() && SGPlayerSpeedAllowed();
}
static BOOL manualPrefix(NSArray *tracks) {
    for (SPTPlayerTrack *track in tracks) {
        if (!isCoreQueued(track)) break;
        if (!sIntent.proof || !carries(track,sIntent.proof) || sIntent.proof.ambiguous) return YES;
    }
    return NO;
}
static BOOL prefixHasPriority(void) {
    return sHandPrefix.count || manualPrefix(SGPlayerState().future);
}
static void expireIntent(SGDJPlaybackIntent *intent, CFTimeInterval now) {
    if (intent == sIntent && now >= intent.deadline) abandonIntent(YES);
}
static void armDeadline(SGDJPlaybackIntent *intent,NSTimeInterval timeout) {
    [intent.timer invalidate];
    intent.deadline = CACurrentMediaTime()+timeout;
    __weak SGDJPlaybackIntent *weak = intent;
    intent.timer = [NSTimer timerWithTimeInterval:timeout repeats:NO block:^(NSTimer *timer) {
        SGDJPlaybackIntent *pending = weak;
        if (pending) expireIntent(pending,CACurrentMediaTime());
    }];
    [NSRunLoop.mainRunLoop addTimer:intent.timer forMode:NSRunLoopCommonModes];
}
static SGDJPlaybackIntent *beginIntent(SPTPlayerTrack *target, BOOL prepare, BOOL jump, SPTPlayerTrack *anchor) {
    if (!target.UID.length || !sessionPlayer || !sSetDeterminate || prefixHasPriority()) return nil;
    if (sIntent && sameTrack(sIntent.target,target) && !anchor) {
        BOOL startJump = jump && !sIntent.jump;
        sIntent.jump |= jump;
        if (startJump && sIntent.prepared) sIntent.command = skipForward(sIntent.prepared);
        return sIntent;
    }
    abandonIntent(NO);
    id wrapper = prepare ? queueWrapper() : nil;
    NSString *failedToken = sFailedPreparations[trackKey(target)];
    if (prepare && jump && failedToken && [sRetryableTokens containsObject:failedToken]) {
        [sRetryableTokens removeObject:failedToken]; [sFailedPreparations removeObjectForKey:trackKey(target)];
        failedToken = nil;
    }
    if (prepare && (sPreparationDisabled || failedToken ||
        ![wrapper respondsToSelector:@selector(queueTrack:)])) return nil;
    SGDJPlaybackIntent *intent = [SGDJPlaybackIntent new];
    intent.player = sessionPlayer; intent.session = sQueueSessionGeneration; intent.epoch = sSetEpoch;
    intent.publication = SGPlayerPublicationSerial(); intent.target = target; intent.jump = jump; intent.anchor = anchor;
    intent.phase = anchor ? SGDJAwaitAnchor : prepare ? SGDJAwaitIdentity : SGDJAwaitLanding;
    NSTimeInterval timeout = prepare && !anchor ? kIdentitySeconds : kLandingSeconds;
    sIntent = intent;
    armDeadline(intent,timeout);
    if (anchor && prepare) intent.mute = SGPlayerArmDJMute(timeout);
    if (prepare) {
        SGDJProof *proof = [SGDJProof new];
        proof.uri = SGURIString(target.URI); proof.token = NSUUID.UUID.UUIDString;
        proof.targetKey = trackKey(target);
        intent.proof = proof;
        SPTPlayerTrack *command = [target copy];
        NSMutableDictionary *metadata = [target.metadata mutableCopy] ?: [NSMutableDictionary dictionary];
        metadata[kDJCopyRequest] = proof.token; [command setValue:metadata forKey:@"metadata"];
        intent.command = ((id (*)(id,SEL,id))objc_msgSend)(wrapper,@selector(queueTrack:),command);
    }
    if (sIntent == intent && anchor) intent.command = skipForward(anchor);
    else if (sIntent == intent && !prepare && jump) intent.command = skipForward(target);
    return intent;
}

static SPTPlayerTrack *acceptArrival(SPTPlayerState *state) {
    SGDJPlaybackIntent *intent = sIntent;
    if (!intent || intent.player != sessionPlayer || intent.session != sQueueSessionGeneration || intent.epoch != sSetEpoch ||
        intent.publication >= SGPlayerPublicationSerial()) return nil;
    if (state.isPaused) { abandonIntent(NO); return nil; }
    if (CACurrentMediaTime() >= intent.deadline) { abandonIntent(YES); return nil; }
    SPTPlayerTrack *match = observeProof(intent.proof,state.track,state.future);
    if (intent.proof.ambiguous) { sPreparationDisabled = YES; abandonIntent(YES); return nil; }
    if (match) intent.prepared = match;
    BOOL arrived = sameTrack(intent.target,state.track) || (match && match == state.track);
    if (!arrived && manualPrefix(state.future)) { abandonIntent(NO); return nil; }
    if (intent.phase == SGDJAwaitAnchor) {
        if (!arrived && !sameTrack(intent.anchor,state.track)) return nil;
        intent.phase = SGDJAwaitIdentity;
    }
    if (intent.phase == SGDJAwaitIdentity && !sameTrack(intent.target,state.track) && match && match != state.track) {
        intent.phase = intent.jump ? SGDJAwaitJump : SGDJAwaitLanding;
        if (!intent.mute) armDeadline(intent,kLandingSeconds+(intent.jump ? 0 : MAX(0,state.duration-state.position)));
    }
    if (!arrived && intent.phase == SGDJAwaitJump) return match;
    if (!arrived) return nil;
    if (match == state.track) intent.proof = nil;
    abandonIntent(NO);
    hideTrack(intent.target,@"accepted target arrival");
    if (!sPlayed) sPlayed = [NSMutableArray array];
    if (playedIndex(intent.target.UID) == NSNotFound) [sPlayed addObject:intent.target];
    return nil;
}
static id landAtSegmentEnd(SPTPlayerTrack *target);
static id advanceTo(SPTPlayerTrack *target, BOOL voiceFirst) {
    if (!target || prefixHasPriority()) return nil;
    for (SPTPlayerTrack *t in SGPlayerState().future) {
        if (isCardRow(target) && isDJTrack(t) && [target.UID isEqual:t.UID]) return beginIntent(t,NO,YES,target);
        if (voiceFirst && isCardRow(t) && isDJTrack(target) && [t.UID isEqual:target.UID]) return beginIntent(target,NO,YES,t);
        if (isCardRow(target)) continue;
        if (sameTrack(t,target)) return beginIntent(t,NO,YES,nil);
    }
    if (isCardRow(target)) return nil;
    return canMuteDJLocally() ? landAtSegmentEnd(target) : beginIntent(target,YES,YES,nil);
}
static id landAtSegmentEnd(SPTPlayerTrack *target) {
    if (!target || !canMuteDJLocally() || prefixHasPriority()) return nil;
    SPTPlayerTrack *anchor = nil;
    for (SPTPlayerTrack *t in SGPlayerState().future) {
        if ([SGURIString(t.URI) isEqual:@"spotify:delimiter"]) break;
        if (!isCoreQueued(t) && isDJTrack(t)) anchor = t;
    }
    return beginIntent(target,YES,YES,sameTrack(anchor,target) ? nil : anchor);
}
static void queueAhead(void) {
    SPTPlayerState *state = SGPlayerState();
    if (!sDJActive || !sSetDeterminate || sPickingSegment || state.isPaused || prefixHasPriority()) return;
    SPTPlayerTrack *want = wantedNext();
    if (!want || sameTrack(state.future.firstObject,want) || [sCardTracks objectForKey:want.UID]) return;
    beginIntent(want,YES,NO,nil);
}

static NSArray *projectedRows(SPTPlayerState *state, NSArray *physical) {
    NSMutableArray *hand = [NSMutableArray array];
    for (SPTPlayerTrack *t in physical) {
        if (!isCoreQueued(t)) break;
        if (!sIntent.prepared || !sameTrack(t,sIntent.prepared) || !carries(t,sIntent.proof)) [hand addObject:t];
    }
    sHandPrefix = [hand copy];
    NSMutableArray *shown = [NSMutableArray array];
    for (SPTPlayerTrack *row in djFuture(state.future)) {
        if (isHidden(row) || wasPlayed(originalOf(row).UID) || sameTrack(originalOf(row),state.track)) continue;
        [shown addObject:row];
    }
    if (sOrdered) shown = arrangedRows(shown,state);
    sAheadContext = state.contextURI;
    sInjected = [shown copy];
    sQueue = [hand arrayByAddingObjectsFromArray:shown];
    return sQueue;
}
