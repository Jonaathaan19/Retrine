// Scenario 4 regression: real PlayerTitle.x + DJPlayer.x through Logos on Mac Catalyst.
// Covers:
// - Long, explicit DJ title where footer settles AFTER title, AND reversed (title settles AFTER footer), AND RTL.
// - Waveform occupies one auxiliary slot beside Add, clear of title marquee and SGRTitleMark, with NO "...".
// - Lyrics, Connect, Queue occupy 3 standard positions (0.216, 0.5, 0.784) when relocated.
// - Tap & long-press hit-test at the waveform reach the real DJ control; touches just outside do not.
// - VoiceOver finds the real DJ control exactly once at the drawn slot (bridge carries no accessibility identity).
// - Opening a player page (SGRPlayerPageOpen()) OR returning to DJ speech restores 4 footer slots (0.2, 0.4, 0.6, 0.8)
//   and leaves NO hit target at the old title slot position.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "Core/SGCore.h"
#import "Shared/Fonts/Fonts.h"
#import "Shared/Player/PlayerState.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Redesigned/Player/Player.h"
#import "../harness-fail.h"

@implementation SPTPlayerTrack @end
@implementation SPTPlayerState @end

static BOOL sg_pageOpen, sg_twoColumns, sg_musicIcons = YES;
static int checked, failed;

SGAppFont SGAppFontDrawn(void) { return SGAppFontSystem; }
BOOL SGRStarAddOn(void) { return YES; }
BOOL SGRedesignedUI(void) { return YES; }
BOOL SGEnabled(NSString *key) { return [key isEqualToString:SGRKeyPlayerMusicIcons] ? sg_musicIcons : NO; }
BOOL SGFlag(NSString *key, BOOL fallback) { return fallback; }
NSInteger SGInt(NSString *key, NSInteger fallback) { return fallback; }
void SGPresentDark(UIViewController *controller) {}
UIColor *SGRAccentColor(void) { return nil; }
SPTPlayerState *SGPlayerState(void) { return nil; }
BOOL SGRPlayerPageOpen(void) { return sg_pageOpen; }
BOOL SGRPlayerTwoColumns(void) { return sg_twoColumns; }
void SGRBackdropInkObserve(UIView *view, void (^changed)(void)) {}
UIColor *SGRInkFor(UIView *view, CGFloat alpha, CGFloat lightAlpha, BOOL *plusL) {
    if (plusL) *plusL = NO;
    return [UIColor colorWithWhite:1 alpha:alpha];
}
NSString *SGLyricsTranslatedTitle(NSString *trackID, NSString *title, NSString *artist, NSString **artistOut) { return nil; }
NSString *SGLyricsSimplifiedTitle(NSString *title) { return title; }
NSNotificationName const SGTranslatedTitleDidChangeNotification = @"dj-slot.translated";
NSNotificationName const SGTitleTranslationSettingsDidChangeNotification = @"dj-slot.settings";
NSNotificationName const SGSimplifyTitlesDidChangeNotification = @"dj-slot.simplify";

UIView *SGRFindByIdentifier(UIView *root, NSString *identifier, const void *cacheKey) {
    if ([root.accessibilityIdentifier isEqualToString:identifier]) return root;
    for (UIView *child in root.subviews) {
        UIView *found = SGRFindByIdentifier(child, identifier, cacheKey);
        if (found) return found;
    }
    return nil;
}
void SGRPlayerWatchLook(UIView *host) {}
void SGRVanish(UIView *view) { if (view) { view.alpha = 0; view.userInteractionEnabled = NO; } }
void SGRSuppress(UIView *view) { if (view) view.alpha = 0; }
void SGRBlankView(UIView *view) { if (view) view.layer.mask = [CALayer layer]; }
void SGRPlayerPlayGlyphIn(UIView *host) {}
void SGRPlayerPlaceGlyph(SGRGlyphView *glyph, UIView *button, CGFloat dy) {
    glyph.center = CGPointMake(CGRectGetMidX(button.bounds), CGRectGetMidY(button.bounds) + dy);
}
static char kLyricsBtnKey, kConnectGlyphKey;
SGRGlyphView *SGRPlayerGlyphFor(UIView *host, const void *key, NSString *symbol, CGFloat size) {
    SGRGlyphView *g = objc_getAssociatedObject(host, key);
    if (!g) {
        g = [[SGRGlyphView alloc] initWithSymbol:symbol pointSize:size weight:UIImageSymbolWeightSemibold];
        g.accessibilityIdentifier = [@"retrine.glyph." stringByAppendingString:symbol];
        objc_setAssociatedObject(host, key, g, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return g;
}
SGRGlyphButton *SGRPlayerLyricsGlyphIn(UIView *host) {
    SGRGlyphButton *b = objc_getAssociatedObject(host, &kLyricsBtnKey);
    if (!b) {
        b = [SGRGlyphButton buttonWithSymbol:@"quote.bubble" pointSize:20 title:@"Lyrics"];
        b.accessibilityIdentifier = @"retrine.footer.lyrics";
        objc_setAssociatedObject(host, &kLyricsBtnKey, b, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (b.superview != host) [host addSubview:b];
    return b;
}
void SGRPlayerLyricsChanged(void) {}
SGRGlyphButton *SGRPlayerQueueGlyphIn(UIView *host, BOOL djFooter) {
    HARNESS_CHECK(djFooter);
    SGRGlyphButton *button = (id)SGRFindByIdentifier(host, @"retrine.player.queue", NULL);
    if (!button) {
        button = [SGRGlyphButton buttonWithSymbol:@"list.bullet" pointSize:20 title:@"Queue"];
        button.accessibilityIdentifier = @"retrine.player.queue";
        [host addSubview:button];
    }
    return button;
}
UIView *SGRPlayerConnectGlyphIn(UIView *host, UIView *connect) {
    UIView *g = objc_getAssociatedObject(connect, &kConnectGlyphKey);
    if (!g && connect) {
        g = [[UIView alloc] initWithFrame:CGRectMake(10, 14, 20, 20)];
        g.accessibilityIdentifier = @"retrine.footer.connectGlyph";
        [connect addSubview:g];
        objc_setAssociatedObject(connect, &kConnectGlyphKey, g, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return g;
}
void SGRPlayerCoverConnect(UIView *holder, UIView *glyph) {}
UIView *SGRPlayerFooterGlyph(SGRGlyphButton *button, NSString *name) {
    button.accessibilityIdentifier = [@"retrine.footer." stringByAppendingString:name];
    return nil;
}
// A rhythm that respaces the stack on every pass, as PlayerFooter.x's did measured from inside the title's layout on
// device: the title's unit lands 2 pt higher or lower each time and its container lays out again. Past the cap it stops,
// so a build that loops on it fails the count instead of hanging the harness.
static BOOL sg_rhythmUnsettled;
static int sg_lowerRowCalls;
static const int kUnsettledRespaceCap = 64;
static __weak UIView *sg_rhythmTitleUnit, *sg_rhythmTitleContainer;

// Lower the footer by 12 pt just as PlayerFooter.x does, so DJPlayer.x must measure the slot AFTER lowering.
void SGRPlayerLowerRow(UIView *host) {
    host.transform = CGAffineTransformMakeTranslation(0, 12);
    sg_lowerRowCalls++;
    if (!sg_rhythmUnsettled || sg_lowerRowCalls > kUnsettledRespaceCap) return;
    UIView *unit = sg_rhythmTitleUnit;
    CGRect frame = unit.frame;
    frame.origin.y += sg_lowerRowCalls % 2 ? 2 : -2;
    unit.frame = frame;
    [sg_rhythmTitleContainer setNeedsLayout];
}
BOOL SGOpenSpotifyURI(NSURL *uri) { return YES; }

@interface _TtC19Endless_DJMusicImpl32DJMInformationUnitViewController : UIViewController @end
@implementation _TtC19Endless_DJMusicImpl32DJMInformationUnitViewController @end

@interface _TtC19Endless_DJMusicImpl25DJMHeadUnitViewController : UIViewController @end
@implementation _TtC19Endless_DJMusicImpl25DJMHeadUnitViewController @end

@interface _TtC19Endless_DJMusicImpl27DJMFooterUnitViewController : UIViewController @end
@implementation _TtC19Endless_DJMusicImpl27DJMFooterUnitViewController @end

static void check(BOOL ok, NSString *what) {
    checked++;
    if (!ok) failed++;
    printf("%s %s\n", ok ? "PASS" : "FAIL", what.UTF8String);
    fflush(stdout);
}

static void pumpRunLoop(void) {
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.03]];
}

@interface DJMarqueeMock : UIView
@property (nonatomic, strong) UILabel *label;
@end
@implementation DJMarqueeMock
- (void)layoutSubviews {
    [super layoutSubviews];
    CGSize size = self.label.intrinsicContentSize;
    BOOL rtl = self.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    CGFloat x = rtl && size.width < self.bounds.size.width ? self.bounds.size.width - size.width : 0;
    self.label.frame = CGRectMake(x, (self.bounds.size.height - size.height) / 2, size.width, size.height);
}
@end

@interface DJControlButton : UIButton
@property (nonatomic) NSUInteger taps;
@property (nonatomic, strong) UILongPressGestureRecognizer *voicePress;
@end
@implementation DJControlButton
- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.isAccessibilityElement = YES;
    self.accessibilityLabel = @"DJ";
    [self addTarget:self action:@selector(onTap) forControlEvents:UIControlEventTouchUpInside];
    _voicePress = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(onLongPress:)];
    [self addGestureRecognizer:_voicePress];
    return self;
}
- (void)onTap { self.taps++; }
- (void)onLongPress:(UILongPressGestureRecognizer *)g {}
@end

typedef struct {
    UIWindow *window;
    UIView *player;
    _TtC19Endless_DJMusicImpl32DJMInformationUnitViewController *infoVC;
    _TtC19Endless_DJMusicImpl27DJMFooterUnitViewController *footerVC;
    UIStackView *row;
    UIView *element, *container, *addSlot, *explicitHolder;
    DJMarqueeMock *title, *artist;
    UIView *djHolder, *connectHolder, *shareHolder;
    DJControlButton *djButton;
} DJScene;

static NSArray<UIView *> *allSubviews(UIView *root) {
    NSMutableArray *list = [NSMutableArray arrayWithObject:root];
    for (UIView *c in root.subviews) [list addObjectsFromArray:allSubviews(c)];
    return list;
}

static void collectVoiceOver(UIView *view, NSMutableArray<UIView *> *out) {
    if (!view || view.hidden || view.alpha <= 0.01 || view.accessibilityElementsHidden) return;
    if (view.isAccessibilityElement) [out addObject:view];
    for (UIView *c in view.subviews) collectVoiceOver(c, out);
}

static DJScene buildDJScene(BOOL rtl, BOOL attachTitle) {
    DJScene s = {0};
    s.window = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 402, 874)];
    s.window.rootViewController = [UIViewController new];
    s.window.traitOverrides.userInterfaceIdiom = UIUserInterfaceIdiomPhone;
    s.window.hidden = NO;
    s.player = [[UIView alloc] initWithFrame:s.window.bounds];
    s.player.traitOverrides.userInterfaceIdiom = UIUserInterfaceIdiomPhone;
    [s.window addSubview:s.player];

    s.infoVC = [_TtC19Endless_DJMusicImpl32DJMInformationUnitViewController new];
    s.infoVC.view = [[UIView alloc] initWithFrame:CGRectMake(0, 560, 402, 64)];
    s.row = [[UIStackView alloc] initWithFrame:CGRectMake(32, 8, 338, 48)];
    s.row.spacing = 12;
    s.element = [UIView new];
    [s.element setContentHuggingPriority:UILayoutPriorityDefaultLow - 1 forAxis:UILayoutConstraintAxisHorizontal];
    [s.element setContentCompressionResistancePriority:UILayoutPriorityDefaultLow - 1 forAxis:UILayoutConstraintAxisHorizontal];
    s.addSlot = [UIView new];
    [s.addSlot.widthAnchor constraintEqualToConstant:48].active = YES;
    UIButton *addBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    addBtn.frame = CGRectMake(0, 0, 48, 48);
    addBtn.accessibilityIdentifier = @"Components.UI.AddToButton";
    [s.addSlot addSubview:addBtn];
    [s.row addArrangedSubview:s.element];
    [s.row addArrangedSubview:s.addSlot];

    s.container = [UIView new];
    s.container.translatesAutoresizingMaskIntoConstraints = NO;
    [s.element addSubview:s.container];
    s.title = [DJMarqueeMock new];
    s.title.accessibilityIdentifier = @"now-playing-title-label";
    s.title.clipsToBounds = YES;
    s.title.translatesAutoresizingMaskIntoConstraints = NO;
    s.title.label = [UILabel new];
    s.title.label.text = @"A Very Long Explicit AI DJ Song Title That Must Marquee Cleanly";
    s.title.label.font = [UIFont systemFontOfSize:20 weight:UIFontWeightSemibold];
    [s.title addSubview:s.title.label];

    s.artist = [DJMarqueeMock new];
    s.artist.accessibilityIdentifier = @"now-playing-subtitle-label";
    s.artist.clipsToBounds = YES;
    s.artist.translatesAutoresizingMaskIntoConstraints = NO;
    s.artist.label = [UILabel new];
    s.artist.label.text = @"DJ Artist Name";
    s.artist.label.font = [UIFont systemFontOfSize:16];
    [s.artist addSubview:s.artist.label];

    UIStackView *badges = [UIStackView new];
    badges.spacing = 2;
    badges.translatesAutoresizingMaskIntoConstraints = NO;
    s.explicitHolder = [UIView new];
    [s.explicitHolder.widthAnchor constraintEqualToConstant:12].active = YES;
    UIView *eIcon = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 12, 12)];
    eIcon.accessibilityIdentifier = @"Components.UI.ExplicitIcon";
    eIcon.isAccessibilityElement = YES;
    eIcon.accessibilityLabel = @"Explicit";
    UILabel *eText = [[UILabel alloc] initWithFrame:eIcon.bounds];
    eText.text = @"E";
    eText.font = [UIFont systemFontOfSize:8];
    [eIcon addSubview:eText];
    [s.explicitHolder addSubview:eIcon];
    [badges addArrangedSubview:s.explicitHolder];
    [s.container addSubview:s.title];
    [s.container addSubview:badges];
    [s.container addSubview:s.artist];
    [NSLayoutConstraint activateConstraints:@[
        [s.container.leadingAnchor constraintEqualToAnchor:s.element.leadingAnchor],
        [s.container.trailingAnchor constraintEqualToAnchor:s.element.trailingAnchor],
        [s.container.topAnchor constraintEqualToAnchor:s.element.topAnchor],
        [s.container.bottomAnchor constraintEqualToAnchor:s.element.bottomAnchor],
        [s.title.leadingAnchor constraintEqualToAnchor:s.container.leadingAnchor],
        [s.title.trailingAnchor constraintEqualToAnchor:s.container.trailingAnchor],
        [s.title.topAnchor constraintEqualToAnchor:s.container.topAnchor],
        [s.title.heightAnchor constraintEqualToConstant:28],
        [badges.leadingAnchor constraintEqualToAnchor:s.container.leadingAnchor],
        [badges.topAnchor constraintEqualToAnchor:s.title.bottomAnchor],
        [badges.heightAnchor constraintEqualToConstant:20],
        [s.artist.leadingAnchor constraintEqualToAnchor:badges.trailingAnchor constant:8],
        [s.artist.trailingAnchor constraintEqualToAnchor:s.container.trailingAnchor],
        [s.artist.topAnchor constraintEqualToAnchor:s.title.bottomAnchor],
        [s.artist.heightAnchor constraintEqualToConstant:20],
    ]];
    [s.infoVC.view addSubview:s.row];
    if (attachTitle) [s.player addSubview:s.infoVC.view];

    s.footerVC = [_TtC19Endless_DJMusicImpl27DJMFooterUnitViewController new];
    s.footerVC.view = [[UIView alloc] initWithFrame:CGRectMake(0, 740, 402, 48)];
    s.shareHolder = [[UIView alloc] initWithFrame:CGRectMake(16, 0, 48, 48)];
    UIView *share = [[UIView alloc] initWithFrame:s.shareHolder.bounds];
    share.accessibilityIdentifier = @"ShareButtonNowPlayingView";
    [s.shareHolder addSubview:share];
    [s.footerVC.view addSubview:s.shareHolder];

    s.connectHolder = [[UIView alloc] initWithFrame:CGRectMake(120, 0, 120, 48)];
    UIView *connect = [[UIView alloc] initWithFrame:s.connectHolder.bounds];
    connect.accessibilityIdentifier = @"Components.ConnectButtonOutputSwitcher";
    [s.connectHolder addSubview:connect];
    [s.footerVC.view addSubview:s.connectHolder];

    s.djHolder = [[UIView alloc] initWithFrame:CGRectMake(320, 0, 48, 48)];
    UIView *neffle = [[UIView alloc] initWithFrame:s.djHolder.bounds];
    neffle.accessibilityIdentifier = @"Components.UI.NeffleButtonNowPlayingContainerView";
    s.djButton = [[DJControlButton alloc] initWithFrame:neffle.bounds];
    [neffle addSubview:s.djButton];
    [s.djHolder addSubview:neffle];
    [s.footerVC.view addSubview:s.djHolder];
    [s.player addSubview:s.footerVC.view];

    if (rtl) {
        for (UIView *v in allSubviews(s.player)) v.semanticContentAttribute = UISemanticContentAttributeForceRightToLeft;
        for (UIView *v in allSubviews(s.infoVC.view)) v.semanticContentAttribute = UISemanticContentAttributeForceRightToLeft;
    }
    [s.row layoutIfNeeded];
    return s;
}

static UIView *findByClassName(UIView *root, NSString *name) {
    if ([NSStringFromClass(root.class) isEqualToString:name]) return root;
    for (UIView *c in root.subviews) {
        UIView *f = findByClassName(c, name);
        if (f) return f;
    }
    return nil;
}

static void verifyRelocated(DJScene s, BOOL rtl, NSString *label) {
    UIView *bridge = findByClassName(s.row, @"SGRTitleDJBridge");
    UIView *mark = findByClassName(s.container, @"SGRTitleMark");
    UIView *wave = SGRFindByIdentifier(s.footerVC.view, @"retrine.glyph.waveform", NULL);
    UIView *lyrics = SGRFindByIdentifier(s.footerVC.view, @"retrine.footer.lyrics", NULL);
    UIView *queue = SGRFindByIdentifier(s.footerVC.view, @"retrine.player.queue", NULL);
    UIView *connectGlyph = SGRFindByIdentifier(s.footerVC.view, @"retrine.footer.connectGlyph", NULL);

    check(bridge != nil && !bridge.hidden && bridge.bounds.size.width == 44,
          [NSString stringWithFormat:@"%@: DJ bridge mounted in 44pt title slot", label]);
    check(wave != nil && wave.superview == s.footerVC.view,
          [NSString stringWithFormat:@"%@: waveform glyph drawn in DJ footer", label]);
    check(mark != nil, [NSString stringWithFormat:@"%@: explicit badge SGRTitleMark present", label]);

    // No "..." button in DJ row.
    BOOL hasMore = NO;
    for (UIView *v in s.row.subviews) {
        if (![s.row.arrangedSubviews containsObject:v] && v != bridge) hasMore = YES;
    }
    check(!hasMore, [NSString stringWithFormat:@"%@: DJ title row has no ... button", label]);

    // Slot sits strictly beside Add, clear of marquee and explicit badge.
    CGRect slotInRow = bridge.frame;
    CGRect addInRow = s.addSlot.frame;
    CGRect titleInRow = [s.row convertRect:s.title.bounds fromView:s.title];
    CGRect markInRow = [s.row convertRect:mark.bounds fromView:mark];
    if (!rtl) {
        check(fabs(CGRectGetMaxX(slotInRow) - CGRectGetMinX(addInRow)) <= 0.5,
              [NSString stringWithFormat:@"%@: slot (%.1f-%.1f) sits directly left of Add (%.1f)", label, CGRectGetMinX(slotInRow), CGRectGetMaxX(slotInRow), CGRectGetMinX(addInRow)]);
        check(CGRectGetMaxX(titleInRow) <= CGRectGetMinX(slotInRow) + 0.5 && CGRectGetMaxX(markInRow) <= CGRectGetMinX(slotInRow) + 0.5,
              [NSString stringWithFormat:@"%@: title (to %.1f) and explicit mark (to %.1f) clear of slot (%.1f)", label, CGRectGetMaxX(titleInRow), CGRectGetMaxX(markInRow), CGRectGetMinX(slotInRow)]);
    } else {
        check(fabs(CGRectGetMinX(slotInRow) - CGRectGetMaxX(addInRow)) <= 0.5,
              [NSString stringWithFormat:@"%@: RTL slot (%.1f-%.1f) sits directly right of Add (%.1f)", label, CGRectGetMinX(slotInRow), CGRectGetMaxX(slotInRow), CGRectGetMaxX(addInRow)]);
        check(CGRectGetMinX(titleInRow) >= CGRectGetMaxX(slotInRow) - 0.5 && CGRectGetMinX(markInRow) >= CGRectGetMaxX(slotInRow) - 0.5,
              [NSString stringWithFormat:@"%@: RTL title (from %.1f) and mark (from %.1f) clear of slot (%.1f)", label, CGRectGetMinX(titleInRow), CGRectGetMinX(markInRow), CGRectGetMaxX(slotInRow)]);
    }

    // Drawn waveform center matches bridge slot center in window coordinates (accounting for footer lowering!).
    CGPoint slotCenterWin = [s.window convertPoint:CGPointMake(CGRectGetMidX(slotInRow), CGRectGetMidY(slotInRow)) fromView:s.row];
    CGPoint waveCenterWin = [s.window convertPoint:wave.center fromView:s.footerVC.view];
    CGPoint djBtnCenterWin = [s.window convertPoint:CGPointMake(CGRectGetMidX(s.djButton.bounds), CGRectGetMidY(s.djButton.bounds)) fromView:s.djButton];
    check(hypot(slotCenterWin.x - waveCenterWin.x, slotCenterWin.y - waveCenterWin.y) <= 1.5,
          [NSString stringWithFormat:@"%@: waveform center %@ matches title slot %@", label, NSStringFromCGPoint(waveCenterWin), NSStringFromCGPoint(slotCenterWin)]);
    check(hypot(slotCenterWin.x - djBtnCenterWin.x, slotCenterWin.y - djBtnCenterWin.y) <= 1.5,
          [NSString stringWithFormat:@"%@: real djButton center %@ matches title slot %@", label, NSStringFromCGPoint(djBtnCenterWin), NSStringFromCGPoint(slotCenterWin)]);

    // 3 standard footer positions: 0.216, 0.5, 0.784 (mirrored in RTL).
    CGFloat W = s.footerVC.view.bounds.size.width;
    CGFloat wantLyrics = round(W * (rtl ? 1 - 0.216 : 0.216));
    CGFloat wantConnect = round(W * 0.5);
    CGFloat wantQueue = round(W * (rtl ? 1 - 0.784 : 0.784));
    CGFloat connectX = [s.footerVC.view convertPoint:CGPointMake(CGRectGetMidX(connectGlyph.bounds), CGRectGetMidY(connectGlyph.bounds)) fromView:connectGlyph].x;
    check(fabs(lyrics.center.x - wantLyrics) <= 1 && fabs(connectX - wantConnect) <= 1 && fabs(queue.center.x - wantQueue) <= 1,
          [NSString stringWithFormat:@"%@: 3-slot footer positions (L=%.0f/%0.f C=%.0f/%.0f Q=%.0f/%.0f)", label, lyrics.center.x, wantLyrics, connectX, wantConnect, queue.center.x, wantQueue]);

    // Hit-test at waveform center reaches real DJ button (which holds both tap target & UILongPressGestureRecognizer).
    UIView *hit = [s.window hitTest:slotCenterWin withEvent:nil];
    check(hit == s.djButton && [hit.gestureRecognizers containsObject:s.djButton.voicePress],
          [NSString stringWithFormat:@"%@: hitTest at waveform reaches real DJ control with long-press recognizer (got %@)", label, hit]);

    // Touches just outside the 44pt slot do NOT reach the DJ control.
    CGPoint outsideLeft = CGPointMake(slotCenterWin.x - 24, slotCenterWin.y);
    CGPoint outsideTop = CGPointMake(slotCenterWin.x, slotCenterWin.y - 24);
    UIView *hitOutL = [s.window hitTest:outsideLeft withEvent:nil];
    UIView *hitOutT = [s.window hitTest:outsideTop withEvent:nil];
    check(hitOutL != s.djButton && hitOutT != s.djButton,
          [NSString stringWithFormat:@"%@: touches just outside slot do not hit DJ control", label]);

    // VoiceOver: finds real DJ control exactly once at the drawn slot's screen frame; bridge has no accessibility identity.
    NSMutableArray<UIView *> *vo = [NSMutableArray array];
    collectVoiceOver(s.player, vo);
    NSUInteger djVOCount = 0;
    UIView *djVOEl = nil;
    for (UIView *el in vo) {
        if ([el.accessibilityLabel isEqualToString:@"DJ"]) { djVOCount++; djVOEl = el; }
    }
    CGRect slotScreen = UIAccessibilityConvertFrameToScreenCoordinates(slotInRow, s.row);
    CGRect djScreen = UIAccessibilityConvertFrameToScreenCoordinates(s.djButton.bounds, s.djButton);
    CGRect voFrame = djVOEl.accessibilityFrame;
    if (CGRectIsEmpty(voFrame)) voFrame = djScreen;
    CGPoint slotScreenMid = CGPointMake(CGRectGetMidX(slotScreen), CGRectGetMidY(slotScreen));
    CGPoint voFrameMid = CGPointMake(CGRectGetMidX(voFrame), CGRectGetMidY(voFrame));
    check(djVOCount == 1 && djVOEl == s.djButton && !bridge.isAccessibilityElement && bridge.accessibilityElementsHidden
          && hypot(slotScreenMid.x - voFrameMid.x, slotScreenMid.y - voFrameMid.y) <= 1.5,
          [NSString stringWithFormat:@"%@: VoiceOver sees DJ control once (%lu) at slot frame %@ (vo=%@), bridge hidden",
           label, (unsigned long)djVOCount, NSStringFromCGRect(slotScreen), NSStringFromCGRect(voFrame)]);
}

static void verifyFourSlotFooter(DJScene s, BOOL rtl, CGPoint oldSlotWin, NSString *label) {
    UIView *bridge = findByClassName(s.row, @"SGRTitleDJBridge");
    UIView *lyrics = SGRFindByIdentifier(s.footerVC.view, @"retrine.footer.lyrics", NULL);
    UIView *queue = SGRFindByIdentifier(s.footerVC.view, @"retrine.player.queue", NULL);
    UIView *connectGlyph = SGRFindByIdentifier(s.footerVC.view, @"retrine.footer.connectGlyph", NULL);
    CGFloat W = s.footerVC.view.bounds.size.width;
    CGFloat wantL = round(W * (rtl ? 0.8 : 0.2));
    CGFloat wantC = round(W * (rtl ? 0.6 : 0.4));
    CGFloat wantQ = round(W * (rtl ? 0.4 : 0.6));
    CGFloat wantD = round(W * (rtl ? 0.2 : 0.8));
    CGFloat connectX = [s.footerVC.view convertPoint:CGPointMake(CGRectGetMidX(connectGlyph.bounds), CGRectGetMidY(connectGlyph.bounds)) fromView:connectGlyph].x;
    CGFloat djX = s.djHolder.center.x + s.djHolder.transform.tx;
    check(fabs(lyrics.center.x - wantL) <= 1 && fabs(connectX - wantC) <= 1 && fabs(queue.center.x - wantQ) <= 1 && fabs(djX - wantD) <= 1 && fabs(s.djHolder.transform.ty) <= 0.5,
          [NSString stringWithFormat:@"%@: 4-slot footer restored (L=%.0f/%.0f C=%.0f/%.0f Q=%.0f/%.0f D=%.0f/%.0f ty=%.1f)", label, lyrics.center.x, wantL, connectX, wantC, queue.center.x, wantQ, djX, wantD, s.djHolder.transform.ty]);
    UIView *staleHit = [s.window hitTest:oldSlotWin withEvent:nil];
    check((bridge == nil || !bridge.superview) && staleHit != s.djButton,
          [NSString stringWithFormat:@"%@: no hit target remains at old title slot", label]);
}

static void runChecks(void) {
    // 1. LTR: Footer settles AFTER title.
    {
        DJScene s = buildDJScene(NO, YES);
        SGRShownTitleWatch(s.infoVC.view);
        [s.row layoutIfNeeded];
        [s.footerVC viewDidLayoutSubviews];
        verifyRelocated(s, NO, @"LTR footer-after-title");

        UIView *bridge = findByClassName(s.row, @"SGRTitleDJBridge");
        CGPoint oldSlotWin = [s.window convertPoint:CGPointMake(CGRectGetMidX(bridge.frame), CGRectGetMidY(bridge.frame)) fromView:s.row];

        // Opening a player page restores 4 footer slots and leaves no hit target at old title slot.
        sg_pageOpen = YES;
        SGRShownTitleSlide(88);
        verifyFourSlotFooter(s, NO, oldSlotWin, @"LTR page-open");

        // Closing page restores relocation cleanly.
        sg_pageOpen = NO;
        SGRShownTitleSlide(0);
        verifyRelocated(s, NO, @"LTR page-closed");

        // Returning to DJ speech (title cleared/hidden) immediately disables hit-test and restores 4-slot footer.
        s.title.hidden = YES;
        UIView *immediateHit = [s.window hitTest:oldSlotWin withEvent:nil];
        check(immediateHit != s.djButton, @"LTR DJ-speaking: synchronous hitTest at old slot immediately stops reaching DJ button");
        pumpRunLoop();
        verifyFourSlotFooter(s, NO, oldSlotWin, @"LTR DJ-speaking");

        // Two-column iPad mode keeps 4-slot footer.
        s.title.hidden = NO;
        pumpRunLoop();
        verifyRelocated(s, NO, @"LTR track-resumed");
        sg_twoColumns = YES;
        SGRShownTitleRestyle();
        verifyFourSlotFooter(s, NO, oldSlotWin, @"iPad two-columns");
        sg_twoColumns = NO;
    }

    // 2. LTR Reversed: Title settles AFTER footer.
    {
        DJScene s = buildDJScene(NO, NO);
        [s.footerVC viewDidLayoutSubviews];
        // Footer alone starts in 4-slot layout.
        check(fabs(s.djHolder.transform.ty) <= 0.5, @"LTR title-after-footer: initial footer keeps 4-slot layout before title mounts");
        [s.player addSubview:s.infoVC.view];
        [s.row layoutIfNeeded];
        SGRShownTitleWatch(s.infoVC.view);
        verifyRelocated(s, NO, @"LTR title-after-footer");
    }

    // 3. RTL: Footer settles after title.
    {
        DJScene s = buildDJScene(YES, YES);
        SGRShownTitleWatch(s.infoVC.view);
        [s.row layoutIfNeeded];
        [s.footerVC viewDidLayoutSubviews];
        verifyRelocated(s, YES, @"RTL footer-after-title");
        UIView *bridge = findByClassName(s.row, @"SGRTitleDJBridge");
        CGPoint oldSlotWin = [s.window convertPoint:CGPointMake(CGRectGetMidX(bridge.frame), CGRectGetMidY(bridge.frame)) fromView:s.row];
        sg_pageOpen = YES;
        SGRShownTitleSlide(88);
        verifyFourSlotFooter(s, YES, oldSlotWin, @"RTL page-open");
        sg_pageOpen = NO;
    }

    // 4. HR B-07: RTL Reversed (title settles AFTER footer).
    {
        DJScene s = buildDJScene(YES, NO);
        [s.footerVC viewDidLayoutSubviews];
        check(fabs(s.djHolder.transform.ty) <= 0.5, @"RTL title-after-footer: initial footer keeps 4-slot layout before title mounts");
        [s.player addSubview:s.infoVC.view];
        [s.row layoutIfNeeded];
        SGRShownTitleWatch(s.infoVC.view);
        verifyRelocated(s, YES, @"RTL title-after-footer");
    }

    // 5. HR B-05: Compact-width iPad (UIUserInterfaceIdiomPad with SGRPlayerTwoColumns() == NO) MUST NOT relocate DJ.
    {
        DJScene s = buildDJScene(NO, YES);
        s.window.traitOverrides.userInterfaceIdiom = UIUserInterfaceIdiomPad;
        s.player.traitOverrides.userInterfaceIdiom = UIUserInterfaceIdiomPad;
        [s.window updateTraitsIfNeeded];
        [s.row updateTraitsIfNeeded];
        sg_twoColumns = NO;
        SGRShownTitleWatch(s.infoVC.view);
        [s.row layoutIfNeeded];
        [s.footerVC viewDidLayoutSubviews];
        CGPoint titleSlotProbe = [s.window convertPoint:CGPointMake(CGRectGetMinX(s.addSlot.frame) - 22, CGRectGetMidY(s.row.bounds)) fromView:s.row];
        verifyFourSlotFooter(s, NO, titleSlotProbe, @"compact iPad (twoColumns=NO)");
    }

    // 6. The title row's slot moving inside a layout pass only places the footer: it never runs the footer's rhythm
    // again, which, respacing the stack on every pass, wedged the main thread opening the DJ player.
    {
        DJScene s = buildDJScene(NO, YES);
        SGRShownTitleWatch(s.infoVC.view);
        [s.row layoutIfNeeded];
        [s.footerVC viewDidLayoutSubviews];
        sg_rhythmTitleUnit = s.infoVC.view;
        sg_rhythmTitleContainer = s.container;
        sg_lowerRowCalls = 0;
        sg_rhythmUnsettled = YES;
        [s.footerVC.view setNeedsLayout];
        [s.window layoutIfNeeded];
        sg_rhythmUnsettled = NO;
        check(sg_lowerRowCalls == 1,
              [NSString stringWithFormat:@"unsettled rhythm: one footer pass lowers the row once (%d)", sg_lowerRowCalls]);
        verifyRelocated(s, NO, @"unsettled rhythm");
    }

    printf("dj-title-slot checks: %d of %d right -- %s\n", checked - failed, checked, failed ? "FAIL" : "PASS");
    fflush(stdout);
    exit(failed ? 1 : 0);
}

@interface DJCheckApp : UIResponder <UIApplicationDelegate>
@end
@implementation DJCheckApp
- (void)startChecks { runChecks(); }
- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)options {
    [self performSelector:@selector(startChecks) withObject:nil afterDelay:0];
    return YES;
}
@end

int main(int argc, char *argv[]) {
    @autoreleasepool { return UIApplicationMain(argc, argv, nil, NSStringFromClass(DJCheckApp.class)); }
}
