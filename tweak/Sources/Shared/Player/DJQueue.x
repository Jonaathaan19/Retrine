#import "Core/SGCore.h"
#import "DJQueue.h"
#import "DJPick.h"
#import "DJQueueHeader.h"
#import "SpeedPitch.h"
#import "Shared/AlbumQueue/AlbumQueueNotice.h"
#import <objc/message.h>
#import <os/lock.h>
#import <stdatomic.h>

// Listening history is not part of an exported diagnostic.
#undef SGLog
#define SGLog(fmt, ...) os_log_debug(OS_LOG_DEFAULT, "DJ queue: %{private}s", [NSString stringWithFormat:(fmt), ##__VA_ARGS__].UTF8String)

static NSMutableOrderedSet *sPicked;
#include "DJQueueState.inc"
#include "DJQueuePlayback.inc"
#include "DJQueueTransitions.inc"
#include "DJQueueHistory.inc"

@interface SGDJSourceReceipt : NSObject
@property id player, owner, physical, envelope;
@property SPTPlayerTrack *current;
@property NSUInteger session;
@property uint64_t ingress, domain;
@end
@implementation SGDJSourceReceipt
@end
@interface SGDJRenderReceipt : NSObject
@property(nonatomic,weak) SGDJSourceReceipt *source;
@property NSUInteger epoch, version;
@property NSHashTable *delivered;
@end
@implementation SGDJRenderReceipt
- (void)dealloc {
    // Emptying a weak NSHashTable autoreleases its live entries; don't carry them into the next redraw.
    @autoreleasepool { [_delivered removeAllObjects]; }
}
@end
@interface SGDJPassage : NSObject
@property(nonatomic,weak) id player, current;
@property id revision;
@property(copy) NSArray *rows;
@property NSUInteger session;
@property BOOL unsolicited;
@end
@implementation SGDJPassage
@end
@interface SGDJRowBridge : NSObject
+ (Class)diffableBaseClassForDataSource:(id)source;
+ (NSString *)rowIDInTable:(UITableView *)table atIndexPath:(NSIndexPath *)path;
@end
@interface SGDJGesture : NSObject
@property(nonatomic,weak) UIViewController *owner;
@property(nonatomic,weak) UITableView *table;
@property(nonatomic,weak) id source;
@property id player;
@property NSUInteger session, epoch, version;
@property uint64_t domain;
@property uint64_t ingress;
@property id revision;
@property(copy) NSString *uid, *uri;
@property BOOL physical, after, cancelled;
@property NSIndexPath *from, *to;
@property SGDJGesture *destination;
@end
@implementation SGDJGesture
@end
static char kRenderReceipt, kPassage, kLift, kSwipe, kReload;
static NSUInteger sProjectionVersion;
static SGDJSourceReceipt *sSource;
typedef void (^SGDJEndpoint)(id reader,id player,id queue);
@interface SGDJRegistration : NSObject
@property(nonatomic,weak) id reader, player;
@property(copy) SGDJEndpoint endpoint;
@property BOOL ready;
@end
@implementation SGDJRegistration
@end
@interface SGDJIngressRecord : NSObject
@property SGDJSourceReceipt *snapshot;
@property SGDJRegistration *binding;
@property BOOL unsolicited;
@end
@implementation SGDJIngressRecord
@end
static NSMutableArray<SGDJIngressRecord *> *sInbox;
static NSMapTable<id,SGDJRegistration *> *sEndpoints;
@protocol SGQueueReader <NSObject>
- (void)player:(id)p queueDidChange:(id)q;
@end
static BOOL matchesReportRevision(id physical) {
    id revision = reportRevision(SGPlayerState());
    return !revision || [revision isEqual:revisionOf(physical)];
}
static Ivar objectField(Class cls,const char *name) {
    Ivar field = class_getInstanceVariable(cls,name);
    return field && ivar_getTypeEncoding(field)[0] == '@' ? field : NULL;
}
static BOOL samePlayback(id a,id b) {
    if (!a || !b) return NO;
    if (a == b) return YES;
    static Class cls;
    static Ivar subscription, identifier;
    static SEL getter;
    static dispatch_once_t once;
    dispatch_once(&once,^{
        cls = NSClassFromString(@"SPTEsperantoPlayer");
        subscription = objectField(cls,"_subscription");
        SEL sel = NSSelectorFromString(@"logicalPlaybackIdentifier");
        Method method = class_getInstanceMethod(cls,sel);
        char type[2] = {};
        if (method) method_getReturnType(method,type,sizeof(type));
        if (type[0] == '@') getter = sel;
        else identifier = objectField(cls,"_logicalPlaybackIdentifier");
    });
    if (!subscription || (!getter && !identifier) || ![a isKindOfClass:cls] || ![b isKindOfClass:cls]) return NO;
    id left = object_getIvar(a,subscription), right = object_getIvar(b,subscription);
    if (!left || left != right) return NO;
    id la = getter ? ((id (*)(id,SEL))objc_msgSend)(a,getter) : object_getIvar(a,identifier);
    id lb = getter ? ((id (*)(id,SEL))objc_msgSend)(b,getter) : object_getIvar(b,identifier);
    return equalField(la,lb);
}
static BOOL currentSession(SGDJSourceReceipt *s) {
    return s.owner && sDJActive && s.owner == sessionPlayer && s.session == sQueueSessionGeneration &&
        s.domain && s.domain == SGPlayerPublishedSourceEpoch() && s.owner == SGPublishedPlayer() && samePlayback(s.player,s.owner);
}
static BOOL matchingSnapshot(SGDJSourceReceipt *s) {
    return currentSession(s) && s.current.UID.length && sameTrack(s.current,SGPlayerState().track) && matchesReportRevision(s.physical);
}
static BOOL validSource(SGDJSourceReceipt *s) {
    return s == sSource && matchingSnapshot(s);
}
static NSArray *acceptedPhysical(SPTPlayerState *state) {
    return validSource(sSource) ? physicalTracks(sSource.physical) : state.future;
}
@interface SGDJPlayableSnapshot ()
@property(nonatomic,copy,readwrite) NSArray<SPTPlayerTrack *> *tracks;
@property(nonatomic,weak) id owner;
@property(nonatomic,weak) NSArray *projection;
@property NSUInteger session, epoch;
@property uint64_t domain;
@end
@implementation SGDJPlayableSnapshot
@end
NSNotificationName const SGDJQueueDidChangeNotification = @"SGDJQueueDidChange";
static SGDJPlayableSnapshot *sPlayable;
static BOOL sPlayableMissed;
static BOOL playableCurrent(void) {
    return sDJActive && sSetDeterminate && sessionPlayer && sessionPlayer == SGPublishedPlayer() &&
        sQueueDomain && sQueueDomain == SGPlayerPublishedSourceEpoch() &&
        sProjectedPublication == SGPlayerPublicationSerial() && sProjectionInput == SGPlayerState();
}
static BOOL playableMatchesProjection(void) {
    return sPlayable && sPlayable.owner == sessionPlayer && sPlayable.domain == sQueueDomain &&
        sPlayable.session == sQueueSessionGeneration && sPlayable.epoch == sSetEpoch && sPlayable.projection == sShownRows;
}
SGDJPlayableSnapshot *SGDJQueuePlayableSnapshot(void) {
    if (!NSThread.isMainThread) return nil;
    if (!playableCurrent() || !playableMatchesProjection()) {
        if (sPlayable) sPlayableMissed = YES;
        return nil;
    }
    return sPlayable;
}
static void publishPlayable(void) {
    BOOL current = playableCurrent();
    if (current && playableMatchesProjection()) {
        if (!sPlayableMissed) return;
    } else if (current) {
        SGDJPlayableSnapshot *snapshot = [SGDJPlayableSnapshot new];
        snapshot.owner = sessionPlayer; snapshot.domain = sQueueDomain; snapshot.session = sQueueSessionGeneration;
        snapshot.epoch = sSetEpoch; snapshot.projection = sShownRows;
        NSMutableArray *tracks = [NSMutableArray array];
        for (SPTPlayerTrack *row in sShownRows) if (isDJTrack(row)) [tracks addObject:row];
        snapshot.tracks = tracks; sPlayable = snapshot;
    } else if (sPlayable) sPlayable = nil;
    else return;
    sPlayableMissed = NO;
    static BOOL scheduled;
    if (scheduled) return;
    scheduled = YES;
    dispatch_async(dispatch_get_main_queue(),^{
        scheduled = NO;
        [NSNotificationCenter.defaultCenter postNotificationName:SGDJQueueDidChangeNotification object:nil];
    });
}
static BOOL validRender(SGDJRenderReceipt *r) {
    return r && validSource(r.source) && r == envelopeReceipt(r.source.envelope) &&
        r.epoch == sSetEpoch && r.version == sProjectionVersion;
}
static void clearOwnedSelection(void);
static void invalidateProjection(void) { ++sProjectionVersion; clearOwnedSelection(); }
static void installQueueCopy(id queue);
static void tagRender(id envelope,SGDJRenderReceipt *r) {
    if (!envelope) return;
    objc_setAssociatedObject(envelope,&kRenderReceipt,r,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    id track = [envelope valueForKey:@"track"];
    if (track) objc_setAssociatedObject(track,&kRenderReceipt,r,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static id envelopeFor(id physical,SPTPlayerTrack *track,NSArray *rows,SGDJRenderReceipt *r) {
    installQueueCopy(physical);
    id envelope = [physical copy]; SPTPlayerTrack *current = [track copy];
    [envelope setValue:current forKey:@"track"];
    if (rows) [envelope setValue:[rows copy] forKey:@"nextTracks"];
    tagRender(envelope,r);
    return envelope;
}
static id render(SGDJSourceReceipt *source) {
    if (!validSource(source)) return nil;
    NSArray *rows = physicalTracks(source.physical);
    BOOL projected = sSetDeterminate;
    if (projected) {
        updateProjection(SGPlayerState(),rows);
        publishPlayable();
        NSMutableArray *display = [sQueue mutableCopy];
        for (NSUInteger i = sHandPrefix.count; i < display.count; ++i) {
            SPTPlayerTrack *row = display[i];
            if (![row.metadata[@"hidden"] isEqual:@"true"]) continue;
            NSMutableDictionary *metadata = [row.metadata mutableCopy];
            [metadata removeObjectForKey:@"hidden"];
            SPTPlayerTrack *copy = [row copy];
            [copy setValue:[metadata copy] forKey:@"metadata"];
            display[i] = copy;
        }
        rows = display;
    }
    SGDJRenderReceipt *r = [SGDJRenderReceipt new];
    r.delivered = [NSHashTable weakObjectsHashTable];
    r.source = source; r.epoch = sSetEpoch; r.version = sProjectionVersion;
    source.envelope = envelopeFor(source.physical,source.current,rows,r);
    return source.envelope;
}
static SGDJRenderReceipt *envelopeReceipt(id envelope) {
    return objc_getAssociatedObject(envelope,&kRenderReceipt) ?: objc_getAssociatedObject([envelope valueForKey:@"track"],&kRenderReceipt);
}
static void forwardEnvelope(id reader,id player,id envelope,SGDJEndpoint endpoint,SGDJRegistration *expected) {
    SGDJRenderReceipt *r = envelopeReceipt(envelope);
    if (!NSThread.isMainThread) {
        __weak id weakReader = reader;
        dispatch_async(dispatch_get_main_queue(),^{
            id live = weakReader;
            if (live) forwardEnvelope(live,player,envelope,endpoint,expected);
        }); return;
    }
    if (!validRender(r) || !samePlayback(player,r.source.player)) return;
    @synchronized (SGDJRegistration.class) {
        SGDJRegistration *binding = [sEndpoints objectForKey:reader];
        if (binding != expected || (binding && (!binding.ready || binding.player != player))) return;
        id recipient = binding ?: reader;
        if ([r.delivered containsObject:recipient]) return;
        [r.delivered addObject:recipient];
    }
    endpoint(reader,player,envelope);
}
static void drainIngress(SGDJSourceReceipt *reply,NSUInteger epoch,NSUInteger version,SGDJRegistration *passed);
static SGDJRegistration *firstBinding(id player) {
    @synchronized (SGDJRegistration.class) {
        for (SGDJRegistration *binding in sEndpoints.objectEnumerator)
            if (binding.ready && samePlayback(binding.player,player) && binding.reader) return binding;
    }
    return nil;
}
static BOOL needsQueueRecovery(void) {
    return sDJActive && sSetDeterminate && !validSource(sSource) && firstBinding(sessionPlayer);
}
static void dispatchBinding(SGDJRegistration *binding,id envelope) {
    id reader = binding.reader, player = binding.player;
    if (reader) forwardEnvelope(reader,player,envelope,binding.endpoint,binding);
}
static void fanOut(id envelope) {
    NSArray *targets;
    @autoreleasepool {
        @synchronized (SGDJRegistration.class) { targets = sEndpoints.objectEnumerator.allObjects; }
    }
    for (SGDJRegistration *binding in targets) @autoreleasepool {
        if (!validRender(envelopeReceipt(envelope))) break;
        dispatchBinding(binding,envelope);
    }
}
static SGDJSourceReceipt *snapshotOf(id player,id queue) {
    SGDJSourceReceipt *s = [SGDJSourceReceipt new];
    s.player = player; s.physical = [queue copy]; s.current = [[s.physical valueForKey:@"track"] copy];
    return s;
}
static void redrawSources(void) {
    SGDJSourceReceipt *source = sSource;
    id envelope = render(source);
    if (!envelope) {
        id<SGDJPhysicalPlayer> player = sessionPlayer;
        uint64_t domain = SGPlayerPublishedSourceEpoch();
        NSUInteger session = sQueueSessionGeneration, epoch = sSetEpoch, version = sProjectionVersion;
        if (!domain || !needsQueueRecovery() ||
            (id)player != SGPublishedPlayer() || ![player respondsToSelector:@selector(fetchQueue:on:)]) return;
        [player fetchQueue:^(id queue){
            SGDJSourceReceipt *reply = envelopeReceipt(queue) ? nil : snapshotOf(player,queue);
            reply.owner = player; reply.session = session; reply.domain = domain;
            drainIngress(reply,epoch,version,nil);
        } on:dispatch_get_main_queue()];
        return;
    }
    fanOut(envelope);
}
static void refreshReaders(void) {
    saveSession();
    if (playableCurrent() && !validSource(sSource)) {
        SPTPlayerState *state = SGPlayerState();
        updateProjection(state,state.future);
        publishPlayable();
    }
    SGPlayerProjectionChanged();
    redrawSources();
}
static SGDJPassage *passageOf(id queue) {
    SGDJPassage *pass = objc_getAssociatedObject(queue,&kPassage);
    if (!pass || pass.current != [queue valueForKey:@"track"]) return nil;
    id revision = revisionOf(queue);
    return (pass.revision == revision || [pass.revision isEqual:revision]) && [pass.rows isEqual:physicalTracks(queue)] ? pass : nil;
}
static void bindPassage(id queue,id player,NSUInteger session,BOOL unsolicited) {
    SGDJPassage *pass = [SGDJPassage new];
    pass.player = player; pass.current = [queue valueForKey:@"track"];
    pass.revision = revisionOf(queue); pass.rows = physicalTracks(queue); pass.session = session;
    pass.unsolicited = unsolicited;
    objc_setAssociatedObject(queue,&kPassage,pass,OBJC_ASSOCIATION_RETAIN);
}
static void installQueueCopy(id queue) {
    static char installed;
    Class cls = object_getClass(queue);
    if (!objc_getAssociatedObject(cls,&installed)) @synchronized (cls) {
        if (!objc_getAssociatedObject(cls,&installed)) {
            SEL copy = @selector(copyWithZone:);
            Method method = class_getInstanceMethod(cls,copy);
            if (method) {
                typedef id (*QueueCopy)(id,SEL,NSZone *) __attribute__((ns_returns_retained));
                QueueCopy prior = (QueueCopy)method_getImplementation(method);
                IMP imp = imp_implementationWithBlock(^id(id queue,NSZone *zone) __attribute__((ns_returns_retained)) {
                    id result = prior(queue,copy,zone);
                    SGDJRenderReceipt *r = envelopeReceipt(queue);
                    if (r) tagRender(result,r);
                    SGDJPassage *pass = passageOf(queue);
                    if (pass && result != queue) bindPassage(result,pass.player,pass.session,pass.unsolicited);
                    return result;
                });
                class_replaceMethod(cls,copy,imp,method_getTypeEncoding(method));
            }
            objc_setAssociatedObject(cls,&installed,@YES,OBJC_ASSOCIATION_RETAIN);
        }
    }
}
static void passQueue(id reader,id player,id queue,SGDJEndpoint original,NSUInteger session,BOOL unsolicited) {
    installQueueCopy(queue);
    bindPassage(queue,player,session,unsolicited);
    original(reader,player,queue);
}
static SGDJEndpoint boundEndpoint(SGDJRegistration *binding,id reader) {
    @synchronized (SGDJRegistration.class) {
        return reader && binding.ready && [sEndpoints objectForKey:reader] == binding ? binding.endpoint : nil;
    }
}
static void deliverIngressDecision(NSArray *observed,SGDJSourceReceipt *decision,SGDJSourceReceipt *recovery,
                                  SGDJRegistration *preferred,uint64_t latest,BOOL activate);
static void drainIngress(SGDJSourceReceipt *reply,NSUInteger epoch,NSUInteger version,SGDJRegistration *passed) {
    SGDJPhysicalIngress *clock = reply ? physicalIngress(reply.owner) : nil;
    SGDJSourceReceipt *winner = nil;
    uint64_t latest = 0;
    SGDJRegistration *preferred = reply ? firstBinding(reply.owner) : nil;
    NSMutableArray *observed = nil;
    BOOL activate = NO, recovery = NO;
    if (passed) @synchronized (SGDJRegistration.class) {
        id reader = passed.reader;
        SGDJRegistration *current = reader ? [sEndpoints objectForKey:reader] : nil;
        if (current == passed) {
            activate = sDJActive && samePlayback(passed.player,sessionPlayer) && !firstBinding(passed.player);
            passed.ready = YES;
        } else if (current.ready && sDJActive && samePlayback(current.player,sessionPlayer)) {
            // The completed raw delivery may have overwritten this binding's projection.
            [envelopeReceipt(sSource.envelope).delivered removeObject:current];
        }
    }
    for (;;) {
        recovery = !winner && reply && epoch == sSetEpoch && version == sProjectionVersion &&
            matchingSnapshot(reply) && needsQueueRecovery();
        os_unfair_lock_lock(&sIngressLock);
        NSArray *batch = sInbox; sInbox = nil;
        if (!batch && recovery) reply.ingress = ++clock->sequence;
        os_unfair_lock_unlock(&sIngressLock);
        if (!batch) break;
        if (!observed) observed = [NSMutableArray array];
        [observed addObjectsFromArray:batch];
        for (SGDJIngressRecord *record in batch) {
            SGDJSourceReceipt *s = record.snapshot;
            if (!s.owner) continue;
            SGDJRegistration *binding = record.binding;
            BOOL current = currentSession(s);
            @synchronized (SGDJRegistration.class) {
                id live = binding.reader;
                if (live && [sEndpoints objectForKey:live] == binding && !binding.ready) {
                    if (!current && sDJActive && samePlayback(binding.player,sessionPlayer) && !firstBinding(sessionPlayer))
                        activate = YES;
                    binding.ready = YES;
                }
            }
            if (!current) continue;
            latest = s.ingress;
            if (matchingSnapshot(s)) { winner = s; preferred = binding; }
        }
        if (!reply || winner) { recovery = NO; break; }
    }
    if (!observed && !recovery && !passed) return;
    SGDJSourceReceipt *decision = winner ?: (validSource(sSource) ? sSource : recovery ? reply : nil);
    @try {
        deliverIngressDecision(observed,decision,recovery ? reply : nil,preferred,latest,activate);
    } @finally {
        for (SGDJIngressRecord *record in observed) {
            id owner = record.snapshot.owner;
            if (owner) --physicalIngress(owner)->pending;
        }
    }
}
static void deliverIngressDecision(NSArray *observed,SGDJSourceReceipt *decision,SGDJSourceReceipt *recovery,
                                  SGDJRegistration *preferred,uint64_t latest,BOOL activate) {
    sSource = decision;
    for (SGDJIngressRecord *record in observed) {
        SGDJSourceReceipt *s = record.snapshot;
        observeRetirements(s.owner ?: s.player,s.physical);
        if (s.owner && !samePlayback(s.player,SGPublishedPlayer())) {
            id reader = record.binding.reader;
            SGDJEndpoint endpoint = boundEndpoint(record.binding,reader);
            if (endpoint) passQueue(reader,record.binding.player,s.physical,endpoint,s.session,record.unsolicited);
        }
    }
    if (recovery) observeRetirements(recovery.owner,recovery.physical);
    if (decision) {
        if (!validSource(decision)) return;
        id envelope = decision.envelope;
        if (!validRender(envelopeReceipt(envelope))) envelope = render(decision);
        if (envelope) {
            @autoreleasepool { dispatchBinding(preferred,envelope); }
            fanOut(envelope);
        }
        return;
    }
    if (validSource(sSource)) return;
    for (SGDJIngressRecord *stale in observed.reverseObjectEnumerator) {
        SGDJSourceReceipt *s = stale.snapshot;
        if (!currentSession(s)) continue;
        id reader = stale.binding.reader;
        SGDJEndpoint endpoint = boundEndpoint(stale.binding,reader);
        if (!endpoint) continue;
        if (!samePlayback(stale.binding.player,s.owner)) continue;
        passQueue(reader,stale.binding.player,s.physical,endpoint,s.session,stale.unsolicited);
        if (stale.unsolicited && currentSession(s) && latest == atomic_load(&physicalIngress(s.owner)->sequence) && needsQueueRecovery() &&
            sAcceptedTrack && sameTrack(sAcceptedTrack,SGPlayerState().track) &&
            equalField(sAcceptedRevision,reportRevision(SGPlayerState())) &&
            (sStaleAttemptSession != s.session || sStaleAttemptEpoch != sSetEpoch ||
             !sameTrack(sStaleAttemptTrack,sAcceptedTrack) || !equalField(sStaleAttemptRevision,sAcceptedRevision))) {
            sStaleAttemptSession = s.session; sStaleAttemptEpoch = sSetEpoch;
            sStaleAttemptTrack = sAcceptedTrack; sStaleAttemptRevision = sAcceptedRevision;
            redrawSources();
        }
        return;
    }
    if (activate && needsQueueRecovery()) redrawSources();
}
static void enqueueLocked(SGDJIngressRecord *record,SGDJPhysicalIngress *clock) {
    if (record.snapshot.owner) ++clock->pending;
    record.snapshot.ingress = clock ? ++clock->sequence : 0;
    if (!sInbox) sInbox = [NSMutableArray array];
    [sInbox addObject:record];
}
static void deliverQueue(id reader,id player,id queue,BOOL unsolicited,SGDJEndpoint original) {
    if (envelopeReceipt(queue)) {
        SGDJRegistration *binding;
        @synchronized (SGDJRegistration.class) { binding = [sEndpoints objectForKey:reader]; }
        forwardEnvelope(reader,player,queue,original,binding); return;
    }
    SGDJPassage *pass = passageOf(queue);
    SGDJIngressRecord *record = [SGDJIngressRecord new];
    SGDJSourceReceipt *s = snapshotOf(player,queue);
    record.snapshot = s; record.unsolicited = unsolicited && (!pass || pass.unsolicited);
    SGDJRegistration *binding = [SGDJRegistration new];
    binding.reader = reader; binding.player = player; binding.endpoint = original;
    record.binding = binding;
    BOOL forwardedPass = pass && samePlayback(pass.player,player);
    for (;;) {
        os_unfair_lock_lock(&sIngressLock);
        s.session = sQueueSessionGeneration;
        if (sDJActive && forwardedPass && pass.session != s.session) {
            os_unfair_lock_unlock(&sIngressLock);
            return;
        }
        id owner = sDJActive ? sessionPlayer : nil;
        os_unfair_lock_unlock(&sIngressLock);
        s.owner = samePlayback(player,owner) ? owner : nil;
        SGDJPhysicalIngress *clock = physicalIngress(s.owner ?: player);
        @synchronized (SGDJRegistration.class) {
            if (!sEndpoints) sEndpoints = [NSMapTable mapTableWithKeyOptions:NSPointerFunctionsWeakMemory |
                NSPointerFunctionsObjectPointerPersonality valueOptions:NSPointerFunctionsStrongMemory];
            os_unfair_lock_lock(&sIngressLock);
            if (s.session != sQueueSessionGeneration) {
                os_unfair_lock_unlock(&sIngressLock);
                continue;
            }
            s.domain = s.owner ? sQueueDomain : 0;
            [sEndpoints setObject:binding forKey:reader];
            enqueueLocked(record,clock);
            os_unfair_lock_unlock(&sIngressLock);
        }
        break;
    }
    if (!s.owner) passQueue(reader,player,queue,original,s.session,record.unsolicited);
    SGDJRegistration *passed = s.owner ? nil : binding;
    if (NSThread.isMainThread) drainIngress(nil,0,0,passed);
    else dispatch_async(dispatch_get_main_queue(),^{ drainIngress(nil,0,0,passed); });
}
%hook _TtC14Queue_ViewImpl22PlayerStateEventSource
- (void)player:(id)p queueDidChange:(id)q {
    void (*imp)(id,SEL,id,id) = &%orig;
    deliverQueue(self,p,q,YES,^(id r,id player,id queue){ imp(r,@selector(player:queueDidChange:),player,queue); });
}
%end
%hook _TtC14Queue_ViewImpl20QueuedTracksObserver
- (void)player:(id)p queueDidChange:(id)q {
    void (*imp)(id,SEL,id,id) = &%orig;
    deliverQueue(self,p,q,YES,^(id r,id player,id queue){ imp(r,@selector(player:queueDidChange:),player,queue); });
}
%end
%hook _TtC16Queue_UpNextImpl19UpNextTrackProvider
- (void)player:(id)p queueDidChange:(id)q {
    void (*imp)(id,SEL,id,id) = &%orig;
    deliverQueue(self,p,q,YES,^(id r,id player,id queue){ imp(r,@selector(player:queueDidChange:),player,queue); });
}
%end

static NSUInteger uniqueRow(NSArray<SPTPlayerTrack *> *rows,NSString *uid) {
    if (!uid.length) return NSNotFound;
    NSUInteger found = NSNotFound;
    for (NSUInteger i=0;i<rows.count;i++) if ([uid isEqual:rows[i].UID]) {
        if (found != NSNotFound) return NSNotFound;
        found = i;
    }
    return found;
}
static NSString *displayUID(UITableView *table,NSIndexPath *path) {
    return path ? [SGDJRowBridge rowIDInTable:table atIndexPath:path] : nil;
}
static UITableView *tableInPage(UIView *root) {
    BOOL (^visibleTable)(UIView *) = ^BOOL(UIView *v){
        if (![v isKindOfClass:UITableView.class]) return NO;
        for (UIView *node=v;node;node=node.superview) if (node.hidden || node.alpha <= 0.01) return NO;
        return YES;
    };
    return visibleTable(root) ? (id)root : (id)descendant(root,visibleTable);
}
static SGDJGesture *captureIn(UIViewController *owner,UITableView *table,NSIndexPath *path) {
    uint64_t domain = SGPlayerPublishedSourceEpoch();
    if (!domain || !sDJActive || !sSetDeterminate || sessionPlayer != SGPublishedPlayer() ||
        owner.viewIfLoaded != sQueuePageView || !table || table != tableInPage(sQueuePageView)) return nil;
    NSString *uid = displayUID(table,path);
    NSUInteger i = uniqueRow(sQueue,uid);
    if (i == NSNotFound) { SGLog(@"queue edit refused: %@ display UID at %@",uid.length ? @"unknown or ambiguous" : @"missing",path); return nil; }
    SGDJGesture *g = [SGDJGesture new]; g.owner = owner; g.table = table; g.source = table.dataSource;
    g.player = sessionPlayer; g.domain = domain; g.session = sQueueSessionGeneration; g.epoch = sSetEpoch;
    g.version = sProjectionVersion; g.from = path; g.uid = uid; g.uri = SGURIString(sQueue[i].URI); g.physical = i<sHandPrefix.count;
    if (g.physical) {
        if (!validSource(sSource) || sSource.ingress != atomic_load(&physicalIngress(g.player)->sequence) ||
            !(g.revision = revisionOf(sSource.physical))) return nil;
        g.ingress = sSource.ingress;
    }
    return g;
}
static BOOL sameOwner(SGDJGesture *g) {
    return g && sDJActive && g.player == sessionPlayer && sessionPlayer == SGPublishedPlayer() &&
        g.domain && g.domain == SGPlayerPublishedSourceEpoch() && g.session == sQueueSessionGeneration && g.epoch == sSetEpoch &&
        g.table && g.source && g.owner.viewIfLoaded == sQueuePageView && tableInPage(sQueuePageView) == g.table && g.table.dataSource == g.source;
}
static NSUInteger liveIndex(SGDJGesture *g) {
    if (!sameOwner(g) || g.cancelled || !sSetDeterminate || g.version != sProjectionVersion) return NSNotFound;
    if (g.physical && (g.ingress != atomic_load(&physicalIngress(g.player)->sequence) ||
        !validSource(sSource) || ![g.revision isEqual:revisionOf(sSource.physical)])) return NSNotFound;
    NSUInteger i = uniqueRow(sQueue,g.uid);
    return i != NSNotFound && (i<sHandPrefix.count) == g.physical && [g.uri isEqual:SGURIString(sQueue[i].URI)] ? i : NSNotFound;
}
static void settleRows(UITableView *table) {
    dispatch_async(dispatch_get_main_queue(),^{
        if (sDJActive && table && table == tableInPage(sQueuePageView) &&
            ![objc_getAssociatedObject(table,&kLift) uid]) redrawSources();
    });
}
static NSUInteger physicalMatch(NSArray<SPTPlayerTrack *> *next,NSString *uid,NSString *uri) {
    NSUInteger index = uniqueRow(next,uid);
    if (index == NSNotFound || ![uri isEqual:SGURIString(next[index].URI)]) return NSNotFound;
    for (NSUInteger i=0;i<=index;i++) if (!isCoreQueued(next[i])) return NSNotFound;
    return index;
}
BOOL SGDJQueueSelectOccurrence(SGDJPlayableSnapshot *snapshot,NSUInteger index) {
    if (!snapshot || snapshot != SGDJQueuePlayableSnapshot() || index >= snapshot.tracks.count) return NO;
    SPTPlayerTrack *display = snapshot.tracks[index];
    NSUInteger live = uniqueRow(sQueue,display.UID);
    if (live == NSNotFound || !sameTrack(sQueue[live],display)) return NO;
    SPTPlayerTrack *target = originalOf(sQueue[live]);
    SGDJPhysicalIngress *clock = physicalIngress(sessionPlayer);
    if (atomic_load(&clock->pending)) return NO;
    if (live >= sHandPrefix.count) return advanceTo(target,NO) != nil;
    if (validSource(sSource) && sSource.ingress != atomic_load(&clock->sequence)) return NO;
    NSArray *physical = acceptedPhysical(SGPlayerState());
    NSUInteger at = physicalMatch(physical,display.UID,SGURIString(display.URI));
    if (at == NSNotFound || ![sessionPlayer respondsToSelector:@selector(skipToNextTrackWithOptions:track:)]) return NO;
    skipForward(physical[at]);
    return YES;
}
static void movePrefix(SGDJGesture *g) {
    id<SGDJPhysicalPlayer> player = g.player;
    SGDJPhysicalIngress *clock = physicalIngress(player);
    uint64_t seq = atomic_load(&clock->sequence);
    [player fetchQueue:^(id queue){
        SGDJGesture *dest = g.destination;
        if (seq != atomic_load(&clock->sequence) || liveIndex(g)==NSNotFound || liveIndex(dest)==NSNotFound ||
            !revisionOf(queue) || !sameTrack([queue valueForKey:@"track"],SGPlayerState().track)) { settleRows(g.table); return; }
        NSMutableArray *next = [physicalTracks(queue) mutableCopy];
        NSArray *prior = physicalTracks(sSource.physical);
        for (NSUInteger i=0;i<prior.count && isCoreQueued(prior[i]);i++)
            if (i >= next.count || !sameTrack(prior[i],next[i])) { settleRows(g.table); return; }
        NSUInteger src = physicalMatch(next,g.uid,g.uri), dst = physicalMatch(next,dest.uid,dest.uri);
        if (src == NSNotFound || dst == NSNotFound || src == dst) { settleRows(g.table); return; }
        id track = next[src]; [next removeObjectAtIndex:src]; [next insertObject:track atIndex:dst-(src<dst)+g.after];
        id edit = physicalEdit(queue,next);
        if (seq != atomic_load(&clock->sequence) || liveIndex(g)==NSNotFound) { settleRows(g.table); return; }
        [player setQueue:edit options:nil loggingParams:nil];
        dispatch_async(dispatch_get_main_queue(),^{
            if (!sameOwner(g) || seq != atomic_load(&clock->sequence)) return;
            [player fetchQueue:^(id current){
                if (!sameOwner(g) || seq != atomic_load(&clock->sequence) || !revisionOf(current) ||
                    !sameTrack([current valueForKey:@"track"],SGPlayerState().track)) return;
                if (envelopeReceipt(current)) return;
                SGDJIngressRecord *record = [SGDJIngressRecord new];
                record.binding = firstBinding(player);
                SGDJSourceReceipt *s = snapshotOf(player,current);
                s.owner = player; s.session = g.session; s.domain = g.domain;
                record.snapshot = s;
                os_unfair_lock_lock(&sIngressLock);
                if (seq == atomic_load(&clock->sequence)) enqueueLocked(record,clock);
                os_unfair_lock_unlock(&sIngressLock);
                drainIngress(nil,0,0,nil);
            } on:dispatch_get_main_queue()];
        });
    } on:dispatch_get_main_queue()];
}
static void (*sBeginLift)(id,SEL,UITableView *,NSIndexPath *);
static void beginLift(id owner,SEL cmd,UITableView *table,NSIndexPath *path) {
    SGDJGesture *g = sDJActive ? captureIn(owner,table,path) ?: [SGDJGesture new] : nil;
    g.from = path;
    objc_setAssociatedObject(table,&kLift,g,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (sBeginLift) sBeginLift(owner,cmd,table,path);
}
static void (*sEndLift)(id,SEL,UITableView *,NSIndexPath *), (*sCancelLift)(id,SEL,UITableView *,NSIndexPath *);
static void endLift(id owner,SEL cmd,UITableView *table,NSIndexPath *path) {
    SGDJGesture *g = objc_getAssociatedObject(table,&kLift);
    BOOL cancel = cmd == NSSelectorFromString(@"tableView:didCancelReorderingRowAtIndexPath:");
    if (g && ([g.from isEqual:path] || [g.to isEqual:path])) {
        if (cancel) {
            objc_setAssociatedObject(table,&kLift,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            settleRows(table);
        } else dispatch_async(dispatch_get_main_queue(),^{
            if (objc_getAssociatedObject(table,&kLift) == g) {
                objc_setAssociatedObject(table,&kLift,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                if (sameOwner(g)) redrawSources();
            }
        });
    }
    void (*original)(id,SEL,UITableView *,NSIndexPath *) =
        cmd == NSSelectorFromString(@"tableView:didCancelReorderingRowAtIndexPath:") ? sCancelLift : sEndLift;
    if (original) original(owner,cmd,table,path);
}
static NSIndexPath *(*sOrigTarget)(id,SEL,UITableView *,NSIndexPath *,NSIndexPath *);
static NSIndexPath *targetRow(id self,SEL cmd,UITableView *table,NSIndexPath *from,NSIndexPath *proposed) {
    SGDJGesture *g = objc_getAssociatedObject(table,&kLift);
    if (sOrigTarget) proposed = sOrigTarget(self,cmd,table,from,proposed);
    if (!sDJActive && !g) return proposed;
    g.destination = nil; g.to = nil;
    if (!proposed || g != objc_getAssociatedObject(table,&kLift)) return from;
    NSUInteger src = liveIndex(g);
    if (src == NSNotFound || ![g.from isEqual:from] || ![displayUID(table,from) isEqual:g.uid] || [proposed isEqual:from]) return from;
    SGDJGesture *dest = captureIn(self,table,proposed);
    NSUInteger at = liveIndex(dest);
    if (at == NSNotFound || src == at || g.physical != dest.physical) return from;
    NSInteger end = topPairEnd(sQueue);
    if (!g.physical && (isCardRow(sQueue[src]) || (NSInteger)src <= end || (NSInteger)at <= end)) return from;
    g.destination = dest; g.to = proposed; g.after = [from compare:proposed] == NSOrderedAscending;
    return proposed;
}
static BOOL anchorMatches(SGDJGesture *g) {
    NSString *at = displayUID(g.table,g.to);
    if ([at isEqual:g.destination.uid]) return [displayUID(g.table,g.from) isEqual:g.uid];
    if (![at isEqual:g.uid]) return NO;
    NSInteger row = g.to.row + (g.after ? -1 : 1);
    if (row < 0 || row >= [g.table numberOfRowsInSection:g.to.section]) return NO;
    return [displayUID(g.table,[NSIndexPath indexPathForRow:row inSection:g.to.section]) isEqual:g.destination.uid];
}
static void commitMove(id ds, UITableView *table,NSIndexPath *from,NSIndexPath *to,IMP original) {
    SGDJGesture *g = objc_getAssociatedObject(table,&kLift);
    if (!g && (!sDJActive || table != tableInPage(sQueuePageView))) {
        ((void (*)(id,SEL,id,id,id))original)(ds,@selector(tableView:moveRowAtIndexPath:toIndexPath:),table,from,to);
        return;
    }
    objc_setAssociatedObject(table,&kLift,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSUInteger src = liveIndex(g), dst = liveIndex(g.destination);
    if (src == NSNotFound || dst == NSNotFound || g.source != ds || ![from isEqual:g.from] || ![to isEqual:g.to] || !anchorMatches(g)) {
        settleRows(table);
    } else if (g.physical) movePrefix(g);
    else if (arrangeByDrag(sQueue,src,dst-(src<dst)+g.after)) {
        abandonIntent(NO); refreshReaders(); queueAhead();
    } else settleRows(table);
}
static void installSource(UITableView *table) {
    static char installed;
    Class cls = [(id)table.dataSource class];
    SEL move = @selector(tableView:moveRowAtIndexPath:toIndexPath:), can = @selector(tableView:canMoveRowAtIndexPath:);
    Method method = class_getInstanceMethod(cls,move);
    if (!method || objc_getAssociatedObject(cls,&installed)) return;
    IMP original = method_getImplementation(method);
    Class diffable = [SGDJRowBridge diffableBaseClassForDataSource:table.dataSource];
    if (!diffable && [cls isSubclassOfClass:UITableViewDiffableDataSource.class])
        diffable = UITableViewDiffableDataSource.class;
    if (diffable && original == class_getMethodImplementation(diffable,move)) return;
    class_replaceMethod(cls,move,imp_implementationWithBlock(^(id ds,UITableView *t,NSIndexPath *from,NSIndexPath *to){
        commitMove(ds,t,from,to,original);
    }),method_getTypeEncoding(method));
    Method permission = class_getInstanceMethod(cls,can);
    IMP native = method_getImplementation(permission);
    BOOL inheritedDiffableCan = diffable && native == class_getMethodImplementation(diffable,can);
    if (native) class_replaceMethod(cls,can,imp_implementationWithBlock(^BOOL(id ds,UITableView *t,NSIndexPath *path){
        // UIKit treats a move-only diffable source as movable until it sees a canMove override.
        if (!sDJActive || t != tableInPage(sQueuePageView))
            return inheritedDiffableCan || ((BOOL (*)(id,SEL,id,id))native)(ds,can,t,path);
        NSUInteger i = uniqueRow(sQueue,displayUID(t,path));
        return sSetDeterminate && i != NSNotFound && (i<sHandPrefix.count ||
            (!isCardRow(sQueue[i]) && (NSInteger)i>topPairEnd(sQueue)));
    }),method_getTypeEncoding(permission));
    objc_setAssociatedObject(cls,&installed,@YES,OBJC_ASSOCIATION_RETAIN);
}
%hook UITableView
- (void)reconfigureRowsAtIndexPaths:(NSArray *)paths {
    if (!sDJActive || (id)self != tableInPage(sQueuePageView)) {
        %orig;
        return;
    }
    if (objc_getAssociatedObject(self,&kReload)) return;
    objc_setAssociatedObject(self,&kReload,@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak UITableView *weak = (id)self;
    dispatch_async(dispatch_get_main_queue(),^{
        UITableView *t = weak;
        objc_setAssociatedObject(t,&kReload,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (sDJActive && t == tableInPage(sQueuePageView) && ![objc_getAssociatedObject(t,&kLift) uid]) [t reloadData];
    });
}
%end

static UIView *identified(UIView *root,NSString *key) {
    return descendant(root,^BOOL(UIView *v){ return [v.accessibilityIdentifier isEqual:key]; });
}
static BOOL shown(UIView *v, UIView *root) {
    for (;v && v != root;v=v.superview) if (v.hidden || v.alpha <= 0.01) return NO;
    return v == root;
}
static BOOL queueInEdit(UIView *page) {
    UIView *close = identified(page,@"queue-close-edit-button");
    return close && shown(close,page);
}
CGFloat SGDJQueueActionLeadingEdge(UIView *page,UIView *edit) {
    CGRect frame = [edit convertRect:edit.bounds toView:page];
    __block CGFloat edge = CGRectGetMinX(frame);
    SGForEachView(page,^(UIView *v){
        if (v == edit || ![NSStringFromClass(v.class) isEqual:@"_TtCOOO17NowPlaying_ECMKit11QueueHeader2UI7Private10PillButton"] ||
            !shown(v,page) || [edit isDescendantOfView:v]) return;
        CGRect f = [v convertRect:v.bounds toView:page];
        if (CGRectIntersectsRect(page.bounds,f) && CGRectGetMidY(frame) >= CGRectGetMinY(f) && CGRectGetMidY(frame) <= CGRectGetMaxY(f))
            edge = MIN(edge,CGRectGetMinX(f));
    });
    return edge;
}
static BOOL sButtonNeedsDraw;
static BOOL appActive(void) {
    UIApplication *app = UIApplication.sharedApplication;
    return !app || app.applicationState == UIApplicationStateActive;
}
static void drawButton(UIView *page,UIView *edit,BOOL visible) {
    BOOL request = SGInt(SGKeyDJQueueSetMode,0) == SGDJQueueSetModeRequest;
    NSString *title = sPickingSegment ? SGL(@"dj.changing", @"Changing…") : SGL(@"dj.next_set", @"Next DJ Set");
    BOOL enabled = !sPickingSegment && (!request || [sessionPlayer respondsToSelector:NSSelectorFromString(@"signal:parameters:options:loggingParams:")]);
    if (SGRedesignedUI()) SGRDJQueueDrawNextSet(page,edit,visible,enabled,request,title);
    else SGDJNativeDrawNextSet(page,edit,visible,enabled,request,title);
}
static void hideNextDJSet(UIView *page) {
    if (!page) return;
    if (!appActive()) {
        if (page == sQueuePageView) sButtonNeedsDraw = YES;
        return;
    }
    if (page == sQueuePageView) sButtonNeedsDraw = NO;
    drawButton(page,nil,NO);
}
static void drawNewSegmentButton(UIView *page) {
    if (!page) return;
    if (!appActive()) {
        if (page == sQueuePageView) sButtonNeedsDraw = YES;
        return;
    }
    sButtonNeedsDraw = NO;
    UIView *edit = identified(page,@"queue-edit-button");
    drawButton(page,edit,sDJActive && SGEnabled(SGKeyDJQueuePickButton) && shown(edit,page) && !queueInEdit(page));
}
static void drawNewSegmentButtonSoon(UIView *page) {
    if (page) dispatch_async(dispatch_get_main_queue(),^{ if (page == sQueuePageView) drawNewSegmentButton(page); });
}
NSUInteger SGDJQueueBeginPick(void) {
    if (!sDJActive || sPickingSegment) return 0;
    sPickingSegment = YES;
    NSUInteger generation = ++sPickGeneration;
    abandonIntent(NO);
    drawNewSegmentButton(sQueuePageView);
    return generation;
}
void SGDJQueueFinishPick(NSUInteger generation) {
    if (!generation || generation != sPickGeneration || !sPickingSegment) return;
    sPickingSegment = NO;
    drawNewSegmentButton(sQueuePageView);
}
void SGDJQueueNextSetTapped(void) {
    if (!NSThread.isMainThread || !sDJActive || sPickingSegment || !SGEnabled(SGKeyDJQueuePickButton)) return;
    if (SGInt(SGKeyDJQueueSetMode,0) != SGDJQueueSetModeRequest) { skipToNextDJSegment(); return; }
    SGDJPickRequest(sessionPlayer,^(NSError *error){
        if (error) [SGAlbumQueueNotice showIn:sQueuePageView.window title:SGL(@"dj.change_failed", @"Couldn't change DJ set")
            detail:error.localizedDescription symbol:@"exclamationmark.circle"];
    });
}

%hook ESPContextPlayerClientImpl
- (id)getState:(id)request onResponse:(id)response {
    NSString *context = [request respondsToSelector:@selector(contextURI)] ? SGURIString([request valueForKey:@"contextURI"]) : nil;
    if ((!context.length || [context isEqual:SGDJContextURI]) && [request isKindOfClass:NSClassFromString(@"ESPGetStateRequest")]) {
        for (NSString *cap in @[@"nextTracksCap",@"prevTracksCap"]) {
            NSString *has = [cap isEqual:@"nextTracksCap"] ? @"hasNextTracksCap" : @"hasPrevTracksCap";
            if ([request respondsToSelector:NSSelectorFromString(has)] && ![[request valueForKey:has] boolValue]) continue;
            id old = [request valueForKey:cap];
            if (!old || [[old valueForKey:@"value"] longLongValue] >= kFutureCap) continue;
            id value = [NSClassFromString(@"ESPOptionalInt64") new];
            [value setValue:@(kFutureCap) forKey:@"value"]; [request setValue:value forKey:cap];
        }
    }
    return %orig;
}
%end
%hook SPTEsperantoPlayer
- (id)skipToNextTrackWithOptions:(id)options track:(SPTPlayerTrack *)track loggingParams:(id)params {
    takePreviousTarget(self);
    if (!NSThread.isMainThread || self != sessionPlayer) return %orig;
    if (sAdvancing || !sDJActive || !sSetDeterminate ||
        sPickingSegment || track || prefixHasPriority()) return %orig;
    SPTPlayerTrack *want = wantedNext() ?: coreNextUnplayed(SGPlayerState());
    if (want && !sameTrack(want,SGPlayerState().future.firstObject)) {
        SGDJPlaybackIntent *intent = advanceTo(want,YES);
        if (intent) return intent.command;
    }
    return %orig;
}
- (id)pause:(id)options {
    if (NSThread.isMainThread && self == sessionPlayer && !sInternalDJPause) cancelDJTransition();
    return %orig;
}
- (id)skipToPreviousTrackWithOptions:(id)options track:(SPTPlayerTrack *)track loggingParams:(id)params {
    if (NSThread.isMainThread && self == sessionPlayer && sDJActive) {
        SPTPlayerState *state = SGPlayerState();
        if (!track && state.position < 3 && !state.reverse.count) {
            NSUInteger at = playedIndex(state.track.UID);
            if (at != NSNotFound && at) track = sPlayed[at-1];
        }
        setPreviousTarget(self,track ?: state.reverse.lastObject);
        abandonIntent(NO);
    }
    return %orig(options,track,params);
}
%end
%hook _TtC14Queue_ViewImpl9QueueCell
- (void)layoutSubviews {
    %orig;
    if (!sDJActive) return;
    UITableViewCell *cell = (id)self;
    if (!sQueueCells) sQueueCells = [NSHashTable weakObjectsHashTable];
    [sQueueCells addObject:cell]; drawCardAvatar(cell);
}
- (void)setSelected:(BOOL)selected animated:(BOOL)animated {
    %orig;
    drawCardAvatarSoon((id)self);
}
%end
static UIControl *sEditClear;
static void clearSelection(void) { [sPicked removeAllObjects]; sEditTable = nil; sEditClear = nil; }
static void (*nativeDeselect)(id,SEL,UITableView *,NSIndexPath *);
static void didDeselect(id owner,SEL cmd,UITableView *table,NSIndexPath *path) {
    if (sDJActive && sEditTable == table && [owner viewIfLoaded] == sQueuePageView) {
        NSString *uid = displayUID(table,path);
        for (SGDJGesture *g in [sPicked copy]) if ([g.uid isEqual:uid]) { [sPicked removeObject:g]; break; }
    }
    if (nativeDeselect) nativeDeselect(owner,cmd,table,path);
}
static void clearOwnedSelection(void) {
    UIControl *clear = sPicked.count ? sEditClear : nil;
    clearSelection();
    [clear sendActionsForControlEvents:UIControlEventTouchUpInside];
}
static void editSelection(NSArray<SGDJGesture *> *selection,BOOL remove) {
    NSMutableArray *prefix = [NSMutableArray array];
    NSMutableOrderedSet *groups = [NSMutableOrderedSet orderedSet];
    for (SGDJGesture *g in selection) {
        NSUInteger index = liveIndex(g);
        if (index == NSNotFound) return;
        if (g.physical) [prefix addObject:g];
        else [groups addObject:originalOf(sQueue[index]).UID];
    }
    if (prefix.count && groups.count) {
        [SGAlbumQueueNotice showIn:sQueuePageView.window title:SGL(@"dj.mixed_edit", @"Edit queued songs and DJ tracks separately")
            detail:nil symbol:@"info.circle"];
        return;
    }
    clearOwnedSelection();
    NSMutableArray *logical = [NSMutableArray array];
    for (SGDJGesture *g in selection) {
        NSUInteger index = liveIndex(g);
        if (index == NSNotFound) return;
        if (!g.physical) [logical addObject:sQueue[index]];
    }
    if (prefix.count) {
        id<SGDJPhysicalPlayer> player = selection.firstObject.player;
        SGDJPhysicalIngress *clock = physicalIngress(player);
        uint64_t seq = atomic_load(&clock->sequence);
        [player fetchQueue:^(id queue){
            if (seq != atomic_load(&clock->sequence) || !revisionOf(queue) || !sameTrack([queue valueForKey:@"track"],SGPlayerState().track)) return;
            NSMutableArray *next = [physicalTracks(queue) mutableCopy];
            NSMutableIndexSet *matches = [NSMutableIndexSet indexSet];
            for (SGDJGesture *g in prefix) {
                NSUInteger match = physicalMatch(next,g.uid,g.uri);
                if (liveIndex(g)==NSNotFound || match == NSNotFound) return;
                [matches addIndex:match];
            }
            NSArray *moved = [next objectsAtIndexes:matches]; [next removeObjectsAtIndexes:matches];
            if (!remove) [next replaceObjectsInRange:NSMakeRange(0,0) withObjectsFromArray:moved];
            id edit = physicalEdit(queue,next);
            for (SGDJGesture *g in selection) if (liveIndex(g)==NSNotFound) return;
            if (seq == atomic_load(&clock->sequence)) [player setQueue:edit options:nil loggingParams:nil];
        } on:dispatch_get_main_queue()];
        return;
    }
    if (remove) {
        for (SPTPlayerTrack *row in logical) hideTrack(row,@"toolbar");
    } else {
        NSMutableOrderedSet *order = [NSMutableOrderedSet orderedSet];
        NSInteger pinned = topPairEnd(sQueue);
        if (pinned >= 0) [order addObject:originalOf(sQueue[pinned]).UID];
        for (NSUInteger pass=0;pass<2;pass++) for (NSUInteger i=sHandPrefix.count;i<sQueue.count;i++) {
            NSString *uid = originalOf(sQueue[i]).UID;
            if ([groups containsObject:uid] == (pass==0)) [order addObject:uid];
        }
        sOrder = [order.array mutableCopy]; sOrdered = YES;
    }
    abandonIntent(NO); refreshReaders();
}
%hook UIControl
- (void)sendAction:(SEL)action to:(id)target forEvent:(UIEvent *)event {
    UIView *page = sQueuePageView;
    if (!sDJActive || ![self isDescendantOfView:page]) {
        %orig;
        return;
    }
    NSString *name = self.accessibilityIdentifier;
    if ([name isEqual:@"queue-close-edit-button"] || [name isEqual:@"queue-edit-button"]) clearOwnedSelection();
    if ([name isEqual:@"queue-edit-toolbar-clear-selection"]) clearSelection();
    BOOL remove = [name isEqual:@"queue-edit-toolbar-remove"], move = [name isEqual:@"queue-edit-toolbar-move-up"];
    if (remove || move) {
        if (!sPicked.count) return;
        NSArray *picked = [(NSOrderedSet *)[sPicked copy] array];
        editSelection(picked,remove); return;
    }
    %orig;
}
%end
static void presentSource(UIView *page) {
    static __weak UITableView *presented;
    static __weak id source;
    UITableView *table = tableInPage(page);
    if (presented != table || source != table.dataSource) {
        presented = table; source = table.dataSource; invalidateProjection();
    }
    installSource(table);
}
%hook _TtC14Queue_ViewImpl19QueueViewController
- (void)viewDidLayoutSubviews {
    %orig;
    UIView *page = ((UIViewController *)(id)self).view;
    if (page != sQueuePageView) return;
    presentSource(page);
    if (sEditTable && !queueInEdit(page)) clearOwnedSelection();
    drawNewSegmentButton(page); drawHeaderAvatar(page);
}
- (void)viewDidAppear:(BOOL)animated {
    %orig;
    UIView *page = ((UIViewController *)(id)self).view;
    if (sQueuePageView && sQueuePageView != page) invalidateProjection();
    sQueuePageView = page;
    presentSource(page);
    drawNewSegmentButtonSoon(sQueuePageView); redrawSources();
}
- (void)viewDidDisappear:(BOOL)animated {
    UIView *page = ((UIViewController *)(id)self).viewIfLoaded;
    if (page == sQueuePageView) { invalidateProjection(); sQueuePageView = nil; sButtonNeedsDraw = NO; }
    %orig;
    hideNextDJSet(page);
}
- (void)tableView:(UITableView *)table didSelectRowAtIndexPath:(NSIndexPath *)path {
    BOOL editing = queueInEdit(((UIViewController *)(id)self).view);
    if (!sDJActive) {
        %orig;
        return;
    }
    SGDJGesture *g = captureIn((id)self,table,path);
    if (!g) return;
    if (editing) {
        if (sEditTable != table) clearOwnedSelection();
        if (liveIndex(g)==NSNotFound) return;
        sEditTable = table;
        if (!sPicked) sPicked = [NSMutableOrderedSet orderedSet];
        SGDJGesture *selected = nil;
        for (SGDJGesture *p in sPicked) if ([p.uid isEqual:g.uid]) { selected = p; break; }
        if (selected) [sPicked removeObject:selected]; else [sPicked addObject:g];
        UIControl *clear = (id)identified(sQueuePageView,@"queue-edit-toolbar-clear-selection");
        if ([clear isKindOfClass:UIControl.class]) sEditClear = clear;
        // Mirror into Spotify's selection only while we own its UID-independent clear action.
        if (sEditClear) {
            %orig;
        }
        return;
    }
    if (g.physical) {
        %orig;
        return;
    }
    NSUInteger i = liveIndex(g);
    if (i == NSNotFound) return;
    SPTPlayerTrack *row = sQueue[i];
    [table deselectRowAtIndexPath:path animated:YES];
    advanceTo(originalOf(row),isCardRow(row));
}
- (void)onSwipePanGestureWithGesture:(UIPanGestureRecognizer *)pan {
    static __weak UIPanGestureRecognizer *active;
    if (pan.state == UIGestureRecognizerStateBegan) {
        ((SGDJGesture *)objc_getAssociatedObject(active,&kSwipe)).cancelled = YES;
        active = pan;
        UIView *v = pan.view;
        UITableView *t = tableInPage(sQueuePageView);
        SGDJGesture *g = nil;
        if (sDJActive) {
            if (t && (v == t || [v isDescendantOfView:t] || [t isDescendantOfView:v]))
                g = captureIn((id)self,t,[t indexPathForRowAtPoint:[pan locationInView:t]]);
            if (!g) g = [SGDJGesture new];
        }
        objc_setAssociatedObject(pan,&kSwipe,g,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    SGDJGesture *g = objc_getAssociatedObject(pan,&kSwipe);
    if (!g && !sDJActive) {
        %orig;
        return;
    }
    BOOL ended = pan.state == UIGestureRecognizerStateEnded;
    if (ended || pan.state == UIGestureRecognizerStateCancelled || pan.state == UIGestureRecognizerStateFailed)
        objc_setAssociatedObject(pan,&kSwipe,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSUInteger i = liveIndex(g);
    if (i == NSNotFound || ![displayUID(g.table,g.from) isEqual:g.uid] || pan.state == UIGestureRecognizerStateCancelled || pan.state == UIGestureRecognizerStateFailed) return;
    if (g.physical) {
        %orig;
        return;
    }
    SPTPlayerTrack *row = sQueue[i];
    if (!ended || isCardRow(row)) return;
    CGFloat x = [pan translationInView:pan.view].x;
    if (x <= -110) { hideTrack(row,@"swipe"); abandonIntent(NO); refreshReaders(); }
    else if (x >= 110) {
        id wrapper = queueWrapper();
        if (liveIndex(g)!=NSNotFound && [wrapper respondsToSelector:@selector(queueTrack:)])
            ((id (*)(id,SEL,id))objc_msgSend)(wrapper,@selector(queueTrack:),originalOf(row));
    }
}
%end
%ctor {
    if (!SGEnabled(SGKeyDJQueue)) return;
    %init;
    Class vc = NSClassFromString(@"_TtC14Queue_ViewImpl19QueueViewController");
    if (vc) {
        SEL deselect = @selector(tableView:didDeselectRowAtIndexPath:);
        nativeDeselect = (void *)method_getImplementation(class_getInstanceMethod(vc,deselect));
        class_replaceMethod(vc,deselect,(IMP)didDeselect,"v@:@@");
        SEL begin = NSSelectorFromString(@"tableView:willBeginReorderingRowAtIndexPath:");
        sBeginLift = (void *)method_getImplementation(class_getInstanceMethod(vc,begin));
        class_replaceMethod(vc,begin,(IMP)beginLift,"v@:@@");
        SEL end = NSSelectorFromString(@"tableView:didEndReorderingRowAtIndexPath:");
        sEndLift = (void *)method_getImplementation(class_getInstanceMethod(vc,end));
        class_replaceMethod(vc,end,(IMP)endLift,"v@:@@");
        SEL cancel = NSSelectorFromString(@"tableView:didCancelReorderingRowAtIndexPath:");
        sCancelLift = (void *)method_getImplementation(class_getInstanceMethod(vc,cancel));
        class_replaceMethod(vc,cancel,(IMP)endLift,"v@:@@");
        SEL target = @selector(tableView:targetIndexPathForMoveFromRowAtIndexPath:toProposedIndexPath:);
        sOrigTarget = (void *)method_getImplementation(class_getInstanceMethod(vc,target));
        class_replaceMethod(vc,target,(IMP)targetRow,"@@:@@@");
    }
    static SGDJHistory *history;
    history = [SGDJHistory new]; SGAddPlayerStateObserver(history); SGSetPlayerStateLens(djLens);
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification object:nil
                                                     queue:nil usingBlock:^(NSNotification *note) {
        dispatch_block_t resume = ^{
            if (!sButtonNeedsDraw || !sQueuePageView || !appActive()) return;
            drawNewSegmentButton(sQueuePageView);
        };
        if (NSThread.isMainThread) resume();
        else dispatch_async(dispatch_get_main_queue(), resume);
    }];
}
