#import "../harness-fail.h"
#import "Shared/AlbumQueue/AlbumQueueNotice.h"
#import "Shared/Player/DJPick.x"
static BOOL remotePlayback, localOutput;
static double clockOffset;
static CFTimeInterval fixtureNow(void) { return CACurrentMediaTime()+clockOffset; }
@interface DJHarnessApp : NSObject
@property UIApplicationState applicationState;
@end
@implementation DJHarnessApp
@end
static DJHarnessApp *djApp;
@interface UIApplication (DJFixture)
+ (id)djFixtureApplication;
@end
@implementation UIApplication (DJFixture)
+ (id)djFixtureApplication { return djApp; }
@end
#define CACurrentMediaTime fixtureNow
#define SGPlayerPlaybackIsRemote() remotePlayback
#define sharedApplication djFixtureApplication
#import "DJQueue.gen.m"
#undef sharedApplication
#undef SGPlayerPlaybackIsRemote
#undef CACurrentMediaTime
#import "Shared/Player/DJArtworkIdentity.h"

static BOOL requestMode, redesigned;
static NSUInteger notices, muteToken, activeMute;
BOOL SGEnabled(NSString *key) { return YES; }
NSInteger SGInt(NSString *key, NSInteger fallback) { return requestMode ? 1 : fallback; }
BOOL SGRedesignedUI(void) { return redesigned; }
SGPaneKind SGGlassPaneKind(void) { return SGPaneSystem; }
UIView *SGRGlassCapsuleInside(UIView *host, const void *key, CGSize size, BOOL prominent) { return nil; }
BOOL SGNativeUI(void) { return !redesigned; }
BOOL SGRHomeLook(void) { return NO; }
const CGFloat SGRHomeTileRadius = 14, SGRRadiusCover = 8;
NSString *SGL(NSString *key, NSString *english) { return @"한국어"; }
void SGRequireClasses(NSArray *names) {}
AudioUnit SGPlayerMusicOutput(void) { return localOutput ? (AudioUnit)1 : NULL; }
BOOL SGPlayerSpeedAllowed(void) { return localOutput; }
uint64_t SGPlayerArmDJMute(NSTimeInterval seconds) { HARNESS_CHECK(localOutput && !remotePlayback); return activeMute = ++muteToken; }
void SGPlayerEndDJMute(uint64_t token) { if (token == activeMute) activeMute = 0; }

@implementation SGAlbumQueueNotice
+ (void)showIn:(UIWindow *)window title:(NSString *)title detail:(NSString *)detail symbol:(NSString *)symbol { notices++; }
@end

@implementation SPTPlayerTrack
- (id)copyWithZone:(NSZone *)zone {
    SPTPlayerTrack *copy = [SPTPlayerTrack new];
    for (NSString *key in @[@"URI",@"UID",@"metadata",@"provider",@"trackTitle"]) [copy setValue:[self valueForKey:key] forKey:key];
    return copy;
}
@end
@interface SPTPlayerState (Fixture) <NSCopying>
@property(nonatomic,strong) NSString *queueRevision;
@end
@implementation SPTPlayerState
- (NSArray *)signals { return @[@"prompt"]; }
@end
@implementation SPTPlayerState (Fixture)
- (NSString *)queueRevision { return objc_getAssociatedObject(self,@selector(queueRevision)); }
- (void)setQueueRevision:(NSString *)revision { objc_setAssociatedObject(self,@selector(queueRevision),revision,OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
- (id)copyWithZone:(NSZone *)zone {
    SPTPlayerState *copy = [SPTPlayerState new];
    copy.queueRevision = self.queueRevision;
    for (NSString *key in @[@"track",@"contextURI",@"future",@"reverse",@"timestamp",@"positionAsOfTimestamp"]) [copy setValue:[self valueForKey:key] forKey:key];
    return copy;
}
@end
@interface SPTEsperantoPlayer : NSObject
@property id subscription;
@property NSString *logicalPlaybackIdentifier;
- (id)skipToPreviousTrackWithOptions:(id)o track:(id)t loggingParams:(id)p;
- (id)pause:(id)options;
- (id)skipToNextTrackWithOptions:(id)options track:(id)track loggingParams:(id)params;
@end
@implementation SPTEsperantoPlayer
- (id)skipToPreviousTrackWithOptions:(id)o track:(id)t loggingParams:(id)p { return @YES; }
- (id)pause:(id)options { return @"original pause"; }
- (id)skipToNextTrackWithOptions:(id)options track:(id)track loggingParams:(id)params { return @"original next"; }
@end
@interface DJSource : SPTEsperantoPlayer
@property SPTPlayerState *state;
@property NSUInteger jumps, prompts, writes, pauses, reads, adds;
@property(copy) dispatch_block_t onJump;
@property BOOL rejectWrite;
@property SPTPlayerTrack *jumpTarget;
@property(copy) void (^fetch)(void (^)(id));
@property id physicalQueue;
@property SPTPlayerTrack *requested;
@end
@implementation DJSource
- (void)fetchQueue:(void (^)(id))reply on:(dispatch_queue_t)on { self.reads++; if (self.fetch) self.fetch(reply); else reply(self.physicalQueue); }
- (id)setQueue:(id)q options:(id)o loggingParams:(id)p { self.writes++; if (!self.rejectWrite) self.physicalQueue = q; return @YES; }
- (id)queueTrack:(SPTPlayerTrack *)track { self.adds++; self.requested = track; return @YES; }
- (id)signal:(NSString *)signal parameters:(NSString *)payload options:(id)options loggingParams:(id)params {
    NSArray *fields = SGPBParse([[NSData alloc] initWithBase64EncodedString:payload options:0]);
    HARNESS_CHECK([signal isEqual:@"prompt"] && [SGPBText(SGPBFirst(fields,1)) isEqual:@"Surprise me with a new mix based on my taste."] &&
                  SGPBFirst(fields,2).varint == 3);
    self.prompts++;
    return @YES;
}
- (id)pause:(id)options { self.pauses++; return [super pause:options]; }
- (id)skipToNextTrackWithOptions:(id)options track:(id)track { self.jumpTarget = track; self.jumps++; if (self.onJump) self.onJump(); return @YES; }
- (id)skipToNextTrackWithOptions:(id)options { return [self skipToNextTrackWithOptions:options track:nil]; }
@end
@interface _TtC23NowPlaying_PlatformImpl28StatefulPlayerImplementation : NSObject
@property SPTPlayerState *shown;
@property (copy) dispatch_block_t onShow;
@property NSUInteger displays;
@property BOOL storeAfterCallback;
- (void)player:(id)player stateDidChange:(SPTPlayerState *)state;
@end
@implementation _TtC23NowPlaying_PlatformImpl28StatefulPlayerImplementation
- (void)player:(id)p stateDidChange:(SPTPlayerState *)state {
    self.shown = state;
    self.displays++;
    if (self.onShow) self.onShow();
    if (self.storeAfterCallback) self.shown = state;
}
@end
@interface DJPublishingHandle : DJSource
@property(copy) dispatch_block_t onIdentity;
@end
@implementation DJPublishingHandle
- (NSString *)logicalPlaybackIdentifier {
    dispatch_block_t publish = self.onIdentity;
    self.onIdentity = nil;
    if (publish) publish();
    return [super logicalPlaybackIdentifier];
}
@end
static _TtC23NowPlaying_PlatformImpl28StatefulPlayerImplementation *platform;
static DJSource *source;
static DJSource *siblingHandle(void) {
    if (!source.subscription) source.subscription = [NSObject new];
    DJSource *sibling = [DJSource new];
    sibling.subscription = source.subscription;
    sibling.logicalPlaybackIdentifier = [source.logicalPlaybackIdentifier copy];
    return sibling;
}
static SPTPlayerTrack *song(NSString *uid, NSString *uri) {
    SPTPlayerTrack *t = [SPTPlayerTrack new];
    [t setValue:uid forKey:@"UID"];
    [t setValue:uri forKey:@"URI"];
    [t setValue:@"context" forKey:@"provider"];
    [t setValue:uid forKey:@"trackTitle"];
    [t setValue:@{@"page_instance_id":@"page1"} forKey:@"metadata"];
    return t;
}
static SPTPlayerState *snapshot(NSString *context) {
    SPTPlayerState *s = [SPTPlayerState new];
    [s setValue:context forKey:@"contextURI"];
    [s setValue:song(@"cur",@"spotify:track:current") forKey:@"track"];
    [s setValue:@[song(@"a",@"spotify:track:repeat"),song(@"b",@"spotify:track:repeat"),song(@"c",@"spotify:track:third")] forKey:@"future"];
    [s setValue:NSDate.date forKey:@"timestamp"];
    return s;
}
static void send(SPTPlayerState *s) {
    source.state = s;
    [platform player:source stateDidChange:s];
}
static void drain(void) {
    __block BOOL done = NO;
    dispatch_async(dispatch_get_main_queue(), ^{ done = YES; });
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:2];
    while (!done && end.timeIntervalSinceNow > 0) CFRunLoopRunInMode(kCFRunLoopDefaultMode,0.005,false);
    HARNESS_CHECK(done);
}
@interface RawObserver : NSObject <SGPlayerStateObserver>
@property SPTPlayerState *raw;
@property NSUInteger reports;
@end
@implementation RawObserver
- (void)playerStateDidChange:(SPTPlayerState *)state {}
- (void)playerStateDidReport:(SPTPlayerState *)state { self.raw = state; self.reports++; }
@end
static void platformChecks(void) {
    RawObserver *observer = [RawObserver new];
    SGAddPlayerStateObserver(observer);
    SPTPlayerState *s = snapshot(@"spotify:playlist:regular");
    [s.track setValue:@{@"segment":@"1",@"page_instance_id":@"A"} forKey:@"metadata"];
    send(s); drain();
    HARNESS_CHECK(platform.shown != s && observer.raw == s);
    SPTPlayerState *ordinary = snapshot(@"spotify:playlist:regular");
    send(ordinary); drain();
    HARNESS_CHECK(platform.shown == ordinary && observer.reports == 2);
    DJSource *replacement = [DJSource new];
    replacement.state = snapshot(@"spotify:album:replacement");
    platform.onShow = ^{
        platform.onShow = nil;
        [platform player:replacement stateDidChange:replacement.state];
    };
    send(snapshot(@"spotify:album:outer"));
    HARNESS_CHECK(observer.raw == replacement.state && SGPublishedPlayer() == (id)replacement);
    drain();
    HARNESS_CHECK(platform.shown == replacement.state);
}

@interface DJQueueSnapshot : NSObject <NSCopying>
@property NSArray *nextTracks;
@property NSString *revision;
@property(copy) SPTPlayerTrack *track;
@end
@implementation DJQueueSnapshot
- (id)copyWithZone:(NSZone *)zone {
    DJQueueSnapshot *copy = [DJQueueSnapshot new]; copy.nextTracks = self.nextTracks; copy.track = self.track; copy.revision = self.revision; return copy;
}
@end

@interface ESPOptionalInt64 : NSObject
@property int64_t value;
@end
@implementation ESPOptionalInt64
@end
@interface ESPGetStateRequest : NSObject
@property NSString *contextURI;
@property ESPOptionalInt64 *nextTracksCap, *prevTracksCap;
@end
@implementation ESPGetStateRequest
@end
@interface ESPContextPlayerClientImpl : NSObject
@property id token;
- (id)getState:(ESPGetStateRequest *)request onResponse:(void (^)(ESPGetStateRequest *))response;
@end
@implementation ESPContextPlayerClientImpl
- (id)getState:(ESPGetStateRequest *)request onResponse:(void (^)(ESPGetStateRequest *))response {
    response(request); self.token = [NSObject new]; return self.token;
}
@end
@interface _TtC14Queue_ViewImpl19QueueViewController : UIViewController
@property NSUInteger nativeSwipes, nativeTargets, nativeTaps;
@property BOOL firstSelected, removedFirst;
@property NSMutableSet *nativeSelection;
@property NSString *tappedUID;
@property NSIndexPath *adjusted;
- (void)tableView:(UITableView *)table didSelectRowAtIndexPath:(NSIndexPath *)path;
- (void)noop:(id)sender;
- (void)onSwipePanGestureWithGesture:(UIPanGestureRecognizer *)pan;
@end
@implementation _TtC14Queue_ViewImpl19QueueViewController
- (void)viewDidDisappear:(BOOL)animated { [super viewDidDisappear:animated]; self.firstSelected = NO; [self.nativeSelection removeAllObjects]; }
- (void)tableView:(UITableView *)table didSelectRowAtIndexPath:(NSIndexPath *)path {
    self.nativeTaps++; self.tappedUID = displayUID(table,path);
    if (!queueInEdit(self.view) || !self.tappedUID) return;
    if (!self.nativeSelection) self.nativeSelection = [NSMutableSet set];
    if ([self.nativeSelection containsObject:self.tappedUID]) [self.nativeSelection removeObject:self.tappedUID];
    else [self.nativeSelection addObject:self.tappedUID];
    if (!path.row) self.firstSelected = [self.nativeSelection containsObject:self.tappedUID];
}
- (void)tableView:(UITableView *)table didDeselectRowAtIndexPath:(NSIndexPath *)path {
    [self.nativeSelection removeObject:displayUID(table,path)]; if (!path.row) self.firstSelected = NO;
}
- (void)noop:(id)sender {
    self.removedFirst = self.firstSelected;
    if (!self.nativeSelection.count || ![[sender accessibilityIdentifier] isEqual:@"queue-edit-toolbar-remove"]) return;
    DJQueueSnapshot *q = [source.physicalQueue copy]; NSMutableArray *remain = [q.nextTracks mutableCopy];
    for (SPTPlayerTrack *t in q.nextTracks) if ([self.nativeSelection containsObject:t.UID]) [remain removeObject:t];
    q.nextTracks = remain; [source setQueue:q options:nil loggingParams:nil]; [self.nativeSelection removeAllObjects];
}
- (NSIndexPath *)tableView:(UITableView *)table targetIndexPathForMoveFromRowAtIndexPath:(NSIndexPath *)from toProposedIndexPath:(NSIndexPath *)to { self.nativeTargets++; return self.adjusted ?: to; }
- (void)onSwipePanGestureWithGesture:(UIPanGestureRecognizer *)pan { if (pan.state == UIGestureRecognizerStateEnded) self.nativeSwipes++; }
@end
@interface _TtC14Queue_ViewImpl19QueueViewController (Lift)
- (void)tableView:(UITableView *)table didDeselectRowAtIndexPath:(NSIndexPath *)path;
- (void)tableView:(UITableView *)table willBeginReorderingRowAtIndexPath:(NSIndexPath *)path;
- (void)tableView:(UITableView *)table didCancelReorderingRowAtIndexPath:(NSIndexPath *)path;
- (void)tableView:(UITableView *)table didEndReorderingRowAtIndexPath:(NSIndexPath *)path;
@end
@protocol DJFixtureSource <UITableViewDataSource>
@property(readonly) NSUInteger nativeMoves, permissions;
@property BOOL denyMoves;
@end
@interface SGDJFixture : NSObject
+ (id<DJFixtureSource>)sourceFor:(UITableView *)table;
+ (id<UITableViewDataSource>)moveOnlyFor:(UITableView *)table;
+ (id<UITableViewDataSource>)stationaryFor:(UITableView *)table;
+ (void)show:(NSArray *)ids on:(id)source;
@end
static id<DJFixtureSource> dataSource;
@interface DJReader : NSObject <SGQueueReader>
@property(nonatomic,weak) id receivedPlayer;
@property(copy) dispatch_block_t onRows;
@property(copy) void (^onEnvelope)(DJQueueSnapshot *);
@property(copy) void (^deferBuild)(dispatch_block_t);
@property NSArray *rows;
@property BOOL async;
@end
@implementation DJReader
- (void)player:(id)p queueDidChange:(DJQueueSnapshot *)q {
    deliverQueue(self,p,q,YES,^(id receiver,id player,id shown) {
        DJReader *reader = receiver;
        reader.receivedPlayer = player;
        if (reader.onEnvelope) reader.onEnvelope(shown);
        id destination = dataSource;
        dispatch_block_t build = ^{
            NSArray *models = [shown nextTracks]; reader.rows = models;
            if (reader.onRows) reader.onRows();
            dispatch_block_t apply = ^{ if (destination) [SGDJFixture show:[models valueForKey:@"UID"] on:destination]; };
            if (NSThread.isMainThread) apply(); else dispatch_async(dispatch_get_main_queue(),apply);
        };
        if (reader.deferBuild) reader.deferBuild(build);
        else if (reader.async || !NSThread.isMainThread) dispatch_async(dispatch_get_main_queue(),build); else build();
    });
}
@end
static DJReader *reader;
static DJQueueSnapshot *queue;
static void attach(UITableView *table) {
    dataSource = [SGDJFixture sourceFor:table];
    [SGDJFixture show:[reader.rows valueForKey:@"UID"] ?: @[] on:dataSource];
}
static NSIndexPath *row(NSInteger i) { return [NSIndexPath indexPathForRow:i inSection:0]; }
static NSUInteger objcAppends;
static void countObjCAppends(void) {
    SEL append = @selector(appendItemsWithIdentifiers:), section = @selector(appendItemsWithIdentifiers:intoSectionWithIdentifier:);
    Method one = class_getInstanceMethod(NSDiffableDataSourceSnapshot.class,append);
    Method two = class_getInstanceMethod(NSDiffableDataSourceSnapshot.class,section);
    IMP orig = method_getImplementation(one), origSection = method_getImplementation(two);
    method_setImplementation(one,imp_implementationWithBlock(^(id receiver,id items){
        objcAppends++; ((void (*)(id,SEL,id))orig)(receiver,append,items);
    }));
    method_setImplementation(two,imp_implementationWithBlock(^(id receiver,id items,id key){
        objcAppends++; ((void (*)(id,SEL,id,id))origSection)(receiver,section,items,key);
    }));
}
static NSArray *rows(void) {
    [reader player:source queueDidChange:queue];
    if (reader.async) drain();
    return [reader.rows valueForKey:@"UID"];
}
static void enter(void) {
    queue.revision = @"r1";
    send(snapshot(SGDJContextURI));
    queue.track = source.state.track;
    source.physicalQueue = queue;
    (void)rows();
}

@interface UITableView (FixtureReorderEligibility)
- (BOOL)_canMoveRowAtIndexPath:(NSIndexPath *)path;
@end
static void reportCurrent(SPTPlayerTrack *track,NSArray *future);
static void diffableChecks(NSString *scenario) {
    BOOL stationary = [scenario isEqual:@"diffable-stationary"], custom = [scenario isEqual:@"diffable-custom"];
    id (^bind)(UITableView *) = ^id(UITableView *t){
        if (stationary) return [SGDJFixture stationaryFor:t];
        if (custom) return [SGDJFixture sourceFor:t];
        return [SGDJFixture moveOnlyFor:t];
    };
    UITableView *first = [UITableView new];
    dataSource = bind(first);
    id vc = [_TtC14Queue_ViewImpl19QueueViewController new];
    [vc setView:first]; [vc viewDidAppear:NO];
    UITableView *table = [UITableView new];
    dataSource = bind(table);
    [SGDJFixture show:@[@"a"] on:dataSource];
    [vc setView:table]; [vc viewDidAppear:NO];
    if (stationary) {
        HARNESS_CHECK(![table _canMoveRowAtIndexPath:row(0)]);
        return;
    }
    if (custom) {
        dataSource.denyMoves = YES;
        HARNESS_CHECK(![table _canMoveRowAtIndexPath:row(0)]);
        dataSource.denyMoves = NO;
        HARNESS_CHECK([table _canMoveRowAtIndexPath:row(0)]);
        return;
    }
    HARNESS_CHECK([table _canMoveRowAtIndexPath:row(0)]);
    HARNESS_CHECK([dataSource tableView:table canMoveRowAtIndexPath:row(0)]);
    enter();
    SPTPlayerTrack *voice = song(@"a",@"spotify:media:upnext");
    reportCurrent(source.state.track,[@[voice] arrayByAddingObjectsFromArray:source.state.future]);
    HARNESS_CHECK(([rows() isEqual:@[@"a-card",@"a",@"b",@"c"]]));
    HARNESS_CHECK(![table _canMoveRowAtIndexPath:row(0)]);
    HARNESS_CHECK(![table _canMoveRowAtIndexPath:row(1)]);
    HARNESS_CHECK([table _canMoveRowAtIndexPath:row(2)]);
    UITableView *other = [UITableView new];
    __attribute__((objc_precise_lifetime)) id otherSource = bind(other);
    [SGDJFixture show:@[@"a-card"] on:otherSource];
    HARNESS_CHECK([other _canMoveRowAtIndexPath:row(0)]);
    send(snapshot(@"spotify:album:outside"));
    [SGDJFixture show:@[@"a"] on:dataSource];
    HARNESS_CHECK([table _canMoveRowAtIndexPath:row(0)]);
}

static void copyChecks(NSString *scenario) {
    enter();
    sWrapper = source;
    SPTPlayerTrack *original = source.state.future[1];
    HARNESS_CHECK(arrangeByDrag(reader.rows,1,0)); (void)rows();
    queueAhead();
    HARNESS_CHECK([source.requested.UID isEqual:original.UID]);
    SPTPlayerTrack *manual = song(@"qmanual",SGURIString(original.URI));
    SPTPlayerTrack *ours = [source.requested copy];
    [ours setValue:@"qowned" forKey:@"UID"];
    if ([scenario isEqual:@"copies-duplicate"]) {
        SPTPlayerTrack *duplicate = [ours copy]; [duplicate setValue:@"qdup" forKey:@"UID"];
        queue.nextTracks = @[ours,duplicate];
        [source.state setValue:queue.nextTracks forKey:@"future"]; send(source.state);
        HARNESS_CHECK(([rows() isEqual:@[@"qowned",@"qdup",@"b",@"a",@"c"]]));
        queue.nextTracks = @[]; [source.state setValue:@[original] forKey:@"future"]; send(source.state);
        source.requested = nil;
        HARNESS_CHECK(!advanceTo(song(@"else",@"spotify:track:else"),NO) && !source.requested && !source.writes);
        return;
    }
    if ([scenario isEqual:@"copies-stripped"]) [ours setValue:@{} forKey:@"metadata"];
    send(snapshot(@"spotify:album:outside"));
    HARNESS_CHECK(!source.writes);
    queue.track = source.state.track; queue.revision = @"r2"; queue.nextTracks = @[manual,ours];
    __block void (^pending)(id);
    source.fetch = ^(void (^reply)(id)){ pending = [reply copy]; };
    (void)rows();
    DJQueueSnapshot *stale = [queue copy];
    queue.revision = @"r3";
    SPTPlayerTrack *added = song(@"qadded",@"spotify:track:fresh");
    queue.nextTracks = @[manual,added,ours]; (void)rows();
    source.fetch = nil; pending(stale);
    NSArray *expected = [scenario isEqual:@"copies-stripped"] ? @[manual,added,ours] : @[manual,added];
    HARNESS_CHECK([[source.physicalQueue nextTracks] isEqual:expected] && source.writes == (expected.count == 2));
}

static void restoredCopy(BOOL matches) {
    NSDictionary *saved = @{@"context":SGDJContextURI,@"currentUID":@"cur",@"currentURI":@"spotify:track:current",
        @"savedAt":@(NSDate.date.timeIntervalSince1970),@"ordered":@NO,@"order":@[],@"hidden":@[],@"played":@[],@"voiced":@[],
        @"copies":@{@"qprepared":@{@"uri":@"spotify:track:expected",@"uid":@"orig"}},@"aheadUID":@"qprepared"};
    [NSUserDefaults.standardUserDefaults setObject:saved forKey:SGKeyDJQueueSession];
    SPTPlayerState *s = snapshot(SGDJContextURI);
    SPTPlayerTrack *q = song(@"qprepared",matches ? @"spotify:track:expected" : @"spotify:track:unrelated");
    queue.track = s.track; queue.nextTracks = @[q]; source.physicalQueue = queue;
    [s setValue:[@[q] arrayByAddingObjectsFromArray:s.future] forKey:@"future"];
    send(s); (void)rows(); queueAhead();
    HARNESS_CHECK([[source.physicalQueue nextTracks] isEqual:@[q]] && [rows().firstObject isEqual:@"qprepared"]);
}

static void handChecks(NSString *scenario) {
    NSString *file = [NSProcessInfo.processInfo.environment[@"CFFIXED_USER_HOME"] stringByAppendingPathComponent:@"hand.plist"];
    BOOL relaunch = [scenario isEqual:@"hand-relaunch"];
    SPTPlayerTrack *q = song(@"qmanual",@"spotify:track:repeat"), *q2 = song(@"qsecond",@"spotify:track:repeat");
    if (relaunch) {
        NSDictionary *disk = [NSDictionary dictionaryWithContentsOfFile:file];
        [NSUserDefaults.standardUserDefaults setObject:disk[@"session"] forKey:SGKeyDJQueueSession];
        HARNESS_CHECK(([disk[@"core"] isEqual:@[@"qmanual",@"qsecond"]]));
    }
    queue.nextTracks = @[q,q2];
    enter();
    HARNESS_CHECK(([rows() isEqual:@[@"qmanual",@"qsecond",@"a",@"b",@"c"]]));
    if (relaunch) return;
    UITableView *table = [UITableView new]; attach(table);
    id vc = [_TtC14Queue_ViewImpl19QueueViewController new];
    [vc setView:table]; [vc viewDidAppear:NO];
    for (int i=0;i<2;i++) {
        NSIndexPath *from = [NSIndexPath indexPathForRow:i?2:0 inSection:0], *to = [NSIndexPath indexPathForRow:i?0:2 inSection:0];
        [vc tableView:table willBeginReorderingRowAtIndexPath:from];
        HARNESS_CHECK([[vc tableView:table targetIndexPathForMoveFromRowAtIndexPath:from toProposedIndexPath:to] isEqual:from]);
        [dataSource tableView:table moveRowAtIndexPath:from toIndexPath:to];
    }
    HARNESS_CHECK(!source.writes && !source.jumps && !dataSource.nativeMoves && !source.requested);
    NSDictionary *disk = @{@"core":[[source.physicalQueue nextTracks] valueForKey:@"UID"],
        @"session":[NSUserDefaults.standardUserDefaults objectForKey:SGKeyDJQueueSession]};
    HARNESS_CHECK([disk writeToFile:file atomically:YES]);
    HARNESS_CHECK([[source skipToNextTrackWithOptions:nil track:nil loggingParams:nil] isEqual:@"original next"]);
    for (SPTPlayerTrack *current in @[q,q2]) {
        [source.state setValue:current forKey:@"track"]; queue.track = current;
        queue.nextTracks = current == q ? @[q2] : @[];
        send(source.state);
        HARNESS_CHECK([rows().firstObject isEqual:current == q ? @"qsecond" : @"a"] && !source.jumps && !source.writes);
    }
    queue.nextTracks = @[q,q2]; send(snapshot(@"spotify:album:ordinary"));
    HARNESS_CHECK(([[source.physicalQueue nextTracks] isEqual:@[q,q2]]));
}

static void unconfirmedTap(void) {
    enter(); sWrapper = source;
    SPTPlayerTrack *target = source.state.future[1];
    HARNESS_CHECK(arrangeByDrag(reader.rows,1,0)); (void)rows();
    [source.state setValue:@[source.state.future[0],source.state.future[2]] forKey:@"future"];
    HARNESS_CHECK(advanceTo(target,YES) && [source.requested.UID isEqual:target.UID]);
    SGDJPlaybackIntent *old = sIntent;
    expireIntent(old,old.deadline);
    queueAhead();
    HARNESS_CHECK([rows() containsObject:@"b"] && source.jumps == 0);
    HARNESS_CHECK(advanceTo(source.state.future[0],NO));
    expireIntent(old,old.deadline);
    HARNESS_CHECK(source.jumps == 1);
}

static void editLifetime(void) {
    enter();
    _TtC14Queue_ViewImpl19QueueViewController *controller = [_TtC14Queue_ViewImpl19QueueViewController new];
    UIView *page = [UIView new]; controller.view = page;
    UITableView *table = [UITableView new]; attach(table); [page addSubview:table];
    UIControl *close = [UIControl new], *remove = [UIControl new];
    close.accessibilityIdentifier = @"queue-close-edit-button";
    remove.accessibilityIdentifier = @"queue-edit-toolbar-remove";
    [page addSubview:close]; [page addSubview:remove];
    NSIndexPath *a = [NSIndexPath indexPathForRow:0 inSection:0], *b = [NSIndexPath indexPathForRow:1 inSection:0];
    [controller viewDidAppear:NO];
    for (NSUInteger i=0;i<3;i++) {
        [controller viewDidLayoutSubviews];
        [controller tableView:table didSelectRowAtIndexPath:a];
        if (i == 0) { close.alpha = 0; [controller viewDidLayoutSubviews]; close.alpha = 1; }
        if (i == 1) { [controller viewDidDisappear:NO]; [controller viewDidAppear:NO]; [controller viewDidLayoutSubviews]; }
        if (i == 2) {
            [table removeFromSuperview]; table = [UITableView new]; attach(table);
            [page addSubview:table]; [controller viewDidLayoutSubviews];
        }
        [remove sendAction:@selector(noop:) to:controller forEvent:nil];
        HARNESS_CHECK(([rows() isEqual:@[@"a",@"b",@"c"]]));
    }
    [controller tableView:table didSelectRowAtIndexPath:b];
    [remove sendAction:@selector(noop:) to:controller forEvent:nil];
    HARNESS_CHECK(([rows() isEqual:@[@"a",@"c"]]));
}

static void remoteNext(void) {
    enter(); remotePlayback = YES;
    SPTPlayerTrack *voice = song(@"cur",@"spotify:media:outro");
    [source.state setValue:@[source.state.track,voice] forKey:@"future"];
    HARNESS_CHECK([[source skipToNextTrackWithOptions:nil track:nil loggingParams:nil] isEqual:@"original next"] && !source.jumps);
}

static void nativeSet(void) {
    enter();
    HARNESS_CHECK(arrangeByDrag(reader.rows,2,0) && ([rows() isEqual:@[@"c",@"a",@"b"]]));
    SPTPlayerState *native = snapshot(SGDJContextURI);
    SPTPlayerTrack *newSong = song(@"new",@"spotify:track:native");
    [newSong setValue:@{@"page_instance_id":@"native-page"} forKey:@"metadata"];
    [native setValue:newSong forKey:@"track"];
    [native setValue:@[song(@"fresh",@"spotify:track:fresh")] forKey:@"future"];
    queue.track = newSong; send(native);
    HARNESS_CHECK(!source.prompts && ([rows() isEqual:@[@"fresh"]]));
}
static void segmentArrival(void) {
    enter(); localOutput = YES; sWrapper = source;
    SPTPlayerTrack *target = source.state.future[1], *anchor = source.state.future.lastObject;
    HARNESS_CHECK(arrangeByDrag(reader.rows,1,0)); (void)rows();
    HARNESS_CHECK(landAtSegmentEnd(target) && source.requested && source.jumps == 1);
    NSArray *order = @[@"b",@"a",@"c"];
    HARNESS_CHECK([rows() isEqual:order]);
    for (SPTPlayerTrack *t in @[anchor,song(@"wrong",SGURIString(target.URI)),song(@"b",@"spotify:media:voice")]) {
        [source.state setValue:t forKey:@"track"]; queue.track = t; send(source.state);
        HARNESS_CHECK([rows() containsObject:@"b"]);
    }
    [source.state setValue:target forKey:@"track"]; queue.track = target; send(source.state);
    [source.state setValue:anchor forKey:@"track"]; queue.track = anchor; send(source.state);
    HARNESS_CHECK(![rows() containsObject:@"b"]);
}
static void physicalMove(NSString *scenario) {
    BOOL verifyStale = [scenario hasSuffix:@"stale-verification"];
    DJSource *siblingHandleForMove = [scenario hasSuffix:@"sibling"] ? siblingHandle() : nil;
    SPTPlayerTrack *a = song(@"qone",@"spotify:track:repeat"), *b = song(@"qtwo",@"spotify:track:repeat");
    queue.nextTracks = @[a,b]; enter();
    if (siblingHandleForMove) [reader player:siblingHandleForMove queueDidChange:queue];
    if (verifyStale) {
        source.state.queueRevision = queue.revision;
        [source.state setValue:[queue.nextTracks arrayByAddingObjectsFromArray:source.state.future] forKey:@"future"];
        send(source.state);
    }
    UITableView *table = [UITableView new]; attach(table);
    id vc = [_TtC14Queue_ViewImpl19QueueViewController new];
    [vc setView:table]; [vc viewDidAppear:NO];
    NSIndexPath *from = [NSIndexPath indexPathForRow:1 inSection:0], *to = [NSIndexPath indexPathForRow:0 inSection:0];
    [vc tableView:table willBeginReorderingRowAtIndexPath:from];
    [vc tableView:table didCancelReorderingRowAtIndexPath:from];
    HARNESS_CHECK(!source.writes);
    [vc tableView:table willBeginReorderingRowAtIndexPath:from];
    DJQueueSnapshot *later = [queue copy];
    [vc tableView:table targetIndexPathForMoveFromRowAtIndexPath:from toProposedIndexPath:to];
    later.revision = @"r2"; later.nextTracks = @[a,b,song(@"qadded",@"spotify:track:repeat"),source.state.future.lastObject];
    source.physicalQueue = later;
    [dataSource tableView:table moveRowAtIndexPath:from toIndexPath:to];
    DJQueueSnapshot *written = source.physicalQueue;
    HARNESS_CHECK(source.writes == 1 && [written.revision isEqual:@"r2"] &&
                  ([[written.nextTracks valueForKey:@"UID"] isEqual:@[@"qtwo",@"qone",@"qadded",@"c"]]));
    if (siblingHandleForMove) {
        drain();
        HARNESS_CHECK(reader.receivedPlayer == siblingHandleForMove && !siblingHandleForMove.reads && !siblingHandleForMove.writes &&
            ([[reader.rows valueForKey:@"UID"] isEqual:@[@"qtwo",@"qone",@"qadded",@"a",@"b",@"c"]]));
    }
    if (!verifyStale) return;
    __block void (^verification)(id);
    source.fetch = ^(void (^cb)(id)){ verification = cb; };
    drain(); HARNESS_CHECK(verification);
    source.fetch = nil;
    SPTPlayerState *next = [source.state copy]; next.queueRevision = @"r3"; send(next);
    NSUInteger reads = source.reads;
    DJReader *sibling = [DJReader new];
    __block DJQueueSnapshot *copied;
    reader.onEnvelope = ^(DJQueueSnapshot *stale){
        reader.onEnvelope = nil;
        copied = [stale copy];
        [sibling player:source queueDidChange:stale];
    };
    verification(written);
    NSArray *raw = @[@"qtwo",@"qone",@"qadded",@"c"];
    HARNESS_CHECK(copied && source.reads == reads && [[reader.rows valueForKey:@"UID"] isEqual:raw] &&
        [[sibling.rows valueForKey:@"UID"] isEqual:raw]);
    [sibling player:source queueDidChange:copied];
    HARNESS_CHECK(source.reads == reads && [[sibling.rows valueForKey:@"UID"] isEqual:raw]);
    DJQueueSnapshot *fresh = [written copy]; fresh.revision = @"r3"; source.physicalQueue = fresh;
    [reader player:source queueDidChange:written];
    NSArray *projected = @[@"qtwo",@"qone",@"qadded",@"a",@"b",@"c"];
    HARNESS_CHECK(source.reads == reads+1 && [[reader.rows valueForKey:@"UID"] isEqual:projected] &&
        [[sibling.rows valueForKey:@"UID"] isEqual:projected]);
}
static void replacements(BOOL reverse,BOOL leave) {
    enter(); requestMode = YES;
    id first = reverse ? @"B" : @"A", second = reverse ? @"A" : @"B";
    __block NSUInteger sent = 0;
    void (^ack)(NSError *) = ^(NSError *error){ HARNESS_CHECK(!error); sent++; };
    SGDJPickRequest(source,ack);
    SGDJPickWait *a = sPickWait;
    [a.timer fire];
    if (leave) { send(snapshot(@"spotify:album:away")); enter(); }
    SGDJPickRequest(source,ack);
    SGDJPickWait *b = sPickWait;
    HARNESS_CHECK(sent == 2 && source.prompts == 2);
    for (NSString *page in @[first,second]) {
        HARNESS_CHECK(arrangeByDrag(reader.rows,2,0) && ([rows() isEqual:@[@"c",@"a",@"b"]]));
        SPTPlayerTrack *new = song(page,[@"spotify:track:" stringByAppendingString:page]);
        [new setValue:@{@"page_instance_id":page} forKey:@"metadata"];
        queue.track = new; [source.state setValue:new forKey:@"track"]; send(source.state);
        HARNESS_CHECK(([rows() isEqual:@[@"a",@"b",@"c"]]) && sent == 2);
    }
    [a.timer fire]; [b.timer fire];
    HARNESS_CHECK(([rows() isEqual:@[@"a",@"b",@"c"]]) && sent == 2);
}
static void baselineChecks(void) {
    SPTPlayerState *s = snapshot(SGDJContextURI);
    SPTPlayerTrack *initial = s.track;
    [initial setValue:@{} forKey:@"metadata"]; queue.track = initial; queue.nextTracks = s.future;
    send(s); (void)rows();
    [initial setValue:@{@"page_instance_id":@"page1"} forKey:@"metadata"]; send(s);
    HARNESS_CHECK(arrangeByDrag(reader.rows,2,0) && ([rows() isEqual:@[@"c",@"a",@"b"]]));
    NSArray *edit = @[@"c",@"a",@"b"];
    [initial setValue:@{@"page_instance_id":@"page1",@"interaction_id":@"i"} forKey:@"metadata"]; send(s); send(s);
    HARNESS_CHECK([rows() isEqual:edit]);
    SPTPlayerTrack *q = song(@"qmanual",@"spotify:track:repeat");
    [q setValue:@{@"interaction_id":@"other"} forKey:@"metadata"];
    queue.track = q; [s setValue:q forKey:@"track"]; send(s);
    HARNESS_CHECK([rows() isEqual:edit]);
    SPTPlayerTrack *unknown = song(@"unknown",@"spotify:track:unknown"); [unknown setValue:@{} forKey:@"metadata"];
    queue.track = unknown; [s setValue:unknown forKey:@"track"]; send(s);
    HARNESS_CHECK(([rows() isEqual:@[@"a",@"b",@"c"]]));
    queue.track = initial; [s setValue:initial forKey:@"track"]; send(s);
    HARNESS_CHECK([rows() isEqual:edit]);
}
static void receiptChecks(BOOL async) {
    reader.async = async; enter();
    [source.state setValue:[source.state.future arrayByAddingObject:song(@"d",@"spotify:track:four")] forKey:@"future"]; send(source.state);
    UITableView *table = [UITableView new]; attach(table);
    id vc = [_TtC14Queue_ViewImpl19QueueViewController new]; [vc setView:table]; [vc viewDidAppear:NO]; (void)rows();
    void (^lift)(void) = ^{ [vc tableView:table willBeginReorderingRowAtIndexPath:row(1)]; };
    NSIndexPath *(^propose)(NSInteger) = ^(NSInteger i){ return [vc tableView:table targetIndexPathForMoveFromRowAtIndexPath:row(1) toProposedIndexPath:row(i)]; };
    void (^drop)(NSInteger) = ^(NSInteger i){ [dataSource tableView:table moveRowAtIndexPath:row(1) toIndexPath:row(i)]; };
    lift(); propose(3); propose(1); drop(1); drain();
    HARNESS_CHECK(([rows() isEqual:@[@"a",@"b",@"c",@"d"]]));
    lift(); propose(3); HARNESS_CHECK([propose(2) isEqual:row(2)]);
    [vc tableView:table didEndReorderingRowAtIndexPath:row(2)];
    [SGDJFixture show:@[@"a",@"c",@"b",@"d"] on:dataSource]; drop(2); drop(3);
    HARNESS_CHECK(([rows() isEqual:@[@"a",@"c",@"b",@"d"]]) && !source.writes && !dataSource.nativeMoves);
    lift(); propose(3); [vc tableView:table didCancelReorderingRowAtIndexPath:row(1)];
    send(snapshot(@"spotify:album:ordinary")); HARNESS_CHECK(!dataSource.nativeMoves);
    lift(); drop(0); HARNESS_CHECK(dataSource.nativeMoves == 1);
}
@interface DJPlayedProbe : NSMutableSet
@property NSUInteger snapshots;
@end
@implementation DJPlayedProbe
- (NSArray *)allObjects { self.snapshots++; return @[]; }
- (BOOL)containsObject:(id)object { return NO; }
@end
static void steadyReports(DJPlayedProbe *probe) {
    SPTPlayerState *state = source.state;
    NSArray *projected = djLens(source,state).future;
    NSUInteger saves = probe.snapshots;
    for (NSUInteger i=1;i<=4;i++) {
        SPTPlayerState *next = [state copy];
        [next setValue:@(i) forKey:@"positionAsOfTimestamp"];
        send(next);
        SPTPlayerState *shown = djLens(source,next);
        HARNESS_CHECK(shown.future == projected && shown.positionAsOfTimestamp == i && probe.snapshots == saves);
    }
}
static void reportSnapshots(void) {
    NSMutableArray *future = [NSMutableArray array];
    for (NSUInteger i=0;i<40;i++) [future addObject:song(@(i).stringValue,@"spotify:track:song")];
    SPTPlayerState *state = snapshot(SGDJContextURI);
    [state setValue:future forKey:@"future"];
    send(state);
    DJPlayedProbe *probe = [DJPlayedProbe new];
    sPlayedBefore = probe;
    steadyReports(probe);
    queue.track = state.track; queue.revision = @"r1"; source.physicalQueue = queue;
    (void)rows();
    future[35] = song(@"deep",@"spotify:track:new");
    [state setValue:[future copy] forKey:@"future"];
    send(state);
    HARNESS_CHECK([[(SPTPlayerTrack *)djLens(source,state).future[35] UID] isEqual:@"deep"] && probe.snapshots);
    HARNESS_CHECK([[(SPTPlayerTrack *)reader.rows[35] UID] isEqual:@"deep"]);
    steadyReports(probe);
    NSMutableDictionary *metadata = [@{@"title":@"before"} mutableCopy];
    [future[35] setValue:metadata forKey:@"metadata"];
    send(state);
    NSUInteger version = sProjectionVersion;
    metadata[@"title"] = @"after";
    send(state);
    SPTPlayerTrack *edited = djLens(source,state).future[35];
    HARNESS_CHECK(sProjectionVersion > version && [edited.metadata[@"title"] isEqual:@"after"]);
    [state setValue:@[future[0], future[20]] forKey:@"reverse"];
    send(state);
    [state setValue:@[future[0],song(@"past",@"spotify:track:past")] forKey:@"reverse"];
    send(state);
    HARNESS_CHECK([sKnownOccurrences containsObject:@"spotify:track:past|past"]);
}
static void restoreCheck(NSString *scenario) {
    NSMutableDictionary *saved = [@{@"context":SGDJContextURI,@"currentUID":@"cur",@"currentURI":@"spotify:track:current",
        @"savedAt":@(NSDate.date.timeIntervalSince1970 - 6*3600 + 30),@"ordered":@YES,@"order":@[@"c",@"a"],
        @"hidden":@[@"b"],@"played":@[],@"voiced":@[],@"copies":@{},@"aheadUID":@""} mutableCopy];
    if ([scenario isEqual:@"expired"]) saved[@"savedAt"] = @(NSDate.date.timeIntervalSince1970 - 6*3600 - 1);
    if ([scenario isEqual:@"malformed"]) saved[@"order"] = @[@3];
    if ([scenario isEqual:@"uid"]) saved[@"currentUID"] = @"different";
    if ([scenario isEqual:@"uri"]) saved[@"currentURI"] = @"spotify:track:wrong";
    if ([scenario isEqual:@"context"]) saved[@"context"] = @"spotify:playlist:other";
    [NSUserDefaults.standardUserDefaults setObject:saved forKey:SGKeyDJQueueSession];
    enter();
    NSArray *expected = [scenario isEqual:@"valid"] ? @[@"c",@"a"] : @[@"a",@"b",@"c"];
    HARNESS_CHECK([rows() isEqual:expected]);
    id first = [NSUserDefaults.standardUserDefaults objectForKey:SGKeyDJQueueSession];
    for (NSUInteger i=1;i<=3;i++) {
        SPTPlayerState *next = snapshot(SGDJContextURI);
        [next setValue:@(i) forKey:@"positionAsOfTimestamp"];
        send(next); (void)rows(); saveSession();
    }
    HARNESS_CHECK([first isEqual:[NSUserDefaults.standardUserDefaults objectForKey:SGKeyDJQueueSession]]);
}

@interface DJPan : UIPanGestureRecognizer
@property UIGestureRecognizerState phase;
@property BOOL right;
@end
@implementation DJPan
- (UIGestureRecognizerState)state { return self.phase; }
- (CGPoint)translationInView:(UIView *)view { return CGPointMake(self.right ? 120 : -120,0); }
@end
@interface DJTable : UITableView
@end
@implementation DJTable
- (NSIndexPath *)indexPathForRowAtPoint:(CGPoint)point { return [NSIndexPath indexPathForRow:1 inSection:0]; }
@end
@interface OtherRows : NSObject <UITableViewDataSource>
@property NSString *title;
@end
@implementation OtherRows
- (NSInteger)tableView:(UITableView *)table numberOfRowsInSection:(NSInteger)section { return 1; }
- (UITableViewCell *)tableView:(UITableView *)table cellForRowAtIndexPath:(NSIndexPath *)path {
    UITableViewCell *cell = [table dequeueReusableCellWithIdentifier:@"other" forIndexPath:path];
    cell.textLabel.text = self.title; return cell;
}
@end
static void reportCurrent(SPTPlayerTrack *track,NSArray *future) {
    queue.track = track; [source.state setValue:track forKey:@"track"];
    [source.state setValue:future forKey:@"future"]; send(source.state);
}
static void onWorker(dispatch_block_t block) {
    dispatch_semaphore_t returned = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        block(); dispatch_semaphore_signal(returned);
    });
    HARNESS_CHECK(!dispatch_semaphore_wait(returned,dispatch_time(DISPATCH_TIME_NOW,2*NSEC_PER_SEC)));
}
static void navigation(NSString *scenario) {
    enter();
    SPTPlayerTrack *a = source.state.future[0], *b = source.state.future[1], *c = source.state.future[2];
    if ([scenario hasPrefix:@"nav-previous-order"]) {
        SPTPlayerTrack *older = source.state.track;
        reportCurrent(a,@[b,c]); reportCurrent(b,@[c]);
        [source.state setValue:@[older,a] forKey:@"reverse"];
        [source skipToPreviousTrackWithOptions:nil track:nil loggingParams:nil];
        reportCurrent(a,@[b,c]); HARNESS_CHECK(!source.jumps);
        HARNESS_CHECK(([[reader.rows valueForKey:@"UID"] isEqual:@[@"b",@"c"]]));
        [source.state setValue:@[older] forKey:@"reverse"];
        [source skipToPreviousTrackWithOptions:nil track:nil loggingParams:nil];
        dispatch_block_t next = ^{ [source skipToNextTrackWithOptions:nil track:c loggingParams:nil]; };
        BOOL worker = [scenario hasSuffix:@"worker"];
        if (worker) onWorker(next); else next();
        reportCurrent(older,@[b,c]); HARNESS_CHECK(source.jumps == 1 && source.jumpTarget == b);
        if (worker) {
            onWorker(next);
            [source skipToPreviousTrackWithOptions:nil track:a loggingParams:nil];
            drain(); reportCurrent(a,@[b,c]); HARNESS_CHECK(source.jumps == 1);
        }
    } else if ([scenario hasSuffix:@"previous"]) {
        reportCurrent(a,@[b,c]); reportCurrent(b,@[c]);
        sWrapper = source;
        HARNESS_CHECK(advanceTo(song(@"missing",@"spotify:track:missing"),NO) && source.adds == 1);
        SPTPlayerTrack *marked = [source.requested copy]; [marked setValue:@"qmarked" forKey:@"UID"];
        [source.state setValue:@[a] forKey:@"reverse"];
        [source skipToPreviousTrackWithOptions:nil track:nil loggingParams:nil];
        reportCurrent(a,@[marked,b,c]); HARNESS_CHECK(!source.jumps);
        puts("PASS probe: Previous supersedes pending preparation");
    } else if ([scenario hasSuffix:@"voice"]) {
        SPTPlayerTrack *voice = song(b.UID,@"spotify:media:upnext"); [voice setValue:@{} forKey:@"metadata"];
        reportCurrent(a,@[voice,b,c]); hideTrack(b,@"swipe"); refreshReaders();
        reportCurrent(voice,@[b,c]); HARNESS_CHECK(source.jumps == 1 && source.jumpTarget == c);
    } else {
        HARNESS_CHECK(arrangeByDrag(reader.rows,1,0)); (void)rows();
        hideTrack(a,@"swipe"); refreshReaders(); sWrapper = source;
        reportCurrent(a,@[c]);
        HARNESS_CHECK(!source.jumps && [source.requested.UID isEqual:b.UID]);
    }
}
static NSDictionary *savedHistory(void) {
    return [NSUserDefaults.standardUserDefaults dictionaryForKey:SGKeyDJQueueSession];
}
static void previousEpisode(void) {
    enter();
    SPTPlayerTrack *episode = song(@"ep",@"spotify:episode:talk"), *voice = song(@"ep",@"spotify:media:intro");
    SPTPlayerTrack *later = source.state.future.lastObject;
    reportCurrent(source.state.track,@[voice,episode,later]);
    reportCurrent(episode,@[later]);
    [source.state setValue:@[voice] forKey:@"reverse"];
    [source.state setValue:@5 forKey:@"position"]; send(source.state);
    NSDictionary *saved = savedHistory();
    HARNESS_CHECK([saved[@"played"] containsObject:@"ep"]);
    [source skipToPreviousTrackWithOptions:nil track:nil loggingParams:nil];
    [source.state setValue:@0 forKey:@"position"]; send(source.state);
    HARNESS_CHECK(([[reader.rows valueForKey:@"UID"] isEqual:@[@"c"]]) && [savedHistory() isEqual:saved]);
    [source skipToPreviousTrackWithOptions:nil track:voice loggingParams:nil];
    reportCurrent(voice,@[episode,later]);
    HARNESS_CHECK(([[reader.rows valueForKey:@"UID"] isEqual:@[@"ep",@"c"]]));
    reportCurrent(episode,@[later]);
    HARNESS_CHECK(!source.jumps);
}
static void previousRelaunch(BOOL restore) {
    NSString *file = [NSProcessInfo.processInfo.environment[@"CFFIXED_USER_HOME"] stringByAppendingPathComponent:@"at-c.plist"];
    SPTPlayerState *state = snapshot(SGDJContextURI);
    SPTPlayerTrack *a = state.future[0], *b = state.future[1], *c = state.future[2];
    if (!restore) {
        [state setValue:a forKey:@"track"]; [state setValue:@[b,c] forKey:@"future"];
        send(state); reportCurrent(b,@[c]); reportCurrent(c,@[]);
        HARNESS_CHECK(([savedHistory()[@"played"] isEqual:@[@"a",@"b",@"c"]]));
        HARNESS_CHECK([savedHistory() writeToFile:file atomically:YES]);
        return;
    }
    NSDictionary *saved = [NSDictionary dictionaryWithContentsOfFile:file];
    HARNESS_CHECK(saved);
    [NSUserDefaults.standardUserDefaults setObject:saved forKey:SGKeyDJQueueSession];
    [state setValue:c forKey:@"track"]; [state setValue:@[] forKey:@"future"]; [state setValue:@[a,b] forKey:@"reverse"];
    queue.track = c; source.physicalQueue = queue; send(state);
    HARNESS_CHECK(([savedHistory()[@"played"] isEqual:@[@"a",@"b",@"c"]]));
    [reader player:source queueDidChange:queue];
    [source skipToPreviousTrackWithOptions:nil track:nil loggingParams:nil];
    [state setValue:@[a] forKey:@"reverse"]; reportCurrent(b,@[c]);
    HARNESS_CHECK(([[reader.rows valueForKey:@"UID"] isEqual:@[@"c"]]));
    [source skipToPreviousTrackWithOptions:nil track:nil loggingParams:nil];
    reportCurrent(a,@[b,c]);
    HARNESS_CHECK(([[reader.rows valueForKey:@"UID"] isEqual:@[@"b",@"c"]]));
    HARNESS_CHECK([savedHistory()[@"currentUID"] isEqual:@"a"] && ([savedHistory()[@"played"] isEqual:@[@"a"]]));
    HARNESS_CHECK([[source skipToNextTrackWithOptions:nil track:nil loggingParams:nil] isEqual:@"original next"]);
    reportCurrent(b,@[c]); HARNESS_CHECK(!source.jumps);
}
static void previousProtected(NSString *scenario) {
    enter();
    SPTPlayerTrack *a = source.state.future[0], *b = source.state.future[1], *c = source.state.future[2];
    if ([scenario hasSuffix:@"deleted"]) {
        DJTable *table = [DJTable new]; attach(table);
        id vc = [_TtC14Queue_ViewImpl19QueueViewController new]; [vc setView:table]; [vc viewDidAppear:NO];
        DJPan *pan = [DJPan new]; [table addGestureRecognizer:pan];
        pan.phase = UIGestureRecognizerStateBegan; [vc onSwipePanGestureWithGesture:pan];
        pan.phase = UIGestureRecognizerStateEnded; [vc onSwipePanGestureWithGesture:pan];
        [source skipToPreviousTrackWithOptions:nil track:b loggingParams:nil];
    } else {
        HARNESS_CHECK(arrangeByDrag(reader.rows,1,0)); (void)rows();
        if ([scenario hasSuffix:@"prepared"]) {
            sWrapper = source; queueAhead();
            HARNESS_CHECK([source.requested.UID isEqual:@"b"]);
            SPTPlayerTrack *copy = [source.requested copy]; [copy setValue:@"qprepared" forKey:@"UID"];
            reportCurrent(source.state.track,@[copy,a,b,c]); sWrapper = nil; reportCurrent(copy,@[a,b,c]);
            [source skipToPreviousTrackWithOptions:nil track:b loggingParams:nil];
        } else HARNESS_CHECK(advanceTo(b,YES));
    }
    reportCurrent(b,@[c]);
    [source skipToPreviousTrackWithOptions:nil track:a loggingParams:nil];
    reportCurrent(a,@[b,c]);
    HARNESS_CHECK(([[reader.rows valueForKey:@"UID"] isEqual:@[@"c"]]));
    HARNESS_CHECK([savedHistory()[@"hidden"] containsObject:@"b"] && [savedHistory()[@"played"] containsObject:@"b"]);
    NSUInteger jumps = source.jumps;
    [source skipToNextTrackWithOptions:nil track:nil loggingParams:nil];
    HARNESS_CHECK(source.jumps == jumps+1 && source.jumpTarget == c);
    reportCurrent(b,@[c]); send(source.state);
    HARNESS_CHECK(source.jumps == jumps+2 && source.jumpTarget == c);
}
static void jumpDuringRedraw(BOOL manual) {
    enter(); sWrapper = source;
    SPTPlayerTrack *target = song(@"lost",@"spotify:track:lost"), *c = source.state.future[2];
    HARNESS_CHECK(advanceTo(target,NO));
    SPTPlayerTrack *copy = [source.requested copy]; [copy setValue:@"qprepared" forKey:@"UID"];
    __block BOOL redrawn = NO;
    reader.onRows = ^{
        redrawn = YES; reader.onRows = nil;
        if (manual) { queue.nextTracks = @[song(@"qmanual",@"spotify:track:manual")]; (void)rows(); }
        else [source pause:nil];
    };
    reportCurrent(source.state.track,@[copy,c]); HARNESS_CHECK(redrawn && !source.jumps);
    if (!manual) {
        reportCurrent(source.state.track,@[c]);
        HARNESS_CHECK(advanceTo(target,NO) && source.adds == 2);
        SPTPlayerTrack *marked = [source.requested copy]; [marked setValue:@"qsecond" forKey:@"UID"];
        __block BOOL nested = NO;
        reader.onRows = ^{ reader.onRows = nil; nested = YES; send(source.state); };
        reportCurrent(source.state.track,@[marked,song(@"fresh",@"spotify:track:fresh")]);
        HARNESS_CHECK(nested && source.jumps == 1 && source.jumpTarget == marked);
        send(source.state); HARNESS_CHECK(source.jumps == 1);
        puts("PASS probe: identical nested report dispatches prepared jump once");
    }
}
static void naturalArrival(BOOL prepared) {
    enter();
    NSArray *future = source.state.future;
    SPTPlayerTrack *a = future[0], *b = future[1], *c = future[2];
    if (prepared) {
        sWrapper = source;
        HARNESS_CHECK(arrangeByDrag(reader.rows,1,0)); (void)rows(); queueAhead();
        SPTPlayerTrack *copy = [source.requested copy]; [copy setValue:@"qprepared" forKey:@"UID"];
        DJPlayedProbe *probe = [DJPlayedProbe new];
        sPlayedBefore = probe;
        reportCurrent(source.state.track,[@[copy] arrayByAddingObjectsFromArray:future]);
        HARNESS_CHECK(sIntent && sIntent.phase == SGDJAwaitLanding);
        steadyReports(probe);
        reportCurrent(copy,future);
    } else {
        DJTable *table = [DJTable new]; attach(table);
        id vc = [_TtC14Queue_ViewImpl19QueueViewController new]; [vc setView:table]; [vc viewDidAppear:NO];
        DJPan *pan = [DJPan new]; [table addGestureRecognizer:pan];
        pan.phase = UIGestureRecognizerStateBegan; [vc onSwipePanGestureWithGesture:pan];
        pan.phase = UIGestureRecognizerStateEnded; [vc onSwipePanGestureWithGesture:pan];
        reportCurrent(a,@[b,c]);
    }
    reportCurrent(b,prepared ? @[a,c] : @[c]); send(source.state);
    HARNESS_CHECK(source.jumps == 1 && source.jumpTarget == (prepared ? a : c));
}
static void crossing(BOOL reenter) {
    enter(); sWrapper = source; localOutput = YES;
    NSArray *future = source.state.future; SPTPlayerTrack *target = future[1], *anchor = future[2];
    HARNESS_CHECK(landAtSegmentEnd(target) && activeMute);
    SPTPlayerTrack *copy = [source.requested copy]; [copy setValue:@"qmarked" forKey:@"UID"];
    SPTPlayerTrack *second = [copy copy]; [second setValue:@"qsecond" forKey:@"UID"];
    DJQueueSnapshot *mismatch = [queue copy]; mismatch.track = song(@"other",@"spotify:track:other"); mismatch.nextTracks = @[copy,second];
    [reader player:source queueDidChange:mismatch];
    HARNESS_CHECK(activeMute && source.jumps == 1);
    SPTPlayerState *replacement = snapshot(SGDJContextURI);
    SPTPlayerTrack *new = song(@"new",@"spotify:track:new");
    [new setValue:@{@"page_instance_id":@"replacement"} forKey:@"metadata"];
    [replacement setValue:new forKey:@"track"];
    if (reenter) source.onJump = ^{
        source.onJump = nil; queue.track = new; send(replacement);
    };
    clockOffset += 4;
    reportCurrent(anchor,@[copy,target]);
    HARNESS_CHECK(source.jumpTarget == copy && source.jumps == 2);
    if (reenter) {
        drain();
        HARNESS_CHECK(platform.shown.track == new && platform.shown != replacement && [rows() containsObject:@"b"] && !activeMute);
    } else {
        clockOffset += 5;
        send(source.state);
        HARNESS_CHECK(!activeMute && [rows() containsObject:@"b"]);
        reportCurrent(anchor,@[target]); localOutput = NO;
        HARNESS_CHECK(advanceTo(song(@"unseen",@"spotify:track:new"),NO) && source.adds == 2);
    }
}
static void retryPreparation(BOOL pause) {
    enter(); sWrapper = source;
    SPTPlayerTrack *target = song(@"lost",@"spotify:track:lost");
    HARNESS_CHECK(advanceTo(target,NO) && source.adds == 1);
    SPTPlayerTrack *copy = [source.requested copy]; [copy setValue:@"qlate" forKey:@"UID"];
    if (pause) {
        [source.state setValue:@YES forKey:@"isPaused"]; send(source.state);
        [source.state setValue:@NO forKey:@"isPaused"]; send(source.state);
    } else {
        expireIntent(sIntent,sIntent.deadline);
        HARNESS_CHECK(!advanceTo(target,NO) && source.adds == 1);
        source.rejectWrite = YES; queue.revision = @"late"; queue.nextTracks = @[copy]; (void)rows();
        HARNESS_CHECK(source.writes == 1 && [[source.physicalQueue nextTracks] isEqual:@[copy]]);
        clockOffset += 60; source.rejectWrite = NO; (void)rows();
        HARNESS_CHECK(source.writes == 1);
        queue.revision = @"advanced-with-copy"; (void)rows();
        HARNESS_CHECK(source.writes == 2 && ![[source.physicalQueue nextTracks] count]);
        queue.nextTracks = @[]; queue.revision = @"removed"; source.physicalQueue = queue; (void)rows();
        HARNESS_CHECK(!beginIntent(target,YES,NO,nil));
    }
    HARNESS_CHECK(advanceTo(target,NO) && source.adds == 2);
    if (!pause) {
        SPTPlayerTrack *marked = [source.requested copy]; [marked setValue:@"qexternal" forKey:@"UID"];
        queue.nextTracks = @[marked]; queue.revision = @"materialized";
        reportCurrent(source.state.track,@[marked]);
        HARNESS_CHECK(source.jumpTarget == marked);
        expireIntent(sIntent,sIntent.deadline);
        NSUInteger writes = source.writes;
        queue.nextTracks = @[]; queue.revision = @"externally-removed";
        reportCurrent(source.state.track,@[]); HARNESS_CHECK(!advanceTo(target,NO));
        drain();
        HARNESS_CHECK(source.writes == writes && advanceTo(target,NO) && source.adds == 3);
        puts("PASS probe: externally retired observed copy permits explicit retry");
    }
}
static void retirement(BOOL overtake,BOOL siblings) {
    enter(); sWrapper = source;
    SPTPlayerTrack *target = song(@"absent",@"spotify:track:t");
    HARNESS_CHECK(advanceTo(target,NO));
    SPTPlayerTrack *copy = [source.requested copy]; [copy setValue:@"qours" forKey:@"UID"];
    expireIntent(sIntent,sIntent.deadline);
    if (!overtake) {
        drain(); NSUInteger reads = source.reads;
        HARNESS_CHECK(reads == 1);
        (void)rows(); (void)rows(); HARNESS_CHECK(source.reads == reads);
        clockOffset += 60; queue.nextTracks = @[copy]; queue.revision = @"long-after-expiry"; (void)rows();
        HARNESS_CHECK(source.reads == reads && !source.writes);
        return;
    }
    __block void (^reply)(id);
    source.fetch = ^(void (^cb)(id)){ reply = [cb copy]; };
    DJSource *one = siblings ? siblingHandle() : source, *two = siblings ? siblingHandle() : source;
    DJReader *other = [DJReader new];
    if (siblings) {
        [reader player:one queueDidChange:queue];
        [reader player:one queueDidChange:queue];
    }
    queue.revision = @"late"; queue.nextTracks = @[copy]; [reader player:one queueDidChange:queue];
    HARNESS_CHECK(reply);
    DJQueueSnapshot *stale = [queue copy];
    SPTPlayerTrack *manual = song(@"qadded",@"spotify:track:t");
    queue.revision = @"concurrent"; queue.nextTracks = @[manual,copy];
    dispatch_semaphore_t entered = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        [other player:two queueDidChange:queue]; dispatch_semaphore_signal(entered);
    });
    HARNESS_CHECK(!dispatch_semaphore_wait(entered,dispatch_time(DISPATCH_TIME_NOW,2*NSEC_PER_SEC)));
    source.fetch = nil; reply(stale);
    HARNESS_CHECK(source.writes == 1 && [[source.physicalQueue nextTracks] isEqual:@[manual]] &&
        [[source.physicalQueue revision] isEqual:@"concurrent"]);
    drain();
    HARNESS_CHECK(reader.receivedPlayer == one && other.receivedPlayer == two &&
        ([[other.rows valueForKey:@"UID"] isEqual:@[@"qadded",@"qours",@"a",@"b",@"c"]]) &&
        [reader.rows isEqual:other.rows]);
    if (siblings) HARNESS_CHECK(!one.reads && !two.reads && !one.writes && !two.writes);
}
static void laterProofDuringFetch(void) {
    send(snapshot(@"spotify:album:ordinary"));
    source = [DJSource new]; queue = [DJQueueSnapshot new]; queue.nextTracks = @[];
    enter(); sWrapper = source;
    HARNESS_CHECK(advanceTo(song(@"p0",@"spotify:track:p0"),NO));
    __block void (^oldReply)(id);
    source.fetch = ^(void (^reply)(id)){ oldReply = [reply copy]; };
    expireIntent(sIntent,sIntent.deadline); drain(); HARNESS_CHECK(oldReply);
    id beforeP1 = [queue copy];
    SPTPlayerTrack *p1 = song(@"p1",@"spotify:track:p1");
    HARNESS_CHECK(advanceTo(p1,NO));
    SPTPlayerTrack *marked = [source.requested copy]; [marked setValue:@"qmarked" forKey:@"UID"];
    reportCurrent(source.state.track,@[marked]); HARNESS_CHECK(source.jumpTarget == marked);
    expireIntent(sIntent,sIntent.deadline);
    NSUInteger reads = source.reads;
    source.fetch = nil; oldReply(beforeP1);
    HARNESS_CHECK(source.reads == reads+1 && !source.writes);
    queue.revision = @"after-P1"; queue.nextTracks = @[marked]; (void)rows();
    HARNESS_CHECK(source.writes == 1 && ![[source.physicalQueue nextTracks] count]);
    queue = source.physicalQueue; queue.revision = @"retired-P1"; reportCurrent(source.state.track,@[]); (void)rows();
    HARNESS_CHECK(advanceTo(p1,NO) && source.adds == 3);
    puts("PASS probe: pre-P1 fetch cannot retire P1; its later physical revision cleans up the marked copy");
}
static void retirementPublisherSwitch(void) {
    enter(); sWrapper = source;
    HARNESS_CHECK(advanceTo(song(@"absent",@"spotify:track:t"),NO));
    SPTPlayerTrack *marked = [source.requested copy]; [marked setValue:@"qours" forKey:@"UID"];
    expireIntent(sIntent,sIntent.deadline);
    __block void (^held)(id);
    source.fetch = ^(void (^reply)(id)){ held = reply; };
    queue.nextTracks = @[marked]; queue.revision = @"marked";
    [reader player:source queueDidChange:queue]; HARNESS_CHECK(held);
    [reader player:[DJSource new] queueDidChange:queue];

    DJSource *publisher = siblingHandle(); publisher.state = [source.state copy];
    [platform player:publisher stateDidChange:publisher.state];
    SPTPlayerTrack *manual = song(@"qadded",@"spotify:track:t");
    DJQueueSnapshot *current = [queue copy]; current.revision = @"addition"; current.nextTracks = @[manual,marked];
    publisher.physicalQueue = current;
    [reader player:publisher queueDidChange:current];
    held(queue); drain();
    HARNESS_CHECK(!source.writes && publisher.writes == 1 && [[publisher.physicalQueue nextTracks] isEqual:@[manual]] &&
        [[publisher.physicalQueue revision] isEqual:@"addition"]);
}
static void disjointIDs(BOOL prefetch) {
    enter(); HARNESS_CHECK(arrangeByDrag(reader.rows,2,0)); (void)rows();
    NSArray *native = source.state.future;
    SPTPlayerTrack *unknown = song(@"new",@"spotify:track:new");
    if (prefetch) {
        [unknown setValue:@{} forKey:@"metadata"];
        reportCurrent(source.state.track,[native arrayByAddingObject:unknown]);
    }
    [unknown setValue:@{@"interaction_id":@"X"} forKey:@"metadata"];
    queue.nextTracks = native; reportCurrent(unknown,native);
    HARNESS_CHECK(([rows() isEqual:@[@"a",@"b",@"c"]]));
    [unknown setValue:@{@"page_instance_id":@"B",@"interaction_id":@"X"} forKey:@"metadata"];
    requestMode = YES; SGDJQueueNextSetTapped();
    reader.onRows = ^{
        reader.onRows = nil; send(source.state); SGDJQueueNextSetTapped();
    };
    send(source.state); queue.nextTracks = @[];
    HARNESS_CHECK(source.prompts == 2);
    HARNESS_CHECK(([rows() isEqual:@[@"a",@"b",@"c"]]));
}
static void pausedTransitions(BOOL advance) {
    enter(); requestMode = YES;
    [source.state setValue:@YES forKey:@"isPaused"]; send(source.state);
    SGDJQueueNextSetTapped(); send(source.state); SGDJQueueNextSetTapped();
    HARNESS_CHECK(source.prompts == 1);
    SGDJPickCancel(); requestMode = NO; remotePlayback = YES;
    SPTPlayerTrack *anchor = source.state.future.lastObject, *voice = song(@"close",@"spotify:media:outro");
    SGDJQueueNextSetTapped(); HARNESS_CHECK(source.jumpTarget == anchor && source.jumps == 1);
    [source.state setValue:@NO forKey:@"isPaused"]; reportCurrent(anchor,@[voice]); send(source.state);
    HARNESS_CHECK(source.jumps == 1);
    [sSkip.stall fire]; HARNESS_CHECK(source.jumps == 2 && !source.jumpTarget);
    if (advance) reportCurrent(voice,@[]);
    SPTPlayerTrack *fresh = song(@"other",@"spotify:track:new"); [fresh setValue:@{@"page_instance_id":@"other"} forKey:@"metadata"];
    reportCurrent(advance ? voice : anchor,@[fresh]); HARNESS_CHECK(source.jumpTarget == fresh && source.jumps == 3);
    reportCurrent(fresh,@[]); HARNESS_CHECK(source.pauses == 1);
    queue.nextTracks = @[song(@"qmanual",@"spotify:track:manual")]; (void)rows();
    SGDJQueueNextSetTapped(); HARNESS_CHECK(notices == 1 && source.jumps == 3);
}
static void ordinaryDelivery(NSArray *tracks);
static void forwardCopies(void) {
    send(snapshot(SGDJContextURI)); queue.track = source.state.track; queue.revision = @"r1";
    id first = [NSObject new], second = [NSObject new];
    __block NSUInteger roots = 0, leaves = 0;
    __block dispatch_block_t delayed;
    deliverQueue(first,source,queue,YES,^(id r,id p,id envelope){
        roots++; HARNESS_CHECK(roots == 1);
        DJQueueSnapshot *forwardedCopy = [envelope copy];
        id receipt = objc_getAssociatedObject(envelope,&kRenderReceipt);
        HARNESS_CHECK(receipt && receipt == objc_getAssociatedObject([envelope track],&kRenderReceipt) &&
            receipt == objc_getAssociatedObject(forwardedCopy,&kRenderReceipt) &&
            receipt == objc_getAssociatedObject(forwardedCopy.track,&kRenderReceipt) &&
            !objc_getAssociatedObject(queue.track,&kRenderReceipt) && !objc_getAssociatedObject(source.state.track,&kRenderReceipt));
        id deferredReader = [NSObject new];
        deliverQueue(deferredReader,[DJSource new],forwardedCopy,YES,^(id r2,id p2,id q){ HARNESS_FAIL(@"foreign render delivered"); });
        delayed = ^{
            DJQueueSnapshot *stale = [envelope copy];
            HARNESS_CHECK(receipt == objc_getAssociatedObject(stale,&kRenderReceipt) &&
                receipt == objc_getAssociatedObject(stale.track,&kRenderReceipt));
            SGDJPhysicalIngress *clock = physicalIngress(p);
            uint64_t before = atomic_load(&clock->sequence);
            deliverQueue(deferredReader,p,stale,YES,^(id r2,id p2,id q){ leaves++; });
            HARNESS_CHECK(before == atomic_load(&clock->sequence));
        };
        deliverQueue(second,p,forwardedCopy,YES,^(id r2,id p2,id received){
            leaves++;
            HARNESS_CHECK(received == forwardedCopy && ([[received nextTracks] count] == 3));
            deliverQueue(r,p2,[received copy],YES,^(id again,id source,id q){ HARNESS_FAIL(@"queue fanned back to origin"); });
        });
    });
    HARNESS_CHECK(roots == 1 && leaves == 1);
    ordinaryDelivery(@[song(@"qnew",@"spotify:track:new"),song(@"qkeep",@"spotify:track:keep"),song(@"qother",@"spotify:track:other")]);
    (void)rows(); delayed();
    HARNESS_CHECK(roots == 1 && leaves == 1 && ([[reader.rows valueForKey:@"UID"] isEqual:@[@"qnew",@"qkeep",@"qother"]]));
}
static void forwarded(void) {
    @autoreleasepool { forwardCopies(); }
    enter(); UITableView *table = [UITableView new]; attach(table);
    id vc = [_TtC14Queue_ViewImpl19QueueViewController new]; [vc setView:table]; [vc viewDidAppear:NO];
    [vc tableView:table willBeginReorderingRowAtIndexPath:row(1)];
    [vc tableView:table targetIndexPathForMoveFromRowAtIndexPath:row(1) toProposedIndexPath:row(0)];
    [dataSource tableView:table moveRowAtIndexPath:row(1) toIndexPath:row(0)];
    HARNESS_CHECK(source.writes == 1 && ([[[source.physicalQueue nextTracks] valueForKey:@"UID"] isEqual:@[@"qkeep",@"qnew",@"qother"]]));
}
static void replacedTable(BOOL prefix) {
    if (prefix) queue.nextTracks = @[song(@"qone",@"spotify:track:one"),song(@"qtwo",@"spotify:track:two")];
    enter(); DJTable *a = [DJTable new], *b = [DJTable new]; attach(a);
    id vc = [_TtC14Queue_ViewImpl19QueueViewController new]; UIView *page = [UIView new]; [vc setView:page]; [page addSubview:a];
    [vc viewDidAppear:NO];
    if (prefix) {
        __block void (^reply)(id); source.fetch = ^(void (^cb)(id)){ reply = [cb copy]; };
        NSIndexPath *from = [NSIndexPath indexPathForRow:1 inSection:0], *to = [NSIndexPath indexPathForRow:0 inSection:0];
        [vc tableView:a willBeginReorderingRowAtIndexPath:from];
        [vc tableView:a targetIndexPathForMoveFromRowAtIndexPath:from toProposedIndexPath:to];
        [dataSource tableView:a moveRowAtIndexPath:from toIndexPath:to];
        a.hidden = YES; [page addSubview:b]; attach(b); [vc viewDidLayoutSubviews]; HARNESS_CHECK(reply); reply(queue);
        HARNESS_CHECK(!source.writes);
        source.fetch = nil; [vc tableView:b willBeginReorderingRowAtIndexPath:from];
        [vc tableView:b targetIndexPathForMoveFromRowAtIndexPath:from toProposedIndexPath:to];
        [dataSource tableView:b moveRowAtIndexPath:from toIndexPath:to]; HARNESS_CHECK(source.writes == 1);
    } else {
        DJPan *pan = [DJPan new]; [a addGestureRecognizer:pan]; pan.phase = UIGestureRecognizerStateBegan;
        [vc onSwipePanGestureWithGesture:pan]; a.hidden = YES; [page addSubview:b]; attach(b); [vc viewDidLayoutSubviews]; pan.phase = UIGestureRecognizerStateEnded;
        [vc onSwipePanGestureWithGesture:pan]; HARNESS_CHECK(([rows() isEqual:@[@"a",@"b",@"c"]]));
        [b addGestureRecognizer:pan]; pan.phase = UIGestureRecognizerStateBegan; [vc onSwipePanGestureWithGesture:pan];
        pan.phase = UIGestureRecognizerStateEnded; [vc onSwipePanGestureWithGesture:pan];
        HARNESS_CHECK(([rows() isEqual:@[@"a",@"c"]]));
    }
}
static void toolbar(NSString *scenario) {
    BOOL deselect = [scenario hasSuffix:@"deselect"], reject = [scenario hasSuffix:@"reject"];
    BOOL remove = ![scenario hasSuffix:@"up"];
    if (remove) queue.nextTracks = @[song(@"qone",@"spotify:track:repeat"),song(@"qtwo",@"spotify:track:repeat")];
    enter(); UITableView *table = [UITableView new]; attach(table);
    _TtC14Queue_ViewImpl19QueueViewController *vc = [_TtC14Queue_ViewImpl19QueueViewController new]; vc.view = [UIView new];
    [vc.view addSubview:table]; UIControl *close = [UIControl new], *action = [UIControl new];
    close.accessibilityIdentifier = @"queue-close-edit-button";
    action.accessibilityIdentifier = remove ? @"queue-edit-toolbar-remove" : @"queue-edit-toolbar-move-up";
    [vc.view addSubview:close]; [vc.view addSubview:action]; [vc viewDidAppear:NO]; [vc viewDidLayoutSubviews];
    void (^selectRows)(NSArray *) = ^(NSArray *indices) {
        for (NSNumber *i in indices) [vc tableView:table didSelectRowAtIndexPath:[NSIndexPath indexPathForRow:i.integerValue inSection:0]];
    };
    selectRows(deselect ? @[@0,@0] : reject ? @[@0,@3] : remove ? @[@0,@1] : @[@1,@2]);
    if (remove && !deselect && !reject) {
        DJQueueSnapshot *fresh = [queue copy]; fresh.revision = @"newer";
        fresh.nextTracks = [queue.nextTracks arrayByAddingObject:song(@"qthird",@"spotify:track:added")];
        source.physicalQueue = fresh;
    }
    [action sendAction:@selector(noop:) to:vc forEvent:nil];
    if (deselect) {
        HARNESS_CHECK(!vc.firstSelected && !vc.removedFirst && !source.writes && [rows().firstObject isEqual:@"qone"]);
    } else if (reject) {
        NSArray *intact = @[@"qone",@"qtwo",@"a",@"b",@"c"];
        HARNESS_CHECK(notices == 1 && !source.writes && [[reader.rows valueForKey:@"UID"] isEqual:intact]);
        action.accessibilityIdentifier = @"queue-edit-toolbar-move-up";
        [action sendAction:@selector(noop:) to:vc forEvent:nil];
        HARNESS_CHECK(notices == 2 && !source.writes && [[reader.rows valueForKey:@"UID"] isEqual:intact]);
        action.accessibilityIdentifier = @"queue-edit-toolbar-remove"; selectRows(@[@3]);
        [action sendAction:@selector(noop:) to:vc forEvent:nil]; queue = source.physicalQueue;
        HARNESS_CHECK(source.writes == 1 && ([rows() isEqual:@[@"qtwo",@"a",@"b",@"c"]]));
        puts("PASS probe: mixed edits show a notice without writing; removing Q1 alone leaves B visible");
    } else if (remove) {
        queue = source.physicalQueue;
        HARNESS_CHECK(source.reads == 1 && source.writes == 1 && [queue.revision isEqual:@"newer"] &&
            ([rows() isEqual:@[@"qthird",@"a",@"b",@"c"]]));
    } else {
        HARNESS_CHECK(([rows() isEqual:@[@"b",@"c",@"a"]]) && !source.writes);
        action.accessibilityIdentifier = @"queue-edit-toolbar-remove";
        selectRows(@[@0,@1]); [action sendAction:@selector(noop:) to:vc forEvent:nil];
        HARNESS_CHECK(([rows() isEqual:@[@"a"]]) && !source.writes && !notices);
    }
}
static dispatch_block_t heldBuild(void) {
    __block dispatch_block_t held;
    reader.deferBuild = ^(dispatch_block_t build){ held = build; };
    [reader player:source queueDidChange:queue]; reader.deferBuild = nil; HARNESS_CHECK(held); return held;
}
static void ordinaryDelivery(NSArray *tracks) {
    send(snapshot(@"spotify:album:ordinary")); queue.track = source.state.track;
    queue.nextTracks = tracks; queue.revision = @"r1"; source.physicalQueue = queue;
}
static void ordinaryPartial(BOOL postDJ) {
    UITableView *table = [UITableView new]; attach(table);
    id vc = [_TtC14Queue_ViewImpl19QueueViewController new]; [vc setView:table]; [vc viewDidAppear:NO];
    NSIndexPath *from = [NSIndexPath indexPathForRow:1 inSection:0], *to = [NSIndexPath indexPathForRow:0 inSection:0];
    void (^lift)(void) = ^{ [vc tableView:table willBeginReorderingRowAtIndexPath:from]; };
    void (^drop)(void) = ^{ [dataSource tableView:table moveRowAtIndexPath:from toIndexPath:to]; };
    void (^move)(BOOL) = ^(BOOL allowed){
        NSUInteger before = dataSource.nativeMoves;
        lift(); drop(); HARNESS_CHECK(dataSource.nativeMoves == before+allowed && !source.writes);
    };
    if (postDJ) {
        for (NSNumber *identical in @[@YES,@NO]) {
            NSArray *hand = @[song(@"q1",@"spotify:track:same"),song(@"q2",@"spotify:track:same")];
            queue.nextTracks = hand; enter(); reportCurrent(source.state.track,@[]);
            dispatch_block_t deferred = heldBuild(); lift();
            ordinaryDelivery(identical.boolValue ? hand : [@[song(@"q3",@"spotify:track:new")] arrayByAddingObjectsFromArray:hand]);
            (void)rows(); deferred(); NSUInteger before = dataSource.nativeMoves;
            drop(); HARNESS_CHECK(dataSource.nativeMoves == before);
            move(YES);
        }
    }
    ordinaryDelivery(@[song(@"o1",@"spotify:track:first"),song(@"",@"spotify:track:empty"),song(@"o2",@"spotify:track:last")]); (void)rows();
    {
        HARNESS_CHECK(![(id)dataSource respondsToSelector:NSSelectorFromString(@"snapshot")] &&
            ![(id)dataSource respondsToSelector:NSSelectorFromString(@"applySnapshot:animatingDifferences:completion:")]);
        HARNESS_CHECK([(id<UITableViewDataSource>)dataSource tableView:table canMoveRowAtIndexPath:from]);
        HARNESS_CHECK([[vc tableView:table targetIndexPathForMoveFromRowAtIndexPath:from toProposedIndexPath:to] isEqual:to]);
        move(YES);
        DJPan *pan = [DJPan new]; [table addGestureRecognizer:pan];
        pan.phase = UIGestureRecognizerStateBegan; [vc onSwipePanGestureWithGesture:pan];
        pan.phase = UIGestureRecognizerStateEnded; [vc onSwipePanGestureWithGesture:pan];
        HARNESS_CHECK([vc nativeSwipes] == 1 && [vc nativeTargets] && dataSource.permissions);
        [vc tableView:table didSelectRowAtIndexPath:from]; HARNESS_CHECK([vc nativeTaps] == 1);
        puts("PASS ordinary gestures, including empty UID, delegate without snapshot authority");
    }
}
static UIControl *installClear(_TtC14Queue_ViewImpl19QueueViewController *vc,dispatch_block_t action) {
    UIControl *clear = [UIControl new]; clear.accessibilityIdentifier = @"queue-edit-toolbar-clear-selection";
    __weak typeof(vc) owner = vc;
    [clear addAction:[UIAction actionWithHandler:^(__kindof UIAction *sender){
        [owner.nativeSelection removeAllObjects]; owner.firstSelected = NO;
        if (action) action();
    }] forControlEvents:UIControlEventTouchUpInside];
    [vc.view addSubview:clear]; return clear;
}
static void sheetFences(BOOL toolbarAction) {
    queue.nextTracks = @[song(@"q1",@"spotify:track:one"),song(@"q2",@"spotify:track:two")]; enter();
    UIView *page = [UIView new]; UITableView *table = [UITableView new]; attach(table);
    _TtC14Queue_ViewImpl19QueueViewController *vc = [_TtC14Queue_ViewImpl19QueueViewController new]; vc.view = page;
    UIControl *close = [UIControl new], *remove = [UIControl new];
    close.accessibilityIdentifier = @"queue-close-edit-button"; remove.accessibilityIdentifier = @"queue-edit-toolbar-remove";
    [page addSubview:table]; [page addSubview:close]; [page addSubview:remove]; [vc viewDidAppear:NO]; [vc viewDidLayoutSubviews];
    installClear(vc,nil);
    NSIndexPath *one = [NSIndexPath indexPathForRow:0 inSection:0], *two = [NSIndexPath indexPathForRow:1 inSection:0];
    void (^move)(void) = ^{
        [vc tableView:table willBeginReorderingRowAtIndexPath:two];
        [vc tableView:table targetIndexPathForMoveFromRowAtIndexPath:two toProposedIndexPath:one];
        [dataSource tableView:table moveRowAtIndexPath:two toIndexPath:one];
    };
    void (^act)(void) = ^{
        if (!toolbarAction) { move(); return; }
        [vc tableView:table didSelectRowAtIndexPath:one];
        [remove sendAction:@selector(noop:) to:vc forEvent:nil];
    };
    __block void (^reply)(id);
    source.fetch = ^(void (^cb)(id)){ reply = cb; }; act(); HARNESS_CHECK(reply);
    [vc viewDidDisappear:NO]; [vc viewDidAppear:NO]; reply(queue); HARNESS_CHECK(!source.writes);
    {
        reply = nil; act(); HARNESS_CHECK(reply);
        dispatch_semaphore_t returned = dispatch_semaphore_create(0);
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
            deliverQueue(reader,source,[queue copy],YES,^(id r,id p,id q){}); dispatch_semaphore_signal(returned);
        });
        HARNESS_CHECK(!dispatch_semaphore_wait(returned,dispatch_time(DISPATCH_TIME_NOW,2*NSEC_PER_SEC)));
        reply(queue); HARNESS_CHECK(!source.writes);
        (void)rows(); drain();
        HARNESS_CHECK([displayUID(table,one) isEqual:@"q1"] && [dataSource tableView:table canMoveRowAtIndexPath:one]);
        puts("PASS H4: overtaken physical reply rejected before main invalidation; newer apply survives it");
    }
    if (toolbarAction) {
        [vc tableView:table didSelectRowAtIndexPath:one];
        HARNESS_CHECK(vc.firstSelected);
        ordinaryDelivery(queue.nextTracks); (void)rows();
        HARNESS_CHECK(!vc.nativeSelection.count);
        [vc noop:remove];
        HARNESS_CHECK(!vc.removedFirst && !source.writes);
        [vc tableView:table didSelectRowAtIndexPath:two];
        HARNESS_CHECK([vc.nativeSelection isEqual:[NSSet setWithObject:@"q2"]]);
        [vc noop:remove];
        HARNESS_CHECK(source.writes == 1 && ([[[source.physicalQueue nextTracks] valueForKey:@"UID"] isEqual:@[@"q1"]]));
        enter(); [vc tableView:table didSelectRowAtIndexPath:one];
        [vc tableView:table didDeselectRowAtIndexPath:one];
        [remove sendAction:@selector(noop:) to:vc forEvent:nil]; HARNESS_CHECK(source.writes == 1);
    }
    source.fetch = nil; act(); HARNESS_CHECK(source.writes == 1+toolbarAction && !dataSource.nativeMoves);
    puts("PASS H6: prior sheet's fetch cannot write after reopen; fresh edit succeeds");
}
static void nativeDJEdits(void) {
    queue.nextTracks = @[song(@"q1",@"spotify:track:same"),song(@"q2",@"spotify:track:same")]; enter();
    DJTable *table = [DJTable new]; attach(table);
    _TtC14Queue_ViewImpl19QueueViewController *vc = [_TtC14Queue_ViewImpl19QueueViewController new];
    vc.view = [UIView new]; [vc.view addSubview:table]; [vc viewDidAppear:NO];
    NSIndexPath *(^path)(NSInteger) = ^(NSInteger row){ return [NSIndexPath indexPathForRow:row inSection:0]; };
    void (^move)(NSInteger,NSInteger) = ^(NSInteger from,NSInteger to){
        [vc tableView:table willBeginReorderingRowAtIndexPath:path(from)];
        [vc tableView:table targetIndexPathForMoveFromRowAtIndexPath:path(from) toProposedIndexPath:path(to)];
        [dataSource tableView:table moveRowAtIndexPath:path(from) toIndexPath:path(to)];
    };
    move(1,0);
    HARNESS_CHECK(source.writes == 1 && ([[[source.physicalQueue nextTracks] valueForKey:@"UID"] isEqual:@[@"q2",@"q1"]]));
    queue = source.physicalQueue; (void)rows(); move(4,2);
    HARNESS_CHECK(([rows() isEqual:@[@"q2",@"q1",@"c",@"a",@"b"]]) && source.writes == 1);
    queue.nextTracks = @[]; (void)rows(); sWrapper = source;
    [SGDJFixture show:@[@"c",@"b",@"a"] on:dataSource];
    [vc tableView:table didSelectRowAtIndexPath:path(1)];
    HARNESS_CHECK(source.jumps == 1 && [source.jumpTarget.UID isEqual:@"b"] && !vc.nativeTaps);
    DJPan *pan = [DJPan new]; [table addGestureRecognizer:pan];
    void (^swipe)(BOOL) = ^(BOOL right){
        pan.right = right; pan.phase = UIGestureRecognizerStateBegan; [vc onSwipePanGestureWithGesture:pan];
        pan.phase = UIGestureRecognizerStateEnded; [vc onSwipePanGestureWithGesture:pan];
    };
    swipe(YES); HARNESS_CHECK(source.adds == 1 && [source.requested.UID isEqual:@"b"]);
    swipe(NO); HARNESS_CHECK(([rows() isEqual:@[@"c",@"a"]]) && !vc.nativeSwipes);
    UIControl *close = [UIControl new], *action = [UIControl new];
    close.accessibilityIdentifier = @"queue-close-edit-button"; [vc.view addSubview:close]; [vc.view addSubview:action];
    [vc tableView:table didSelectRowAtIndexPath:path(1)];
    action.accessibilityIdentifier = @"queue-edit-toolbar-move-up"; [action sendAction:@selector(noop:) to:vc forEvent:nil];
    HARNESS_CHECK(([rows() isEqual:@[@"a",@"c"]]));
    [vc tableView:table didSelectRowAtIndexPath:path(0)];
    action.accessibilityIdentifier = @"queue-edit-toolbar-remove"; [action sendAction:@selector(noop:) to:vc forEvent:nil];
    HARNESS_CHECK(([rows() isEqual:@[@"c"]]) && source.writes == 1 && !dataSource.nativeMoves);
    [vc viewDidDisappear:NO]; send(snapshot(@"spotify:album:ordinary"));
    puts("PASS native DJ construction: prefix and suffix moves, tap, both swipes, toolbar Move Up and Remove");
}
static void sheets(void) {
    enter();
    UITableView *ta = [UITableView new]; attach(ta);
    id a = dataSource;
    _TtC14Queue_ViewImpl19QueueViewController *va = [_TtC14Queue_ViewImpl19QueueViewController new];
    va.view = ta; [va viewDidAppear:NO];
    dispatch_block_t lateBuild = heldBuild();
    [va tableView:ta willBeginReorderingRowAtIndexPath:row(1)];
    [va tableView:ta targetIndexPathForMoveFromRowAtIndexPath:row(1) toProposedIndexPath:row(0)];
    [ta reconfigureRowsAtIndexPaths:@[row(0)]];
    [va viewDidDisappear:NO];
    UITableView *tb = [UITableView new]; attach(tb);
    _TtC14Queue_ViewImpl19QueueViewController *vb = [_TtC14Queue_ViewImpl19QueueViewController new]; vb.view = tb;
    [vb viewDidAppear:NO]; (void)rows();
    lateBuild(); [a tableView:ta moveRowAtIndexPath:row(1) toIndexPath:row(0)];
    NSIndexPath *first = [NSIndexPath indexPathForRow:0 inSection:0];
    HARNESS_CHECK(![a nativeMoves] && !source.writes && [displayUID(tb,first) isEqual:@"a"]);
    [va viewDidLayoutSubviews]; HARNESS_CHECK([(id<UITableViewDataSource>)dataSource tableView:tb canMoveRowAtIndexPath:first]);
    NSIndexPath *second = [NSIndexPath indexPathForRow:1 inSection:0];
    [vb tableView:tb willBeginReorderingRowAtIndexPath:second]; drain();
    UITableView *other = [[UITableView alloc] initWithFrame:CGRectMake(0,0,320,240)];
    OtherRows *otherRows = [OtherRows new]; otherRows.title = @"before"; other.dataSource = otherRows;
    [other registerClass:UITableViewCell.class forCellReuseIdentifier:@"other"];
    [other reloadData]; [other layoutIfNeeded];
    HARNESS_CHECK([[[other cellForRowAtIndexPath:first] textLabel].text isEqual:@"before"]);
    otherRows.title = @"after"; [other reconfigureRowsAtIndexPaths:@[first]];
    HARNESS_CHECK([[[other cellForRowAtIndexPath:first] textLabel].text isEqual:@"after"]);
    [vb tableView:tb targetIndexPathForMoveFromRowAtIndexPath:second toProposedIndexPath:first];
    [dataSource tableView:tb moveRowAtIndexPath:second toIndexPath:first];
    HARNESS_CHECK(([rows() isEqual:@[@"b",@"a",@"c"]]));
    puts("PASS H2: new sheet accepts only its own output, late A cannot alter B");
}
static void hiddenPhysical(void) {
    enter(); sWrapper = source;
    SPTPlayerTrack *target = source.state.future[1];
    HARNESS_CHECK(beginIntent(target,YES,NO,nil));
    SPTPlayerTrack *prepared = [source.requested copy]; [prepared setValue:@"qprepared" forKey:@"UID"];
    reportCurrent(source.state.track,[@[prepared] arrayByAddingObjectsFromArray:source.state.future]);
    queue.nextTracks = @[song(@"q1",@"spotify:track:one"),prepared,song(@"q2",@"spotify:track:two")];
    HARNESS_CHECK(([rows() isEqual:@[@"q1",@"q2",@"a",@"b",@"c"]]));
    UITableView *table = [UITableView new]; attach(table);
    id vc = [_TtC14Queue_ViewImpl19QueueViewController new]; UIView *page = [UIView new];
    [vc setView:page]; [page addSubview:table];
    UIControl *close = [UIControl new], *action = [UIControl new];
    close.accessibilityIdentifier = @"queue-close-edit-button"; action.accessibilityIdentifier = @"queue-edit-toolbar-move-up";
    [page addSubview:close]; [page addSubview:action]; [vc viewDidAppear:NO];
    [vc tableView:table didSelectRowAtIndexPath:row(1)];
    DJQueueSnapshot *latest = [queue copy]; latest.revision = @"r2";
    latest.nextTracks = [queue.nextTracks arrayByAddingObject:song(@"tail",@"spotify:track:later")];
    source.physicalQueue = latest;
    [action sendAction:@selector(noop:) to:vc forEvent:nil];
    DJQueueSnapshot *written = source.physicalQueue;
    HARNESS_CHECK(source.writes == 1 && [written.revision isEqual:@"r2"] &&
        ([written.nextTracks isEqual:@[latest.nextTracks[2],latest.nextTracks[0],prepared,latest.nextTracks[3]]]));
    [vc tableView:table didSelectRowAtIndexPath:row(1)];
    latest.nextTracks = @[prepared,latest.nextTracks[3],latest.nextTracks[2]]; source.physicalQueue = latest;
    [action sendAction:@selector(noop:) to:vc forEvent:nil]; HARNESS_CHECK(source.writes == 1);
}
static void cardGesture(void) {
    enter();
    SPTPlayerTrack *voice = song(@"a",@"spotify:media:upnext");
    reportCurrent(source.state.track,[@[voice] arrayByAddingObjectsFromArray:source.state.future]);
    HARNESS_CHECK(([rows() isEqual:@[@"a-card",@"a",@"b",@"c"]]));
    DJTable *table = [DJTable new]; attach(table);
    id vc = [_TtC14Queue_ViewImpl19QueueViewController new]; [vc setView:table]; [vc viewDidAppear:NO];
    [vc tableView:table willBeginReorderingRowAtIndexPath:row(3)];
    HARNESS_CHECK([[vc tableView:table targetIndexPathForMoveFromRowAtIndexPath:row(3) toProposedIndexPath:row(1)] isEqual:row(3)]);
    [dataSource tableView:table moveRowAtIndexPath:row(3) toIndexPath:row(1)]; drain();
    HARNESS_CHECK(([rows() isEqual:@[@"a-card",@"a",@"b",@"c"]]));
    [SGDJFixture show:@[@"b",@"a-card",@"a",@"c"] on:dataSource];
    DJPan *pan = [DJPan new]; [table addGestureRecognizer:pan]; sWrapper = source;
    pan.right = YES; pan.phase = UIGestureRecognizerStateBegan; [vc onSwipePanGestureWithGesture:pan];
    pan.phase = UIGestureRecognizerStateEnded; [vc onSwipePanGestureWithGesture:pan];
    [vc tableView:table didSelectRowAtIndexPath:row(1)];
    HARNESS_CHECK(!source.adds && !source.writes && !dataSource.nativeMoves && source.jumps == 1 && source.jumpTarget == voice);
}
static void siblingReaders(void) {
    enter();
    DJSource *sibling = siblingHandle(), *foreign = [DJSource new];
    DJReader *related = [DJReader new], *isolated = [DJReader new];
    NSArray *projected = @[@"a",@"b",@"c"];
    for (NSUInteger i=0;i<3;i++) {
        foreign.subscription = i == 0 ? nil : i == 1 ? [NSObject new] : source.subscription;
        foreign.logicalPlaybackIdentifier = i == 2 ? @"different" : nil;
        [isolated player:foreign queueDidChange:queue];
        [related player:sibling queueDidChange:queue];
        HARNESS_CHECK([isolated.rows isEqual:@[]] && isolated.receivedPlayer == foreign &&
            related.receivedPlayer == sibling && [[related.rows valueForKey:@"UID"] isEqual:projected] &&
            reader.receivedPlayer == source && [[reader.rows valueForKey:@"UID"] isEqual:projected]);
    }
    source.logicalPlaybackIdentifier = [@"play" mutableCopy];
    sibling.logicalPlaybackIdentifier = [source.logicalPlaybackIdentifier copy];
    DJReader *forwarded = [DJReader new];
    reader.onEnvelope = ^(DJQueueSnapshot *envelope){ [forwarded player:sibling queueDidChange:[envelope copy]]; };
    (void)rows();
    HARNESS_CHECK(forwarded.receivedPlayer == sibling && [[forwarded.rows valueForKey:@"UID"] isEqual:projected]);
    SGDJPlayableSnapshot *old = SGDJQueuePlayableSnapshot();
    sibling.state = [source.state copy]; [platform player:sibling stateDidChange:sibling.state];
    HARNESS_CHECK(old && !SGDJQueueSelectOccurrence(old,0) && !source.jumps && !sibling.jumps);
}
static void pendingPublisherSwitch(void) {
    send(snapshot(SGDJContextURI));
    queue.track = source.state.track; queue.revision = @"same";
    queue.nextTracks = @[song(@"qold",@"spotify:track:old")];
    onWorker(^{ [reader player:source queueDidChange:queue]; });
    DJSource *publisher = siblingHandle();
    publisher.state = [source.state copy]; publisher.state.queueRevision = queue.revision;
    DJQueueSnapshot *fresh = [queue copy]; fresh.nextTracks = @[song(@"qnew",@"spotify:track:new")];
    publisher.physicalQueue = fresh;
    [platform player:publisher stateDidChange:publisher.state];
    HARNESS_CHECK(!reader.rows);
    drain();
    HARNESS_CHECK(([[reader.rows valueForKey:@"UID"] isEqual:@[@"qnew",@"a",@"b",@"c"]]) &&
        reader.receivedPlayer == source && publisher.reads == 1 && !source.reads);
}
static void identityPublisherSwitch(void) {
    send(snapshot(SGDJContextURI));
    DJPublishingHandle *publisher = [DJPublishingHandle new];
    source.subscription = [NSObject new]; publisher.subscription = source.subscription;
    publisher.state = [source.state copy];
    SPTPlayerTrack *next = song(@"new",@"spotify:track:new"); [publisher.state setValue:@[next] forKey:@"future"];
    __weak DJPublishingHandle *weak = publisher;
    publisher.onIdentity = ^{ DJPublishingHandle *live = weak; [platform player:live stateDidChange:live.state]; };
    queue.track = publisher.state.track;
    [reader player:publisher queueDidChange:queue];
    HARNESS_CHECK(([[reader.rows valueForKey:@"UID"] isEqual:@[@"new"]]) && reader.receivedPlayer == publisher &&
        SGDJQueueSelectOccurrence(SGDJQueuePlayableSnapshot(),0) && publisher.jumpTarget == next && !source.jumps);
}
static void pendingSelection(BOOL prefix) {
    SPTPlayerTrack *hand = song(@"q1",@"spotify:track:manual");
    if (prefix) {
        SPTPlayerState *state = snapshot(SGDJContextURI);
        [state setValue:[@[hand] arrayByAddingObjectsFromArray:state.future] forKey:@"future"]; send(state);
        queue.track = state.track;
    } else enter();
    SGDJPlayableSnapshot *shown = SGDJQueuePlayableSnapshot();
    HARNESS_CHECK([shown.tracks.firstObject.UID isEqual:prefix ? @"q1" : @"a"]);
    DJSource *sibling = siblingHandle();
    queue.nextTracks = prefix ? @[] : @[hand];
    onWorker(^{ [reader player:sibling queueDidChange:queue]; });
    HARNESS_CHECK(!SGDJQueueSelectOccurrence(shown,0) && !source.jumps && !source.adds);
    drain();
    HARNESS_CHECK([SGDJQueuePlayableSnapshot().tracks.firstObject.UID isEqual:prefix ? @"a" : @"q1"]);
}
static void playableSnapshot(void) {
    HARNESS_CHECK(!SGDJQueuePlayableSnapshot());
    __block NSUInteger changes = 0;
    __block SGDJPlayableSnapshot *shown;
    id observer = [NSNotificationCenter.defaultCenter addObserverForName:SGDJQueueDidChangeNotification object:nil
        queue:nil usingBlock:^(NSNotification *note){
            HARNESS_CHECK(NSThread.isMainThread);
            shown = SGDJQueuePlayableSnapshot(); changes++;
        }];
    SPTPlayerState *state = snapshot(SGDJContextURI);
    SPTPlayerTrack *a = state.future[0], *episode = song(@"ep",@"spotify:episode:episode");
    SPTPlayerTrack *hand = song(@"q1",@"spotify:track:hand"), *voice = song(a.UID,@"spotify:media:intro");
    SPTPlayerTrack *delimiter = song(@"end",@"spotify:delimiter"), *b = state.future[1];
    NSArray *future = @[voice,a,episode,b,delimiter,state.future[2]];
    sNamed = [@{SGURIString(a.URI):@{@"title":@"before"}} mutableCopy];
    [state setValue:[@[hand] arrayByAddingObjectsFromArray:future] forKey:@"future"];
    send(state); drain();
    HARNESS_CHECK(changes == 1 && ([[shown.tracks valueForKey:@"UID"] isEqual:@[@"q1",@"a",@"ep",@"b"]]) &&
        SGDJQueueSelectOccurrence(shown,0) && source.jumpTarget == hand && !SGDJQueueSelectOccurrence(shown,2));
    id vc = [_TtC14Queue_ViewImpl19QueueViewController new]; [vc setView:[UITableView new]];
    [vc viewDidAppear:NO]; [vc viewDidLayoutSubviews]; [vc viewDidDisappear:NO]; drain();
    HARNESS_CHECK(changes == 1 && shown == SGDJQueuePlayableSnapshot() &&
        SGDJQueueSelectOccurrence(shown,0) && source.jumpTarget == hand);
    SGDJPlayableSnapshot *before = shown;
    sNamed[SGURIString(a.URI)] = @{@"title":@"after"};
    HARNESS_CHECK(arrangeByDrag(sQueue,4,3)); refreshReaders(); drain();
    HARNESS_CHECK(changes == 2 && ([[shown.tracks valueForKey:@"UID"] isEqual:@[@"q1",@"a",@"b",@"ep"]]) &&
        [shown.tracks[1].metadata[@"title"] isEqual:@"after"] && [before.tracks[1].metadata[@"title"] isEqual:@"before"] &&
        !SGDJQueueSelectOccurrence(before,0));
    [state setValue:future forKey:@"future"]; send(state); drain();
    HARNESS_CHECK(changes == 3 && SGDJQueueSelectOccurrence(shown,2) && source.jumpTarget == episode &&
        !SGDJQueueSelectOccurrence(shown,shown.tracks.count));
    before = shown;
    SPTPlayerTrack *nextSet = song(@"new",@"spotify:track:new");
    [nextSet setValue:@{@"page_instance_id":@"page2"} forKey:@"metadata"];
    reportCurrent(nextSet,future); drain();
    HARNESS_CHECK(changes == 4 && shown && !SGDJQueueSelectOccurrence(before,0));
    queue.nextTracks = @[hand]; queue.revision = @"r1";
    [reader player:siblingHandle() queueDidChange:queue]; drain();
    HARNESS_CHECK(changes == 5 && ([[shown.tracks valueForKey:@"UID"] isEqual:@[@"q1",@"a",@"ep",@"b"]]) &&
        ([[reader.rows valueForKey:@"UID"] isEqual:@[@"q1",@"a-card",@"a",@"ep",@"b"]]));
    SPTPlayerTrack *unknown = song(@"unknown",@"spotify:track:unknown"); [unknown setValue:@{} forKey:@"metadata"];
    reportCurrent(unknown,future); drain(); HARNESS_CHECK(changes == 6 && !shown);
    reportCurrent(nextSet,future); drain(); HARNESS_CHECK(changes == 7 && shown);
    before = shown;
    SEL report = @selector(playerStateDidReport:);
    Method method = class_getInstanceMethod(SGDJHistory.class,report);
    IMP original = method_getImplementation(method);
    IMP readFirst = imp_implementationWithBlock(^(SGDJHistory *history, SPTPlayerState *published){
        HARNESS_CHECK(!SGDJQueuePlayableSnapshot());
        ((void (*)(id,SEL,id))original)(history,report,published);
    });
    method_setImplementation(method,readFirst);
    send([source.state copy]);
    method_setImplementation(method,original);
    imp_removeBlock(readFirst);
    drain(); HARNESS_CHECK(changes == 8 && shown == before && shown == SGDJQueuePlayableSnapshot());
    send(snapshot(@"spotify:album:ordinary")); drain(); HARNESS_CHECK(changes == 9 && !shown);
    [NSNotificationCenter.defaultCenter removeObserver:observer];
}
static void renderedMetadata(void) {
    enter();
    SPTPlayerTrack *voice = song(@"a",@"spotify:media:intro"), *manual = song(@"qone",@"spotify:track:hand");
    SPTPlayerTrack *a = source.state.future[0], *b = source.state.future[1], *c = source.state.future[2];
    NSDictionary *hidden = @{@"hidden":@"true",@"page_instance_id":@"page1",@"marker":@"keep",
                             @"banned":@"true",@"age_limited":@"true"};
    for (SPTPlayerTrack *t in @[source.state.track,manual,voice,a,b]) [t setValue:hidden forKey:@"metadata"];
    [c setValue:@{@"hidden":@"false",@"banned":@"true",@"age_limited":@"true"} forKey:@"metadata"];
    queue.track = source.state.track;
    queue.nextTracks = @[manual,voice,a,b,c];
    [source.state setValue:@[voice,a,b,c] forKey:@"future"]; send(source.state);
    __block DJQueueSnapshot *shown;
    reader.onEnvelope = ^(DJQueueSnapshot *envelope){ shown = envelope; };
    [reader player:source queueDidChange:queue];
    HARNESS_CHECK(([[shown.nextTracks valueForKey:@"UID"] isEqual:@[@"qone",@"a-card",@"a",@"b",@"c"]]));
    HARNESS_CHECK([shown.track.metadata isEqual:hidden] && [queue.track.metadata isEqual:hidden] &&
        shown.nextTracks.firstObject == manual && [manual.metadata isEqual:hidden]);
    for (NSUInteger i = 1; i <= 3; ++i) {
        SPTPlayerTrack *display = shown.nextTracks[i], *canonical = sQueue[i], *projected = sProjection.future[i], *raw = queue.nextTracks[i];
        NSMutableDictionary *expected = [canonical.metadata mutableCopy]; [expected removeObjectForKey:@"hidden"];
        HARNESS_CHECK([canonical.metadata[@"hidden"] isEqual:@"true"] && [projected.metadata[@"hidden"] isEqual:@"true"] &&
            [raw.metadata isEqual:hidden] && [display.metadata isEqual:expected] &&
            [display.URI isEqual:raw.URI] && [display.provider isEqual:raw.provider]);
    }
    SPTPlayerTrack *control = shown.nextTracks.lastObject;
    HARNESS_CHECK(([control.metadata isEqual:@{@"hidden":@"false",@"banned":@"true",@"age_limited":@"true"}]));
    queue.nextTracks = @[voice,a,b,c]; [reader player:source queueDidChange:queue];
    UITableView *table = [UITableView new]; attach(table);
    id vc = [_TtC14Queue_ViewImpl19QueueViewController new]; [vc setView:table]; [vc viewDidAppear:NO];
    [vc tableView:table didSelectRowAtIndexPath:row(0)];
    HARNESS_CHECK(source.jumps == 1 && source.jumpTarget == voice);
}
static void rejection(void) {
    queue.nextTracks = @[song(@"q1",@"spotify:track:same"),song(@"q2",@"spotify:track:same")]; enter();
    UITableView *table = [UITableView new]; attach(table);
    id vc = [_TtC14Queue_ViewImpl19QueueViewController new]; [vc setView:table]; [vc viewDidAppear:NO];
    [vc tableView:table willBeginReorderingRowAtIndexPath:row(2)];
    [vc tableView:table targetIndexPathForMoveFromRowAtIndexPath:row(2) toProposedIndexPath:row(3)];
    HARNESS_CHECK([[vc tableView:table targetIndexPathForMoveFromRowAtIndexPath:row(2) toProposedIndexPath:row(1)] isEqual:row(2)]);
    [SGDJFixture show:@[@"q1",@"q2",@"b",@"a",@"c"] on:dataSource];
    [dataSource tableView:table moveRowAtIndexPath:row(2) toIndexPath:row(3)]; drain();
    HARNESS_CHECK([displayUID(table,row(2)) isEqual:@"a"] && !source.writes && !dataSource.nativeMoves);
    source.rejectWrite = YES;
    [vc tableView:table willBeginReorderingRowAtIndexPath:row(1)];
    [vc tableView:table targetIndexPathForMoveFromRowAtIndexPath:row(1) toProposedIndexPath:row(0)];
    [SGDJFixture show:@[@"q2",@"q1",@"a",@"b",@"c"] on:dataSource];
    [dataSource tableView:table moveRowAtIndexPath:row(1) toIndexPath:row(0)]; drain();
    [vc tableView:table didSelectRowAtIndexPath:row(1)];
    HARNESS_CHECK(source.writes == 1 && !dataSource.nativeMoves && [[vc tappedUID] isEqual:@"q2"]);
}
static void determinateGestures(void) {
    enter(); DJTable *table = [DJTable new]; attach(table);
    id vc = [_TtC14Queue_ViewImpl19QueueViewController new]; [vc setView:table]; [vc viewDidAppear:NO];
    DJPan *pan = [DJPan new]; [table addGestureRecognizer:pan];
    void (^lift)(void) = ^{
        [vc tableView:table willBeginReorderingRowAtIndexPath:row(2)];
        [vc tableView:table targetIndexPathForMoveFromRowAtIndexPath:row(2) toProposedIndexPath:row(0)];
    };
    lift(); pan.phase = UIGestureRecognizerStateBegan; [vc onSwipePanGestureWithGesture:pan];
    SPTPlayerTrack *current = source.state.track, *unknown = song(@"unknown",@"spotify:track:unknown");
    [unknown setValue:@{} forKey:@"metadata"]; reportCurrent(unknown,source.state.future);
    reportCurrent(current,source.state.future); (void)rows();
    pan.phase = UIGestureRecognizerStateEnded; [vc onSwipePanGestureWithGesture:pan];
    [dataSource tableView:table moveRowAtIndexPath:row(2) toIndexPath:row(0)]; drain();
    HARNESS_CHECK(([rows() isEqual:@[@"a",@"b",@"c"]]) && !source.writes && !dataSource.nativeMoves);
    lift(); pan.phase = UIGestureRecognizerStateBegan; [vc onSwipePanGestureWithGesture:pan];
    SPTPlayerTrack *replacement = song(@"new-set",@"spotify:track:new-set");
    [replacement setValue:@{@"page_instance_id":@"page2"} forKey:@"metadata"];
    reportCurrent(replacement,source.state.future); (void)rows();
    pan.phase = UIGestureRecognizerStateEnded; [vc onSwipePanGestureWithGesture:pan];
    [dataSource tableView:table moveRowAtIndexPath:row(2) toIndexPath:row(0)]; drain();
    HARNESS_CHECK(([rows() isEqual:@[@"a",@"b",@"c"]]) && !source.writes && !dataSource.nativeMoves);
    lift(); [source.state setValue:@1 forKey:@"position"]; send(source.state);
    [dataSource tableView:table moveRowAtIndexPath:row(2) toIndexPath:row(0)];
    HARNESS_CHECK(([rows() isEqual:@[@"c",@"a",@"b"]]));
    pan.phase = UIGestureRecognizerStateBegan; [vc onSwipePanGestureWithGesture:pan];
    [source.state setValue:@2 forKey:@"position"]; send(source.state);
    pan.phase = UIGestureRecognizerStateEnded; [vc onSwipePanGestureWithGesture:pan];
    HARNESS_CHECK(([rows() isEqual:@[@"c",@"b"]]) && !source.writes);
}
static void editChecks(void) {
    ESPGetStateRequest *subscription = [ESPGetStateRequest new];
    subscription.nextTracksCap = [ESPOptionalInt64 new]; subscription.prevTracksCap = [ESPOptionalInt64 new];
    ESPContextPlayerClientImpl *client = [ESPContextPlayerClientImpl new];
    for (BOOL explicit = NO; ; explicit = YES) {
        subscription.contextURI = explicit ? @"spotify:album:ordinary" : nil;
        subscription.nextTracksCap.value = 3; subscription.prevTracksCap.value = 2;
        __block BOOL responded = NO;
        id token = [client getState:subscription onResponse:^(ESPGetStateRequest *sent) {
            responded = YES;
            HARNESS_CHECK(sent.nextTracksCap.value == (explicit ? 3 : 16) && sent.prevTracksCap.value == (explicit ? 2 : 16));
        }];
        HARNESS_CHECK(responded && token && token == client.token);
        if (explicit) break;
    }
    enter();
    UITableView *table = [DJTable new];
    id delegate = [_TtC14Queue_ViewImpl19QueueViewController new];
    [delegate setView:table];
    attach(table); id<DJFixtureSource> data = dataSource; [delegate viewDidAppear:NO];
    NSIndexPath *from = [NSIndexPath indexPathForRow:1 inSection:0], *to = [NSIndexPath indexPathForRow:0 inSection:0];
    [delegate tableView:table willBeginReorderingRowAtIndexPath:from];
    send(snapshot(@"spotify:album:other")); enter();
    [data tableView:table moveRowAtIndexPath:from toIndexPath:to];
    HARNESS_CHECK(!data.nativeMoves && ([rows() isEqual:@[@"a",@"b",@"c"]]));
    DJQueueSnapshot *late = [queue copy]; late.track = song(@"other",@"spotify:track:wrong");
    [reader player:source queueDidChange:late];
    [delegate tableView:table willBeginReorderingRowAtIndexPath:from];
    [data tableView:table moveRowAtIndexPath:from toIndexPath:to];
    HARNESS_CHECK(!data.nativeMoves && ([rows() isEqual:@[@"a",@"b",@"c"]]));
    [delegate tableView:table willBeginReorderingRowAtIndexPath:from];
    [delegate tableView:table targetIndexPathForMoveFromRowAtIndexPath:from toProposedIndexPath:to];
    [data tableView:table moveRowAtIndexPath:from toIndexPath:to];
    HARNESS_CHECK(([rows() isEqual:@[@"b",@"a",@"c"]]));
    DJPan *pan = [DJPan new]; [table addGestureRecognizer:pan];
    pan.phase = UIGestureRecognizerStateBegan; [delegate onSwipePanGestureWithGesture:pan];
    [SGDJFixture show:@[@"a",@"b",@"c"] on:dataSource];
    pan.phase = UIGestureRecognizerStateEnded; [delegate onSwipePanGestureWithGesture:pan];
    HARNESS_CHECK(([rows() isEqual:@[@"b",@"a",@"c"]]) && !source.writes && !data.nativeMoves && ![delegate nativeSwipes]);
    pan.phase = UIGestureRecognizerStateBegan; [delegate onSwipePanGestureWithGesture:pan];
    pan.phase = UIGestureRecognizerStateEnded; [delegate onSwipePanGestureWithGesture:pan];
    NSArray *edited = @[@"b",@"c"];
    HARNESS_CHECK([rows() isEqual:edited]);
    SGRetellPlayerState();
    HARNESS_CHECK(([[platform.shown.future valueForKey:@"UID"] isEqual:@[@"b",@"c"]]));
    SGDJQueueNextSetTapped();
    HARNESS_CHECK(source.jumps == 0 && source.prompts == 0);
    remotePlayback = YES;
    SGDJQueueNextSetTapped();
    HARNESS_CHECK(source.prompts == 0 && source.jumps == 1);
    cancelDJTransition();
    requestMode = YES;
    SGDJQueueNextSetTapped(); SGDJQueueNextSetTapped();
    HARNESS_CHECK(source.prompts == 1 && source.jumps == 1);
    SGDJPickWait *old = sPickWait;
    [old.timer fire];
    HARNESS_CHECK([rows() isEqual:edited]);
    SGDJQueueNextSetTapped();
    DJSource *foreign = [DJSource new];
    HARNESS_CHECK([[foreign pause:nil] isEqual:@"original pause"]);
    HARNESS_CHECK([[foreign skipToNextTrackWithOptions:nil track:nil loggingParams:nil] isEqual:@"original next"]);
    SGDJQueueNextSetTapped(); HARNESS_CHECK(source.prompts == 2 && !foreign.jumps);
    SPTPlayerTrack *firstLanding = song(@"setA",@"spotify:track:setA");
    [firstLanding setValue:@{@"page_instance_id":@"A"} forKey:@"metadata"];
    [source.state setValue:firstLanding forKey:@"track"]; queue.track = firstLanding;
    send(source.state);
    HARNESS_CHECK(source.prompts == 2 && ([rows() isEqual:@[@"a",@"b",@"c"]]));
    [source.state setValue:@YES forKey:@"isPaused"];
    send(source.state);
    HARNESS_CHECK(([rows() isEqual:@[@"a",@"b",@"c"]]));
    [source.state setValue:@NO forKey:@"isPaused"];
    SPTPlayerTrack *lateB = song(@"setB",@"spotify:track:setB");
    [lateB setValue:@{@"page_instance_id":@"B"} forKey:@"metadata"];
    [source.state setValue:lateB forKey:@"track"]; queue.track = lateB;
    [source.state setValue:@[song(@"fresh",@"spotify:track:fresh")] forKey:@"future"];
    send(source.state);
    HARNESS_CHECK(([rows() isEqual:@[@"fresh"]]));
    send(snapshot(@"spotify:album:other"));
    enter();
    HARNESS_CHECK(([rows() isEqual:@[@"a",@"b",@"c"]]));
    [delegate tableView:table willBeginReorderingRowAtIndexPath:from];
    [delegate tableView:table targetIndexPathForMoveFromRowAtIndexPath:from toProposedIndexPath:to];
    [data tableView:table moveRowAtIndexPath:from toIndexPath:to];
    SPTPlayerTrack *previous = song(@"previous",@"spotify:track:previous");
    [previous setValue:@{@"page_instance_id":@"older"} forKey:@"metadata"];
    [source.state setValue:@[previous] forKey:@"reverse"];
    send(source.state);
    __block NSError *notReady;
    NSUInteger held = SGDJQueueBeginPick();
    SGDJPickRequest(source, ^(NSError *error) { notReady = error; });
    HARNESS_CHECK(notReady != nil);
    SGDJQueueFinishPick(held);
    SGDJQueueNextSetTapped();
    [source.state setValue:previous forKey:@"track"]; queue.track = previous; send(source.state);
    HARNESS_CHECK(([rows() isEqual:@[@"b",@"a",@"c"]]));
    SPTPlayerTrack *landed = song(@"z",@"spotify:track:new");
    [landed setValue:@{@"page_instance_id":@"page2"} forKey:@"metadata"];
    [source.state setValue:landed forKey:@"track"];
    queue.track = landed;
    send(source.state);
    HARNESS_CHECK(([rows() isEqual:@[@"a",@"b",@"c"]]));
    for (int look=0;look<2;look++) {
        redesigned = look != 0;
        _TtC14Queue_ViewImpl19QueueViewController *controller = [_TtC14Queue_ViewImpl19QueueViewController new];
        UIView *page = [[UIView alloc] initWithFrame:CGRectMake(0,0,420,150)];
        controller.view = page;
        UIView *edit = [[UIView alloc] initWithFrame:CGRectMake(360,45,52,32)];
        edit.accessibilityIdentifier = @"queue-edit-button";
        [page addSubview:edit];
        [controller viewDidAppear:NO]; [controller viewDidLayoutSubviews];
        UIButton *button = (id)page.subviews.lastObject;
        NSDirectionalEdgeInsets insets = button.configuration.background.backgroundInsets;
        CGFloat capsule = button.bounds.size.height - insets.top - insets.bottom;
        HARNESS_CHECK(capsule == edit.bounds.size.height && button.bounds.size.height == 44 && button.configuration.background.cornerRadius == capsule/2);
        CGPoint p = button.center;
        HARNESS_CHECK(button.alpha == 1 && button.userInteractionEnabled && [page hitTest:p withEvent:nil] == button);
        send(snapshot(@"spotify:album:outside"));
        HARNESS_CHECK(!button.alpha && !button.userInteractionEnabled && [page hitTest:p withEvent:nil] != button);
        page.bounds = CGRectMake(0,0,120,60);
        enter();
        [controller viewDidLayoutSubviews];
        HARNESS_CHECK(!button.alpha && !button.userInteractionEnabled);
        page.bounds = CGRectMake(0,0,420,150);
        [controller viewDidLayoutSubviews];
        HARNESS_CHECK(button.userInteractionEnabled && [page hitTest:p withEvent:nil] == button);
        NSUInteger before = source.prompts;
        [button sendActionsForControlEvents:UIControlEventTouchUpInside];
        HARNESS_CHECK(source.prompts == before+1);
        SGDJPickCancel();
    }
}

static void lockedPickChecks(void) {
    djApp = [DJHarnessApp new];
    for (int look = 0; look < 2; look++) {
        redesigned = look != 0;
        requestMode = YES;
        djApp.applicationState = UIApplicationStateActive;
        enter();
        _TtC14Queue_ViewImpl19QueueViewController *controller = [_TtC14Queue_ViewImpl19QueueViewController new];
        UIView *page = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 420, 150)];
        controller.view = page;
        UIView *edit = [[UIView alloc] initWithFrame:CGRectMake(360, 45, 52, 32)];
        edit.accessibilityIdentifier = @"queue-edit-button";
        [page addSubview:edit];
        [controller viewDidAppear:NO];
        [controller viewDidLayoutSubviews];
        UIButton *button = (id)page.subviews.lastObject;
        HARNESS_CHECK(button.enabled && button.alpha == 1 && !sButtonNeedsDraw);

        NSUInteger before = source.prompts;
        [button sendActionsForControlEvents:UIControlEventTouchUpInside];
        HARNESS_CHECK(source.prompts == before + 1 && sPickingSegment && sPickWait != nil);
        HARNESS_CHECK(!button.enabled && button.alpha == 0.5 && !sButtonNeedsDraw);

        // Lock while the queue page stays attached; completion finishes playback state without redrawing UI.
        djApp.applicationState = UIApplicationStateBackground;
        if (look == 0) {
            SPTPlayerTrack *landed = song(@"lockedSet", @"spotify:track:lockedSet");
            [landed setValue:@{@"page_instance_id": @"locked-page"} forKey:@"metadata"];
            [source.state setValue:landed forKey:@"track"];
            queue.track = landed;
            send(source.state);
        } else {
            [sPickWait.timer fire];
        }
        HARNESS_CHECK(!sPickingSegment && sPickWait == nil);
        HARNESS_CHECK(!button.enabled && button.alpha == 0.5 && sButtonNeedsDraw);

        // Becoming active performs the deferred button redraw.
        djApp.applicationState = UIApplicationStateActive;
        [NSNotificationCenter.defaultCenter postNotificationName:UIApplicationDidBecomeActiveNotification object:nil];
        HARNESS_CHECK(button.enabled && button.alpha == 1 && !sButtonNeedsDraw);

        // Leaving DJ while locked also defers hiding the button until active.
        djApp.applicationState = UIApplicationStateBackground;
        send(snapshot(@"spotify:album:outside"));
        HARNESS_CHECK(!sDJActive && button.alpha == 1 && button.userInteractionEnabled && sButtonNeedsDraw);
        djApp.applicationState = UIApplicationStateActive;
        [NSNotificationCenter.defaultCenter postNotificationName:UIApplicationDidBecomeActiveNotification object:nil];
        HARNESS_CHECK(!button.alpha && !button.userInteractionEnabled && !sButtonNeedsDraw);
        [controller viewDidDisappear:NO];
    }
    djApp = nil;
}

typedef void (^Reply)(NSData *,NSURLResponse *,NSError *);
@interface InertTask : NSObject
@end
@implementation InertTask
- (void)resume {}
@end
static void artworkChecks(void) {
    NSMutableArray *replies = [NSMutableArray array];
    Method task = class_getInstanceMethod(NSURLSession.sharedSession.class,@selector(dataTaskWithURL:completionHandler:));
    IMP orig = method_setImplementation(task,imp_implementationWithBlock(^id(id session, NSURL *url, Reply reply) {
        [replies addObject:[reply copy]]; return [InertTask new];
    }));
    NSMutableArray *artists = [NSMutableArray array];
    Method artistTask = class_getInstanceMethod(NSURLSession.sharedSession.class,@selector(dataTaskWithRequest:completionHandler:));
    IMP originalArtist = method_setImplementation(artistTask,imp_implementationWithBlock(^id(id session, NSURLRequest *request, Reply reply) {
        [artists addObject:[reply copy]]; return [InertTask new];
    }));
    UIView *row = [UIView new], *art = [UIView new]; [row addSubview:art];
    art.accessibilityIdentifier = @"Encore.ImageView";
    row.accessibilityLabel = @"Intro";
    enter();
    loadCardAvatar(@"https://fixture.invalid/old");
    SPTPlayerTrack *untitled = song(@"cover",@"spotify:track:cover");
    askName(SGURIString(untitled.URI));
    send(snapshot(@"spotify:album:other")); enter();
    sCardTitle = @"Intro";
    loadCardAvatar(@"https://fixture.invalid/new");
    askName(SGURIString(untitled.URI));
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(2,2)];
    NSData *png = [renderer PNGDataWithActions:^(UIGraphicsImageRendererContext *context) { [context fillRect:CGRectMake(0,0,2,2)]; }];
    ((Reply)replies[0])(png,nil,nil); drain(); drawAvatarInRow(row);
    HARNESS_CHECK(!art.subviews.count);
    ((Reply)replies[1])([@"{\"title\":\"stale\"}" dataUsingEncoding:NSUTF8StringEncoding],nil,nil);
    ((Reply)artists[0])([@"<title>Song by Stale | Spotify</title>" dataUsingEncoding:NSUTF8StringEncoding],nil,nil);
    drain();
    SPTPlayerTrack *display = withoutCard(untitled);
    HARNESS_CHECK(!display.metadata[@"title"] && !display.metadata[@"artist_name"]);
    ((Reply)replies[2])(png,nil,nil);
    ((Reply)replies[3])([@"{\"title\":\"Fresh\"}" dataUsingEncoding:NSUTF8StringEncoding],nil,nil);
    ((Reply)artists[1])([@"<title>Song by Current | Spotify</title>" dataUsingEncoding:NSUTF8StringEncoding],nil,nil);
    drain(); drawAvatarInRow(row);
    display = withoutCard(untitled);
    HARNESS_CHECK([display.metadata[@"title"] isEqual:@"Fresh"] && [display.metadata[@"artist_name"] isEqual:@"Current"]);
    HARNESS_CHECK([(UIImageView *)art.subviews.firstObject image]);
    method_setImplementation(task,orig);
    method_setImplementation(artistTask,originalArtist);
    UIView *card = [UIView new]; card.accessibilityIdentifier = @"Components.UI.HomeCard";
    card.accessibilityLabel = @"DJ, Playlist, Spotify";
    UIImageView *native = [[UIImageView alloc] initWithImage:[UIImage imageWithData:png]];
    BOOL retry = NO;
    HARNESS_CHECK(!SGDJArtworkIsConfirmedCard(card) && !SGDJArtworkNeedsPlaceholder(card,native,1,&retry) && !retry);
    native.image = nil;
    HARNESS_CHECK(!SGDJArtworkNeedsPlaceholder(card,native,2,&retry) && retry);
    HARNESS_CHECK(SGDJArtworkNeedsPlaceholder(card,native,3,&retry));
    native.image = [UIImage imageWithData:png];
    HARNESS_CHECK(!SGDJArtworkNeedsPlaceholder(card,native,4,&retry));
    native.image = nil; card.accessibilityLabel = @"DJ, Playlist, Listener";
    HARNESS_CHECK(!SGDJArtworkNeedsPlaceholder(card,native,6,&retry) && !retry);
}
static void catchUp(NSString *name) {
    BOOL byTrack = [name hasSuffix:@"track"], reject = [name hasSuffix:@"reject"];
    SPTPlayerState *state = snapshot(SGDJContextURI);
    state.queueRevision = @"revision-before"; send(state);
    queue.track = byTrack ? song(@"another-occurrence",SGURIString(state.track.URI)) : state.track;
    queue.revision = byTrack ? state.queueRevision : @"revision-after";
    [reader player:source queueDidChange:queue];
    HARNESS_CHECK(reader.rows && !reader.rows.count && source.reads == 1);
    SPTPlayerState *matching = [state copy]; matching.queueRevision = queue.revision;
    [matching setValue:queue.track forKey:@"track"];
    source.physicalQueue = [queue copy];
    if (reject) [(DJQueueSnapshot *)source.physicalQueue setRevision:@"not-the-accepted-revision"];
    DJPlayedProbe *probe = [DJPlayedProbe new]; sPlayedBefore = probe;
    SPTPlayerState *equivalent = [matching copy];
    equivalent.queueRevision = [matching.queueRevision mutableCopy];
    __block NSUInteger deliveries = 0;
    reader.onRows = ^{
        HARNESS_CHECK(++deliveries == 1);
        send(equivalent);
    };
    __block void (^reply)(id);
    BOOL deferred = [name hasSuffix:@"deferred"];
    if (deferred) source.fetch = ^(void (^completion)(id)){ reply = completion; };
    send(matching);
    if (deferred) { HARNESS_CHECK(reply && !deliveries); reply(source.physicalQueue); }
    send(equivalent);
    HARNESS_CHECK(source.reads == 2 && deliveries == !reject);
    if (reject) HARNESS_CHECK(!reader.rows.count);
    else HARNESS_CHECK(([[reader.rows valueForKey:@"UID"] isEqual:@[@"a",@"b",@"c"]]));
    if (!byTrack) HARNESS_CHECK(!probe.snapshots);
}
static void staleDelivery(NSString *name) {
    BOOL ordinary = [name hasSuffix:@"ordinary"], reject = [name hasSuffix:@"reject"];
    BOOL reenter = [name hasSuffix:@"reentrant"], overtake = [name hasSuffix:@"overtake"];
    SPTPlayerState *state = snapshot(ordinary ? @"spotify:album:ordinary" : SGDJContextURI);
    state.queueRevision = @"accepted"; send(state);
    UITableView *table = [UITableView new]; attach(table);
    id vc = [_TtC14Queue_ViewImpl19QueueViewController new]; [vc setView:table]; [vc viewDidAppear:NO];
    HARNESS_CHECK(!source.reads && !reader.rows);
    queue.track = state.track; queue.revision = @"older"; queue.nextTracks = @[song(@"qold",@"spotify:track:old")];
    DJQueueSnapshot *fresh = [queue copy]; fresh.revision = state.queueRevision;
    fresh.nextTracks = @[song(@"qfresh",@"spotify:track:fresh")];
    DJQueueSnapshot *newer = [fresh copy]; newer.nextTracks = @[song(@"qnew",@"spotify:track:new")];
    __block NSUInteger deliveries = 0;
    reader.onRows = ^{
        if (++deliveries == 1) {
            HARNESS_CHECK(!source.reads && ([[reader.rows valueForKey:@"UID"] isEqual:@[@"qold"]]));
            if (reenter) [reader player:source queueDidChange:newer];
        }
    };
    __block void (^held)(id);
    source.fetch = ^(void (^reply)(id)){
        HARNESS_CHECK(source.reads == 1 && deliveries == 1);
        held = reply;
    };
    [reader player:source queueDidChange:queue];
    if (ordinary) { HARNESS_CHECK(deliveries == 1 && !source.reads); return; }
    if (reenter) {
        HARNESS_CHECK(!source.reads && deliveries == 2 && ([[reader.rows valueForKey:@"UID"] isEqual:@[@"qnew",@"a",@"b",@"c"]]));
        return;
    }
    HARNESS_CHECK(source.reads == 1 && held);
    if (overtake) [reader player:source queueDidChange:newer];
    held(reject ? queue : fresh);
    if (reject) {
        for (NSUInteger i = 1; i <= 2; ++i) {
            [reader player:source queueDidChange:queue];
            [state setValue:@(i) forKey:@"position"]; send(state);
        }
        HARNESS_CHECK(deliveries == 3 && source.reads == 1 && ([[reader.rows valueForKey:@"UID"] isEqual:@[@"qold"]]));
        source.fetch = nil; source.physicalQueue = fresh; fresh.revision = @"later"; state.queueRevision = fresh.revision;
        send(state);
        HARNESS_CHECK(deliveries == 4 && source.reads == 2 && ([[reader.rows valueForKey:@"UID"] isEqual:@[@"qfresh",@"a",@"b",@"c"]]));
    } else {
        NSArray *expected = @[overtake ? @"qnew" : @"qfresh",@"a",@"b",@"c"];
        HARNESS_CHECK(deliveries == 2 && source.reads == 1 && [[reader.rows valueForKey:@"UID"] isEqual:expected]);
    }
}
static void staleReaders(NSString *name) {
    BOOL bothWorkers = [name hasSuffix:@"both-workers"], pending = [name hasSuffix:@"pending-worker"];
    BOOL accepted = [name hasSuffix:@"accepted"], during = [name hasSuffix:@"during-fanout"];
    SPTPlayerState *dj = snapshot(SGDJContextURI); dj.queueRevision = @"live"; send(dj);
    queue.track = dj.track; queue.revision = @"stale"; queue.nextTracks = @[song(@"qold",@"spotify:track:old")];
    DJQueueSnapshot *fresh = [queue copy]; fresh.revision = dj.queueRevision; fresh.nextTracks = @[];
    DJReader *other = [DJReader new];
    __block void (^reply)(id);
    source.fetch = ^(void (^completion)(id)){ HARNESS_CHECK(!reply); reply = completion; };
    if (bothWorkers) {
        onWorker(^{
            [reader player:source queueDidChange:queue];
            [other player:source queueDidChange:queue];
        });
        drain();
        HARNESS_CHECK(!reader.rows && ([[other.rows valueForKey:@"UID"] isEqual:@[@"qold"]]));
    } else {
        [reader player:source queueDidChange:queue];
        HARNESS_CHECK(reply && ([[reader.rows valueForKey:@"UID"] isEqual:@[@"qold"]]));
        if (accepted) {
            [reader player:source queueDidChange:fresh];
            HARNESS_CHECK(([[reader.rows valueForKey:@"UID"] isEqual:@[@"a",@"b",@"c"]]));
        }
        dispatch_block_t second = ^{ [other player:source queueDidChange:queue]; };
        if (during) reader.onRows = ^{ reader.onRows = nil; onWorker(second); };
        else if (pending) onWorker(second); else second();
    }
    HARNESS_CHECK(reply && source.reads == 1);
    if (accepted) fresh.nextTracks = @[song(@"qobsolete",@"spotify:track:obsolete")];
    reply(fresh);
    if (pending || during) drain();
    NSArray *projected = @[@"a",@"b",@"c"];
    HARNESS_CHECK([[reader.rows valueForKey:@"UID"] isEqual:projected]);
    HARNESS_CHECK([[other.rows valueForKey:@"UID"] isEqual:projected] && source.reads == 1);
}
static void admittedWinner(BOOL bothValid) {
    SPTPlayerState *dj = snapshot(SGDJContextURI); dj.queueRevision = @"live"; send(dj);
    queue.track = dj.track; queue.revision = @"stale"; queue.nextTracks = @[song(@"qstale",@"spotify:track:stale")];
    DJReader *other = [DJReader new];
    NSMutableArray *first = [NSMutableArray array], *second = [NSMutableArray array];
    reader.onRows = ^{ [first addObject:[reader.rows valueForKey:@"UID"]]; };
    other.onEnvelope = ^(DJQueueSnapshot *e){ [second addObject:[e.nextTracks valueForKey:@"UID"]]; };
    __block void (^reply)(id);
    source.fetch = ^(void (^cb)(id)){ HARNESS_CHECK(!reply); reply = cb; };
    [reader player:source queueDidChange:queue]; HARNESS_CHECK(reply);
    DJQueueSnapshot *newer = [queue copy]; newer.revision = @"live"; newer.nextTracks = @[song(@"qNew",@"spotify:track:new")];
    DJQueueSnapshot *obsolete = [newer copy]; obsolete.nextTracks = @[song(@"qObsolete",@"spotify:track:old")];
    onWorker(^{ [other player:source queueDidChange:bothValid ? obsolete : newer]; });
    [other player:source queueDidChange:bothValid ? newer : queue];
    NSArray *projected = @[@"qNew",@"a",@"b",@"c"];
    HARNESS_CHECK([[other.rows valueForKey:@"UID"] isEqual:projected]);
    reply(obsolete); drain();
    HARNESS_CHECK(([first isEqual:@[@[@"qstale"],projected]]) && [second isEqual:@[projected]] && source.reads == 1);
}
static void staleSurvivor(BOOL rebind) {
    SPTPlayerState *dj = snapshot(SGDJContextURI); dj.queueRevision = @"live"; send(dj);
    queue.track = dj.track; queue.revision = @"stale"; queue.nextTracks = @[song(@"qold",@"spotify:track:old")];
    DJQueueSnapshot *fresh = [queue copy]; fresh.revision = @"live"; fresh.nextTracks = @[];
    source.fetch = ^(void (^reply)(id)){
        HARNESS_CHECK(([[reader.rows valueForKey:@"UID"] isEqual:@[@"qold"]]) && source.reads == 1);
        reply(fresh);
    };
    DJReader *rebound = rebind ? [DJReader new] : nil;
    DJSource *foreign = [DJSource new];
    __block __weak DJReader *last;
    onWorker(^{ @autoreleasepool {
        DJReader *other = rebound ?: [DJReader new]; last = other;
        [reader player:source queueDidChange:queue]; [other player:source queueDidChange:queue];
        if (rebind) [other player:foreign queueDidChange:queue];
    } });
    HARNESS_CHECK(rebind || !last);
    drain();
    HARNESS_CHECK(([[reader.rows valueForKey:@"UID"] isEqual:@[@"a",@"b",@"c"]]) && source.reads == 1);
    if (rebind) HARNESS_CHECK(([[rebound.rows valueForKey:@"UID"] isEqual:@[@"qold"]]));
}
static void returnBinding(void) {
    enter();
    NSArray *projection = @[@"a",@"b",@"c"];
    HARNESS_CHECK([[reader.rows valueForKey:@"UID"] isEqual:projection]);
    DJSource *foreign = [DJSource new]; DJQueueSnapshot *ordinary = [queue copy];
    ordinary.nextTracks = @[song(@"qforeign",@"spotify:track:foreign")]; ordinary.track = ordinary.nextTracks.firstObject;
    [reader player:foreign queueDidChange:ordinary];
    HARNESS_CHECK(([[reader.rows valueForKey:@"UID"] isEqual:@[@"qforeign"]]));
    [reader player:source queueDidChange:ordinary];
    HARNESS_CHECK([[reader.rows valueForKey:@"UID"] isEqual:projection] && !source.reads && !foreign.reads);
}
static void foreignDuringDrain(void) {
    SPTPlayerState *dj = snapshot(SGDJContextURI); send(dj);
    queue.track = dj.track; queue.nextTracks = @[song(@"qforeign",@"spotify:track:foreign")];
    onWorker(^{ [reader player:source queueDidChange:queue]; });
    DJSource *replacement = [DJSource new]; replacement.state = snapshot(SGDJContextURI);
    [platform player:replacement stateDidChange:replacement.state];
    drain();
    HARNESS_CHECK(([[reader.rows valueForKey:@"UID"] isEqual:@[@"qforeign"]]) && !source.reads && !replacement.reads);
}
static void passBeforeActivation(NSString *scenario) {
    BOOL stale = [scenario hasSuffix:@"stale"], sameReader = stale || [scenario hasSuffix:@"same-reader"];
    ordinaryDelivery(@[song(@"qold",@"spotify:track:old")]);
    dispatch_semaphore_t entered = dispatch_semaphore_create(0), resume = dispatch_semaphore_create(0), done = dispatch_semaphore_create(0);
    reader.deferBuild = ^(dispatch_block_t build){
        if (!NSThread.isMainThread) {
            dispatch_semaphore_signal(entered);
            HARNESS_CHECK(!dispatch_semaphore_wait(resume,dispatch_time(DISPATCH_TIME_NOW,2*NSEC_PER_SEC)));
        }
        build();
    };
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        [reader player:source queueDidChange:queue]; dispatch_semaphore_signal(done);
    });
    HARNESS_CHECK(!dispatch_semaphore_wait(entered,dispatch_time(DISPATCH_TIME_NOW,2*NSEC_PER_SEC)));
    SPTPlayerState *dj = snapshot(SGDJContextURI); send(dj);
    DJQueueSnapshot *fresh = [queue copy]; fresh.track = dj.track; fresh.nextTracks = @[]; source.physicalQueue = fresh;
    NSArray *projected = @[@"a",@"b",@"c"];
    __block void (^held)(id);
    if (stale) {
        source.fetch = ^(void (^reply)(id)){ held = reply; };
        DJQueueSnapshot *wrong = [fresh copy]; wrong.track = song(@"wrong",@"spotify:track:other");
        [reader player:source queueDidChange:wrong];
        HARNESS_CHECK(held && source.reads == 1);
    } else if (sameReader) {
        [reader player:source queueDidChange:fresh];
        HARNESS_CHECK([[reader.rows valueForKey:@"UID"] isEqual:projected] && !source.reads);
    } else {
        DJReader *other = [DJReader new]; [other player:[DJSource new] queueDidChange:queue];
        drain();
        HARNESS_CHECK(!reader.rows && !source.reads);
    }
    dispatch_semaphore_signal(resume);
    HARNESS_CHECK(!dispatch_semaphore_wait(done,dispatch_time(DISPATCH_TIME_NOW,2*NSEC_PER_SEC)));
    HARNESS_CHECK(([[reader.rows valueForKey:@"UID"] isEqual:@[@"qold"]]));
    drain();
    if (stale) {
        HARNESS_CHECK(source.reads == 1);
        held(fresh);
    }
    HARNESS_CHECK([[reader.rows valueForKey:@"UID"] isEqual:projected] && source.reads == (stale || !sameReader));
}
static void beforeActivation(DJReader *target,DJSource *player,BOOL worker) {
    __block NSUInteger deliveries = 0;
    target.deferBuild = ^(dispatch_block_t build){
        HARNESS_CHECK(NSThread.isMainThread != worker && ++deliveries == 1);
        build();
    };
    if (worker) onWorker(^{ [target player:player queueDidChange:queue]; });
    else [target player:player queueDidChange:queue];
    HARNESS_CHECK(deliveries == 1 && ([[target.rows valueForKey:@"UID"] isEqual:@[@"qold"]]));
    target.deferBuild = nil;
}
static void activation(NSString *name) {
    BOOL worker = [name hasSuffix:@"worker"], rebind = [name hasSuffix:@"rebind"];
    BOOL release = [name hasSuffix:@"release"], exit = [name hasSuffix:@"exit"], change = [name hasSuffix:@"switch"];
    DJSource *foreign = [DJSource new];
    ordinaryDelivery(@[song(@"qold",@"spotify:track:old")]);
    __block void (^reply)(id);
    source.fetch = ^(void (^completion)(id)){ reply = completion; };
    SPTPlayerState *dj = snapshot(SGDJContextURI);
    DJQueueSnapshot *fresh = [DJQueueSnapshot new]; fresh.revision = @"new"; fresh.track = dj.track; fresh.nextTracks = @[];
    __weak DJReader *released;
    DJReader *rebound = [DJReader new];
    @autoreleasepool {
        DJReader *transient = [DJReader new];
        if (release) { released = transient; beforeActivation(transient,source,NO); }
        if (rebind) {
            beforeActivation(rebound,source,YES);
            beforeActivation(rebound,foreign,NO);
        }
        beforeActivation(reader,source,worker || release);
        send(dj);
        HARNESS_CHECK(source.reads == !worker);
        drain();
        HARNESS_CHECK(source.reads == 1 && reply);
        if (release) HARNESS_CHECK(transient.rows.count == 1);
    }
    HARNESS_CHECK(!released);
    if (exit) send(snapshot(@"spotify:album:ordinary"));
    if (change) { foreign.state = snapshot(SGDJContextURI); [platform player:foreign stateDidChange:foreign.state]; }
    reply(fresh); reply = nil;
    NSArray *expected = (exit || change) ? @[@"qold"] : @[@"a",@"b",@"c"];
    HARNESS_CHECK([[reader.rows valueForKey:@"UID"] isEqual:expected] && source.reads == 1);
    if (rebind) {
        HARNESS_CHECK(([[rebound.rows valueForKey:@"UID"] isEqual:@[@"qold"]]));
        [rebound player:source queueDidChange:fresh];
        reader.onRows = ^{
            reader.onRows = nil;
            [rebound player:foreign queueDidChange:queue];
        };
        [reader player:source queueDidChange:fresh];
        HARNESS_CHECK(([[rebound.rows valueForKey:@"UID"] isEqual:@[@"qold"]]));
    }
}
static void heldHandoff(BOOL rebind) {
    ordinaryDelivery(@[song(@"qold",@"spotify:track:old")]);
    DJReader *other = [DJReader new];
    beforeActivation(reader,source,NO);
    beforeActivation(other,source,!rebind);
    __block void (^reply)(id);
    source.fetch = ^(void (^completion)(id)){ reply = completion; };
    SPTPlayerState *dj = snapshot(SGDJContextURI);
    send(dj); HARNESS_CHECK(reply && source.reads == 1);
    DJSource *foreign = [DJSource new];
    if (rebind) beforeActivation(other,foreign,YES);
    DJQueueSnapshot *fresh = [DJQueueSnapshot new];
    fresh.track = dj.track; fresh.revision = @"fresh"; fresh.nextTracks = @[];
    __block NSUInteger projections = 0;
    other.onRows = ^{ projections++; };
    __block id recovered;
    if (!rebind) {
        reader.onEnvelope = ^(DJQueueSnapshot *env){ HARNESS_CHECK(!recovered); recovered = env; };
        other.onEnvelope = ^(DJQueueSnapshot *env){
            HARNESS_CHECK(recovered && env == recovered);
            [reader player:source queueDidChange:[env copy]];
        };
    }
    reply(fresh);
    HARNESS_CHECK(([[reader.rows valueForKey:@"UID"] isEqual:@[@"a",@"b",@"c"]]));
    if (rebind) HARNESS_CHECK(!projections && ([[other.rows valueForKey:@"UID"] isEqual:@[@"qold"]]));
    drain();
    NSArray *expected = rebind ? @[@"qold"] : @[@"a",@"b",@"c"];
    HARNESS_CHECK([[other.rows valueForKey:@"UID"] isEqual:expected] && projections == !rebind && source.reads == 1);
}
static void fanOutReaders(BOOL release) {
    SPTPlayerState *dj = snapshot(SGDJContextURI);
    send(dj); queue.track = dj.track;
    NSMutableArray<DJReader *> *owners = [NSMutableArray new];
    __weak DJReader *one;
    __weak DJReader *two;
    __block NSUInteger deliveries = 0;
    @autoreleasepool {
        [owners addObject:[DJReader new]]; [owners addObject:[DJReader new]];
        one = owners[0]; two = owners[1];
        for (DJReader *target in owners) [target player:source queueDidChange:queue];
        for (DJReader *target in owners) target.onRows = ^{
            deliveries++;
            if (release) {
                [owners removeAllObjects];
                HARNESS_CHECK(!one || !two);
            }
            else send([source.state copy]);
        };
    }
    if (!release) {
        [owners[0] player:source queueDidChange:queue];
        HARNESS_CHECK(deliveries == 2);
        deliveries = 0;
    }
    [dj setValue:@[song(@"new",@"spotify:track:new")] forKey:@"future"]; send(dj);
    if (release) HARNESS_CHECK(deliveries == 1);
    else HARNESS_CHECK(deliveries == 2 && ([[one.rows valueForKey:@"UID"] isEqual:@[@"new"]]) &&
        ([[two.rows valueForKey:@"UID"] isEqual:@[@"new"]]));
}
static void rebindDuringRecovery(void) {
    enter(); sWrapper = source;
    DJReader *other = [DJReader new];
    [other player:source queueDidChange:queue];
    HARNESS_CHECK(advanceTo(song(@"pending",@"spotify:track:pending"),NO));
    expireIntent(sIntent,sIntent.deadline); drain();
    DJReader *departing = firstBinding(source).reader, *survivor = departing == reader ? other : reader;
    __block void (^recovery)(id);
    source.fetch = ^(void (^cb)(id)){ recovery = cb; };
    SPTPlayerState *next = [source.state copy]; next.queueRevision = @"recovered";
    send(next); HARNESS_CHECK(recovery);
    DJQueueSnapshot *fresh = [queue copy]; fresh.revision = next.queueRevision;
    fresh.nextTracks = @[song(@"qnew",@"spotify:track:new")];
    queue.nextTracks = @[song(@"qold",@"spotify:track:ordinary")];
    DJSource *foreign = [DJSource new];
    source.fetch = ^(void (^retirement)(id)){
        beforeActivation(departing,foreign,YES);
        retirement(fresh);
    };
    recovery(fresh);
    HARNESS_CHECK(([[departing.rows valueForKey:@"UID"] isEqual:@[@"qold"]]) &&
        ([[survivor.rows valueForKey:@"UID"] isEqual:@[@"qnew",@"a",@"b",@"c"]]));
}
static void pairedReaders(BOOL tableFirst,BOOL mainWins) {
    send(snapshot(SGDJContextURI));
    queue.track = source.state.track; queue.revision = @"r2"; queue.nextTracks = @[song(@"q1",@"spotify:track:one")];
    source.physicalQueue = queue;
    UITableView *table = [UITableView new]; attach(table);
    _TtC14Queue_ViewImpl19QueueViewController *vc = [_TtC14Queue_ViewImpl19QueueViewController new];
    vc.view = table; [vc viewDidAppear:NO];
    __block NSUInteger tableDeliveries = 0;
    reader.onRows = ^{ tableDeliveries++; };
    NSMutableArray *other = [NSMutableArray array];
    dispatch_block_t notifyOther = ^{
        deliverQueue(other,source,queue,YES,^(id receiver,id player,id envelope){ [receiver addObject:envelope]; });
    };
    DJQueueSnapshot *first = [queue copy];
    if (mainWins) { first.revision = @"r1"; first.nextTracks = @[song(@"qold",@"spotify:track:old")]; }
    dispatch_semaphore_t sent = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        if (!tableFirst) notifyOther();
        [reader player:source queueDidChange:first];
        if (tableFirst && !mainWins) notifyOther();
        dispatch_semaphore_signal(sent);
    });
    HARNESS_CHECK(!dispatch_semaphore_wait(sent,dispatch_time(DISPATCH_TIME_NOW,2*NSEC_PER_SEC)));
    if (mainWins) notifyOther();
    drain();
    HARNESS_CHECK(tableDeliveries == 1 && [displayUID(table,row(0)) isEqual:@"q1"]);
    [vc tableView:table didSelectRowAtIndexPath:row(0)];
    HARNESS_CHECK(vc.nativeTaps == 1 && [vc.tappedUID isEqual:@"q1"]);
    HARNESS_CHECK(other.count == 1 && [[other.firstObject revision] isEqual:@"r2"] &&
        ([[[other.firstObject nextTracks] valueForKey:@"UID"] isEqual:@[@"q1",@"a",@"b",@"c"]]));
}
static void reviewGesture(NSString *name) {
    NSArray *hand = @[song(@"q1",@"spotify:track:one"),song(@"q2",@"spotify:track:two"),song(@"q3",@"spotify:track:three")];
    __block DJQueueSnapshot *held;
    if ([name isEqual:@"ordinary-forward"]) {
        ordinaryDelivery(hand); queue.revision = nil;
        deliverQueue([NSObject new],source,queue,YES,^(id receiver,id p,id snapshot){ held = [snapshot copy]; });
    }
    BOOL prefix = [name isEqual:@"physical-generation"] || [name isEqual:@"hidden-selection"];
    if ([name isEqual:@"fresh-passage"]) {
        SPTPlayerState *state = snapshot(SGDJContextURI);
        queue.track = state.track; queue.nextTracks = hand; (void)rows();
        send(state);
        DJQueueSnapshot *fresh = [DJQueueSnapshot new]; fresh.track = state.track; fresh.revision = @"r2";
        fresh.nextTracks = @[song(@"qnew",@"spotify:track:latest")]; queue = fresh; source.physicalQueue = fresh;
    } else {
        queue.nextTracks = prefix ? hand : held ? @[song(@"qnew",@"spotify:track:latest")] : @[]; enter();
    }
    DJTable *table = [DJTable new]; attach(table); id<DJFixtureSource> ds = dataSource;
    _TtC14Queue_ViewImpl19QueueViewController *vc = [_TtC14Queue_ViewImpl19QueueViewController new];
    vc.view = [UIView new]; [vc.view addSubview:table]; [vc viewDidAppear:NO];
    void (^lift)(NSInteger,NSInteger) = ^(NSInteger from,NSInteger to){
        [vc tableView:table willBeginReorderingRowAtIndexPath:row(from)];
        [vc tableView:table targetIndexPathForMoveFromRowAtIndexPath:row(from) toProposedIndexPath:row(to)];
    };
    void (^drop)(NSInteger,NSInteger) = ^(NSInteger from,NSInteger to){
        [ds tableView:table moveRowAtIndexPath:row(from) toIndexPath:row(to)];
    };
    if (held) {
        [reader player:source queueDidChange:held]; HARNESS_CHECK([displayUID(table,row(0)) isEqual:@"qnew"]);
    } else if ([name isEqual:@"fresh-passage"]) {
        (void)rows(); HARNESS_CHECK([displayUID(table,row(0)) isEqual:@"qnew"]);
        [vc tableView:table didSelectRowAtIndexPath:row(0)];
        HARNESS_CHECK(vc.nativeTaps == 1 && [vc.tappedUID isEqual:@"qnew"]);
    } else if ([name isEqual:@"terminal-owner"]) {
        lift(1,2); [vc tableView:table didCancelReorderingRowAtIndexPath:row(1)];
        ordinaryDelivery(hand); (void)rows(); lift(1,2); drop(1,2); HARNESS_CHECK(ds.nativeMoves == 1);
        queue.nextTracks = @[]; enter(); lift(1,2); [vc tableView:table didCancelReorderingRowAtIndexPath:row(1)];
        lift(1,2); drop(1,2); [vc tableView:table didEndReorderingRowAtIndexPath:row(2)];
        HARNESS_CHECK(([[reader.rows valueForKey:@"UID"] isEqual:@[@"a",@"c",@"b"]]) && ds.nativeMoves == 1 && !source.writes);
        ordinaryDelivery(hand); (void)rows(); drop(0,2); HARNESS_CHECK(ds.nativeMoves == 2);
    } else if ([name isEqual:@"worker-delivery"]) {
        DJQueueSnapshot *fresh = [queue copy]; fresh.nextTracks = hand; fresh.revision = @"r2"; source.physicalQueue = fresh;
        dispatch_semaphore_t delivered = dispatch_semaphore_create(0);
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
            [reader player:source queueDidChange:fresh]; dispatch_semaphore_signal(delivered);
        });
        HARNESS_CHECK(!dispatch_semaphore_wait(delivered,dispatch_time(DISPATCH_TIME_NOW,2*NSEC_PER_SEC)));
        drain();
        [vc tableView:table didSelectRowAtIndexPath:row(0)]; HARNESS_CHECK(vc.nativeTaps == 1 && [vc.tappedUID isEqual:@"q1"]);
        lift(1,0); drop(1,0);
        DJQueueSnapshot *written = source.physicalQueue;
        HARNESS_CHECK(source.writes == 1 && [written.revision isEqual:@"r2"] &&
            ([[written.nextTracks valueForKey:@"UID"] isEqual:@[@"q2",@"q1",@"q3"]]));
        [SGDJFixture show:@[@"q2",@"b",@"q1",@"q3",@"a",@"c"] on:ds];
        DJPan *pan = [DJPan new]; [table addGestureRecognizer:pan];
        pan.phase = UIGestureRecognizerStateBegan; [vc onSwipePanGestureWithGesture:pan];
        pan.phase = UIGestureRecognizerStateEnded; [vc onSwipePanGestureWithGesture:pan]; drain();
        HARNESS_CHECK(([[reader.rows valueForKey:@"UID"] isEqual:@[@"q2",@"q1",@"q3",@"a",@"c"]]) && source.writes == 1);
    } else if ([name isEqual:@"pending-player"]) {
        DJSource *replacement = [DJSource new]; replacement.state = snapshot(@"spotify:album:ordinary");
        dispatch_semaphore_t sent = dispatch_semaphore_create(0);
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
            [platform player:replacement stateDidChange:replacement.state]; dispatch_semaphore_signal(sent);
        });
        HARNESS_CHECK(!dispatch_semaphore_wait(sent,dispatch_time(DISPATCH_TIME_NOW,2*NSEC_PER_SEC)));
        [vc tableView:table didSelectRowAtIndexPath:row(1)]; HARNESS_CHECK(!source.jumps); drain();
    } else if ([name hasPrefix:@"superseded-"]) {
        UIControl *close = [UIControl new]; close.accessibilityIdentifier = @"queue-close-edit-button"; [vc.view addSubview:close];
        BOOL valid = [name isEqual:@"superseded-rows"];
        SPTPlayerState *outer = [source.state copy]; outer.queueRevision = valid ? queue.revision : @"outer";
        [outer setValue:[outer.future arrayByAddingObject:song(@"d",@"spotify:track:new")] forKey:@"future"];
        SPTPlayerState *newer = [outer copy];
        if (!valid) newer.queueRevision = @"newer";
        if ([name isEqual:@"superseded-determinacy"]) {
            SPTPlayerTrack *unknown = song(@"unknown",@"spotify:track:unknown");
            [unknown setValue:@{} forKey:@"metadata"];
            [outer setValue:unknown forKey:@"track"];
            [outer setValue:@[] forKey:@"future"];
        }
        installClear(vc,^{ send(newer); });
        [vc tableView:table didSelectRowAtIndexPath:row(0)];
        NSUInteger reads = source.reads;
        send(outer); HARNESS_CHECK(source.state == newer);
        if (valid) {
            HARNESS_CHECK(([[reader.rows valueForKey:@"UID"] isEqual:@[@"a",@"b",@"c",@"d"]]) && source.reads == reads);
        } else {
            send([newer copy]); HARNESS_CHECK(source.reads == reads + 1);
        }
    } else if ([name isEqual:@"hidden-selection"] || [name isEqual:@"reentrant-clear"]) {
        UIControl *close = [UIControl new], *remove = [UIControl new];
        close.accessibilityIdentifier = @"queue-close-edit-button"; remove.accessibilityIdentifier = @"queue-edit-toolbar-remove";
        [vc.view addSubview:close]; [vc.view addSubview:remove];
        UIControl *clear = installClear(vc,prefix ? nil : ^{ ordinaryDelivery(hand); });
        [vc tableView:table didSelectRowAtIndexPath:row(0)];
        if (prefix) {
            HARNESS_CHECK([vc.nativeSelection containsObject:@"q1"]);
            [SGDJFixture show:@[@"q2",@"q3"] on:ds]; [clear removeFromSuperview];
            ordinaryDelivery(hand); (void)rows();
            [vc tableView:table didSelectRowAtIndexPath:row(1)]; [vc noop:remove];
            HARNESS_CHECK(([[[source.physicalQueue nextTracks] valueForKey:@"UID"] isEqual:@[@"q1",@"q3"]]));
        } else {
            [remove sendAction:@selector(noop:) to:vc forEvent:nil];
            HARNESS_CHECK(!source.writes && !source.jumps && [SGURIString(source.state.contextURI) isEqual:@"spotify:album:ordinary"]);
        }
    } else if ([name isEqual:@"anchor-change"]) {
        reportCurrent(source.state.track,[source.state.future arrayByAddingObject:song(@"d",@"spotify:track:four")]); (void)rows();
        lift(1,2); [SGDJFixture show:@[@"a",@"d",@"b",@"c"] on:ds]; drop(1,2); drain();
        HARNESS_CHECK(([[reader.rows valueForKey:@"UID"] isEqual:@[@"a",@"b",@"c",@"d"]]) && !ds.nativeMoves && !source.writes);
    } else if ([name isEqual:@"physical-generation"]) {
        lift(1,0);
        DJQueueSnapshot *changed = [queue copy]; changed.nextTracks = @[hand[1],hand[0],hand[2]]; changed.revision = @"r2";
        dispatch_semaphore_t delivered = dispatch_semaphore_create(0);
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
            deliverQueue(reader,source,changed,YES,^(id r,id p,id q){}); dispatch_semaphore_signal(delivered);
        });
        HARNESS_CHECK(!dispatch_semaphore_wait(delivered,dispatch_time(DISPATCH_TIME_NOW,2*NSEC_PER_SEC)));
        drop(1,0); HARNESS_CHECK(!source.writes);
        queue.revision = @"r3"; (void)rows(); drain();
        __block void (^reply)(id); source.fetch = ^(void (^callback)(id)){ reply = callback; };
        lift(1,0); drop(1,0); HARNESS_CHECK(reply);
        table.hidden = YES; DJTable *other = [DJTable new]; [vc.view addSubview:other]; attach(other); [vc viewDidLayoutSubviews];
        other.hidden = YES; table.hidden = NO; dataSource = ds; [vc viewDidLayoutSubviews];
        reply(queue); HARNESS_CHECK(!source.writes);
    } else if ([name isEqual:@"no-source"]) {
        DJQueueSnapshot *wrong = [queue copy]; wrong.track = song(@"other",@"spotify:track:other"); wrong.nextTracks = source.state.future;
        [reader player:source queueDidChange:wrong];
        DJPan *pan = [DJPan new]; [table addGestureRecognizer:pan];
        pan.phase = UIGestureRecognizerStateBegan; [vc onSwipePanGestureWithGesture:pan];
        pan.phase = UIGestureRecognizerStateEnded; [vc onSwipePanGestureWithGesture:pan]; drain();
        HARNESS_CHECK([displayUID(table,row(1)) isEqual:@"c"] && [table numberOfRowsInSection:0] == 2);
        SPTPlayerTrack *fresh = song(@"fresh",@"spotify:track:fresh"); [fresh setValue:@{@"page_instance_id":@"page2"} forKey:@"metadata"];
        reportCurrent(fresh,[source.state.future subarrayWithRange:NSMakeRange(0,2)]); (void)rows();
        lift(1,0); [reader player:source queueDidChange:wrong];
        [SGDJFixture show:@[@"unknown",@"b"] on:ds]; drop(1,0); drain();
        HARNESS_CHECK([displayUID(table,row(0)) isEqual:@"a"] && [displayUID(table,row(1)) isEqual:@"b"] && !source.writes);
    } else {
        vc.adjusted = row(1); lift(0,2); drop(0,1);
        HARNESS_CHECK(([[reader.rows valueForKey:@"UID"] isEqual:@[@"b",@"a",@"c"]]) && !source.writes && !ds.nativeMoves);
    }
}
int main(int argc, char **argv) {
    @autoreleasepool {
        countObjCAppends();
        platform = [_TtC23NowPlaying_PlatformImpl28StatefulPlayerImplementation new];
        source = [DJSource new]; queue = [DJQueueSnapshot new]; queue.nextTracks = @[]; reader = [DJReader new];
        NSString *scenario = @(argv[1]);
        [NSUserDefaults.standardUserDefaults removeObjectForKey:SGKeyDJQueueSession];
        if ([scenario hasPrefix:@"diffable-"]) diffableChecks(scenario);
        else if ([scenario isEqual:@"previous-episode"]) previousEpisode();
        else if ([scenario hasPrefix:@"previous-relaunch-"]) previousRelaunch([scenario hasSuffix:@"restore"]);
        else if ([scenario hasPrefix:@"previous-protected-"]) previousProtected(scenario);
        else if ([scenario isEqual:@"rendered-metadata"]) renderedMetadata();
        else if ([scenario isEqual:@"sibling-readers"]) siblingReaders();
        else if ([scenario isEqual:@"pending-publisher-switch"]) pendingPublisherSwitch();
        else if ([scenario isEqual:@"identity-publisher-switch"]) identityPublisherSwitch();
        else if ([scenario isEqual:@"retirement-publisher-switch"]) retirementPublisherSwitch();
        else if ([scenario hasPrefix:@"pending-selection-"]) pendingSelection([scenario hasSuffix:@"prefix"]);
        else if ([scenario isEqual:@"playable-snapshot"]) playableSnapshot();
        else if ([scenario hasPrefix:@"stale-delivery-"]) staleDelivery(scenario);
        else if ([scenario hasPrefix:@"stale-readers-"]) staleReaders(scenario);
        else if ([scenario hasPrefix:@"admitted-winner-"]) admittedWinner([scenario hasSuffix:@"two-valid"]);
        else if ([scenario hasPrefix:@"stale-survivor-"]) staleSurvivor([scenario hasSuffix:@"rebind"]);
        else if ([scenario isEqual:@"return-binding"]) returnBinding();
        else if ([scenario isEqual:@"foreign-during-drain"]) foreignDuringDrain();
        else if ([scenario hasPrefix:@"pass-before-activation"]) passBeforeActivation(scenario);
        else if ([scenario hasPrefix:@"catchup-"]) catchUp(scenario);
        else if ([scenario isEqual:@"rebind-during-recovery"]) rebindDuringRecovery();
        else if ([scenario hasPrefix:@"handoff-"]) heldHandoff([scenario hasSuffix:@"rebind"]);
        else if ([scenario hasPrefix:@"fanout-"]) fanOutReaders([scenario hasSuffix:@"release"]);
        else if ([scenario hasPrefix:@"activation-"]) activation(scenario);
        else if ([scenario hasPrefix:@"paired-"]) pairedReaders(![scenario isEqual:@"paired-other-first"],[scenario isEqual:@"paired-main-wins"]);
        else if ([scenario hasPrefix:@"review-"]) reviewGesture([scenario substringFromIndex:@"review-".length]);
        else if ([scenario isEqual:@"platform"]) { nativeDJEdits(); source = [DJSource new]; platformChecks(); sheetFences(YES); }
        else if ([scenario isEqual:@"rejection"]) rejection();
        else if ([scenario isEqual:@"hidden-physical"]) hiddenPhysical();
        else if ([scenario isEqual:@"card-gesture"]) cardGesture();
        else if ([scenario isEqual:@"determinate"]) determinateGestures();
        else if ([scenario hasPrefix:@"nav-"]) navigation(scenario);
        else if ([scenario hasPrefix:@"jump-redraw-"]) jumpDuringRedraw([scenario hasSuffix:@"manual"]);
        else if ([scenario hasPrefix:@"natural-"]) naturalArrival([scenario hasSuffix:@"copy"]);
        else if ([scenario hasPrefix:@"crossing-"]) crossing([scenario hasSuffix:@"reentry"]);
        else if ([scenario hasPrefix:@"retry-"]) retryPreparation([scenario hasSuffix:@"pause"]);
        else if ([scenario hasPrefix:@"retire-"]) {
            retirement([scenario hasSuffix:@"overtake"],[scenario containsString:@"sibling"]);
            if ([scenario hasSuffix:@"expiry"]) laterProofDuringFetch();
        }
        else if ([scenario hasPrefix:@"disjoint"]) disjointIDs([scenario hasSuffix:@"prefetch"]);
        else if ([scenario hasPrefix:@"paused-transitions"]) pausedTransitions(![scenario hasSuffix:@"stalled"]);
        else if ([scenario isEqual:@"forwarded"]) forwarded();
        else if ([scenario hasPrefix:@"replace-table-"]) replacedTable([scenario hasSuffix:@"prefix"]);
        else if ([scenario hasPrefix:@"toolbar-"]) toolbar(scenario);
        else if ([scenario hasPrefix:@"ordinary-"]) ordinaryPartial([scenario hasSuffix:@"unmapped"]);
        else if ([scenario hasPrefix:@"copies"]) copyChecks(scenario);
        else if ([scenario hasPrefix:@"hand-"]) handChecks(scenario);
        else if ([scenario hasPrefix:@"prepared-"]) restoredCopy([scenario isEqual:@"prepared-match"]);
        else if ([scenario isEqual:@"unconfirmed"]) unconfirmedTap();
        else if ([scenario isEqual:@"edit-lifetime"]) editLifetime();
        else if ([scenario isEqual:@"remote-next"]) { remoteNext(); sheetFences(NO); }
        else if ([scenario isEqual:@"native-set"]) { nativeSet(); sheets(); }
        else if ([scenario isEqual:@"locked-pick"]) lockedPickChecks();
        else if ([scenario isEqual:@"baseline"]) baselineChecks();
        else if ([scenario isEqual:@"report-snapshots"]) reportSnapshots();
        else if ([scenario isEqual:@"landing"]) segmentArrival();
        else if ([scenario hasPrefix:@"physical-move"]) physicalMove(scenario);
        else if ([scenario hasPrefix:@"replacements"]) replacements([scenario containsString:@"reverse"],[scenario containsString:@"leave"]);
        else if ([scenario hasPrefix:@"receipt"]) receiptChecks([scenario hasSuffix:@"async"]);
        else if ([scenario hasPrefix:@"edits"]) { reader.async = [scenario hasSuffix:@"async"]; editChecks(); }
        else if ([scenario isEqual:@"artwork"]) artworkChecks();
        else restoreCheck(scenario);
        HARNESS_CHECK(!objcAppends);
        printf("PASS DJ %s\n",argv[1]); return 0;
    }
}
