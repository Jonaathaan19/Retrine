// Player redesign: the line of the lyrics being sung, one line in the gap under the cover and over the title,
// while the lyrics are not open in the player and the track has synced lines. It is the one line a place with
// room for one shows (SGKaraokeLeadLine, as the lock screen's), at the player's position less the Lyrics page's
// Delay, the way the lyrics view reads it (SGRKaraokeView's positionMs). A tap on it opens the lyrics, as the
// footer's lyrics glyph does (SGRPlayerToggleLyrics).
//
// It is a view of the mod's in SPTNowPlayingView (NowPlayingViewController's view), placed on every layout pass
// of the player, cover and chips. Synced lyrics own a stable text slot one grid gap above the title or pill.
// The ordinary cover fills the remaining room. Its size depends on the reserved rows, never the current words.
// Spotify's preview is masked while we own the slot and restored when the song has no synced lyrics.
//
// A lyric longer than two rows shows in full-size portions (only an overwide word shrinks): the
// line being sung's portion while it is timed by the word, else its share of the line's time (PlayerLyricFit.h).
//
// While the lyrics' menu shows translations (SGRKeyLyricsTranslation, the lyrics page's own switch), the line's
// translation (SGRPlayerLineTranslation: none, or one that only repeats the line, shows nothing) sits under it in a
// smaller type in the artist color with the lyrics page's translation weight and brightness, on one row that shrinks to
// SGRLyricMinScale and then truncates. It goes under the line only when the room holds both with a gap either side
// (SGRPlayerLineFitIn); else the line shows alone in today's place. The translations are the lyrics page's: on the
// same kept lines, which it translates in place, and the saved ones read onto them from disk (SGLyricsLoadTranslation,
// as the Live Activity restores them); the line never asks a translator. One saved, removed or switched on or off is
// picked up at once: the translation fades in or out and the pair settles into place (at once under Reduce Motion).
//
// It reads the line on a one-shot timer armed again after every update, aimed at the next portion or the next line,
// not a display link (a CADisplayLink capped at 60 Hz drags the player's 120 Hz transitions down), and changes only
// when the line does: the new line crosses over the old one. Seeks, rate changes, lyrics changes and coming back to
// the foreground re-aim it.
#import <objc/message.h>
#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Redesigned/ContextMenu/ContextMenu.h"
#import "Shared/Lyrics/Lyrics.h"
#import "Shared/LyricsTranslation/LyricsTranslation.h"
#import "Shared/Player/PlayerState.h"
#import "Shared/Player/PlayerSettings.h"
#import "Redesigned/Lyrics/AutoTranslation.h"
#import "Redesigned/Lyrics/LyricsText.h"
#import <math.h>
#import <stdatomic.h>
#import "Player.h"
#import "PlayerLyricLine.h"
#import "PlayerLyricFit.h"
#import "PlayerQueue.h"

static const CGFloat kPreviewInset = 24, kPreviewPoints = 19.098;
static NSString *const kSmall = @"spotifyglass.redesign.player.lyricLine.small";
static NSNotificationName const sizeChanged = @"SGRPlayerLineSizeChanged";
BOOL SGRPlayerLineSmall(void) { return [NSUserDefaults.standardUserDefaults boolForKey:kSmall]; }
void SGRSetPlayerLineSmall(BOOL small) {
    [NSUserDefaults.standardUserDefaults setBool:small forKey:kSmall];
    [NSNotificationCenter.defaultCenter postNotificationName:sizeChanged object:nil];
}
static void placeLine(void);

static char kLineKey, kStackKey, kTitleKey, kHostPlaceRefreshKey, kPreviewMarginRefreshKey;
static __weak UIView *sg_host;              // SPTNowPlayingView
static BOOL lineActiveFor(UIView *view) {
    return SGViewForegroundActive(view);
}
static BOOL lineActive(void) {
    return SGViewForegroundActive(sg_host);
}
static void deferHostPlace(UIView *host);
static __weak UIViewController *sg_floating; // the chips over the title (FloatingElementsUnit)
#if SG_DRIVER
static void flushChip(BOOL leaving);
#else
#define flushChip(leaving) ((void)0)
#endif
static UIView *resolveLiveFloatingUnit(UIView *host);
static CGFloat visibleChipTop(UIView *host, CGRect area);
static void watchLineChip(CALayer *root);
static CALayer *floatingWatchRootFor(UIView *host);
static void watchVideoSurfaces(UIView *host, BOOL needed);
static BOOL reconcileFloatingControls(UIView *host);
static void refreshFloatingHost(void);
static void scheduleFloatingHostRefresh(void);

BOOL SGRPlayerLyricLineOn(void) {
    static BOOL on;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ on = SGHidden(SGRKeyPlayerLyricLine); });
    return on;
}

#import "Redesigned/Player/PlayerLyricLineView.inc"

static char kScrollOwnerVisibleKey;
static __weak UIView *sg_coveredHost;
static __weak UIWindow *sg_coveredWindow;
static __weak UIView *sg_detachedHost;

#import "Redesigned/Player/PlayerLyricFloating.inc"

// Spotify's own lyric preview under the cover, beside the tilt view, shown when Spotify's lyrics setting has it:
// Lyrics_NPVContainerKit.LyricsContainerView, and in 9.1.90 Lyrics_NPVElementsKitImpl.LyricsElementWrapperView.
static BOOL isPreview(UIView *view) {
    static Class preview, wrapper;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        preview = NSClassFromString(@"_TtC22Lyrics_NPVContainerKit19LyricsContainerView");
        wrapper = NSClassFromString(@"_TtC25Lyrics_NPVElementsKitImpl24LyricsElementWrapperView");
    });
    return (preview && [view isKindOfClass:preview]) || (wrapper && [view isKindOfClass:wrapper]);
}

static BOOL previewOccupies(UIView *preview, UIView *root) {
    return preview.bounds.size.height > 1 && showsIn(preview, root);
}

NSArray<CALayer *> *SGRPlayerPreviewLayers(UIView *column, BOOL *showing) {
    NSMutableArray *layers = [NSMutableArray array];
    *showing = NO;
    for (UIView *sibling in column.subviews) if (isPreview(sibling)) {
        [layers addObject:sibling.layer];
        // Both pictures move/hide with the column; only the preview's own
        // visibility decides their relative sizes when the page returns.
        if (previewOccupies(sibling, sibling)) *showing = YES;
    }
    return layers;
}

static BOOL previewShowing(UIView *tilt, UIView *host) {
    for (UIView *sub in tilt.superview.subviews) {
        if (isPreview(sub) && previewOccupies(sub, host)) return YES;
    }
    return NO;
}

static char kPreviewMaskKey;      // on a preview the line hid: the empty mask that hides it
static char kPreviewOwnMaskKey;   // and the mask of Spotify's that one replaced, if it had one
static BOOL sg_takesPreview;      // the line takes the previews' place
static NSHashTable<UIView *> *sg_hiddenPreviews;   // every preview the line hid, wherever it is now

// Hidden by a mask of the line's own, an empty layer, so Spotify's alpha and touches are never touched, and kept
// from VoiceOver. Set again on every call: a mask Spotify puts on in the meantime is the one given back.
static void hidePreview(UIView *preview) {
    CALayer *mask = objc_getAssociatedObject(preview, &kPreviewMaskKey);
    if (!mask) {
        mask = [CALayer layer];
        objc_setAssociatedObject(preview, &kPreviewMaskKey, mask, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    CALayer *layer = preview.layer;
    if (layer.mask != mask) {
        objc_setAssociatedObject(preview, &kPreviewOwnMaskKey, layer.mask, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        layer.mask = mask;
    }
    preview.accessibilityElementsHidden = YES;
    if (!sg_hiddenPreviews) sg_hiddenPreviews = [NSHashTable weakObjectsHashTable];
    [sg_hiddenPreviews addObject:preview];
}

// Only the line's mask comes off, Spotify's own back in its place; one Spotify put on since is left as it is.
static void showPreview(UIView *preview) {
    CALayer *mask = objc_getAssociatedObject(preview, &kPreviewMaskKey), *layer = preview.layer;
    if (mask && layer.mask == mask) layer.mask = objc_getAssociatedObject(preview, &kPreviewOwnMaskKey);
    objc_setAssociatedObject(preview, &kPreviewMaskKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(preview, &kPreviewOwnMaskKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    preview.accessibilityElementsHidden = NO;
}

// The playing track has synced lines the line can show.
static BOOL playingTrackSynced(void) {
    NSArray<SGKaraokeLine *> *lines = SGKaraokeLinesForTrack(SGKaraokePlayingTrack());
    return lines.count && SGKaraokeLinesTiming(lines) != SGKaraokeTimingNone;
}

// Whether the line has the place under the cover to itself: it takes Spotify's preview's place, which hides every
// preview in the covers (the next cover's too, so a skip or a swipe never shows one), or the preview does not show.
// Every preview it hid, under the covers or not, is given back once it no longer takes their place. Asked again on
// every update, so lines kept for the track, or a new track, are looked at.
static void settlePreview(UIView *host, UIView *tilt, BOOL takes) {
    for (UIView *preview in SGRPlayerPreviewsToGiveBack(sg_hiddenPreviews, takes)) showPreview(preview);
    if (takes) {
        UIView *covers = SGRPlayerCoverList();
        SGForEachView(covers && [tilt isDescendantOfView:covers] ? covers : tilt.superview, ^(UIView *view) {
            if (isPreview(view)) hidePreview(view);
        });
    }
    // A hand-over found by an update rather than a pass (the switch set where no notification says so, lines kept)
    // measures the room again on the player's next pass.
    if (takes != sg_takesPreview) {
        SGLog(@"redesign player: Spotify's lyric preview under the cover %@", takes ? @"hidden" : @"given back");
        sg_takesPreview = takes;
        [host setNeedsLayout];
    }
}

static BOOL floatingStripHasVisibleControl(UIView *host) {
    UIView *unit = resolveLiveFloatingUnit(host);
    if (!floatingUnitAttached(host, unit)) return NO;
    UIView *stack = SGRFindByIdentifier(host, @"npv.bottomStackView", &kStackKey);
    if (!stack || ![unit isDescendantOfView:stack]) return NO;
    CGRect strip = [host convertRect:unit.bounds fromView:unit];
    if (CGRectIsEmpty(strip) || !CGRectContainsRect([host convertRect:stack.bounds fromView:stack], strip)) return NO;
    UIView *winner = nil;
    return chipTopInBranch(unit, unit, unit.bounds, &winner, NO, YES) != CGFLOAT_MAX;
}

// With the line off, the room under the cover stays empty (SGRPlayerHidesPreview) and the cover keeps its whole square
// over the room Spotify left the preview when no non-lyric floating control occupies the strip; an empty floating strip
// without a preview is filled by SGRPlayerEmptyStripIn, and a clip playing in its place is left as it is.
static void keepRoomUnderCover(UIView *host) {
    static BOOL keeping;
    UIView *tilt = SGRPlayerShowingCover().superview;
    if (!host || keeping || ![tilt isDescendantOfView:host]) return;
    keeping = YES;
    BOOL hides = SGRPlayerHidesPreview(NO, host.bounds.size.height > host.bounds.size.width, NO);
    settlePreview(host, tilt, hides);
    BOOL preview = NO;
    SGRPlayerPreviewLayers(tilt.superview, &preview);
    BOOL reclaim = hides && !SGRPlayerMotionShowing() && preview && !floatingStripHasVisibleControl(host);
    CGRect normal = reclaim
        ? SGRPlayerNormalCover(host, tilt, CGRectGetWidth(CGRectInset(host.bounds, 3 * SGRGrid, 0))) : CGRectNull;
    SGRPlayerReserveCover(CGRectIsNull(normal) ? nil : tilt, CGRectIsNull(normal) ? 0 : normal.size.width);
    keeping = NO;
}

// A cover or a preview in the player laid out: the line follows the cover, or the cover keeps its room.
static void coverLaidOut(UIView *view) {
    UIView *host = sg_host;
    if (!host || SGRPlayerReservingCover() || ![view isDescendantOfView:host]) return;
    if (!lineActiveFor(host)) {
        deferHostPlace(host);
        return;
    }
    if (SGRPlayerLyricLineOn()) placeLine();
    else keepRoomUnderCover(host);
}

static void placeLine(void) {
    UIView *host = sg_host;
    if (!host || !SGRPlayerLyricLineOn() || sg_placingLine) return;
    if (!lineActiveFor(host)) {
        deferHostPlace(host);
        return;
    }
    SGViewClearPendingRefresh(host, &kHostPlaceRefreshKey);
    sg_placingLine = YES; // Reserving or releasing a tilt synchronously lays it out again.
    SGRLyricLineView *line = objc_getAssociatedObject(host, &kLineKey);
    if (!line) {
        line = [[SGRLyricLineView alloc] initWithFrame:CGRectZero];
        objc_setAssociatedObject(host, &kLineKey, line, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        SGLog(@"redesign player: the line under the cover goes into %@", NSStringFromClass(host.class));
    }
    if (line.superview != host) [host addSubview:line];
    reconcileFloatingControls(host);
    watchLineChip(floatingWatchRootFor(host));

    UIView *art = SGRPlayerShowingCover();
    UIView *tilt = art.superview;
    UIView *stack = SGRFindByIdentifier(host, @"npv.bottomStackView", &kStackKey);
    CGRect room = CGRectNull;
    BOOL clear = tilt && [tilt isDescendantOfView:host];
    BOOL clip = SGRPlayerMotionShowing();
    UIView *title = SGRFindByIdentifier(stack, @"now-playing-title-label", &kTitleKey);
    BOOL rtl = (title ?: stack).effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    CGFloat priorWidth = line.slot.size.width;
    NSInteger priorRows = [line lyricRows];
    BOOL wasCompact = line.normalSide > 0;
    CGFloat chipTop = CGFLOAT_MAX;
    line.chipArea = CGRectNull;
    line.normalSide = 0;
    line.ownedTilt = nil;
    BOOL wants = title && SGRPlayerHidesPreview(YES, host.bounds.size.height > host.bounds.size.width, playingTrackSynced());
    CGRect stackFrame = stack ? [host convertRect:stack.bounds fromView:stack] : CGRectNull;
    CGRect anchor = title ? [host convertRect:title.bounds fromView:title] : stackFrame;
    if (clear && stack && host.bounds.size.height > host.bounds.size.width) {
        CGFloat inset = title ? (rtl ? CGRectGetMaxX(host.bounds) - CGRectGetMaxX(anchor)
                                     : CGRectGetMinX(anchor) - CGRectGetMinX(host.bounds)) : kPreviewInset;
        CGRect slot = CGRectInset(host.bounds, inset, 0);
        [line setRightToLeft:rtl];
        CGRect unshrunk = CGRectMake(art.center.x - art.bounds.size.width / 2, art.center.y - art.bounds.size.height / 2,
                                     art.bounds.size.width, art.bounds.size.height);
        CGFloat top = clip ? host.safeAreaInsets.top : CGRectGetMaxY([host convertRect:unshrunk fromView:tilt]);
        CGFloat bottom = CGRectGetMinY(anchor);
        // Artwork and chip detection use the player's content margins, not the title's live inset.
        CGRect content = CGRectInset(host.bounds, 3 * SGRGrid, 0);
        CGRect normal = SGRPlayerNormalCover(host, tilt, content.size.width);
        // The floating unit can be the first row *inside* the stack. Search independently
        // of the reserved cover's bottom, including on the pass that first finds the switch.
        CGFloat searchTop = !clip && wants && !CGRectIsNull(normal) ? normal.origin.y : top;
        line.chipArea = CGRectMake(content.origin.x, searchTop, content.size.width, MAX(0, bottom-searchTop));
        chipTop = visibleChipTop(host, line.chipArea);
        // Removing the button need not collapse Spotify's allocated strip. Only visible
        // paint sets clearance, but the strip itself explains the narrower native square.
        UIView *unit = resolveLiveFloatingUnit(host);
        CGRect strip = host.window && unit.window == host.window ? [host convertRect:unit.bounds fromView:unit] : CGRectNull;
        BOOL allocated = !CGRectIsEmpty(strip) && CGRectContainsRect(stackFrame,strip) && CGRectGetMaxY(strip) <= bottom;
        if (wants && !CGRectIsNull(normal) &&
            (fabs(tilt.bounds.size.width - normal.size.width) <= 1 || allocated || previewShowing(tilt, host))) {
            line.ownedTilt = tilt;
            line.normalSide = normal.size.width;
        }
        if (line.normalSide && !clip) top = normal.origin.y;
        if (bottom > top)
            room = CGRectMake(slot.origin.x, top, slot.size.width, bottom - top);
    } else chipTop = visibleChipTop(host, line.chipArea);
    BOOL changed = line.overClip != clip;
    line.overClip = clip;
    if (!line.normalSide) SGRPlayerReserveCover(nil, 0);
    line.room = room;
    BOOL fits = [line placeWithChipTop:chipTop];
    settlePreview(host, tilt, wants && fits);
    if (!fits) SGRPlayerReserveCover(nil, 0);
    if (fits && line.normalSide && !clip) SGRPlayerEmptyStripIn(nil);
    else refreshEmptyStrip(host);
#if SG_DRIVER
    reportChip(host,line.chipArea,chipTop,title ? CGRectGetMinY(anchor) : CGFLOAT_MAX,stackFrame,fits && !clip ? line.normalSide : 0);
#endif
    if (!wants && previewShowing(tilt, host)) fits = NO;
    // Both slots can fit and have the same width. Their ownership still changes
    // which source the clock must show (or clear) on this layout pass.
    UIView *covers = SGRPlayerCoverList();
    if (line.running) [line watchCovers:covers];
    BOOL obscured = SGRPlayerPageOpen() || (covers && covers.alpha <= 0.01);
    if (fits != line.fits || changed || obscured != line.obscured || wasCompact != (line.normalSide > 0) ||
        priorWidth != line.slot.size.width || priorRows != [line lyricRows]) {
        line.fits = fits;
        [line tick];
    }
    sg_placingLine = NO;
    if (sg_floatingRefreshFollowUp && !sg_reconcilingFloating) {
        sg_floatingRefreshFollowUp = NO;
        scheduleFloatingHostRefresh();
    }
}

void SGRPlayerLyricClipChanged(void) {
    if (SGRPlayerLyricLineOn()) placeLine();
    else if (sg_host) {
        if (lineActiveFor(sg_host)) keepRoomUnderCover(sg_host);
        else deferHostPlace(sg_host);
    }
}

CGRect SGRPlayerVisibleClipLineIn(UIView *view) {
    SGRLyricLineView *line = objc_getAssociatedObject(sg_host, &kLineKey);
    return line.overClip && line.userInteractionEnabled && view.window == line.window ? SGRPlayerLyricLineIn(view) : CGRectNull;
}

CGRect SGRPlayerLyricLineIn(UIView *view) {
    UIView *host = sg_host;
    SGRLyricLineView *line = host ? objc_getAssociatedObject(host, &kLineKey) : nil;
    if (!view || !line.fits || !line.window) return CGRectNull;
    return [view convertRect:line.bounds fromView:line];
}

// Spotify's preview is as wide as the cover's column, 24 pt in from the player's sides, and its text starts at its
// edge: 8 pt out from the title under it, which stands SGRPlayerSideMargin in. The preview is inset in its column the
// way the title row is in its unit (SGRPlayerHoldMargin, through Spotify's own side pins: H:|-0-[preview] and its
// trailing to the column's, 9.2.0), the column's own distance from the player's side counted as where its content
// starts. Only where the column runs from side to side: a column of a wide player has no title under it to start with.
static void holdPreviewMargin(UIView *preview, UIView *host) {
    if (!host || ![preview isDescendantOfView:host]) return;
    if (!SGViewForegroundActive(preview) || !SGViewForegroundActive(host)) {
        SGViewDeferRefresh(preview, &kPreviewMarginRefreshKey, ^(UIView *p) {
            [p setNeedsLayout];
        });
        return;
    }
    SGViewClearPendingRefresh(preview, &kPreviewMarginRefreshKey);
    UIView *column = preview.superview;
    if (!column || column.bounds.size.width <= 0 || !host.window) return;
    CGRect inHost = [host convertRect:column.bounds fromView:column];
    CGFloat left = CGRectGetMinX(inHost) - CGRectGetMinX(host.bounds), right = CGRectGetMaxX(host.bounds) - CGRectGetMaxX(inHost);
    BOOL across = left >= 0 && right >= 0 && left < SGRPlayerSideMargin && right < SGRPlayerSideMargin;
    BOOL rtl = column.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    SGRPlayerHoldMargin(preview, across ? (rtl ? right : left) : SGRPlayerSideMargin);
}

// The cover's own layout (PlayerArtwork.x sizes it there): the line follows where the cover now is, or the cover keeps
// its room. Only the player's covers, not the now playing bar's.
%group SGRLyricPreviewLayout
%hook _TtC35CreativeWorkCommons_CoverArtTiltKit16CoverArtTiltView
- (void)layoutSubviews {
    %orig;
    coverLaidOut((UIView *)self);
}
%end

// Spotify's own lyric preview (9.1.90) gets its height when its lyrics arrive, after the cover's last pass: the line
// stands down there and then rather than on the player's next layout. While it is hidden, its passes (and the older
// LyricsContainerView's) are where Spotify sets its alpha back, and where it is hidden again.
%hook _TtC25Lyrics_NPVElementsKitImpl24LyricsElementWrapperView
- (void)layoutSubviews {
    %orig;
    coverLaidOut((UIView *)self);
}
%end

%hook _TtC22Lyrics_NPVContainerKit19LyricsContainerView
- (void)layoutSubviews {
    %orig;
    coverLaidOut((UIView *)self);
}
%end
%end

// Spotify's own lyric preview takes no touch itself. A tap on it goes up to the covers' list, which selects the
// cell, and for that Spotify opens the cover's viewer: not through the tilt view's handleTap (PlayerGestures.x), so
// whatever the Full screen cover on tap switch says (issue #36; read from the call stack of the viewer going up,
// 9.2.0 in the simulator). A tap on a preview that shows opens the lyrics instead, as the line and the footer's
// glyph do. The recognizer cancels the touch, so the list never selects, and waits for the zones' double tap
// while Gestures is on.
@interface SGRPreviewTap : NSObject <UIGestureRecognizerDelegate>
@end

@implementation SGRPreviewTap
+ (instancetype)shared {
    static SGRPreviewTap *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [SGRPreviewTap new]; });
    return shared;
}

// A preview the line hid is not there to tap.
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)recognizer {
    UIView *preview = recognizer.view;
    CALayer *mask = objc_getAssociatedObject(preview, &kPreviewMaskKey);
    return !SGRPlayerPageOpen() && !(mask && preview.layer.mask == mask);
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)recognizer shouldRequireFailureOfGestureRecognizer:(UIGestureRecognizer *)other {
    return [other isKindOfClass:UITapGestureRecognizer.class] && ((UITapGestureRecognizer *)other).numberOfTapsRequired > 1;
}

- (void)tapped:(UITapGestureRecognizer *)recognizer {
    if (SGRPlayerPageOpen()) return;
    SGLog(@"redesign player: Spotify's lyric preview opens the lyrics");
    SGRPlayerOpenPreviewLyrics(recognizer.view);
}
@end

static void watchPreviewTaps(UIView *preview) {
    static char key;
    if (!preview.window || objc_getAssociatedObject(preview, &key)) return;
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:SGRPreviewTap.shared action:@selector(tapped:)];
    tap.delegate = SGRPreviewTap.shared;
    [preview addGestureRecognizer:tap];
    objc_setAssociatedObject(preview, &key, tap, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

// These two are there whether the line is on or not (SGRLyricPreviewLayout is the line's): the preview shows when it
// is off.
%hook _TtC25Lyrics_NPVElementsKitImpl24LyricsElementWrapperView
- (void)didMoveToWindow {
    %orig;
    watchPreviewTaps((UIView *)self);
    SGViewFlushPendingRefresh((UIView *)self, &kPreviewMarginRefreshKey);
}
- (void)layoutSubviews {
    %orig;
    UIView *host = sg_host;
    holdPreviewMargin((UIView *)self, host);
}
%end

%hook _TtC22Lyrics_NPVContainerKit19LyricsContainerView
- (void)didMoveToWindow {
    %orig;
    watchPreviewTaps((UIView *)self);
    SGViewFlushPendingRefresh((UIView *)self, &kPreviewMarginRefreshKey);
}
- (void)layoutSubviews {
    %orig;
    UIView *host = sg_host;
    holdPreviewMargin((UIView *)self, host);
}
%end

%hook _TtC19NowPlaying_ViewImpl24NowPlayingViewController
- (void)viewWillAppear:(BOOL)animated {
    %orig;
    uncoverPlayerHost(((UIViewController *)self).viewIfLoaded);
}
- (void)viewDidDisappear:(BOOL)animated {
    UIView *host = ((UIViewController *)self).viewIfLoaded;
    if (host && host == sg_host && !hostHasVisibleScrollOwner(host)) {
        sg_coveredHost = host.window ? host : nil;
        sg_coveredWindow = host.window;
        sg_detachedHost = host.window ? nil : host;
        if (SGRPlayerLyricLineOn()) {
            [objc_getAssociatedObject(sg_host, &kLineKey) setPlayerCovered:YES];
            watchLineChip(nil);
            watchVideoSurfaces(nil, NO);
            flushChip(YES);
        }
        else { sg_host = nil; refreshEmptyStrip(nil); }
    }
    %orig;
}
- (void)viewDidLayoutSubviews {
    %orig;
    UIView *host = ((UIViewController *)self).viewIfLoaded;
    if (!host.window) return;
    if (sg_coveredHost && (host != sg_coveredHost || host.window != sg_coveredWindow)) {
        sg_coveredHost = nil;
        sg_coveredWindow = nil;
    }
    sg_detachedHost = nil;
    if (sg_host != host && SGRPlayerLyricLineOn()) flushChip(YES);
    sg_host = host;
    if (!lineActiveFor(host)) {
        deferHostPlace(host);
        return;
    }
    if (SGRPlayerLyricLineOn()) placeLine(); else refreshEmptyStrip(host);
}
%end

// Track the enclosing scroll container's visibility so Audio <-> Music Video header swaps inside a visible player
// do not latch NowPlayingViewController as covered when a late child viewDidDisappear: fires after re-parenting.
%group SGRLyricLineScrollOwnerHook
%hook _TtC21NowPlaying_ScrollImpl23NPVScrollViewController
- (void)viewWillDisappear:(BOOL)animated {
    objc_setAssociatedObject(self, &kScrollOwnerVisibleKey, @NO, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    %orig;
}
- (void)viewWillAppear:(BOOL)animated {
    objc_setAssociatedObject(self, &kScrollOwnerVisibleKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    %orig;
    reconcileCoveredDescendantInOwner((UIViewController *)self);
}
- (void)viewDidAppear:(BOOL)animated {
    %orig;
    reconcileCoveredDescendantInOwner((UIViewController *)self);
}
%end
%end

static BOOL floatingUnitWindowLive(UIViewController *unit) {
    UIView *view = unit.viewIfLoaded;
    if (!view || !view.window) return NO;
    UIView *host = sg_host;
    if (host && host.window && (view.window != host.window || ![view isDescendantOfView:host])) return NO;
    return YES;
}

@interface SGRLineUnitWindowBox : NSObject
@property (nonatomic, weak) UIViewController *unit;
@end
@implementation SGRLineUnitWindowBox @end

static char kLineUnitWinKey, kLineUnitWinClsKey;

static void floatingUnitDidMoveToWindow(UIViewController *unit) {
    if (!unit) return;
    if (floatingUnitWindowLive(unit)) {
        sg_floating = unit;
        refreshFloatingHost();
        return;
    }
    if (sg_floating == unit) sg_floating = nil;
    // UIKit may still be removing the stack from its constraint engine.
    scheduleFloatingHostRefresh();
}

static void floatingUnitDidDisappear(UIViewController *unit) {
    if (!unit) return;
    if (floatingUnitWindowLive(unit)) {
        refreshFloatingHost();
        return;
    }
    if (sg_floating == unit) sg_floating = nil;
    resolveLiveFloatingUnit(sg_host);
    refreshFloatingHost();
}

static void clearFloatingUnitWindow(UIView *view, UIViewController *unit) {
    if (!view) return;
    SGRLineUnitWindowBox *box = objc_getAssociatedObject(view, &kLineUnitWinKey);
    if (box && (!unit || box.unit == unit)) box.unit = nil;
}

static void watchFloatingUnitWindow(UIViewController *unit) {
    UIView *view = unit.viewIfLoaded;
    if (!view) return;
    SGRLineUnitWindowBox *box = objc_getAssociatedObject(view, &kLineUnitWinKey);
    if (!box) {
        box = [SGRLineUnitWindowBox new];
        objc_setAssociatedObject(view, &kLineUnitWinKey, box, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    box.unit = unit;

    SEL sel = @selector(didMoveToWindow);
    Class reported = view.class;
    const char *reportedName = class_getName(reported);
    if (strncmp(reportedName, "_Tt", 3) == 0 || strchr(reportedName, '.') != NULL) {
        if (objc_getAssociatedObject(reported, &kLineUnitWinClsKey)) return;
        Method inherited = class_getInstanceMethod(reported, sel);
        if (!inherited) return;
        Method own = NULL;
        unsigned int count = 0;
        Method *methods = class_copyMethodList(reported, &count);
        for (unsigned int i = 0; i < count; i++) {
            if (method_getName(methods[i]) == sel) { own = methods[i]; break; }
        }
        free(methods);
        IMP replaced = own ? method_getImplementation(own) : NULL;
        IMP imp = imp_implementationWithBlock(^(UIView *selfView) {
            if (replaced) {
                ((void (*)(id, SEL))replaced)(selfView, sel);
            } else {
                struct objc_super sup = { selfView, class_getSuperclass(reported) };
                ((void (*)(struct objc_super *, SEL))objc_msgSendSuper)(&sup, sel);
            }
            SGRLineUnitWindowBox *b = objc_getAssociatedObject(selfView, &kLineUnitWinKey);
            if (b.unit && b.unit.viewIfLoaded == selfView) floatingUnitDidMoveToWindow(b.unit);
        });
        if (own) method_setImplementation(own, imp);
        else if (!class_addMethod(reported, sel, imp, method_getTypeEncoding(inherited))) return;
        objc_setAssociatedObject(reported, &kLineUnitWinClsKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }

    static const char *const kPrefix = "SGRLineUnitWin_";
    Class current = object_getClass(view);
    for (Class c = current; c; c = class_getSuperclass(c)) {
        if (strncmp(class_getName(c), kPrefix, strlen(kPrefix)) == 0) return;
    }
    const char *name = class_getName(current);
    if (strncmp(name, "NSKVONotifying_", 15) == 0) return;
    NSString *subName = [NSString stringWithFormat:@"%s%s", kPrefix, name];
    Class sub = objc_getClass(subName.UTF8String);
    if (!sub) {
        sub = objc_allocateClassPair(current, subName.UTF8String, 0);
        if (!sub) return;
        Method m = class_getInstanceMethod(current, sel);
        IMP imp = imp_implementationWithBlock(^(UIView *selfView) {
            struct objc_super sup = { selfView, current };
            ((void (*)(struct objc_super *, SEL))objc_msgSendSuper)(&sup, sel);
            SGRLineUnitWindowBox *b = objc_getAssociatedObject(selfView, &kLineUnitWinKey);
            if (b.unit && b.unit.viewIfLoaded == selfView) floatingUnitDidMoveToWindow(b.unit);
        });
        if (m) class_addMethod(sub, sel, imp, method_getTypeEncoding(m));
        class_addMethod(sub, @selector(class), imp_implementationWithBlock(^Class(id selfView) { return reported; }), "#@:");
        objc_registerClassPair(sub);
    }
    object_setClass(view, sub);
}

%hook _TtC20NowPlaying_ModesImpl20FloatingElementsUnit
- (void)setView:(UIView *)view {
    UIView *oldView = ((UIViewController *)self).viewIfLoaded;
    if (oldView && oldView != view) clearFloatingUnitWindow(oldView, (UIViewController *)self);
    %orig;
    watchFloatingUnitWindow((UIViewController *)self);
}
- (void)viewDidLoad {
    %orig;
    watchFloatingUnitWindow((UIViewController *)self);
}
- (void)viewDidAppear:(BOOL)animated {
    %orig;
    watchFloatingUnitWindow((UIViewController *)self);
    floatingUnitDidMoveToWindow((UIViewController *)self);
}
- (void)viewDidDisappear:(BOOL)animated {
    %orig;
    floatingUnitDidDisappear((UIViewController *)self);
}
- (void)viewDidLayoutSubviews {
    %orig;
    watchFloatingUnitWindow((UIViewController *)self);
    if (!floatingUnitWindowLive((UIViewController *)self)) return;
    sg_floating = (UIViewController *)self;
    refreshFloatingHost();
}
%end

%group SGRLyricLineVideoSurfaceHooks
%hook SPTVideoSurfaceImpl
- (void)didMoveToSuperview {
    %orig;
    refreshVideoSurfaceFor((UIView *)self);
}
- (void)didMoveToWindow {
    %orig;
    refreshVideoSurfaceFor((UIView *)self);
}
- (void)setHidden:(BOOL)hidden {
    BOOL was = ((UIView *)self).hidden;
    %orig;
    if (was != hidden) refreshVideoSurfaceFor((UIView *)self);
}
- (void)setAlpha:(CGFloat)alpha {
    CGFloat was = ((UIView *)self).alpha;
    %orig;
    if ((was <= 0.01) != (alpha <= 0.01)) refreshVideoSurfaceFor((UIView *)self);
}
- (void)layoutSubviews {
    %orig;
    refreshVideoSurfaceFor((UIView *)self);
}
%end
%end

%group SGRLyricLineVideoSurfaceAttachedHook
%hook SPTVideoSurfaceImpl
- (void)setIsAttached:(BOOL)attached {
    %orig;
    refreshVideoSurfaceFor((UIView *)self);
}
%end
%end

%group SGRLyricLineHorizontalVideoCellHook
%hook _TtC28NowPlaying_ContentLayersImpl23HorizontalVideoCellImpl
- (void)setHidden:(BOOL)hidden {
    BOOL was = ((UIView *)self).hidden;
    %orig;
    if (was != hidden && containsContentVideoSurface((UIView *)self)) refreshVideoSurfaceHost();
}
- (void)setAlpha:(CGFloat)alpha {
    CGFloat was = ((UIView *)self).alpha;
    %orig;
    if ((was <= 0.01) != (alpha <= 0.01) && containsContentVideoSurface((UIView *)self)) refreshVideoSurfaceHost();
}
- (void)layoutSubviews {
    %orig;
    if (containsContentVideoSurface((UIView *)self)) refreshVideoSurfaceHost();
}
%end
%end

%group SGRLyricLineVerticalVideoCellHook
%hook _TtC28NowPlaying_ContentLayersImpl31VerticalVideoCellImplementation
- (void)setHidden:(BOOL)hidden {
    BOOL was = ((UIView *)self).hidden;
    %orig;
    if (was != hidden && containsContentVideoSurface((UIView *)self)) refreshVideoSurfaceHost();
}
- (void)setAlpha:(CGFloat)alpha {
    CGFloat was = ((UIView *)self).alpha;
    %orig;
    if ((was <= 0.01) != (alpha <= 0.01) && containsContentVideoSurface((UIView *)self)) refreshVideoSurfaceHost();
}
- (void)layoutSubviews {
    %orig;
    if (containsContentVideoSurface((UIView *)self)) refreshVideoSurfaceHost();
}
%end
%end

@interface SGRFloatingTrackObserver : NSObject <SGPlayerStateObserver>
@end

@implementation SGRFloatingTrackObserver {
    NSString *_lastURI;
}
- (void)playerStateDidChange:(SPTPlayerState *)state {
    NSString *uri = SGURIString(state.track.URI);
    if (uri == _lastURI || [uri isEqualToString:_lastURI]) return;
    _lastURI = [uri copy];
    scheduleFloatingHostRefresh();
}
@end

static SGRFloatingTrackObserver *sg_floatingTrackObserver;

static BOOL isTargetFloatingID(NSString *ident) {
    return [ident isEqualToString:SGVideoSwitchIdentifier] || [ident isEqualToString:kChaptersIdentifier];
}

static BOOL isPrimaryFloatingCandidate(UIView *view, NSString *oldID, NSString *newID) {
    if (!view || !sg_host || !lineActive()) return NO;
    if (objc_getAssociatedObject(view, &kFloatingSuppressKey) != nil) return YES;
    if (playerHostCovered(sg_host)) return NO;
    if (!isTargetFloatingID(oldID) && !isTargetFloatingID(newID)) return NO;
    UIView *unit = resolveLiveFloatingUnit(sg_host);
    return floatingUnitAttached(sg_host, unit) && [view isDescendantOfView:unit];
}

static Method findOwnMethod(Class cls, SEL sel) {
    unsigned int count = 0;
    Method *methods = class_copyMethodList(cls, &count);
    Method own = NULL;
    for (unsigned int i = 0; i < count; i++) {
        if (method_getName(methods[i]) == sel) {
            own = methods[i];
            break;
        }
    }
    free(methods);
    return own;
}

static void installPrimaryMethod(Class cls, SEL sel, IMP (^makeIMP)(IMP replaced)) {
    Method inherited = class_getInstanceMethod(cls, sel);
    if (!inherited) return;
    Method own = findOwnMethod(cls, sel);
    IMP replaced = own ? method_getImplementation(own) : NULL;
    IMP imp = makeIMP(replaced);
    if (!imp) return;
    if (own) method_setImplementation(own, imp);
    else class_addMethod(cls, sel, imp, method_getTypeEncoding(inherited));
}

// Narrow post-original subclass-only hooks on Spotify's concrete Primary button class:
// never mutates UIView/UIControl/NowPlaying.Button IMPs and never changes isa.
static void installPrimarySwitchHooks(void) {
    static BOOL installed;
    if (installed) return;
    Class primaryClass = NSClassFromString(@"_TtCCO22NowPlaying_ElementsKit10NowPlaying6Button7Primary");
    if (!primaryClass) return;
    installed = YES;

    installPrimaryMethod(primaryClass, @selector(setEnabled:), ^IMP(IMP replaced) {
        SEL sel = @selector(setEnabled:);
        return imp_implementationWithBlock(^(UIControl *selfCtrl, BOOL enabled) {
            BOOL was = selfCtrl.enabled;
            if (replaced) ((void (*)(id, SEL, BOOL))replaced)(selfCtrl, sel, enabled);
            else {
                struct objc_super sup = { selfCtrl, class_getSuperclass(primaryClass) };
                ((void (*)(struct objc_super *, SEL, BOOL))objc_msgSendSuper)(&sup, sel, enabled);
            }
            if (was != selfCtrl.enabled
                && isPrimaryFloatingCandidate(selfCtrl, selfCtrl.accessibilityIdentifier, selfCtrl.accessibilityIdentifier)) {
                scheduleFloatingHostRefresh();
            }
        });
    });

    installPrimaryMethod(primaryClass, @selector(setUserInteractionEnabled:), ^IMP(IMP replaced) {
        SEL sel = @selector(setUserInteractionEnabled:);
        return imp_implementationWithBlock(^(UIView *selfView, BOOL enabled) {
            if (sg_internalInteractionDepth > 0) {
                if (replaced) ((void (*)(id, SEL, BOOL))replaced)(selfView, sel, enabled);
                else {
                    struct objc_super sup = { selfView, class_getSuperclass(primaryClass) };
                    ((void (*)(struct objc_super *, SEL, BOOL))objc_msgSendSuper)(&sup, sel, enabled);
                }
                return;
            }
            SGRFloatingSuppressedState *state = objc_getAssociatedObject(selfView, &kFloatingSuppressKey);
            BOOL wasNative = state ? state.savedUserInteraction : selfView.userInteractionEnabled;
            if (replaced) ((void (*)(id, SEL, BOOL))replaced)(selfView, sel, enabled);
            else {
                struct objc_super sup = { selfView, class_getSuperclass(primaryClass) };
                ((void (*)(struct objc_super *, SEL, BOOL))objc_msgSendSuper)(&sup, sel, enabled);
            }
            if (state) {
                state.savedUserInteraction = enabled;
                if (enabled) setFloatingUserInteractionInternal(selfView, NO);
                if (wasNative != enabled) scheduleFloatingHostRefresh();
                return;
            }
            if (wasNative != selfView.userInteractionEnabled
                && isPrimaryFloatingCandidate(selfView, selfView.accessibilityIdentifier, selfView.accessibilityIdentifier)) {
                scheduleFloatingHostRefresh();
            }
        });
    });

    installPrimaryMethod(primaryClass, @selector(setAccessibilityIdentifier:), ^IMP(IMP replaced) {
        SEL sel = @selector(setAccessibilityIdentifier:);
        return imp_implementationWithBlock(^(UIView *selfView, NSString *identifier) {
            NSString *oldID = [selfView.accessibilityIdentifier copy];
            if (replaced) ((void (*)(id, SEL, NSString *))replaced)(selfView, sel, identifier);
            else {
                struct objc_super sup = { selfView, class_getSuperclass(primaryClass) };
                ((void (*)(struct objc_super *, SEL, NSString *))objc_msgSendSuper)(&sup, sel, identifier);
            }
            NSString *newID = selfView.accessibilityIdentifier;
            BOOL changed = (oldID != newID) && ![oldID isEqualToString:newID];
            if (changed && isPrimaryFloatingCandidate(selfView, oldID, newID)) {
                scheduleFloatingHostRefresh();
            }
        });
    });

    installPrimaryMethod(primaryClass, @selector(setHidden:), ^IMP(IMP replaced) {
        SEL sel = @selector(setHidden:);
        return imp_implementationWithBlock(^(UIView *selfView, BOOL hidden) {
            BOOL was = selfView.hidden;
            if (replaced) ((void (*)(id, SEL, BOOL))replaced)(selfView, sel, hidden);
            else {
                struct objc_super sup = { selfView, class_getSuperclass(primaryClass) };
                ((void (*)(struct objc_super *, SEL, BOOL))objc_msgSendSuper)(&sup, sel, hidden);
            }
            if (was != selfView.hidden
                && isPrimaryFloatingCandidate(selfView, selfView.accessibilityIdentifier, selfView.accessibilityIdentifier)) {
                scheduleFloatingHostRefresh();
            }
        });
    });

    installPrimaryMethod(primaryClass, @selector(setAlpha:), ^IMP(IMP replaced) {
        SEL sel = @selector(setAlpha:);
        return imp_implementationWithBlock(^(UIView *selfView, CGFloat alpha) {
            CGFloat was = selfView.alpha;
            if (replaced) ((void (*)(id, SEL, CGFloat))replaced)(selfView, sel, alpha);
            else {
                struct objc_super sup = { selfView, class_getSuperclass(primaryClass) };
                ((void (*)(struct objc_super *, SEL, CGFloat))objc_msgSendSuper)(&sup, sel, alpha);
            }
            SGRFloatingSuppressedState *state = objc_getAssociatedObject(selfView, &kFloatingSuppressKey);
            NSString *ident = selfView.accessibilityIdentifier ?: state.suppressedIdentifier;
            BOOL wasLiveAlpha = floatingControlAlphaLive(was, ident);
            BOOL nowLiveAlpha = floatingControlAlphaLive(selfView.alpha, ident);
            if (wasLiveAlpha != nowLiveAlpha
                && isPrimaryFloatingCandidate(selfView, selfView.accessibilityIdentifier, selfView.accessibilityIdentifier)) {
                scheduleFloatingHostRefresh();
            }
        });
    });

    installPrimaryMethod(primaryClass, @selector(layoutSubviews), ^IMP(IMP replaced) {
        SEL sel = @selector(layoutSubviews);
        return imp_implementationWithBlock(^(UIView *selfView) {
            if (replaced) ((void (*)(id, SEL))replaced)(selfView, sel);
            else {
                struct objc_super sup = { selfView, class_getSuperclass(primaryClass) };
                ((void (*)(struct objc_super *, SEL))objc_msgSendSuper)(&sup, sel);
            }
            if (isPrimaryFloatingCandidate(selfView, selfView.accessibilityIdentifier, selfView.accessibilityIdentifier)) {
                BOOL suppressed = objc_getAssociatedObject(selfView, &kFloatingSuppressKey) != nil;
                BOOL empty = CGRectIsEmpty(selfView.bounds);
                if ((!suppressed && !empty) || (suppressed && empty)) {
                    scheduleFloatingHostRefresh();
                }
            }
        });
    });

    installPrimaryMethod(primaryClass, @selector(didMoveToWindow), ^IMP(IMP replaced) {
        SEL sel = @selector(didMoveToWindow);
        return imp_implementationWithBlock(^(UIView *selfView) {
            if (replaced) ((void (*)(id, SEL))replaced)(selfView, sel);
            else {
                struct objc_super sup = { selfView, class_getSuperclass(primaryClass) };
                ((void (*)(struct objc_super *, SEL))objc_msgSendSuper)(&sup, sel);
            }
            if (isPrimaryFloatingCandidate(selfView, selfView.accessibilityIdentifier, selfView.accessibilityIdentifier)) {
                scheduleFloatingHostRefresh();
            }
        });
    });
}

%ctor {
    if (!SGRedesignedUI()) return;
    sg_floatingTrackObserver = [SGRFloatingTrackObserver new];
    SGAddPlayerStateObserver(sg_floatingTrackObserver);
    SGRPlayerTitleSetFloatingObserver(^{ refreshFloatingHost(); });
    [NSNotificationCenter.defaultCenter addObserverForName:@"SGRTitleVideoSwitchDidLeaveWindow" object:nil queue:nil usingBlock:^(NSNotification *note) {
        restoreFloatingView(note.object);
        scheduleFloatingHostRefresh();
    }];
    SGRPlayerMenuSetChaptersProvider(^UIControl *{ return liveChaptersControl(); }, ^BOOL { return fireLiveChapters(); });
    [NSNotificationCenter.defaultCenter addObserverForName:SGRPlayerTitleMenuDidUpdateNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
        refreshFloatingHost();
    }];
    [NSNotificationCenter.defaultCenter addObserverForName:SGSceneActivityDidChangeNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        UIView *host = sg_host;
        if (note.object && host && (!host.window || host.window.windowScene != note.object)) return;
        if (!lineActiveFor(host)) {
            watchLineChip(nil);
            watchVideoSurfaces(nil, NO);
            if (host && (!SGRPlayerLyricLineOn() || !objc_getAssociatedObject(host, &kLineKey))) {
                deferHostPlace(host);
            }
        }
    }];
    %init(SGRLyricPreviewLayout);
    if (SGRPlayerLyricLineOn()) {
#if SG_DRIVER
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationWillResignActiveNotification object:nil queue:nil
            usingBlock:^(NSNotification *note) { flushChip(YES); }];
#endif
    }
    %init;
    installPrimarySwitchHooks();
    if (NSClassFromString(@"_TtC21NowPlaying_ScrollImpl23NPVScrollViewController")) {
        %init(SGRLyricLineScrollOwnerHook);
    }
    Class surfaceClass = NSClassFromString(@"SPTVideoSurfaceImpl");
    if (surfaceClass) {
        %init(SGRLyricLineVideoSurfaceHooks);
        if (class_getInstanceMethod(surfaceClass, @selector(setIsAttached:))) %init(SGRLyricLineVideoSurfaceAttachedHook);
    }
    if (NSClassFromString(@"_TtC28NowPlaying_ContentLayersImpl23HorizontalVideoCellImpl")) {
        %init(SGRLyricLineHorizontalVideoCellHook);
    }
    if (NSClassFromString(@"_TtC28NowPlaying_ContentLayersImpl31VerticalVideoCellImplementation")) {
        %init(SGRLyricLineVerticalVideoCellHook);
    }
    SGRequireClasses(@[
        @"_TtC35CreativeWorkCommons_CoverArtTiltKit16CoverArtTiltView",
        @"_TtC19NowPlaying_ViewImpl24NowPlayingViewController",
        @"_TtC20NowPlaying_ModesImpl20FloatingElementsUnit",
    ]);
}
