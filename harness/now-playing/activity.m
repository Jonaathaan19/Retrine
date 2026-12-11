// The real LiveActivity.x timer and reader, with only ActivityKit/player services replaced.
#import <UIKit/UIKit.h>
#import <MediaPlayer/MediaPlayer.h>
#import <objc/runtime.h>
#import <stdatomic.h>
#import "artwork.h"
#import "Shared/LiveActivity/LiveActivity.h"
#import "Shared/Lyrics/Lyrics.h"
#import "Shared/LyricsTranslation/LyricsTranslation.h"
#import "Shared/Player/PlayerState.h"
#import "Shared/Player/SleepTimer.h"
#define HARNESS_ACTIVITY_CLOCK_IMPLEMENTATION
#import "activity-clock.h"

int64_t harnessActivityDelay;
uint64_t harnessActivityRepeat;
static BOOL virtualClock, showing = YES, allowStart = YES, pip;
static NSTimeInterval now, due;
static NSTimeInterval bridgeCost, singLead;
extern NSInteger harnessTrackOffset;
extern double harnessDuration;
static dispatch_block_t timerFire;
static NSUInteger fires, sends, ends, arms;
static NSDate *started;
static NSDate *sentStart, *sleepEnd, *sentSleepEnd;
@implementation NSDate (ActivityClock)
+ (NSDate *)activityDate { return virtualClock ? [NSDate dateWithTimeIntervalSince1970:now] : NSDate.date; }
+ (NSDate *)activityDateWithTimeIntervalSinceNow:(NSTimeInterval)interval { return [self.activityDate dateByAddingTimeInterval:interval]; }
- (NSTimeInterval)activityTimeIntervalSinceNow { return [self timeIntervalSinceDate:NSDate.activityDate]; }
@end
// A command-line Catalyst harness has no UIApplicationMain or shared application.
@interface HarnessActivityApp : NSObject
@property UIApplicationState applicationState;
@end
@implementation HarnessActivityApp
@end
static HarnessActivityApp *app;
@implementation UIApplication (ActivityClock)
+ (UIApplication *)activityApplication { return app ? (id)app : self.sharedApplication; }
@end
void HarnessActivityHandler(dispatch_source_t timer, dispatch_block_t block) {
    if (virtualClock) timerFire = block;
    dispatch_source_set_event_handler(timer, block);
}
dispatch_time_t HarnessActivityTime(dispatch_time_t when, int64_t delta) {
    harnessActivityDelay = delta;
    if (virtualClock) return (when == DISPATCH_TIME_NOW ? (dispatch_time_t)llround(now * NSEC_PER_SEC) : when) + delta;
    return dispatch_time(when, delta);
}
void HarnessActivitySetTimer(dispatch_source_t timer, dispatch_time_t start, uint64_t interval, uint64_t leeway) {
    harnessActivityRepeat = interval;
    arms++;
    if (virtualClock) {
        due = start == DISPATCH_TIME_FOREVER ? INFINITY : start / (double)NSEC_PER_SEC;
        if (start != DISPATCH_TIME_FOREVER) harnessActivityDelay = (int64_t)start - llround(now * NSEC_PER_SEC);
        start = DISPATCH_TIME_FOREVER;
    }
    dispatch_source_set_timer(timer, start, interval, leeway);
}

static NSString *sentTranslation, *sentLine, *sentArtist, *sentTint, *sentAccent;
static NSData *sentCover;
static NSArray *sentTitles, *sentArtists, *upcoming;
static NSInteger sentTab, sentRepeatMode;
static BOOL sentExplicitBadge;
static NSTimeInterval sentStaleAfter;
static NSUInteger probes;
static atomic_uint jpegEncodes;
static atomic_bool jpegHeld, jpegFinished;
static BOOL holdJPEG;
static dispatch_semaphore_t jpegRelease;
NSData *HarnessActivityJPEGRepresentation(UIImage *image, CGFloat quality) {
    atomic_fetch_add(&jpegEncodes, 1);
    BOOL held = holdJPEG;
    if (held) {
        holdJPEG = NO;
        atomic_store(&jpegHeld, true);
        if (jpegRelease) dispatch_semaphore_wait(jpegRelease, DISPATCH_TIME_FOREVER);
    }
    NSData *data = UIImageJPEGRepresentation(image, quality);
    if (held) atomic_store(&jpegFinished, true);
    return data;
}
@interface SGLiveActivityBridge : NSObject
@end
@implementation SGLiveActivityBridge
+ (NSString *)showingID { probes++; return showing ? @"activity" : nil; }
+ (BOOL)isShowing { return [self showingID] != nil; }
+ (NSDate *)startedAtFor:(NSString *)identifier { return [identifier isEqual:@"activity"] ? started ?: NSDate.activityDate : nil; }
+ (BOOL)canStart { return YES; }
+ (void)end { if (virtualClock) { ends++; showing = NO; } }
+ (void)endBeforeExit {}
+ (BOOL)showWithView:(NSInteger)view paused:(BOOL)paused line:(NSString *)line nextLine:(NSString *)nextLine
              titles:(NSArray *)titles artists:(NSArray *)artists uris:(NSArray *)uris
                 tab:(NSInteger)tab title:(NSString *)title artist:(NSString *)artist shuffle:(BOOL)shuffle repeatMode:(NSInteger)repeatMode
            timerEnd:(NSDate *)timerEnd timerEndOfTrack:(BOOL)timerEndOfTrack timerEndOfAlbum:(BOOL)timerEndOfAlbum
                tint:(NSString *)tint trackStart:(NSDate *)trackStart trackEnd:(NSDate *)trackEnd pausedAt:(NSNumber *)pausedAt
         translation:(NSString *)translation cover:(NSData *)cover textSize:(NSInteger)textSize
           alignment:(NSInteger)alignment noLyrics:(BOOL)noLyrics withoutLyrics:(NSInteger)withoutLyrics
             colors:(NSInteger)colors accent:(NSString *)accent progressBar:(BOOL)progressBar explicitBadge:(BOOL)explicitBadge
          staleAfter:(NSTimeInterval)staleAfter showing:(NSString *)identifier {
    sentExplicitBadge = explicitBadge;
    sentStaleAfter = staleAfter;
    sentLine = line;
    sentArtist = artist;
    sentTranslation = translation;
    sentTint = tint;
    sentAccent = accent;
    sentCover = cover;
    sentTitles = titles;
    sentArtists = artists;
    sentTab = tab;
    sentRepeatMode = repeatMode;
    sentStart = trackStart;
    sentSleepEnd = timerEnd;
    now += bridgeCost;
    sends++;
    if (allowStart) showing = YES;
    return showing;
}
@end

BOOL SGLyricsPiPActive(void) { return pip; }
NSNotificationName const SGLyricsPiPDidChangeNotification = @"harness.pip";
// The card runs as on an IPA build with its extension; the settings page that checks the bundle is not built here.
BOOL SGLiveActivityAllowedByInstall(void) { return YES; }
// No string tables here: English, as SGL gives without one.
NSString *SGL(NSString *key, NSString *english) { return english; }
BOOL SGKaraokeLookupEnded(NSString *track) { return SGKaraokeLinesForTrack(track) != nil; }
id SGKaraokeObserveLinesKept(void (^changed)(NSNotification *)) {
    return [NSNotificationCenter.defaultCenter addObserverForName:SGKaraokeLinesKeptNotification object:nil queue:nil usingBlock:changed];
}
static NSUInteger queueLimit;
NSArray *SGPlayerUpcomingTracks(SPTPlayerState *state, NSUInteger limit) { queueLimit = limit; return upcoming ?: @[]; }
#include "player-state-repeat.inc"
SGSleepTimerMode SGSleepTimerCurrentMode(void) { return sleepEnd ? SGSleepTimerAtTime : SGSleepTimerOff; }
NSDate *SGSleepTimerEnd(void) { return sleepEnd; }
void SGSetSleepTimer(SGSleepTimerMode mode, NSTimeInterval seconds) {}
void SGSleepTimerAdd(NSTimeInterval seconds) {}
BOOL SGSingOn(void) { return NO; }
double SGSingLeadOf(SPTPlayerState *state) { return singLead; }
NSString *SGSingMissing(void) { return nil; }
void SGSetSingOn(BOOL on) {}
BOOL SGLikePlayingTrack(void) { return NO; }

static void refresh(void) {
    // The card's normal action notification asks its timer owner to publish now.
    [NSNotificationCenter.defaultCenter postNotificationName:@"SGLiveActivityAction" object:@"tab:0"];
    drainMain();
}

static void lockedLyrics(void) {
    // Model a locked process still executing main-queue work but deferring run-loop timers.
    Method timerMethod = class_getClassMethod(NSTimer.class, @selector(timerWithTimeInterval:repeats:block:));
    IMP originalTimer = method_getImplementation(timerMethod);
    IMP deferredTimer = imp_implementationWithBlock(^NSTimer *(id cls, NSTimeInterval interval, BOOL repeats, void (^block)(NSTimer *)) {
        NSTimer *timer = ((id (*)(id, SEL, NSTimeInterval, BOOL, id))originalTimer)(
            cls, @selector(timerWithTimeInterval:repeats:block:), interval, repeats, block);
        timer.fireDate = NSDate.distantFuture;
        return timer;
    });
    method_setImplementation(timerMethod, deferredTimer);
    app = [HarnessActivityApp new];
    app.applicationState = UIApplicationStateBackground;

    harnessReport(@"activity-locked", @"Locked song");
    harnessLines(nil);
    sentLine = nil;
    extern void (^harnessLyricsRequested)(NSString *);
    harnessLyricsRequested = ^(NSString *track) {
        if (![track isEqual:@"activity-locked"]) return;
        harnessLyricsRequested = nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            harnessLines(@[lineOf(@"Locked lyric", 0, 1000000)]);
            [NSNotificationCenter.defaultCenter postNotificationName:SGKaraokeLinesKeptNotification object:track];
        });
    };
    SGSetLiveActivityEnabled(YES);
    HARNESS_AWAIT([sentLine isEqual:@"Locked lyric"]);
    check([sentLine isEqual:@"Locked lyric"], @"Live Activity requests and publishes lyrics while locked without now-playing or UI events");
    SGSetLiveActivityEnabled(NO);
    harnessLyricsRequested = nil;
    method_setImplementation(timerMethod, originalTimer);
    app = nil;
    imp_removeBlock(deferredTimer);
}

static void advance(double seconds);
static void lyricDeadlines(void) {
    extern BOOL harnessPlaying;
    virtualClock = harnessPlaying = YES;
    now = 10000;
    due = INFINITY;
    harnessReport(@"activity-deadlines", @"Deadline song");
    harnessLines(@[lineOf(@"First", 0, 9000), lineOf(@"Second", 10000, 19000)]);
    harnessPosition(0);
    SGSetLiveActivityEnabled(YES);
    refresh();
    check([sentLine isEqual:@"First"] && harnessActivityDelay > NSEC_PER_SEC,
          @"an unchanged playing lyric card sleeps until a lyric deadline");
    NSUInteger timingReads = harnessTimingReads;
    for (NSInteger ms=1; ms<=10; ms++) {
        harnessPosition(ms);
        harnessReport(@"activity-deadlines", @"Deadline song");
        drainMain();
    }
    check(timingReads == harnessTimingReads, @"advancing activity reports do not reread sheet timing");
    harnessPosition(9000);
    bridgeCost = .12;
    harnessLines(@[lineOf(@"Landing", 0, 9000), lineOf(@"Second", 10000, 19000)]);
    harnessReport(@"activity-deadlines", @"Deadline song");
    HARNESS_AWAIT([sentLine isEqual:@"Landing"]);
    bridgeCost = 0;
    check([sentLine isEqual:@"Landing"] && harnessActivityDelay == 80 * NSEC_PER_MSEC
          && harnessActivityRepeat == DISPATCH_TIME_FOREVER,
          @"120 ms spent publishing leaves 80 ms of the 200 ms lead-adjusted lyric deadline");
    harnessPosition(9200);
    advance(.08);
    check([sentLine isEqual:@"Second"], @"the deadline alone delivers the lead-adjusted lyric");
    SGKaraokeLine *prefetched = lineOf(@"Prefetched lead", 0, 9000);
    harnessLines(@[prefetched, lineOf(@"Next lead", 10000, 19000)]);
    harnessReport(@"prefetched", @"Prefetched song");
    harnessTrackOffset = 500; // Karaoke's DidChange follows the activity's DidReport.
    HARNESS_AWAIT([sentLine isEqual:@"Prefetched lead"]);
    check([sentLine isEqual:@"Prefetched lead"] && harnessActivityDelay == 500 * NSEC_PER_MSEC,
          @"skip uses the prefetched track's own offset for the line and next wake");
    harnessPlaying = NO;
    harnessPosition(0);
    harnessTrackOffset = 0;
    harnessReading(SGRLyricsReadingSource, YES);
    harnessReport(@"prefetched", @"Prefetched song");
    drainMain();
    [NSNotificationCenter.defaultCenter postNotificationName:SGLyricsAIResultDidChangeNotification object:@"prefetched"];
    prefetched.pronunciation = lineOf(@"New reading", 0, 9000); // applied later in the same notification turn
    HARNESS_AWAIT([sentLine isEqual:@"New reading"]);
    check([sentLine isEqual:@"New reading"], @"paused card rereads the saved pronunciation after in-place application");
    harnessReading(SGRLyricsReadingNone, NO);
    SGSetLiveActivityEnabled(NO);
    virtualClock = harnessPlaying = NO;
    showing = YES; timerFire = nil;
    harnessPosition(0);
}

static void advance(double seconds) {
    NSTimeInterval end = now + seconds;
    for (NSUInteger n = 0; due <= end && n < 100; n++) {
        now = due;
        due = INFINITY;
        fires++;
        timerFire();
    }
    now = end;
}

static void cardDeadlines(void) {
    extern BOOL harnessPlaying, harnessActivityOn;
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    app = [HarnessActivityApp new];
    app.applicationState = UIApplicationStateActive;
    virtualClock = harnessPlaying = harnessActivityOn = YES;
    now = 100000;
    fires = 0;
    due = INFINITY;
    [NSUserDefaults.standardUserDefaults setVolatileDomain:@{SGKeyLiveActivityView:@(SGLiveActivityPanel)} forName:NSArgumentDomain];
    harnessReport(nil, nil);
    SGSetLiveActivityEnabled(YES);
    drainMain();
    advance(25);
    check(!fires, @"empty player leaves the activity clock disarmed");
    NSUInteger idleArms = arms;
    harnessReport(nil, nil);
    drainMain();
    check(arms == idleArms, @"unchanged empty player report does not re-tick");
    harnessPlaying = NO;
    harnessReport(nil, nil);
    drainMain();
    harnessReport(nil, nil);
    drainMain();
    check(arms == idleArms, @"unchanged paused empty player report does not re-tick");
    harnessPlaying = YES;
    harnessReport(@"untitled", nil);
    drainMain();
    harnessReport(@"untitled", nil);
    drainMain();
    check(arms == idleArms, @"unchanged untitled player report does not re-tick");
    NSUInteger sendsBeforeTitled = sends;
    harnessReport(@"untitled", @"Now Titled");
    drainMain();
    check(sends == sendsBeforeTitled + 1, @"untitled track updates once a title arrives");
    harnessDuration = 180;
    harnessReport(@"panel", @"Panel");
    drainMain();
    NSUInteger at = fires, sent = sends;
    advance(19);
    check(fires == at && sends == sent, @"stable playing panel has no idle fires or sends");
    advance(1);
    check(fires == at + 1 && sends == sent + 1 && sentStaleAfter == 60, @"visible unchanged panel refreshes at 20 seconds");
    // Foreground external dismissal recovers at the 20-second check.
    showing = NO;
    sent = sends;
    advance(20);
    check(showing && sends == sent + 1 && sentStaleAfter == 60, @"foreground quiet card recovers from external dismissal at 20 seconds");
    // Quiet background panel stops the 20-second unchanged resend and adopts the longer stale date.
    started = [NSDate.activityDate dateByAddingTimeInterval:-60];
    app.applicationState = UIApplicationStateBackground;
    sent = sends;
    [center postNotificationName:UIApplicationDidEnterBackgroundNotification object:nil];
    check(sends == sent + 1 && sentStaleAfter > 60, @"entering quiet background adopts longer staleDate once");
    at = fires; sent = sends;
    NSUInteger quietProbes = probes;
    advance(300);
    check(fires == at && sends == sent && probes == quietProbes,
          @"quiet background panel stops 20-second resends and probes");
    // Sleep-timer expiry still wakes a quiet background card at its real deadline, then disarms again.
    sleepEnd = [NSDate.activityDate dateByAddingTimeInterval:90];
    [center postNotificationName:@"SGLiveActivityAction" object:@"tab:2"];
    HARNESS_AWAIT([sentSleepEnd isEqual:sleepEnd]);
    at = fires; sent = sends;
    advance(65);
    check(fires == at && sends == sent, @"quiet background card with sleep timer does not wake at 20 s");
    advance(25);
    check(!sentSleepEnd && fires == at + 1 && sends == sent + 1,
          @"quiet background card wakes at real sleep-expiry deadline");
    sleepEnd = nil;
    at = fires; sent = sends;
    advance(120);
    check(fires == at && sends == sent, @"quiet background card returns to zero resends after sleep expiry");
    // External dismissal in quiet background does not start a card on a later background event, and recovers in foreground.
    showing = NO;
    harnessReport(@"panel-bg-dismissed", @"Dismissed In BG");
    drainMain();
    check(!showing, @"quiet background never starts a dismissed card");
    at = fires; sent = sends; quietProbes = probes;
    advance(65);
    check(fires == at && sends == sent && probes == quietProbes, @"dismissed background card stays disarmed");
    app.applicationState = UIApplicationStateActive;
    sent = sends;
    [center postNotificationName:UIApplicationDidBecomeActiveNotification object:nil];
    check(showing && sends == sent + 1 && sentStaleAfter == 60,
          @"returning to foreground restores card with active 60 s staleDate");
    started = nil;
    harnessReport(@"panel", @"Panel");
    drainMain();
    // Long-rest lyrics in background stop 20-second resends until the real lyric deadline, then resume 60 s staleDate.
    [NSUserDefaults.standardUserDefaults setVolatileDomain:@{SGKeyLiveActivityView:@(SGLiveActivityLyrics)} forName:NSArgumentDomain];
    [center postNotificationName:NSUserDefaultsDidChangeNotification object:nil];
    drainMain();
    harnessPosition(0);
    harnessReport(@"long-rest", @"Long Rest");
    harnessLines(@[lineOf(@"After rest", 90000, 95000), lineOf(@"Next line", 95000, 100000)]);
    drainMain();
    app.applicationState = UIApplicationStateBackground;
    [center postNotificationName:UIApplicationDidEnterBackgroundNotification object:nil];
    check(sentStaleAfter > 60, @"background long-rest lyrics adopt longer quiet staleDate");
    at = fires; sent = sends;
    advance(65);
    check(fires == at && sends == sent, @"background long-rest lyrics do not resend at 20 s");
    harnessPosition(90000);
    advance(25);
    check([sentLine isEqual:@"After rest"] && sentStaleAfter == 60,
          @"real lyric deadline wakes background long rest and restores 60 s active staleDate");
    // Paused in background with unknown card age (started = nil) leaves timer disarmed (no immediate wake loop).
    harnessPlaying = NO;
    harnessReport(@"long-rest", @"Long Rest");
    drainMain();
    check(sentStaleAfter > 60, @"paused background card adopts longer quiet staleDate");
    at = fires; sent = sends;
    advance(120);
    check(fires == at && sends == sent, @"paused background card with no age deadline has zero wake loop or resends");
    // Restore Panel view and playing foreground state for subsequent checks.
    harnessPlaying = YES;
    app.applicationState = UIApplicationStateActive;
    [NSUserDefaults.standardUserDefaults setVolatileDomain:@{SGKeyLiveActivityView:@(SGLiveActivityPanel)} forName:NSArgumentDomain];
    [center postNotificationName:UIApplicationDidBecomeActiveNotification object:nil];
    [center postNotificationName:NSUserDefaultsDidChangeNotification object:nil];
    harnessLines(nil);
    harnessPosition(0);
    harnessReport(@"panel", @"Panel");
    drainMain();
    upcoming = @[harnessState(@"next", @"Queued").track];
    harnessReport(@"panel", @"Panel");
    HARNESS_AWAIT([sentTitles isEqual:@[@"Queued"]]);
    check([sentTitles isEqual:@[@"Queued"]], @"queue-only report updates the panel");
    app.applicationState = UIApplicationStateBackground;
    NSUInteger armedBefore = arms;
    now += 1; harnessPosition(1000);
    harnessReport(@"panel", @"Panel");
    drainMain();
    check(arms == armedBefore, @"unchanged periodic player report does not re-tick");
    // Unrelated defaults must not re-tick Live Activity; a relevant setting still updates a paused card.
    NSUInteger sendsBeforeDefaults = sends;
    [NSUserDefaults.standardUserDefaults setObject:@"unrelated" forKey:@"spotify.unrelated.pref"];
    [center postNotificationName:NSUserDefaultsDidChangeNotification object:nil];
    drainMain();
    check(arms == armedBefore && sends == sendsBeforeDefaults, @"unrelated defaults write does not re-tick Live Activity");
    [NSUserDefaults.standardUserDefaults removeObjectForKey:@"spotify.unrelated.pref"];
    harnessPlaying = NO;
    harnessReport(@"panel", @"Panel");
    drainMain();
    sendsBeforeDefaults = sends;
    [NSUserDefaults.standardUserDefaults setBool:YES forKey:SGKeyLiveActivityExplicitBadge];
    harnessMetadata(@{@"is_explicit": @"true"});
    [center postNotificationName:NSUserDefaultsDidChangeNotification object:nil];
    HARNESS_AWAIT(sends == sendsBeforeDefaults + 1);
    check(sentExplicitBadge && sends == sendsBeforeDefaults + 1, @"relevant defaults change updates a paused Live Activity");
    [NSUserDefaults.standardUserDefaults removeObjectForKey:SGKeyLiveActivityExplicitBadge];
    harnessMetadata(@{});
    harnessPlaying = YES;
    harnessReport(@"panel", @"Panel");
    drainMain();
    armedBefore = arms;
    extern BOOL harnessBuffering, harnessRepeatContext;
    harnessBuffering = YES;
    now += 2; // position stays at 1000 while buffering
    harnessReport(@"panel", @"Panel");
    drainMain();
    check(arms == armedBefore, @"buffering stall report does not re-tick");
    harnessBuffering = NO;
    upcoming = @[harnessState(@"next", @"Queued").track, harnessState(@"later", @"Later").track];
    harnessReport(@"panel", @"Panel");
    HARNESS_AWAIT(([sentTitles isEqual:@[@"Queued", @"Later"]]));
    check(([sentTitles isEqual:@[@"Queued", @"Later"]]), @"locked later-queue report updates the card");
    SPTPlayerTrack *corrected = harnessState(@"later", @"Later (Corrected)").track;
    upcoming = @[harnessState(@"next", @"Queued").track, corrected];
    harnessReport(@"panel", @"Panel");
    HARNESS_AWAIT(([sentTitles isEqual:@[@"Queued", @"Later (Corrected)"]]));
    check(([sentTitles isEqual:@[@"Queued", @"Later (Corrected)"]]), @"same-URI queue title correction updates the card");
    SPTPlayerState *withArtist = harnessState(@"later", @"Later (Corrected)");
    harnessMetadata(@{@"artist_name": @"Later Artist"});
    upcoming = @[harnessState(@"next", @"Queued").track, withArtist.track];
    harnessReport(@"panel", @"Panel");
    HARNESS_AWAIT(([sentArtists isEqual:@[@"Artist", @"Later Artist"]]));
    check(([sentArtists isEqual:@[@"Artist", @"Later Artist"]]), @"same-URI queue artist update updates the card");
    harnessRepeatContext = YES;
    harnessReport(@"panel", @"Panel");
    HARNESS_AWAIT(sentRepeatMode == 1);
    check(sentRepeatMode == 1, @"locked repeat-only report updates the card");
    harnessRepeatContext = NO;
    app.applicationState = UIApplicationStateActive;
    // Move past kStartSlack from the buffering checks' re-anchored start before resetting to position 0.
    now += 2;
    harnessPosition(0);
    [center postNotificationName:@"SGLiveActivityAction" object:@"tab:1"]; HARNESS_AWAIT(sentTab == 1);
    check(sentTab == 1, @"card intent changes tab without a timer");
    singLead = 5;
    harnessReport(@"sing-hold", @"Following track");
    drainMain();
    advance(1.5);
    check(sentStart.timeIntervalSince1970 == now, @"running progress reanchors while Sing holds the new track at zero");
    singLead = 0;
    harnessPosition(1500);
    advance(1.5);
    at = fires;
    advance(10);
    check(fires == at, @"running progress returns to refresh-only scheduling after the hold");
    harnessPlaying = NO;
    sleepEnd = [NSDate.activityDate dateByAddingTimeInterval:3];
    harnessReport(@"panel", @"Panel");
    HARNESS_AWAIT([sentSleepEnd isEqual:sleepEnd]);
    check([sentSleepEnd isEqual:sleepEnd], @"paused panel offers its active sleep timer");
    advance(3);
    check(!sentSleepEnd, @"sleep expiry removes Add/Cancel even before the owner's main-queue callback");
    sleepEnd = nil;
    at = fires;
    advance(19);
    check(fires == at, @"paused panel waits for refresh");
    app.applicationState = UIApplicationStateBackground; showing = NO;
    NSUInteger beforeProbe = probes;
    [center postNotificationName:UIApplicationDidEnterBackgroundNotification object:nil];
    check(probes == beforeProbe + 1, @"background entry probes once for a surviving card");
    at = fires; sent = sends;
    advance(65);
    check(fires == at && sends == sent && probes == beforeProbe + 1, @"confirmed-absent background card neither wakes nor probes");
    app.applicationState = UIApplicationStateActive; allowStart = NO;
    [center postNotificationName:UIApplicationDidBecomeActiveNotification object:nil];
    sent = sends; allowStart = YES;
    advance(10);
    check(showing && sends == sent + 1, @"refused foreground start retries at its deadline");
    started = [NSDate.activityDate dateByAddingTimeInterval:-(3600 - 2)];
    [center postNotificationName:UIApplicationDidBecomeActiveNotification object:nil];
    at = ends;
    advance(2);
    check(ends == at + 1 && showing, @"foreground age deadline renews before refresh");
    started = [NSDate.activityDate dateByAddingTimeInterval:-(8 * 3600 - 300 - 2)];
    app.applicationState = UIApplicationStateBackground;
    [center postNotificationName:UIApplicationDidEnterBackgroundNotification object:nil];
    advance(2);
    check(ends == at + 2 && !showing, @"background expiry ends the card before refresh");
    started = nil;
    app.applicationState = UIApplicationStateActive;
    pip = YES;
    [center postNotificationName:SGLyricsPiPDidChangeNotification object:nil]; drainMain();
    pip = NO;
    [center postNotificationName:SGLyricsPiPDidChangeNotification object:nil]; drainMain();
    sent = sends;
    advance(5);
    check(!showing && sends == sent, @"return from PiP waits while paused");
    harnessPlaying = YES; harnessReport(@"panel", @"Panel");
    HARNESS_AWAIT(showing);
    check(showing && sends == sent + 1, @"playback report restores the card after PiP");
    SGSetLiveActivityEnabled(NO);
    virtualClock = harnessPlaying = harnessActivityOn = NO;
    harnessDuration = 0;
    upcoming = nil; timerFire = nil; showing = YES;
    [NSUserDefaults.standardUserDefaults setVolatileDomain:@{} forName:NSArgumentDomain];
    app = nil;
}

static void explicitBadgeUpdates(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [defaults setVolatileDomain:@{SGKeyLiveActivityView: @(SGLiveActivityPanel)} forName:NSArgumentDomain];
    harnessReport(@"explicit-song", @"Same title");
    harnessMetadata(@{@"is_explicit": @"true"});
    NSUInteger before = sends;
    SGSetLiveActivityEnabled(YES);
    refresh();
    check(sends > before && !sentExplicitBadge, @"explicit badge defaults off");

    [defaults setVolatileDomain:@{SGKeyLiveActivityView: @(SGLiveActivityPanel), SGKeyLiveActivityExplicitBadge: @YES}
        forName:NSArgumentDomain];
    [center postNotificationName:NSUserDefaultsDidChangeNotification object:defaults];
    drainMain();
    check(sentExplicitBadge, @"enabling the badge republishes the current explicit track");

    harnessReport(@"clean-song", @"Same title");
    harnessMetadata(@{@"is_explicit": @"false"});
    drainMain();
    check(!sentExplicitBadge, @"same-title clean track republishes without the badge");

    harnessReport(@"age-restricted-song", @"Same title");
    harnessMetadata(@{@"is_explicit": NSNull.null, @"is_19_plus": @"true"});
    drainMain();
    check(sentExplicitBadge, @"age-restricted metadata shows the badge even when is_explicit is null");

    [defaults setVolatileDomain:@{SGKeyLiveActivityView: @(SGLiveActivityPanel), SGKeyLiveActivityExplicitBadge: @NO}
        forName:NSArgumentDomain];
    [center postNotificationName:NSUserDefaultsDidChangeNotification object:defaults];
    drainMain();
    check(!sentExplicitBadge, @"disabling the badge republishes without it");
    SGSetLiveActivityEnabled(NO);
    [defaults setVolatileDomain:@{} forName:NSArgumentDomain];
}

static void panelRepeatAction(void) {
    extern BOOL harnessPlaying, harnessRepeatContext, harnessRepeatTrack;
    extern NSMutableArray<NSDictionary *> *harnessCombinedRepeatCalls;
    extern NSMutableArray<NSString *> *harnessLegacyRepeatCalls;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [defaults setVolatileDomain:@{SGKeyLiveActivityView: @(SGLiveActivityPanel)} forName:NSArgumentDomain];
    app = [HarnessActivityApp new];
    app.applicationState = UIApplicationStateActive;
    harnessPlaying = YES;
    harnessRepeatContext = NO;
    harnessRepeatTrack = NO;
    [harnessCombinedRepeatCalls removeAllObjects];
    [harnessLegacyRepeatCalls removeAllObjects];
    harnessReport(@"repeat-track", @"Repeat Song");
    SGSetLiveActivityEnabled(YES);
    refresh();
    check(sentRepeatMode == 0, @"panel repeat starts off");

    NSArray<NSArray<NSNumber *> *> *steps = @[
        @[@YES, @NO, @1],
        @[@YES, @YES, @2],
        @[@NO, @NO, @0],
    ];
    for (NSUInteger i = 0; i < steps.count; i++) {
        if (i == 1) app.applicationState = UIApplicationStateBackground;
        NSUInteger beforeCombined = harnessCombinedRepeatCalls.count;
        NSUInteger beforeLegacy = harnessLegacyRepeatCalls.count;
        [center postNotificationName:@"SGLiveActivityAction" object:@"repeat"];
        HARNESS_AWAIT(harnessCombinedRepeatCalls.count > beforeCombined || harnessLegacyRepeatCalls.count > beforeLegacy);
        NSDictionary *sent = harnessCombinedRepeatCalls.count == beforeCombined + 1 ? harnessCombinedRepeatCalls.lastObject : nil;
        check(harnessCombinedRepeatCalls.count == beforeCombined + 1 &&
              [sent[@"repeatingContext"] isEqual:steps[i][0]] &&
              [sent[@"repeatingTrack"] isEqual:steps[i][1]] &&
              sent[@"logging"] == NSNull.null,
              [NSString stringWithFormat:@"panel repeat step %lu uses combined setOptions:loggingParams: API", (unsigned long)i + 1]);
        check(harnessLegacyRepeatCalls.count == 0,
              [NSString stringWithFormat:@"panel repeat step %lu never calls legacy repeat setters", (unsigned long)i + 1]);
        harnessRepeatContext = steps[i][0].boolValue;
        harnessRepeatTrack = steps[i][1].boolValue;
        harnessReport(@"repeat-track", @"Repeat Song");
        NSInteger expectedMode = steps[i][2].integerValue;
        HARNESS_AWAIT(sentRepeatMode == expectedMode);
        check(sentRepeatMode == expectedMode,
              [NSString stringWithFormat:@"panel repeat step %lu updates card repeatMode to %ld", (unsigned long)i + 1, (long)expectedMode]);
    }

    SGSetLiveActivityEnabled(NO);
    harnessPlaying = harnessRepeatContext = harnessRepeatTrack = NO;
    app = nil;
    [defaults setVolatileDomain:@{} forName:NSArgumentDomain];
}

static UIImage *solidActivityCover(UIColor *color) {
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.scale = 1;
    format.opaque = YES;
    return [[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(64, 64) format:format] imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        [color setFill];
        [ctx fillRect:CGRectMake(0, 0, 64, 64)];
    }];
}

static MPMediaItemArtwork *activityArtworkForColor(UIColor *color) {
    UIImage *image = solidActivityCover(color);
    return [[MPMediaItemArtwork alloc] initWithBoundsSize:image.size requestHandler:^UIImage *(CGSize size) { return image; }];
}

static void artworkJPEGGating(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    extern BOOL harnessActivityOn;
    BOOL savedOn = harnessActivityOn;
    harnessActivityOn = YES;
    app = [HarnessActivityApp new];
    app.applicationState = UIApplicationStateActive;
    showing = YES;
    allowStart = YES;

    // 1. Artwork off: 1x1 tint/accent still computed, zero JPEG encodes, no cover published.
    [defaults setVolatileDomain:@{
        SGKeyLiveActivityArtwork: @NO,
        SGKeyLiveActivityColors: @(SGLiveActivityColorsArtwork),
    } forName:NSArgumentDomain];
    sentTint = nil;
    sentAccent = nil;
    sentCover = nil;
    atomic_store(&jpegEncodes, 0);
    MPMediaItemArtwork *artA = activityArtworkForColor(UIColor.systemRedColor);
    MPNowPlayingInfoCenter.defaultCenter.nowPlayingInfo = @{
        MPMediaItemPropertyTitle: @"Artwork Song A",
        MPMediaItemPropertyArtwork: artA,
    };
    harnessReport(@"activity-art-a", @"Artwork Song A");
    SGSetLiveActivityEnabled(YES);
    HARNESS_AWAIT(sentTint.length > 0 && sentAccent.length > 0);
    check(sentTint.length > 0 && sentAccent.length > 0, @"artwork-off still reads 1x1 cover tint and accent");
    check(sentCover == nil && atomic_load(&jpegEncodes) == 0, @"artwork-off skips coverJPEG encoding and publishes no cover");

    // 2. Enabling artwork mid-track with unchanged artwork object produces and publishes a JPEG.
    [defaults setVolatileDomain:@{
        SGKeyLiveActivityArtwork: @YES,
        SGKeyLiveActivityColors: @(SGLiveActivityColorsArtwork),
    } forName:NSArgumentDomain];
    [center postNotificationName:NSUserDefaultsDidChangeNotification object:defaults];
    HARNESS_AWAIT(sentCover.length > 0);
    check(sentCover.length > 0 && atomic_load(&jpegEncodes) > 0,
          @"enabling artwork mid-track with unchanged source encodes and publishes JPEG");
    unsigned int encodesAfterOn = atomic_load(&jpegEncodes);
    refresh();
    drainMain();
    check(atomic_load(&jpegEncodes) == encodesAfterOn,
          @"subsequent ticks on unchanged source do not re-encode JPEG");

    // 3. Held encode on a new track: disabling artwork mid-encode prevents publishing the pending JPEG,
    // while still preserving the 1x1 tint, and re-enabling later on the unchanged source produces the JPEG.
    sentTint = nil;
    sentCover = nil;
    atomic_store(&jpegHeld, false);
    atomic_store(&jpegFinished, false);
    jpegRelease = dispatch_semaphore_create(0);
    holdJPEG = YES;
    MPMediaItemArtwork *artB = activityArtworkForColor(UIColor.systemBlueColor);
    MPNowPlayingInfoCenter.defaultCenter.nowPlayingInfo = @{
        MPMediaItemPropertyTitle: @"Artwork Song B",
        MPMediaItemPropertyArtwork: artB,
    };
    harnessReport(@"activity-art-b", @"Artwork Song B");
    HARNESS_AWAIT(atomic_load(&jpegHeld));
    check(atomic_load(&jpegHeld), @"new track enters held coverJPEG encode");
    [defaults setVolatileDomain:@{
        SGKeyLiveActivityArtwork: @NO,
        SGKeyLiveActivityColors: @(SGLiveActivityColorsArtwork),
    } forName:NSArgumentDomain];
    [center postNotificationName:NSUserDefaultsDidChangeNotification object:defaults];
    drainMain();
    dispatch_semaphore_signal(jpegRelease);
    HARNESS_AWAIT(atomic_load(&jpegFinished) && sentTint.length > 0);
    drainMain();
    check(sentCover == nil && sentTint.length > 0,
          @"disabling artwork during a held encode preserves tint and cannot publish the pending JPEG");

    // Re-enabling artwork on the unchanged source (artB) now encodes and publishes the JPEG.
    unsigned int encodesBeforeReenable = atomic_load(&jpegEncodes);
    [defaults setVolatileDomain:@{
        SGKeyLiveActivityArtwork: @YES,
        SGKeyLiveActivityColors: @(SGLiveActivityColorsArtwork),
    } forName:NSArgumentDomain];
    [center postNotificationName:NSUserDefaultsDidChangeNotification object:defaults];
    HARNESS_AWAIT(sentCover.length > 0);
    check(sentCover.length > 0 && atomic_load(&jpegEncodes) > encodesBeforeReenable,
          @"re-enabling artwork after a discarded held encode produces JPEG for unchanged source");

    // 4. Held encode started from an already-tinted unchanged source (off -> on -> off while held):
    // disabling cancels the pending cover request so releasing it cannot publish a JPEG.
    [defaults setVolatileDomain:@{
        SGKeyLiveActivityArtwork: @NO,
        SGKeyLiveActivityColors: @(SGLiveActivityColorsArtwork),
    } forName:NSArgumentDomain];
    [center postNotificationName:NSUserDefaultsDidChangeNotification object:defaults];
    drainMain();
    sentTint = nil;
    sentCover = nil;
    MPMediaItemArtwork *artC = activityArtworkForColor(UIColor.systemGreenColor);
    MPNowPlayingInfoCenter.defaultCenter.nowPlayingInfo = @{
        MPMediaItemPropertyTitle: @"Artwork Song C",
        MPMediaItemPropertyArtwork: artC,
    };
    harnessReport(@"activity-art-c", @"Artwork Song C");
    HARNESS_AWAIT(sentTint.length > 0);
    check(sentCover == nil, @"track C starts tinted without cover while artwork is off");
    atomic_store(&jpegHeld, false);
    atomic_store(&jpegFinished, false);
    jpegRelease = dispatch_semaphore_create(0);
    holdJPEG = YES;
    [defaults setVolatileDomain:@{
        SGKeyLiveActivityArtwork: @YES,
        SGKeyLiveActivityColors: @(SGLiveActivityColorsArtwork),
    } forName:NSArgumentDomain];
    [center postNotificationName:NSUserDefaultsDidChangeNotification object:defaults];
    HARNESS_AWAIT(atomic_load(&jpegHeld));
    check(atomic_load(&jpegHeld), @"toggling artwork on for already-tinted track C enters held coverJPEG encode");
    [defaults setVolatileDomain:@{
        SGKeyLiveActivityArtwork: @NO,
        SGKeyLiveActivityColors: @(SGLiveActivityColorsArtwork),
    } forName:NSArgumentDomain];
    [center postNotificationName:NSUserDefaultsDidChangeNotification object:defaults];
    drainMain();
    NSUInteger sendsBeforeRelease = sends;
    dispatch_semaphore_signal(jpegRelease);
    HARNESS_AWAIT(atomic_load(&jpegFinished));
    check(atomic_load(&jpegFinished), @"held coverJPEG encode finishes after release");
    drainMain();
    check(sentCover == nil && sends == sendsBeforeRelease,
          @"disabling artwork cancels held cover-only encode on already-tinted track without publishing");

    // 5. B4: placeholder cover published with artwork on -> real cover arrives on same track while
    // held -> disabling artwork mid-encode updates tint to the real cover and discards the pending JPEG
    // without reusing the placeholder JPEG when artwork is re-enabled.
    [defaults setVolatileDomain:@{
        SGKeyLiveActivityArtwork: @YES,
        SGKeyLiveActivityColors: @(SGLiveActivityColorsArtwork),
    } forName:NSArgumentDomain];
    [center postNotificationName:NSUserDefaultsDidChangeNotification object:defaults];
    sentTint = nil;
    sentCover = nil;
    MPMediaItemArtwork *artPlaceholder = activityArtworkForColor(UIColor.systemRedColor);
    MPNowPlayingInfoCenter.defaultCenter.nowPlayingInfo = @{
        MPMediaItemPropertyTitle: @"Artwork Song D",
        MPMediaItemPropertyArtwork: artPlaceholder,
    };
    harnessReport(@"activity-art-d", @"Artwork Song D");
    HARNESS_AWAIT(sentTint.length > 0 && sentCover.length > 0);
    NSString *placeholderTint = [sentTint copy];
    NSData *placeholderCover = [sentCover copy];
    atomic_store(&jpegHeld, false);
    atomic_store(&jpegFinished, false);
    jpegRelease = dispatch_semaphore_create(0);
    holdJPEG = YES;
    MPMediaItemArtwork *artReal = activityArtworkForColor(UIColor.systemBlueColor);
    MPNowPlayingInfoCenter.defaultCenter.nowPlayingInfo = @{
        MPMediaItemPropertyTitle: @"Artwork Song D",
        MPMediaItemPropertyArtwork: artReal,
    };
    HARNESS_AWAIT(atomic_load(&jpegHeld));
    check(atomic_load(&jpegHeld), @"replacement cover on same track enters held coverJPEG encode");
    [defaults setVolatileDomain:@{
        SGKeyLiveActivityArtwork: @NO,
        SGKeyLiveActivityColors: @(SGLiveActivityColorsArtwork),
    } forName:NSArgumentDomain];
    [center postNotificationName:NSUserDefaultsDidChangeNotification object:defaults];
    drainMain();
    dispatch_semaphore_signal(jpegRelease);
    HARNESS_AWAIT(atomic_load(&jpegFinished) && sentTint.length > 0 && ![sentTint isEqual:placeholderTint]);
    drainMain();
    check(sentCover == nil && ![sentTint isEqual:placeholderTint],
          @"B4: disabling artwork during replacement-cover encode updates tint and omits pending JPEG");
    [defaults setVolatileDomain:@{
        SGKeyLiveActivityArtwork: @YES,
        SGKeyLiveActivityColors: @(SGLiveActivityColorsArtwork),
    } forName:NSArgumentDomain];
    [center postNotificationName:NSUserDefaultsDidChangeNotification object:defaults];
    HARNESS_AWAIT(sentCover.length > 0);
    check(sentCover.length > 0 && ![sentCover isEqual:placeholderCover],
          @"B4: re-enabling artwork encodes the replacement cover instead of reusing placeholder JPEG");

    SGSetLiveActivityEnabled(NO);
    MPNowPlayingInfoCenter.defaultCenter.nowPlayingInfo = nil;
    holdJPEG = NO;
    jpegRelease = nil;
    harnessActivityOn = savedOn;
    app = nil;
    [defaults setVolatileDomain:@{} forName:NSArgumentDomain];
}

static void metadataAndOffsetChecks(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    extern BOOL harnessActivityOn, harnessPlaying;
    BOOL savedOn = harnessActivityOn;
    harnessActivityOn = YES;
    harnessPlaying = YES;
    app = [HarnessActivityApp new];
    app.applicationState = UIApplicationStateBackground;
    showing = YES;
    allowStart = YES;

    // B3: quiet background card updates when artist or explicit metadata arrives on a same-URI report.
    [defaults setVolatileDomain:@{
        SGKeyLiveActivityView: @(SGLiveActivityPanel),
        SGKeyLiveActivityExplicitBadge: @YES,
    } forName:NSArgumentDomain];
    sentArtist = nil;
    sentExplicitBadge = NO;
    harnessReport(@"quiet-meta-track", @"Same Title");
    SGSetLiveActivityEnabled(YES);
    refresh();
    check([sentArtist isEqual:@"Artist"] && !sentExplicitBadge,
          @"B3: quiet background panel starts with initial artist and clean metadata");
    SPTPlayerState *corrected = harnessState(@"quiet-meta-track", @"Same Title");
    harnessMetadata(@{@"artist_name": @"Corrected Artist", @"is_explicit": @"true"});
    harnessReportState(SGPlayerInstance(), corrected);
    drainMain();
    check([sentArtist isEqual:@"Corrected Artist"] && sentExplicitBadge,
          @"B3: same-URI report with updated artist and explicit flag updates quiet background card");

    // B6: switching to a track with a different per-track offset refreshes the stored preference
    // snapshot so a subsequent unrelated defaults write does not re-tick.
    [defaults setVolatileDomain:@{SGKeyLiveActivityView: @(SGLiveActivityLyrics)} forName:NSArgumentDomain];
    harnessTrackOffset = 0;
    harnessLines(@[lineOf(@"First", 0, 10000), lineOf(@"Second", 10000, 20000)]);
    harnessPosition(1000);
    harnessReport(@"offset-track-a", @"Offset A");
    drainMain();
    harnessTrackOffset = 500;
    harnessReport(@"offset-track-b", @"Offset B");
    drainMain();
    NSUInteger armsBefore = arms, sendsBefore = sends;
    [defaults setVolatileDomain:@{
        SGKeyLiveActivityView: @(SGLiveActivityLyrics),
        @"unrelated.liveactivity.test": @1,
    } forName:NSArgumentDomain];
    [center postNotificationName:NSUserDefaultsDidChangeNotification object:defaults];
    drainMain();
    check(arms == armsBefore && sends == sendsBefore,
          @"B6: unrelated defaults write after per-track offset switch causes zero extra ticks or resends");

    SGSetLiveActivityEnabled(NO);
    harnessTrackOffset = 0;
    harnessPlaying = NO;
    harnessActivityOn = savedOn;
    app = nil;
    [defaults setVolatileDomain:@{} forName:NSArgumentDomain];
}

void activityChecks(void) {
    [NSUserDefaults.standardUserDefaults setVolatileDomain:@{SGKeyLiveActivityTranslation: @YES} forName:NSArgumentDomain];
    harnessLanguage = @"en";
    harnessTranslations = @{@"en": @{@"Hola": @"Hello restored"}, @"ko": @{@"Hola": @"안녕"}};
    harnessReport(@"activity-restore", @"Song");
    harnessLines(@[lineOf(@"Hola", 0, 10000)]);
    NSUInteger automaticBefore = harnessAutomaticTranslations;
    SGSetLiveActivityEnabled(YES);
    refresh();
    check([sentLine isEqual:@"Hola"] && [sentTranslation isEqual:@"Hello restored"],
          @"Live Activity restores saved generated translation without opening lyrics");

    harnessLanguage = @"ko";
    refresh();
    HARNESS_AWAIT([sentTranslation isEqual:@"안녕"]);
    check([sentTranslation isEqual:@"안녕"], @"Live Activity reloads saved translation after language change");
    harnessTranslations = nil;
    [NSNotificationCenter.defaultCenter postNotificationName:SGLyricsTranslationsDidChangeNotification object:nil];
    HARNESS_AWAIT(!sentTranslation.length);
    check(!sentTranslation.length, @"paused Live Activity clears deleted translation without a view");

    harnessTranslations = @{@"ko": @{@"Hola": @"다시"}};
    [NSNotificationCenter.defaultCenter postNotificationName:SGLyricsTranslationSavedNotification
        object:@"activity-restore" userInfo:@{@"language": @"ko"}];
    HARNESS_AWAIT([sentTranslation isEqual:@"다시"]);
    check([sentTranslation isEqual:@"다시"], @"paused Live Activity refreshes a saved translation");

    harnessHoldTranslation = YES;
    harnessLanguage = @"en";
    harnessTranslations = @{@"en": @{@"Hola": @"Stale English"}, @"ko": @{@"Hola": @"새 소스"}};
    refresh();
    harnessLanguage = @"ko";
    refresh();
    harnessHoldTranslation = NO;
    harnessDeliverTranslations();
    HARNESS_AWAIT([sentTranslation isEqual:@"새 소스"]);
    check([sentTranslation isEqual:@"새 소스"], @"late retired-language load cannot overwrite the current activity");
    harnessTranslations = @{@"ko": @{@"Hola": @"다른 소스"}};
    harnessLines(@[lineOf(@"Hola", 0, 10000)]);
    refresh();
    HARNESS_AWAIT([sentTranslation isEqual:@"다른 소스"]);
    check([sentTranslation isEqual:@"다른 소스"], @"Live Activity restores translations onto replacement source lines");
    check(harnessAutomaticTranslations == automaticBefore, @"Live Activity never starts automatic translation");
    SGSetLiveActivityEnabled(NO);
    harnessTranslations = nil;
    harnessLanguage = @"en";
    [NSUserDefaults.standardUserDefaults setVolatileDomain:@{} forName:NSArgumentDomain];
    lockedLyrics();
    lyricDeadlines();
    [NSUserDefaults.standardUserDefaults setVolatileDomain:@{SGKeyLiveActivityView: @(SGLiveActivityQueue)} forName:NSArgumentDomain];
    SGSetLiveActivityEnabled(YES);
    refresh();
    check(queueLimit == 3, @"queue view requests only the three qualifying tracks it displays");
    SGSetLiveActivityEnabled(NO);
    cardDeadlines();
    explicitBadgeUpdates();
    panelRepeatAction();
    artworkJPEGGating();
    metadataAndOffsetChecks();
}
