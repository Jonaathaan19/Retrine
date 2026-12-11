// Spotify owns the queue. In the sheet and the two-column side list History is read-only
// above the current song; only Up Next offers a skip.
// History adapted from the GPL-3 jadetheda and michaelmelita1 forks.
//
// The Music app's queue (SGRKeyPlayerQueueStyle) is the same list drawn its way, as the page PlayerLyrics.x puts under the
// cover's thumbnail: a row of toggles over it (shuffle, repeat, the sleep timer where the Music app has Autoplay, and
// AutoMix, each on as the Music app marks one, a light capsule with the glyph cut out of it), then the songs to come
// under the headings the Music app gives them (Playing Next for songs queued by hand, Continue Playing for the album or
// playlist, Autoplaying similar music for autoplay), each with a grip that moves it among its section's songs, and
// History above them, out of sight until the list is pulled down. The gaps and sizes follow the Music
// app's player as measured: 13 pt between the toggles, rows of a 48 pt cover with 4 pt corners and the titles
// beside it.
// Threading: main thread only; Spotify delivers fetches on main.
#import "Core/SGCore.h"
#import "Settings/SGPageStyle.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Shared/Player/PlayerState.h"
#import "Shared/Player/DJQueue.h"
#import "Shared/AnimatedArtwork/SGAlbumCovers.h"
#import "Shared/AutoMix/AutoMix.h"
#import "Shared/AutoMix/AutoMixPreview.h"
#import "Shared/Player/SleepTimer.h"
#import "Player.h"
#import "PlayerMix.h"
#import "PlayerQueue.h"
#import "Redesigned/Kit/SGRPlayingBarsView.h"
#import "Redesigned/Kit/SGRAnimatedCovers.h"
#import <UIKit/UIGestureRecognizerSubclass.h>
#import <objc/message.h>

static const NSUInteger kMaxRows = 50;
static const NSUInteger kHistoryRows = 10;
@interface SGRQueueArtwork : NSObject
@property(nonatomic, strong) SPTPlayerTrack *occurrence;
@property(nonatomic, copy) NSIndexPath *path;
@property(nonatomic, copy) NSString *album;
@property(nonatomic, copy) NSArray *sourceSize;
@end
@implementation SGRQueueArtwork
@end
@interface SGRQueueCoverRequest : NSObject
@property(nonatomic, strong) NSProgress *progress;
@property(nonatomic, strong) NSMapTable<UITableViewCell *, SGRQueueArtwork *> *cells;
@end
@implementation SGRQueueCoverRequest
@end
static char kCellArtwork;
// How long after a move a read of its revision may still be the queue before it: the post-drop read's second and
// refreshQueue's four second deadline. Past it the move is taken as rejected.
static const CFTimeInterval kSubmittedWait = 5;
static const CGFloat kBlendPadding = 8, kBlendGap = 6;
// A row's cover, the Music app's list thumbnail (iOS 26, design/applemusic-gap item 22).
static const CGFloat kCoverSide = 44;
// The Music app's queue in the player: its rows' cover (48 pt square) and corners, the
// room between the cover and the titles (its titles start 48 + 12 in from the margin), and the room above and below each
// row (56 pt a row on its player, 2026-11-25).
static const CGFloat kMusicCoverSide = 48, kMusicCoverRadius = 4, kMusicCoverGap = 12, kMusicRowPad = 4;
// Its headings: the title 16 pt under the heading's top and 15 over its bottom; with the
// line under it (what is playing from), the title 12 under the top, the line 1 under the title and 11 over the bottom.
// The title stops 10 short of the buttons at the trailing end.
static const CGFloat kMusicHeadTop = 16, kMusicHeadBottom = 15;
static const CGFloat kMusicHeadTopWithLine = 12, kMusicHeadGap = 1, kMusicHeadBottomWithLine = 11, kMusicHeadActionGap = 10;
// Its toggles' row: the controls section's header is 43 pt and its buttons'
// stack stands 5 pt short of that, so the buttons stand 38 pt with 5 under them.
static const CGFloat kMusicControlsHeight = 38, kMusicControlsBelow = 5;
// Its message when nothing is to come: white at 0.45 (the label's color in its queue's empty state).
static const CGFloat kMusicEmptyAlpha = 0.45;

// A text style's font with tight leading, as the Music app's queue rows ask for theirs (its font variant 0x100, which
// UIFont turns into this trait).
static UIFont *tightFont(UIFontTextStyle style) {
    UIFont *font = SGCategoryCappedFont(style, UIFontWeightRegular, UIContentSizeCategoryAccessibilityMedium);
    UIFontDescriptor *tight = [font.fontDescriptor fontDescriptorWithSymbolicTraits:font.fontDescriptor.symbolicTraits | UIFontDescriptorTraitTightLeading];
    return tight ? [UIFont fontWithDescriptor:tight size:0] : font;
}

static SGRPlayerQueueStyleKind sg_queueStyle;
static BOOL sg_djQueue;
__attribute__((constructor)) static void readQueueStyle(void) {
    if (!SGRedesignedUI()) return;
    sg_djQueue = SGEnabled(SGKeyDJQueue);
    if (SGInt(SGRKeyPlayerQueueStyle, SGRPlayerQueueStyleSpotify) == SGRPlayerQueueStyleMusic) sg_queueStyle = SGRPlayerQueueStyleMusic;
}

SGRPlayerQueueStyleKind SGRPlayerQueueStyle(void) {
    return sg_queueStyle;
}

static BOOL metadataSays(SPTPlayerTrack *track, NSString *key) {
    NSDictionary *metadata = [track respondsToSelector:@selector(metadata)] ? track.metadata : nil;
    return [metadata isKindOfClass:NSDictionary.class] && [[metadata[key] description] isEqualToString:@"true"];
}

// A clean track has no attachment. Spotify's regional age mark takes precedence when both flags are set.
static SGRExplicitBadgeStyle trackBadge(SPTPlayerTrack *track) {
    NSDictionary *metadata = [track respondsToSelector:@selector(metadata)] ? track.metadata : nil;
    if (![metadata isKindOfClass:NSDictionary.class]) return SGRExplicitBadgeHidden;
    if ([metadata[@"is_19_plus"] isEqual:@"true"]) return SGRExplicitBadge19;
    return [metadata[@"is_explicit"] isEqual:@"true"] ? SGRExplicitBadgeE : SGRExplicitBadgeHidden;
}

static SGRExplicitBadgeStyle shownBadge(SPTPlayerTrack *track) {
    SGRExplicitBadgeStyle source = trackBadge(track), style = SGRExplicitBadgeStyleNow();
    if (!track.trackTitle.length || source == SGRExplicitBadgeHidden || style == SGRExplicitBadgeHidden) return SGRExplicitBadgeHidden;
    return style == SGRExplicitBadgeSpotify ? source : style;
}

static NSAttributedString *markedTitle(SPTPlayerTrack *track, UIFont *font, SGRExplicitBadgeStyle shown) {
    if (!track.trackTitle.length || shown == SGRExplicitBadgeHidden) return nil;
    CGFloat side = ceil(font.capHeight * 1.1);
    NSTextAttachment *attachment = [NSTextAttachment new];
    attachment.image = SGRExplicitBadgeImage(shown, side, SGRSecondary());
    attachment.bounds = CGRectMake(0, (font.capHeight - side) / 2, side, side);
    NSMutableAttributedString *title = [[NSMutableAttributedString alloc] initWithString:[track.trackTitle stringByAppendingString:@" "]];
    [title appendAttributedString:[NSAttributedString attributedStringWithAttachment:attachment]];
    return title;
}

// Where a track to come comes from, the way Shared/Player/SleepTimer.m reads it: queued by hand, autoplay, or the album
// or playlist playing.
typedef NS_ENUM(NSInteger, SGRQueueSource) { SGRQueueSourceContext, SGRQueueSourceQueued, SGRQueueSourceAutoplay };
static SGRQueueSource sourceOf(SPTPlayerTrack *track) {
    NSString *provider = [track respondsToSelector:@selector(provider)] ? track.provider : nil;
    if (![provider isKindOfClass:NSString.class]) provider = nil;
    if ([provider isEqualToString:@"autoplay"] || metadataSays(track, @"autoplay.is_autoplay")) return SGRQueueSourceAutoplay;
    if ([provider isEqualToString:@"queue"] || metadataSays(track, @"is_queued")) return SGRQueueSourceQueued;
    return SGRQueueSourceContext;
}

// One section of the list: its heading, the line under it, its tracks, and whether a pick skips ahead to one.
@interface SGRQueueGroup : NSObject
@property (nonatomic, copy) NSString *title, *subtitle;
@property (nonatomic, copy) NSArray<SPTPlayerTrack *> *tracks;
@property (nonatomic) BOOL upcoming;
@property (nonatomic) BOOL nowPlaying;
// The sheet's Up Next, with its heading and the blend under it (SGRQueueUpNextHeader).
@property (nonatomic) BOOL upNext;
// The Music app's page: the room the player's thumbnail and title stand in and the toggles under them, as a section of
// no rows, so they ride with the list.
@property (nonatomic) BOOL controls;
// History, whose heading has Clear.
@property (nonatomic) BOOL history;
@end
@implementation SGRQueueGroup
@end

static SGRQueueGroup *groupOf(NSString *title, NSString *subtitle, NSArray<SPTPlayerTrack *> *tracks, BOOL upcoming) {
    SGRQueueGroup *group = [SGRQueueGroup new];
    group.title = title;
    group.subtitle = subtitle;
    group.tracks = tracks ?: @[];
    group.upcoming = upcoming;
    return group;
}

// Verified against Spotify 9.1.90's metadata and live runtime. Every optional surface is gated below.
@protocol SGRQueueSnapshot <NSObject>
@property (nonatomic, readonly) SPTPlayerTrack *track;
@property (nonatomic, readonly) NSArray *prevTracks;
@property (nonatomic, readonly) NSArray *nextTracks;
@end
@protocol SGRQueuePlayer <SPTPlayer>
- (void)fetchQueue:(void (^)(id<SGRQueueSnapshot>))callback on:(dispatch_queue_t)queue;
@end

// Moving a song in the queue, the way Spotify's own queue screen does it (Spotify 9.2.0's binary, the function at
// 0x108439ed4 that calls setQueue:options:): a copy of the queue Spotify reported (copyWithZone:), its whole list of
// tracks to come in the new order (-[SPTPlayerQueueImplementation setNextTracks:]), and the copy handed back with a
// fresh SPTCommandOptions whose overrideRestrictions is on (-[SPTEsperantoPlayer setQueue:options:]). The copy keeps
// the reported queue's revision, which setQueue:options:loggingParams: sends on with the tracks (parseQueueRevision:),
// so a move goes against the queue it was made on. Each track keeps its own uid and provider: setQueue: rebuilds them
// from the SPTPlayerTrack objects themselves, which is why the objects Spotify reported are moved, never new ones.
static BOOL queueEditable(id queue, id player) {
    static Class options;
    if (!options) options = NSClassFromString(@"SPTCommandOptions");
    return queue && options && [queue respondsToSelector:@selector(copyWithZone:)] && [queue respondsToSelector:NSSelectorFromString(@"setNextTracks:")]
        && [options instancesRespondToSelector:NSSelectorFromString(@"setOverrideRestrictions:")]
        && [player respondsToSelector:NSSelectorFromString(@"setQueue:options:")];
}

// Only a reorder sends a queue. Keep its revision; never use the submitted copy as an editable snapshot.
static void sendMove(id player, id queue, NSArray *next) {
    id copy = [queue copy];
    ((void (*)(id, SEL, NSArray *))objc_msgSend)(copy, NSSelectorFromString(@"setNextTracks:"), next);
    id options = [NSClassFromString(@"SPTCommandOptions") new];
    ((void (*)(id, SEL, BOOL))objc_msgSend)(options, NSSelectorFromString(@"setOverrideRestrictions:"), YES);
    ((id (*)(id, SEL, id, id))objc_msgSend)(player, NSSelectorFromString(@"setQueue:options:"), copy, options);
}

static id queueValue(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    return [object respondsToSelector:selector] ? ((id (*)(id, SEL))objc_msgSend)(object, selector) : nil;
}

static NSArray *trackIdentity(SPTPlayerTrack *track) {
    if (![track isKindOfClass:NSClassFromString(@"SPTPlayerTrack")]) return nil;
    NSString *uri = SGURIString(track.URI), *uid = queueValue(track, @"UID");
    if (!uri.length || ![uid isKindOfClass:NSString.class] || !uid.length) return nil;
    return @[uri, uid, track.provider ?: @""];
}

static NSString *historyKey(SPTPlayerTrack *track) {
    NSString *uri = SGURIString(track.URI), *uid = queueValue(track, @"UID");
    if (!uri.length) return nil;
    return [NSString stringWithFormat:@"%@\t%@", uri, [uid isKindOfClass:NSString.class] ? uid : @""];
}

static NSArray<SPTPlayerTrack *> *queueTracks(NSArray *tracks, NSUInteger limit, BOOL history) {
    NSMutableArray *songs = [NSMutableArray new];
    if (![tracks isKindOfClass:NSArray.class]) return songs;
    for (SPTPlayerTrack *track in tracks) {
        if (![track isKindOfClass:NSClassFromString(@"SPTPlayerTrack")] || !track.trackTitle.length ||
            !SGURIString(track.URI) || (history && ![SGURIString(track.URI) hasPrefix:@"spotify:track:"])) continue;
        [songs addObject:track];
        if (songs.count == limit) break;
    }
    return songs;
}

// The blend from the playing song into `next`; nil when the facts say nothing about that pair.
static NSString *blendInto(SPTPlayerTrack *next) {
    SGTransitionFacts *facts = SGAutoMixCurrentTransition();
    if (!SGRMixShowsQueue() || !facts || !SGRMixTrackIs(SGPlayerState().track, facts.fromURI, facts.fromUID)
        || !SGRMixTrackIs(next, facts.toURI, facts.toUID)) return nil;
    if (facts.kind == SGTransitionKindSpotifyAutomix) return SGL(@"settings.player.queue.blend.spotify", @"Spotify AutoMix");
    SGTransitionSettings settings;
    if (facts.kind != SGTransitionKindCrossfade || !SGTransitionSettingsRead(&settings)) return nil;
    return [NSString stringWithFormat:SGL(@"settings.player.queue.blend.crossfade", @"Crossfade, %ld s"), lround(settings.milliseconds / 1000.0)];
}

// The line over the first row: the merge glyph and the blend's name, read out as the name.
@interface SGRQueueBlendView : UIView
@property (nonatomic, readonly) UILabel *label;
@end

@implementation SGRQueueBlendView {
    UIImageView *_glyph;
}

- (instancetype)init {
    if (!(self = [super initWithFrame:CGRectZero])) return nil;
    _glyph = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"arrow.triangle.merge"]];
    _glyph.tintColor = SGRSecondary();
    _glyph.contentMode = UIViewContentModeScaleAspectFit;
    _label = [UILabel new];
    _label.textColor = SGRSecondary();
    _label.numberOfLines = 0;
    [self addSubview:_glyph];
    [self addSubview:_label];
    self.isAccessibilityElement = YES;
    self.accessibilityTraits = UIAccessibilityTraitStaticText;
    [self takeFont];
    return self;
}

- (void)takeFont {
    _label.font = SGCategoryCappedFont(UIFontTextStyleFootnote, UIFontWeightRegular, UIContentSizeCategoryAccessibilityMedium);
    _glyph.preferredSymbolConfiguration = [UIImageSymbolConfiguration configurationWithFont:_label.font];
}

- (void)setText:(NSString *)text {
    _label.text = text;
    self.accessibilityLabel = text;
    [self setNeedsLayout];
}

- (CGFloat)glyphWidth {
    return ceil(_glyph.intrinsicContentSize.width);
}

- (CGFloat)heightForWidth:(CGFloat)width {
    CGFloat text = width - self.layoutMargins.left - self.layoutMargins.right - [self glyphWidth] - kBlendGap;
    return ceil([_label sizeThatFits:CGSizeMake(text, CGFLOAT_MAX)].height) + 2 * kBlendPadding;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat x = self.layoutMargins.left, glyph = [self glyphWidth];
    CGFloat width = self.bounds.size.width - x - self.layoutMargins.right - glyph - kBlendGap;
    CGFloat height = ceil([_label sizeThatFits:CGSizeMake(width, CGFLOAT_MAX)].height);
    _glyph.frame = CGRectMake(x, kBlendPadding, glyph, _label.font.lineHeight);
    _label.frame = CGRectMake(x + glyph + kBlendGap, kBlendPadding, width, height);
}

- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    [self takeFont];
}

@end

// The Up Next heading and, under it, the blend into the first song. A header view of the table's own kind, so the
// table gives it the margins it gives its own headers (History, Now Playing): the heading and the blend stand where
// their headings do, over the rows' covers.
@interface SGRQueueUpNextHeader : UITableViewHeaderFooterView
@property (nonatomic, readonly) UILabel *title;
@property (nonatomic, readonly) SGRQueueBlendView *blend;
@end

@implementation SGRQueueUpNextHeader

- (instancetype)initWithReuseIdentifier:(NSString *)identifier {
    if (!(self = [super initWithReuseIdentifier:identifier])) return nil;
    _title = [UILabel new];
    _title.text = SGL(@"settings.player.queue.up_next", @"Up Next");
    _title.textColor = SGRSecondary();
    _blend = [SGRQueueBlendView new];
    [self.contentView addSubview:_title];
    [self.contentView addSubview:_blend];
    return self;
}

- (CGFloat)headingHeight {
    return ceil(_title.font.lineHeight) + 2 * kBlendPadding;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    UIView *content = self.contentView;
    UIEdgeInsets margins = content.layoutMargins;
    CGFloat width = content.bounds.size.width;
    _title.frame = CGRectMake(margins.left, kBlendPadding, MAX(0, width - margins.left - margins.right), ceil(_title.font.lineHeight));
    _blend.layoutMargins = UIEdgeInsetsMake(0, margins.left, 0, margins.right);
    _blend.frame = CGRectMake(0, [self headingHeight], width, _blend.hidden ? 0 : [_blend heightForWidth:width]);
}

@end

// A heading of the Music app's queue: its title, the line under it, and the blend into the first song under the first
// heading of the songs to come. Laid out by hand at the player's margin, the heading not pinned (the list is grouped).
@interface SGRQueueMusicHeader : UITableViewHeaderFooterView
@property (nonatomic, readonly) UILabel *title, *subtitle;
@property (nonatomic, readonly) SGRQueueBlendView *blend;
// History's Clear, at the heading's trailing end; hidden on the other headings.
@property (nonatomic, readonly) UIButton *action;
@property (nonatomic, copy) void (^onAction)(void);
- (void)setActionTitle:(NSString *)title;
- (CGFloat)heightForWidth:(CGFloat)width;
@end

@implementation SGRQueueMusicHeader

- (instancetype)initWithReuseIdentifier:(NSString *)identifier {
    if (!(self = [super initWithReuseIdentifier:identifier])) return nil;
    self.backgroundConfiguration = [UIBackgroundConfiguration clearConfiguration];
    _title = [UILabel new];
    _title.textColor = SGRPrimary();
    _subtitle = [UILabel new];
    _subtitle.textColor = SGRSecondary();
    _blend = [SGRQueueBlendView new];
    _blend.layoutMargins = UIEdgeInsetsMake(0, SGRPlayerSideMargin, 0, SGRPlayerSideMargin);
    // Its Clear is a plain button with its title only.
    UIButtonConfiguration *clear = [UIButtonConfiguration plainButtonConfiguration];
    clear.baseForegroundColor = SGRPrimary();
    _action = [UIButton buttonWithConfiguration:clear primaryAction:nil];
    _action.hidden = YES;
    [_action addTarget:self action:@selector(acted) forControlEvents:UIControlEventTouchUpInside];
    for (UIView *view in @[_title, _subtitle, _blend, _action]) [self.contentView addSubview:view];
    [self takeFonts];
    return self;
}

- (void)acted {
    if (self.onAction) self.onAction();
}

- (void)setActionTitle:(NSString *)title {
    _action.hidden = !title.length;
    if (!title.length) return;
    UIButtonConfiguration *config = _action.configuration;
    config.title = title;
    _action.configuration = config;
    [self setNeedsLayout];
}

- (void)takeFonts {
    // Its title is Headline and the line under it Footnote, both capped at XXXL.
    _title.font = SGCategoryCappedFont(UIFontTextStyleHeadline, UIFontWeightSemibold, UIContentSizeCategoryExtraExtraExtraLarge);
    _subtitle.font = SGCategoryCappedFont(UIFontTextStyleFootnote, UIFontWeightRegular, UIContentSizeCategoryExtraExtraExtraLarge);
    [self setNeedsLayout];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    [self takeFonts];
}

- (CGFloat)heightForWidth:(CGFloat)width {
    BOOL line = _subtitle.text.length > 0;
    CGFloat height = (line ? kMusicHeadTopWithLine : kMusicHeadTop) + ceil(_title.font.lineHeight) + (line ? kMusicHeadBottomWithLine : kMusicHeadBottom);
    if (line) height += kMusicHeadGap + ceil(_subtitle.font.lineHeight);
    if (_blend.label.text.length) height += [_blend heightForWidth:width];
    return height;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = self.bounds.size.width, inner = MAX(0, width - 2 * SGRPlayerSideMargin);
    CGFloat y = _subtitle.text.length ? kMusicHeadTopWithLine : kMusicHeadTop;
    BOOL rtlAction = self.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    CGFloat actionWidth = 0;
    if (!_action.hidden) {
        CGSize size = [_action sizeThatFits:CGSizeMake(inner / 2, CGFLOAT_MAX)];
        actionWidth = ceil(size.width);
        CGFloat middle = y + ceil(_title.font.lineHeight) / 2;
        _action.frame = CGRectMake(rtlAction ? SGRPlayerSideMargin : width - SGRPlayerSideMargin - actionWidth,
                                   round(middle - size.height / 2), actionWidth, ceil(size.height));
        actionWidth += kMusicHeadActionGap;
    }
    _title.frame = CGRectMake(SGRPlayerSideMargin + (rtlAction ? actionWidth : 0), y, MAX(0, inner - actionWidth), ceil(_title.font.lineHeight));
    y = CGRectGetMaxY(_title.frame);
    _subtitle.hidden = !_subtitle.text.length;
    if (!_subtitle.hidden) {
        _subtitle.frame = CGRectMake(SGRPlayerSideMargin, y + kMusicHeadGap, inner, ceil(_subtitle.font.lineHeight));
        y = CGRectGetMaxY(_subtitle.frame);
    }
    _blend.hidden = !_blend.label.text.length;
    _blend.layoutMargins = UIEdgeInsetsMake(0, SGRPlayerSideMargin, 0, SGRPlayerSideMargin);
    _blend.frame = CGRectMake(0, y, width, _blend.hidden ? 0 : [_blend heightForWidth:width]);
    BOOL rtl = self.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    NSTextAlignment alignment = rtl ? NSTextAlignmentRight : NSTextAlignmentLeft;
    _title.textAlignment = _subtitle.textAlignment = alignment;
}

@end

// What a row shows, so a report that changed nothing in the list leaves it alone.
static NSArray<NSString *> *signatureOf(NSArray<SPTPlayerTrack *> *tracks) {
    NSMutableArray<NSString *> *signature = [NSMutableArray arrayWithCapacity:tracks.count];
    for (SPTPlayerTrack *track in tracks) {
        [signature addObject:[NSString stringWithFormat:@"%@\t%@\t%@\t%@\t%ld", trackIdentity(track), SGURIString(track.URI), track.trackTitle, track.artistName ?: @"", (long)trackBadge(track)]];
    }
    return signature;
}

#ifndef __IPHONE_17_0
// UIKit calls it from iOS 13 on (back-deployed); the iOS 16.5 SDK the tweak builds with does not declare it.
@interface UIViewController (SGRIsAppearing)
- (void)viewIsAppearing:(BOOL)animated;
@end
#endif

@interface SGRQueueCutMask : CAGradientLayer
@property (nonatomic) BOOL hasCut;
@property (nonatomic) CGFloat cutStart, cutEnd;
@end
@implementation SGRQueueCutMask
@end

@class SGRQueueToggle;

@interface SGRQueueAttachedTable : UITableView
@property (nonatomic, copy) void (^visibilityChanged)(void);
@end

@implementation SGRQueueAttachedTable
- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.visibilityChanged) self.visibilityChanged();
}

- (void)setHidden:(BOOL)hidden {
    BOOL changed = self.hidden != hidden;
    [super setHidden:hidden];
    if (changed && self.visibilityChanged) self.visibilityChanged();
}
@end

static BOOL queueViewIsVisible(UIView *view) {
    if (!view.window || !SGRArtworkAppIsActive()) return NO;
    for (; view; view = view.superview) {
        if (view.hidden) return NO;
    }
    return YES;
}

// A queue report can replace the touched cell before UIKit begins reordering it. Decide who owns the
// pull at touch-down, while the original grip is still known; UIKit still receives the grip's touches.
@interface SGRQueueGripTouch : UIGestureRecognizer
@end

@implementation SGRQueueGripTouch
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    for (UIView *v = touches.anyObject.view; v && v != self.view; v = v.superview) {
        if ([NSStringFromClass(v.class) containsString:@"Reorder"]) {
            self.state = UIGestureRecognizerStateRecognized;
            return;
        }
    }
    self.state = UIGestureRecognizerStateFailed;
}

- (BOOL)shouldBeRequiredToFailByGestureRecognizer:(UIGestureRecognizer *)other {
    if (other == ((UITableView *)self.view).panGestureRecognizer) return YES;
    return [other isKindOfClass:UIPanGestureRecognizer.class] && other.view &&
        [self.view.superview isDescendantOfView:other.view];
}

- (BOOL)canPreventGestureRecognizer:(UIGestureRecognizer *)other { return NO; }
@end

// The NPV list pan feeds scrollPanAction: (handleCollapsePan: on regular), but the overlay
// also has a standalone dismiss/collapse pan. Present/expand belongs to the same delegate.
@interface SGRQueuePlayerPanBoundary : UIGestureRecognizer
@end
@implementation SGRQueuePlayerPanBoundary
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    self.state = UIGestureRecognizerStateRecognized;
}

- (BOOL)shouldBeRequiredToFailByGestureRecognizer:(UIGestureRecognizer *)other {
    if (![other isKindOfClass:UIPanGestureRecognizer.class] || !other.view ||
        ![self.view.superview isDescendantOfView:other.view]) return NO;
    UIScrollView *list = (UIScrollView *)other.view;
    if ([list isKindOfClass:UICollectionView.class] && other == list.panGestureRecognizer &&
        [list.accessibilityIdentifier isEqualToString:@"scrolling_npv_collection_view_accessibility_identifier"]) return YES;

    id coordinator = other.delegate;
    Class cls = object_getClass(coordinator);
    if (!cls) return NO;
    const char *slot;
    if (cls == objc_getClass("_TtC19MainUI_TabBarUIImpl25CompactGestureCoordinator") ||
        cls == objc_getClass("_TtC19MainUI_TabBarUIImpl28DuoDismissGestureCoordinator"))
        slot = "$__lazy_storage_$_dismissPanGesture";
    else if (cls == objc_getClass("_TtC19MainUI_TabBarUIImpl18GestureCoordinator"))
        slot = "$__lazy_storage_$_collapsePanGesture";
    else return NO;
    Ivar pan = class_getInstanceVariable(cls, slot);
    const char *type = pan ? ivar_getTypeEncoding(pan) : NULL;
    if (!type) return NO;
    if (*type == '@') return object_getIvar(coordinator, pan) == other;
    if (*type) return NO;

    // Swift's untyped slot can be compared by identity, not retained as an Objective-C object.
    const void *value;
    ptrdiff_t offset = ivar_getOffset(pan);
    size_t size = class_getInstanceSize(cls);
    if (offset < 0 || size < sizeof(value) || (size_t)offset > size - sizeof(value)) return NO;
    memcpy(&value, (const uint8_t *)(__bridge const void *)coordinator + offset, sizeof(value));
    return value == (__bridge const void *)other;
}

- (BOOL)canPreventGestureRecognizer:(UIGestureRecognizer *)other { return NO; }
@end

// The Music app's queue table: gripping a song's reorder control starts a drag at once rather than waiting through
// UIScrollView's 150 ms touch delay (where a quick drag on iPad or inside Spotify's outer player scroll view turned
// into scrolling instead of moving the row), while drags starting on the toggles or Clear still scroll the list.
@interface SGRQueueTableView : SGRQueueAttachedTable
@end

@implementation SGRQueueTableView {
    NSHashTable<UIScrollView *> *_outerDelays;
}

- (instancetype)initWithFrame:(CGRect)frame style:(UITableViewStyle)style {
    if (!(self = [super initWithFrame:frame style:style])) return nil;
    self.delaysContentTouches = NO;
    self.alwaysBounceVertical = YES;
    self.dragInteractionEnabled = NO;
    SGRQueueGripTouch *grip = [[SGRQueueGripTouch alloc] initWithTarget:nil action:nil];
    grip.cancelsTouchesInView = NO;
    grip.delaysTouchesEnded = NO;
    [self addGestureRecognizer:grip];
    SGRQueuePlayerPanBoundary *boundary = [[SGRQueuePlayerPanBoundary alloc] initWithTarget:nil action:nil];
    boundary.cancelsTouchesInView = NO;
    boundary.delaysTouchesEnded = NO;
    [self addGestureRecognizer:boundary];
    return self;
}

- (void)dealloc {
    [self restoreOuterDelays];
}

- (BOOL)touchesShouldCancelInContentView:(UIView *)view {
    if ([view isKindOfClass:UIButton.class] || [view isKindOfClass:NSClassFromString(@"SGRQueueToggle")]) return YES;
    return [super touchesShouldCancelInContentView:view];
}

- (void)restoreOuterDelays {
    for (UIScrollView *scroll in _outerDelays) scroll.delaysContentTouches = YES;
    [_outerDelays removeAllObjects];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    [self restoreOuterDelays];
    if (!self.window) return;
    if (!_outerDelays) _outerDelays = [NSHashTable weakObjectsHashTable];
    for (UIView *v = self.superview; v; v = v.superview) {
        if (![v isKindOfClass:UIScrollView.class]) continue;
        UIScrollView *scroll = (UIScrollView *)v;
        if (!scroll.delaysContentTouches) continue;
        scroll.delaysContentTouches = NO;
        [_outerDelays addObject:scroll];
    }
}

@end

@class SGRQueueTrackCell;
@interface SGRPlayerQueueController : UITableViewController <SGPlayerStateObserver>
- (void)bindMotionCell:(SGRQueueTrackCell *)cell;
// In the two column player's side column, or the Music app's page in the player, rather than a sheet: nothing to close.
@property (nonatomic) BOOL embedded;
@property (nonatomic) BOOL fromBar;
// Drawn the Music app's way, for its page in the player (SGRPlayerQueuePage).
@property (nonatomic, readonly) BOOL musicStyle;
@property (nonatomic, copy) void (^visibilityChanged)(void);
- (instancetype)initMusicStyle;
// The Music app's page: the room over the toggles where the player's thumbnail and title stand (PlayerLyrics.x), the
// toggles, and what is told how far the list has moved from where it rests (positive as it scrolls up), so the thumbnail
// and the title ride with it.
@property (nonatomic) CGFloat headHeight;
// The toggles. The Music app pins them, and under them the heading of the songs passing beneath, to the top of its queue
// (as a collection view pins boundary items to its visible bounds): they ride up with the list until
// they reach its top and stay there, the heading pushed out by the next one as its section ends, and the rows go out of
// sight under them. Both are drawn over the rows in the list's scroll view.
@property (nonatomic, strong) UIView *controls;
@property (nonatomic, copy) void (^scrolled)(CGFloat shift);
// Back to rest at once, unless a finger is on the list.
- (void)goToRest;
- (void)placeAtUpcomingForcingLayout:(BOOL)forceLayout;
- (void)updateQueueVisibility;
- (void)tableVisibilityChanged;
@end

static BOOL djOwnsQueue(SPTPlayerState *state) {
    return sg_djQueue && SGIsDJSession(state);
}

static NSArray *reportKey(SPTPlayerState *state) {
    if (djOwnsQueue(state)) return nil;
    id revision = queueValue(state, @"queueRevision");
    if (!revision || ![SGPublishedPlayer() respondsToSelector:@selector(fetchQueue:on:)]) return nil;
    NSArray *queueKey = @[queueValue(state, @"playbackId") ?: NSNull.null, revision];
    return @[queueKey, trackIdentity(state.track) ?: SGURIString(state.track.URI) ?: @""];
}

static NSArray *statePast(SPTPlayerState *state);

@interface SGRQueueTrackCell : UITableViewCell
@property(nonatomic, weak) SGRPlayerQueueController *motionSheet;
- (UILayoutGuide *)artGuide;
@property (nonatomic, strong) SPTPlayerTrack *currentOccurrence;
- (void)updateBars;
@end
@implementation SGRQueueTrackCell
- (UILayoutGuide *)artGuide {
    UIView *parent = self.contentView;
    if ([parent isKindOfClass:UIListContentView.class]) return ((UIListContentView *)parent).imageLayoutGuide;
    for (UIView *v in parent.subviews) if ([v isKindOfClass:UIListContentView.class]) return ((UIListContentView *)v).imageLayoutGuide;
    return nil;
}
- (void)updateBars {
    SPTPlayerTrack *row = self.currentOccurrence;
    if (!row || !SGRPlayingBarsEnabled()) { SGRWithdrawBars(self); return; }
    SPTPlayerTrack *playing = SGPlayerState().track;
    NSString *uid = queueValue(row, @"UID"), *playingUID = queueValue(playing, @"UID");
    NSString *uri = SGURIString(row.URI);
    BOOL hasUID = [uid isKindOfClass:NSString.class] && uid.length;
    BOOL playingHasUID = [playingUID isKindOfClass:NSString.class] && playingUID.length;
    if (!uri.length || ![uri isEqualToString:SGURIString(playing.URI)] ||
        hasUID != playingHasUID || (hasUID && ![uid isEqualToString:playingUID])) {
        SGRWithdrawBars(self);
        return;
    }
    UIView *parent = self.contentView;
    UILayoutGuide *guide = self.artGuide;
    SGRMountBars(self, guide.owningView ? parent : nil, [guide.owningView convertRect:guide.layoutFrame toView:parent],
                 SGRRadiusThumb, kCACornerCurveContinuous, NO, nil, nil);
}
- (void)layoutSubviews {
    [super layoutSubviews];
    [self updateBars];
    if (self.motionSheet && [SGRExtraCovers() watch:self]) [self.motionSheet bindMotionCell:self];
}
- (void)prepareForReuse {
    self.motionSheet = nil;
    [SGRExtraCovers() forget:self];
    SGRForgetBarsRow(self, SGRBarsQueue);
    self.currentOccurrence = nil;
    [super prepareForReuse];
}
@end

typedef NS_ENUM(NSUInteger, SGRQueueDragFinish) {
    SGRQueueDragEnd, SGRQueueDragCancel, SGRQueueDragReplaced, SGRQueueDragDisappear
};

@implementation SGRPlayerQueueController {
    NSArray<SPTPlayerTrack *> *_tracks;
    NSArray *_signature;
    BOOL _badgeRefreshPending;
    NSArray<SPTPlayerTrack *> *_history;
    // The History Spotify reported last, oldest first, before the page's own carry and hiding (_history is drawn from it).
    NSArray *_past;
    BOOL _showsHistory;
    SPTPlayerTrack *_current;
    NSArray *_reportedKey, *_completedKey;
    NSDictionary<NSIndexPath *, SGRQueueArtwork *> *_descriptors;
    BOOL _needsSync, _disappeared;
    BOOL _fetching;
    NSUInteger _fetchGeneration;
    UILabel *_empty;
    SGRQueueUpNextHeader *_upNext;
    // Share pixels by source and size, never by the URI of the song that requested them.
    NSCache<NSArray *, UIImage *> *_covers;
    NSMutableDictionary<NSArray *, SGRQueueCoverRequest *> *_coming;
    // The sections as shown, and the blend into the first song to come.
    NSArray<SGRQueueGroup *> *_groups;
    NSString *_blendText;
    // The Music app's list opens on the songs to come, History above them: placed so once for the song playing, and
    // again for the next one while nobody is scrolling it.
    NSString *_placedFor;
    // Only the Music page holds an editable snapshot, and only until the next state fallback or edit.
    id _snapshot;
    id _reportPlayer, _dragPlayer;
    BOOL _djOwned;
    SGDJPlayableSnapshot *_displayedDJ;
    // A finger is moving a row: the list is not reloaded under it, and the queue Spotify reported meanwhile is shown once
    // it lets go.
    BOOL _reordering;
    BOOL _movedRow, _finishingDrop, _optimisticMove;
    // The submitted move's playback ID and queue revision. Track metadata can change within that revision.
    NSArray *_submittedKey;
    // Until when (CACurrentMediaTime) a read of that revision may still predate the move: Spotify can answer before it
    // applies setQueue. Past it, a move still unanswered within its revision is taken as rejected (kSubmittedWait).
    CFTimeInterval _submittedUntil;
    id _dragSnapshot;
    NSIndexPath *_dragSource, *_dragDestination;
    NSUInteger _dragGeneration;
    // The Music app's snapping between rest and History: where a drag started, and its tick.
    CGFloat _dragStart;
    UIImpactFeedbackGenerator *_feedback;
    BOOL _hapticArmed;
    // The heading held under the toggles at the top and the section it was last set for (NSNotFound once the list
    // changed, so it is set again), the section held now (NSNotFound for none), and the line in the list's visible frame
    // above which its rows are out of sight (0 while nothing is held).
    SGRQueueMusicHeader *_pinnedHeading;
    NSInteger _pinnedSection, _heldSection;
    CGFloat _cut;
    // A new song playing (a pick, a skip, the song ending): the song after it, by historyKey, and where it stood on screen
    // a moment ago. The list is put at rest at once, so the thumbnail and the title, which follow its offset, stay where
    // they are, and its rows slide up from where they stood (slideRowsBy:), as the Music app's rows move when its queue
    // changes. _slideDelta is the slide's distance and _slideStart its time,
    // for a report that reloads the rows while they are still on their way.
    NSString *_anchorKey;
    CGFloat _anchorY, _slideDelta;
    // The new song's own row as it stood a moment ago (a picture of it, and its frame in the list's visible frame), which
    // rises into the room at the top where the player's thumbnail and title stand (risePicked).
    UIView *_pickedSnap;
    CGRect _pickedFrame;
    NSMutableOrderedSet<NSString *> *_hiddenHistory;
    CFTimeInterval _slideStart;
    // How far the rows still stood below their places when a report reloaded them mid-slide, read off what is on screen
    // (the slide is a spring, far ahead of a straight line), so the new rows carry on from there rather than jump back.
    CGFloat _slideRemaining;
    // The songs to come before the one picked, as they stood a moment ago (pictures and frames in the list's visible
    // frame): they move up with the rows after them and fade, rather than vanish and leave a gap (carryOffSkipped:).
    NSArray<UIView *> *_skippedSnaps;
    NSArray<NSValue *> *_skippedFrames;
    // A song picked on this page (one to come, or one of History played again). Spotify keeps no record the page can
    // show for either: a song of History goes back to it by rewinding its History (the songs after it go back to come),
    // and a song of another context (autoplay's) starts a History of its own. So History as the page showed it, with
    // the song that was playing, is carried on (_carry) ahead of what Spotify records once the song picked is playing.
    // _carryTarget is the song picked; _carryPhase 0 until it plays, 1 while it plays (_carryBase follows the newest song
    // Spotify records meanwhile, all of which the carry already stands for), 2 once it has moved on (Spotify's songs
    // after _carryBase follow the carry). Let go once Spotify has recorded a whole History's worth since.
    NSArray<SPTPlayerTrack *> *_carry;
    SPTPlayerTrack *_carryTarget, *_carryFrom, *_carryBase;
    NSInteger _carryPhase;
    // A song of History picked: the list glides back down to rest as the Music app's does at the tap,
    // the thumbnail, the title and the toggles coming
    // down with it. _returning while it glides; what Spotify reports meanwhile is held (_heldShow, showTracks:'s
    // arguments) and shown once it is at rest, so the rows are not reloaded under the move.
    BOOL _returning;
    NSArray *_heldShow;
    NSUInteger _returnGeneration;
    // The row a finger is moving, drawn lifted (lift:).
    __weak UITableViewCell *_lifted;
}

- (void)dealloc {
    [self stopCoversExcept:nil];
}

- (instancetype)init {
    if (!(self = [super initWithStyle:UITableViewStyleInsetGrouped])) return nil;
    self.title = SGL(@"settings.player.queue.title", @"Playing Next");
    _groups = @[];
    return self;
}

- (instancetype)initMusicStyle {
    if (!(self = [super initWithStyle:UITableViewStyleGrouped])) return nil;
    self.title = SGL(@"settings.player.queue.title", @"Playing Next");
    _musicStyle = YES;
    _hiddenHistory = [NSMutableOrderedSet orderedSet];
    _embedded = YES;
    _groups = @[];
    _pinnedSection = _heldSection = NSNotFound;
    return self;
}

- (void)loadView {
    SGRQueueAttachedTable *table = _musicStyle
        ? [[SGRQueueTableView alloc] initWithFrame:CGRectZero style:UITableViewStyleGrouped]
        : [[SGRQueueAttachedTable alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    table.delegate = self;
    table.dataSource = self;
    __weak typeof(self) weakSelf = self;
    table.visibilityChanged = ^{ [weakSelf tableVisibilityChanged]; };
    self.tableView = table;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    if (!self.embedded) {
        self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemClose
                                                                                             target:self action:@selector(close)];
    }
    // From iOS 26 a sheet short of full height is Liquid Glass the system draws; a fill here would cover it. In the
    // player's column the player's background shows through.
    if (self.embedded) self.tableView.backgroundColor = UIColor.clearColor;
    else if (@available(iOS 26.0, *)) self.tableView.backgroundColor = UIColor.clearColor;
    if (_musicStyle) {
        UITableView *table = self.tableView;
        table.separatorStyle = UITableViewCellSeparatorStyleNone;
        table.sectionHeaderTopPadding = 0;
        table.sectionFooterHeight = CGFLOAT_MIN;
        table.estimatedSectionFooterHeight = 0;
        table.estimatedSectionHeaderHeight = 0;
        table.estimatedRowHeight = 0;
        table.cellLayoutMarginsFollowReadableWidth = NO;
        table.tableHeaderView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 0, CGFLOAT_MIN)];
        table.rowHeight = kMusicCoverSide + 2 * kMusicRowPad;
        [table registerClass:SGRQueueMusicHeader.class forHeaderFooterViewReuseIdentifier:@"heading"];
        [table registerClass:UITableViewHeaderFooterView.class forHeaderFooterViewReuseIdentifier:@"controls"];
        // The Music app's grips on the songs to come: the table stays in editing mode, rows still picked with a tap.
        table.allowsSelectionDuringEditing = YES;
        table.editing = YES;
    }
    _empty = [UILabel new];
    _empty.text = SGL(@"settings.player.queue.empty", @"Nothing is playing next.");
    _empty.font = SGCategoryCappedFont(UIFontTextStyleBody, UIFontWeightRegular, UIContentSizeCategoryAccessibilityMedium);
    _empty.textColor = SGRSecondary();
    _empty.textAlignment = NSTextAlignmentCenter;
    _empty.numberOfLines = 0;
    if (_musicStyle) {
        // With nothing to come, a message as the Music app's queue shows one: in white at 0.45, under the toggles rather than over the middle of the list (placeEmpty).
        _empty.text = SGL(@"settings.player.queue.empty_music", @"No songs are in the queue.");
        _empty.textColor = [UIColor colorWithWhite:1 alpha:kMusicEmptyAlpha];
    }
    _upNext = [[SGRQueueUpNextHeader alloc] initWithReuseIdentifier:nil];
    _covers = [NSCache new];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(coversChanged:) name:SGAlbumCoverChanged object:nil];
    _coming = [NSMutableDictionary dictionary];
    self.tableView.accessibilityIdentifier = @"retrine.queue";
    SPTPlayerState *state = SGPlayerState();
    _reportedKey = reportKey(state);
    _needsSync = YES;
    [self showPlayerState:state key:_reportedKey];
    SGAddPlayerStateObserver(self);
    // Both are posted on the main thread.
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserver:self selector:@selector(showBlend) name:SGAutoMixTransitionDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(showBlend) name:SGAutoMixPlayerOptionsDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(djQueueChanged) name:SGDJQueueDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(refreshBadgeStyle) name:SGRExplicitBadgeDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(suspendQueue) name:UIApplicationWillResignActiveNotification object:nil];
    [center addObserver:self selector:@selector(syncVisibleQueue) name:UIApplicationDidBecomeActiveNotification object:nil];
}

// Only the upcoming section owns the transition from current to next, never History.
- (void)showBlend {
    if (![self queueIsVisible]) {
        [self suspendQueue];
        return;
    }
    if (_reordering) return;
    NSString *text = blendInto(_tracks.firstObject);
    if (_musicStyle) {
        if (_blendText == text || [_blendText isEqualToString:text]) return;
        _blendText = text;
        NSUInteger first = [self firstUpcomingSection];
        SGRQueueMusicHeader *header = first == NSNotFound ? nil : (id)[self.tableView headerViewForSection:(NSInteger)first];
        if ([header isKindOfClass:SGRQueueMusicHeader.class]) {
            [header.blend setText:text];
            [header setNeedsLayout];
        }
        _pinnedSection = NSNotFound;
        [self.tableView beginUpdates];
        [self.tableView endUpdates];
        [self reportScroll];
        return;
    }
    SGRQueueBlendView *blend = _upNext.blend;
    if (blend.label.text == text || [blend.label.text isEqualToString:text]) return;
    [blend setText:text];
    [_upNext setNeedsLayout];
    [self.tableView beginUpdates];
    [self.tableView endUpdates];
}

// The Up Next header's height for the table's width: the heading, and the blend when there is one, measured at the
// margins the header was last given (the table's own until it has been laid out once).
- (CGFloat)upNextHeight {
    UITableView *table = self.tableView;
    SGRQueueBlendView *blend = _upNext.blend;
    _upNext.title.font = SGCategoryCappedFont(UIFontTextStyleHeadline, UIFontWeightSemibold, UIContentSizeCategoryAccessibilityMedium);
    BOOL showsBlend = blend.label.text.length > 0;
    blend.hidden = !showsBlend;
    if (UIEdgeInsetsEqualToEdgeInsets(blend.layoutMargins, UIEdgeInsetsZero)) blend.layoutMargins = table.layoutMargins;
    return [_upNext headingHeight] + (showsBlend ? [blend heightForWidth:table.bounds.size.width] : 0);
}

- (void)close {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (BOOL)queueIsVisible {
    return !_disappeared && queueViewIsVisible(self.viewIfLoaded);
}

- (void)suspendQueue {
    [SGRExtraCovers() changed];
    _needsSync = YES;
    _fetchGeneration++;
    _fetching = NO;
    _snapshot = nil;
    // A move still within its wait stays submitted, so a quick hide and show (a cancelled swipe, Notification Center)
    // cannot take the old queue for Spotify's or send the move twice; the read on the way back waits out the rest
    // (refreshQueue). One past its wait, whose deadline went with the fetch, is let go.
    if (_submittedKey && CACurrentMediaTime() >= _submittedUntil) [self releaseSubmission];
    _completedKey = nil;
    _returnGeneration++;
    _returning = NO;
    _heldShow = nil;
    [self stopCoversExcept:nil];
}

- (void)syncVisibleQueue {
    if (![self queueIsVisible]) return;
    if (_reportedKey && !_fetching && ![_reportedKey isEqual:_completedKey]) _needsSync = YES;
    if (_needsSync) [self takeState:SGPlayerState()];
    [self repaintVisibleArtwork];
}

- (void)updateQueueVisibility {
    if ([self queueIsVisible]) {
        [self syncVisibleQueue];
    } else if (_reordering) {
        [self finishReordering:SGRQueueDragDisappear];
    } else {
        [self suspendQueue];
    }
}

- (void)tableVisibilityChanged {
    if (self.viewIfLoaded.window) _disappeared = NO;
    [self updateQueueVisibility];
    if (self.visibilityChanged) self.visibilityChanged();
}

- (void)resumeQueueOnAppearance {
    _disappeared = NO;
    [self syncVisibleQueue];
    if ([self queueIsVisible]) [self updateHistoryVisibility];
}

- (void)viewIsAppearing:(BOOL)animated {
    [super viewIsAppearing:animated];
    [self resumeQueueOnAppearance];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (_disappeared) [self resumeQueueOnAppearance];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    if (_reordering) _disappeared = YES;
    [self finishReordering:SGRQueueDragDisappear];
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    _disappeared = YES;
    [self suspendQueue];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    _empty.font = SGCategoryCappedFont(UIFontTextStyleBody, UIFontWeightRegular, UIContentSizeCategoryAccessibilityMedium);
}

#pragma mark - the player

// Two reports of one song: by its queue identity, or by its URI where Spotify gave it a new uid (autoplay's songs take
// one as they start).
static BOOL sameSong(SPTPlayerTrack *a, SPTPlayerTrack *b) {
    if (!a || !b) return NO;
    NSString *keyA = historyKey(a), *keyB = historyKey(b);
    if (keyA && [keyA isEqualToString:keyB ?: @""]) return YES;
    NSString *uriA = SGURIString(a.URI);
    return uriA.length && [uriA isEqualToString:SGURIString(b.URI) ?: @""];
}

// The state's History, oldest first (Spotify lists it newest first).
static NSArray *statePast(SPTPlayerState *state) {
    return [state.reverse isKindOfClass:NSArray.class] ? state.reverse.reverseObjectEnumerator.allObjects : @[];
}

// Where `track` last stands in `tracks`: by identity, or by URI when no identity matches.
static NSUInteger lastIndexOf(NSArray<SPTPlayerTrack *> *tracks, SPTPlayerTrack *track) {
    if (!track) return NSNotFound;
    NSString *key = historyKey(track), *uri = SGURIString(track.URI);
    NSUInteger byURI = NSNotFound;
    for (NSUInteger i = tracks.count; i-- > 0;) {
        if (key && [historyKey(tracks[i]) isEqualToString:key]) return i;
        if (byURI == NSNotFound && uri.length && [SGURIString(tracks[i].URI) isEqualToString:uri]) byURI = i;
    }
    return byURI;
}

- (void)djQueueChanged {
    if ([self queueIsVisible] && djOwnsQueue(SGPlayerState())) [self takeState:SGPlayerState()];
}

- (void)showPlayerState:(SPTPlayerState *)state key:(NSArray *)key {
    BOOL keepHistory = _musicStyle && key && [historyKey(_current) isEqualToString:historyKey(state.track)];
    if (!keepHistory) _optimisticMove = NO;
    NSArray *past = keepHistory ? _past : statePast(state);
    BOOL dj = djOwnsQueue(state);
    SGDJPlayableSnapshot *snapshot = dj ? SGDJQueuePlayableSnapshot() : nil;
    NSArray *next = dj ? snapshot.tracks : (_optimisticMove ? _tracks : SGPlayerUpcomingTracks(state, kMaxRows));
    [self showTracks:next past:past current:state.track dj:snapshot];
}

// The songs Spotify recorded after the carry's base: everything it has when there was none (its History began anew),
// nothing when the base has left it (Spotify went back past it, from the lock screen or another device: the carry is
// let go, noteHistory:current:).
- (NSArray<SPTPlayerTrack *> *)carriedOn:(NSArray<SPTPlayerTrack *> *)history {
    if (!_carryBase) return history;
    NSUInteger at = lastIndexOf(history, _carryBase);
    return at == NSNotFound ? @[] : [history subarrayWithRange:NSMakeRange(at + 1, history.count - at - 1)];
}

// History as the Music page keeps it, followed on every report (shown or not) so a song played while the page is away
// still counts: a song playing is no longer hidden as skipped, and the carry follows the song picked (see _carry).
- (void)noteHistory:(NSArray *)past current:(SPTPlayerTrack *)current {
    if (!_musicStyle || !current) return;
    NSString *key = historyKey(current);
    if (key) [_hiddenHistory removeObject:key];
    if (!_carry) return;
    NSArray<SPTPlayerTrack *> *history = queueTracks(past, NSUIntegerMax, YES);
    if (_carryPhase < 2 && sameSong(current, _carryTarget)) {
        _carryPhase = 1;
        _carryBase = history.lastObject;
        return;
    }
    if (_carryPhase == 0) {
        // Not yet the song picked. Anything but the song that was playing means the pick did not take.
        if (!sameSong(current, _carryFrom)) [self dropCarry];
        return;
    }
    _carryPhase = 2;
    // Spotify's History no longer holds the newest song it had while the song picked played: it went back past it
    // (the lock screen, another device), and what it holds now is History again.
    BOOL rewound = _carryBase && lastIndexOf(history, _carryBase) == NSNotFound;
    if (rewound || [self carriedOn:history].count >= kHistoryRows) [self dropCarry];
}

- (void)dropCarry {
    _carry = nil;
    _carryTarget = _carryFrom = _carryBase = nil;
    _carryPhase = 0;
}

// A song picked on this page: History as shown, less `replayed`, with the song playing after it, carried on until
// Spotify has recorded enough of its own (noteHistory:current:).
- (void)carryHistoryTo:(SPTPlayerTrack *)target replaying:(SPTPlayerTrack *)replayed {
    if (!_musicStyle || !target) return;
    NSMutableArray<SPTPlayerTrack *> *carry = [(_history ?: @[]) mutableCopy];
    if (replayed) {
        NSUInteger at = [carry indexOfObjectIdenticalTo:replayed];
        if (at == NSNotFound) at = lastIndexOf(carry, replayed);
        if (at != NSNotFound) [carry removeObjectAtIndex:at];
    }
    [carry addObjectsFromArray:queueTracks(_current ? @[_current] : @[], 1, YES)];
    _carry = carry;
    _carryTarget = target;
    _carryFrom = _current;
    _carryBase = nil;
    _carryPhase = 0;
}

- (void)takeState:(SPTPlayerState *)state {
    BOOL dj = djOwnsQueue(state);
    if (state != SGPlayerState()) return;
    id source = SGPublishedPlayer();
    if (dj != _djOwned || _reportPlayer != source) {
        _reportPlayer = source;
        _djOwned = dj;
        ++_fetchGeneration;
        _fetching = _optimisticMove = NO;
        _reportedKey = _completedKey = nil;
        _snapshot = nil;
        [self releaseSubmission];
    }
    [self noteHistory:_carry ? statePast(state) : nil current:state.track];
    if (![self queueIsVisible]) {
        [self suspendQueue];
        return;
    }
    NSArray *key = reportKey(state);
    BOOL sameReport = [_reportedKey isEqual:key];
    BOOL needsSync = _needsSync;
    _needsSync = NO;
    if (sameReport) {
        if (needsSync) {
            [self showPlayerState:state key:key];
            if (!_fetching && ![_completedKey isEqual:key]) [self refreshQueue];
        } else {
            if (SGAlbumCoverHasStills()) [self reconcileArtwork:state repaint:YES];
            [self updateHistoryVisibility];
        }
        return;
    }
    _reportedKey = key;
    _snapshot = nil;
    _completedKey = nil;
    [self showPlayerState:state key:key];
    if (key && !_fetching) [self refreshQueue];
}

- (void)updateHistoryVisibility {
    if (!_heldShow && _showsHistory != SGFlag(SGRKeyPlayerQueueHistory, YES))
        [self showTracks:_tracks past:_past current:_current dj:_displayedDJ];
}

// Before the list changes: whether it rests, and when `current` is a song that was to come (a pick, a skip, the song
// ending), where the song after it stands on screen. Read from the list as it still is.
- (void)noteStandingAtRest:(BOOL *)atRest anchorKey:(NSString **)anchorKey anchorY:(CGFloat *)anchorY current:(SPTPlayerTrack *)current {
    UITableView *table = self.tableView;
    *atRest = fabs(table.contentOffset.y - [self restOffset]) < 1.5;
    NSString *currentKey = historyKey(current);
    if (!currentKey || [currentKey isEqualToString:historyKey(_current) ?: @""]) return;
    NSUInteger at = NSNotFound, byURI = NSNotFound;
    NSString *uri = SGURIString(current.URI);
    for (NSUInteger i = 0; i < _tracks.count; i++) {
        if ([historyKey(_tracks[i]) isEqualToString:currentKey]) {
            at = i;
            break;
        }
        if (byURI == NSNotFound && uri && [SGURIString(_tracks[i].URI) isEqualToString:uri]) byURI = i;
    }
    // Diagnostic (docs/tweaks.md, Queue): what the list knew when the playing song changed, so a pick that jumps instead
    // of rising can be read from `make log`.
    SGLog(@"redesign queue: playing song changed to %@ (uid %@), found by uid pair at %ld, by URI alone at %ld of %lu to come; offset %.0f, rest %.0f, at rest %d",
          uri, queueValue(current, @"UID"), at == NSNotFound ? -1L : (long)at, byURI == NSNotFound ? -1L : (long)byURI,
          (unsigned long)_tracks.count, table.contentOffset.y, [self restOffset], (int)*atRest);
    // The song that began playing is its row by URI when the queue's uid for it is not the one the row carries.
    if (at == NSNotFound) at = byURI;
    _pickedSnap = nil;
    _skippedSnaps = nil;
    _skippedFrames = nil;
    // The songs before it, skipped: pictures of the rows still on screen, carried off with the rows (carryOffSkippedBy:).
    if (at != NSNotFound && at > 0) {
        NSMutableArray<UIView *> *snaps = [NSMutableArray array];
        NSMutableArray<NSValue *> *frames = [NSMutableArray array];
        for (NSUInteger i = 0; i < at; i++) {
            NSString *skippedKey = historyKey(_tracks[i]);
            NSIndexPath *path = skippedKey ? [self pathOfKey:skippedKey] : nil;
            if (!path || path.section >= table.numberOfSections || path.row >= [table numberOfRowsInSection:path.section]) continue;
            UITableViewCell *cell = [table cellForRowAtIndexPath:path];
            if (!cell || cell.hidden || cell.alpha <= 0.01) continue;
            CGRect frame = cell.frame;
            frame.origin.y -= table.contentOffset.y;
            if (CGRectGetMaxY(frame) <= _cut || CGRectGetMinY(frame) >= table.bounds.size.height) continue;
            UIView *snap = [cell snapshotViewAfterScreenUpdates:NO];
            if (!snap) continue;
            [snaps addObject:snap];
            [frames addObject:[NSValue valueWithCGRect:frame]];
        }
        if (snaps.count) {
            _skippedSnaps = snaps;
            _skippedFrames = frames;
        }
    }
    NSString *pickedKey = at == NSNotFound ? nil : historyKey(_tracks[at]);
    NSIndexPath *picked = pickedKey ? [self pathOfKey:pickedKey] : nil;
    UITableViewCell *pickedCell = picked && picked.section < table.numberOfSections && picked.row < [table numberOfRowsInSection:picked.section]
        ? [table cellForRowAtIndexPath:picked] : nil;
    if (pickedCell && !pickedCell.hidden && pickedCell.alpha > 0.01) {
        CGRect frame = pickedCell.frame;
        frame.origin.y -= table.contentOffset.y;
        if (CGRectGetMaxY(frame) > 0 && CGRectGetMinY(frame) < table.bounds.size.height) {
            _pickedSnap = [pickedCell snapshotViewAfterScreenUpdates:NO];
            _pickedFrame = frame;
        }
    }
    if (at == NSNotFound || at + 1 >= _tracks.count) return;
    NSString *key = historyKey(_tracks[at + 1]);
    NSIndexPath *path = key ? [self pathOfKey:key] : nil;
    if (!path || path.section >= table.numberOfSections || path.row >= [table numberOfRowsInSection:path.section]) return;
    CGRect row = [table rectForRowAtIndexPath:path];
    CGFloat y = CGRectGetMinY(row) - table.contentOffset.y;
    BOOL shown = y > -row.size.height && y < table.bounds.size.height;
    SGLog(@"redesign queue: anchor row is %@ at %.0f", shown ? @"on screen" : @"off screen", y);
    if (shown) {
        *anchorKey = key;
        *anchorY = y;
    }
}

// The row of a song to come, by historyKey.
- (NSIndexPath *)pathOfKey:(NSString *)key {
    for (NSUInteger s = 0; s < _groups.count; s++) {
        if (!_groups[s].upcoming) continue;
        NSArray<SPTPlayerTrack *> *tracks = _groups[s].tracks;
        for (NSUInteger r = 0; r < tracks.count; r++) {
            if ([historyKey(tracks[r]) isEqualToString:key]) return [NSIndexPath indexPathForRow:(NSInteger)r inSection:(NSInteger)s];
        }
    }
    return nil;
}

- (void)showTracks:(NSArray *)next past:(NSArray *)past current:(SPTPlayerTrack *)current dj:(SGDJPlayableSnapshot *)snapshot {
    if (_reordering || _returning) {
        _heldShow = @[next ?: NSNull.null, past ?: NSNull.null, current ?: NSNull.null, snapshot ?: NSNull.null];
        return;
    }
    BOOL atRest = NO;
    CGFloat oldRest = 0, oldOffset = 0;
    BOOL preserveOffset = NO;
    NSString *anchorKey = nil;
    CGFloat anchorY = 0;
    if (_musicStyle && self.isViewLoaded && self.tableView.window) {
        [self noteStandingAtRest:&atRest anchorKey:&anchorKey anchorY:&anchorY current:current];
        preserveOffset = !atRest && [_placedFor isEqualToString:[self placementKey:current]];
        if (preserveOffset) {
            oldRest = [self restOffset];
            oldOffset = self.tableView.contentOffset.y;
        }
    }
    _displayedDJ = snapshot;
    _tracks = snapshot ? snapshot.tracks : queueTracks(next, kMaxRows, NO);
    _past = past;
    NSArray *history = queueTracks(past, NSUIntegerMax, YES);
    // Carried on from a pick (see _carry): what the page showed, then what Spotify has recorded since the song picked
    // played (nothing before), each song once, at its latest place, never the song playing.
    BOOL carried = _musicStyle && _carry;
    if (carried) history = _carryPhase < 2 ? @[] : [self carriedOn:history];
    _history = history.count > kHistoryRows ? [history subarrayWithRange:NSMakeRange(history.count - kHistoryRows, kHistoryRows)] : history;
    if (_musicStyle && _hiddenHistory.count) {
        _history = [_history filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(SPTPlayerTrack *track, NSDictionary *bindings) {
            return ![self->_hiddenHistory containsObject:historyKey(track)];
        }]];
    }
    if (carried) {
        NSMutableArray<SPTPlayerTrack *> *kept = [NSMutableArray array];
        NSMutableSet<NSString *> *seen = [NSMutableSet set];
        NSArray<SPTPlayerTrack *> *all = [_carry arrayByAddingObjectsFromArray:_history];
        for (SPTPlayerTrack *track in all.reverseObjectEnumerator) {
            NSString *key = historyKey(track);
            if ((key && [seen containsObject:key]) || sameSong(track, current)) continue;
            if (key) [seen addObject:key];
            [kept insertObject:track atIndex:0];
            if (kept.count == kHistoryRows) break;
        }
        _history = kept;
    }
    _current = current;
    _showsHistory = SGFlag(SGRKeyPlayerQueueHistory, YES);
    NSArray *signature = [self signature];
    // Rebuilt every time, so the rows hold the very objects Spotify reported last (a move hands them back).
    _groups = _musicStyle ? [self musicGroups] : [self sheetGroups];
    [self reconcileArtwork:SGPlayerState() repaint:[_signature isEqual:signature]];
    if (![_signature isEqual:signature]) {
        _signature = signature;
        if (_musicStyle) [self placeEmpty];
        else self.tableView.backgroundView = _tracks.count || (_showsHistory && _history.count) || current ? nil : _empty;
        _pinnedSection = NSNotFound;
        if (_musicStyle) {
            // The list was at rest and its content changed: History's length does, so the rest moves, and the list goes
            // to the new one. The state's report and the queue's that follows it differ in History, which left the list
            // off rest, the toggles held at the top and the thumbnail carried away.
            if (atRest) _placedFor = nil;
            if (anchorKey) {
                _anchorKey = anchorKey;
                _anchorY = anchorY;
            }
        }
        if (_musicStyle) _slideRemaining = [self slideOnScreen];
        [self.tableView reloadData];
        [self placeAtUpcomingForcingLayout:YES];
        // Taken by a slide placing started, or left unused where placing stopped early (not at rest, a finger on the
        // list, gliding back): never left for a later placing to slide by.
        _slideRemaining = 0;
        if (preserveOffset) [self restoreOffsetY:oldOffset + [self restOffset] - oldRest];
    }
    [self showBlend];
}

static char kCellBadgeKey;

- (void)refreshBadgeStyle {
    if (_reordering) {
        _badgeRefreshPending = YES;
        return;
    }
    _badgeRefreshPending = NO;
    UITableView *table = self.tableView;
    for (NSIndexPath *path in table.indexPathsForVisibleRows) {
        UITableViewCell *cell = [table cellForRowAtIndexPath:path];
        UIListContentConfiguration *content = (id)cell.contentConfiguration;
        if (![content isKindOfClass:UIListContentConfiguration.class]) continue;
        SPTPlayerTrack *track = [self trackAt:path];
        SGRExplicitBadgeStyle shown = shownBadge(track);
        if ([objc_getAssociatedObject(cell, &kCellBadgeKey) isEqual:@(shown)]) continue;
        [self setTitleIn:content cell:cell track:track shown:shown];
        cell.contentConfiguration = content;
    }
}

- (void)setTitleIn:(UIListContentConfiguration *)content cell:(UITableViewCell *)cell track:(SPTPlayerTrack *)track shown:(SGRExplicitBadgeStyle)shown {
    NSAttributedString *marked = markedTitle(track, content.textProperties.font, shown);
    if (marked) content.attributedText = marked;
    else content.text = track.trackTitle;
    objc_setAssociatedObject(cell, &kCellBadgeKey, @(shown), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

- (NSArray *)signature {
    return @[@(SGRExplicitBadgeStyleNow()), @(_showsHistory), _showsHistory ? signatureOf(_history) : @[], signatureOf(_current ? @[_current] : @[]),
             signatureOf(_tracks), _musicStyle ? [self sourcesOf:_tracks] : @[], @(_musicStyle && (_optimisticMove || queueEditable(_snapshot, _reportPlayer)))];
}

// The sheet's three sections: History, Now Playing and Up Next, the last under its own heading.
- (NSArray<SGRQueueGroup *> *)sheetGroups {
    SGRQueueGroup *history = groupOf(_history.count ? SGL(@"settings.player.queue.history", @"History") : nil, nil, _history, NO);
    SGRQueueGroup *now = groupOf(_current ? SGL(@"settings.player.queue.now", @"Now Playing") : nil, nil, _current ? @[_current] : @[], NO);
    now.nowPlaying = YES;
    SGRQueueGroup *next = groupOf(nil, nil, _tracks, YES);
    next.upNext = YES;
    return _showsHistory ? @[history, now, next] : @[now, next];
}

- (NSArray<NSNumber *> *)sourcesOf:(NSArray<SPTPlayerTrack *> *)tracks {
    NSMutableArray<NSNumber *> *sources = [NSMutableArray arrayWithCapacity:tracks.count];
    for (SPTPlayerTrack *track in tracks) [sources addObject:@(sourceOf(track))];
    return sources;
}

// The line under Continue Playing, where the Music app names what playing started from ("From " and the container's
// name, under its heading): an album's title, read off its songs (album_title, the key
// SGLastTrack.m reads) while the context playing is that album. Nil for any other context, a playlist included: its
// name is in nothing Retrine reads from Spotify.
static NSString *playingFrom(NSArray<SPTPlayerTrack *> *run) {
    NSString *context = SGURIString(SGPlayerState().contextURI);
    if (![context hasPrefix:@"spotify:album:"]) return nil;
    for (SPTPlayerTrack *track in run) {
        id album = [track.metadata isKindOfClass:NSDictionary.class] ? track.metadata[@"album_title"] : nil;
        id albumURI = [track.metadata isKindOfClass:NSDictionary.class] ? track.metadata[@"album_uri"] : nil;
        // A song of another album (a run Spotify could mark as the context's) names nothing.
        if ([albumURI isKindOfClass:NSString.class] && ![albumURI isEqualToString:context]) continue;
        if ([album isKindOfClass:NSString.class] && [album length])
            return [NSString stringWithFormat:SGL(@"settings.player.queue.from", @"From %@"), album];
    }
    return nil;
}

// The Music app's: History, then the songs to come in runs by where they come from, each under its heading. The song
// playing has none, being the player's own title over the list.
- (NSArray<SGRQueueGroup *> *)musicGroups {
    NSMutableArray<SGRQueueGroup *> *groups = [NSMutableArray array];
    if (_showsHistory && _history.count) {
        SGRQueueGroup *history = groupOf(SGL(@"settings.player.queue.history", @"History"), nil, _history, NO);
        history.history = YES;
        [groups addObject:history];
    }
    SGRQueueGroup *controls = groupOf(nil, nil, @[], NO);
    controls.controls = YES;
    [groups addObject:controls];
    BOOL context = NO;
    NSMutableArray<SPTPlayerTrack *> *run = nil;
    SGRQueueSource runSource = SGRQueueSourceContext;
    for (SPTPlayerTrack *track in [_tracks arrayByAddingObject:(id)NSNull.null]) {
        BOOL end = track == (id)NSNull.null;
        SGRQueueSource source = end ? runSource : sourceOf(track);
        if (run.count && (end || source != runSource)) {
            NSString *title, *subtitle = nil;
            if (runSource == SGRQueueSourceQueued) {
                title = SGL(@"settings.player.queue.playing_next", @"Playing Next");
            } else if (runSource == SGRQueueSourceAutoplay) {
                title = context ? SGL(@"settings.player.queue.autoplay", @"Autoplay") : SGL(@"settings.player.queue.continue", @"Continue Playing");
                subtitle = SGL(@"settings.player.queue.autoplaying", @"Autoplaying similar music");
            } else {
                title = SGL(@"settings.player.queue.continue", @"Continue Playing");
                subtitle = playingFrom(run);
                context = YES;
            }
            [groups addObject:groupOf(title, subtitle, run, YES)];
            run = nil;
        }
        if (end) break;
        if (!run) run = [NSMutableArray array];
        runSource = source;
        [run addObject:track];
    }
    return groups;
}

- (NSUInteger)firstUpcomingSection {
    for (NSUInteger i = 0; i < _groups.count; i++) {
        if (_groups[i].upcoming && _groups[i].tracks.count) return i;
    }
    return NSNotFound;
}

- (NSUInteger)controlsSection {
    for (NSUInteger i = 0; i < _groups.count; i++) if (_groups[i].controls) return i;
    return NSNotFound;
}

// Where the list rests: the player's thumbnail and title over the toggles at its top, History above, out of sight.
- (CGFloat)restOffset {
    UITableView *table = self.tableView;
    NSUInteger controls = [self controlsSection];
    if (controls == NSNotFound) return -table.adjustedContentInset.top;
    return CGRectGetMinY([table rectForSection:(NSInteger)controls]) - table.adjustedContentInset.top;
}

- (NSString *)placementKey:(SPTPlayerTrack *)track {
    return [NSString stringWithFormat:@"%@\t%.1f", SGURIString(track.URI) ?: @"", self.headHeight];
}

// The Music app's list opens at rest, and goes back to it for each new song while nobody is scrolling it. The rows
// under the toggles always reach the bottom of the list, so the rest can be scrolled to however few songs are left.
- (void)placeAtUpcomingForcingLayout:(BOOL)forceLayout {
    if (!_musicStyle || !self.isViewLoaded || _reordering) return;
    UITableView *table = self.tableView;
    if (table.bounds.size.height < 1) return;
    // Gliding back to rest already (returnToRest): a layout pass meanwhile does not jump it there.
    if (_returning) {
        [self reportScroll];
        return;
    }
    if (forceLayout) [table layoutIfNeeded];
    NSUInteger controls = [self controlsSection];
    CGFloat below = controls == NSNotFound ? 0 : table.contentSize.height - CGRectGetMinY([table rectForSection:(NSInteger)controls]);
    CGFloat room = MAX(0, table.bounds.size.height - table.adjustedContentInset.top - below);
    if (fabs(table.contentInset.bottom - room) > 0.5) {
        UIEdgeInsets inset = table.contentInset;
        inset.bottom = room;
        table.contentInset = inset;
    }
    NSString *track = [self placementKey:_current];
    if ([_placedFor isEqualToString:track] || table.tracking || table.dragging || table.decelerating) {
        if (_anchorKey) {
            SGLog(@"redesign queue: not placed (%@), the anchor is dropped; offset %.0f, rest %.0f",
                  [_placedFor isEqualToString:track] ? @"already placed for this song" : @"a finger is on the list", table.contentOffset.y, [self restOffset]);
        }
        _anchorKey = nil;
        _pickedSnap = nil;
        _skippedSnaps = nil;
        _skippedFrames = nil;
        [self reportScroll];
        return;
    }
    _placedFor = track;
    CGFloat rest = [self restOffset];
    SGLog(@"redesign queue: placing for %@ head %.0f; anchor %@; offset %.0f, rest %.0f", SGURIString(_current.URI), self.headHeight,
          _anchorKey ? @"set" : @"none", table.contentOffset.y, rest);
    // A new song is playing: how far the song after it stood below where it stands at rest. The list itself goes to rest
    // at once, so nothing that follows its offset (the thumbnail, the title, the toggles) moves; the rows slide instead.
    CGFloat slide = 0;
    if (_anchorKey) {
        NSIndexPath *path = [self pathOfKey:_anchorKey];
        if (path) slide = _anchorY - (CGRectGetMinY([table rectForRowAtIndexPath:path]) - rest);
        _anchorKey = nil;
    }
    table.contentOffset = CGPointMake(0, rest);
    [self reportScroll];
    [self slideRowsBy:slide forcingLayout:forceLayout];
    [self carryOffSkippedBy:slide];
    [self risePicked];
}

// The songs skipped by a pick, gone from the list once the song picked plays: their rows' pictures move up with the
// rows after them (by `slide`, the rows' own slide) and fade, cut off where the songs to come begin, as rows scrolled
// under it would be. Without it they vanished at once and the rows after them came up through an empty space.
// Not under Reduce Motion.
- (void)carryOffSkippedBy:(CGFloat)slide {
    NSArray<UIView *> *snaps = _skippedSnaps;
    NSArray<NSValue *> *frames = _skippedFrames;
    _skippedSnaps = nil;
    _skippedFrames = nil;
    UITableView *table = self.tableView;
    if (!snaps.count || snaps.count != frames.count || !table.window || SGRReduceMotion()) return;
    CGFloat offset = table.contentOffset.y, top = CGFLOAT_MAX;
    for (NSValue *frame in frames) top = MIN(top, CGRectGetMinY(frame.CGRectValue));
    top = MAX(top, _cut);
    UIView *clip = [[UIView alloc] initWithFrame:CGRectMake(0, offset + top, table.bounds.size.width, MAX(0, table.bounds.size.height - top))];
    clip.clipsToBounds = YES;
    clip.userInteractionEnabled = NO;
    // With the song picked rising (risePicked): over the rows, under what is held at the top.
    clip.layer.zPosition = 50;
    [table addSubview:clip];
    for (NSUInteger i = 0; i < snaps.count; i++) {
        UIView *snap = snaps[i];
        snap.userInteractionEnabled = NO;
        snap.frame = CGRectOffset(frames[i].CGRectValue, 0, -top);
        [clip addSubview:snap];
    }
    CGFloat rise = slide > 0.5 && slide <= table.bounds.size.height ? slide : 0;
    SGRAnimate(SGRMotionLayout, ^{
        for (UIView *snap in snaps) {
            snap.transform = CGAffineTransformMakeTranslation(0, -rise);
            snap.alpha = 0;
        }
    }, ^(BOOL finished) {
        [clip removeFromSuperview];
    });
}

// The new song's row, gone from the list once it plays, carried on from where it stood up into the room at the top where
// the player's thumbnail and title stand, fading as it goes and passing under the toggles, while the rows after it
// slide up into its place (slideRowsBy:): the song picked is seen going up to the top, not only its title changing
// over the list. Only for a row that was on screen; not under Reduce Motion.
- (void)risePicked {
    UIView *snap = _pickedSnap;
    CGRect frame = _pickedFrame;
    _pickedSnap = nil;
    UITableView *table = self.tableView;
    if (!snap || !table.window || SGRReduceMotion()) return;
    CGFloat offset = table.contentOffset.y;
    snap.userInteractionEnabled = NO;
    snap.frame = CGRectOffset(frame, 0, offset);
    // Under what is held at the top (kPinZ, 100), over the rows.
    snap.layer.zPosition = 50;
    [table addSubview:snap];
    CGFloat top = offset + MAX(0, (self.headHeight - frame.size.height) / 2);
    SGRAnimate(SGRMotionLayout, ^{
        snap.frame = (CGRect){CGPointMake(frame.origin.x, top), frame.size};
        snap.alpha = 0;
    }, ^(BOOL finished) {
        [snap removeFromSuperview];
    });
}

// The slide's length, SGRMotionLayout's (Kit/SGRTokens.m).
static const CFTimeInterval kSlideDuration = 0.45;

// The rows and headings shown, drawn `delta` lower than they are and moved up to where they are: a new song's following
// ones rising to the top of the list. Only transforms, so the list's offset stays at rest. The player's state and its
// queue report one after the other and each reloads the rows: one that comes while the slide is on its way, with nothing
// new to slide, takes the rest of the distance up from where the rows it replaces stood on screen (_slideRemaining, read
// before the reload; the spring is far ahead of a straight line, which drew the rows back down and slid them up twice).
// Not under Reduce Motion.
- (void)slideRowsBy:(CGFloat)delta forcingLayout:(BOOL)forceLayout {
    UITableView *table = self.tableView;
    CFTimeInterval now = CACurrentMediaTime();
    CGFloat remaining = _slideRemaining;
    _slideRemaining = 0;
    if (delta < 0.5 && remaining > 0.5) delta = remaining;
    _slideDelta = 0;
    if (delta < 0.5 || delta > table.bounds.size.height || !table.window || SGRReduceMotion()) return;
    _slideDelta = delta;
    _slideStart = now;
    if (forceLayout) [table layoutIfNeeded];
    NSMutableArray<UIView *> *moving = [NSMutableArray arrayWithArray:table.visibleCells];
    // A heading standing at the top under the toggles stays where it is, as the Music app pins it there (its layout's
    // boundary items, setPinToVisibleBounds:): it slid up from below with the rows, so Continue Playing seemed to come
    // with the songs rather than hold its place. Headings further down the list move with their rows.
    NSUInteger controls = [self controlsSection];
    CGFloat fixedBottom = self.headHeight + kMusicControlsHeight + kMusicControlsBelow + 0.5;
    for (NSInteger s = 0; s < table.numberOfSections; s++) {
        UIView *head = [table headerViewForSection:s];
        if (!head || (NSUInteger)s == controls) continue;
        if (_musicStyle && CGRectGetMinY([table rectForHeaderInSection:s]) - table.contentOffset.y <= fixedBottom) continue;
        [moving addObject:head];
    }
    CGAffineTransform from = CGAffineTransformMakeTranslation(0, delta);
    for (UIView *view in moving) view.transform = from;
    SGRAnimate(SGRMotionLayout, ^{
        for (UIView *view in moving) view.transform = CGAffineTransformIdentity;
    }, nil);
}

// How far below their places the rows of a slide on its way stand on screen now (their presentation), 0 with none.
- (CGFloat)slideOnScreen {
    if (_slideDelta <= 0 || CACurrentMediaTime() - _slideStart > kSlideDuration) return 0;
    CGFloat most = 0;
    for (UITableViewCell *cell in self.tableView.visibleCells) {
        CALayer *shown = cell.layer.presentationLayer;
        if (shown) most = MAX(most, (CGFloat)shown.transform.m42);
    }
    return most;
}

- (void)goToRest {
    if (self.isViewLoaded) [self updateHistoryVisibility];
    SGLog(@"redesign queue: the page asks the list back to rest (the room over the toggles is %.0f); offset %.0f, rest %.0f",
          self.headHeight, self.isViewLoaded ? self.tableView.contentOffset.y : 0, self.isViewLoaded ? [self restOffset] : 0);
    _placedFor = nil;
    [self placeAtUpcomingForcingLayout:YES];
}

- (void)reportScroll {
    if (!_musicStyle || !self.isViewLoaded) return;
    [self placePins];
    // To the pixel: the thumbnail and the title ride on it with the rows, which the list moves by the pixel. Whole points
    // stepped them against the rows (three pixels at a time on a 3x screen), which read as a lower frame rate.
    CGFloat pixels = self.tableView.traitCollection.displayScale ?: UIScreen.mainScreen.scale;
    if (self.scrolled) self.scrolled(round((self.tableView.contentOffset.y - [self restOffset]) * pixels) / pixels);
}

// The rows' fade into what is held at the top: they are gone this far over its bottom edge.
static const CGFloat kPinFade = 8;

static void clearCut(UIView *view) {
    if ([view.layer.mask isKindOfClass:SGRQueueCutMask.class]) view.layer.mask = nil;
}

// Hides the part of `view` (a row or a heading of the list) over `cut`, in the list's visible frame, fading over
// kPinFade; the whole view again for a cut of 0.
static void cutUnder(UIView *view, UITableView *table, CGFloat cut) {
    CGFloat top = CGRectGetMinY([table convertRect:view.bounds fromView:view]) - table.contentOffset.y;
    CGFloat hidden = cut - top;
    if (cut <= 0 || hidden <= -kPinFade) {
        clearCut(view);
        return;
    }
    CGFloat height = MAX(1, view.bounds.size.height);
    if (view.layer.mask && ![view.layer.mask isKindOfClass:SGRQueueCutMask.class]) return;
    SGRQueueCutMask *mask = (SGRQueueCutMask *)view.layer.mask;
    if (!mask) {
        mask = [SGRQueueCutMask layer];
        mask.colors = @[(id)UIColor.clearColor.CGColor, (id)UIColor.blackColor.CGColor];
        view.layer.mask = mask;
    }
    CGRect bounds = view.bounds;
    if (!CGRectEqualToRect(mask.frame, bounds)) mask.frame = bounds;
    CGFloat start = MAX(0, MIN(1, (hidden - kPinFade) / height));
    CGFloat end = MAX(0, MIN(1, hidden / height));
    if (!mask.hasCut || mask.cutStart != start || mask.cutEnd != end) {
        mask.cutStart = start;
        mask.cutEnd = end;
        mask.hasCut = YES;
        mask.locations = @[@(start), @(end)];
    }
}

// What is held at the top stands over the rows whatever order the list adds them in.
static const CGFloat kPinZ = 100;

// The toggles and the heading held at the top, as the Music app's layout pins them (see `controls`): placed after every
// move of the list, the rows under them hidden as they pass.
- (void)placePins {
    UITableView *table = self.tableView;
    UIView *controls = self.controls;
    NSUInteger section = [self controlsSection];
    if (!controls || section == NSNotFound || (NSInteger)section >= table.numberOfSections) {
        controls.hidden = YES;
        _pinnedHeading.hidden = YES;
        return;
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    CGFloat offset = table.contentOffset.y, width = table.bounds.size.width;
    // Where the toggles stand in the list, under the room the thumbnail and title stand in; once the list has carried
    // them to its top, held there.
    CGFloat natural = CGRectGetMinY([table rectForSection:(NSInteger)section]) + self.headHeight - offset;
    BOOL pinned = natural < 0;
    if (controls.superview != table) {
        [table addSubview:controls];
        controls.layer.zPosition = kPinZ;
    }
    controls.hidden = NO;
    controls.frame = CGRectMake(SGRPlayerSideMargin, offset + MAX(0, natural), MAX(0, width - 2 * SGRPlayerSideMargin), kMusicControlsHeight);
    CGFloat cut = 0, bottom = kMusicControlsHeight + kMusicControlsBelow;
    NSInteger held = NSNotFound;
    CGFloat heldY = 0, heldHeight = 0;
    if (pinned) {
        cut = bottom;
        // The heading held is the last one to have reached the toggles while its section still reaches under them; the
        // next one coming up pushes it out as its section ends.
        for (NSInteger s = (NSInteger)section + 1; s < table.numberOfSections; s++) {
            if (![self groupAt:s].tracks.count) continue;
            CGRect head = [table rectForHeaderInSection:s];
            if (CGRectGetMinY(head) - offset > bottom + 0.5) break;
            CGFloat end = CGRectGetMaxY([table rectForSection:s]) - offset;
            if (end <= bottom + 0.5) continue;
            held = s;
            heldHeight = head.size.height;
            heldY = MIN(bottom, end - heldHeight);
        }
        if (held != NSNotFound) cut = MAX(bottom, heldY + heldHeight);
    } else {
        // History pulled down: its heading (History and Clear) is held at the list's top while its songs pass under
        // it, as the Music app pins its headings, and leaves with History's end.
        for (NSInteger s = 0; s < (NSInteger)section; s++) {
            SGRQueueGroup *group = [self groupAt:s];
            if (!group.history || !group.tracks.count) continue;
            CGRect head = [table rectForHeaderInSection:s];
            if (CGRectGetMinY(head) - offset >= 0) break;
            CGFloat end = CGRectGetMaxY([table rectForSection:s]) - offset;
            if (end <= 0.5) continue;
            held = s;
            heldHeight = head.size.height;
            heldY = MIN(0, end - heldHeight);
            cut = MAX(0, heldY + heldHeight);
        }
    }
    // The held heading, set again only when it stands for another section or the list changed under it.
    if (held != NSNotFound) {
        BOOL headingNeedsLayout = NO;
        if (!_pinnedHeading) {
            _pinnedHeading = [[SGRQueueMusicHeader alloc] initWithReuseIdentifier:nil];
            _pinnedHeading.layer.zPosition = kPinZ;
            headingNeedsLayout = YES;
        }
        if (_pinnedSection != held) {
            _pinnedSection = held;
            [self configureHeading:_pinnedHeading section:held];
            headingNeedsLayout = YES;
        }
        if (_pinnedHeading.superview != table) {
            [table addSubview:_pinnedHeading];
            headingNeedsLayout = YES;
        }
        if (_pinnedHeading.hidden) {
            _pinnedHeading.hidden = NO;
            headingNeedsLayout = YES;
        }
        CGRect frame = CGRectMake(0, offset + heldY, width, heldHeight);
        BOOL sizeChanged = !CGSizeEqualToSize(_pinnedHeading.bounds.size, frame.size);
        if (!CGRectEqualToRect(_pinnedHeading.frame, frame)) _pinnedHeading.frame = frame;
        if (headingNeedsLayout || sizeChanged || [_pinnedHeading.layer needsLayout]) [_pinnedHeading layoutIfNeeded];
    } else {
        _pinnedHeading.hidden = YES;
    }
    _heldSection = held;
    _cut = cut;
    // The rows and headings in the list: hidden under what is held, the held section's own heading entirely while the
    // held one stands in for it.
    for (UITableViewCell *cell in table.visibleCells) {
        if (cell != _lifted) cutUnder(cell, table, cut);
    }
    for (NSInteger s = 0; s < table.numberOfSections; s++) {
        UIView *head = [table headerViewForSection:s];
        if (head) [self showHeading:head section:s];
    }
    // zPosition draws them over the rows, but a touch goes by the order of the list's subviews, where it adds rows as
    // they come: brought to the front so a tap on a toggle never reaches the row under it.
    // Both must be over every row: with the toggles last and the held heading behind rows the list added since, a tap on
    // History's Clear went to the row under it (Clear did nothing, or played that song).
    NSArray<UIView *> *subviews = table.subviews;
    BOOL heldShown = _pinnedHeading.superview == table && !_pinnedHeading.hidden;
    NSUInteger count = subviews.count;
    BOOL ordered = heldShown ? count >= 2 && subviews[count - 1] == _pinnedHeading && subviews[count - 2] == controls
                             : subviews.lastObject == controls;
    if (!ordered && !_reordering) {
        [table bringSubviewToFront:controls];
        if (heldShown) [table bringSubviewToFront:_pinnedHeading];
    }
    [CATransaction commit];
}

- (void)showHeading:(UIView *)head section:(NSInteger)section {
    CGFloat alpha = section == _heldSection ? 0 : 1;
    if (head.alpha != alpha) head.alpha = alpha;
    cutUnder(head, self.tableView, _cut);
}

- (void)tableView:(UITableView *)table willDisplayHeaderView:(UIView *)view forSection:(NSInteger)section {
    if (_musicStyle) [self showHeading:view section:section];
}

// The list's offsets as the Music app's are, from the top of its content: History above, the rest R where the songs to
// come begin, and History opened as far as one screen of it (R less the list's height, or the
// very top when History is shorter).
- (CGFloat)leastOffset {
    return -self.tableView.adjustedContentInset.top;
}

- (void)restoreOffsetY:(CGFloat)y {
    UITableView *table = self.tableView;
    CGFloat maxY = table.contentSize.height + table.adjustedContentInset.bottom - table.bounds.size.height;
    y = MAX([self leastOffset], MIN(maxY, y));
    if (table.contentOffset.y != y) table.contentOffset = CGPointMake(table.contentOffset.x, y);
}

- (CGFloat)historyOpenOffset {
    CGFloat least = [self leastOffset], rest = [self restOffset];
    return least + MAX(0, (rest - least) - self.tableView.bounds.size.height);
}

// The Music app ticks once a pull has gone kSnapDistance from where it would settle back to.
static const CGFloat kSnapDistance = 200;

// A glide back to rest (returnToRest) has ended, or a finger took the list over: what Spotify reported meanwhile is shown.
- (void)endReturning {
    if (!_returning) return;
    _returning = NO;
    [self applyHeldTracks];
}

- (void)applyHeldTracks {
    NSArray *held = _heldShow;
    _heldShow = nil;
    if (!held) return;
    id (^value)(id) = ^id(id object) { return object == NSNull.null ? nil : object; };
    [self showTracks:value(held[0]) past:value(held[1]) current:value(held[2]) dj:value(held[3])];
}

- (void)scrollViewDidEndScrollingAnimation:(UIScrollView *)scrollView {
    [self endReturning];
}

// History's song picked: the list glides down to rest, carrying the thumbnail, the title and the toggles back into view
// (reportScroll follows every step of the move). At once under Reduce Motion.
- (void)returnToRest {
    UITableView *table = self.tableView;
    CGFloat rest = [self restOffset];
    if (fabs(table.contentOffset.y - rest) < 0.5) return;
    if (!table.window || SGRReduceMotion()) {
        table.contentOffset = CGPointMake(0, rest);
        [self reportScroll];
        return;
    }
    _returning = YES;
    [table setContentOffset:CGPointMake(0, rest) animated:YES];
    // Should UIKit not report the move's end, the reports held are not held for good.
    NSUInteger generation = ++_returnGeneration;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        typeof(self) self = weakSelf;
        if (self && self->_returnGeneration == generation) [self endReturning];
    });
}

- (void)scrollViewWillBeginDragging:(UIScrollView *)scrollView {
    if (!_musicStyle) return;
    [self endReturning];
    _dragStart = scrollView.contentOffset.y;
    if (!_feedback) _feedback = [UIImpactFeedbackGenerator new];
    [_feedback prepare];
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    [self reportScroll];
    if (!_musicStyle || !scrollView.tracking) return;
    CGFloat rest = [self restOffset], y = scrollView.contentOffset.y;
    CGFloat pull = _dragStart >= rest ? rest - y : y - [self historyOpenOffset];
    if (pull < kSnapDistance) _hapticArmed = YES;
    else if (_hapticArmed) {
        [_feedback impactOccurred];
        _hapticArmed = NO;
    }
}

// Where a drag lets go, as the Music app decides it: from rest, a flick
// toward History opens it while the list is above rest; from History, a flick back that would reach rest closes it.
// Without a flick, a pull of kSnapDistance switches, a shorter one goes back. A stop inside the room the playing song's
// thumbnail and title stand in goes on past it, and any target moved settles fast.
- (void)scrollViewWillEndDragging:(UIScrollView *)scrollView withVelocity:(CGPoint)velocity targetContentOffset:(inout CGPoint *)target {
    if (!_musicStyle || !target) return;
    CGFloat rest = [self restOffset], open = [self historyOpenOffset], y = scrollView.contentOffset.y;
    CGFloat height = scrollView.bounds.size.height, start = _dragStart, v = velocity.y;
    CGFloat proposed = target->y, t = proposed;
    BOOL fromRest = start >= rest - 0.5, flicked = fabs(v) > 0.01;
    if (fromRest && flicked && v < 0) {
        if (y <= rest) t = open;
    } else if (!fromRest && flicked && v > 0) {
        if (t + height >= rest) t = rest;
    } else if (y < rest - 0.5 && open < y - 0.5) {
        if (fromRest) t = rest - t >= kSnapDistance ? open : rest;
        else t = y - open >= kSnapDistance ? rest : open;
    }
    CGFloat head = self.headHeight;
    if (head > 0 && t > rest + 0.5 && t < rest + head - 0.5) t = rest + head;
    target->y = t;
    scrollView.decelerationRate = fabs(t - proposed) > 0.5 ? UIScrollViewDecelerationRateFast : UIScrollViewDecelerationRateNormal;
}

- (void)setHeadHeight:(CGFloat)headHeight {
    if (fabs(headHeight - _headHeight) < 0.5) return;
    _headHeight = headHeight;
    if (!self.isViewLoaded || _reordering) return;
    [self.tableView reloadData];
    [self placeAtUpcomingForcingLayout:YES];
}

// The Music app's page with no song to come: the message under the toggles, as the list's footer, so it rides with the
// list and leaves History above it alone. Nothing while a song is to come, or while nothing plays at all.
- (void)placeEmpty {
    UITableView *table = self.tableView;
    BOOL shows = !_tracks.count && _current;
    if (table.backgroundView) table.backgroundView = nil;
    if (!shows) {
        if (table.tableFooterView) table.tableFooterView = nil;
        return;
    }
    UIView *footer = table.tableFooterView;
    if (_empty.superview != footer || !footer) {
        footer = [UIView new];
        footer.backgroundColor = UIColor.clearColor;
        [footer addSubview:_empty];
    }
    UIEdgeInsets margins = table.layoutMargins;
    CGFloat width = table.bounds.size.width, textWidth = MAX(1, width - margins.left - margins.right);
    CGFloat height = ceil([_empty sizeThatFits:CGSizeMake(textWidth, CGFLOAT_MAX)].height);
    CGFloat footerHeight = kMusicHeadTop + height + kMusicHeadBottom;
    _empty.frame = CGRectMake(margins.left, kMusicHeadTop, textWidth, height);
    // UITableView sets the footer's origin below the sections and fits its width. Only its height is ours.
    if (table.tableFooterView != footer || footer.bounds.size.height != footerHeight) {
        footer.frame = (CGRect){footer.frame.origin, CGSizeMake(width, footerHeight)};
        table.tableFooterView = footer;
    }
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (_musicStyle && self.tableView.tableFooterView) [self placeEmpty];
    [self placeAtUpcomingForcingLayout:NO];
}

// A move given up on: the next read of its revision is Spotify's word on the queue and a write base again.
- (void)releaseSubmission {
    _submittedKey = nil;
    _submittedUntil = 0;
    _optimisticMove = NO;
}

// Restore the display. A failed read (`retry` NO) keeps the submitted revision, so the old queue still cannot carry
// another move; the deadline (`retry` YES) gives the move up, rejected within its revision or never answered, and reads
// the queue again, which then gives the grips their write base back.
- (void)restorePlayerStateRetrying:(BOOL)retry {
    _optimisticMove = NO;
    _snapshot = nil;
    SPTPlayerState *state = SGPlayerState();
    NSArray *key = reportKey(state);
    _reportedKey = retry || [_submittedKey isEqual:key.firstObject] ? key : nil;
    if (retry) [self releaseSubmission];
    [self showPlayerState:state key:key];
    if (retry && key) [self refreshQueue];
}

- (void)refreshQueue {
    if (![self queueIsVisible]) {
        [self suspendQueue];
        return;
    }
    id<SGRQueuePlayer> player = _reportPlayer;
    if (![player respondsToSelector:@selector(fetchQueue:on:)]) {
        [self restorePlayerStateRetrying:NO];
        return;
    }
    NSUInteger generation = ++_fetchGeneration;
    _fetching = YES;
    NSArray *reported = _reportedKey;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        typeof(self) self = weakSelf;
        if (!self || generation != self->_fetchGeneration) return;
        if (![self queueIsVisible]) { [self suspendQueue]; return; }
        BOOL retry = self->_optimisticMove || [self->_submittedKey isEqual:reported.firstObject] ||
            (self->_reportedKey && ![self->_reportedKey isEqual:reported]);
        self->_fetchGeneration++;
        self->_fetching = NO;
        [self restorePlayerStateRetrying:retry];
    });
    CFTimeInterval asked = CACurrentMediaTime();
    [player fetchQueue:^(id<SGRQueueSnapshot> queue) {
        typeof(self) self = weakSelf;
        if (!self) return;
        void (^logRead)(NSString *) = ^(NSString *disposition) {
            SGLog(@"redesign queue: read %tu after %.0f ms: %@", generation, (CACurrentMediaTime() - asked) * 1000, disposition);
        };
        if (generation != self->_fetchGeneration || !self->_fetching) { logRead(@"stale generation"); return; }
        if ((id)player != SGPublishedPlayer()) { [self takeState:SGPlayerState()]; return; }
        if (![self queueIsVisible]) { logRead(@"not visible"); [self suspendQueue]; return; }
        self->_fetching = NO;
        if (self->_reportedKey != reported) {
            logRead(@"superseded report");
            // A newer state is already on screen. Fetch for that report, not the one that just completed.
            self->_fetchGeneration++;
            if (self->_reportedKey) [self refreshQueue];
            return;
        }
        if (![queue respondsToSelector:@selector(nextTracks)] || ![queue respondsToSelector:@selector(prevTracks)] ||
            ![queue respondsToSelector:@selector(track)] ||
            (queue.nextTracks && ![queue.nextTracks isKindOfClass:NSArray.class]) ||
            (queue.prevTracks && ![queue.prevTracks isKindOfClass:NSArray.class]) ||
            (queue.track && ![queue.track isKindOfClass:NSClassFromString(@"SPTPlayerTrack")])) {
            logRead(@"invalid snapshot");
            if (!self->_submittedKey) self->_fetchGeneration++;
            [self restorePlayerStateRetrying:NO];
            return;
        }
        // Spotify can answer the post-drop fetch before applying setQueue. Keep the optimistic
        // rows and leave the deadline armed until a new revision, even if this read looks editable.
        self->_completedKey = reported;
        if ([self->_submittedKey isEqual:reported.firstObject]) {
            CFTimeInterval left = self->_submittedUntil - CACurrentMediaTime();
            if (left > 0) {
                logRead(@"same-revision wait");
                // Still within the move's wait. Its own deadline may have gone with a suspension: the move is given up
                // once the wait is out, whichever of this and refreshQueue's deadline comes first.
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(MAX(0.05, left) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    typeof(self) self = weakSelf;
                    if (!self || generation != self->_fetchGeneration || ![self->_submittedKey isEqual:reported.firstObject]) return;
                    if (![self queueIsVisible]) { [self suspendQueue]; return; }
                    self->_fetchGeneration++;
                    self->_fetching = NO;
                    [self restorePlayerStateRetrying:YES];
                });
                return;
            }
            // Past the wait the move did not take: this read is the queue as Spotify has it.
            [self releaseSubmission];
        }
        logRead(@"accepted");
        self->_fetchGeneration++;
        if (self->_musicStyle) {
            self->_snapshot = queue;
            self->_submittedKey = nil;
            self->_submittedUntil = 0;
            self->_optimisticMove = NO;
        }
        [self noteHistory:queue.prevTracks current:queue.track];
        [self showTracks:queue.nextTracks past:queue.prevTracks current:queue.track dj:nil];
        [self takeState:SGPlayerState()];
    } on:dispatch_get_main_queue()];
}

- (void)playerStateDidReport:(SPTPlayerState *)state {
    if (!self.isViewLoaded) return;
    // History may not have received this publication yet; its notification resolves the miss.
    if (_displayedDJ && _djOwned && _reportPlayer == SGPublishedPlayer() && djOwnsQueue(state) &&
        [self queueIsVisible] && !SGDJQueuePlayableSnapshot()) return;
    [self takeState:state];
}

- (void)playerStateDidChange:(SPTPlayerState *)state {
    [self playerStateDidReport:state];
}

#pragma mark - the covers

// What a row shows until its cover is in, or for a track without one: the shape the cover takes, faintly.
static UIImage *coverPlaceholder(void) {
    static UIImage *placeholder;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        CGSize size = CGSizeMake(kCoverSide, kCoverSide);
        placeholder = [[[UIGraphicsImageRenderer alloc] initWithSize:size] imageWithActions:^(UIGraphicsImageRendererContext *context) {
            [[UIColor colorWithWhite:1 alpha:0.12] setFill];
            UIRectFill((CGRect){CGPointZero, size});
        }];
    });
    return placeholder;
}

- (void)reconcileArtwork:(SPTPlayerState *)state repaint:(BOOL)repaint {
    if (_reordering || _finishingDrop) return;
    NSMutableDictionary *reported = [NSMutableDictionary dictionary];
    NSCountedSet *rowKeys = [NSCountedSet set];
    if (SGAlbumCoverHasStills()) {
        NSArray *tracks = [SGPlayerUpcomingTracks(state, NSUIntegerMax) arrayByAddingObjectsFromArray:queueTracks(statePast(state), NSUIntegerMax, YES)];
        if (state.track) tracks = [tracks arrayByAddingObject:state.track];
        NSCountedSet *counts = [NSCountedSet set];
        for (SPTPlayerTrack *track in tracks) {
            NSString *uri = SGURIString(track.URI);
            if (!uri.length) continue;
            for (NSString *key in @[uri, historyKey(track)]) {
                [counts addObject:key];
                if ([counts countForObject:key] == 1) reported[key] = track;
                else [reported removeObjectForKey:key];
            }
        }
        id<SGRQueueSnapshot> snapshot = _snapshot;
        NSArray *rows;
        if (snapshot) {
            rows = [queueTracks(snapshot.nextTracks, NSUIntegerMax, NO) arrayByAddingObjectsFromArray:queueTracks(snapshot.prevTracks, NSUIntegerMax, YES)];
            if (snapshot.track) rows = [rows arrayByAddingObject:snapshot.track];
        } else {
            NSMutableArray *shown = [NSMutableArray array];
            for (SGRQueueGroup *group in _groups) [shown addObjectsFromArray:group.tracks];
            rows = shown;
        }
        for (SPTPlayerTrack *track in rows) {
            NSString *uri = SGURIString(track.URI);
            if (uri.length) { [rowKeys addObject:uri]; [rowKeys addObject:historyKey(track)]; }
        }
    }
    NSMutableDictionary *next = [NSMutableDictionary dictionary];
    NSMutableSet *sources = [NSMutableSet set];
    [_groups enumerateObjectsUsingBlock:^(SGRQueueGroup *group, NSUInteger section, BOOL *stop) {
      [group.tracks enumerateObjectsUsingBlock:^(SPTPlayerTrack *track, NSUInteger row, BOOL *end) {
        NSIndexPath *path = [NSIndexPath indexPathForRow:row inSection:section];
        NSString *uid = queueValue(track, @"UID");
        NSString *key = [uid isKindOfClass:NSString.class] && uid.length ? historyKey(track) : SGURIString(track.URI);
        NSString *album = (key.length && [rowKeys countForObject:key] == 1 ? SGTrackAlbumURI(reported[key]) : nil) ?: SGTrackAlbumURI(track);
        NSURL *url = SGRPlayerTrackCoverURL(track, album, YES);
        NSArray *sourceSize = url ? @[url.absoluteString, @(self->_musicStyle ? kMusicCoverSide : kCoverSide)] : nil;
        SGRQueueArtwork *descriptor = self->_descriptors[path];
        if (descriptor.occurrence != track || !(descriptor.album == album || [album isEqual:descriptor.album]) ||
            !(descriptor.sourceSize == sourceSize || [sourceSize isEqual:descriptor.sourceSize])) {
            descriptor = [SGRQueueArtwork new];
            descriptor.path = path; descriptor.occurrence = track; descriptor.album = album; descriptor.sourceSize = sourceSize;
        }
        next[path] = descriptor;
        if (sourceSize) [sources addObject:sourceSize];
      }];
    }];
    _descriptors = next;
    [self stopCoversExcept:sources];
    if (!repaint) return;
    for (NSIndexPath *path in self.tableView.indexPathsForVisibleRows) {
        UITableViewCell *cell = [self.tableView cellForRowAtIndexPath:path];
        SGRQueueArtwork *old = objc_getAssociatedObject(cell, &kCellArtwork);
        if (old != next[path]) [self repaintCell:cell atPath:path];
    }
}

- (UIImage *)coverOf:(SGRQueueArtwork *)descriptor forCell:(UITableViewCell *)cell {
    NSArray *key = descriptor.sourceSize;
    if (!key) return nil;
    UIImage *cover = [_covers objectForKey:key];
    if (cover) return cover;
    if (![self queueIsVisible]) return nil;
    SGRQueueCoverRequest *request = _coming[key];
    if (request) { [request.cells setObject:descriptor forKey:cell]; return nil; }
    // Only the read retains a leased still URL, not a recycled cell's descriptor.
    NSURL *url = SGRPlayerTrackCoverURL(descriptor.occurrence, descriptor.album, YES);
    if (![url.absoluteString isEqual:key.firstObject]) return nil;
    request = [SGRQueueCoverRequest new];
    request.cells = [NSMapTable weakToStrongObjectsMapTable];
    [request.cells setObject:descriptor forKey:cell];
    _coming[key] = request;
    __weak SGRQueueCoverRequest *weakRequest = request;
    __weak typeof(self) weakSelf = self;
    request.progress = SGRLoadTrackCover(url, ^(UIImage *image) {
        typeof(self) self = weakSelf;
        SGRQueueCoverRequest *finished = weakRequest;
        if (!self || !finished || self->_coming[key] != finished) return;
        [self->_coming removeObjectForKey:key];
        if (!image) return;
        for (UITableViewCell *target in finished.cells) {
            SGRQueueArtwork *bound = [finished.cells objectForKey:target];
            if (objc_getAssociatedObject(target, &kCellArtwork) != bound ||
                self->_descriptors[bound.path] != bound) continue;
            [self->_covers setObject:image forKey:key];
            if (self->_reordering || ![self queueIsVisible]) continue;
            NSIndexPath *path = [self.tableView indexPathForCell:target];
            if ([path isEqual:bound.path] && [self trackAt:path] == bound.occurrence) [self repaintCell:target atPath:path];
        }
    });
    return nil;
}

// Cancels the covers on their way for every track but those in `kept` (all of them for nil).
- (void)stopCoversExcept:(NSSet *)kept {
    for (NSArray *uri in _coming.allKeys) {
        if ([kept containsObject:uri]) continue;
        [_coming[uri].progress cancel];
        [_coming removeObjectForKey:uri];
    }
}

static UIImageView *guideImage(UIView *view, UILayoutGuide *guide) {
    if ([view isKindOfClass:UIImageView.class] &&
        CGRectEqualToRect([view convertRect:view.bounds toView:guide.owningView], guide.layoutFrame)) return (id)view;
    for (UIView *child in view.subviews) {
        UIImageView *image = guideImage(child, guide);
        if (image) return image;
    }
    return nil;
}
- (void)bindMotionCell:(SGRQueueTrackCell *)cell {
    SGRQueueArtwork *descriptor = objc_getAssociatedObject(cell, &kCellArtwork);
    UILayoutGuide *guide = cell.artGuide;
    UIImageView *image = descriptor ? guideImage(guide.owningView, guide) : nil;
    NSString *trackURI = SGURIString(descriptor.occurrence.URI);
    __weak typeof(self) weakController = self;
    __weak SGRQueueTrackCell *weakCell = cell;
    __weak UIImageView *weakImage = image;
    [SGRExtraCovers() bind:cell parent:image frame:image.bounds radius:SGRRadiusThumb album:descriptor.album
        occurrence:trackURI.length ? @[descriptor, trackURI] : nil bar:NO valid:^BOOL {
            SGRPlayerQueueController *c = weakController;
            SGRQueueTrackCell *row = weakCell;
            NSIndexPath *path = descriptor.path;
            return c && row.motionSheet == c && [weakImage isDescendantOfView:row.contentView] &&
                [c queueIsVisible] &&
                c->_descriptors[path] == descriptor && objc_getAssociatedObject(row, &kCellArtwork) == descriptor &&
                [[c.tableView indexPathForCell:row] isEqual:path] && [c trackAt:path] == descriptor.occurrence &&
                [trackURI isEqual:SGURIString(descriptor.occurrence.URI)];
        }];
}
- (void)repaintCell:(UITableViewCell *)cell atPath:(NSIndexPath *)path {
    if (!cell) return;
    SGRQueueTrackCell *trackCell = (SGRQueueTrackCell *)cell;
    trackCell.currentOccurrence = [self groupAt:path.section].nowPlaying ? [self trackAt:path] : nil;
    if (trackCell.currentOccurrence) SGRWatchBarsRow(cell, SGRBarsQueue);
    else SGRForgetBarsRow(cell, SGRBarsQueue);
    [trackCell updateBars];
    UIListContentConfiguration *content = (id)cell.contentConfiguration;
    if (![content isKindOfClass:UIListContentConfiguration.class]) return;
    SGRQueueArtwork *descriptor = _descriptors[path];
    trackCell.motionSheet = _fromBar && !_embedded ? self : nil;
    UIImage *image;
    if (_reordering || _finishingDrop) {
        if (content.image) return;
        image = descriptor.occurrence == [self trackAt:path] && descriptor.sourceSize ? [_covers objectForKey:descriptor.sourceSize] : nil;
    } else {
        objc_setAssociatedObject(cell, &kCellArtwork, descriptor, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        image = [self coverOf:descriptor forCell:cell];
    }
    image = image ?: coverPlaceholder();
    if (content.image != image) {
        content.image = image;
        cell.contentConfiguration = content;
    }
    if (trackCell.motionSheet && [SGRExtraCovers() watch:cell]) [self bindMotionCell:trackCell];
}

- (void)repaintVisibleArtwork {
    for (NSIndexPath *path in self.tableView.indexPathsForVisibleRows) {
        [self repaintCell:[self.tableView cellForRowAtIndexPath:path] atPath:path];
    }
}

- (void)coversChanged:(NSNotification *)note {
    if ([note.userInfo[SGAlbumCoverChangeKindKey] isEqual:SGAlbumCoverChangeKeys]) return;
    if (![self queueIsVisible]) { _signature = nil; _needsSync = YES; return; }
    [self reconcileArtwork:SGPlayerState() repaint:YES];
}

- (SGRQueueGroup *)groupAt:(NSInteger)section {
    return section >= 0 && section < (NSInteger)_groups.count ? _groups[(NSUInteger)section] : nil;
}

- (SPTPlayerTrack *)trackAt:(NSIndexPath *)path {
    NSArray<SPTPlayerTrack *> *tracks = [self groupAt:path.section].tracks;
    return path.row >= 0 && path.row < (NSInteger)tracks.count ? tracks[(NSUInteger)path.row] : nil;
}

#pragma mark - the list

- (NSInteger)numberOfSectionsInTableView:(UITableView *)table { return (NSInteger)_groups.count; }

// The Music app's heading for `group`, the blend under the first heading of the songs to come.
- (void)configureHeading:(SGRQueueMusicHeader *)header section:(NSInteger)section {
    SGRQueueGroup *group = [self groupAt:section];
    header.title.text = group.title;
    header.subtitle.text = group.subtitle;
    [header.blend setText:(NSUInteger)section == [self firstUpcomingSection] ? _blendText : nil];
    header.isAccessibilityElement = NO;
    header.title.accessibilityTraits = UIAccessibilityTraitHeader;
    [header setActionTitle:group.history && group.tracks.count ? SGL(@"settings.player.queue.clear", @"Clear") : nil];
    __weak typeof(self) weakSelf = self;
    __weak UIButton *button = header.action;
    header.onAction = group.history ? ^{ [weakSelf confirmClearHistoryFrom:button]; } : nil;
    [header setNeedsLayout];
}

- (UIView *)tableView:(UITableView *)table viewForHeaderInSection:(NSInteger)section {
    SGRQueueGroup *group = [self groupAt:section];
    if (_musicStyle && group.controls) {
        // Only the room: the page draws the toggles over the list where this stands, held at the top once the list has
        // carried them there.
        UITableViewHeaderFooterView *head = [table dequeueReusableHeaderFooterViewWithIdentifier:@"controls"];
        head.backgroundConfiguration = [UIBackgroundConfiguration clearConfiguration];
        return head;
    }
    if (_musicStyle) {
        if (!group.tracks.count) return nil;
        SGRQueueMusicHeader *header = [table dequeueReusableHeaderFooterViewWithIdentifier:@"heading"];
        [self configureHeading:header section:section];
        return header;
    }
    return group.upNext && group.tracks.count ? _upNext : nil;
}

- (CGFloat)tableView:(UITableView *)table heightForHeaderInSection:(NSInteger)section {
    SGRQueueGroup *group = [self groupAt:section];
    if (_musicStyle && group.controls) return self.headHeight + kMusicControlsHeight + kMusicControlsBelow;
    if (_musicStyle) {
        if (!group.tracks.count) return CGFLOAT_MIN;
        static SGRQueueMusicHeader *measure;
        if (!measure) measure = [[SGRQueueMusicHeader alloc] initWithReuseIdentifier:nil];
        [self configureHeading:measure section:section];
        return [measure heightForWidth:table.bounds.size.width];
    }
    return group.upNext && group.tracks.count ? [self upNextHeight] : UITableViewAutomaticDimension;
}

// The Music app's History ends clear of the playing song's thumbnail and title under it: 25 pt from the last cover's
// bottom to the thumbnail's top, measured on its player (iOS 26, 2026-11-26). The row's own kMusicRowPad under the cover is part of that.
static const CGFloat kMusicHistoryGap = 25;

- (CGFloat)tableView:(UITableView *)table heightForFooterInSection:(NSInteger)section {
    SGRQueueGroup *group = [self groupAt:section];
    if (_musicStyle && group.history && group.tracks.count) return kMusicHistoryGap - kMusicRowPad;
    return table.sectionFooterHeight;
}

- (NSString *)tableView:(UITableView *)table titleForHeaderInSection:(NSInteger)section {
    SGRQueueGroup *group = [self groupAt:section];
    return _musicStyle || group.upNext ? nil : group.title;
}

- (NSInteger)tableView:(UITableView *)table numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)[self groupAt:section].tracks.count;
}

- (UITableViewCell *)tableView:(UITableView *)table cellForRowAtIndexPath:(NSIndexPath *)path {
    UITableViewCell *cell = [table dequeueReusableCellWithIdentifier:@"track"]
        ?: [[SGRQueueTrackCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"track"];
    if (_musicStyle) clearCut(cell);
    cell.backgroundColor = [UIColor colorWithWhite:1 alpha:0.08];
    SPTPlayerTrack *track = [self trackAt:path];
    NSString *title = track.trackTitle, *artist = track.artistName.length ? track.artistName : nil;
    UIListContentConfiguration *content = [UIListContentConfiguration subtitleCellConfiguration];
    content.secondaryText = artist;
    content.textProperties.color = SGRPrimary();
    content.textProperties.font = SGCategoryCappedFont(UIFontTextStyleBody, UIFontWeightRegular, UIContentSizeCategoryAccessibilityMedium);
    content.textProperties.numberOfLines = 1;
    content.secondaryTextProperties.color = SGRSecondary();
    content.secondaryTextProperties.font = SGCategoryCappedFont(UIFontTextStyleSubheadline, UIFontWeightRegular, UIContentSizeCategoryAccessibilityMedium);
    content.secondaryTextProperties.numberOfLines = 1;
    content.imageProperties.reservedLayoutSize = CGSizeMake(kCoverSide, kCoverSide);
    content.imageProperties.maximumSize = CGSizeMake(kCoverSide, kCoverSide);
    content.imageProperties.cornerRadius = SGRRadiusThumb;
    if (_musicStyle) {
        // Rows on the player's own background at its margin, as the Music app lays its queue out.
        cell.backgroundColor = UIColor.clearColor;
        // Pressed, the Music app's row takes white at 0.05.
        UIView *pressed = [UIView new];
        pressed.backgroundColor = [UIColor colorWithWhite:1 alpha:SGRIncreaseContrast() ? 0.16 : 0.05];
        cell.selectedBackgroundView = pressed;
        content.imageProperties.reservedLayoutSize = CGSizeMake(kMusicCoverSide, kMusicCoverSide);
        content.imageProperties.maximumSize = CGSizeMake(kMusicCoverSide, kMusicCoverSide);
        content.imageProperties.cornerRadius = kMusicCoverRadius;
        content.imageToTextPadding = kMusicCoverGap;
        // The Music app's titles stand 2 pt apart (its cell's stack spacing, scaled with the text size).
        content.textToSecondaryTextVerticalPadding = [UIFontMetrics.defaultMetrics scaledValueForValue:2 compatibleWithTraitCollection:cell.traitCollection];
        content.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(kMusicRowPad, SGRPlayerSideMargin, kMusicRowPad, SGRPlayerSideMargin);
        // Its cell's title is Body and the artist under it Footnote, in the secondary label color, both with tight leading.
        content.textProperties.font = tightFont(UIFontTextStyleBody);
        content.secondaryTextProperties.font = tightFont(UIFontTextStyleFootnote);
        // The grip stands at the player's margin, under the toggles' trailing edge, as the Music app's does, rather
        // than at the table's own margin nearer the edge.
        cell.preservesSuperviewLayoutMargins = NO;
        cell.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(0, SGRPlayerSideMargin, 0, SGRPlayerSideMargin);
    }
    cell.showsReorderControl = _musicStyle;
    [self setTitleIn:content cell:cell track:track shown:shownBadge(track)];
    cell.contentConfiguration = content;
    [self repaintCell:cell atPath:path];
    cell.isAccessibilityElement = YES;
    cell.accessibilityLabel = artist ? [NSString stringWithFormat:@"%@, %@", title, artist] : title;
    SGRQueueGroup *group = [self groupAt:path.section];
    BOOL playable = group.upcoming || ([self canReplay:group] && [self replayable:track back:NULL]);
    cell.accessibilityTraits = playable ? UIAccessibilityTraitButton : UIAccessibilityTraitStaticText;
    cell.selectionStyle = playable ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;
    return cell;
}

- (void)tableView:(UITableView *)table willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)path {
    // A row coming on screen under what is held at the top is hidden from its first frame.
    if (_musicStyle && cell != _lifted) cutUnder(cell, table, _cut);
    // A prepared cell can return without another cellForRow: (even after its download failed).
    SPTPlayerTrack *track = [self trackAt:path];
    UIListContentConfiguration *content = (id)cell.contentConfiguration;
    if (![content isKindOfClass:UIListContentConfiguration.class]) return;
    SGRExplicitBadgeStyle shown = shownBadge(track);
    BOOL titleChanged = ![objc_getAssociatedObject(cell, &kCellBadgeKey) isEqual:@(shown)];
    if (titleChanged) {
        [self setTitleIn:content cell:cell track:track shown:shown];
        cell.contentConfiguration = content;
    }
    [self repaintCell:cell atPath:path];
}

#pragma mark - moving a song

- (void)tableView:(UITableView *)table didEndDisplayingCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)path {
    ((SGRQueueTrackCell *)cell).motionSheet = nil;
    [SGRExtraCovers() forget:cell];
    ((SGRQueueTrackCell *)cell).currentOccurrence = nil;
    SGRForgetBarsRow(cell, SGRBarsQueue);
}

- (BOOL)tableView:(UITableView *)table canMoveRowAtIndexPath:(NSIndexPath *)path {
    SGRQueueGroup *group = [self groupAt:path.section];
    return _musicStyle && !_returning && group.upcoming && group.tracks.count > 1 && (_optimisticMove || queueEditable(_snapshot, _reportPlayer));
}

// Only rows that move take the table's editing mode: their grip, no indent and no delete button.
- (BOOL)tableView:(UITableView *)table canEditRowAtIndexPath:(NSIndexPath *)path {
    return [self tableView:table canMoveRowAtIndexPath:path];
}

- (UITableViewCellEditingStyle)tableView:(UITableView *)table editingStyleForRowAtIndexPath:(NSIndexPath *)path {
    return UITableViewCellEditingStyleNone;
}

- (BOOL)tableView:(UITableView *)table shouldIndentWhileEditingRowAtIndexPath:(NSIndexPath *)path {
    return NO;
}

// A song stays among its own: songs queued by hand, the album or playlist's, autoplay's. Moved past its section's end,
// it stops at the end.
- (NSIndexPath *)tableView:(UITableView *)table targetIndexPathForMoveFromRowAtIndexPath:(NSIndexPath *)from
       toProposedIndexPath:(NSIndexPath *)proposed {
    if (proposed.section != from.section) {
        NSInteger last = MAX(0, (NSInteger)[self groupAt:from.section].tracks.count - 1);
        proposed = [NSIndexPath indexPathForRow:proposed.section < from.section ? 0 : last inSection:from.section];
    }
    if ([_dragSource isEqual:from]) _dragDestination = proposed;
    return proposed;
}

// UIKit's own calls around a drag (the ones Spotify's queue screen answers), so a report coming in meanwhile does not
// reload the list under the finger.
- (void)tableView:(UITableView *)table willBeginReorderingRowAtIndexPath:(NSIndexPath *)path {
    if (!_musicStyle) return;
    if (_reordering) [self finishReordering:SGRQueueDragReplaced];
    _dragGeneration++;
    SGLog(@"redesign queue: drag %tu begin %ld:%ld", _dragGeneration, (long)path.section, (long)path.row);
    _reordering = YES;
    _dragSource = path;
    _dragSnapshot = _snapshot;
    _dragPlayer = _reportPlayer;
    [self lift:[table cellForRowAtIndexPath:path]];
}

- (void)tableView:(UITableView *)table didEndReorderingRowAtIndexPath:(NSIndexPath *)path {
    [self endReordering:SGRQueueDragEnd atPath:path];
}

- (void)tableView:(UITableView *)table didCancelReorderingRowAtIndexPath:(NSIndexPath *)path {
    [self endReordering:SGRQueueDragCancel atPath:path];
}

// The row a finger moves, drawn as the Music app draws its own while it is reordered: white at 0.05 under a black shadow of radius 12, opacity 0.3, 1 pt
// down. Its blur and its corners are not taken.
- (void)lift:(UITableViewCell *)cell {
    if (!cell) return;
    clearCut(cell);
    UIView *plate = [UIView new];
    plate.backgroundColor = [UIColor colorWithWhite:1 alpha:0.05];
    plate.layer.shadowColor = UIColor.blackColor.CGColor;
    plate.layer.shadowRadius = 12;
    plate.layer.shadowOpacity = 0.3;
    plate.layer.shadowOffset = CGSizeMake(0, 1);
    plate.layer.masksToBounds = NO;
    cell.backgroundView = plate;
    _lifted = cell;
}

- (void)endReordering:(SGRQueueDragFinish)reason atPath:(NSIndexPath *)path {
    BOOL matches = [_dragSource isEqual:path] || [_dragDestination isEqual:path];
    SGLog(@"redesign queue: drag %tu %@ at %@ (%@)", _dragGeneration, reason == SGRQueueDragEnd ? @"end" : @"cancel",
          path, matches ? @"matched" : @"ignored");
    if (!matches) return;
    // Finish outside UIKit's delegate stack, including its moveRow callback. A long hold has no timeout.
    NSUInteger generation = _dragGeneration;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_dragGeneration == generation) [self finishReordering:reason];
    });
}

- (void)logDrag:(NSUInteger)generation event:(NSString *)event {
    UITableView *table = self.tableView;
    CGRect viewport = UIEdgeInsetsInsetRect(table.bounds, UIEdgeInsetsMake(_cut, 0, 0, 0));
    NSMutableArray *rows = [NSMutableArray array], *cells = [NSMutableArray array], *cuts = [NSMutableArray array];
    for (NSIndexPath *path in [table indexPathsForRowsInRect:viewport])
        [rows addObject:[NSString stringWithFormat:@"%ld:%ld", (long)path.section, (long)path.row]];
    for (UITableViewCell *cell in table.visibleCells) {
        CGRect rect = [cell convertRect:cell.bounds toView:table];
        if (!CGRectIntersectsRect(rect, viewport) || cell.hidden || cell.alpha <= 0.01) continue;
        NSIndexPath *path = [table indexPathForCell:cell];
        NSString *row = path ? [NSString stringWithFormat:@"%ld:%ld", (long)path.section, (long)path.row] : @"?";
        [cells addObject:row];
        SGRQueueCutMask *mask = (id)cell.layer.mask;
        if ([mask isKindOfClass:SGRQueueCutMask.class]) {
            CGFloat fadeEnd = CGRectGetMinY(rect) + mask.locations.lastObject.doubleValue * CGRectGetHeight(rect);
            [cuts addObject:[NSString stringWithFormat:@"%@:%+.1f", row, fadeEnd - CGRectGetMinY(viewport)]];
        }
    }
    SGLog(@"redesign queue: drag %tu %@, active %d, offset %@ tracking %d dragging %d pin cut %.1f; rows [%@] cells [%@] mask ends relative to pin [%@]",
          generation, event, _reordering && _dragGeneration == generation, NSStringFromCGPoint(table.contentOffset),
          table.tracking, table.dragging, _cut, [rows componentsJoinedByString:@","], [cells componentsJoinedByString:@","],
          [cuts componentsJoinedByString:@","]);
}

- (void)finishReordering:(SGRQueueDragFinish)reason {
    if (!_reordering) return;
    NSString *event = @[@"finish end", @"finish cancel", @"finish new lift", @"finish disappearance"][reason];
    _reordering = NO;
    _dragSource = _dragDestination = nil;
    _dragSnapshot = nil;
    _dragPlayer = nil;
    _lifted.backgroundView = nil;
    _lifted = nil;
    // UIKit can have moved a row even though the snapshot changed and no command was sent.
    BOOL moved = _movedRow;
    if (!moved) _signature = nil;
    _movedRow = NO;
    if (reason == SGRQueueDragDisappear || ![self queueIsVisible]) {
        _signature = nil;
        [self suspendQueue];
        [self logDrag:_dragGeneration event:event];
        return;
    }
    if (reason == SGRQueueDragReplaced) {
        // UIKit is acquiring the next lift. Leave held rows for its own end.
        _signature = nil;
        [self logDrag:_dragGeneration event:event];
        return;
    }
    NSArray *before = _signature;
    _finishingDrop = YES;
    [self applyHeldTracks];
    [self takeState:SGPlayerState()];
    if (!_signature) [self showTracks:_tracks past:_past current:_current dj:_displayedDJ];
    if (_badgeRefreshPending) [self refreshBadgeStyle];
    if (moved && before == _signature) {
        // showTracks replaces the signature when it reloads and places the reconciled rows.
        // On a matching presentation UIKit still needs to rematerialize the autoscrolled cells.
        UITableView *table = self.tableView;
        CGFloat y = table.contentOffset.y;
        [table reloadData];
        [table layoutIfNeeded];
        [self restoreOffsetY:y];
        [table layoutIfNeeded];
    }
    _finishingDrop = NO;
    [self reconcileArtwork:SGPlayerState() repaint:NO];
    [self repaintVisibleArtwork];
    [self showBlend];
    [self reportScroll];
    [self logDrag:_dragGeneration event:event];
}

- (void)tableView:(UITableView *)table moveRowAtIndexPath:(NSIndexPath *)from toIndexPath:(NSIndexPath *)to {
    SGLog(@"redesign queue: drag %tu move %ld:%ld to %ld:%ld (active %d)", _dragGeneration, (long)from.section,
          (long)from.row, (long)to.section, (long)to.row, _reordering);
    // The frozen rows belong to the snapshot at lift. A report, a state-only fallback, or a fetch since
    // then cancels the move; endReordering shows Spotify's authoritative order after UIKit lets go.
    if (!_reordering) {
        // No matching lift (e.g. an accessibility move): no known base for this drop.
        if (![self queueIsVisible]) {
            _signature = nil;
            return;
        }
        NSUInteger generation = _dragGeneration;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (generation != self->_dragGeneration || self->_reordering) return;
            if ([self queueIsVisible]) [table reloadData];
            else self->_signature = nil;
        });
        return;
    }
    if (![_dragSource isEqual:from]) return;
    _dragDestination = to;
    if (!_dragSnapshot || _snapshot != _dragSnapshot || _heldShow ||
        _dragPlayer != SGPublishedPlayer() || _dragPlayer != _reportPlayer ||
        ![_reportedKey isEqual:reportKey(SGPlayerState())] || !queueEditable(_snapshot, _dragPlayer)) return;
    if ([from isEqual:to] || from.section != to.section) return;
    SGRQueueGroup *group = [self groupAt:from.section];
    NSMutableArray<SPTPlayerTrack *> *tracks = [group.tracks mutableCopy];
    if (from.row >= (NSInteger)tracks.count || to.row >= (NSInteger)tracks.count) return;
    SPTPlayerTrack *moving = tracks[(NSUInteger)from.row];
    [tracks removeObjectAtIndex:(NSUInteger)from.row];
    [tracks insertObject:moving atIndex:(NSUInteger)to.row];
    // Spotify's whole list, the song taken out and put back before the song now after it in its section (or after the
    // one now before it, at the section's end). Songs past the 50 shown keep their places.
    id<SGRQueueSnapshot> snapshot = _snapshot;
    NSMutableArray *next = [snapshot.nextTracks mutableCopy];
    NSUInteger at = [next indexOfObjectIdenticalTo:moving];
    SPTPlayerTrack *after = to.row + 1 < (NSInteger)tracks.count ? tracks[(NSUInteger)to.row + 1] : nil;
    SPTPlayerTrack *before = to.row > 0 ? tracks[(NSUInteger)to.row - 1] : nil;
    NSUInteger place = NSNotFound;
    if (at != NSNotFound) {
        [next removeObjectAtIndex:at];
        if (after) place = [next indexOfObjectIdenticalTo:after];
        else if (before) {
            place = [next indexOfObjectIdenticalTo:before];
            if (place != NSNotFound) place++;
        }
    }
    if (place == NSNotFound || place > next.count) return;
    [next insertObject:moving atIndex:place];
    _tracks = queueTracks(next, kMaxRows, NO);
    _groups = [self musicGroups];
    _movedRow = YES;
    _submittedKey = _reportedKey.firstObject;
    _submittedUntil = CACurrentMediaTime() + kSubmittedWait;
    _optimisticMove = YES;
    _snapshot = nil;
    _signature = [self signature];
    NSArray *submitted = _reportedKey;
    NSUInteger generation = _fetchGeneration;
    CFTimeInterval sendStart = CACurrentMediaTime();
    NSUInteger drag = _dragGeneration;
    sendMove(_dragPlayer, snapshot, next);
    SGLog(@"redesign queue: drag %tu sent %lu songs to come, setQueue took %.0f ms", drag, (unsigned long)next.count,
          (CACurrentMediaTime() - sendStart) * 1000);
    // A queue command can be rejected without changing the reported revision. Reconcile from a fresh
    // Spotify snapshot in that case too. Until it arrives the grips stay drawn but no lift has a write base.
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        [weakSelf logDrag:drag event:@"post-move sample"];
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        typeof(self) self = weakSelf;
        if (self && self->_fetchGeneration == generation && !self->_fetching &&
            self->_submittedKey == submitted.firstObject && self->_reportedKey == submitted) [self refreshQueue];
    });
}

- (BOOL)canReplay:(SGRQueueGroup *)group {
    return _musicStyle && group.history &&
        [SGPlayerInstance() respondsToSelector:NSSelectorFromString(@"skipToPreviousTrackWithOptions:track:")] &&
        [NSClassFromString(@"SPTSkipPrevOptions") instancesRespondToSelector:NSSelectorFromString(@"setOverrideRestrictions:")];
}

// What Spotify can play for a row of History, as Spotify reported it: the song in its own History, gone back to
// (`back`), or, for a row only the page keeps (a carry, see _carry), the song among those to come, skipped ahead to.
// Nil when Spotify has the song in neither: the row then plays nothing.
- (SPTPlayerTrack *)replayable:(SPTPlayerTrack *)track back:(BOOL *)back {
    if (back) *back = NO;
    if (!track) return nil;
    NSArray<SPTPlayerTrack *> *past = queueTracks(_past, NSUIntegerMax, YES);
    NSUInteger at = [past indexOfObjectIdenticalTo:track];
    if (at == NSNotFound) at = lastIndexOf(past, track);
    if (at != NSNotFound) {
        if (back) *back = YES;
        return past[at];
    }
    if (![SGPlayerInstance() respondsToSelector:@selector(skipToNextTrackWithOptions:track:)]) return nil;
    NSString *key = historyKey(track), *uri = SGURIString(track.URI);
    NSUInteger byURI = NSNotFound;
    for (NSUInteger i = 0; i < _tracks.count; i++) {
        if (_tracks[i] == track || (key && [historyKey(_tracks[i]) isEqualToString:key])) return _tracks[i];
        if (byURI == NSNotFound && uri.length && [SGURIString(_tracks[i].URI) isEqualToString:uri]) byURI = i;
    }
    return byURI == NSNotFound ? nil : _tracks[byURI];
}

- (void)hideFromHistory:(NSArray<SPTPlayerTrack *> *)tracks {
    for (SPTPlayerTrack *track in tracks) {
        NSString *key = historyKey(track);
        if (!key) continue;
        [_hiddenHistory removeObject:key];
        [_hiddenHistory addObject:key];
    }
    while (_hiddenHistory.count > kHistoryRows + kMaxRows) [_hiddenHistory removeObjectAtIndex:0];
}

- (void)tableView:(UITableView *)table didSelectRowAtIndexPath:(NSIndexPath *)path {
    [table deselectRowAtIndexPath:path animated:YES];
    SPTPlayerTrack *track = [self trackAt:path];
    SGRQueueGroup *group = [self groupAt:path.section];
    if (!track) return;
    if ([self canReplay:group]) {
        BOOL back = NO;
        SPTPlayerTrack *spotify = [self replayable:track back:&back];
        if (!spotify) return;
        NSUInteger at = back ? NSNotFound : [_tracks indexOfObjectIdenticalTo:spotify];
        BOOL djPick = !back && _displayedDJ;
        if (djPick && !SGDJQueueSelectOccurrence(_displayedDJ, at)) return;
        [self carryHistoryTo:spotify replaying:track];
        [self returnToRest];
        if (back) {
            [self replay:spotify];
        } else {
            // Kept by the page only, the song is among the songs to come (gone back there when Spotify rewound): played
            // as a pick of it, the songs before it left out of History.
            if (at != NSNotFound && at > 0) [self hideFromHistory:[_tracks subarrayWithRange:NSMakeRange(0, at)]];
            if (!djPick) [SGPlayerInstance() skipToNextTrackWithOptions:nil track:spotify];
        }
        return;
    }
    if (!group.upcoming) return;
    SGDJPlayableSnapshot *snapshot = _displayedDJ;
    NSUInteger at = (NSUInteger)path.row;
    for (NSInteger i = 0; i < path.section; ++i) {
        SGRQueueGroup *before = [self groupAt:i];
        if (before.upcoming) at += before.tracks.count;
    }
    id<SPTPlayer> player = nil;
    if (snapshot) {
        if (!SGDJQueueSelectOccurrence(snapshot, at)) return;
    } else {
        player = SGPlayerInstance();
        if (![player respondsToSelector:@selector(skipToNextTrackWithOptions:track:)]) return;
    }
    // The Music app plays the picked song next and drops the ones before it; Spotify keeps them as played, so History
    // leaves them out.
    if (_musicStyle) {
        if (at > 0) [self hideFromHistory:[_tracks subarrayWithRange:NSMakeRange(0, at)]];
        [self carryHistoryTo:track replaying:nil];
        // Picked with History pulled down: the list glides back to rest at the tap, as for a song of History, and the
        // change is shown from there (the rows sliding up, the song picked rising) rather than the thumbnail and the
        // title jumping to the top.
        if (self.tableView.contentOffset.y < [self restOffset] - 1.5) [self returnToRest];
    }
    if (!snapshot) [player skipToNextTrackWithOptions:nil track:track];
    if (!self.embedded) [self close];
}

// A song of History played again, the way Spotify's previous button goes back to one (-[SPTEsperantoPlayer
// skipToPreviousTrackWithOptions:track:], 9.2.0): with its restrictions overridden, as Spotify's own skip to a song in
// the queue sends them (skipToNextTrackWithOptions:track:loggingParams: sets overrideRestrictions), and no seek.
// Spotify rewinds its History to the song, the songs after it going back to come; the page's History keeps them
// (carryHistoryTo:replaying:).
- (void)replay:(SPTPlayerTrack *)track {
    id player = SGPlayerInstance();
    SEL skip = NSSelectorFromString(@"skipToPreviousTrackWithOptions:track:");
    Class optionsClass = NSClassFromString(@"SPTSkipPrevOptions");
    id options = [optionsClass new];
    ((void (*)(id, SEL, BOOL))objc_msgSend)(options, NSSelectorFromString(@"setOverrideRestrictions:"), YES);
    ((id (*)(id, SEL, id, id))objc_msgSend)(player, skip, options, track);
}

// The Music app asks before History goes (a confirmation with a Clear action, presented
// from the heading's button).
- (void)confirmClearHistoryFrom:(UIView *)source {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:nil
        message:SGL(@"settings.player.queue.clear_history.message", @"Hide the history shown on this page? Your Spotify history and upcoming songs won't change.")
        preferredStyle:UIAlertControllerStyleActionSheet];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:SGL(@"settings.player.queue.clear", @"Clear") style:UIAlertActionStyleDestructive
                                            handler:^(UIAlertAction *action) { [weakSelf clearHistory]; }]];
    [alert addAction:[UIAlertAction actionWithTitle:SGL(@"common.cancel", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    UIView *anchor = source.window ? source : self.view;
    alert.popoverPresentationController.sourceView = anchor;
    alert.popoverPresentationController.sourceRect = anchor.bounds;
    SGPresentDark(alert);
    [self presentViewController:alert animated:YES completion:nil];
}

// Filter the displayed history window; do not backfill it with older tracks or submit a queue to Spotify.
- (void)clearHistory {
    [self hideFromHistory:_history];
    // Before the song picked plays, the song still playing has not reached History yet: it is kept for when it does.
    if (_carry) _carry = _carryPhase == 0 ? queueTracks(_carryFrom ? @[_carryFrom] : @[], 1, YES) : @[];
    if (!_heldShow) [self showTracks:_tracks past:@[] current:_current dj:_displayedDJ];
}

@end

#pragma mark - the Music app's toggles

// The toggles over the Music app's queue, the way it draws its buttons: equal widths 13 pt
// apart, each a capsule. Off, the capsule is the label color at 0.08 with the glyph in the label color; on, the capsule is
// the label color at 0.45 with the glyph cut out of it, so the backdrop shows through.
// One the player cannot change (its state unknown to it) keeps the faint capsule and its glyph goes to 0.08, 0.15 under
// Increase Contrast. The glyph is the Callout font's, regular, at the medium scale, its text size capped at XXXL.
static const CGFloat kToggleGap = 13;
static const CGFloat kToggleOnAlpha = 0.45, kToggleOffAlpha = 0.08;
static const CGFloat kToggleDisabledGlyph = 0.08, kToggleDisabledGlyphContrast = 0.15;
// The list fades toward the progress bar under it. Not at its top: the toggles are held there, unfaded, and the rows go
// out of sight under them (placePins). Measured on the Music app's player (402 pt wide, 2026-11-26): its last row is still
// seen down to the bar, fading over about the last 16 pt; 24 here took the rows out of sight well over the bar.
static const CGFloat kListFadeTop = 0, kListFadeBottom = 16;

// AutoMix's glyph, drawn here in the Music app's way (its transitions button: two strokes crossing as one song blends
// into the next, the one coming in over the one going out, which is fainter). No SF Symbol draws it; a template image,
// so it takes the toggle's color and is cut out of the lit capsule like a symbol.
static const CGFloat kMixGlyphWidth = 17, kMixGlyphHeight = 12, kMixStroke = 2.2, kMixGoingAlpha = 0.55;

static UIImage *mixGlyph(void) {
    CGSize size = CGSizeMake(kMixGlyphWidth, kMixGlyphHeight);
    UIImage *image = [[[UIGraphicsImageRenderer alloc] initWithSize:size] imageWithActions:^(UIGraphicsImageRendererContext *context) {
        CGFloat inset = kMixStroke / 2, left = inset, right = size.width - inset, top = inset, bottom = size.height - inset;
        CGFloat mid = size.width / 2;
        // Each stroke leaves its end level and turns through the middle, an S on its side.
        UIBezierPath *going = [UIBezierPath bezierPath];
        [going moveToPoint:CGPointMake(left, top)];
        [going addCurveToPoint:CGPointMake(right, bottom) controlPoint1:CGPointMake(mid, top) controlPoint2:CGPointMake(mid, bottom)];
        UIBezierPath *coming = [UIBezierPath bezierPath];
        [coming moveToPoint:CGPointMake(left, bottom)];
        [coming addCurveToPoint:CGPointMake(right, top) controlPoint1:CGPointMake(mid, bottom) controlPoint2:CGPointMake(mid, top)];
        for (UIBezierPath *path in @[going, coming]) {
            path.lineWidth = kMixStroke;
            path.lineCapStyle = kCGLineCapRound;
        }
        [[UIColor colorWithWhite:0 alpha:kMixGoingAlpha] setStroke];
        [going stroke];
        // The one coming in is drawn over a gap cut in the one going out, so the two read apart where they cross.
        CGContextSetBlendMode(context.CGContext, kCGBlendModeClear);
        UIBezierPath *gap = [coming copy];
        gap.lineWidth = kMixStroke * 2;
        [gap stroke];
        CGContextSetBlendMode(context.CGContext, kCGBlendModeNormal);
        [UIColor.blackColor setStroke];
        [coming stroke];
    }];
    return [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

@interface SGRQueueToggle : UIControl
@property (nonatomic, copy) NSString *symbol;
// Drawn in place of a symbol (AutoMix's glyph); the symbol is then only a name for the drawing.
@property (nonatomic, strong) UIImage *drawnGlyph;
// A tap opens this menu instead of calling onTap (the sleep timer's).
@property (nonatomic, copy) UIMenu *(^menu)(void);
@property (nonatomic) BOOL on;
@property (nonatomic, copy) void (^onTap)(void);
- (void)setOn:(BOOL)on animated:(BOOL)animated;
@end

@implementation SGRQueueToggle {
    UIImageView *_plate;
    SGRGlyphView *_glyph;
    NSArray *_drawn;
}

- (instancetype)initWithSymbol:(NSString *)symbol title:(NSString *)title {
    if (!(self = [super initWithFrame:CGRectZero])) return nil;
    _symbol = [symbol copy];
    _plate = [UIImageView new];
    _plate.userInteractionEnabled = NO;
    UIFont *font = SGCategoryCappedFont(UIFontTextStyleCallout, UIFontWeightRegular, UIContentSizeCategoryExtraExtraExtraLarge);
    _glyph = [[SGRGlyphView alloc] initWithSymbol:symbol pointSize:font.pointSize weight:UIImageSymbolWeightRegular];
    _glyph.tintColor = SGRPrimary();
    [self addSubview:_plate];
    [self addSubview:_glyph];
    self.isAccessibilityElement = YES;
    self.accessibilityLabel = title;
    self.accessibilityTraits = UIAccessibilityTraitButton;
    self.showsLargeContentViewer = YES;
    self.largeContentTitle = title;
    self.largeContentImage = _glyph.image;
    [self addInteraction:[UILargeContentViewerInteraction new]];
    [self addTarget:self action:@selector(tapped) forControlEvents:UIControlEventTouchUpInside];
    return self;
}

- (void)tapped {
    if (self.onTap) self.onTap();
}

- (void)setSymbol:(NSString *)symbol {
    if ([symbol isEqualToString:_symbol]) return;
    _symbol = [symbol copy];
    [_glyph setSymbol:symbol animated:self.window != nil];
    self.largeContentImage = _glyph.image;
    [self setNeedsLayout];
}

- (void)setMenu:(UIMenu *(^)(void))menu {
    _menu = [menu copy];
    self.contextMenuInteractionEnabled = menu != nil;
    self.showsMenuAsPrimaryAction = menu != nil;
}

- (UIContextMenuConfiguration *)contextMenuInteraction:(UIContextMenuInteraction *)interaction
                        configurationForMenuAtLocation:(CGPoint)location {
    UIMenu *(^menu)(void) = self.menu;
    if (!menu) return nil;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil previewProvider:nil
                                                    actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggested) { return menu(); }];
}

- (void)setDrawnGlyph:(UIImage *)drawnGlyph {
    _drawnGlyph = drawnGlyph;
    _glyph.image = drawnGlyph;
    self.largeContentImage = drawnGlyph;
    _drawn = nil;
    [self setNeedsLayout];
}

- (void)setOn:(BOOL)on {
    [self setOn:on animated:NO];
}

- (void)setOn:(BOOL)on animated:(BOOL)animated {
    if (on == _on) return;
    _on = on;
    self.accessibilityTraits = UIAccessibilityTraitButton | (on ? UIAccessibilityTraitSelected : 0) | (self.enabled ? 0 : UIAccessibilityTraitNotEnabled);
    if (!animated || SGRReduceMotion() || !self.window) {
        [self setNeedsLayout];
        return;
    }
    [UIView transitionWithView:self duration:SGRCrossfade options:UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionAllowUserInteraction
                    animations:^{ [self setNeedsLayout]; [self layoutIfNeeded]; } completion:nil];
}

// Pressed, the toggle dims to 0.6 as the Music app's buttons do.
- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    CGFloat alpha = highlighted && self.enabled ? 0.6 : 1;
    SGRAnimate(highlighted ? SGRMotionRespond : SGRMotionFade, ^{ self.alpha = alpha; }, nil);
}

- (void)setEnabled:(BOOL)enabled {
    BOOL changed = enabled != self.enabled;
    [super setEnabled:enabled];
    self.accessibilityTraits = (self.accessibilityTraits & ~UIAccessibilityTraitNotEnabled) | (enabled ? 0 : UIAccessibilityTraitNotEnabled);
    if (!changed) return;
    if (!self.window || SGRReduceMotion()) {
        [self setNeedsLayout];
        return;
    }
    [UIView transitionWithView:self duration:SGRCrossfade options:UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionAllowUserInteraction
                    animations:^{ [self setNeedsLayout]; [self layoutIfNeeded]; } completion:nil];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    [self setNeedsLayout];
}

// The capsule as an image: its fill, and while on, the glyph's shape out of it.
- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect bounds = self.bounds;
    _plate.frame = bounds;
    [_glyph sizeToFit];
    _glyph.center = CGPointMake(CGRectGetMidX(bounds), CGRectGetMidY(bounds));
    BOOL on = _on && self.enabled;
    UIColor *label = SGRPrimary();
    _glyph.tintColor = on ? UIColor.clearColor
                     : self.enabled ? label
                     : [label colorWithAlphaComponent:SGRIncreaseContrast() ? kToggleDisabledGlyphContrast : kToggleDisabledGlyph];
    CGFloat alpha = on ? kToggleOnAlpha : kToggleOffAlpha;
    NSArray *drawn = @[NSStringFromCGSize(bounds.size), _symbol ?: @"", @(on), @(alpha), @(self.traitCollection.displayScale)];
    if ([drawn isEqual:_drawn] || bounds.size.width < 1 || bounds.size.height < 1) return;
    _drawn = drawn;
    UIImage *glyph = on ? [_glyph.image imageWithTintColor:UIColor.blackColor renderingMode:UIImageRenderingModeAlwaysOriginal] : nil;
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat formatForTraitCollection:self.traitCollection];
    _plate.image = [[[UIGraphicsImageRenderer alloc] initWithSize:bounds.size format:format] imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [[label colorWithAlphaComponent:alpha] setFill];
        [[UIBezierPath bezierPathWithRoundedRect:(CGRect){CGPointZero, bounds.size} cornerRadius:bounds.size.height / 2] fill];
        if (!glyph) return;
        // drawInRect:blendMode:alpha:, not drawInRect:, which draws in the normal mode whatever the context's is.
        CGSize size = glyph.size;
        [glyph drawInRect:CGRectMake((bounds.size.width - size.width) / 2, (bounds.size.height - size.height) / 2, size.width, size.height)
                blendMode:kCGBlendModeDestinationOut alpha:1];
    }];
}

@end

#pragma mark - the Music app's page

@interface SGRPlayerQueuePageController : UIViewController <SGPlayerStateObserver>
- (void)setHeadHeight:(CGFloat)height scrolled:(void (^)(CGFloat shift))scrolled;
- (void)pageVisibilityChanged;
@end

// Global AutoMix toggle state: reflects Spotify's own Playback transitions once read, so turning both Automix and
// Crossfade off in Spotify's Playback settings turns the queue's toggle off too.
static BOOL mixToggleActive(void) {
    if (!SGFlag(SGKeyAutoMix, NO)) return NO;
    SGTransitionSettings settings;
    if (!SGTransitionSettingsRead(&settings)) return YES;
    return settings.automix || (settings.crossfade && settings.milliseconds > 0);
}

@interface SGRQueuePageView : UIView
@property (nonatomic, copy) void (^visibilityChanged)(void);
@end

@implementation SGRQueuePageView
- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.visibilityChanged) self.visibilityChanged();
}

- (void)setHidden:(BOOL)hidden {
    BOOL changed = self.hidden != hidden;
    [super setHidden:hidden];
    if (changed && self.visibilityChanged) self.visibilityChanged();
}
@end

@implementation SGRPlayerQueuePageController {
    CGFloat _headHeight;
    void (^_scrolled)(CGFloat shift);
    SGRQueueToggle *_shuffle, *_repeat, *_sleep, *_mix;
    UIStackView *_toggles;
    UIView *_holder;
    CAGradientLayer *_fade;
    SGRPlayerQueueController *_list;
    BOOL _needsOptionsSync;
}

- (void)loadView {
    SGRQueuePageView *view = [SGRQueuePageView new];
    __weak typeof(self) weakSelf = self;
    view.visibilityChanged = ^{ [weakSelf pageVisibilityChanged]; };
    self.view = view;
}

- (void)pageVisibilityChanged {
    [_list updateQueueVisibility];
    if (queueViewIsVisible(self.viewIfLoaded)) [self syncOptionsIfNeeded];
    else _needsOptionsSync = YES;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.clearColor;
    self.view.accessibilityIdentifier = @"retrine.player.queue.page";
    _shuffle = [[SGRQueueToggle alloc] initWithSymbol:@"shuffle" title:SGL(@"settings.player.ipad.shuffle", @"Shuffle")];
    _shuffle.onTap = ^{
        SPTPlayerState *state = SGPlayerState();
        id<SPTPlayer> player = (id<SPTPlayer>)SGPlayer();
        if ([player respondsToSelector:@selector(setShufflingContext:)]) [player setShufflingContext:!state.options.shufflingContext];
    };
    _repeat = [[SGRQueueToggle alloc] initWithSymbol:@"repeat" title:SGL(@"settings.player.ipad.repeat", @"Repeat")];
    _repeat.onTap = ^{
        SGPlayerAdvanceRepeat((id<SPTPlayer>)SGPlayer(), SGPlayerState().options);
    };
    __weak typeof(self) weakSelf = self;
    // The Music app's third is Autoplay, which Spotify keeps in its core settings with no call an app's code can make
    // (player.autoplay, read and written only inside its Swift settings). In its place Retrine's own control of what plays
    // on: the sleep timer (Shared/Player/SleepTimer.h), on while one is set, its choices in a menu.
    _sleep = [[SGRQueueToggle alloc] initWithSymbol:@"moon.zzz" title:SGL(@"settings.player.queue.sleep", @"Sleep Timer")];
    _sleep.menu = ^UIMenu *{ return [weakSelf sleepMenu]; };
    // The Music app's fourth, its transitions button: AutoMix, the switch Mod Settings > AutoMix has.
    _mix = [[SGRQueueToggle alloc] initWithSymbol:@"automix" title:SGL(@"settings.automix.title", @"AutoMix")];
    _mix.drawnGlyph = mixGlyph();
    _mix.onTap = ^{
        BOOL on = !mixToggleActive();
        SGSetEnabled(SGKeyAutoMix, on);
        SGAutoMixApply(on);
        [weakSelf showOptions:YES];
    };
    _toggles = [[UIStackView alloc] initWithArrangedSubviews:@[_shuffle, _repeat, _sleep, _mix]];
    _toggles.axis = UILayoutConstraintAxisHorizontal;
    _toggles.distribution = UIStackViewDistributionFillEqually;
    _toggles.spacing = kToggleGap;
    _holder = [UIView new];
    _fade = [CAGradientLayer layer];
    _fade.colors = @[(id)UIColor.clearColor.CGColor, (id)UIColor.blackColor.CGColor, (id)UIColor.blackColor.CGColor, (id)UIColor.clearColor.CGColor];
    _holder.layer.mask = _fade;
    _list = [[SGRPlayerQueueController alloc] initMusicStyle];
    // The toggles ride in the list, under the room the player's thumbnail and title stand in.
    _list.controls = _toggles;
    _list.visibilityChanged = ^{ [weakSelf syncOptionsIfNeeded]; };
    _list.headHeight = _headHeight;
    _list.scrolled = _scrolled;
    [self addChildViewController:_list];
    [_holder addSubview:_list.view];
    [_list didMoveToParentViewController:self];
    [self.view addSubview:_holder];
    [self showOptions:NO];
    SGAddPlayerStateObserver(self);
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserver:self selector:@selector(transitionsChanged) name:SGTransitionSettingsDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(resumeOptions) name:UIApplicationDidBecomeActiveNotification object:nil];
}

- (void)resumeOptions {
    [self showOptions:NO];
}

- (void)syncOptionsIfNeeded {
    if (_needsOptionsSync) [self showOptions:NO];
}

- (void)viewIsAppearing:(BOOL)animated {
    [super viewIsAppearing:animated];
    [self syncOptionsIfNeeded];
}

- (void)transitionsChanged {
    [self showOptions:YES];
}

// The sleep timer's choices, the one set checked: the Live Activity's (Shared/LiveActivity), Off while one is set.
- (UIMenu *)sleepMenu {
    SGSleepTimerMode mode = SGSleepTimerCurrentMode();
    __weak typeof(self) weakSelf = self;
    UIAction *(^choice)(NSString *, SGSleepTimerMode, NSTimeInterval, BOOL) = ^UIAction *(NSString *title, SGSleepTimerMode set, NSTimeInterval seconds, BOOL on) {
        UIAction *action = [UIAction actionWithTitle:title image:nil identifier:nil handler:^(UIAction *a) {
            SGSetSleepTimer(set, seconds);
            [weakSelf showOptions:YES];
        }];
        action.state = on ? UIMenuElementStateOn : UIMenuElementStateOff;
        return action;
    };
    NSMutableArray<UIMenuElement *> *times = [NSMutableArray array];
    for (NSNumber *minutes in @[@15, @30, @45, @60]) {
        NSString *title = [NSString stringWithFormat:SGL(@"settings.player.queue.sleep.minutes", @"%ld min"), (long)minutes.integerValue];
        [times addObject:choice(title, SGSleepTimerAtTime, minutes.integerValue * 60, NO)];
    }
    NSArray<UIMenuElement *> *ends = @[
        choice(SGL(@"settings.player.queue.sleep.track", @"End of Song"), SGSleepTimerEndOfTrack, 0, mode == SGSleepTimerEndOfTrack),
        choice(SGL(@"settings.player.queue.sleep.album", @"End of Album or Playlist"), SGSleepTimerEndOfAlbum, 0, mode == SGSleepTimerEndOfAlbum),
    ];
    NSMutableArray<UIMenuElement *> *children = [NSMutableArray array];
    if (mode != SGSleepTimerOff) {
        UIAction *off = choice(SGL(@"common.off", @"Off"), SGSleepTimerOff, 0, NO);
        off.attributes = UIMenuElementAttributesDestructive;
        [children addObject:[UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[off]]];
    }
    [children addObject:[UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:ends]];
    [children addObject:[UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:times]];
    NSString *title = SGL(@"settings.player.queue.sleep", @"Sleep Timer");
    NSDate *end = SGSleepTimerEnd();
    if (mode == SGSleepTimerAtTime && end) {
        NSDateComponentsFormatter *left = [NSDateComponentsFormatter new];
        left.allowedUnits = NSCalendarUnitHour | NSCalendarUnitMinute;
        left.unitsStyle = NSDateComponentsFormatterUnitsStyleAbbreviated;
        NSString *remaining = [left stringFromTimeInterval:MAX(60, end.timeIntervalSinceNow)];
        if (remaining) title = [NSString stringWithFormat:SGL(@"settings.player.queue.sleep.left", @"Sleep Timer, %@ left"), remaining];
    }
    return [UIMenu menuWithTitle:title children:children];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self syncOptionsIfNeeded];
    CGRect bounds = self.view.bounds;
    CGRect list = bounds;
    if (!CGRectEqualToRect(_holder.frame, list)) _holder.frame = list;
    _list.view.frame = _holder.bounds;
    CGFloat height = MAX(1, list.size.height);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _fade.frame = _holder.bounds;
    _fade.locations = @[@0, @(MIN(0.5, kListFadeTop / height)), @(MAX(0.5, 1 - kListFadeBottom / height)), @1];
    [CATransaction commit];
}

// Whether the player's restrictions say no to `name` (-[SPTPlayerRestrictions disallowTogglingShuffle] and the like,
// BOOL properties, 9.2.0), read from the state Spotify reported. Radio and autoplay publish shuffle and repeat ones that
// Shared/AdBlock/RadioModes.m lifts when it is on; with them up, Spotify drops the command, so the toggle is dimmed.
static BOOL restricted(SPTPlayerState *state, NSString *name) {
    id restrictions = queueValue(state, @"restrictions");
    SEL selector = NSSelectorFromString(name);
    if (![restrictions respondsToSelector:selector]) return NO;
    return ((BOOL (*)(id, SEL))objc_msgSend)(restrictions, selector);
}

// Shuffle and repeat as the player reports them, repeat with its 1 while it repeats the song; AutoMix as its switch is,
// only for an account that has it. Dimmed with nothing to play, or where Spotify does not allow the change, the way the
// Music app dims a toggle it cannot use.
- (void)showOptions:(BOOL)animated {
    if (!queueViewIsVisible(self.viewIfLoaded)) {
        _needsOptionsSync = YES;
        return;
    }
    _needsOptionsSync = NO;
    SPTPlayerState *state = SGPlayerState();
    SPTPlayerOptions *options = state.options;
    BOOL playable = state.track != nil, track = options.repeatingTrack, context = options.repeatingContext;
    animated = animated && self.view.window;
    [_shuffle setOn:options.shufflingContext animated:animated];
    [_repeat setOn:track || context animated:animated];
    _repeat.symbol = track ? @"repeat.1" : @"repeat";
    NSString *on = SGL(@"common.on", @"On"), *off = SGL(@"common.off", @"Off");
    _shuffle.accessibilityValue = options.shufflingContext ? on : off;
    _repeat.accessibilityValue = track ? SGL(@"settings.player.ipad.repeat.one", @"One") : context ? SGL(@"settings.player.ipad.repeat.all", @"All") : off;
    BOOL sleeping = SGSleepTimerCurrentMode() != SGSleepTimerOff;
    [_sleep setOn:sleeping animated:animated];
    _sleep.accessibilityValue = sleeping ? on : off;
    BOOL mix = mixToggleActive();
    [_mix setOn:mix animated:animated];
    _mix.accessibilityValue = mix ? on : off;
    BOOL mixShown = SGAutoMixAccountAllows();
    if (_mix.hidden == mixShown) _mix.hidden = !mixShown;
    BOOL shuffles = playable && !restricted(state, @"disallowTogglingShuffle");
    // Repeat goes off, then the context, then the song: usable while any step of it is.
    BOOL repeats = playable && !(restricted(state, @"disallowTogglingRepeatContext") && restricted(state, @"disallowTogglingRepeatTrack"));
    if (_shuffle.enabled != shuffles) _shuffle.enabled = shuffles;
    if (_repeat.enabled != repeats) _repeat.enabled = repeats;
}

- (void)playerStateDidChange:(SPTPlayerState *)state {
    [self showOptions:YES];
}

// Repeat is not among what a change is reported for: every report is looked at.
- (void)playerStateDidReport:(SPTPlayerState *)state {
    [self showOptions:YES];
}

- (void)setHeadHeight:(CGFloat)height scrolled:(void (^)(CGFloat shift))scrolled {
    _headHeight = height;
    _scrolled = [scrolled copy];
    if (!self.isViewLoaded) return;
    _list.scrolled = _scrolled;
    _list.headHeight = height;
    // The page opens, or turns from the lines, at rest: the thumbnail and title over the toggles where they were placed.
    [_list goToRest];
}

@end

UIViewController *SGRPlayerQueuePage(void) {
    return [SGRPlayerQueuePageController new];
}

void SGRPlayerQueuePageConfigure(UIViewController *page, CGFloat headHeight, void (^scrolled)(CGFloat shift)) {
    if ([page isKindOfClass:SGRPlayerQueuePageController.class]) [(SGRPlayerQueuePageController *)page setHeadHeight:headHeight scrolled:scrolled];
}

void SGRPlayerQueueVisibilityChanged(UIViewController *queue) {
    if (!queue.isViewLoaded) return;
    if ([queue isKindOfClass:SGRPlayerQueuePageController.class]) [(SGRPlayerQueuePageController *)queue pageVisibilityChanged];
    else if ([queue isKindOfClass:SGRPlayerQueueController.class]) [(SGRPlayerQueueController *)queue tableVisibilityChanged];
}

#pragma mark - opening it

NSNotificationName const SGRQueueSheetPlacedNotification = @"SGRQueueSheetPlaced";

@interface SGRQueueSheet : UINavigationController
@end
@implementation SGRQueueSheet
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (!self.isBeingDismissed)
        [NSNotificationCenter.defaultCenter postNotificationName:SGRQueueSheetPlacedNotification object:self.view];
}
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [NSNotificationCenter.defaultCenter postNotificationName:SGRQueueSheetPlacedNotification object:self.view];
}
- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [NSNotificationCenter.defaultCenter postNotificationName:SGRQueueSheetPlacedNotification object:nil];
}
@end

// The controller on top in `from`'s window, through whatever is presented over it; the key window's without one.
static UIViewController *topIn(UIView *from) {
    UIViewController *top = from.window.rootViewController;
    if (!top) return SGTopController();
    while (top.presentedViewController && !top.presentedViewController.isBeingDismissed) top = top.presentedViewController;
    return top;
}

UIViewController *SGRPlayerQueueList(void) {
    SGRPlayerQueueController *list = [SGRPlayerQueueController new];
    list.embedded = YES;
    return list;
}

void SGRPlayerShowQueue(UIView *from, BOOL fromBar) {
    SGRPlayerQueueController *list = [SGRPlayerQueueController new];
    list.fromBar = fromBar;
    UINavigationController *navigation = [[SGRQueueSheet alloc] initWithRootViewController:list];
    navigation.modalPresentationStyle = UIModalPresentationPageSheet;
    SGPresentDark(navigation);
    UISheetPresentationController *sheet = navigation.sheetPresentationController;
    sheet.detents = @[UISheetPresentationControllerDetent.mediumDetent, UISheetPresentationControllerDetent.largeDetent];
    sheet.prefersGrabberVisible = YES;
    sheet.prefersEdgeAttachedInCompactHeight = YES;
    sheet.prefersScrollingExpandsWhenScrolledToEdge = YES;
    // Picked from the system menu, which is still going away: the sheet waits for it, as the sound panel does.
    __weak UIView *weakFrom = from;
    __block int tries = 0;
    __block void (^present)(void);
    present = ^{
        UIViewController *top = topIn(weakFrom);
        if ((top.isBeingDismissed || top.isBeingPresented || top.transitionCoordinator) && ++tries < 20) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.05 * NSEC_PER_SEC)), dispatch_get_main_queue(), present);
            return;
        }
        present = nil;
        if (!top) return;
        if ([top isKindOfClass:UINavigationController.class]
            && [((UINavigationController *)top).viewControllers.firstObject isKindOfClass:SGRPlayerQueueController.class]) return;
        [top presentViewController:navigation animated:YES completion:nil];
    };
    dispatch_async(dispatch_get_main_queue(), present);
}
