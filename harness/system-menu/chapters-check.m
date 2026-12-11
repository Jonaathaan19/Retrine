// Scenario 6 regression: real PlayerMenu.m + MenuLayout.m + ContextMenu.x + FireControl.m + PlayerLyricLine.x.
// Covers:
// - Saved menu layout predating "chapters" gains one "chapters" entry without reordering saved items.
// - Moving "chapters" to More submenu and rebuilding shows it ONLY in More and fires the current enabled
//   Chapters control once via SGRFireControl.
// - Replacing the episode with one without chapters while the menu is already open makes selecting the
//   already-built open UIAction fire NOTHING, and the next menu omits Chapters.
// - Verified English and Korean localized labels in Retrine.bundle en.lproj / ko.lproj.
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import "Core/SGCore.h"
#import "Headers/SPTPlayer.h"
#import "Shared/Player/PlayerState.h"
#import "Shared/Player/PlayerSettings.h"
#import "Shared/Lyrics/Lyrics.h"
#import "Shared/LyricsSources/LyricsSources.h"
#import "Shared/LyricsTranslation/LyricsTranslation.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Redesigned/ContextMenu/ContextMenu.h"
#import "Redesigned/ContextMenu/MenuLayout.h"
#import "Redesigned/ContextMenu/SGRContextMenuRows.h"
#import "Redesigned/Player/Player.h"
#import "Redesigned/Player/PlayerLyricLine.h"
#import "Redesigned/Lyrics/AutoTranslation.h"
#import "Redesigned/Lyrics/LyricsText.h"
#import "Redesigned/Album/Album.h"
#import "../harness-fail.h"

@implementation SPTPlayerTrack @end
@implementation SPTPlayerState @end

static int checked, failed;

static void check(BOOL ok, NSString *what) {
    checked++;
    if (!ok) failed++;
    printf("%s %s\n", ok ? "PASS" : "FAIL", what.UTF8String);
    fflush(stdout);
}

// Stubs for external modules not linked into this focused menu+floating check.
BOOL SGRedesignedUI(void) { return YES; }
BOOL SGNativeUI(void) { return NO; }
BOOL SGRedesignAvailable(void) { return YES; }
SGPaneKind SGGlassPaneKind(void) { return SGPaneSystem; }
BOOL SGRStarAddOn(void) { return YES; }
BOOL SGRPlayerPageOpen(void) { return NO; }
BOOL SGRPlayerOverlayFaded(UIView *view) { return NO; }
BOOL SGRPlayerTwoColumns(void) { return NO; }
BOOL SGRPlayerMotionShowing(void) { return NO; }
UIView *SGRFindByIdentifier(UIView *root, NSString *identifier, const void *cacheKey) {
    if ([root.accessibilityIdentifier isEqualToString:identifier]) return root;
    for (UIView *c in root.subviews) {
        UIView *f = SGRFindByIdentifier(c, identifier, cacheKey);
        if (f) return f;
    }
    return nil;
}
void SGRPlayerHoldMargin(UIView *view, CGFloat inset) {}
void SGRPlayerEmptyStripIn(UIView *host) {}
UIView *SGRPlayerShowingCover(void) { return nil; }
UIView *SGRPlayerCoverList(void) { return nil; }
CGRect SGRPlayerNormalCover(UIView *host, UIView *tilt, CGFloat maxSide) { return CGRectNull; }
void SGRPlayerReserveCover(UIView *tilt, CGFloat reserve) {}
BOOL SGRPlayerReservingCover(void) { return NO; }
void SGRPlayerToggleLyrics(void) {}
void SGRPlayerLyricsChanged(void) {}
BOOL SGRPlayerTitleSetVideoSwitch(UIControl *control, BOOL videoActive, BOOL (^onTap)(void)) { return NO; }
void SGRPlayerTitleSetFloatingObserver(void (^observer)(void)) {}
void SGPresentDark(UIViewController *controller) {}
UIColor *SGRAccentColor(void) { return nil; }
void SGRBackdropInkObserve(UIView *view, void (^changed)(void)) {}
UIColor *SGRInkFor(UIView *view, CGFloat alpha, CGFloat lightAlpha, BOOL *plusL) {
    if (plusL) *plusL = NO;
    return [UIColor colorWithWhite:1 alpha:alpha];
}
UIColor *SGRInkPlainColor(UIView *view, CGFloat floorAlpha, CGFloat add) { return [UIColor colorWithWhite:1 alpha:floorAlpha]; }

@interface MockTrack : SPTPlayerTrack
@property (nonatomic, strong) id mockURI;
@end
@implementation MockTrack
- (id)URI { return self.mockURI; }
@end

@interface MockState : SPTPlayerState
@property (nonatomic, strong) MockTrack *mockTrack;
@end
@implementation MockState
- (SPTPlayerTrack *)track { return self.mockTrack; }
@end

static MockState *gState;
static MockTrack *gTrack;

// PlayerMenu.m external dependencies.
SPTPlayerState *SGPlayerState(void) { return gState; }
NSString *SGURIString(id uri) { return [uri isKindOfClass:NSString.class] ? uri : nil; }
double SGPlayerSpeed(void) { return 1.0; }
BOOL SGPlayerSpeedAllowed(void) { return YES; }
void SGSetPlayerSpeed(double speed) {}
void SGPlayerShowSpeedPitchPanel(UIView *from) {}
float SGPlayerPitch(void) { return 0; }
void SGSetPlayerPitch(float semitones) {}
BOOL SGPlayerPitchAvailable(void) { return NO; }
BOOL SGPlayerPitchFollowsSpeed(void) { return YES; }
BOOL SGSetPlayerPitchFollowsSpeed(BOOL follows) { return YES; }
float SGPlayerReverb(void) { return 0; }
void SGPlayerSetReverb(float amount) {}
BOOL SGPlayerMenuOffersAnimatedArtwork(void) { return NO; }
BOOL SGPlayerMenuAnimatedArtwork(void) { return NO; }
void SGPlayerMenuSetAnimatedArtwork(BOOL on) {}
void SGPlayerMenuMarkPlayers(void) {}
BOOL SGLyricsEnabled(void) { return NO; }
NSString *SGKaraokePlayingTrack(void) { return nil; }
NSArray<SGKaraokeLine *> *SGKaraokeLinesForTrack(NSString *trackID) { return nil; }
NSInteger SGKaraokePositionMs(void) { return 0; }
NSInteger SGKaraokeDelayMs(void) { return 0; }
void SGLyricsLoadTranslation(NSString *track, NSString *language, NSArray<SGKaraokeLine *> *lines,
                             BOOL (^current)(void), void (^done)(void)) {}
BOOL SGRAutoTranslationShowsLine(NSString *trackID, NSArray<SGKaraokeLine *> *lines) { return NO; }
NSString *SGRLyricsDisplayText(SGKaraokeLine *line) { return @""; }
CGFloat SGRLyricsTranslationSizeFactor(void) { return 0.7; }
UIFontWeight SGRLyricsTranslationWeight(void) { return UIFontWeightMedium; }
CGFloat SGRLyricsTranslationBrightness(void) { return 0.8; }
NSNotificationName const SGKaraokeLinesKeptNotification = @"ch.karaoke";
NSNotificationName const SGLyricsTranslationSettingsDidChangeNotification = @"ch.trSettings";
NSNotificationName const SGLyricsTranslationDidChangeNotification = @"ch.trChanged";
NSNotificationName const SGPlayerSpeedDidChangeNotification = @"ch.speed";
NSNotificationName const SGLyricsOffersDidChangeNotification = @"ch.offers";
NSNotificationName const SGLyricsOffsetsDidChangeNotification = @"ch.offsets";
NSNotificationName const SGLyricsTranslationSavedNotification = @"ch.trSaved";
NSNotificationName const SGLyricsTranslationsDidChangeNotification = @"ch.trsChanged";
NSNotificationName const SGRLyricsTextDidChangeNotification = @"ch.textChanged";
NSNotificationName const SGRQueueSheetPlacedNotification = @"ch.queuePlaced";
NSNotificationName const SGRTranslationNotification = @"ch.translation";
void SGAddPlayerStateObserver(id observer) {}
NSString *SGLyricsGeminiLanguage(void) { return @"en"; }
UIFontWeight SGRLyricsTextFontWeight(NSInteger weight) { return UIFontWeightSemibold; }
SGRLyricsTextLook SGRLyricsTextLookOf(SGRLyricsText text) { return (SGRLyricsTextLook){100, 1, 100}; }
void SGRPlayerMotionLineMoved(void) {}
void SGRPlayerOpenPreviewLyrics(UIView *preview) {}
void SGRShowLyricsSync(NSString *track) {}
NSArray<NSString *> *SGLyricsOrder(void) { return @[]; }
SGLyricsProvider *SGLyricsProviderFor(NSString *key) { return nil; }
NSString *SGLyricsCreditFor(NSString *trackID) { return nil; }
NSString *SGLyricsChosenSource(NSString *trackID) { return nil; }
NSDictionary<NSString *, SGLyricsResult *> *SGLyricsOffersSoFar(NSString *trackID, NSArray<NSString *> **asking) { return @{}; }
void SGLyricsChooseSource(NSString *trackID, NSString *key) {}
void SGLyricsChooseAutomatic(NSString *trackID) {}
void SGLyricsAskOffers(NSString *trackID) {}
NSInteger SGRPlayerBackground(void) { return 0; }
NSArray *SGRPlayerPrimaryBackgroundNames(void) { return @[@"Still"]; }
NSArray *SGRVisualiserStyleIDs(void) { return @[]; }
NSArray *SGRVisualiserStyleNames(void) { return @[]; }
NSString *SGRVisualiserStyle(void) { return @""; }
dispatch_block_t SGRPlayerBackgroundPresentation(UIView *anchor, BOOL (^current)(UIView *)) { return ^{}; }
BOOL SGSongBlocked(NSString *uri) { return NO; }
void SGSetSongBlocked(NSString *uri, NSString *title, NSString *artist, BOOL blocked) {}
NSString *SGDSPSummary(void) { return nil; }
void SGDSPShowSettingsSheet(UIView *from) {}
UIAction *SGRLyricsSearchAction(NSString *trackID) { return nil; }
void SGRShareSongCard(UIView *source) {}
NSString *SGLyricsPiPMenuTitle(void) { return @"PiP"; }
void SGLyricsPiPToggle(UIView *from) {}
UIMenu *SGRLyricsStyleMenu(NSString *title) { return [UIMenu menuWithTitle:title ?: @"" children:@[]]; }
void SGRPlayerShowQueue(UIView *from, BOOL fromBar) {}
void SGAlbumQueueInstall(UIViewController *menu) {}
SGRMirrorButton *SGRPinnedMoreRecentButton(void) { return nil; }
void SGRPinnedMoreTaken(void) {}
void SGRGlassGroupMenuOpened(UIView *source, id<UIContextMenuInteractionAnimating> animator) {}
void SGRGlassGroupDropdownOpened(UIView *source, void (*hold)(UIView *, BOOL)) {}
void SGRHideDropdownPeer(UIView *peer, BOOL hide) {}
void SGRGlassGroupMenuClosed(UIView *source) {}
BOOL SGRDropdownPresent(UIControl *anchor, UIView *trigger, UIMenu *menu, dispatch_block_t ended) { return NO; }
UIControl *SGRDropdownSource(UIWindow *window) { return nil; }
void SGRDropdownReturnFocus(UIView *trigger) {}
void SGRDropdownUpdate(UIControl *anchor, UIMenu *menu) {}
void SGRDropdownInterrupt(UIWindow *window) {}
void SGRDropdownDismissFrom(UIView *anchor) {}
NSArray<UIMenuElement *> *SGRAlbumCoverMenuItems(UIViewController *sheet) { return @[]; }

@interface _TtC35CreativeWorkCommons_CoverArtTiltKit16CoverArtTiltView : UIView @end
@implementation _TtC35CreativeWorkCommons_CoverArtTiltKit16CoverArtTiltView @end
@interface _TtC19NowPlaying_ViewImpl24NowPlayingViewController : UIViewController @end
@implementation _TtC19NowPlaying_ViewImpl24NowPlayingViewController @end
@interface _TtC20NowPlaying_ModesImpl20FloatingElementsUnit : UIViewController @end
@implementation _TtC20NowPlaying_ModesImpl20FloatingElementsUnit @end

@interface SGRMenuSession : NSObject
- (UIMenu *)menu;
- (UIMenu *)playerMenuWithRows:(NSArray<UIMenuElement *> *)rows;
@end

@interface SGRMenuAnchor : UIButton
@property (nonatomic, strong) SGRMenuSession *session;
- (void)beginSession;
@end

@interface ChaptersButton : UIButton
@property (nonatomic) NSUInteger fires;
@end
@implementation ChaptersButton
- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.backgroundColor = [UIColor colorWithWhite:0.2 alpha:0.9];
    [self addTarget:self action:@selector(onFire) forControlEvents:UIControlEventTouchUpInside];
    return self;
}
- (void)onFire { self.fires++; }
@end

static UIAction *findAction(NSArray<UIMenuElement *> *elements, NSString *identifier) {
    for (UIMenuElement *el in elements) {
        if ([el isKindOfClass:UIAction.class] && [((UIAction *)el).identifier isEqualToString:identifier]) return (UIAction *)el;
        if ([el isKindOfClass:UIMenu.class] && (((UIMenu *)el).options & UIMenuOptionsDisplayInline)) {
            UIAction *nested = findAction(((UIMenu *)el).children, identifier);
            if (nested) return nested;
        }
    }
    return nil;
}

static UIMenu *findSubmenu(NSArray<UIMenuElement *> *elements, NSString *title) {
    for (UIMenuElement *el in elements) {
        if ([el isKindOfClass:UIMenu.class]) {
            UIMenu *m = (UIMenu *)el;
            if (!((m.options & UIMenuOptionsDisplayInline)) && [m.title isEqualToString:title]) return m;
            if (m.options & UIMenuOptionsDisplayInline) {
                UIMenu *nested = findSubmenu(m.children, title);
                if (nested) return nested;
            }
        }
    }
    return nil;
}

static void invokeAction(UIAction *action) {
    // UIAction's performWithSender:target: invokes its real handler block on UIKit.
    SEL sel = NSSelectorFromString(@"performWithSender:target:");
    if ([action respondsToSelector:sel]) {
        ((void (*)(id, SEL, id, id))objc_msgSend)(action, sel, nil, nil);
    }
}

static UIMenu *buildMenuForMoreButton(UIButton *moreButton) {
    if (!moreButton) return nil;
    SGRMenuAnchor *anchor = (SGRMenuAnchor *)moreButton;
    [anchor beginSession];
    [anchor.session menu];
    return [anchor.session playerMenuWithRows:@[]];
}

static void runChecks(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;

    // 1. Saved menu layout predating "chapters" gains ONE "chapters" entry without reordering saved items.
    [defaults setObject:@{@"main": @[@"sound", @"save", @"background"], @"more": @[@"queue", @"spotify"]} forKey:SGRKeyPlayerMenuLayout];
    NSDictionary *migrated = SGRPlayerMenuLayout();
    NSArray<NSString *> *mainIDs = migrated[@"main"];
    NSArray<NSString *> *moreIDs = migrated[@"more"];
    check(mainIDs.count >= 4 && [mainIDs[0] isEqualToString:@"sound"] && [mainIDs[1] isEqualToString:@"save"] && [mainIDs[2] isEqualToString:@"background"],
          [NSString stringWithFormat:@"saved main order preserved verbatim (%@)", mainIDs]);
    check([moreIDs isEqualToArray:@[@"queue", @"spotify"]],
          [NSString stringWithFormat:@"saved more order preserved verbatim (%@)", moreIDs]);
    NSUInteger chaptersCount = 0;
    for (NSString *i in mainIDs) if ([i isEqualToString:@"chapters"]) chaptersCount++;
    for (NSString *i in moreIDs) if ([i isEqualToString:@"chapters"]) chaptersCount++;
    check(chaptersCount == 1 && [mainIDs containsObject:@"chapters"],
          [NSString stringWithFormat:@"migrated layout gains exactly 1 chapters entry in main (count=%lu)", (unsigned long)chaptersCount]);

    gTrack = [MockTrack new];
    gTrack.mockURI = @"spotify:episode:ep-with-chapters";
    gState = [MockState new];
    gState.mockTrack = gTrack;

    // 2. Build real player + FloatingElementsUnit + PlayerMenu.m "..." button.
    UIWindow *window = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 393, 852)];
    window.rootViewController = [UIViewController new];
    window.traitOverrides.userInterfaceIdiom = UIUserInterfaceIdiomPhone;
    window.hidden = NO;

    _TtC19NowPlaying_ViewImpl24NowPlayingViewController *npv = [_TtC19NowPlaying_ViewImpl24NowPlayingViewController new];
    npv.view = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 393, 852)];
    npv.view.traitOverrides.userInterfaceIdiom = UIUserInterfaceIdiomPhone;
    [window addSubview:npv.view];

    UIView *stack = [[UIView alloc] initWithFrame:CGRectMake(0, 480, 393, 300)];
    stack.accessibilityIdentifier = @"npv.bottomStackView";
    [npv.view addSubview:stack];

    _TtC20NowPlaying_ModesImpl20FloatingElementsUnit *floating = [_TtC20NowPlaying_ModesImpl20FloatingElementsUnit new];
    floating.view = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 393, 36)];
    [stack addSubview:floating.view];

    UIView *titleUnit = [[UIView alloc] initWithFrame:CGRectMake(0, 40, 393, 64)];
    UIStackView *row = [[UIStackView alloc] initWithFrame:CGRectMake(32, 8, 329, 48)];
    UIView *titleLabel = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 200, 48)];
    titleLabel.accessibilityIdentifier = @"now-playing-title-label";
    [row addArrangedSubview:titleLabel];
    [titleUnit addSubview:row];
    [stack addSubview:titleUnit];

    UIControl *spotifyHeaderMore = [[UIControl alloc] initWithFrame:CGRectMake(340, 60, 44, 44)];
    [npv.view addSubview:spotifyHeaderMore];
    SGRPlayerMenuWatch(spotifyHeaderMore);
    SGRPlayerMenuInTitleRow(titleLabel);

    UIButton *moreBtn = nil;
    for (UIView *v in row.subviews) {
        if ([v isKindOfClass:UIButton.class]) { moreBtn = (UIButton *)v; break; }
    }
    check(moreBtn != nil && SGRPlayerMenuAvailableIn(window), @"PlayerMenu.m mounted live ... button in title row");

    // Mount live podcast Chapters control in FloatingElementsUnit.
    ChaptersButton *chaptersCtrl = [[ChaptersButton alloc] initWithFrame:CGRectMake(24, 2, 110, 32)];
    chaptersCtrl.accessibilityIdentifier = @"nowplaying-npv-entity-segments-navigation-button";
    chaptersCtrl.accessibilityLabel = @"Chapters (4)";
    [floating.view addSubview:chaptersCtrl];

    [npv viewDidLayoutSubviews];
    [floating viewDidLayoutSubviews];
    check(chaptersCtrl.superview == floating.view && chaptersCtrl.alpha == 1
          && chaptersCtrl.layer.mask != nil && CGRectIsEmpty(chaptersCtrl.layer.mask.bounds)
          && !chaptersCtrl.userInteractionEnabled && chaptersCtrl.accessibilityElementsHidden,
          @"Chapters pill reversibly suppressed via empty 0x0 mask (authentic alpha=1 preserved)");

    // 3. Moving "chapters" to More submenu shows it ONLY in More and fires the enabled Chapters control once.
    [defaults setObject:@{@"main": @[@"save", @"hide", @"sound"], @"more": @[@"chapters", @"queue"]} forKey:SGRKeyPlayerMenuLayout];
    UIMenu *menuInMore = buildMenuForMoreButton(moreBtn);
    check(menuInMore != nil, @"built real UIMenu via ContextMenu.x + PlayerMenu.m");
    UIAction *topChapters = findAction(menuInMore.children, @"chapters");
    UIMenu *moreSubmenu = findSubmenu(menuInMore.children, @"More");
    UIAction *moreChapters = moreSubmenu ? findAction(moreSubmenu.children, @"chapters") : nil;
    check(topChapters == nil && moreChapters != nil,
          [NSString stringWithFormat:@"chapters placed in More appears ONLY inside More submenu (top=%@, more=%@)", topChapters, moreChapters]);
    check([moreChapters.title isEqualToString:@"Chapters (4)"],
          [NSString stringWithFormat:@"chapters menu item uses live localized label (got %@)", moreChapters.title]);

    invokeAction(moreChapters);
    check(chaptersCtrl.fires == 1, [NSString stringWithFormat:@"selecting chapters in More fires control once (fires=%lu)", (unsigned long)chaptersCtrl.fires]);

    // 4. Scenario 6a (A -> chapterless B): already-open A action fires NOTHING on URI switch even before pill hides;
    // once Spotify hides/disables/removes B's pill, reopening "..." omits Chapters and restores suppressed state.
    UIMenu *openMenu = buildMenuForMoreButton(moreBtn);
    UIMenu *openMore = findSubmenu(openMenu.children, @"More");
    UIAction *openChaptersAction = openMore ? findAction(openMore.children, @"chapters") : nil;
    check(openChaptersAction != nil, @"open menu captured live chapters action before episode change");

    gTrack.mockURI = @"spotify:episode:ep-without-chapters";
    invokeAction(openChaptersAction);
    check(chaptersCtrl.fires == 1,
          [NSString stringWithFormat:@"6a: selecting already-open A action after URI switch to B fires NOTHING (fires=%lu)", (unsigned long)chaptersCtrl.fires]);

    // Spotify hides/disables B's pill; reopening "..." omits Chapters and restores the pill's suppressed state.
    chaptersCtrl.hidden = YES;
    chaptersCtrl.enabled = NO;
    [floating viewDidLayoutSubviews];
    UIMenu *reopenAfterHideB = buildMenuForMoreButton(moreBtn);
    UIMenu *reopenAfterHideBMore = findSubmenu(reopenAfterHideB.children, @"More");
    check(findAction(reopenAfterHideB.children, @"chapters") == nil && (!reopenAfterHideBMore || findAction(reopenAfterHideBMore.children, @"chapters") == nil),
          @"6a: reopening menu after B pill hides/disables omits chapters");
    check(chaptersCtrl.layer.mask == nil && chaptersCtrl.userInteractionEnabled && !chaptersCtrl.accessibilityElementsHidden,
          @"6a: hiding/disabling B pill restores suppressed mask, interaction, and accessibility");

    // 5. Scenario 6b (A -> consecutive chaptered C reusing EXACT same control instance & EXACT same "Chapters" label
    // with NO relayout or label change): already-open A action fires NOTHING, while reopening "..." on C offers
    // Chapters and fires C's control once.
    gTrack.mockURI = @"spotify:episode:ep-a-reused";
    chaptersCtrl.hidden = NO;
    chaptersCtrl.enabled = YES;
    chaptersCtrl.alpha = 1;
    chaptersCtrl.accessibilityLabel = @"Chapters";
    [floating viewDidLayoutSubviews];
    UIMenu *openMenuA = buildMenuForMoreButton(moreBtn);
    UIMenu *openMoreA = findSubmenu(openMenuA.children, @"More");
    UIAction *openActionA = openMoreA ? findAction(openMoreA.children, @"chapters") : nil;
    check(openActionA != nil && [openActionA.title isEqualToString:@"Chapters"],
          @"6b: episode A offers Chapters before switching to consecutive chaptered C");

    gTrack.mockURI = @"spotify:episode:ep-c-reused";
    // No relayout, no label change, exact same chaptersCtrl instance:
    invokeAction(openActionA);
    check(chaptersCtrl.fires == 1,
          [NSString stringWithFormat:@"6b: already-open A action fires NOTHING on consecutive episode C (fires=%lu)", (unsigned long)chaptersCtrl.fires]);
    UIMenu *reopenOnC = buildMenuForMoreButton(moreBtn);
    UIMenu *reopenOnCMore = findSubmenu(reopenOnC.children, @"More");
    UIAction *chaptersOnC = reopenOnCMore ? findAction(reopenOnCMore.children, @"chapters") : nil;
    check(chaptersOnC != nil && [chaptersOnC.title isEqualToString:@"Chapters"],
          [NSString stringWithFormat:@"6b: reopening menu on consecutive episode C with reused control & identical label offers Chapters (got %@)", chaptersOnC.title]);
    invokeAction(chaptersOnC);
    check(chaptersCtrl.fires == 2,
          [NSString stringWithFormat:@"6b: selecting reopened Chapters on C fires reused control once (fires=%lu)", (unsigned long)chaptersCtrl.fires]);

    // 6. Negative check: empty/nil current URI MUST NOT offer Chapters and MUST NOT suppress native pill.
    for (id emptyURI in @[NSNull.null, @""]) {
        gTrack.mockURI = emptyURI == NSNull.null ? nil : emptyURI;
        [floating viewDidLayoutSubviews];
        UIMenu *noURIMenu = buildMenuForMoreButton(moreBtn);
        UIMenu *noURIMore = findSubmenu(noURIMenu.children, @"More");
        check(findAction(noURIMenu.children, @"chapters") == nil && (!noURIMore || findAction(noURIMore.children, @"chapters") == nil),
              [NSString stringWithFormat:@"empty URI (%@) omits Chapters from menu", emptyURI == NSNull.null ? @"nil" : @"\"\""]);
        check(chaptersCtrl.layer.mask == nil && chaptersCtrl.alpha == 1 && chaptersCtrl.userInteractionEnabled && !chaptersCtrl.accessibilityElementsHidden,
              [NSString stringWithFormat:@"empty URI (%@) leaves native Chapters pill unsuppressed and interactive", emptyURI == NSNull.null ? @"nil" : @"\"\""]);
    }
    gTrack.mockURI = @"spotify:episode:ep-c-reused";
    [floating viewDidLayoutSubviews];

    // 7. Even if URI is unchanged, hiding/disabling the pill blocks stale open action.
    UIMenu *openMenuC = buildMenuForMoreButton(moreBtn);
    UIMenu *openMoreC = findSubmenu(openMenuC.children, @"More");
    UIAction *openActionC = openMoreC ? findAction(openMoreC.children, @"chapters") : nil;
    chaptersCtrl.hidden = YES;
    chaptersCtrl.enabled = NO;
    invokeAction(openActionC);
    check(chaptersCtrl.fires == 2, [NSString stringWithFormat:@"selecting stale open action after pill hides fires NOTHING (fires=%lu)", (unsigned long)chaptersCtrl.fires]);

    // Next menu build omits chapters completely.
    [floating viewDidLayoutSubviews];
    UIMenu *nextMenu = buildMenuForMoreButton(moreBtn);
    UIMenu *nextMore = findSubmenu(nextMenu.children, @"More");
    check(findAction(nextMenu.children, @"chapters") == nil && (!nextMore || findAction(nextMore.children, @"chapters") == nil),
          @"next menu after pill hides omits chapters");

    // 8. HR B-02: Spotify fading a suppressed Chapters pill to alpha=0 alone makes it non-live and preserves alpha=0 on restore.
    chaptersCtrl.hidden = NO;
    chaptersCtrl.enabled = YES;
    chaptersCtrl.alpha = 1;
    [floating viewDidLayoutSubviews];
    UIMenu *beforeAlphaFade = buildMenuForMoreButton(moreBtn);
    UIMenu *beforeAlphaMore = findSubmenu(beforeAlphaFade.children, @"More");
    UIAction *alphaOpenAction = beforeAlphaMore ? findAction(beforeAlphaMore.children, @"chapters") : nil;
    check(alphaOpenAction != nil, @"chapters live before alpha=0 fade");
    chaptersCtrl.alpha = 0;
    invokeAction(alphaOpenAction);
    check(chaptersCtrl.fires == 2,
          [NSString stringWithFormat:@"Spotify alpha=0 fade on Chapters pill blocks stale action (fires=%lu)", (unsigned long)chaptersCtrl.fires]);
    UIMenu *afterAlphaFade = buildMenuForMoreButton(moreBtn);
    UIMenu *afterAlphaMore = findSubmenu(afterAlphaFade.children, @"More");
    check(findAction(afterAlphaFade.children, @"chapters") == nil && (!afterAlphaMore || findAction(afterAlphaMore.children, @"chapters") == nil),
          @"reopened menu after alpha=0 fade omits chapters");
    check(chaptersCtrl.layer.mask == nil && chaptersCtrl.alpha == 0 && chaptersCtrl.userInteractionEnabled,
          @"restoration after alpha=0 fade removes mask and preserves Spotify alpha=0");

    // HR B-02: Natively userInteractionEnabled=NO Chapters pill is NOT treated as live or offered in menu.
    chaptersCtrl.alpha = 1;
    chaptersCtrl.userInteractionEnabled = NO;
    [floating viewDidLayoutSubviews];
    UIMenu *nonInteractiveMenu = buildMenuForMoreButton(moreBtn);
    UIMenu *nonInteractiveMore = findSubmenu(nonInteractiveMenu.children, @"More");
    check(chaptersCtrl.layer.mask == nil && findAction(nonInteractiveMenu.children, @"chapters") == nil
          && (!nonInteractiveMore || findAction(nonInteractiveMore.children, @"chapters") == nil),
          @"natively non-interactive Chapters pill is not suppressed or offered in menu");

    // Also test fallback title when control has no accessibilityLabel or button title.
    gTrack.mockURI = @"spotify:episode:ep-fallback";
    chaptersCtrl.userInteractionEnabled = YES;
    chaptersCtrl.accessibilityLabel = nil;
    [defaults removeObjectForKey:SGRKeyPlayerMenuLayout];
    [floating viewDidLayoutSubviews];
    UIMenu *fallbackMenu = buildMenuForMoreButton(moreBtn);
    UIAction *fallbackAction = findAction(fallbackMenu.children, @"chapters");
    check(fallbackAction && [fallbackAction.title isEqualToString:@"Chapters"],
          [NSString stringWithFormat:@"empty control label falls back to localized Chapters (got %@)", fallbackAction.title]);

    // 5. Verify English and Korean localized labels in shipped Retrine.bundle.
    const char *bundleEnv = getenv("RETRINE_BUNDLE");
    check(bundleEnv != NULL, @"RETRINE_BUNDLE path provided");
    NSString *bundlePath = bundleEnv ? [NSString stringWithUTF8String:bundleEnv] : @"";
    NSDictionary *en = [NSDictionary dictionaryWithContentsOfFile:[bundlePath stringByAppendingPathComponent:@"en.lproj/Localizable.strings"]];
    NSDictionary *ko = [NSDictionary dictionaryWithContentsOfFile:[bundlePath stringByAppendingPathComponent:@"ko.lproj/Localizable.strings"]];
    check([en[@"menu.chapters"] isEqualToString:@"Chapters"] && [en[@"player.video_switch.audio"] isEqualToString:@"Switch to audio"],
          [NSString stringWithFormat:@"English labels verified (chapters=%@, audio=%@)", en[@"menu.chapters"], en[@"player.video_switch.audio"]]);
    check([ko[@"menu.chapters"] isEqualToString:@"챕터"] && [ko[@"player.video_switch.audio"] isEqualToString:@"오디오로 전환"],
          [NSString stringWithFormat:@"Korean labels verified (chapters=%@, audio=%@)", ko[@"menu.chapters"], ko[@"player.video_switch.audio"]]);

    [defaults removeObjectForKey:SGRKeyPlayerMenuLayout];
    printf("chapters-menu checks: %d of %d right -- %s\n", checked - failed, checked, failed ? "FAIL" : "PASS");
    fflush(stdout);
    exit(failed ? 1 : 0);
}

@interface ChaptersCheckApp : UIResponder <UIApplicationDelegate>
@end
@implementation ChaptersCheckApp
- (void)startChecks { runChecks(); }
- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)options {
    [self performSelector:@selector(startChecks) withObject:nil afterDelay:0];
    return YES;
}
@end

int main(int argc, char *argv[]) {
    @autoreleasepool { return UIApplicationMain(argc, argv, nil, NSStringFromClass(ChaptersCheckApp.class)); }
}
