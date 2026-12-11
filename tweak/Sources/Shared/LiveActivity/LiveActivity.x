// Player, metadata, preference and lifecycle events update the card. Between events one deadline
// follows the lyrics or maintains the activity; an empty player needs neither. The sleep timer is
// Shared/Player/SleepTimer's, which keeps its own time; the card only sets it and shows it.
// The activity is started only while the app is in front, the one place ActivityKit allows it.
//
// The shortcuts (LiveActivityShared.swift's SGShortcutNotification) are answered here too, with the
// activity on or off: the control menu's actions, the like, Sing, and the same sleep timer, whose own clock
// runs whether anything here ticks or not.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <MediaPlayer/MediaPlayer.h>
#import <stdatomic.h>
#import "Core/SGCore.h"
#import "Shared/Player/PlayerState.h"
#import "Shared/Player/NowPlayingExtras.h"
#import "Shared/Player/SpeedPitch.h"
#import "Shared/Player/SleepTimer.h"
#import "Headers/SPTPlayer.h"
#import "Shared/Lyrics/KaraokeTiming.h"
#import "Shared/LyricsTranslation/LyricsTranslation.h"
#import "Shared/LyricsPiP/LyricsPiP.h"
#import "Shared/LockScreenLyrics/LockScreenLyrics.h"
#import "Shared/HeadGestures/HeadGestures.h"
#import "Shared/Sing/Sing.h"
#import "LiveActivity.h"

API_AVAILABLE(ios(17.0))
@interface SGLiveActivityBridge : NSObject
@property (class, nonatomic, readonly) BOOL isShowing;
@property (class, nonatomic, readonly) NSString *showingID;
+ (NSDate *)startedAtFor:(NSString *)identifier;
@property (class, nonatomic, readonly) BOOL canStart;
+ (BOOL)showWithView:(NSInteger)view paused:(BOOL)paused line:(NSString *)line nextLine:(NSString *)nextLine
              titles:(NSArray<NSString *> *)titles artists:(NSArray<NSString *> *)artists uris:(NSArray<NSString *> *)uris
                 tab:(NSInteger)tab title:(NSString *)title artist:(NSString *)artist shuffle:(BOOL)shuffle repeatMode:(NSInteger)repeatMode
            timerEnd:(NSDate *)timerEnd timerEndOfTrack:(BOOL)timerEndOfTrack timerEndOfAlbum:(BOOL)timerEndOfAlbum
                tint:(NSString *)tint trackStart:(NSDate *)trackStart trackEnd:(NSDate *)trackEnd pausedAt:(NSNumber *)pausedAt
         translation:(NSString *)translation cover:(NSData *)cover textSize:(NSInteger)textSize
           alignment:(NSInteger)alignment noLyrics:(BOOL)noLyrics withoutLyrics:(NSInteger)withoutLyrics
             colors:(NSInteger)colors accent:(NSString *)accent progressBar:(BOOL)progressBar explicitBadge:(BOOL)explicitBadge
          staleAfter:(NSTimeInterval)staleAfter showing:(NSString *)identifier;
+ (void)end;
+ (void)endBeforeExit;
@end

// The control menu's tabs, SGLyricsAttributes.Tab's values.
typedef NS_ENUM(NSInteger, SGLiveActivityTab) {
    SGLiveActivityTabControls = 0,
    SGLiveActivityTabQueue,
    SGLiveActivityTabTimer,
};

extern NSNotificationName const SGKaraokeLookupReadyNotification;
extern BOOL SGKaraokeLookupEnded(NSString *trackID);
extern id SGKaraokeObserveLinesKept(void (^changed)(NSNotification *));
// Seconds between attempts to start one, so a refused request (activities turned off) is not retried every tick.
static const NSTimeInterval kStartRetry = 10;
// Active and foreground cards refresh every kRefresh so a stale date of kStaleAfter (three times kRefresh)
// runs out promptly if Spotify is killed. Quiet background states stop the unchanged 20 s resend and adopt
// kQuietStaleAfter instead, accepting a longer stale window on process loss.
static const NSTimeInterval kRefresh = 20;
static const NSTimeInterval kStaleAfter = kRefresh * 3;
// iOS ends a card 8 h after it starts and leaves it frozen on the lock screen for up to 4 h more. With Spotify in
// front, a card older than kRenewAfter (or of unknown age) is swapped for a fresh one; in the
// background, where none can start, the card is ended at kEndAfter, just short of the 8 h, so it goes rather than freezes.
static const NSTimeInterval kRenewAfter = 60 * 60;
static const NSTimeInterval kEndAfter = 8 * 60 * 60 - 5 * 60;
static const NSTimeInterval kQuietStaleAfter = kEndAfter;
// Tracks up next: the queue view shows three on the lock screen and in the Dynamic Island, the
// control menu's queue tab three.
static const NSUInteger kUpNextQueue = 3;
static const NSUInteger kUpNextPanel = 3;
// The cover goes to the card in the state itself, which ActivityKit caps at 4 KB with everything else in
// it and encodes as JSON, the cover in base64: this many bytes of JPEG come to about 1.9 KB of it.
static const NSUInteger kCoverBytes = 1400;
// A new state takes about this long to show on the card, so the line is picked this far ahead and
// lands as it is sung rather than a beat after.
static const NSInteger kRenderLeadMs = 800;
// A track start this close to the one sent is the same start, rounded the other way.
static const NSTimeInterval kStartSlack = 1.5;
// The card's background is at most this light, as relative luminance (about #383838), so every white on
// it keeps 4.5:1: the dimmest, at 0.6, comes to about 5.3:1 there, the line itself over 11:1.
static const double kTintLuminance = 0.04;
// Colors' Artwork accent is at least this light, as relative luminance: about Spotify's green's, so a lit chip
// reads as well as it does in Spotify's colors, and text in it keeps over 5:1 on the lightest card,
// (0.48 + 0.05) / (0.04 + 0.05).
static const double kAccentLuminance = 0.48;

static dispatch_source_t sg_timer;
// Armed snapshot from the last tick: unchanged periodic player reports are ignored.
static NSInteger sg_armedMs = -1;
static double sg_armedSpeed = 1;
static NSDate *sg_armedAt;
static BOOL sg_armedPaused;
static NSString *sg_armedTrack;
static NSArray *sg_armedTrackMark;
static NSArray<NSString *> *sg_armedQueue;
static NSString *sg_shown;
static BOOL sg_sentQuiet;
static NSInteger sg_sentRepeatMode = -1;
static NSString *sg_missingLyrics;
static NSDate *sg_lastStart, *sg_refusedAt;
static NSDate *sg_lastSent;
static NSDate *sg_ageDeadline;
static SGLiveActivityTab sg_tab;
// After PiP, wait for playback before restoring the card; send() already waits for foreground.
static BOOL sg_pipResumePending;
static NSString *sg_translationTrack, *sg_translationLanguage;
static NSArray<SGKaraokeLine *> *sg_translationLines;
static NSUInteger sg_translationRevision;
static NSUInteger sg_lineRevision;
static NSArray *sg_activityPrefs;

static NSArray *activityPreferences(void) {
    return @[
        @(SGFlag(SGKeyLiveActivity, NO)),
        @(SGInt(SGKeyLiveActivityView, SGLiveActivityLyrics)),
        @(SGInt(SGKeyLiveActivityTextSize, SGLiveActivityTextMedium)),
        @(SGInt(SGKeyLiveActivityAlignment, SGLiveActivityAlignCenter)),
        @(SGInt(SGKeyLiveActivityWithoutLyrics, SGLiveActivityWithoutLyricsNote)),
        @(SGEnabled(SGKeyLiveActivityArtwork)),
        @(SGInt(SGKeyLiveActivityColors, SGLiveActivityColorsSpotify)),
        @(SGEnabled(SGKeyLiveActivityProgressBar)),
        @(SGFlag(SGKeyLiveActivityExplicitBadge, NO)),
        @(SGFlag(SGKeyLiveActivityTranslation, NO)),
        SGLyricsGeminiLanguage() ?: @"",
        SGLyricsShownLineTag() ?: @"",
        @(SGKaraokeDelayMs()),
    ];
}

static void tick(void) API_AVAILABLE(ios(17.0));
static BOOL sg_absentInBackground;

BOOL SGLiveActivityLyricsActive(void) {
    if (@available(iOS 17.0, *)) {
        return sg_timer && SGInt(SGKeyLiveActivityView, SGLiveActivityLyrics) == SGLiveActivityLyrics
            && !SGLyricsPiPActive() && SGLiveActivityBridge.isShowing;
    }
    return NO;
}

// An enabled but idle owner keeps a disarmed source. A strict GCD deadline, unlike a
// run-loop timer, can deliver the next line while the locked phone is playing audio.
static void wakeIn(NSTimeInterval seconds, dispatch_time_t deadline) {
    dispatch_time_t when = !isfinite(seconds) || seconds < 0 ? DISPATCH_TIME_FOREVER :
        dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC));
    dispatch_source_set_timer(sg_timer, MIN(when, deadline), DISPATCH_TIME_FOREVER, 10 * NSEC_PER_MSEC);
}

// Sends `shown`, what the activity is to show as one string, unless it is showing that already and still
// within its refresh/age window. In a quiet background state, unchanged resends are skipped after adopting
// kQuietStaleAfter and only real deadlines (age, sleep, lyric) wake the timer.
static NSTimeInterval send(NSString *shown, BOOL quiet, BOOL (^show)(NSTimeInterval staleAfter, NSString *identifier)) API_AVAILABLE(ios(17.0)) {
    BOOL background = UIApplication.sharedApplication.applicationState != UIApplicationStateActive;
    BOOL quietBackground = background && quiet;
    NSTimeInterval staleAfter = quietBackground ? kQuietStaleAfter : kStaleAfter;
    BOOL samePayload = [shown isEqualToString:sg_shown] && sg_sentQuiet == quietBackground;
    // ActivityKit is asked only when there is something to send or a refresh/age deadline has arrived:
    // each question is a round trip to the system, and this runs at every tick.
    if (samePayload) {
        NSTimeInterval ageRemaining = sg_ageDeadline ? sg_ageDeadline.timeIntervalSinceNow : INFINITY;
        if (quietBackground) {
            if (ageRemaining > 0) return ageRemaining;
        } else {
            NSTimeInterval remaining = MIN(kRefresh + sg_lastSent.timeIntervalSinceNow, ageRemaining);
            if (remaining > 0) return remaining;
        }
    }
    NSString *showing = SGLiveActivityBridge.showingID;
    NSDate *started = showing ? [SGLiveActivityBridge startedAtFor:showing] : nil;
    NSTimeInterval age = started ? -started.timeIntervalSinceNow : 0;
    // In front, only when a fresh one can start: activities turned off since would leave none.
    NSTimeInterval limit = background ? kEndAfter : kRenewAfter;
    sg_ageDeadline = started && age < limit ? [started dateByAddingTimeInterval:limit] : nil;
    if (showing && (background ? age >= limit : (!started || age >= limit) && SGLiveActivityBridge.canStart)) {
        SGLog(@"live activity: %.0f min old, %@", age / 60, background ? @"ended before iOS freezes it" : @"started again");
        [SGLiveActivityBridge end];
        sg_lastStart = nil;
        sg_ageDeadline = nil;
        showing = nil;
    }
    if (!showing) {
        if (background) {
            static NSUInteger told;
            if (told++ < 5) SGLog(@"live activity: none showing, not sent in the background");
            BOOL wasAbsent = sg_absentInBackground;
            sg_absentInBackground = YES;
            sg_shown = nil;
            sg_sentQuiet = NO;
            if (!wasAbsent) [NSNotificationCenter.defaultCenter postNotificationName:SGLiveActivityDidChangeNotification object:nil];
            return INFINITY;
        }
        if (sg_lastStart && -sg_lastStart.timeIntervalSinceNow < kStartRetry)
            return kStartRetry + sg_lastStart.timeIntervalSinceNow;
        sg_lastStart = [NSDate date];
    } else if (samePayload && quietBackground) {
        return sg_ageDeadline ? MAX(0, sg_ageDeadline.timeIntervalSinceNow) : INFINITY;
    }
    if (!show(staleAfter, showing) && !showing) {
        sg_refusedAt = [NSDate date];
        sg_shown = nil;
        sg_sentQuiet = NO;
        return kStartRetry;
    }
    sg_shown = shown;
    sg_refusedAt = nil;
    sg_sentQuiet = quietBackground;
    sg_lastSent = [NSDate date];
    NSTimeInterval ageRemaining = sg_ageDeadline ? MAX(0, sg_ageDeadline.timeIntervalSinceNow) : INFINITY;
    return quietBackground ? ageRemaining : MIN(kRefresh, ageRemaining);
}

// 0 off, 1 the playlist or album, 2 the track.
static NSInteger repeatModeOf(SPTPlayerOptions *options) {
    return options.repeatingTrack ? 2 : options.repeatingContext ? 1 : 0;
}

// Distinguish an answered miss (or plain text) from a lookup that hasn't answered yet.
static NSArray<SGKaraokeLine *> *timedLinesForCard(NSString *trackID, NSArray<SGKaraokeLine *> *lines, BOOL *none) {
    if (!lines) {
        SGKaraokeRequestLyrics(trackID);
        if (trackID && ![trackID isEqualToString:sg_missingLyrics]) {
            sg_missingLyrics = trackID;
            SGLog(@"live activity: no lyrics yet for %@", trackID);
        }
    }
    if (lines && SGKaraokePublishedTiming(lines) == SGKaraokeTimingNone) lines = nil;
    *none = !lines && SGKaraokeLookupEnded(trackID);
    return lines;
}

// The line being sung and the one after it; before the first line, between lines and without lyrics
// at all, a note holds the place. `none` says the track has no timed lines to follow, no lyrics or plain text,
// and only once a look for them has ended and no other is under way: a look that never ends, as with
// EeveeSpotify answering the lyrics, leaves the track in the note's place without the line saying so.
static NSString *lyricsLine(NSString *trackID, NSInteger position, BOOL paused, NSString **next,
                            NSString **translation, BOOL *none, NSInteger *until) API_AVAILABLE(ios(17.0)) {
    NSArray<SGKaraokeLine *> *lines = SGKaraokeLinesForTrack(trackID);
    if (lines.count && SGFlag(SGKeyLiveActivityTranslation, NO)) {
        NSString *language = SGLyricsGeminiLanguage();
        if (![trackID isEqual:sg_translationTrack] || ![language isEqual:sg_translationLanguage]
            || lines != sg_translationLines) {
            sg_translationTrack = trackID;
            sg_translationLanguage = language;
            sg_translationLines = lines;
            NSUInteger revision = ++sg_translationRevision;
            // Restore only: an activity must never start an automatic translation.
            SGLyricsLoadTranslation(trackID, language, lines, ^BOOL {
                return sg_timer && revision == sg_translationRevision
                    && [trackID isEqual:SGKaraokePlayingTrack()] && [language isEqual:SGLyricsGeminiLanguage()]
                    && lines == SGKaraokeLinesForTrack(trackID) && SGFlag(SGKeyLiveActivityTranslation, NO);
            }, ^{ sg_lineRevision++; tick(); });
        }
    } else if (sg_translationTrack) {
        sg_translationTrack = nil;
        sg_translationRevision++;
    }
    lines = timedLinesForCard(trackID, lines, none);
    BOOL hasPosition = position >= 0;
    if (hasPosition) {
        position += (paused ? 0 : kRenderLeadMs) - SGKaraokeDelayMs();
    }
    // With two voices at once, the one that came in first, and the one singing over it as the next.
    NSInteger ms;
    NSInteger index = SGKaraokePublishedLead(lines, position, &ms);
    if (!paused && hasPosition) *until = ms;
    SGKaraokeLine *current = index < 0 ? nil : lines[index];
    BOOL nextFarOff = current && (index + 1 == (NSInteger)lines.count || lines[index + 1].start - position > SGKaraokeBreakMs);
    BOOL rest = !current || (position > current.end + SGKaraokeBreakMs && nextFarOff);
    static NSArray *source;
    static NSString *track, *tag, *line, *following, *subtitle, *rawTranslation;
    static NSUInteger revision;
    static NSInteger lastIndex;
    static BOOL lastRest;
    NSString *reading = SGLyricsShownLineTag();
    NSString *raw = SGFlag(SGKeyLiveActivityTranslation, NO) ? current.translation : nil;
    if (line && source == lines && revision == sg_lineRevision && [track isEqual:trackID] &&
        lastIndex == index && lastRest == rest && [tag isEqual:reading] && raw == rawTranslation) {
        *next = following;
        *translation = subtitle;
        return line;
    }
    source = lines; revision = sg_lineRevision; track = trackID; tag = reading;
    lastIndex = index; lastRest = rest; rawTranslation = raw;
    // Each line as the lyrics show it: the larger of the words and their pronunciation (SGLyricsShownLine).
    *next = following = index + 1 < (NSInteger)lines.count ? SGKaraokeLineText(SGLyricsShownLine(trackID, lines, index + 1, NULL)) : @"";
    if (rest) { subtitle = nil; return line = @"♪"; }
    // Under it the translation, when the card is set to show one and the line has it; else the other of the two.
    SGKaraokeLine *under = nil;
    SGKaraokeLine *shown = SGLyricsShownLine(trackID, lines, index, &under);
    NSString *translated = raw ? SGLyricsShownTranslation(current) : nil;
    *translation = subtitle = translated.length || !under ? translated : SGKaraokeLineText(under);
    return line = SGKaraokeLineText(shown);
}

// The cover for the card, read once a track from Spotify's now playing artwork: its color, darkened so
// white text keeps its contrast, and a small JPEG of it. At a track change the player moves a moment
// before Spotify hands over the new artwork, so it is read only once the now playing title is the
// track's (as Shared/LockScreenLyrics/LyricsArtwork.x does); until then the last track's stays. Spotify
// hands over a placeholder first and the cover after it, a new artwork object each time, so a new
// object for the same track is read again.
static NSString *sg_artTrack, *sg_tint, *sg_accent;
static NSData *sg_cover;
static __weak id sg_artPublishedObject, sg_artPendingObject;
static NSString *sg_artPendingTrack;
static BOOL sg_artIncludesCover, sg_artPendingCover;
static NSUInteger sg_artRequestRevision;
static NSUInteger sg_artPublishedRevision;

static dispatch_queue_t artworkQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("spotifyglass.liveActivity.artwork",
            dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));
    });
    return queue;
}

// The cover at the largest of a few sizes whose JPEG fits kCoverBytes, drawn in device RGB so no color
// profile rides along; nil when none fits.
static NSData *coverJPEG(CGImageRef image) {
    for (NSNumber *side in @[@56, @48, @40, @32]) {
        size_t pixels = side.unsignedIntegerValue;
        CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
        CGContextRef context = CGBitmapContextCreate(NULL, pixels, pixels, 8, 0, space, (CGBitmapInfo)kCGImageAlphaNoneSkipLast);
        CGColorSpaceRelease(space);
        if (!context) return nil;
        CGContextSetInterpolationQuality(context, kCGInterpolationHigh);
        CGContextDrawImage(context, CGRectMake(0, 0, pixels, pixels), image);
        CGImageRef small = CGBitmapContextCreateImage(context);
        CGContextRelease(context);
        NSData *data = small ? UIImageJPEGRepresentation([UIImage imageWithCGImage:small], 0.5) : nil;
        CGImageRelease(small);
        if (data.length && data.length <= kCoverBytes) return data;
    }
    return nil;
}

// A channel of 0 to 255 as light, the sRGB curve undone.
static double linear(double channel) {
    channel /= 255;
    return channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4);
}

// The card's background, RRGGBB: at most 0.55 of the cover's color, the rest black, and darker still
// until it is no lighter than kTintLuminance. At a fixed 0.55 a white or yellow cover came out #8C8C8C.
static NSString *tintOf(double red, double green, double blue) {
    double keep = 0.55;
    while (keep > 0 && 0.2126 * linear(red * keep) + 0.7152 * linear(green * keep) + 0.0722 * linear(blue * keep) > kTintLuminance) keep -= 0.01;
    keep = MAX(keep, 0);
    return [NSString stringWithFormat:@"%02X%02X%02X", (int)(red * keep), (int)(green * keep), (int)(blue * keep)];
}

// Colors' Artwork accent, RRGGBB: the cover's color mixed with white until it is at least kAccentLuminance.
static NSString *accentOf(double red, double green, double blue) {
    double white = 0;
    while (white < 1 && 0.2126 * linear(red + (255 - red) * white) + 0.7152 * linear(green + (255 - green) * white)
                        + 0.0722 * linear(blue + (255 - blue) * white) < kAccentLuminance) white += 0.02;
    white = MIN(white, 1);
    return [NSString stringWithFormat:@"%02X%02X%02X", (int)(red + (255 - red) * white), (int)(green + (255 - green) * white),
            (int)(blue + (255 - blue) * white)];
}

static void readArtwork(SPTPlayerState *state, NSString *trackID) API_AVAILABLE(ios(17.0)) {
    if (!trackID) return;
    NSDictionary *info = MPNowPlayingInfoCenter.defaultCenter.nowPlayingInfo;
    if (![info[MPMediaItemPropertyTitle] isEqual:state.track.trackTitle]) return;
    MPMediaItemArtwork *artwork = info[MPMediaItemPropertyArtwork];
    BOOL wantCover = SGEnabled(SGKeyLiveActivityArtwork);
    BOOL haveCurrent = [trackID isEqualToString:sg_artTrack] && artwork == sg_artPublishedObject;
    BOOL pendingCurrent = [trackID isEqualToString:sg_artPendingTrack] && artwork == sg_artPendingObject;
    if (pendingCurrent && !wantCover && sg_artPendingCover && haveCurrent) {
        sg_artPendingTrack = nil;
        sg_artPendingObject = nil;
        sg_artPendingCover = NO;
        sg_artRequestRevision++;
        return;
    }
    if ((haveCurrent && (!wantCover || sg_artIncludesCover))
        || (pendingCurrent && (!wantCover || sg_artPendingCover))) return;
    UIImage *image = [artwork isKindOfClass:MPMediaItemArtwork.class] ? [artwork imageWithSize:CGSizeMake(64, 64)] : nil;
    CGImageRef cgImage = image.CGImage;
    if (!cgImage) {
        sg_artPendingTrack = nil;
        sg_artPendingObject = nil;
        sg_artPendingCover = NO;
        sg_artRequestRevision++;
        return;
    }
    CGImageRetain(cgImage);
    NSString *requestedTrack = [trackID copy];
    __weak MPMediaItemArtwork *requestedObject = artwork;
    sg_artPendingTrack = requestedTrack;
    sg_artPendingObject = artwork;
    sg_artPendingCover = wantCover;
    NSUInteger revision = ++sg_artRequestRevision;
    dispatch_async(artworkQueue(), ^{
        unsigned char pixel[4] = {0};
        NSString *tint = nil, *accent = nil;
        NSData *cover = nil;
        CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
        CGContextRef context = CGBitmapContextCreate(pixel, 1, 1, 8, 4, space, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
        CGColorSpaceRelease(space);
        if (context) {
            CGContextSetInterpolationQuality(context, kCGInterpolationMedium);
            CGContextDrawImage(context, CGRectMake(0, 0, 1, 1), cgImage);
            CGContextRelease(context);
            tint = tintOf(pixel[0], pixel[1], pixel[2]);
            accent = accentOf(pixel[0], pixel[1], pixel[2]);
            if (wantCover) cover = coverJPEG(cgImage);
        }
        (void)image;
        CGImageRelease(cgImage);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (revision != sg_artRequestRevision) return;
            sg_artPendingTrack = nil;
            sg_artPendingObject = nil;
            sg_artPendingCover = NO;
            if (!sg_timer || SGLyricsPiPActive() || sg_absentInBackground
                || !SGFlag(SGKeyLiveActivity, NO) || !SGLiveActivityAllowedByInstall()
                || ![requestedTrack isEqualToString:SGKaraokePlayingTrack()]) {
                return;
            }
            if (!tint || !accent) return;
            BOOL keepCover = wantCover && SGEnabled(SGKeyLiveActivityArtwork);
            sg_artTrack = requestedTrack;
            sg_artPublishedObject = requestedObject;
            sg_tint = tint;
            sg_accent = accent;
            sg_cover = keepCover ? cover : nil;
            sg_artIncludesCover = keepCover;
            sg_artPublishedRevision = revision;
            static int logged;
            if (logged++ < 6) SGLog(@"live activity: cover of %@, %lu bytes", requestedTrack, (unsigned long)sg_cover.length);
            tick();
        });
    });
}

// The repeat mode and visible upcoming-track fields (title, artist, URI) shown by the queue and panel
// views; empty in the lyrics view, which shows neither.
static NSArray<NSString *> *queueSnapshot(NSInteger view, NSInteger repeatMode,
                                          NSArray<NSString *> *titles, NSArray<NSString *> *artists, NSArray<NSString *> *uris) {
    if (view == SGLiveActivityLyrics) return @[];
    NSMutableArray<NSString *> *items = [NSMutableArray arrayWithCapacity:1 + uris.count * 3];
    [items addObject:@(repeatMode).stringValue];
    for (NSUInteger i = 0; i < uris.count; i++) {
        [items addObject:titles[i] ?: @""];
        [items addObject:artists[i] ?: @""];
        [items addObject:uris[i] ?: @""];
    }
    return items;
}

static NSArray<NSString *> *queueMark(SPTPlayerState *state) {
    NSInteger view = SGInt(SGKeyLiveActivityView, SGLiveActivityLyrics);
    if (view == SGLiveActivityLyrics) return @[];
    NSInteger repeatMode = view == SGLiveActivityPanel ? repeatModeOf(state.options) : 0;
    NSUInteger limit = view == SGLiveActivityQueue ? kUpNextQueue : kUpNextPanel;
    NSMutableArray<NSString *> *items = [NSMutableArray arrayWithObject:@(repeatMode).stringValue];
    for (SPTPlayerTrack *track in SGPlayerUpcomingTracks(state, limit)) {
        [items addObject:track.trackTitle ?: @""];
        [items addObject:track.artistName ?: @""];
        [items addObject:SGURIString(track.URI) ?: @""];
    }
    return items;
}

static BOOL trackIsExplicit(SPTPlayerTrack *track) {
    NSDictionary *meta = track.metadata;
    return [meta isKindOfClass:NSDictionary.class]
        && ([@"true" isEqual:meta[@"is_explicit"]] || [@"true" isEqual:meta[@"is_19_plus"]]);
}

static NSArray *trackMark(SPTPlayerState *state) {
    SPTPlayerTrack *track = state.track;
    double duration = [state respondsToSelector:@selector(duration)] ? state.duration : 0;
    BOOL shuffle = SGInt(SGKeyLiveActivityView, SGLiveActivityLyrics) == SGLiveActivityPanel && state.options.shufflingContext;
    return @[
        SGURIString(track.URI) ?: @"",
        track.trackTitle ?: @"",
        track.artistName ?: @"",
        @(trackIsExplicit(track)),
        @(shuffle),
        @(isfinite(duration) && duration > 0 ? duration : 0),
    ];
}

static void clearArmed(void) {
    sg_armedMs = -1;
    sg_armedSpeed = 1;
    sg_armedAt = nil;
    sg_armedPaused = NO;
    sg_armedTrack = nil;
    sg_armedTrackMark = nil;
    sg_armedQueue = nil;
}

static void tick(void) API_AVAILABLE(ios(17.0)) {
    if (!sg_timer) return;
    if (sg_refusedAt && UIApplication.sharedApplication.applicationState == UIApplicationStateActive) {
        NSTimeInterval remaining = kStartRetry + sg_refusedAt.timeIntervalSinceNow;
        if (remaining > 0) {
            wakeIn(remaining, DISPATCH_TIME_FOREVER);
            return;
        }
    }
    SPTPlayerState *state = SGPlayerState() ?: [(id<SPTPlayer>)SGKaraokePlayer() state];
    SPTPlayerTrack *track = state.track;
    if (SGLyricsPiPActive() || !track.trackTitle.length ||
        (sg_pipResumePending && (!state.isPlaying || state.isPaused))) {
        clearArmed();
        wakeIn(INFINITY, DISPATCH_TIME_FOREVER);
        return;
    }
    sg_pipResumePending = NO;
    NSString *trackID = SGKaraokePlayingTrack();

    NSInteger view = SGInt(SGKeyLiveActivityView, SGLiveActivityLyrics);
    BOOL paused = state.isPaused;
    if (sg_absentInBackground) return;
    NSString *line = @"", *next = @"", *translation = nil;
    BOOL noLyrics = NO;
    NSDate *positionDate = NSDate.date;
    dispatch_time_t sampledAt = dispatch_time(DISPATCH_TIME_NOW, 0);
    NSInteger position = SGKaraokePositionMs(), until = -1;
    if (view == SGLiveActivityLyrics) line = lyricsLine(trackID, position, paused, &next, &translation, &noLyrics, &until);
    NSInteger textSize = view == SGLiveActivityLyrics ? SGInt(SGKeyLiveActivityTextSize, SGLiveActivityTextMedium) : SGLiveActivityTextMedium;
    NSInteger alignment = SGInt(SGKeyLiveActivityAlignment, SGLiveActivityAlignCenter);
    NSInteger withoutLyrics = SGInt(SGKeyLiveActivityWithoutLyrics, SGLiveActivityWithoutLyricsNote);
    readArtwork(state, trackID);
    BOOL sameArtwork = trackID && [sg_artTrack isEqualToString:trackID];
    NSString *tint = sameArtwork ? sg_tint : nil;
    // Artwork off: no cover anywhere, the Dynamic Island's note in its place; the color is still the cover's.
    NSData *cover = (sameArtwork && SGEnabled(SGKeyLiveActivityArtwork)) ? sg_cover : nil;
    NSInteger colors = SGInt(SGKeyLiveActivityColors, SGLiveActivityColorsSpotify);
    NSString *accent = (sameArtwork && colors == SGLiveActivityColorsArtwork) ? sg_accent : nil;
    BOOL progressBar = SGEnabled(SGKeyLiveActivityProgressBar);
    NSDictionary *meta = track.metadata;
    BOOL trackExplicit = [meta isKindOfClass:NSDictionary.class]
        && ([@"true" isEqual:meta[@"is_explicit"]] || [@"true" isEqual:meta[@"is_19_plus"]]);
    BOOL showExplicit = trackExplicit && SGFlag(SGKeyLiveActivityExplicitBadge, NO);
    // The bar runs by itself from where the track started; paused, it holds at the share played.
    double duration = [state respondsToSelector:@selector(duration)] ? state.duration : 0;
    NSDate *trackStart = nil, *trackEnd = nil;
    NSNumber *pausedAt = nil;
    static NSDate *sentStart;
    double rate = state.playbackSpeed;
    // Sing clamps the new track to zero while the previous track is still audible.
    BOOL heldStart = progressBar && !paused && duration > 0 && position == 0 && SGSingLeadOf(state) > 0;
    if (duration > 0 && position >= 0 && (paused || (isfinite(rate) && rate > 0))) {
        double played = position / 1000.0;
        // A paused bar uses its fraction, not dates; no rate is needed while stopped.
        double timelineRate = paused ? 1 : rate;
        trackStart = [positionDate dateByAddingTimeInterval:-played / timelineRate];
        if (!heldStart) trackStart = [NSDate dateWithTimeIntervalSince1970:round(trackStart.timeIntervalSince1970)];
        // Playing, the start only moves on a seek or a new track; paused, it creeps on with the clock and
        // the bar is drawn from pausedAt, so it is left out of what tells a new state.
        if (paused) pausedAt = @(MIN(1, played / duration));
        else if (sentStart && fabs([trackStart timeIntervalSinceDate:sentStart]) < kStartSlack) trackStart = sentStart;
        else sentStart = trackStart;
        trackEnd = [trackStart dateByAddingTimeInterval:duration / timelineRate];
    }

    NSMutableArray<NSString *> *titles = [NSMutableArray array], *artists = [NSMutableArray array], *uris = [NSMutableArray array];
    if (view != SGLiveActivityLyrics) {
        NSUInteger limit = view == SGLiveActivityQueue ? kUpNextQueue : kUpNextPanel;
        for (SPTPlayerTrack *upcoming in SGPlayerUpcomingTracks(state, limit)) {
            [titles addObject:upcoming.trackTitle];
            [artists addObject:upcoming.artistName ?: @""];
            [uris addObject:SGURIString(upcoming.URI)];
        }
    }

    BOOL panel = view == SGLiveActivityPanel;
    // Every view sends the track, which Apple Watch and CarPlay show beside the cover.
    NSString *title = track.trackTitle ?: @"", *artist = track.artistName ?: @"";
    BOOL shuffle = panel && state.options.shufflingContext;
    NSInteger repeatMode = panel ? repeatModeOf(state.options) : 0;
    NSInteger tab = panel ? sg_tab : 0;
    SGSleepTimerMode sleepMode = SGSleepTimerCurrentMode();
    NSDate *sleepEnd = SGSleepTimerEnd();
    // The card's deadline can run just before SleepTimer's expiry callback on main.
    // Its absolute end has passed either way; don't show Add/Cancel or rearm for the past.
    if (sleepMode == SGSleepTimerAtTime && sleepEnd.timeIntervalSinceNow <= 0) {
        sleepMode = SGSleepTimerOff;
        sleepEnd = nil;
    }

    NSMutableArray<NSString *> *parts = [NSMutableArray arrayWithObjects:@(view).stringValue, paused ? @"1" : @"0", line, next,
        @(tab).stringValue, title, artist, shuffle ? @"1" : @"0", @(repeatMode).stringValue,
        @((long long)sleepEnd.timeIntervalSince1970).stringValue, @(sleepMode).stringValue, tint ?: @"", translation ?: @"",
        paused ? @"" : @((long long)trackStart.timeIntervalSince1970).stringValue, paused ? @(round(pausedAt.doubleValue * 100)).stringValue : @"",
        paused ? @"" : @((long long)trackEnd.timeIntervalSince1970).stringValue,
        cover ? [NSString stringWithFormat:@"%@:%lu", sg_artTrack ?: @"", (unsigned long)sg_artPublishedRevision] : @"", @(textSize).stringValue, @(alignment).stringValue, noLyrics ? @"1" : @"0",
        @(withoutLyrics).stringValue, @(colors).stringValue, accent ?: @"", progressBar ? @"1" : @"0", showExplicit ? @"1" : @"0", nil];
    for (NSUInteger i = 0; i < titles.count; i++) [parts addObject:[NSString stringWithFormat:@"%@\t%@\t%@", titles[i], artists[i], uris[i]]];
    NSTimeInterval lyricWait = (until > 0 && isfinite(rate) && rate > 0) ? until / (1000.0 * rate) : INFINITY;
    BOOL quiet = !heldStart && (paused || lyricWait > kRefresh);
    NSTimeInterval wait = send([parts componentsJoinedByString:@"\n"], quiet, ^BOOL(NSTimeInterval staleAfter, NSString *identifier) {
        BOOL ok = [SGLiveActivityBridge showWithView:view paused:paused line:line nextLine:next titles:titles artists:artists uris:uris
                                        tab:tab title:title artist:artist shuffle:shuffle repeatMode:repeatMode
                                   timerEnd:sleepEnd timerEndOfTrack:sleepMode == SGSleepTimerEndOfTrack
                            timerEndOfAlbum:sleepMode == SGSleepTimerEndOfAlbum
                                       tint:tint trackStart:trackStart trackEnd:trackEnd pausedAt:pausedAt translation:translation
                                      cover:cover textSize:textSize alignment:alignment noLyrics:noLyrics
                              withoutLyrics:withoutLyrics colors:colors accent:accent progressBar:progressBar explicitBadge:showExplicit
                                 staleAfter:staleAfter showing:identifier];
        if (ok) {
            if (panel && repeatMode != sg_sentRepeatMode) {
                sg_sentRepeatMode = repeatMode;
                SGLog(@"live activity: card repeatMode=%ld shuffle=%d", (long)repeatMode, (int)shuffle);
            } else if (!panel) {
                sg_sentRepeatMode = -1;
            }
        }
        return ok;
    });
    sg_armedMs = position;
    sg_armedSpeed = (isfinite(rate) && rate > 0) ? rate : 1;
    sg_armedAt = positionDate;
    sg_armedPaused = paused;
    sg_armedTrack = SGURIString(track.URI) ?: track.trackTitle;
    sg_armedTrackMark = trackMark(state);
    sg_armedQueue = queueSnapshot(view, repeatMode, titles, artists, uris);
    sg_activityPrefs = activityPreferences();
    dispatch_time_t lyricDeadline = DISPATCH_TIME_FOREVER;
    if (sg_shown) {
        if (isfinite(lyricWait))
            lyricDeadline = dispatch_time(sampledAt, (int64_t)(lyricWait * NSEC_PER_SEC));
        if (heldStart && trackStart) wait = MIN(wait, MAX(0, kStartSlack + trackStart.timeIntervalSinceNow));
        if (sleepEnd) wait = MIN(wait, MAX(0, sleepEnd.timeIntervalSinceNow));
    }
    wakeIn(sg_absentInBackground ? INFINITY : wait, lyricDeadline);
}

// A tap on a track up next: skips ahead to it, found again by its URI in case the queue moved since
// the card was drawn.
static void playQueued(NSString *uri) {
    id<SPTPlayer> player = SGKaraokePlayer();
    SPTPlayerTrack *target = nil;
    for (SPTPlayerTrack *track in SGPlayerUpcomingTracks(player.state, NSUIntegerMax)) {
        if ([SGURIString(track.URI) isEqualToString:uri]) { target = track; break; }
    }
    if (!target || ![player respondsToSelector:@selector(skipToNextTrackWithOptions:track:)]) {
        SGLog(@"live activity: cannot play %@ (in the queue: %@, player %@)", uri, target ? @"yes" : @"no", player ? NSStringFromClass([player class]) : @"nil");
        return;
    }
    id result = [player skipToNextTrackWithOptions:nil track:target];
    SGLog(@"live activity: play %@ -> %@", uri, result);
}

// A tap in the control menu, one of SGLiveActivityActionIntent's actions.
static void runAction(NSString *action) {
    id<SPTPlayer> player = SGKaraokePlayer();
    SPTPlayerState *state = player.state;
    NSArray<NSString *> *parts = [action componentsSeparatedByString:@":"];
    NSString *name = parts.firstObject, *value = parts.count > 1 ? parts[1] : @"";
    id result = nil;
    if ([name isEqualToString:@"tab"]) {
        sg_tab = MAX(SGLiveActivityTabControls, MIN(SGLiveActivityTabTimer, value.integerValue));
    } else if ([name isEqualToString:@"toggle"]) {
        result = state.isPaused ? [player resume:nil] : [player pause:nil];
    } else if ([name isEqualToString:@"previous"]) {
        result = [player skipToPreviousTrackWithOptions:nil];
    } else if ([name isEqualToString:@"next"]) {
        result = [player skipToNextTrackWithOptions:nil];
    } else if ([name isEqualToString:@"shuffle"]) {
        result = [player setShufflingContext:!state.options.shufflingContext];
    } else if ([name isEqualToString:@"repeat"]) {
        result = SGPlayerAdvanceRepeat(player, state.options);
    } else if ([name isEqualToString:@"timer"]) {
        if ([value isEqualToString:@"cancel"]) SGSetSleepTimer(SGSleepTimerOff, 0);
        else if ([value isEqualToString:@"track"]) SGSetSleepTimer(SGSleepTimerEndOfTrack, 0);
        else if ([value isEqualToString:@"album"]) SGSetSleepTimer(SGSleepTimerEndOfAlbum, 0);
        else if ([value isEqualToString:@"add"]) SGSleepTimerAdd(15 * 60);
        else if (value.integerValue > 0) SGSetSleepTimer(SGSleepTimerAtTime, value.integerValue * 60);
    } else {
        SGLog(@"live activity: unknown action %@", action);
        return;
    }
    SGLog(@"live activity: %@ -> %@", action, result);
}

// What a shortcut set the sleep timer to, for Siri to say.
static NSString *sleepTimerText(void) {
    switch (SGSleepTimerCurrentMode()) {
        case SGSleepTimerEndOfTrack: return SGL(@"settings.liveactivity.sleep.end_of_track", @"Spotify will pause at the end of this track.");
        case SGSleepTimerEndOfAlbum: return SGL(@"settings.liveactivity.sleep.end_of_album", @"Spotify will pause at the end of this album or playlist.");
        case SGSleepTimerAtTime: {
            NSInteger minutes = lround(SGSleepTimerEnd().timeIntervalSinceNow / 60);
            return [NSString stringWithFormat:SGL(@"settings.liveactivity.sleep.in_minutes", @"Spotify will pause in %ld minutes."), (long)minutes];
        }
        default: return SGL(@"settings.liveactivity.sleep.off", @"The sleep timer is off.");
    }
}

// A shortcut's action, LiveActivityShared.swift's SGShortcutNotification: done, and answered in `reply`
// with "said" or "failed"; left unanswered while the player has no track, which a launch in the background
// takes a moment to load, and the intent asks again.
static void runShortcut(NSString *action, NSMutableDictionary *reply) API_AVAILABLE(ios(17.0)) {
    id<SPTPlayer> player = SGKaraokePlayer();
    NSString *title = player.state.track.trackTitle;
    if ([action hasPrefix:@"sing:"]) {
        NSString *mode = [action substringFromIndex:5];
        BOOL on = [mode isEqualToString:@"toggle"] ? !SGSingOn() : [mode isEqualToString:@"on"];
        NSString *missing = on ? SGSingMissing() : nil;
        if (missing) {
            reply[@"failed"] = missing;
        } else {
            if (on != SGSingOn()) SGSetSingOn(on);
            reply[@"said"] = on ? @"Karaoke is on." : @"Karaoke is off.";
        }
    } else if (!title.length) {
        SGLog(@"shortcut: %@ waits for the player", action);
        return;
    } else if ([action isEqualToString:@"like"]) {
        // The like reads the shared player state and the collection platform, which a launch in the background
        // can reach after the player has a track: only what is surely no track fails, the rest waits.
        NSString *uri = SGURIString(SGPlayerState().track.URI);
        if (SGLikePlayingTrack()) {
            reply[@"said"] = [NSString stringWithFormat:@"Added %@ to Liked Songs.", title];
        } else if (uri.length && ![uri hasPrefix:@"spotify:track:"]) {
            reply[@"failed"] = @"What's playing can't be added to Liked Songs.";
        } else {
            SGLog(@"shortcut: like waits for the player state and the collection platform");
            return;
        }
    } else {
        runAction(action);
        tick();
        reply[@"said"] = [action hasPrefix:@"timer:"] ? sleepTimerText() : @"";
    }
    SGLog(@"shortcut: %@ -> %@", action, reply);
}

// DidReport includes seeks and changes anywhere in the queue, even when the first
// upcoming URI (and the ordinary DidChange key) are unchanged; unchanged periodic
// position reports and buffering stalls do not re-tick.
@interface SGActivityPlayerObserver : NSObject <SGPlayerStateObserver>
@property (nonatomic) BOOL pending;
@end
@implementation SGActivityPlayerObserver
- (void)tickSoon {
    if (@available(iOS 17.0, *)) {
        if (!sg_timer || self.pending) return;
        self.pending = YES;
        // Karaoke selects the new track's offset in DidChange, after DidReport.
        dispatch_async(dispatch_get_main_queue(), ^{
            self.pending = NO;
            tick();
        });
    }
}
- (void)playerStateDidChange:(SPTPlayerState *)state {
    if (@available(iOS 17.0, *)) {
        if ((SGLyricsPiPActive() || !state.track.trackTitle.length) && !sg_armedTrack) return;
        [self tickSoon];
    }
}
- (void)playerStateDidReport:(SPTPlayerState *)state {
    if (@available(iOS 17.0, *)) {
        if (!sg_timer || self.pending || sg_absentInBackground) return;
        if (SGLyricsPiPActive() || !state.track.trackTitle.length) {
            if (sg_armedTrack) [self tickSoon];
            return;
        }
        if (sg_pipResumePending) {
            if (state.isPlaying && !state.isPaused) [self tickSoon];
            return;
        }
        NSString *track = SGURIString(state.track.URI) ?: state.track.trackTitle;
        NSArray *currentTrack = trackMark(state);
        if (!(track == sg_armedTrack || [track isEqualToString:sg_armedTrack])
            || !(currentTrack == sg_armedTrackMark || [currentTrack isEqualToArray:sg_armedTrackMark])
            || state.isPaused != sg_armedPaused) {
            [self tickSoon];
            return;
        }
        // The queue or repeat moved, from CarPlay or another device: no change callback says so.
        NSArray<NSString *> *queue = queueMark(state);
        if (!(queue == sg_armedQueue || [queue isEqualToArray:sg_armedQueue])) {
            [self tickSoon];
            return;
        }
        if (sg_armedMs < 0 || !sg_armedAt) return;
        double speed = (isfinite(state.playbackSpeed) && state.playbackSpeed > 0) ? state.playbackSpeed : 1;
        double elapsed = MAX(0, -sg_armedAt.timeIntervalSinceNow);
        double expected = sg_armedMs + (state.isPaused ? 0 : elapsed * 1000 * sg_armedSpeed);
        // As SGKaraokePositionMs reads it, from the state reported.
        double position = (state.isPaused ? state.positionAsOfTimestamp : state.position) * 1000;
        if (speed == sg_armedSpeed && fabs(position - expected) <= 500) return;
        // Buffering, the song stands still and every report strays: the tick when it plays again is enough.
        if ([state respondsToSelector:@selector(isBuffering)] && state.isBuffering) return;
        [self tickSoon];
    }
}
@end

void SGSetLiveActivityEnabled(BOOL on) {
    if (@available(iOS 17.0, *)) {
        if (sg_timer) dispatch_source_cancel(sg_timer);
        sg_timer = nil;
        clearArmed();
        sg_shown = nil;
        sg_sentQuiet = NO;
        sg_sentRepeatMode = -1;
        sg_lastStart = nil;
        sg_refusedAt = nil;
        sg_ageDeadline = nil;
        sg_absentInBackground = NO;
        sg_lineRevision++;
        sg_translationTrack = nil;
        sg_translationRevision++;
        sg_artPendingTrack = nil;
        sg_artPendingObject = nil;
        sg_artPendingCover = NO;
        sg_artPublishedObject = nil;
        sg_artIncludesCover = NO;
        sg_artRequestRevision++;
        sg_activityPrefs = nil;
        // A sleep timer runs on its own clock (SleepTimer.m) and stays set: the shortcut and the control set it
        // with the card off, and a card switched back on shows it from its first tick.
        if (!on || !SGLiveActivityAllowedByInstall() || SGLyricsPiPActive()) {
            [SGLiveActivityBridge end];
            [NSNotificationCenter.defaultCenter postNotificationName:SGLiveActivityDidChangeNotification object:nil];
            SGLog(@"live activity: off");
            return;
        }
        static dispatch_once_t observing;
        dispatch_once(&observing, ^{
            NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
            [center addObserverForName:SGLyricsAIResultDidChangeNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
                // The lyrics view applies the saved reading in place during the notification.
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (sg_timer && (!note.object || [note.object isEqual:SGKaraokePlayingTrack()])) { sg_lineRevision++; tick(); }
                });
            }];
            static SGActivityPlayerObserver *player;
            player = [SGActivityPlayerObserver new];
            SGAddPlayerStateObserver(player);
            for (NSNotificationName name in @[UIApplicationDidBecomeActiveNotification, UIApplicationDidEnterBackgroundNotification]) {
                [center addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *note) {
                    sg_shown = nil; // Reevaluate foreground-only starts and the new age limit.
                    if ([note.name isEqual:UIApplicationDidBecomeActiveNotification]) sg_absentInBackground = NO;
                    tick();
                }];
            }
            for (NSNotificationName name in @[SGNowPlayingInfoDidChangeNotification, SGPlayerSpeedDidChangeNotification]) {
                [center addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *note) { tick(); }];
            }
            static atomic_bool defaultsPending;
            [center addObserverForName:NSUserDefaultsDidChangeNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
                SGPrefsChanged();
                if (atomic_exchange(&defaultsPending, true)) return;
                dispatch_async(dispatch_get_main_queue(), ^{
                    atomic_store(&defaultsPending, false);
                    if (!sg_timer) return;
                    NSArray *prefs = activityPreferences();
                    if ([prefs isEqual:sg_activityPrefs]) return;
                    sg_activityPrefs = prefs;
                    tick();
                });
            }];
            for (NSNotificationName name in @[SGLyricsTranslationSavedNotification, SGLyricsTranslationsDidChangeNotification]) {
                [center addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *note) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        if ([note.name isEqual:SGLyricsTranslationSavedNotification]
                            && (![note.object isEqual:SGKaraokePlayingTrack()]
                                || ![note.userInfo[@"language"] isEqual:SGLyricsGeminiLanguage()])) return;
                        sg_translationTrack = nil;
                        sg_translationRevision++;
                        if (sg_timer) tick();
                    });
                }];
            }
            // The card's intents post from a background thread. With a queue, the post would wait for main, which
            // waits on Spotify's core at a launch in the background: no queue, and on to main without waiting.
            [center addObserverForName:@"SGLiveActivityPlay" object:nil queue:nil usingBlock:^(NSNotification *note) {
                id uri = note.object;
                if (![uri isKindOfClass:NSString.class]) return;
                dispatch_async(dispatch_get_main_queue(), ^{ sg_absentInBackground = NO; playQueued(uri); tick(); });
            }];
            // The new state goes out at once rather than on the next tick, the card being slow enough to redraw.
            [center addObserverForName:@"SGLiveActivityAction" object:nil queue:nil usingBlock:^(NSNotification *note) {
                id action = note.object;
                if (![action isKindOfClass:NSString.class]) return;
                dispatch_async(dispatch_get_main_queue(), ^{
                    sg_absentInBackground = NO;
                    runAction(action);
                    tick();
                });
            }];
            // Swiped away while it plays, Spotify is told it is ending, and the card goes with it rather than
            // staying up frozen over other apps' activities. No queue, so the block runs before the notification
            // returns, and with it the process. Killed while suspended, Spotify is told nothing: the stale date
            // and the %ctor's cleanup cover that.
            [center addObserverForName:UIApplicationWillTerminateNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
                SGLog(@"live activity: app ending");
                [SGLiveActivityBridge endBeforeExit];
            }];
        });
        sg_timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, DISPATCH_TIMER_STRICT, dispatch_get_main_queue());
        dispatch_source_set_event_handler(sg_timer, ^{ tick(); });
        dispatch_resume(sg_timer);
        sg_activityPrefs = activityPreferences();
        tick();
        [NSNotificationCenter.defaultCenter postNotificationName:SGLiveActivityDidChangeNotification object:nil];
        SGLog(@"live activity: on");
    }
}

%ctor {
    if (@available(iOS 17.0, *)) {
        // It was the redesign's alone until it moved to Shared/; whoever had it on keeps it on.
        SGMigrateKey(SGKeyLiveActivityWas, SGKeyLiveActivity);
        SGMigrateKey(SGKeyLiveActivityViewWas, SGKeyLiveActivityView);
        BOOL on = SGFlag(SGKeyLiveActivity, NO) && SGLiveActivityAllowedByInstall();
        [NSNotificationCenter.defaultCenter addObserverForName:SGLyricsPiPDidChangeNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (SGLyricsPiPActive()) sg_pipResumePending = YES;
                SGSetLiveActivityEnabled(SGFlag(SGKeyLiveActivity, NO));
            });
        }];
        void (^lyricsChanged)(NSNotification *) = ^(NSNotification *note) {
            if (sg_timer && (!note.object || [note.object isEqual:SGKaraokePlayingTrack()])) { sg_lineRevision++; tick(); }
        };
        SGKaraokeObserveLinesKept(lyricsChanged);
        for (NSNotificationName name in @[SGLyricsReadingsDidChangeNotification, SGLyricsLanguageDidChangeNotification,
                                          SGKaraokeLookupReadyNotification, SGLyricsOffsetsDidChangeNotification]) {
            [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:nil usingBlock:lyricsChanged];
        }
        // Answered inside the post, which the intent makes on the main thread, so the reply is there when it returns.
        [NSNotificationCenter.defaultCenter addObserverForName:@"SGShortcut" object:nil queue:nil usingBlock:^(NSNotification *note) {
            NSMutableDictionary *reply = note.userInfo[@"reply"];
            if (!NSThread.isMainThread || ![note.object isKindOfClass:NSString.class] || ![reply isKindOfClass:NSMutableDictionary.class]) return;
            runShortcut(note.object, reply);
        }];
        // One left from the launch before is ended: Spotify may have been killed under it, so it shows a moment
        // long gone. On, a fresh one starts once it is: until then the first ticks update the leftover, which is
        // harmless, an update after the end being ignored. A launch in the background (a play from AirPods,
        // CarPlay or the lock screen) keeps it, since no new one can start there, and the first tick updates it.
        // Off, it is ended only if one shows, so nothing is queued for the many who never turned it on.
        dispatch_async(dispatch_get_main_queue(), ^{
            if ((!on && SGLiveActivityBridge.isShowing) || (on && UIApplication.sharedApplication.applicationState != UIApplicationStateBackground))
                [SGLiveActivityBridge end];
            if (on) SGSetLiveActivityEnabled(YES);
        });
    }
}
