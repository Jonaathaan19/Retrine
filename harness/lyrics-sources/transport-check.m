// Real JSON transport and NetEase provider; only NSURLSession and the external keeper are doubles.
#import "Core/SGCore.h"
#import "Shared/LyricsSources/LyricsSources.h"
#import "Shared/LyricsSources/LyricsHosts.h"
#import <stdatomic.h>
#import <objc/runtime.h>
#import "../harness-fail.h"
#define CHECK HARNESS_CHECK
static NSData *(^reply)(NSURLRequest *);
static NSInteger replyStatus = 200;
static NSError *replyError;
static NSURL *redirectTarget;
static BOOL splitAtLimit;
static _Atomic NSUInteger decoded;
static IMP originalJSON, originalLineStart, originalXML, originalMatches;
static BOOL watchModels;
static void checkedLineStart(id line, SEL selector, NSInteger start) {
    if (watchModels) CHECK(!NSThread.isMainThread);
    ((void (*)(id, SEL, NSInteger))originalLineStart)(line, selector, start);
}
static BOOL checkedXML(id object, SEL selector) {
    CHECK(!NSThread.isMainThread);
    return ((BOOL (*)(id, SEL))originalXML)(object, selector);
}
static id checkedMatches(NSRegularExpression *regex, SEL selector, NSString *text, NSMatchingOptions options, NSRange range) {
    if ([regex.pattern hasPrefix:@"<tr"]) CHECK(!NSThread.isMainThread);
    return ((id (*)(id, SEL, NSString *, NSMatchingOptions, NSRange))originalMatches)(regex, selector, text, options, range);
}

static NSMutableArray *heldTokenTasks;
static BOOL holdMacro, holdAllTasks, fixturePathBlocked;
static NSUInteger isrcLookups;
BOOL SGOptionalWorkPathKnownUnsatisfied(void) { return fixturePathBlocked; }
@interface TransportApp : NSObject
@property (nonatomic) UIApplicationState applicationState;
@property (nonatomic) BOOL requireMainThread;
@end
@implementation TransportApp
- (UIApplicationState)applicationState {
    if (self.requireMainThread) CHECK(NSThread.isMainThread);
    return _applicationState;
}
@end
static TransportApp *transportApp;
static id transportSharedApplication(id self, SEL _cmd) { return transportApp; }
@interface TransportTask : NSObject
@property (nonatomic, strong) NSURLRequest *originalRequest;
@property (nonatomic, copy) dispatch_block_t work;
@property (nonatomic, strong) dispatch_semaphore_t finished;
@property (nonatomic) BOOL cancelled, hold;
- (void)resume;
- (void)cancel;
@end
@implementation TransportTask
- (instancetype)init {
    if (!(self = [super init])) return nil;
    _finished = dispatch_semaphore_create(0);
    return self;
}
- (void)resume {
    if (self.hold) [heldTokenTasks addObject:self];
    else dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ self.work(); });
}
- (void)cancel { self.cancelled = YES; }
@end
@interface TransportSession : NSObject
@property (nonatomic, strong) id<NSURLSessionDataDelegate> delegate;
@property (nonatomic, strong) NSOperationQueue *queue;
+ (instancetype)sharedSession;
+ (instancetype)sessionWithConfiguration:(NSURLSessionConfiguration *)configuration delegate:(id)delegate delegateQueue:(NSOperationQueue *)queue;
- (TransportTask *)dataTaskWithRequest:(NSURLRequest *)request;
- (void)finishTasksAndInvalidate;
- (TransportTask *)dataTaskWithRequest:(NSURLRequest *)request
                    completionHandler:(void (^)(NSData *, NSURLResponse *, NSError *))done;
@end
@implementation TransportSession
+ (instancetype)sharedSession { return [self new]; }
+ (instancetype)sessionWithConfiguration:(NSURLSessionConfiguration *)configuration delegate:(id)delegate delegateQueue:(NSOperationQueue *)queue {
    CHECK(!configuration.HTTPCookieStorage && !configuration.URLCache && !configuration.URLCredentialStorage && !configuration.HTTPShouldSetCookies);
    TransportSession *session = [self new];
    session.delegate = delegate;
    session.queue = queue ?: [NSOperationQueue new];
    session.queue.maxConcurrentOperationCount = 1;
    return session;
}
- (void)finishTasksAndInvalidate { self.delegate = nil; }
- (TransportTask *)dataTaskWithRequest:(NSURLRequest *)request {
    if (SGLyricsProviderURLAllowed(request.URL)) CHECK(SGLyricsRequestIsMarked(request));
    TransportTask *task = [TransportTask new];
    task.originalRequest = request;
    task.hold = holdAllTasks || (heldTokenTasks && [request.URL.path hasSuffix:holdMacro ? @"macro.subtitles.get" : @"token.get"]);
    __weak TransportTask *weakTask = task;
    task.work = ^{
        TransportTask *activeTask = weakTask;
        NSData *data = reply(request);
        __block NSHTTPURLResponse *response = [[NSHTTPURLResponse alloc] initWithURL:request.URL statusCode:replyStatus HTTPVersion:@"HTTP/1.1" headerFields:@{@"Retry-After": @"7"}];
        [self.queue addOperationWithBlock:^{
            CHECK(!NSThread.isMainThread);
            if (redirectTarget) {
                NSURLRequest *next = [NSURLRequest requestWithURL:redirectTarget];
                [self.delegate URLSession:(id)self task:(id)activeTask willPerformHTTPRedirection:response newRequest:next
                    completionHandler:^(NSURLRequest *allowed) {
                        if (!allowed) return;
                        CHECK([allowed.URL isEqual:redirectTarget] && [[allowed valueForHTTPHeaderField:@"client-token"] isEqual:@"fixture"]);
                        response = [[NSHTTPURLResponse alloc] initWithURL:allowed.URL statusCode:200 HTTPVersion:@"HTTP/1.1" headerFields:nil];
                    }];
            }
            [self.delegate URLSession:(id)self dataTask:(id)activeTask didReceiveResponse:response completionHandler:^(NSURLSessionResponseDisposition disposition) {
                CHECK(disposition == NSURLSessionResponseAllow);
                if (splitAtLimit) {
                    const NSUInteger limit = 2 * 1024 * 1024;
                    [self.delegate URLSession:(id)self dataTask:(id)activeTask didReceiveData:[data subdataWithRange:NSMakeRange(0, limit)]];
                    CHECK(!activeTask.cancelled);
                    [self.delegate URLSession:(id)self dataTask:(id)activeTask didReceiveData:[data subdataWithRange:NSMakeRange(limit, 1)]];
                    CHECK(activeTask.cancelled);
                } else if (data) [self.delegate URLSession:(id)self dataTask:(id)activeTask didReceiveData:data];
                [self.delegate URLSession:(id)self task:(id)activeTask didCompleteWithError:replyError];
                dispatch_semaphore_signal(activeTask.finished);
            }];
        }];
    };
    return task;
}
- (TransportTask *)dataTaskWithRequest:(NSURLRequest *)request
                    completionHandler:(void (^)(NSData *, NSURLResponse *, NSError *))done {
    if (SGLyricsProviderURLAllowed(request.URL)) CHECK(SGLyricsRequestIsMarked(request));
    TransportTask *task = [TransportTask new];
    task.originalRequest = request;
    task.hold = holdAllTasks || (heldTokenTasks && [request.URL.path hasSuffix:holdMacro ? @"macro.subtitles.get" : @"token.get"]);
    __weak TransportTask *weakTask = task;
    task.work = ^{
        TransportTask *activeTask = weakTask;
        NSData *body = reply(request);
        done(body, [[NSHTTPURLResponse alloc] initWithURL:request.URL statusCode:replyStatus HTTPVersion:@"HTTP/1.1"
            headerFields:@{@"Retry-After": @"7"}], replyError);
        dispatch_semaphore_signal(activeTask.finished);
    };
    return task;
}
@end
@interface TransportJSON : NSObject
+ (id)JSONObjectWithData:(NSData *)data options:(NSJSONReadingOptions)options error:(NSError **)error;
+ (BOOL)isValidJSONObject:(id)value;
+ (NSData *)dataWithJSONObject:(id)value options:(NSJSONWritingOptions)options error:(NSError **)error;
@end
@implementation TransportJSON
+ (id)JSONObjectWithData:(NSData *)data options:(NSJSONReadingOptions)options error:(NSError **)error {
    CHECK(!NSThread.isMainThread);
    atomic_fetch_add(&decoded, 1);
    return ((id (*)(id, SEL, NSData *, NSJSONReadingOptions, NSError **))originalJSON)(NSJSONSerialization.class, _cmd, data, options, error);
}
+ (BOOL)isValidJSONObject:(id)value { return [NSJSONSerialization isValidJSONObject:value]; }
+ (NSData *)dataWithJSONObject:(id)value options:(NSJSONWritingOptions)options error:(NSError **)error {
    return [NSJSONSerialization dataWithJSONObject:value options:options error:error];
}
@end
static const NSTimeInterval kTimeout = SGLyricsRequestTimeoutSeconds;
static NSUserDefaults *probeDefaults;
static NSString *probeSuite;
static void clearProbeDefaults(void) { [probeDefaults removePersistentDomainForName:probeSuite]; }
@interface ProbeDefaults : NSObject
+ (NSUserDefaults *)standardUserDefaults;
@end
@implementation ProbeDefaults
+ (NSUserDefaults *)standardUserDefaults { return probeDefaults; }
@end
#define NSURLSession TransportSession
#import "Shared/LyricsSources/SGBoundedRequest.m"
#import "Shared/LyricsSources/LyricsTransport.inc"
#import "Shared/LyricsSources/Bugs.m"
// NetEase has its own 3-second request policy.
#define kTimeout kNetEaseTimeout
#import "Shared/LyricsSources/NetEase.m"
#undef kTimeout
#define kTimeout kMusixmatchTimeout
#define kBreakMs kMusixmatchBreakMs
#define requestFor musixmatchRequestFor
#define NSUserDefaults ProbeDefaults
#import "Shared/LyricsSources/Musixmatch.m"
#undef NSUserDefaults
#undef requestFor
#undef kBreakMs
#undef kTimeout
#undef NSURLSession
BOOL SGLocalFileIs(NSString *uri) { return NO; }
NSDictionary *SGLocalFileInfo(NSString *uri) { return nil; }
@implementation SGLyricsResult
@end
@implementation SGLyricsQuery
@end
void SGLyricsPageLines(NSArray *lines, NSArray **starts, NSArray **texts) {
    NSMutableArray *at = [NSMutableArray array], *words = [NSMutableArray array];
    for (SGKaraokeLine *line in lines) { [at addObject:@(line.start)]; [words addObject:SGKaraokeLineText(line)]; }
    *starts = at; *texts = words;
}
static NSString *fixtureISRC;
static BOOL holdISRC, cancelledISRC;
void SGSpotifyISRC(NSString *uri, NSUInteger tries, void (^done)(NSString *)) { done(fixtureISRC); }
dispatch_block_t SGSpotifyISRCWithOutcome(NSString *uri, NSUInteger tries, void (^done)(NSString *, BOOL)) {
    isrcLookups++;
    if (!holdISRC) done(fixtureISRC, NO);
    return ^{ cancelledISRC = YES; };
}
NSString *SGLyricsTranslationLanguage(void) { return nil; }
static void waitFor(BOOL *finished) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:60];
    while (!*finished && deadline.timeIntervalSinceNow > 0)
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.01]];
    CHECK(*finished);
}
static NSData *json(id value) { return [NSJSONSerialization dataWithJSONObject:value options:0 error:nil]; }
static void checkUpstream404(void) {
    for (NSString *upstream in @[@"RTO", @"BAD", @"NOT_FOUND"]) {
        replyStatus = 404;
        reply = ^NSData *(NSURLRequest *request) {
            return json(@{@"error": @{@"status": @404, @"message": @"Lyrics not found in sources: qapple, qq, deezer"},
                          @"processingTime": @{@"sourcesStatus": @{@"qq": @{@"status": upstream}}}});
        };
        SGLyricsQuery *query = [SGLyricsQuery new];
        query.title = @"Fixture"; query.artist = @"Singer"; query.seconds = 200;
        query.requestContext = [SGLyricsRequestContext new];
        __block BOOL finished = NO;
        SGLyricsPlusAsk(query, ^(SGLyricsResult *result) { CHECK(!result); finished = YES; });
        waitFor(&finished);
        CHECK(query.requestContext.failed == ![upstream isEqual:@"NOT_FOUND"]);
        CHECK((query.requestContext.emptyNameSearch != nil) == [upstream isEqual:@"NOT_FOUND"]);
    }
    replyStatus = 200;
    puts("LyricsPlus probe: upstream RTO/BAD in 404 is failure; healthy 404 stays searchable");
}

static SGLyricsResult *probeAnswer(SGLyricsAsk ask, SGLyricsRequestContext *context) {
    SGLyricsQuery *query = [SGLyricsQuery new];
    query.trackID = NSUUID.UUID.UUIDString;
    query.title = @"Fixture"; query.artist = @"Singer"; query.seconds = 200;
    query.requestContext = context;
    __block BOOL finished = NO;
    __block SGLyricsResult *answer;
    ask(query, ^(SGLyricsResult *result) { answer = result; finished = YES; });
    waitFor(&finished);
    return answer;
}

static void checkTokenCancellation(void) {
    holdISRC = YES; cancelledISRC = NO;
    SGLyricsQuery *bini = [SGLyricsQuery new];
    bini.trackID = @"0000000000000000000001";
    bini.requestContext = [SGLyricsRequestContext new];
    SGBiniLyricsAsk(bini, ^(SGLyricsResult *result) { CHECK(NO); });
    [bini.requestContext cancelRequests];
    CHECK(cancelledISRC);
    holdISRC = NO;
    [probeDefaults removeObjectForKey:@"spotifyglass.musixmatch.token"];
    heldTokenTasks = [NSMutableArray array];
    NSMutableArray<SGLyricsQuery *> *queries = [NSMutableArray array];
    for (NSUInteger i = 0; i < 2; i++) {
        SGLyricsQuery *query = [SGLyricsQuery new];
        query.trackID = NSUUID.UUID.UUIDString;
        query.requestContext = [SGLyricsRequestContext new];
        [queries addObject:query];
        SGMusixmatchAsk(query, ^(SGLyricsResult *result) { CHECK(!result); });
    }
    TransportTask *task = heldTokenTasks.firstObject;
    CHECK(task);
    [queries[0].requestContext cancelRequests];
    CHECK(!task.cancelled);
    [queries[1].requestContext cancelRequests];
    CHECK(task.cancelled);
    heldTokenTasks = nil;
    puts("shared token: cancelling one subscriber preserves the other; last subscriber cancels transport");
}

static void checkProbeShapes(void) {
    // Reduced, redacted response shapes from design/lyrics-proton; lyric text is synthetic.
    for (NSNumber *status in @[@403, @500, @502]) {
        replyStatus = status.integerValue;
        reply = ^NSData *(NSURLRequest *request) {
            if ([status isEqual:@500]) return json(@{@"status": @500, @"error": @"Internal Server Error",
                @"exception": @"java.lang.NullPointerException", @"message": @"No message available", @"path": @"/api/getSearchList"});
            if ([status isEqual:@502]) return [@"error code: 502" dataUsingEncoding:NSUTF8StringEncoding];
            return [@"<!DOCTYPE html><html><title>Just a moment...</title><body>Enable JavaScript and cookies to continue</body></html>"
                dataUsingEncoding:NSUTF8StringEncoding];
        };
        SGLyricsRequestContext *context = [SGLyricsRequestContext new];
        CHECK(!probeAnswer(SGGeniusAsk, context) && context.failed && !context.emptyNameSearch);
    }
    replyStatus = 200;
    for (NSNumber *code in @[@(NSURLErrorNetworkConnectionLost), @(NSURLErrorTimedOut)]) {
        replyError = [NSError errorWithDomain:NSURLErrorDomain code:code.integerValue userInfo:nil];
        reply = ^NSData *(NSURLRequest *request) { return nil; };
        SGLyricsRequestContext *context = [SGLyricsRequestContext new];
        __block BOOL finished = NO;
        SGLyricsGetJSONIn(context, [NSURL URLWithString:@"https://pipe.deezer.com/api"], nil,
            ^(id root) { CHECK(!root && context.failed); finished = YES; });
        waitFor(&finished);
    }
    replyError = nil;
    reply = ^NSData *(NSURLRequest *request) { return json(@{@"code": @2001, @"subcode": @0,
        @"data": @{@"song": @{@"itemlist": @[]}}}); };
    SGLyricsRequestContext *context = [SGLyricsRequestContext new];
    CHECK(!probeAnswer(SGQQMusicAsk, context) && context.failed);
    for (NSNumber *lyricCode in @[@10006, @0]) {
        __block BOOL plain = NO;
        reply = ^NSData *(NSURLRequest *request) {
            if ([request.URL.host isEqual:@"c.y.qq.com"]) {
                CHECK([[request valueForHTTPHeaderField:@"Referer"] isEqual:@"https://y.qq.com/"]);
                return json(@{@"code": @0, @"subcode": @0, @"data": @{@"song": @{@"itemlist": @[
                    @{@"id": @"21", @"name": @"Fixture", @"singer": @"Singer"}]}}});
            }
            NSString *wire = [[NSString alloc] initWithData:request.HTTPBody encoding:NSUTF8StringEncoding];
            if ([wire containsString:@"CgiGetTrackInfo"]) return json(@{@"code": @0, @"req": @{@"code": @0, @"data": @{@"tracks": @[
                @{@"id": @21, @"name": @"Fixture", @"singer": @[@{@"name": @"Singer"}], @"interval": @206}]}}});
            CHECK([wire containsString:plain ? @"\"qrc\":0" : @"\"qrc\":1"]);
            NSString *lyric = plain ? @"WzAwOjAxXUxSQw==" : @"9BCD223398A0FF7E";
            plain = YES;
            return json(@{@"code": @0, @"music.musichallSong.PlayLyricInfo.GetPlayLyricInfo":
                @{@"code": lyricCode, @"data": @{@"lyric": lyric}}});
        };
        context = [SGLyricsRequestContext new];
        SGLyricsResult *result = probeAnswer(SGQQMusicAsk, context);
        if (lyricCode.integerValue) CHECK(!result && context.failed);
        else CHECK(result.synced && [result.texts.firstObject isEqual:@"LRC"] && !context.failed);
    }
    replyStatus = 404;
    reply = ^NSData *(NSURLRequest *request) {
        return json(@{@"success": @NO, @"error": @"Lyrics not found", @"code": @"NOT_FOUND"});
    };
    context = [SGLyricsRequestContext new];
    CHECK(!probeAnswer(SGUnisonAsk, context) && !context.failed);
    replyStatus = 200;
    reply = ^NSData *(NSURLRequest *request) {
        if ([request.URL.host isEqual:@"www.genie.co.kr"])
            return [@"<tr class='list' songid='7'><a class='title' title='Fixture'>Fixture</a><a class='artist'>Singer</a></tr>"
                dataUsingEncoding:NSUTF8StringEncoding];
        return [@"NOT FOUND LYRICS" dataUsingEncoding:NSUTF8StringEncoding];
    };
    context = [SGLyricsRequestContext new];
    CHECK(!probeAnswer(SGGenieAsk, context) && !context.failed);
    reply = ^NSData *(NSURLRequest *request) {
        if ([request.URL.path containsString:@"search"]) return json(@{@"code": @200, @"result": @{@"songs": @[
            @{@"id": @4, @"name": @"Fixture", @"duration": @200000, @"artists": @[@{@"name": @"Singer"}]},
            @{@"id": @5, @"name": @"Fixture", @"duration": @201000, @"artists": @[@{@"name": @"Singer"}]},
            @{@"id": @6, @"name": @"Fixture", @"duration": @202000, @"artists": @[@{@"name": @"Singer"}]}]}});
        if ([request.URL.query containsString:@"id=5"]) { replyStatus = 429; return nil; }
        CHECK([request.URL.query containsString:@"id=4"]);
        return json(@{@"code": @200, @"lrc": @{@"lyric": @"[00:01]Only line timing"}});
    };
    context = [SGLyricsRequestContext new];
    NSTimeInterval started = NSDate.date.timeIntervalSince1970;
    SGLyricsResult *saved = probeAnswer(SGNetEaseAsk, context);
    CHECK(saved.synced && [saved.texts.firstObject isEqual:@"Only line timing"] && !context.failed);
    CHECK(context.rateLimitUntil >= started + 7 && context.rateLimitUntil <= NSDate.date.timeIntervalSince1970 + 7);
    replyStatus = 200;
    fixtureISRC = @"FIXTUREISRC";
    reply = ^NSData *(NSURLRequest *request) {
        if ([request.URL.path isEqual:@"/s/FIXTUREISRC.ttml"]) { replyStatus = 404; return nil; }
        replyStatus = 200;
        if ([request.URL.host isEqual:@"lyrics-api.binimum.org"]) return json(@{@"results": @[
            @{@"lyricsUrl": @"https://lrc.red/s/name-fallback.ttml", @"timing_type": @"word", @"duration": @200}]});
        return [@"<tt timing=\"Word\"><body><div><p begin=\"1s\" end=\"2s\"><span begin=\"1s\" end=\"2s\">Name fallback</span></p></div></body></tt>"
            dataUsingEncoding:NSUTF8StringEncoding];
    };
    context = [SGLyricsRequestContext new];
    SGLyricsResult *named = probeAnswer(^(SGLyricsQuery *query, void (^done)(SGLyricsResult *)) {
        query.trackID = @"1234567890123456789012";
        SGBiniLyricsAsk(query, done);
    }, context);
    CHECK(!context.failed && [SGKaraokeLineText(named.karaokeLines.firstObject) isEqual:@"Name fallback"]);
    fixtureISRC = nil;
    [probeDefaults setObject:@"fixture-token" forKey:@"spotifyglass.musixmatch.token"];
    replyStatus=429;
    reply=^NSData *(NSURLRequest *request){return nil;};
    context=SGLyricsRequestContext.new;
    NSTimeInterval before=NSDate.date.timeIntervalSince1970;
    CHECK(!probeAnswer(SGMusixmatchAsk,context));
    CHECK(context.rateLimitUntil>=before+7 && !context.definiteMiss);
    replyStatus=200;
    reply=^NSData *(NSURLRequest *request){
        return json(@{@"message":@{@"header":@{@"status_code":@200},@"body":@{@"macro_calls":@{
            @"matcher.track.get":@{@"message":@{@"header":@{@"status_code":@404}}}}}}});
    };
    context=SGLyricsRequestContext.new;
    CHECK(!probeAnswer(SGMusixmatchAsk,context) && context.definiteMiss && !context.failed);
    for (NSNumber *matcherCode in @[@400, @200]) {
        reply = ^NSData *(NSURLRequest *request) {
            if ([request.URL.path hasSuffix:@"token.get"])
                return json(@{@"message": @{@"header": @{@"status_code": @200}, @"body": @{@"user_token": @"fixture-token"}}});
            id calls = @{
                @"matcher.track.get": @{@"message": @{@"header": @{@"status_code": matcherCode}, @"body": @""}},
                @"track.richsync.get": @{@"message": @{@"header": @{@"status_code": @404}, @"body": @""}},
                @"track.subtitles.get": @{@"message": @{@"header": @{@"status_code": matcherCode},
                    @"body": [matcherCode isEqual:@400] ? @"" : @{@"subtitle_list": @[@{@"subtitle": @{@"subtitle_body":
                        @"[{\"text\":\"Available subtitles\",\"time\":{\"total\":1}},{\"text\":\"\",\"time\":{\"total\":2}}]"}}]}}}
            };
            return json(@{@"message": @{@"header": @{@"status_code": @200}, @"body": @{@"macro_calls": calls}}});
        };
        context = [SGLyricsRequestContext new];
        SGLyricsResult *answer = probeAnswer(SGMusixmatchAsk, context);
        CHECK(context.failed == [matcherCode isEqual:@400]);
        if ([matcherCode isEqual:@400]) CHECK(!answer);
        if ([matcherCode isEqual:@200]) CHECK([SGKaraokeLineText(answer.karaokeLines.firstObject) isEqual:@"Available subtitles"]);
    }
    puts("probe shapes: challenges, upstream errors, resets/timeouts, QQ 2001, healthy misses and missing timing capability passed");
}
static void checkSameTrackCancellation(void) {
    for (NSNumber *macro in @[@NO, @YES]) for (NSUInteger cancelledIndex = 0; cancelledIndex < 2; cancelledIndex++) {
        holdMacro = macro.boolValue;
        heldTokenTasks = [NSMutableArray array];
        if (holdMacro) [probeDefaults setObject:@"fixture-token" forKey:@"spotifyglass.musixmatch.token"];
        else [probeDefaults removeObjectForKey:@"spotifyglass.musixmatch.token"];
        replyStatus = 200;
        reply = ^NSData *(NSURLRequest *request) {
            if ([request.URL.path hasSuffix:@"token.get"])
                return json(@{@"message": @{@"header": @{@"status_code": @200}, @"body": @{@"user_token": @"fixture-token"}}});
            return json(@{@"message": @{@"header": @{@"status_code": @200}, @"body": @{@"macro_calls": @{
                @"track.lyrics.get": @{@"message": @{@"header": @{@"status_code": @200},
                    @"body": @{@"lyrics": @{@"lyrics_body": @"Surviving subscriber"}}}}
            }}}});
        };
        NSString *track = NSUUID.UUID.UUIDString;
        NSMutableArray *contexts = [NSMutableArray array];
        __block BOOL received = NO;
        for (NSUInteger index = 0; index < 2; index++) {
            SGLyricsQuery *query = [SGLyricsQuery new];
            query.trackID = track;
            query.requestContext = [SGLyricsRequestContext new];
            [contexts addObject:query.requestContext];
            SGMusixmatchAsk(query, ^(SGLyricsResult *result) {
                CHECK(index != cancelledIndex);
                CHECK([SGKaraokeLineText(result.karaokeLines.firstObject) isEqual:@"Surviving subscriber"]);
                CHECK(!query.requestContext.failed);
                received = YES;
            });
        }
        TransportTask *task = heldTokenTasks.firstObject;
        CHECK(task != nil);
        [contexts[cancelledIndex] cancelRequests];
        CHECK(!task.cancelled);
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), task.work);
        waitFor(&received);
        heldTokenTasks = nil;
    }
    holdMacro = NO;
    puts("same-track subscribers: either subscriber detaches during token or macro without cancelling the survivor");
}
static void checkBackgroundHostRateLimit(void) {
    SGLyricsResetHostRateLimits();
    Method sharedApp = class_getClassMethod(UIApplication.class, @selector(sharedApplication));
    IMP originalSharedApp = method_setImplementation(sharedApp, (IMP)transportSharedApplication);
    transportApp = [TransportApp new];
    transportApp.applicationState = UIApplicationStateBackground;

    // 1. LyricsPlus mirror 1 returns 429 on track 1 -> mirror 2 wins cleanly.
    // On track 2 in background, mirror 1 receives 0 requests and mirror 2 still wins.
    __block NSUInteger mirror1Hits = 0, mirror2Hits = 0;
    reply = ^NSData *(NSURLRequest *request) {
        if ([request.URL.host isEqual:@"lyricsplus.prjktla.my.id"]) {
            mirror1Hits++;
            replyStatus = 429;
            return nil;
        }
        CHECK([request.URL.host isEqual:@"lyricsplus.binimum.org"]);
        mirror2Hits++;
        replyStatus = 200;
        return json(@{@"type": @"Word", @"lyrics": @[
            @{@"text": @"Mirror Two", @"time": @1000, @"duration": @1000, @"syllabus": @[
                @{@"text": @"Mirror Two", @"time": @1000, @"duration": @1000}]}]});
    };
    SGLyricsRequestContext *ctx1 = [SGLyricsRequestContext new];
    SGLyricsResult *r1 = probeAnswer(SGLyricsPlusAsk, ctx1);
    CHECK(r1 && !ctx1.failed && mirror1Hits == 1 && mirror2Hits == 1);
    SGLyricsRequestContext *ctx2 = [SGLyricsRequestContext new];
    SGLyricsResult *r2 = probeAnswer(SGLyricsPlusAsk, ctx2);
    CHECK(r2 && !ctx2.failed && mirror1Hits == 1 && mirror2Hits == 2);

    // 2. Unison returns 429 on track 1 -> track 2 skips unison.boidu.dev (0 hits, marked failed
    // with rateLimitUntil so it never turns into a miss), while unrelated lrclib.net still wins.
    __block NSUInteger unisonHits = 0, lrclibHits = 0;
    reply = ^NSData *(NSURLRequest *request) {
        if ([request.URL.host isEqual:@"unison.boidu.dev"]) {
            unisonHits++;
            replyStatus = 429;
            return nil;
        }
        if ([request.URL.host isEqual:@"lrclib.net"]) {
            lrclibHits++;
            replyStatus = 200;
            return json(@{@"id": @9, @"trackName": @"Fixture", @"artistName": @"Singer", @"duration": @200, @"syncedLyrics": @"[00:01]Healthy\n[00:02]"});
        }
        return nil;
    };
    SGLyricsRequestContext *u1 = [SGLyricsRequestContext new];
    CHECK(!probeAnswer(SGUnisonAsk, u1) && u1.failed && unisonHits == 1);
    SGLyricsRequestContext *u2 = [SGLyricsRequestContext new];
    CHECK(!probeAnswer(SGUnisonAsk, u2) && u2.failed && u2.rateLimitUntil > 0 && !u2.emptyNameSearch && unisonHits == 1);
    SGLyricsRequestContext *l2 = [SGLyricsRequestContext new];
    CHECK(probeAnswer(SGLrcLibAsk, l2) && !l2.failed && lrclibHits == 1);

    // 3. Foreground and Pixie bulk ignore background playback cooldown.
    transportApp.applicationState = UIApplicationStateActive;
    SGLyricsRequestContext *uFg = [SGLyricsRequestContext new];
    probeAnswer(SGUnisonAsk, uFg);
    CHECK(unisonHits == 2);
    transportApp.applicationState = UIApplicationStateBackground;
    SGLyricsRequestContext *uBulk = [SGLyricsRequestContext new];
    uBulk.bulk = YES;
    probeAnswer(SGUnisonAsk, uBulk);
    CHECK(unisonHits == 3);

    // 4. spclient.wg.spotify.com 429 skips BiniLyrics ISRC lookup in background -> name search wins.
    SGLyricsRequestContext *sp = [SGLyricsRequestContext new];
    NSHTTPURLResponse *sp429 = [[NSHTTPURLResponse alloc] initWithURL:[NSURL URLWithString:@"https://spclient.wg.spotify.com/color-lyrics/v2/track/x"]
        statusCode:429 HTTPVersion:@"HTTP/2" headerFields:@{@"Retry-After": @"30"}];
    [sp noteResponse:sp429 error:nil];
    isrcLookups = 0;
    replyStatus = 200;
    reply = ^NSData *(NSURLRequest *request) {
        if ([request.URL.host isEqual:@"lyrics-api.binimum.org"]) return json(@{@"results": @[
            @{@"lyricsUrl": @"https://lrc.red/s/bini-bg.ttml", @"timing_type": @"word", @"duration": @200}]});
        return [@"<tt timing=\"Word\"><body><div><p begin=\"1s\" end=\"2s\"><span begin=\"1s\" end=\"2s\">Name wins</span></p></div></body></tt>" dataUsingEncoding:NSUTF8StringEncoding];
    };
    SGLyricsRequestContext *biniCtx = [SGLyricsRequestContext new];
    SGLyricsResult *biniRes = probeAnswer(^(SGLyricsQuery *query, void (^done)(SGLyricsResult *)) {
        query.trackID = @"1234567890123456789012";
        SGBiniLyricsAsk(query, done);
    }, biniCtx);
    CHECK(isrcLookups == 0 && biniRes && !biniCtx.failed && [SGKaraokeLineText(biniRes.karaokeLines.firstObject) isEqual:@"Name wins"]);

    replyStatus = 200;
    SGLyricsResetHostRateLimits();
    transportApp = nil;
    method_setImplementation(sharedApp, originalSharedApp);
    puts("host 429 isolation: mirror failover, cross-track skip, unrelated host, foreground/bulk exemption and BiniLyrics ISRC skip passed");
}

static void completeHeldTaskAndDrain(TransportTask *task) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), task.work);
    CHECK(dispatch_semaphore_wait(task.finished, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC)) == 0);
    __block BOOL drained = NO;
    dispatch_async(dispatch_get_main_queue(), ^{ drained = YES; });
    waitFor(&drained);
}

static void checkSubrequestCancellation(void) {
    SGLyricsResetHostRateLimits();
    // LyricsPlus: cancelling during mirror 1 suppresses mirror 2 and late delivery.
    heldTokenTasks = [NSMutableArray array];
    holdAllTasks = YES;
    __block NSUInteger deliveries = 0;
    replyStatus = 404;
    reply = ^NSData *(NSURLRequest *request) {
        return json(@{@"error": @{@"status": @404}, @"processingTime": @{@"sourcesStatus": @{@"qq": @{@"status": @"NOT_FOUND"}}}});
    };
    SGLyricsQuery *q = [SGLyricsQuery new];
    q.title = @"Fixture"; q.artist = @"Singer"; q.seconds = 200;
    q.requestContext = [SGLyricsRequestContext new];
    SGLyricsPlusAsk(q, ^(SGLyricsResult *r) { deliveries++; });
    CHECK(heldTokenTasks.count == 1);
    TransportTask *first = heldTokenTasks.firstObject;
    [q.requestContext cancelRequests];
    CHECK(first.cancelled);
    completeHeldTaskAndDrain(first);
    CHECK(heldTokenTasks.count == 1 && deliveries == 0);

    // LrcLib: cancelling during /api/get suppresses /api/search.
    [heldTokenTasks removeAllObjects];
    deliveries = 0;
    q = [SGLyricsQuery new];
    q.title = @"Fixture"; q.artist = @"Singer"; q.seconds = 200;
    q.requestContext = [SGLyricsRequestContext new];
    SGLrcLibAsk(q, ^(SGLyricsResult *r) { deliveries++; });
    CHECK(heldTokenTasks.count == 1);
    first = heldTokenTasks.firstObject;
    [q.requestContext cancelRequests];
    CHECK(first.cancelled);
    completeHeldTaskAndDrain(first);
    CHECK(heldTokenTasks.count == 1 && deliveries == 0);

    // BiniLyrics: cancelling during lrc.red ISRC fetch suppresses searchByName.
    [heldTokenTasks removeAllObjects];
    deliveries = 0;
    fixtureISRC = @"CANCELISRC";
    q = [SGLyricsQuery new];
    q.trackID = @"1234567890123456789012"; q.title = @"Fixture"; q.artist = @"Singer"; q.seconds = 200;
    q.requestContext = [SGLyricsRequestContext new];
    SGBiniLyricsAsk(q, ^(SGLyricsResult *r) { deliveries++; });
    CHECK(heldTokenTasks.count == 1);
    first = heldTokenTasks.firstObject;
    [q.requestContext cancelRequests];
    CHECK(first.cancelled);
    completeHeldTaskAndDrain(first);
    CHECK(heldTokenTasks.count == 1 && deliveries == 0);
    fixtureISRC = nil;

    // NetEase: cancelling during cloudsearch/pc suppresses song/lyric/v1.
    [heldTokenTasks removeAllObjects];
    deliveries = 0;
    replyStatus = 200;
    reply = ^NSData *(NSURLRequest *request) {
        return json(@{@"code": @200, @"result": @{@"songs": @[
            @{@"id": @4, @"name": @"Fixture", @"duration": @200000, @"artists": @[@{@"name": @"Singer"}]}]}});
    };
    q = [SGLyricsQuery new];
    q.title = @"Fixture"; q.artist = @"Singer"; q.seconds = 200;
    q.requestContext = [SGLyricsRequestContext new];
    SGNetEaseAsk(q, ^(SGLyricsResult *r) { deliveries++; });
    CHECK(heldTokenTasks.count == 1);
    first = heldTokenTasks.firstObject;
    [q.requestContext cancelRequests];
    CHECK(first.cancelled);
    completeHeldTaskAndDrain(first);
    CHECK(heldTokenTasks.count == 1 && deliveries == 0);

    holdAllTasks = NO;
    heldTokenTasks = nil;
    puts("subrequest cancellation: LyricsPlus, LRCLIB, BiniLyrics and NetEase suppress chained children on cancel");
}

static void checkDefinitiveMissClassification(void) {
    SGLyricsResetHostRateLimits();
    // Generic HTML 404 is NEVER a definitive miss for LyricsPlus, Unison, or LRCLIB search.
    replyStatus = 404;
    reply = ^NSData *(NSURLRequest *request) {
        return [@"<html><body>404 Not Found</body></html>" dataUsingEncoding:NSUTF8StringEncoding];
    };
    SGLyricsRequestContext *lp = [SGLyricsRequestContext new];
    CHECK(!probeAnswer(SGLyricsPlusAsk, lp) && lp.failed && !lp.emptyNameSearch);
    SGLyricsRequestContext *un = [SGLyricsRequestContext new];
    CHECK(!probeAnswer(SGUnisonAsk, un) && un.failed && !un.emptyNameSearch);
    SGLyricsRequestContext *lrcSearch = [SGLyricsRequestContext new];
    CHECK(!probeAnswer(^(SGLyricsQuery *query, void (^done)(SGLyricsResult *)) {
        query.seconds = 0;
        SGLrcLibAsk(query, done);
    }, lrcSearch) && lrcSearch.failed && !lrcSearch.emptyNameSearch);

    // Exact /api/get 404 followed by well-formed empty [] on /api/search IS a definitive miss.
    reply = ^NSData *(NSURLRequest *request) {
        if ([request.URL.path isEqual:@"/api/get"]) { replyStatus = 404; return nil; }
        replyStatus = 200;
        return json(@[]);
    };
    SGLyricsRequestContext *lrcMiss = [SGLyricsRequestContext new];
    CHECK(!probeAnswer(SGLrcLibAsk, lrcMiss) && !lrcMiss.failed && lrcMiss.emptyNameSearch != nil);

    // Genie HTML error page (HTTP 200 without empty marker or list rows) and 404 on lyrics endpoint fail.
    replyStatus = 200;
    reply = ^NSData *(NSURLRequest *request) {
        return [@"<html><body>Service temporarily unavailable</body></html>" dataUsingEncoding:NSUTF8StringEncoding];
    };
    SGLyricsRequestContext *genieErr = [SGLyricsRequestContext new];
    CHECK(!probeAnswer(SGGenieAsk, genieErr) && genieErr.failed && !genieErr.emptyNameSearch);
    reply = ^NSData *(NSURLRequest *request) {
        if ([request.URL.host isEqual:@"www.genie.co.kr"]) {
            replyStatus = 200;
            return [@"<tr class='list' songid='7'><a class='title' title='Fixture'>Fixture</a><a class='artist'>Singer</a></tr>" dataUsingEncoding:NSUTF8StringEncoding];
        }
        replyStatus = 404;
        return [@"<html>Not Found</html>" dataUsingEncoding:NSUTF8StringEncoding];
    };
    SGLyricsRequestContext *genie404 = [SGLyricsRequestContext new];
    CHECK(!probeAnswer(SGGenieAsk, genie404) && genie404.failed);

    // S1-01: Bugs timed 404 + plain empty must fail (never definiteMiss); Bugs timed 200 empty + plain 200 empty confirms definiteMiss.
    reply = ^NSData *(NSURLRequest *request) {
        if ([request.URL.path hasSuffix:@"/getSearchList"]) {
            replyStatus = 200;
            return json(@{@"list": @[@{@"track_id": @9001, @"track_title": @"Fixture", @"len": @"3:20", @"artists": @[@{@"artist_nm": @"Singer"}]}]});
        }
        if ([request.URL.path containsString:@"/lyrics/T/"]) {
            replyStatus = 404;
            return [@"<html>Not Found</html>" dataUsingEncoding:NSUTF8StringEncoding];
        }
        replyStatus = 200;
        return json(@{@"lyrics": @""});
    };
    SGLyricsRequestContext *bugs404 = [SGLyricsRequestContext new];
    CHECK(!probeAnswer(SGBugsAsk, bugs404) && bugs404.failed && !bugs404.definiteMiss && !bugs404.emptyNameSearch);
    reply = ^NSData *(NSURLRequest *request) {
        replyStatus = 200;
        if ([request.URL.path hasSuffix:@"/getSearchList"]) {
            return json(@{@"list": @[@{@"track_id": @9002, @"track_title": @"Fixture", @"len": @"3:20", @"artists": @[@{@"artist_nm": @"Singer"}]}]});
        }
        return json(@{@"lyrics": @""});
    };
    SGLyricsRequestContext *bugsEmpty = [SGLyricsRequestContext new];
    CHECK(!probeAnswer(SGBugsAsk, bugsEmpty) && !bugsEmpty.failed && bugsEmpty.definiteMiss);

    // S1-01 (round 2): Bugs HTTP-200 error JSON (no "lyrics" field) fails and never confirms definiteMiss.
    for (NSNumber *errorOnTimed in @[@NO, @YES]) {
        reply = ^NSData *(NSURLRequest *request) {
            replyStatus = 200;
            if ([request.URL.path hasSuffix:@"/getSearchList"]) {
                return json(@{@"list": @[@{@"track_id": @9003, @"track_title": @"Fixture", @"len": @"3:20", @"artists": @[@{@"artist_nm": @"Singer"}]}]});
            }
            BOOL isTimed = [request.URL.path containsString:@"/lyrics/T/"];
            if (isTimed == errorOnTimed.boolValue) return json(@{@"error": @"service unavailable", @"ret_code": @(-1)});
            return json(@{@"lyrics": @""});
        };
        SGLyricsRequestContext *bugsErrJson = [SGLyricsRequestContext new];
        CHECK(!probeAnswer(SGBugsAsk, bugsErrJson) && bugsErrJson.failed && !bugsErrJson.definiteMiss && !bugsErrJson.emptyNameSearch);
    }

    // S1-01 (round 2): LrcLib pinned lookup generic HTML 404 and HTTP-200 error JSON fail; TrackNotFound JSON 404 confirms definiteMiss.
    replyStatus = 404;
    reply = ^NSData *(NSURLRequest *request) { return [@"<html><body>404 Not Found</body></html>" dataUsingEncoding:NSUTF8StringEncoding]; };
    SGLyricsRequestContext *pinHtml404 = [SGLyricsRequestContext new];
    __block BOOL pinDone = NO;
    SGLrcLibGetIDIn(pinHtml404, @42, ^(SGLyricsResult *r) { CHECK(!r); pinDone = YES; });
    waitFor(&pinDone);
    CHECK(pinHtml404.failed && !pinHtml404.definiteMiss);

    replyStatus = 200;
    reply = ^NSData *(NSURLRequest *request) { return json(@{@"error": @"upstream error"}); };
    SGLyricsRequestContext *pinErr200 = [SGLyricsRequestContext new];
    pinDone = NO;
    SGLrcLibGetIDIn(pinErr200, @42, ^(SGLyricsResult *r) { CHECK(!r); pinDone = YES; });
    waitFor(&pinDone);
    CHECK(pinErr200.failed && !pinErr200.definiteMiss);

    replyStatus = 404;
    reply = ^NSData *(NSURLRequest *request) {
        return json(@{@"statusCode": @404, @"name": @"TrackNotFound", @"message": @"Failed to find specified track"});
    };
    SGLyricsRequestContext *pinNotFound = [SGLyricsRequestContext new];
    pinDone = NO;
    SGLrcLibGetIDIn(pinNotFound, @42, ^(SGLyricsResult *r) { CHECK(!r); pinDone = YES; });
    waitFor(&pinDone);
    CHECK(!pinNotFound.failed && pinNotFound.definiteMiss);

    // S1-01 (round 3): Matching-ID record with nonempty unparseable syncedLyrics and no plainLyrics stays retryable;
    // matching-ID record with explicitly empty lyric fields confirms definiteMiss.
    replyStatus = 200;
    reply = ^NSData *(NSURLRequest *request) {
        return json(@{@"id": @42, @"syncedLyrics": @"unparseable-without-stamps", @"plainLyrics": NSNull.null, @"instrumental": @NO});
    };
    SGLyricsRequestContext *pinUnparseable = [SGLyricsRequestContext new];
    pinDone = NO;
    SGLrcLibGetIDIn(pinUnparseable, @42, ^(SGLyricsResult *r) { CHECK(!r); pinDone = YES; });
    waitFor(&pinDone);
    CHECK(pinUnparseable.failed && !pinUnparseable.definiteMiss);

    reply = ^NSData *(NSURLRequest *request) {
        return json(@{@"id": @42, @"syncedLyrics": NSNull.null, @"plainLyrics": @"", @"instrumental": @NO});
    };
    SGLyricsRequestContext *pinEmptyFields = [SGLyricsRequestContext new];
    pinDone = NO;
    SGLrcLibGetIDIn(pinEmptyFields, @42, ^(SGLyricsResult *r) { CHECK(!r); pinDone = YES; });
    waitFor(&pinDone);
    CHECK(!pinEmptyFields.failed && pinEmptyFields.definiteMiss);

    // Round 2 regression: Musixmatch HTTP-200 with empty macro_calls (or matcher-only without lyrics subcalls)
    // is neither definiteMiss nor cached in sg_kept — the same track remains retryable.
    [probeDefaults setObject:@"fixture-token" forKey:@"spotifyglass.musixmatch.token"];
    for (NSNumber *emptyMacro in @[@YES, @NO]) {
        __block NSUInteger macroHits = 0;
        NSString *mxmTrack = [@"mxm-empty-" stringByAppendingString:NSUUID.UUID.UUIDString];
        replyStatus = 200;
        reply = ^NSData *(NSURLRequest *request) {
            macroHits++;
            if (macroHits == 1) {
                NSDictionary *calls = emptyMacro.boolValue ? @{} : @{
                    @"matcher.track.get": @{@"message": @{@"header": @{@"status_code": @200}, @"body": @{@"track": @{@"track_name": @"Fixture"}}}}
                };
                return json(@{@"message": @{@"header": @{@"status_code": @200}, @"body": @{@"macro_calls": calls}}});
            }
            return json(@{@"message": @{@"header": @{@"status_code": @200}, @"body": @{@"macro_calls": @{
                @"matcher.track.get": @{@"message": @{@"header": @{@"status_code": @200}, @"body": @{@"track": @{@"track_name": @"Fixture"}}}},
                @"track.lyrics.get": @{@"message": @{@"header": @{@"status_code": @200}, @"body": @{@"lyrics": @{@"lyrics_body": @"Retried line"}}}}
            }}}});
        };
        SGLyricsRequestContext *mxm1 = [SGLyricsRequestContext new];
        SGLyricsResult *r1 = probeAnswer(^(SGLyricsQuery *query, void (^done)(SGLyricsResult *)) {
            query.trackID = mxmTrack;
            SGMusixmatchAsk(query, done);
        }, mxm1);
        CHECK(!r1.karaokeLines.count && !mxm1.definiteMiss && macroHits == 1);
        if (emptyMacro.boolValue) CHECK(mxm1.failed);
        CHECK(!sg_kept[mxmTrack]);
        SGLyricsRequestContext *mxm2 = [SGLyricsRequestContext new];
        SGLyricsResult *r2 = probeAnswer(^(SGLyricsQuery *query, void (^done)(SGLyricsResult *)) {
            query.trackID = mxmTrack;
            SGMusixmatchAsk(query, done);
        }, mxm2);
        CHECK(macroHits == 2 && [SGKaraokeLineText(r2.karaokeLines.firstObject) isEqual:@"Retried line"]);
    }

    replyStatus = 200;
    puts("definitive miss classification: generic/HTML 404s and error pages fail; well-formed misses remain misses");
}

static void checkRound1TransportRegressions(void) {
    SGLyricsResetHostRateLimits();
    Method sharedApp = class_getClassMethod(UIApplication.class, @selector(sharedApplication));
    IMP originalSharedApp = method_setImplementation(sharedApp, (IMP)transportSharedApplication);
    transportApp = [TransportApp new];
    transportApp.applicationState = UIApplicationStateActive;
    transportApp.requireMainThread = YES;
    [NSNotificationCenter.defaultCenter postNotificationName:UIApplicationDidBecomeActiveNotification object:nil];

    // S1-02: Known-down path blocks foreground sends (shared transport, Musixmatch, NetEase, BiniLyrics ISRC)
    // and mid-chain LyricsPlus mirror failover after connectivity drops between mirrors.
    __block NSUInteger sends = 0;
    replyStatus = 200;
    reply = ^NSData *(NSURLRequest *request) { sends++; return nil; };
    fixturePathBlocked = YES;
    isrcLookups = 0;
    [probeDefaults setObject:@"fixture-token" forKey:@"spotifyglass.musixmatch.token"];
    SGLyricsRequestContext *uDown = [SGLyricsRequestContext new];
    CHECK(!probeAnswer(SGUnisonAsk, uDown) && uDown.failed && !uDown.definiteMiss && sends == 0);
    SGLyricsRequestContext *mDown = [SGLyricsRequestContext new];
    CHECK(!probeAnswer(SGMusixmatchAsk, mDown) && mDown.failed && !mDown.definiteMiss && sends == 0);
    SGLyricsRequestContext *nDown = [SGLyricsRequestContext new];
    CHECK(!probeAnswer(SGNetEaseAsk, nDown) && nDown.failed && !nDown.definiteMiss && sends == 0);
    SGLyricsRequestContext *bDown = [SGLyricsRequestContext new];
    CHECK(!probeAnswer(^(SGLyricsQuery *query, void (^done)(SGLyricsResult *)) {
        query.trackID = @"1234567890123456789012";
        SGBiniLyricsAsk(query, done);
    }, bDown) && bDown.failed && !bDown.definiteMiss && sends == 0 && isrcLookups == 0);

    fixturePathBlocked = NO;
    __block NSUInteger m1Hits = 0, m2Hits = 0;
    reply = ^NSData *(NSURLRequest *request) {
        if ([request.URL.host isEqual:@"lyricsplus.prjktla.my.id"]) {
            m1Hits++;
            replyStatus = 404;
            fixturePathBlocked = YES;
            return json(@{@"error": @{@"status": @404}, @"processingTime": @{@"sourcesStatus": @{@"qq": @{@"status": @"RTO"}}}});
        }
        m2Hits++;
        replyStatus = 200;
        return nil;
    };
    SGLyricsRequestContext *lpDrop = [SGLyricsRequestContext new];
    CHECK(!probeAnswer(SGLyricsPlusAsk, lpDrop) && lpDrop.failed && m1Hits == 1 && m2Hits == 0);
    fixturePathBlocked = NO;

    // S1-06: Translation cancellation during matcher.track.get and page 1 suppresses follow-up requests and cache;
    // multi-subscriber detach preserves survivor; 429 records apic-appmobile.musixmatch.com in host cooldown.
    [probeDefaults setObject:@"fixture-token" forKey:@"spotifyglass.musixmatch.token"];
    heldTokenTasks = [NSMutableArray array];
    holdAllTasks = YES;
    NSString *trCancelMatcher = [@"trm-" stringByAppendingString:NSUUID.UUID.UUIDString];
    __block NSUInteger trDeliveries = 0;
    replyStatus = 200;
    reply = ^NSData *(NSURLRequest *request) {
        if ([request.URL.path hasSuffix:@"matcher.track.get"]) {
            return json(@{@"message": @{@"header": @{@"status_code": @200}, @"body": @{@"track": @{@"commontrack_id": @4441}}}});
        }
        return json(@{@"message": @{@"header": @{@"status_code": @200}, @"body": @{@"translations_list": @[
            @{@"translation": @{@"snippet": @"Hello", @"description": @"Hola"}}]}}});
    };
    SGLyricsRequestContext *tCtx1 = [SGLyricsRequestContext new];
    SGMusixmatchTranslationsIn(tCtx1, trCancelMatcher, @"es", ^(NSDictionary *byLine) { trDeliveries++; });
    CHECK(heldTokenTasks.count == 1 && [((TransportTask *)heldTokenTasks.firstObject).originalRequest.URL.path hasSuffix:@"matcher.track.get"]);
    TransportTask *matcherTask = heldTokenTasks.firstObject;
    [tCtx1 cancelRequests];
    CHECK(matcherTask.cancelled);
    completeHeldTaskAndDrain(matcherTask);
    CHECK(heldTokenTasks.count == 1 && trDeliveries == 0);
    // Cache was not populated by cancelled matcher: a fresh request still starts matcher.track.get.
    [heldTokenTasks removeAllObjects];
    SGLyricsRequestContext *tCtx2 = [SGLyricsRequestContext new];
    SGMusixmatchTranslationsIn(tCtx2, trCancelMatcher, @"es", ^(NSDictionary *byLine) { trDeliveries++; });
    CHECK(heldTokenTasks.count == 1);
    [tCtx2 cancelRequests];
    completeHeldTaskAndDrain(heldTokenTasks.firstObject);
    [heldTokenTasks removeAllObjects];

    // Cancel during page 1 (>=20 lines would trigger page 2): page 2 never starts and cache stays empty.
    NSString *trCancelPage = [@"trp-" stringByAppendingString:NSUUID.UUID.UUIDString];
    sg_commontracks[trCancelPage] = @"5551";
    NSMutableArray *twenty = [NSMutableArray array];
    for (NSUInteger i = 0; i < 20; i++) {
        [twenty addObject:@{@"translation": @{@"snippet": [NSString stringWithFormat:@"Line %lu", (unsigned long)i],
                                              @"description": [NSString stringWithFormat:@"Linea %lu", (unsigned long)i]}}];
    }
    reply = ^NSData *(NSURLRequest *request) {
        return json(@{@"message": @{@"header": @{@"status_code": @200}, @"body": @{@"translations_list": twenty}}});
    };
    SGLyricsRequestContext *pCtx = [SGLyricsRequestContext new];
    SGMusixmatchTranslationsIn(pCtx, trCancelPage, @"es", ^(NSDictionary *byLine) { trDeliveries++; });
    CHECK(heldTokenTasks.count == 1 && [((TransportTask *)heldTokenTasks.firstObject).originalRequest.URL.path hasSuffix:@"crowd.track.translations.get"]);
    TransportTask *page1Task = heldTokenTasks.firstObject;
    [pCtx cancelRequests];
    CHECK(page1Task.cancelled);
    completeHeldTaskAndDrain(page1Task);
    CHECK(heldTokenTasks.count == 1 && trDeliveries == 0 && !sg_translations[[trCancelPage stringByAppendingString:@"|es"]]);
    [heldTokenTasks removeAllObjects];

    // Multi-subscriber detach keeps survivor alive until completion.
    NSString *trShared = [@"trs-" stringByAppendingString:NSUUID.UUID.UUIDString];
    sg_commontracks[trShared] = @"5552";
    reply = ^NSData *(NSURLRequest *request) {
        return json(@{@"message": @{@"header": @{@"status_code": @200}, @"body": @{@"translations_list": @[
            @{@"translation": @{@"snippet": @"Hello", @"description": @"Hola"}}]}}});
    };
    __block NSDictionary *survivorReply = nil;
    SGLyricsRequestContext *subDrop = [SGLyricsRequestContext new], *subKeep = [SGLyricsRequestContext new];
    SGMusixmatchTranslationsIn(subDrop, trShared, @"es", ^(NSDictionary *byLine) { CHECK(NO); });
    SGMusixmatchTranslationsIn(subKeep, trShared, @"es", ^(NSDictionary *byLine) { survivorReply = byLine; });
    CHECK(heldTokenTasks.count == 1);
    TransportTask *sharedTask = heldTokenTasks.firstObject;
    [subDrop cancelRequests];
    CHECK(!sharedTask.cancelled);
    completeHeldTaskAndDrain(sharedTask);
    CHECK([survivorReply[@"hello"] isEqual:@"Hola"]);
    holdAllTasks = NO;
    heldTokenTasks = nil;

    // HTTP 429 on translation page records apic-appmobile.musixmatch.com cooldown and skips cache.
    SGLyricsResetHostRateLimits();
    NSString *tr429 = [@"tr429-" stringByAppendingString:NSUUID.UUID.UUIDString];
    sg_commontracks[tr429] = @"5553";
    replyStatus = 429;
    reply = ^NSData *(NSURLRequest *request) { return nil; };
    __block BOOL tr429Done = NO;
    SGLyricsRequestContext *c429 = [SGLyricsRequestContext new];
    SGMusixmatchTranslationsIn(c429, tr429, @"es", ^(NSDictionary *byLine) { CHECK(!byLine); tr429Done = YES; });
    waitFor(&tr429Done);
    CHECK(SGLyricsHostRateLimitUntil(@"apic-appmobile.musixmatch.com") > 0 && c429.rateLimitUntil > 0);
    CHECK(!sg_translations[[tr429 stringByAppendingString:@"|es"]]);

    // S1-07: Foreground token.get 429 preserves token-refusal pause; background 429 uses host cooldown only.
    SGLyricsResetHostRateLimits();
    sg_tokenRefused = nil;
    [probeDefaults removeObjectForKey:@"spotifyglass.musixmatch.token"];
    transportApp.applicationState = UIApplicationStateActive;
    [NSNotificationCenter.defaultCenter postNotificationName:UIApplicationDidBecomeActiveNotification object:nil];
    __block NSUInteger tokenHits = 0;
    replyStatus = 429;
    reply = ^NSData *(NSURLRequest *request) {
        if ([request.URL.path hasSuffix:@"token.get"]) tokenHits++;
        return nil;
    };
    SGLyricsRequestContext *fgTok1 = [SGLyricsRequestContext new];
    CHECK(!probeAnswer(SGMusixmatchAsk, fgTok1) && fgTok1.failed && tokenHits == 1 && sg_tokenRefused != nil);
    SGLyricsRequestContext *fgTok2 = [SGLyricsRequestContext new];
    CHECK(!probeAnswer(SGMusixmatchAsk, fgTok2) && fgTok2.failed && tokenHits == 1);

    // Background token.get 429 relies on host cooldown without poisoning foreground token-refusal backoff.
    SGLyricsResetHostRateLimits();
    sg_tokenRefused = nil;
    transportApp.applicationState = UIApplicationStateBackground;
    [NSNotificationCenter.defaultCenter postNotificationName:UIApplicationDidEnterBackgroundNotification object:nil];
    SGLyricsRequestContext *bgTok1 = [SGLyricsRequestContext new];
    CHECK(!probeAnswer(SGMusixmatchAsk, bgTok1) && bgTok1.failed && tokenHits == 2 && sg_tokenRefused == nil);
    SGLyricsRequestContext *bgTok2 = [SGLyricsRequestContext new];
    CHECK(!probeAnswer(SGMusixmatchAsk, bgTok2) && bgTok2.failed && bgTok2.rateLimitUntil > 0 && tokenHits == 2);
    transportApp.applicationState = UIApplicationStateActive;
    [NSNotificationCenter.defaultCenter postNotificationName:UIApplicationDidBecomeActiveNotification object:nil];
    SGLyricsRequestContext *fgRetry = [SGLyricsRequestContext new];
    CHECK(!probeAnswer(SGMusixmatchAsk, fgRetry) && tokenHits == 3);
    sg_tokenRefused = nil;

    // Cross N4: Off-main calls to host cooldown and path gate never touch UIApplication.applicationState.
    SGLyricsResetHostRateLimits();
    NSURL *offMainURL = [NSURL URLWithString:@"https://offmain.example/lyrics"];
    NSHTTPURLResponse *offMain429 = [[NSHTTPURLResponse alloc] initWithURL:offMainURL statusCode:429 HTTPVersion:@"HTTP/2" headerFields:@{@"Retry-After": @"30"}];
    [[SGLyricsRequestContext new] noteResponse:offMain429 error:nil];
    transportApp.applicationState = UIApplicationStateBackground;
    [NSNotificationCenter.defaultCenter postNotificationName:UIApplicationDidEnterBackgroundNotification object:nil];
    fixturePathBlocked = YES;
    dispatch_semaphore_t offDone = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        CHECK(!NSThread.isMainThread);
        CHECK(SGLyricsHostCooldownActive(@"offmain.example", NO));
        CHECK(!SGLyricsHostCooldownActive(@"offmain.example", YES));
        SGLyricsRequestContext *offCtx = [SGLyricsRequestContext new];
        CHECK(SGLyricsSkipRateLimitedHost(offCtx, offMainURL) && offCtx.failed && offCtx.rateLimitUntil > 0);
        CHECK(SGLyricsRemotePathBlocked());
        dispatch_semaphore_signal(offDone);
    });
    CHECK(dispatch_semaphore_wait(offDone, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC)) == 0);
    transportApp.applicationState = UIApplicationStateActive;
    [NSNotificationCenter.defaultCenter postNotificationName:UIApplicationDidBecomeActiveNotification object:nil];
    fixturePathBlocked = NO;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        CHECK(!NSThread.isMainThread);
        CHECK(!SGLyricsHostCooldownActive(@"offmain.example", NO));
        SGLyricsRequestContext *offCtx2 = [SGLyricsRequestContext new];
        CHECK(!SGLyricsSkipRateLimitedHost(offCtx2, offMainURL) && !offCtx2.failed);
        CHECK(!SGLyricsRemotePathBlocked());
        dispatch_semaphore_signal(offDone);
    });
    CHECK(dispatch_semaphore_wait(offDone, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC)) == 0);

    replyStatus = 200;
    SGLyricsResetHostRateLimits();
    transportApp = nil;
    method_setImplementation(sharedApp, originalSharedApp);
    puts("round 1 transport regressions: Bugs 404, send-time path gate, translation cancel/429, fg token backoff and off-main safety passed");
}

static NSData *alsongSearchXML(NSArray<NSDictionary *> *items) {
    if (!items.count) {
        return [@"<?xml version=\"1.0\" encoding=\"utf-8\"?>"
                @"<soap:Envelope xmlns:soap=\"http://schemas.xmlsoap.org/soap/envelope/\">"
                @"<soap:Body><GetResembleLyricList2Response xmlns=\"ALSongWebServer\" /></soap:Body></soap:Envelope>"
                dataUsingEncoding:NSUTF8StringEncoding];
    }
    NSMutableString *xml = [NSMutableString stringWithString:
        @"<?xml version=\"1.0\" encoding=\"utf-8\"?>"
        @"<soap:Envelope xmlns:soap=\"http://schemas.xmlsoap.org/soap/envelope/\">"
        @"<soap:Body><GetResembleLyricList2Response xmlns=\"ALSongWebServer\"><GetResembleLyricList2Result>"];
    for (NSDictionary *item in items) {
        [xml appendFormat:@"<ST_SEARCHLYRIC_LIST><lyricID>%@</lyricID><title>%@</title><artist>%@</artist><album>%@</album></ST_SEARCHLYRIC_LIST>",
            item[@"id"], item[@"title"] ?: @"", item[@"artist"] ?: @"", item[@"album"] ?: @""];
    }
    [xml appendString:@"</GetResembleLyricList2Result></GetResembleLyricList2Response></soap:Body></soap:Envelope>"];
    return [xml dataUsingEncoding:NSUTF8StringEncoding];
}

static NSData *alsongLyricXML(NSString *lyric) {
    if (!lyric) {
        return [@"<?xml version=\"1.0\" encoding=\"utf-8\"?>"
                @"<soap:Envelope xmlns:soap=\"http://schemas.xmlsoap.org/soap/envelope/\">"
                @"<soap:Body><GetLyricByID2Response xmlns=\"ALSongWebServer\">"
                @"<GetLyricByID2Result>true</GetLyricByID2Result>"
                @"<output><lyricID>0</lyricID><title /></output>"
                @"</GetLyricByID2Response></soap:Body></soap:Envelope>"
                dataUsingEncoding:NSUTF8StringEncoding];
    }
    BOOL empty = !lyric.length;
    NSString *lyricTag = empty ? @"<lyric />" : [NSString stringWithFormat:@"<lyric><![CDATA[%@]]></lyric>", lyric];
    return [[NSString stringWithFormat:
        @"<?xml version=\"1.0\" encoding=\"utf-8\"?>"
        @"<soap:Envelope xmlns:soap=\"http://schemas.xmlsoap.org/soap/envelope/\">"
        @"<soap:Body><GetLyricByID2Response xmlns=\"ALSongWebServer\">"
        @"<GetLyricByID2Result>%@</GetLyricByID2Result>"
        @"<output><lyricID>%@</lyricID><title>%@</title>%@<artist /><album /></output>"
        @"</GetLyricByID2Response></soap:Body></soap:Envelope>",
        empty ? @"false" : @"true", empty ? @"" : @"1", empty ? @"" : @"Fixture", lyricTag]
        dataUsingEncoding:NSUTF8StringEncoding];
}

static void checkAlsongTransport(void) {
    SGLyricsResetHostRateLimits();
    Method sharedApp = class_getClassMethod(UIApplication.class, @selector(sharedApplication));
    IMP originalSharedApp = method_setImplementation(sharedApp, (IMP)transportSharedApplication);
    transportApp = [TransportApp new];
    transportApp.applicationState = UIApplicationStateActive;

    // 1. SGLyricsProviderURLAllowed strict HTTP scoping: only lyrics.alsong.co.kr on port 80.
    CHECK(SGLyricsProviderURLAllowed([NSURL URLWithString:@"http://lyrics.alsong.co.kr/alsongwebservice/service1.asmx"]));
    CHECK(SGLyricsProviderURLAllowed([NSURL URLWithString:@"http://lyrics.alsong.co.kr:80/alsongwebservice/service1.asmx"]));
    CHECK(!SGLyricsProviderURLAllowed([NSURL URLWithString:@"http://lyrics.alsong.co.kr:8080/alsongwebservice/service1.asmx"]));
    CHECK(!SGLyricsProviderURLAllowed([NSURL URLWithString:@"http://user@lyrics.alsong.co.kr/alsongwebservice/service1.asmx"]));
    CHECK(!SGLyricsProviderURLAllowed([NSURL URLWithString:@"http://lrclib.net/api/get/1"]));
    CHECK(!SGLyricsProviderURLAllowed([NSURL URLWithString:@"http://itunes.apple.com/search?term=a"]));
    CHECK(SGLyricsProviderURLAllowed([NSURL URLWithString:@"https://itunes.apple.com/search?term=a"]));

    // 2. HTTP 200 with nil data never crashes (ALSong XML & iTunes JSON) and fails ALSong cleanly.
    replyStatus = 200;
    replyError = nil;
    reply = ^NSData *(NSURLRequest *request) { return nil; };
    SGLyricsRequestContext *nilCtx = [SGLyricsRequestContext new];
    CHECK(!probeAnswer(SGAlsongAsk, nilCtx) && nilCtx.failed && !nilCtx.emptyNameSearch && !nilCtx.definiteMiss);
    // Also exercise HTTP 200 nil data specifically on iTunes lookup after valid empty ALSong search.
    __block NSUInteger itunesHits = 0;
    reply = ^NSData *(NSURLRequest *request) {
        if ([request.URL.host isEqualToString:@"itunes.apple.com"]) { itunesHits++; replyStatus = 200; return nil; }
        replyStatus = 200;
        return alsongSearchXML(@[]);
    };
    SGLyricsRequestContext *itunesNilCtx = [SGLyricsRequestContext new];
    CHECK(!probeAnswer(SGAlsongAsk, itunesNilCtx) && itunesHits > 0 && !itunesNilCtx.failed && itunesNilCtx.emptyNameSearch != nil);

    // 3. Both namespaces failing (404 / malformed XML) sets failed without emptyNameSearch.
    for (NSNumber *mode in @[@0, @1]) {
        __block NSUInteger attempts = 0;
        reply = ^NSData *(NSURLRequest *request) {
            attempts++;
            if (mode.integerValue == 0) { replyStatus = 404; return [@"<html>404</html>" dataUsingEncoding:NSUTF8StringEncoding]; }
            replyStatus = 200; return [@"<not-soap/>" dataUsingEncoding:NSUTF8StringEncoding];
        };
        SGLyricsRequestContext *ctx = [SGLyricsRequestContext new];
        SGLyricsQuery *q = [SGLyricsQuery new];
        q.title = @"Fixture"; q.artist = @""; q.seconds = 180; q.requestContext = ctx;
        __block BOOL done = NO;
        __block SGLyricsResult *got = nil;
        SGAlsongAsk(q, ^(SGLyricsResult *r) { got = r; done = YES; });
        waitFor(&done);
        CHECK(!got && attempts == 2 && ctx.failed && !ctx.emptyNameSearch && !ctx.definiteMiss);
    }

    // 4. Namespace-0 429 is discarded when namespace-1 succeeds; both namespaces 429 propagates rateLimitUntil.
    reply = ^NSData *(NSURLRequest *request) {
        NSString *soapAction = [request valueForHTTPHeaderField:@"SOAPAction"];
        if ([soapAction hasPrefix:@"ALSongWebServer/"]) { replyStatus = 429; return [@"slow down" dataUsingEncoding:NSUTF8StringEncoding]; }
        replyStatus = 200;
        if ([soapAction hasSuffix:@"/GetResembleLyricList2"]) return alsongSearchXML(@[@{@"id": @"1", @"title": @"Fixture", @"artist": @"Singer"}]);
        return alsongLyricXML(@"[00:01.00]NS1 wins");
    };
    SGLyricsRequestContext *ns1Ctx = [SGLyricsRequestContext new];
    SGLyricsResult *ns1Res = probeAnswer(SGAlsongAsk, ns1Ctx);
    CHECK(ns1Res && !ns1Ctx.failed && ns1Ctx.rateLimitUntil == 0 && [SGKaraokeLineText(ns1Res.karaokeLines.firstObject) isEqualToString:@"NS1 wins"]);

    reply = ^NSData *(NSURLRequest *request) { replyStatus = 429; return [@"slow down" dataUsingEncoding:NSUTF8StringEncoding]; };
    SGLyricsRequestContext *both429 = [SGLyricsRequestContext new];
    CHECK(!probeAnswer(SGAlsongAsk, both429) && both429.failed && both429.rateLimitUntil > 0 && !both429.emptyNameSearch);
    SGLyricsResetHostRateLimits();

    // 5. iTunes 429/500 never taints parent failed or rateLimitUntil.
    itunesHits = 0;
    reply = ^NSData *(NSURLRequest *request) {
        if ([request.URL.host isEqualToString:@"itunes.apple.com"]) { itunesHits++; replyStatus = 429; return [@"rate limited" dataUsingEncoding:NSUTF8StringEncoding]; }
        replyStatus = 200;
        return alsongSearchXML(@[]);
    };
    SGLyricsRequestContext *itunes429Ctx = [SGLyricsRequestContext new];
    CHECK(!probeAnswer(SGAlsongAsk, itunes429Ctx) && itunesHits > 0 && !itunes429Ctx.failed && itunes429Ctx.rateLimitUntil == 0 && itunes429Ctx.emptyNameSearch != nil);
    SGLyricsResetHostRateLimits();

    // 6. Mixed error + valid empty in both orders is temporary; usable sheet after search error wins untainted.
    // Order A: (title, artist) fails -> (title, @"") valid empty => failed && !emptyNameSearch.
    reply = ^NSData *(NSURLRequest *request) {
        NSString *body = [[NSString alloc] initWithData:request.HTTPBody encoding:NSUTF8StringEncoding];
        if ([body containsString:@"<artist><![CDATA[Singer]]></artist>"]) { replyStatus = 500; return [@"err" dataUsingEncoding:NSUTF8StringEncoding]; }
        replyStatus = 200;
        return alsongSearchXML(@[]);
    };
    SGLyricsRequestContext *mixA = [SGLyricsRequestContext new];
    CHECK(!probeAnswer(SGAlsongAsk, mixA) && mixA.failed && !mixA.emptyNameSearch);

    // Order B: (title, artist) valid empty -> (title, @"") fails => failed && !emptyNameSearch.
    reply = ^NSData *(NSURLRequest *request) {
        NSString *body = [[NSString alloc] initWithData:request.HTTPBody encoding:NSUTF8StringEncoding];
        if ([body containsString:@"<artist><![CDATA[Singer]]></artist>"]) { replyStatus = 200; return alsongSearchXML(@[]); }
        replyStatus = 500;
        return [@"err" dataUsingEncoding:NSUTF8StringEncoding];
    };
    SGLyricsRequestContext *mixB = [SGLyricsRequestContext new];
    CHECK(!probeAnswer(SGAlsongAsk, mixB) && mixB.failed && !mixB.emptyNameSearch);

    // Order C: (title, artist) fails -> (title, @"") returns usable sheet => sheet wins with !failed.
    reply = ^NSData *(NSURLRequest *request) {
        NSString *soapAction = [request valueForHTTPHeaderField:@"SOAPAction"];
        NSString *body = [[NSString alloc] initWithData:request.HTTPBody encoding:NSUTF8StringEncoding];
        if ([soapAction hasSuffix:@"/GetResembleLyricList2"] && [body containsString:@"<artist><![CDATA[Singer]]></artist>"]) {
            replyStatus = 500; return [@"err" dataUsingEncoding:NSUTF8StringEncoding];
        }
        replyStatus = 200;
        if ([soapAction hasSuffix:@"/GetResembleLyricList2"]) return alsongSearchXML(@[@{@"id": @"7", @"title": @"Fixture", @"artist": @"Other"}]);
        return alsongLyricXML(@"[00:01.00]Title only wins");
    };
    SGLyricsRequestContext *mixC = [SGLyricsRequestContext new];
    SGLyricsResult *mixCRes = probeAnswer(SGAlsongAsk, mixC);
    CHECK(mixCRes && !mixC.failed && [SGKaraokeLineText(mixCRes.karaokeLines.firstObject) isEqualToString:@"Title only wins"]);

    // 7. Non-empty search with empty candidates sets definiteMiss (not emptyNameSearch); empty candidate cannot mask transport failure.
    reply = ^NSData *(NSURLRequest *request) {
        replyStatus = 200;
        NSString *soapAction = [request valueForHTTPHeaderField:@"SOAPAction"];
        if ([soapAction hasSuffix:@"/GetResembleLyricList2"])
            return alsongSearchXML(@[@{@"id": @"1", @"title": @"Fixture", @"artist": @"Singer"}, @{@"id": @"2", @"title": @"Fixture", @"artist": @"Singer"}]);
        return alsongLyricXML(@"");
    };
    SGLyricsRequestContext *defMiss = [SGLyricsRequestContext new];
    CHECK(!probeAnswer(SGAlsongAsk, defMiss) && !defMiss.failed && defMiss.definiteMiss && !defMiss.emptyNameSearch);

    reply = ^NSData *(NSURLRequest *request) {
        NSString *soapAction = [request valueForHTTPHeaderField:@"SOAPAction"];
        NSString *body = [[NSString alloc] initWithData:request.HTTPBody encoding:NSUTF8StringEncoding];
        if ([soapAction hasSuffix:@"/GetResembleLyricList2"]) {
            replyStatus = 200;
            return alsongSearchXML(@[@{@"id": @"1", @"title": @"Fixture", @"artist": @"Singer"}, @{@"id": @"2", @"title": @"Fixture", @"artist": @"Singer"}]);
        }
        if ([body containsString:@"<![CDATA[1]]>"]) { replyStatus = 200; return alsongLyricXML(@""); }
        replyStatus = 500; return [@"err" dataUsingEncoding:NSUTF8StringEncoding];
    };
    SGLyricsRequestContext *maskedFail = [SGLyricsRequestContext new];
    CHECK(!probeAnswer(SGAlsongAsk, maskedFail) && maskedFail.failed && !maskedFail.definiteMiss && !maskedFail.emptyNameSearch);

    // R2: Malformed search payload inside GetResembleLyricList2Result fails over to ns-1 instead of empty.
    __block NSUInteger nsAttempts = 0;
    reply = ^NSData *(NSURLRequest *request) {
        replyStatus = 200;
        NSString *soapAction = [request valueForHTTPHeaderField:@"SOAPAction"];
        if ([soapAction hasSuffix:@"/GetResembleLyricList2"]) {
            nsAttempts++;
            if ([soapAction hasPrefix:@"ALSongWebServer/"]) {
                return [@"<?xml version=\"1.0\" encoding=\"utf-8\"?><soap:Envelope xmlns:soap=\"http://schemas.xmlsoap.org/soap/envelope/\"><soap:Body><GetResembleLyricList2Response xmlns=\"ALSongWebServer\"><GetResembleLyricList2Result><error>bad</error></GetResembleLyricList2Result></GetResembleLyricList2Response></soap:Body></soap:Envelope>" dataUsingEncoding:NSUTF8StringEncoding];
            }
            return alsongSearchXML(@[@{@"id": @"1", @"title": @"Fixture", @"artist": @"Singer"}]);
        }
        return alsongLyricXML(@"[00:01.00]NS1 recovered");
    };
    SGLyricsRequestContext *r2Failover = [SGLyricsRequestContext new];
    SGLyricsResult *r2Res = probeAnswer(SGAlsongAsk, r2Failover);
    CHECK(r2Res && nsAttempts == 2 && !r2Failover.failed && [SGKaraokeLineText(r2Res.karaokeLines.firstObject) isEqualToString:@"NS1 recovered"]);

    // R3: Nonempty undecodable candidate or >3 candidates (unexamined remain) must NOT confirm definiteMiss.
    reply = ^NSData *(NSURLRequest *request) {
        replyStatus = 200;
        NSString *soapAction = [request valueForHTTPHeaderField:@"SOAPAction"];
        NSString *body = [[NSString alloc] initWithData:request.HTTPBody encoding:NSUTF8StringEncoding];
        if ([soapAction hasSuffix:@"/GetResembleLyricList2"])
            return alsongSearchXML(@[@{@"id": @"1", @"title": @"Fixture", @"artist": @"Singer"}, @{@"id": @"2", @"title": @"Fixture", @"artist": @"Singer"}]);
        return [body containsString:@"<![CDATA[1]]>"] ? alsongLyricXML(@"") : alsongLyricXML(@"plain untimed text");
    };
    SGLyricsRequestContext *undecMiss = [SGLyricsRequestContext new];
    CHECK(!probeAnswer(SGAlsongAsk, undecMiss) && !undecMiss.failed && !undecMiss.definiteMiss && !undecMiss.emptyNameSearch);

    __block NSUInteger fourFetchCount = 0;
    reply = ^NSData *(NSURLRequest *request) {
        replyStatus = 200;
        NSString *soapAction = [request valueForHTTPHeaderField:@"SOAPAction"];
        if ([soapAction hasSuffix:@"/GetResembleLyricList2"]) {
            return alsongSearchXML(@[
                @{@"id": @"1", @"title": @"Fixture", @"artist": @"Singer"},
                @{@"id": @"2", @"title": @"Fixture", @"artist": @"Singer"},
                @{@"id": @"3", @"title": @"Fixture", @"artist": @"Singer"},
                @{@"id": @"4", @"title": @"Fixture", @"artist": @"Singer"},
            ]);
        }
        fourFetchCount++;
        return alsongLyricXML(@"");
    };
    SGLyricsRequestContext *unexaminedMiss = [SGLyricsRequestContext new];
    CHECK(!probeAnswer(SGAlsongAsk, unexaminedMiss) && fourFetchCount == 3 && !unexaminedMiss.failed && !unexaminedMiss.definiteMiss && !unexaminedMiss.emptyNameSearch);

    // R4: Title-only returning rows all rejected by matching does NOT trigger iTunes or emptyNameSearch.
    itunesHits = 0;
    reply = ^NSData *(NSURLRequest *request) {
        replyStatus = 200;
        if ([request.URL.host isEqualToString:@"itunes.apple.com"]) { itunesHits++; return json(@{@"results": @[]}); }
        NSString *body = [[NSString alloc] initWithData:request.HTTPBody encoding:NSUTF8StringEncoding];
        if ([body containsString:@"<artist><![CDATA[Singer]]></artist>"]) return alsongSearchXML(@[]);
        return alsongSearchXML(@[@{@"id": @"91", @"title": @"Completely Unrelated", @"artist": @"Other"}]);
    };
    SGLyricsRequestContext *rejectedRows = [SGLyricsRequestContext new];
    CHECK(!probeAnswer(SGAlsongAsk, rejectedRows) && itunesHits == 0 && !rejectedRows.failed && !rejectedRows.emptyNameSearch && rejectedRows.definiteMiss);

    // 8. Bare-title continuation searches by name without repeating iTunes.
    itunesHits = 0;
    reply = ^NSData *(NSURLRequest *request) {
        replyStatus = 200;
        if ([request.URL.host isEqualToString:@"itunes.apple.com"]) { itunesHits++; return json(@{@"results": @[]}); }
        return alsongSearchXML(@[]);
    };
    SGLyricsRequestContext *bareCtx = [SGLyricsRequestContext new];
    CHECK(!probeAnswer(SGAlsongAsk, bareCtx) && itunesHits > 0 && bareCtx.emptyNameSearch != nil);
    NSUInteger itunesBeforeBare = itunesHits;
    SGLyricsAsk continuation = bareCtx.emptyNameSearch;
    bareCtx.emptyNameSearch = nil;
    SGLyricsQuery *bareQ = [SGLyricsQuery new];
    bareQ.title = @"Fixture"; bareQ.artist = @"Singer"; bareQ.seconds = 200; bareQ.requestContext = bareCtx;
    __block BOOL bareDone = NO;
    continuation(bareQ, ^(SGLyricsResult *r) { CHECK(!r); bareDone = YES; });
    waitFor(&bareDone);
    CHECK(itunesHits == itunesBeforeBare && !bareCtx.failed && bareCtx.emptyNameSearch != nil);

    // 9. Manual SGAlsongSearch: displayed (title, artist) first (keeps "(feat. X)"), no iTunes on error, iTunes on valid zero, cancellable.
    __block NSMutableArray<NSString *> *manualOrder = [NSMutableArray array];
    reply = ^NSData *(NSURLRequest *request) {
        replyStatus = 200;
        if ([request.URL.host isEqualToString:@"itunes.apple.com"]) {
            [manualOrder addObject:@"itunes"];
            return json(@{@"results": @[@{@"trackName": @"CatalogTitle", @"artistName": @"CatalogArtist", @"trackTimeMillis": @200000}]});
        }
        NSString *body = [[NSString alloc] initWithData:request.HTTPBody encoding:NSUTF8StringEncoding];
        [manualOrder addObject:body];
        if ([body containsString:@"<![CDATA[Song (feat. X)]]>"])
            return alsongSearchXML(@[@{@"id": @"55", @"title": @"Song (feat. X)", @"artist": @"Singer"}]);
        return alsongSearchXML(@[]);
    };
    __block BOOL manualDone = NO;
    __block NSArray<NSDictionary *> *manualHits = nil;
    SGAlsongSearch(@"  Song (feat. X)  ", @"  Singer  ", 200, ^(NSArray<NSDictionary *> *records) { manualHits = records; manualDone = YES; });
    waitFor(&manualDone);
    CHECK(manualHits.count == 1 && [manualHits[0][@"id"] isEqualToString:@"55"] && !manualHits[0][@"score"]);
    CHECK(manualOrder.count == 1 && ![manualOrder containsObject:@"itunes"]);

    // Manual transport failure: returns @[] without calling iTunes.
    [manualOrder removeAllObjects];
    reply = ^NSData *(NSURLRequest *request) {
        if ([request.URL.host isEqualToString:@"itunes.apple.com"]) { [manualOrder addObject:@"itunes"]; replyStatus = 200; return json(@{@"results": @[]}); }
        [manualOrder addObject:@"alsong"];
        replyStatus = 500;
        return [@"err" dataUsingEncoding:NSUTF8StringEncoding];
    };
    manualDone = NO;
    SGAlsongSearch(@"FailSong", @"Singer", 200, ^(NSArray<NSDictionary *> *records) { manualHits = records; manualDone = YES; });
    waitFor(&manualDone);
    CHECK(manualHits && manualHits.count == 0 && ![manualOrder containsObject:@"itunes"]);

    // Manual valid zero: tries iTunes after ALSong zero, then queries ALSong with catalog spelling.
    [manualOrder removeAllObjects];
    reply = ^NSData *(NSURLRequest *request) {
        replyStatus = 200;
        if ([request.URL.host isEqualToString:@"itunes.apple.com"]) {
            [manualOrder addObject:@"itunes"];
            return json(@{@"results": @[@{@"trackName": @"ナナヲアカリ曲", @"artistName": @"ナナヲアカリ", @"trackTimeMillis": @200000}]});
        }
        NSString *body = [[NSString alloc] initWithData:request.HTTPBody encoding:NSUTF8StringEncoding];
        [manualOrder addObject:@"alsong"];
        if ([body containsString:@"<![CDATA[ナナヲアカリ曲]]>"])
            return alsongSearchXML(@[@{@"id": @"88", @"title": @"ナナヲアカリ曲", @"artist": @"ナナヲアカリ"}]);
        return alsongSearchXML(@[]);
    };
    manualDone = NO;
    SGAlsongSearch(@"나나오 노래", @"나나오", 200, ^(NSArray<NSDictionary *> *records) { manualHits = records; manualDone = YES; });
    waitFor(&manualDone);
    CHECK(manualHits.count == 1 && [manualHits[0][@"id"] isEqualToString:@"88"]);
    CHECK([manualOrder.firstObject isEqualToString:@"alsong"] && [manualOrder containsObject:@"itunes"]);

    // 10. Cancellation: mid-flight (search, iTunes, manual search) suppresses fallback and delivery.
    heldTokenTasks = [NSMutableArray array];
    holdAllTasks = YES;
    __block NSUInteger deliveries = 0;
    replyStatus = 500;
    reply = ^NSData *(NSURLRequest *request) { return [@"err" dataUsingEncoding:NSUTF8StringEncoding]; };
    SGLyricsQuery *cancelQ = [SGLyricsQuery new];
    cancelQ.title = @"Fixture"; cancelQ.artist = @"Singer"; cancelQ.seconds = 200;
    cancelQ.requestContext = [SGLyricsRequestContext new];
    SGAlsongAsk(cancelQ, ^(SGLyricsResult *r) { deliveries++; });
    CHECK(heldTokenTasks.count == 1);
    TransportTask *held = heldTokenTasks.firstObject;
    [cancelQ.requestContext cancelRequests];
    CHECK(held.cancelled);
    completeHeldTaskAndDrain(held);
    CHECK(heldTokenTasks.count == 1 && deliveries == 0);

    // Manual SGAlsongSearch cancellation via returned SGLyricsRequestContext.
    [heldTokenTasks removeAllObjects];
    deliveries = 0;
    replyStatus = 200;
    reply = ^NSData *(NSURLRequest *request) { return alsongSearchXML(@[@{@"id": @"1", @"title": @"Fixture", @"artist": @"Singer"}]); };
    SGLyricsRequestContext *manualCtx = SGAlsongSearch(@"Fixture", @"Singer", 200, ^(NSArray<NSDictionary *> *records) { deliveries++; });
    CHECK(manualCtx && heldTokenTasks.count == 1);
    held = heldTokenTasks.firstObject;
    [manualCtx cancelRequests];
    CHECK(held.cancelled);
    completeHeldTaskAndDrain(held);
    CHECK(heldTokenTasks.count == 1 && deliveries == 0);

    // Post-transform / between-stage cancellation: cancel during iTunes lookup suppresses catalog ALSong request.
    [heldTokenTasks removeAllObjects];
    deliveries = 0;
    replyStatus = 200;
    reply = ^NSData *(NSURLRequest *request) {
        if ([request.URL.host isEqualToString:@"itunes.apple.com"])
            return json(@{@"results": @[@{@"trackName": @"CatalogSong", @"artistName": @"CatalogArtist", @"trackTimeMillis": @200000}]});
        return alsongSearchXML(@[]);
    };
    cancelQ = [SGLyricsQuery new];
    cancelQ.title = @"OnlyTitle"; cancelQ.artist = @""; cancelQ.seconds = 200;
    cancelQ.requestContext = [SGLyricsRequestContext new];
    SGAlsongAsk(cancelQ, ^(SGLyricsResult *r) { deliveries++; });
    CHECK(heldTokenTasks.count == 1);
    completeHeldTaskAndDrain(heldTokenTasks[0]);
    // Pump until iTunes task is enqueued.
    NSDate *waitItunes = [NSDate dateWithTimeIntervalSinceNow:5];
    while (heldTokenTasks.count < 2 && waitItunes.timeIntervalSinceNow > 0)
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.01]];
    CHECK(heldTokenTasks.count == 2);
    TransportTask *itunesTask = heldTokenTasks[1];
    CHECK([itunesTask.originalRequest.URL.host isEqualToString:@"itunes.apple.com"]);
    [cancelQ.requestContext cancelRequests];
    CHECK(itunesTask.cancelled);
    completeHeldTaskAndDrain(itunesTask);
    CHECK(heldTokenTasks.count == 2 && deliveries == 0);

    holdAllTasks = NO;
    heldTokenTasks = nil;
    replyStatus = 200;
    SGLyricsResetHostRateLimits();
    transportApp = nil;
    method_setImplementation(sharedApp, originalSharedApp);
    puts("ALSong transport: HTTP scoping, nil-data/off-main decode, ns failover/429, iTunes isolation, mixed error/empty, bare continuation, manual search and cancellation passed");
}

int main(void) {
    @autoreleasepool {
        NSString *suite = [@"retrine.lyrics.probe." stringByAppendingString:NSUUID.UUID.UUIDString];
        probeSuite = suite;
        probeDefaults = [[NSUserDefaults alloc] initWithSuiteName:suite];
        atexit(clearProbeDefaults);
        checkTokenCancellation();
        checkSameTrackCancellation();
        // Classification covers legacy adapters too; worker-thread checks below belong to shared transforms.
        checkUpstream404();
        checkProbeShapes();
        atomic_store(&sg_failures, 0);
        Method jsonMethod = class_getClassMethod(NSJSONSerialization.class, @selector(JSONObjectWithData:options:error:));
        originalJSON = method_setImplementation(jsonMethod, class_getMethodImplementation(object_getClass(TransportJSON.class), @selector(JSONObjectWithData:options:error:)));
        originalLineStart = method_setImplementation(class_getInstanceMethod(SGKaraokeLine.class, @selector(setStart:)), (IMP)checkedLineStart);
        originalXML = method_setImplementation(class_getInstanceMethod(NSXMLParser.class, @selector(parse)), (IMP)checkedXML);
        originalMatches = method_setImplementation(class_getInstanceMethod(NSRegularExpression.class, @selector(matchesInString:options:range:)), (IMP)checkedMatches);
        NSURL *url = [NSURL URLWithString:@"https://fixture.invalid/lyrics"];
        __block BOOL checked = NO;
        replyStatus = 307;
        reply = ^NSData *(NSURLRequest *request) { CHECK([[request valueForHTTPHeaderField:@"client-token"] isEqual:@"fixture"]); return nil; };
        for (NSString *address in @[@"https://FIXTURE.invalid:443/final", @"https://other.invalid/final",
                                     @"https://fixture.invalid:444/final", @"http://fixture.invalid:443/final"]) {
            redirectTarget = [NSURL URLWithString:address];
            NSInteger expected = [address isEqual:@"https://FIXTURE.invalid:443/final"] ? 200 : 307;
            checked = NO;
            SGLyricsGetJSONReply(url, @{@"client-token": @"fixture"}, ^(id root, NSHTTPURLResponse *response) {
                CHECK(response.statusCode == expected); checked = YES;
            });
            waitFor(&checked);
        }
        redirectTarget = nil;
        replyStatus = 200;
        checked = NO;
        reply = ^NSData *(NSURLRequest *request) { return [NSMutableData dataWithLength:2 * 1024 * 1024 + 1]; };
        splitAtLimit = YES;
        [SGBoundedRequestTask([NSURLRequest requestWithURL:url], 0, ^(NSData *data, NSURLResponse *response, NSError *error) {
            CHECK(!data && error.code == NSURLErrorDataLengthExceedsMaximum);
            dispatch_async(dispatch_get_main_queue(), ^{ checked = YES; });
        }) resume];
        waitFor(&checked);
        splitAtLimit = NO;
        atomic_store(&sg_failures, 0);
        NSString *large = [@"a" stringByPaddingToLength:500000 withString:@"a" startingAtIndex:0];
        reply = ^NSData *(NSURLRequest *request) { return json(@{@"text": large, @"candidate": @17}); };
        __block BOOL finished = NO;
        SGLyricsGetJSONTransform(url, nil, ^id(id root) {
            CHECK(!NSThread.isMainThread);
            CHECK([root[@"text"] length] == 500000);
            return root[@"candidate"];
        }, ^(id value) { CHECK(NSThread.isMainThread && [value isEqual:@17]); finished = YES; });
        waitFor(&finished);
        CHECK(atomic_load(&decoded) == 1);
        finished = NO;
        SGLyricsPostJSON(url, nil, @{@"ask": @YES}, ^(id root) {
            CHECK(NSThread.isMainThread && [root[@"candidate"] isEqual:@17]); finished = YES;
        });
        waitFor(&finished);
        replyStatus = 429;
        finished = NO;
        SGLyricsGetJSONReply(url, nil, ^(id root, NSHTTPURLResponse *response) {
            CHECK(NSThread.isMainThread && response.statusCode == 429);
            CHECK([response.allHeaderFields[@"Retry-After"] isEqual:@"7"] && [root[@"candidate"] isEqual:@17]);
            finished = YES;
        });
        waitFor(&finished);
        CHECK(atomic_load(&sg_failures) == 1);
        // A provider's refusal is not evidence that the recording has no lyrics.
        replyStatus = 403;
        SGLyricsRequestContext *blocked = [SGLyricsRequestContext new];
        finished = NO;
        SGLyricsGetJSONIn(blocked, url, nil, ^(id root) {
            CHECK(!root && blocked.failed);
            finished = YES;
        });
        waitFor(&finished);
        replyStatus = 200;
        reply = ^NSData *(NSURLRequest *request) { return [@"{broken" dataUsingEncoding:NSUTF8StringEncoding]; };
        SGLyricsRequestContext *malformed = [SGLyricsRequestContext new];
        finished = NO;
        SGLyricsGetJSONIn(malformed, url, nil, ^(id root) {
            CHECK(!root && malformed.failed);
            finished = YES;
        });
        waitFor(&finished);
        finished = NO;
        SGLyricsGetJSON(url, nil, ^(id root) { CHECK(NSThread.isMainThread && !root); finished = YES; });
        waitFor(&finished);
        finished = NO;
        SGLyricsPostJSON(url, nil, [NSObject new], ^(id root) { CHECK(NSThread.isMainThread && !root); finished = YES; });
        waitFor(&finished);
        finished = NO;
        SGLyricsGetText(url, ^(NSString *text) { CHECK(NSThread.isMainThread && [text isEqual:@"{broken"]); finished = YES; });
        waitFor(&finished);
        reply = ^NSData *(NSURLRequest *request) {
            CHECK(request.timeoutInterval == 3);
            if ([request.URL.path isEqual:@"/api/cloudsearch/pc"]) return json(@{@"result": @{@"songs": @[
                @{@"id": @1, @"name": @"Different", @"duration": @200000, @"artists": @[@{@"name": @"Singer"}]},
                @{@"id": @2, @"name": @"Fixture (Live)", @"duration": @200000, @"artists": @[@{@"name": @"Singer"}]},
                @{@"id": @3, @"name": @42, @"duration": @200000, @"artists": @[@{@"name": @"Singer"}]},
                @{@"id": @4, @"name": @" Fixture! ", @"duration": @200000, @"artists": @[@{@"name": @"Singer"}]}
            ]}});
            CHECK([request.URL.query containsString:@"id=4"]);
            return json(@{@"yrc": @{@"lyric": @"[1234,1000](1234,200,0)Hello"}});
        };
        SGLyricsQuery *query = [SGLyricsQuery new];
        query.title = @"Fixture"; query.artist = @"Singer"; query.seconds = 200;
        finished = NO;
        SGNetEaseAsk(query, ^(SGLyricsResult *result) {
            CHECK(NSThread.isMainThread && result.wordTimed);
            CHECK(result.karaokeLines[0].words[0].start == 1234 && result.karaokeLines[0].words[0].end == 1434);
            finished = YES;
        });
        waitFor(&finished);
        {
            typeof(reply) saved = reply;
            SGLyricsQuery *han = [SGLyricsQuery new];
            han.artist = @"JJ Lin"; han.title = @"修煉愛情"; han.seconds = 200;
            reply = ^NSData *(NSURLRequest *request) {
                if ([request.URL.path isEqual:@"/api/cloudsearch/pc"]) return json(@{@"code": @200, @"result": @{@"songs": @[
                    @{@"id": @10, @"name": @"修炼爱情", @"dt": @200000, @"ar": @[@{@"name": @"林俊杰", @"alias": @[@"Other"]}]},
                    @{@"id": @12, @"name": @"修炼爱情", @"dt": @203000, @"ar": @[@{@"name": @"林俊杰"}]}]}});
                CHECK([request.URL.query containsString:@"id=12"]);
                return json(@{@"code": @200, @"yrc": @{@"lyric": @"[1000,1000](1000,1000,0)Original"}});
            };
            __block BOOL received = NO;
            SGNetEaseAsk(han, ^(SGLyricsResult *result) { CHECK(result.wordTimed); received = YES; });
            waitFor(&received);
            han.seconds = 199;
            received = NO;
            SGNetEaseAsk(han, ^(SGLyricsResult *result) { CHECK(!result); received = YES; });
            waitFor(&received);
            han.seconds = 200;
            reply = ^NSData *(NSURLRequest *request) {
                if ([request.URL.path isEqual:@"/api/cloudsearch/pc"]) return json(@{@"result": @{@"songs": @[
                    @{@"id": @20, @"name": @"修炼爱情", @"dt": @200000, @"ar": @[@{@"name": @"別人"}]},
                    @{@"id": @21, @"name": @"修炼爱情", @"dt": @202000, @"ar": @[@{@"name": @"林俊杰", @"alias": @[@"JJ Lin"]}]}]}});
                if ([request.URL.query containsString:@"id=21"]) return json(@{@"lrc": @{@"lyric": @"[00:01]Original"}});
                return json(@{@"yrc": @{@"lyric": @"[1000,1000](1000,1000,0)Cover"}});
            };
            received = NO;
            SGNetEaseAsk(han, ^(SGLyricsResult *result) { CHECK([result.texts.firstObject isEqual:@"Original"]); received = YES; });
            waitFor(&received);
            reply = saved;
        }
        watchModels = YES;
        // Each real adapter sees the same captured query even if the source walk learns new names.
        for (NSUInteger provider = 0; provider < 6; provider++) {
            query.title = @"Fixture"; query.artist = @"Singer"; query.seconds = 200;
            query.trackID = provider == 5 ? @"1234567890123456789012" : @"fixture";
            fixtureISRC = provider == 5 ? @"ISRC123" : nil;
            reply = ^NSData *(NSURLRequest *request) {
                NSString *host = request.URL.host, *path = request.URL.path;
                if ([host isEqual:@"lrclib.net"]) {
                    NSDictionary *record = @{@"id": @7, @"trackName": @"Fixture", @"artistName": @"Singer", @"duration": @200, @"syncedLyrics": @"[00:01]Hello\n[00:02]"};
                    return json(provider == 1 ? @[record] : record);
                }
                if ([host hasPrefix:@"lyricsplus."]) return json(@{@"type": @"Word", @"lyrics": @[
                    @{@"text": @"Hello", @"time": @1000, @"duration": @1000, @"syllabus": @[
                        @{@"text": @"Hello", @"time": @1000, @"duration": @1000}]}]});
                if ([host isEqual:@"www.genie.co.kr"]) return [@"<tr class='list' songid='7'><a class='title' title='Fixture'>Fixture</a><a class='artist'>Singer</a></tr>" dataUsingEncoding:NSUTF8StringEncoding];
                if ([host isEqual:@"dn.genie.co.kr"]) return [@"callback({\"1000\":\"Hello\",\"2000\":\"\"})" dataUsingEncoding:NSUTF8StringEncoding];
                if ([host isEqual:@"lyrics-api.binimum.org"]) return json(@{@"results": @[
                    @{@"lyricsUrl": @"https://lrc.red/s/unknown.ttml", @"timing_type": @"word", @"duration": NSNull.null},
                    @{@"lyricsUrl": @"https://lrc.red/s/lyrics.ttml", @"timing_type": @"word", @"duration": @202}]});
                CHECK([path hasSuffix:@".ttml"]);
                if ([path isEqual:@"/unknown.ttml"])
                    return [@"<tt timing=\"Word\"><body><div><p begin=\"1s\" end=\"2s\"><span begin=\"1s\" end=\"2s\">Unknown</span></p></div></body></tt>" dataUsingEncoding:NSUTF8StringEncoding];
                return [@"<tt timing=\"Word\"><body><div><p begin=\"1s\" end=\"2s\"><span begin=\"1s\" end=\"2s\">Hello</span></p></div></body></tt>" dataUsingEncoding:NSUTF8StringEncoding];
            };
            finished = NO;
            void (^receive)(SGLyricsResult *) = ^(SGLyricsResult *result) {
                CHECK(NSThread.isMainThread && result.karaokeLines.count == 1);
                CHECK(result.karaokeLines.firstObject.start == 1000);
                CHECK([SGKaraokeLineText(result.karaokeLines.firstObject) isEqual:@"Hello"]);
                if (provider == 2 || provider >= 4) CHECK(result.wordTimed);
                finished = YES;
            };
            if (provider == 0) SGLrcLibAsk(query, receive);
            else if (provider == 1) {
                query.seconds = 0;
                SGLrcLibAsk(query, receive);
            } else if (provider == 2) SGLyricsPlusAsk(query, receive);
            else if (provider == 3) SGGenieAsk(query, receive);
            else SGBiniLyricsAsk(query, receive);
            query.title = @"Changed"; query.artist = @"Other"; query.seconds = 900;
            waitFor(&finished);
        }
        [probeDefaults removePersistentDomainForName:suite];
        checkBackgroundHostRateLimit();
        checkSubrequestCancellation();
        checkDefinitiveMissClassification();
        checkRound1TransportRegressions();
        checkAlsongTransport();
        puts("Shared transport: worker decoding/models, main delivery, LRCLIB/LyricsPlus/Genie/BiniLyrics and NetEase passed");
    }
    return 0;
}
