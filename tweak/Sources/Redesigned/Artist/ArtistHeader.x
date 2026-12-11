// Artist redesign: the header the playlist and album pages have. The photo runs full bleed across the top
// of the page and dissolves into the page's color; the name and the monthly listeners are centered on the
// bottom of that dissolve; and under them one row -- shuffle, a white Play capsule, and Follow.
//
// Tree (trees/clean/artist/01.txt:37-170). The header is TemplateKit's HeaderContainer, 568pt, the first view
// of the page's stack, holding an element view that holds the ImageHeaderView:
//
//     UIView 402x424 clips                    the photo (Components.Header.UI.ArtworkImage) and a gradient
//     UIView {16, 334}                        the name, Encore.AdaptiveTitle, 45pt
//     ImageHeaderView.VerifiedBadge           "Verified by Spotify"
//     Components.Header.UI.Metadata           "58,4M monthly listeners"
//     UIStackView {4, 456} 394x48             explore, Follow (Curation.FollowButtonElementKit.FollowButton,
//                                             a text button), more, Components.UI.ShuffleButton, and
//                                             header-play-button
//     UIStackView {0, 504} 402x64             Components.UI.ArtistHeadline, "Pre-save the upcoming album"
//     HeaderForegroundView                    the 100pt navigation bar with the name, shown collapsed
//
// Scrolled (02.txt:26-30), the container keeps its 568pt and scrolls away with the page, while the element
// view slides down inside it and the ImageHeaderView shrinks to the 100pt bar, pinned at the top of the
// screen. So the photo and the redesign's text are the container's, not the ImageHeaderView's: in the header
// view they would be pinned at the top with it. The bar stays Spotify's, drawing the name once the page is
// scrolled, with its gradient masked out as the album's is.
//
// Everything else of the ImageHeaderView is drawn by nothing (an empty mask) and takes no touches: the badge,
// Explore, and the headline go with it -- the headline's pre-save is also the list's own Release Countdown
// section. The Kit's SGRHeaderInfo reads the name and the listeners off Spotify's concealed labels and draws
// and fires Spotify's shuffle, play and Follow, Follow as a glyph from the collection (ArtistFollow.x). More stays in Spotify's row, where the row needs it (ArtistField.x), and the Kit's pinned ⋯
// (SGRPinnedMore) draws and fires it from the top trailing corner of the page, level with the back button.
#import "Redesigned/Kit/SGRMotionBudget.h"
#ifndef SG_ARTIST_HEADER_ARTWORK_TEST
#import <objc/runtime.h>
#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Redesigned/Kit/SGRCoverRead.h"
#import "Redesigned/Kit/SGRHeroVeil.h"
#import "Shared/AnimatedArtwork/AnimatedArtwork.h"
#import "Shared/Navigation/Links.h"
#import "Redesigned/Album/Album.h"
#import "Artist.h"
#import "ArtistArtwork.h"
#import "ArtistLogoBinding.h"
#import "ArtistShuffleHold.h"

// A picture shorter than this is one mid load.
static const CGFloat kMinHero = 120;
// How far at most the photo starts above the header's container, under the status bar.
static const CGFloat kTopOverscanMax = 36;
// Full-width artwork dissolve band and gap before the name/logo (matches AlbumHeader.x's full-bleed layout).
static const CGFloat kFullBleedFade = 32, kArtworkTitleGap = 8;
// On wide/landscape windows, cap artwork height to a share of the page so name, actions and list stay reachable.
static const CGFloat kMaxHeroPageShare = 0.60;
// The collapsed ImageHeaderView, Spotify's navigation bar; the text fades out over the last kFade before it.
static const CGFloat kBar = 100, kFade = 150;

static char kInfoKey, kHeroKey, kContainerHeightKey, kRowWatchedKey, kSizeKey, kTabsShiftKey, kHeaderShiftKey;
static char kTitleKey, kMetaKey, kShuffleKey, kPlayKey, kFollowKey, kArtworkKey, kBarKey, kMoreKey, kMoreButtonKey;
static char kPageHeaderKey;

@interface SGRArtistHeaderReference : NSObject
@property (nonatomic, weak) UIView *header;
@property (nonatomic, copy) NSString *artist;   // what the last pass found, for SGRArtistPageArtistDidChange
@end
@implementation SGRArtistHeaderReference @end

@interface SGRArtistTabsShift : NSObject
@property (nonatomic, weak) UIView *owner;
@property (nonatomic, weak) UIView *tabs;
@property (nonatomic, weak) UIView *container;
@property (nonatomic, weak) SGRHeaderInfo *info;
@property (nonatomic) BOOL active;
- (void)restoreTabs;
- (void)teardown;
@end
@implementation SGRArtistTabsShift
- (void)restoreTabs {
    UIView *tabs = _tabs;
    BOOL active = _active;
    _tabs = nil;
    _active = NO;
    if (active && tabs && !CGAffineTransformIsIdentity(tabs.transform)) tabs.transform = CGAffineTransformIdentity;
}
- (void)teardown {
    [self restoreTabs];
    UIView *container = _container;
    SGRHeaderInfo *info = _info;
    _owner = nil;
    _container = nil;
    _info = nil;
    if (info && info.superview && info.superview != container) [info removeFromSuperview];
}
- (void)dealloc {
    UIView *tabs = _active ? _tabs : nil;
    UIView *container = _container;
    SGRHeaderInfo *info = _info;
    if (!tabs && !info) return;
    void (^clean)(void) = ^{
        if (tabs && !CGAffineTransformIsIdentity(tabs.transform)) tabs.transform = CGAffineTransformIdentity;
        if (info && info.superview && info.superview != container) [info removeFromSuperview];
    };
    if (NSThread.isMainThread) clean();
    else dispatch_async(dispatch_get_main_queue(), clean);
}
@end

#pragma mark - Spotify's views

static void setFrame(UIView *view, CGRect frame, BOOL withoutAnimation) {
    if (!view || CGRectIsEmpty(frame)) return;
    void (^apply)(void) = ^{
        if (!CGAffineTransformIsIdentity(view.transform)) view.transform = CGAffineTransformIdentity;
        if (!CGRectEqualToRect(view.frame, frame)) view.frame = frame;
    };
    if (withoutAnimation) [UIView performWithoutAnimation:apply];
    else apply();
}

static char kLogoBindingKey;

// The TemplateKit container the header sits in, which scrolls with the page.
static UIView *containerOf(UIView *header) {
    for (UIView *v = header.superview; v; v = v.superview) {
        if (SGClassNamed(v.class, @"HeaderContainer")) return v;
    }
    return nil;
}

static UIView *tabsViewIn(UIView *stack) {
    for (UIView *v in stack.subviews) {
        if ([v.accessibilityIdentifier isEqualToString:@"PCFFTabLayoutViewController.tabsViewAccessibilityID"]) return v;
    }
    return nil;
}

// Host SGRHeaderInfo in the enclosing stack when the tabs sibling is present so controls pushed below
// HeaderContainer's native bounds remain inside their superview's bounds and hit-testable.
static UIView *infoHostOf(UIView *container, UIView *tabs) {
    return tabs ? container.superview : container;
}

static void mountInfo(SGRHeaderInfo *info, UIView *container, UIView *host, UIView *tabs) {
    if (!info || !host) return;
    if (info.superview != host) {
        if (tabs && [host.subviews indexOfObjectIdenticalTo:container] < [host.subviews indexOfObjectIdenticalTo:tabs])
            [host insertSubview:info belowSubview:tabs];
        else [host addSubview:info];
    } else if (tabs) {
        NSUInteger infoIdx = [host.subviews indexOfObjectIdenticalTo:info];
        NSUInteger containerIdx = [host.subviews indexOfObjectIdenticalTo:container];
        NSUInteger tabsIdx = [host.subviews indexOfObjectIdenticalTo:tabs];
        if (containerIdx < tabsIdx && (infoIdx < containerIdx || infoIdx > tabsIdx))
            [host insertSubview:info belowSubview:tabs];
    }
}

static void placeInfo(SGRHeaderInfo *info, UIView *container, UIView *host, UIView *tabs,
                      CGFloat width, CGFloat height, CGFloat offsetY, BOOL withoutAnimation) {
    mountInfo(info, container, host, tabs);
    CGPoint origin = host == container ? CGPointZero : container.frame.origin;
    setFrame(info, CGRectMake(origin.x, origin.y + offsetY, width, height), withoutAnimation);
}

static SGRArtistTabsShift *tabsShiftState(UIView *header, UIView *container, SGRHeaderInfo *info) {
    SGRArtistTabsShift *previous = objc_getAssociatedObject(header, &kHeaderShiftKey);
    SGRArtistTabsShift *state = container ? objc_getAssociatedObject(container, &kTabsShiftKey) : nil;
    if (previous && previous != state && previous.owner == header) [previous teardown];
    if (!container) {
        objc_setAssociatedObject(header, &kHeaderShiftKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return nil;
    }
    if (!state) {
        state = [SGRArtistTabsShift new];
        objc_setAssociatedObject(container, &kTabsShiftKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    state.owner = header;
    state.container = container;
    if (info) state.info = info;
    if (previous != state) objc_setAssociatedObject(header, &kHeaderShiftKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return state;
}

static void setTabsShift(SGRArtistTabsShift *state, UIView *tabs, CGFloat shift) {
    if (!state) return;
    if (state.tabs && state.tabs != tabs) [state restoreTabs];
    if (!tabs || shift <= 0) {
        [state restoreTabs];
        return;
    }
    state.tabs = tabs;
    state.active = YES;
    CGAffineTransform move = CGAffineTransformMakeTranslation(0, shift);
    if (!CGAffineTransformEqualToTransform(tabs.transform, move)) tabs.transform = move;
}

static void teardownShift(UIView *header, UIView *container) {
    SGRArtistTabsShift *previous = objc_getAssociatedObject(header, &kHeaderShiftKey);
    SGRArtistTabsShift *state = container ? objc_getAssociatedObject(container, &kTabsShiftKey) : nil;
    if (previous && previous.owner == header) [previous teardown];
    if (state && state != previous && (!state.owner || state.owner == header)) [state teardown];
    objc_setAssociatedObject(header, &kHeaderShiftKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (container && (!state || !state.owner)) objc_setAssociatedObject(container, &kTabsShiftKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

#pragma mark - the photo, full bleed

// The rest-sized photo and motion share the stretching surface and its bottom mask.
@interface SGRArtistHero : SGRStretchHero
@property (nonatomic, readonly) UIImageView *picture;
@property (nonatomic, copy) UIColor *fieldColor;
// When compact height caps the hero shorter than its width (e.g. landscape), fit the 1:1 artwork
// to the hero's height so centered aspect-fill does not crop out the lower quarter.
@property (nonatomic) BOOL fitHeight;
// Vertical collapse offset matching SGRHeaderInfo and tabs so hero stays above the title/logo during collapse.
@property (nonatomic) CGFloat collapseOffset;
// The photo in Spotify's artwork view, and every photo it puts there afterward: the hero keeps itself
// right, rather than being handed a picture on each of the header's passes and staying empty between them.
// The same view again only re-reads it.
- (void)followArtwork:(UIImageView *)source;
- (void)updateAppleArtwork:(UIView *)header name:(NSString *)name;
// The scroll veil over the photo (Kit/SGRHeroVeil.h); nil while it is off.
@property (nonatomic, readonly) SGRHeroVeil *veil;
@end

static BOOL roundPlay(void) {
    static BOOL on;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ on = SGFlag(SGRKeyArtistRoundPlay, NO); });
    return on;
}

#pragma mark - the picture-aware photo

// The picture-aware photo (SGRKeyArtistAdaptivePhoto): the photo shown is drawn as it always is, and read once
// (Kit/SGRCoverRead.h, SGRPhotoRead) for the page's colour, which goes to the page's field in place of the palette's
// (SGRPhotoPageColor, against the field's own palette colour for the same photo) once both are in. Off, nothing is read.
static BOOL adaptivePhotoOn(void) {
    static BOOL on;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ on = SGFlag(SGRKeyArtistAdaptivePhoto, NO); });
    return on;
}

// ArtistField.x: the colour picked for the page, in place of the palette's (nil gives the palette's back), and the
// palette's colour for the photo the field was last given, nil until it has been read.
extern void SGRArtistSetPhotoColor(UIView *view, UIColor *color);
extern UIColor *SGRArtistPaletteColor(UIView *view);
#endif

@implementation SGRArtistHero
#ifndef SG_ARTIST_HEADER_ARTWORK_TEST
{
    __weak UIImageView *_artwork;
    UIView *_stage;
    UIImage *_applePhoto;
    NSString *_artistIdentity;
    SGRArtistArtworkRequest *_request;
    SGRArtistMotionView *_motion;
    // The picture-aware photo, on with its setting only; neither is used otherwise.
    BOOL _adaptive;
    UIImage *_photoImage;              // the photo read, or being read
    SGRPhotoReading *_photoReading;    // its reading, nil until it is in
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.userInteractionEnabled = NO;
    self.accessibilityElementsHidden = YES;
    self.clipsToBounds = YES;

    _stage = [[UIView alloc] initWithFrame:self.restBounds];
    [self.content addSubview:_stage];
    _picture = [[UIImageView alloc] initWithFrame:_stage.bounds];
    _picture.contentMode = UIViewContentModeScaleAspectFill;
    _picture.clipsToBounds = YES;
    [_stage addSubview:_picture];
    _request = [SGRArtistArtworkRequest new];
    _motion = [[SGRArtistMotionView alloc] initWithFrame:_stage.bounds];
    [_stage addSubview:_motion];
    if (SGRHeroScrollVeilOn()) {
        _veil = [[SGRHeroVeil alloc] initWithHero:self];
        _veil.stretchesItself = YES;
        _veil.surface = _stage;
        _veil.art = @[_picture.layer, _motion.layer];
    }
    _adaptive = adaptivePhotoOn();
    self.fieldColor = SGRNeutralField();
    // The color is read off the main thread, so it can land after the last layout pass of the page.
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(sgr_fieldColorDidChange)
                                               name:SGRFieldColorDidChangeNotification object:nil];
    // The picture-aware colour waits on the field's palette for the same photo, which can land after the read.
    if (_adaptive)
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(sgr_showPhotoColor)
                                                   name:SGRFieldPaletteDidChangeNotification object:nil];
    return self;
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)sgr_fieldColorDidChange {
    if (self.superview) self.fieldColor = SGRArtistFieldColor(self);
}

- (void)setFieldColor:(UIColor *)color {
    if (!color || [_fieldColor isEqual:color]) return;
    _fieldColor = [color copy];
    _veil.color = color;
}

- (void)setFitHeight:(BOOL)fitHeight {
    if (_fitHeight == fitHeight) return;
    _fitHeight = fitHeight;
    [self setNeedsLayout];
}

- (void)setCollapseOffset:(CGFloat)collapseOffset {
    if (_collapseOffset == collapseOffset) return;
    _collapseOffset = collapseOffset;
    [self sgr_place];
}

- (void)sgr_place {
    if (!self.superview || self.restHeight <= 0) return;
    CGFloat pull = self.pull;
    CGFloat offset = pull > 0 ? 0 : _collapseOffset;
    CGRect frame = CGRectMake(0, -pull - self.topOverhang + offset,
                              self.superview.bounds.size.width, self.restHeight + pull);
    if (!CGRectEqualToRect(self.frame, frame)) self.frame = frame;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect bounds = self.restBounds;
    CGRect media = bounds;
    if (_fitHeight && bounds.size.width > bounds.size.height && bounds.size.height > 0) {
        CGFloat side = bounds.size.height;
        media = CGRectMake(round((bounds.size.width - side) / 2), 0, side, side);
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [_veil artWillLayOut];
    _stage.frame = bounds;
    _picture.frame = media;
    _motion.frame = media;
    [_veil artDidLayOut];
    [CATransaction commit];
}

- (void)followArtwork:(UIImageView *)source {
    if (!source) return;
    if (_artwork == source) {
        [self takeArtwork:source late:NO];
        return;
    }
    _artwork = source;
    [self takeArtwork:source late:NO];
    __weak SGRArtistHero *weakSelf = self;
    SGRObserveImage(source, ^(UIImageView *view) { [weakSelf takeArtwork:view late:YES]; });
}

// `late` is a photo that arrived after the header had laid out -- the artist opened for the first time,
// whose picture is still being fetched while the page is already on screen (issue #52). The log line says
// once that the watch, and not one of the header's passes, is what filled the hero.
- (void)takeArtwork:(UIImageView *)source late:(BOOL)late {
    if (_artwork && source != _artwork) return;
    UIImage *image = _applePhoto ?: source.image;
    if (!image || _picture.image == image) return;
    [self sgr_showPhoto:image];
    static BOOL logged;
    if (late && !logged) {
        logged = YES;
        SGLog(@"redesign artist: the photo landed after the header had laid out; the hero took it");
    }
}

// The photo shown, the page's field taking its colour from it, and read while the photo is picture-aware.
- (void)sgr_showPhoto:(UIImage *)image {
    _picture.image = image;
    if (image) SGRArtistSetArtwork(self, image);
    if (_adaptive) [self sgr_readPhoto:image];
}

// The photo read; until its reading and the field's palette colour for it are both in, the field shows the palette's
// colour, as it does for a photo that cannot be read. The reading is taken only while the hero still shows its photo.
- (void)sgr_readPhoto:(UIImage *)image {
    if (image == _photoImage) return;
    _photoImage = image;
    _photoReading = nil;
    SGRArtistSetPhotoColor(self, nil);
    __weak SGRArtistHero *weakSelf = self;
    SGRPhotoRead(image, ^(SGRPhotoReading *read) {
        SGRArtistHero *hero = weakSelf;
        if (!hero || hero->_picture.image != image) return;
        hero->_photoReading = read;
        [hero sgr_showPhotoColor];
    });
}

- (void)sgr_showPhotoColor {
    UIColor *palette = SGRArtistPaletteColor(self);
    if (_photoReading && palette) SGRArtistSetPhotoColor(self, SGRPhotoPageColor(_photoReading, palette));
}

#endif
- (void)updateAppleArtwork:(UIView *)header name:(NSString *)name {
    BOOL photo = SGHidden(SGRKeyArtistApplePhoto);
    BOOL motion = SGEnabled(SGRKeyArtistMotion) && SGMotionAppleMusicOn();
    if (!photo && !motion) return;
    UIView *more = SGRFindByIdentifier(header, @"Components.UI.ContextMenuButton*", &kMoreKey);
    NSString *identity = more.accessibilityIdentifier;
    // A generic identifier is not a page identity.
    if (![identity hasPrefix:@"Components.UI.ContextMenuButton-"]) identity = nil;
    if (!identity) return; // a transient missing button must not erase displayed artwork
    if (![_artistIdentity isEqual:identity]) {
        _artistIdentity = [identity copy];
        _applePhoto = nil;
        [_motion showFile:nil];
        [self sgr_showPhoto:_artwork.image];
    }
    static NSMutableSet<NSString *> *logged;
    NSString *gateKey = [NSString stringWithFormat:@"%@-%@", name, identity ?: @"missing-identity"];
    if (SGLogFirst(&logged, gateKey))
        SGLog(@"artist artwork: %@: identity=%@ photoSetting=%d motionSetting=%d AppleMusicSource=%d LowPowerOrHeat=%d ReduceMotion=%d autoplay=%d LowDataDownloads=%@",
            name, identity ?: @"missing; refuse", SGHidden(SGRKeyArtistApplePhoto), SGEnabled(SGRKeyArtistMotion),
            SGMotionAppleMusicOn(), SGRMotionHeldForPowerOrHeat(), SGRReduceMotion(),
            UIAccessibilityIsVideoAutoplayEnabled(), SGFlag(SGKeyMotionLowData, NO) ? @"allowed" : @"blocked on constrained networks");
    __weak SGRArtistHero *weakSelf = self;
    void (^apply)(UIImage *, NSURL *) = ^(UIImage *photo, NSURL *file) {
        SGRArtistHero *hero = weakSelf;
        if (!hero) return;
        hero->_applePhoto = photo;
        [hero takeArtwork:hero->_artwork late:NO];
        [hero->_motion showFile:file];
    };
    [_request applyPendingResultForIdentity:identity apply:apply];
    if (![_request needsReleaseEvidenceForIdentity:identity]) return;
    UIView *page = SGRArtistPageOf(header);
    NSArray<NSString *> *titles = SGRArtistReleaseTitles(page);
    __weak UIView *weakHeader = header, *weakPage = page;
    [_request updateIdentity:identity name:name titles:titles photo:photo
        motion:motion currentIdentity:^NSString *{
            if (!weakHeader || SGRArtistPageOf(weakHeader) != weakPage) return nil;
            NSString *live = SGRFindByIdentifier(weakHeader, @"Components.UI.ContextMenuButton*", &kMoreKey).accessibilityIdentifier;
            return [live hasPrefix:@"Components.UI.ContextMenuButton-"] ? live : nil;
        } apply:apply];
}

@end

#ifndef SG_ARTIST_HEADER_ARTWORK_TEST
// The dissolve follows the resting container and the measured title, not the stretched photo.
static void applyHero(UIView *container, UIView *artwork, CGFloat bottom, CGFloat collapseOffset, BOOL fitHeight, UIColor *fieldColor) {
    SGRArtistHero *hero = objc_getAssociatedObject(container, &kHeroKey);
    if (!hero) {
        hero = [[SGRArtistHero alloc] initWithFrame:CGRectZero];
        objc_setAssociatedObject(container, &kHeroKey, hero, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (hero.superview != container) [container insertSubview:hero atIndex:0];
    else if (container.subviews.firstObject != hero) [container sendSubviewToBack:hero];

    // The photo also reaches under the status bar, up to kTopOverscanMax above the container; its bottom stays where
    // it was, so nothing new covers the list.
    CGFloat overhang = container.window ? MIN(kTopOverscanMax, MAX(0, container.window.safeAreaInsets.top)) : 0;
    CGFloat visible = MAX(kMinHero, round(bottom));
    CGFloat target = visible + overhang;
    CGFloat dissolve = MIN(kFullBleedFade, MAX(1, round(visible * SGRStretchHeroDissolve)));
    if (hero.restHeight != target) {
        hero.restHeight = target;
        [hero setNeedsLayout];
    }
    if (hero.topOverhang != overhang) {
        hero.topOverhang = overhang;
        [hero setNeedsLayout];
    }
    if (hero.dissolveHeight != dissolve) hero.dissolveHeight = dissolve;
    hero.collapseOffset = collapseOffset;
    hero.fitHeight = fitHeight;
    [hero sgr_place];
    hero.fieldColor = fieldColor;
    [hero followArtwork:SGRHeaderArtworkIn(artwork)];
}

#pragma mark - the header's pass

static void applyHeader(UIView *header, BOOL full);
static void applyContent(UIView *header, UIView *container, SGRHeaderInfo *info, NSString *name, UIView *listeners, UIColor *fieldColor);

// Spotify's navigation bar, the one part of the header kept: collapsed, it is where the name is. Its gradient
// is a flat dark band over the field, as the album's was (Album/AlbumHeader.x); the soft top edge every
// redesigned page has keeps the name legible instead.
static UIView *keepBar(UIView *header) {
    UIView *foreground = nil;
    for (UIView *sub in header.subviews) {
        if (SGClassNamed(sub.class, @"HeaderForegroundView")) foreground = sub;
    }
    if (foreground && !objc_getAssociatedObject(header, &kBarKey)) {
        SGForEachView(foreground, ^(UIView *v) {
            if (SGClassNamed(v.class, @"GradientView") && !v.layer.mask) v.layer.mask = [CALayer layer];
        });
        objc_setAssociatedObject(header, &kBarKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return foreground;
}

NSString *SGRArtistPageArtist(UIView *page, NSString **name) {
    UIView *header = ((SGRArtistHeaderReference *)objc_getAssociatedObject(page, &kPageHeaderKey)).header;
    if (!page || !header || SGRArtistPageOf(header) != page) return nil;
    UIView *more = SGRFindByIdentifier(header, @"Components.UI.ContextMenuButton*", &kMoreKey);
    if (name) *name = SGRFirstLabelText(SGRFindByIdentifier(header, @"Encore.AdaptiveTitle", &kTitleKey)) ?: SGRFirstLabelText(keepBar(header));
    return SGRArtistURI(page, more.accessibilityIdentifier);
}

// `full` NO is the header's own pass: a step of the collapse (its height changed, its width did not) then only
// moves and fades, unless the name or the listeners changed; any other pass and the row's take everything again.
static void applyHeader(UIView *header, BOOL full) {
    CGSize size = header.bounds.size;
    NSValue *last = objc_getAssociatedObject(header, &kSizeKey);
    if (!full) full = !last || last.CGSizeValue.width != size.width || last.CGSizeValue.height == size.height;
    UIView *container = containerOf(header);
    UIView *artwork = SGRFindByIdentifier(header, @"Components.Header.UI.ArtworkImage", &kArtworkKey);
    if (!container || !artwork || !SGRArtistPageOf(container)) {
        teardownShift(header, container);
        [(SGRArtistLogoBinding *)objc_getAssociatedObject(header, &kLogoBindingKey) detach];
        return;
    }
    UIView *page = SGRArtistPageOf(container);
    UIView *tabs = tabsViewIn(container.superview);
    UIView *host = infoHostOf(container, tabs);
    SGRArtistHeaderReference *reference = objc_getAssociatedObject(page, &kPageHeaderKey);
    if (!reference) {
        reference = [SGRArtistHeaderReference new];
        objc_setAssociatedObject(page, &kPageHeaderKey, reference, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    reference.header = header;
    objc_setAssociatedObject(header, &kSizeKey, [NSValue valueWithCGSize:size], OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    UIView *bar = keepBar(header);
    for (UIView *sub in header.subviews) {
        if (sub != bar) SGRBlankView(sub);
    }

    SGRHeaderInfo *info = objc_getAssociatedObject(container, &kInfoKey);
    if (!info) {
        info = [[SGRHeaderInfo alloc] initWithFrame:CGRectZero];
        // Follow's only state is its title in the app's language, so the glyph takes it from the collection.
        __weak UIView *weakPage = SGRArtistPageOf(container);
        __weak SGRHeaderInfo *weakInfo = info;
        __weak UIView *weakHeader = header;
        info.trailingState = ^BOOL(BOOL *on) {
            UIView *more = SGRFindByIdentifier(weakHeader, @"Components.UI.ContextMenuButton*", &kMoreKey);
            return SGRArtistFollowing(weakPage, more.accessibilityIdentifier, on, ^{ [weakInfo trailingStateChanged]; });
        };
        info.trailingOffSymbol = @"person.badge.plus";
        info.trailingOnSymbol = @"person.fill.checkmark";
        info.roundPlay = roundPlay();
        // The Music app's artist name on iOS 26: large and centered, on the bottom of the photo.
        info.largeTitle = YES;
        objc_setAssociatedObject(container, &kInfoKey, info, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    BOOL firstPlacement = CGRectIsEmpty(info.bounds);
    SGRArtistTabsShift *shiftState = tabsShiftState(header, container, info);
    mountInfo(info, container, host, tabs);
    if (container.bounds.size.width > 0 && container.bounds.size.height > 0 && info.bounds.size.width != container.bounds.size.width) {
        CGFloat offsetY = firstPlacement ? 0 : (info.frame.origin.y - (host == container ? 0 : container.frame.origin.y));
        placeInfo(info, container, host, tabs, container.bounds.size.width,
                  MAX(container.bounds.size.height, info.bounds.size.height), offsetY, firstPlacement);
    }

    UIView *title = SGRFindByIdentifier(header, @"Encore.AdaptiveTitle", &kTitleKey);
    UIView *listeners = SGRArtistListenersInAbout() ? nil : SGRFindByIdentifier(header, @"Components.Header.UI.Metadata", &kMetaKey);
    NSString *name = SGRFirstLabelText(title) ?: SGRFirstLabelText(bar);
    full |= [info showTitle:name creator:nil length:SGRFirstLabelText(listeners) about:nil];
    SGRArtistLogoBinding *binding = objc_getAssociatedObject(header, &kLogoBindingKey);
    if (![binding ownsInfo:info]) {
        [binding retire];
        __weak UIView *weakHeader = header;
        __weak SGRHeaderInfo *weakInfo = info;
        BOOL (^current)(NSString *, NSString *) = ^BOOL(NSString *uri, NSString *artist) {
            UIView *live = weakHeader;
            UIView *livePage = SGRArtistPageOf(live);
            UIView *liveContainer = containerOf(live);
            UIView *liveHost = liveContainer ? infoHostOf(liveContainer, tabsViewIn(liveContainer.superview)) : nil;
            if (!livePage || !live.window || live.window != weakInfo.window || !liveHost || liveHost != weakInfo.superview) return NO;
            UIView *button = SGRFindByIdentifier(live, @"Components.UI.ContextMenuButton*", &kMoreKey);
            NSString *text = SGRFirstLabelText(SGRFindByIdentifier(live, @"Encore.AdaptiveTitle", &kTitleKey)) ?: SGRFirstLabelText(keepBar(live));
            return [artist isEqual:text] && [uri isEqual:SGRArtistURI(livePage, button.accessibilityIdentifier)];
        };
        binding = [[SGRArtistLogoBinding alloc] initWithInfo:info current:current choose:^(NSString *uri, NSString *artist, SGArtistLogoEdit *edit, BOOL (^opener)(void)) {
            SGRChooseArtistLogo(weakInfo, edit, artist, SGRArtistFieldColor(weakInfo), opener);
        }];
        __weak SGRArtistLogoBinding *weakBinding = binding;
        __weak UIView *ownedContainer = container;
        info.titleOwnerMoved = ^{
            UIView *liveContainer = ownedContainer;
            UIView *expectedHost = liveContainer ? infoHostOf(liveContainer, tabsViewIn(liveContainer.superview)) : nil;
            if (!expectedHost || weakInfo.superview != expectedHost) [weakBinding retire];
            else [weakBinding detach];
            [weakHeader setNeedsLayout];
        };
        info.titleGeometryChanged = ^{ [weakHeader setNeedsLayout]; };
        objc_setAssociatedObject(header, &kLogoBindingKey, binding, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    UIView *button = SGRFindByIdentifier(header, @"Components.UI.ContextMenuButton*", &kMoreKey);
    NSString *pageArtist = SGRArtistURI(page, button.accessibilityIdentifier);
    [binding bindURI:header.window ? pageArtist : nil name:name];
    if (pageArtist != reference.artist && ![pageArtist isEqual:reference.artist]) {
        reference.artist = pageArtist;
        [NSNotificationCenter.defaultCenter postNotificationName:SGRArtistPageArtistDidChange object:page];
    }
    // Play's glyph and word are drawn in the field's color, which lands whenever the photo's has been read.
    UIColor *fieldColor = SGRArtistFieldColor(container);
    full |= ![fieldColor isEqual:info.handedPlayColor];
    // Until the buttons' row is found and watched, every pass looks for it: it can arrive after the last full one.
    full |= !info.rowFound;
    if (full) {
        info.handedPlayColor = fieldColor;
        applyContent(header, container, info, name, listeners, fieldColor);
    }

    // Collapsing, the text would pass over Spotify's bar with the name in it: it goes over the last kFade of
    // the collapse, from the header's own height, which this pass runs on every step of. More stays: it is
    // outside the header and has nothing to pass over.
    CGFloat alpha = MAX(0, MIN(1, (header.bounds.size.height - kBar) / kFade));
    if (fabs(info.alpha - alpha) > 0.01 || ((alpha == 0 || alpha == 1) && info.alpha != alpha)) info.alpha = alpha;

    // HeaderContainer keeps its native full height while ElementView/ImageHeaderView collapses toward kBar.
    // Give full-width artwork its own space above name/actions and shift the sibling tabs view down at rest,
    // restoring it smoothly to identity as the header collapses so native scrolling and the 100pt bar stay intact.
    NSNumber *rest = objc_getAssociatedObject(container, &kContainerHeightKey);
    UIScrollView *list = SGRStretchHeroScrollAbove(container);
    CGFloat width = container.bounds.size.width;
    if (width <= 0) {
        setTabsShift(shiftState, tabs, 0);
        return;
    }
    if (container.bounds.size.height >= kMinHero && (!list || list.contentOffset.y + list.adjustedContentInset.top >= 0)) {
        rest = @(container.bounds.size.height);
        objc_setAssociatedObject(container, &kContainerHeightKey, rest, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (!rest) {
        setTabsShift(shiftState, tabs, 0);
        placeInfo(info, container, host, tabs, width, container.bounds.size.height, 0, firstPlacement);
        return;
    }
    CGFloat nativeH = rest.doubleValue;
    CGFloat contentH = [info contentHeightForWidth:width];
    CGFloat fullArt = round(width);
    CGFloat targetArt = fullArt;
    CGFloat pageH = page.bounds.size.height;
    if (pageH > 0) targetArt = MIN(targetArt, round(pageH * kMaxHeroPageShare));
    targetArt = MAX(kMinHero, targetArt);
    CGFloat belowArt = kArtworkTitleGap + contentH + SGRHeaderInfoBottom;
    CGFloat extra = tabs ? MAX(0, round(targetArt + belowArt - nativeH)) : 0;
    CGFloat totalH = nativeH + extra;
    CGFloat collapseRange = nativeH - kBar;
    CGFloat progress = collapseRange > 0 ? MAX(0, MIN(1, (nativeH - header.bounds.size.height) / collapseRange)) : 1;
    CGFloat shift = round(extra * (1 - progress));
    CGFloat collapseOffset = shift - extra;
    setTabsShift(shiftState, tabs, shift);
    placeInfo(info, container, host, tabs, width, totalH, collapseOffset, firstPlacement);
    CGFloat bottom = tabs ? targetArt : MIN(targetArt, nativeH - SGRHeaderInfoBottom - contentH + SGRHeaderInfoTitleRise);
    applyHero(container, artwork, bottom, collapseOffset, targetArt < fullArt, fieldColor);
    SGRArtistHero *hero = objc_getAssociatedObject(container, &kHeroKey);
    // The container scrolls with the page's scroll view, the hero and the info with it.
    SGRHeroVeil *veil = hero.veil;
    if (veil) {
        [info clipUnderTopBarFollowing:list];
        [veil followScroll:list];
        [veil update];
    }
    [hero updateAppleArtwork:header name:name];
}

// What the header shows besides its text: the logo, the buttons, More, and the watch on the buttons' row.
static void applyContent(UIView *header, UIView *container, SGRHeaderInfo *info, NSString *name, UIView *listeners, UIColor *fieldColor) {
    UIView *shuffle = SGRFindByIdentifier(header, @"Components.UI.ShuffleButton", &kShuffleKey);
    UIView *play = SGRFindByIdentifier(header, @"header-play-button", &kPlayKey);
    UIView *follow = SGRFindByIdentifier(header, @"Curation.FollowButtonElementKit.FollowButton", &kFollowKey);
    [info showShuffle:shuffle play:play trailing:follow trailingFallback:nil playColor:fieldColor];

    // More, in the top trailing corner of the page itself rather than of the container, which scrolls away
    // with the photo: pinned there it is the same button in the same place on the album and the playlist,
    // and the page keeps it however far down the list one is (issue #57).
    UIView *more = SGRFindByIdentifier(header, @"Components.UI.ContextMenuButton*", &kMoreKey);
    artistBindHold(info, header, play, shuffle, more.accessibilityIdentifier);
    UIView *page = SGRArtistPageOf(container);
    SGRMirrorButton *pinned = SGRPinnedMore(page, &kMoreButtonKey, more);
    static char aboutKey, glassKey;
    UIButton *about = objc_getAssociatedObject(page, &aboutKey);
    if (!about) {
        __weak UIView *weakPage = page;
        about = [UIButton buttonWithType:UIButtonTypeSystem primaryAction:[UIAction actionWithHandler:^(UIAction *action) {
            NSString *uri = SGRArtistPageArtist(weakPage, NULL);
            if (uri) SGOpenSpotifyURI([NSURL URLWithString:[uri stringByAppendingString:@":about"]]);
        }]];
        about.accessibilityLabel = SGL(@"settings.artist.hide.about.title", @"About");
        [about setImage:[UIImage systemImageNamed:@"info.circle"] forState:UIControlStateNormal];
        about.tintColor = SGRPrimary();
        [page insertSubview:about belowSubview:pinned];
        objc_setAssociatedObject(page, &aboutKey, about, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    about.hidden = !SGRArtistURI(page, more.accessibilityIdentifier);
    BOOL rtl = page.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    about.frame = CGRectOffset(pinned.frame, (rtl ? 1 : -1) * (pinned.bounds.size.width + SGRGrid), 0);
    if (!about.hidden) SGRGlassInside(about, &glassKey, pinned.bounds.size.width);

    // The buttons arrive after the header has laid out, in a row that keeps its size and so lays nothing out
    // again (Native/Artist/Artist.x): the row's own pass is watched, a plain UIStackView.
    UIView *row = shuffle ?: play ?: follow;
    while (row && row.superview != header) row = row.superview;
    if (row && [row class] == UIStackView.class && !objc_getAssociatedObject(row, &kRowWatchedKey)) {
        objc_setAssociatedObject(row, &kRowWatchedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        __weak UIView *weakHeader = header;
        SGRObserveLayout(row, ^(UIView *view) {
            if (weakHeader) applyHeader(weakHeader, YES);
        });
    }
    if (row && objc_getAssociatedObject(row, &kRowWatchedKey)) info.rowFound = YES;

    static BOOL logged;
    if (!logged && header.window && name) {
        logged = YES;
        SGLog(@"redesign artist: own block \"%@\", \"%@\"; shuffle %@, play %@, follow %@, more %@", name,
              SGRFirstLabelText(listeners) ?: @"no listeners", shuffle ? @"found" : @"missing", play ? @"found" : @"missing",
              follow ? @"found" : @"missing", more ? @"found" : @"missing");
    }
}

%hook _TtC35CreativeWorkPlatform_ImageHeaderKit15ImageHeaderView
- (void)didMoveToSuperview {
    [(SGRArtistLogoBinding *)objc_getAssociatedObject(self, &kLogoBindingKey) detach];
    %orig;
    if (!containerOf((UIView *)self)) teardownShift((UIView *)self, nil);
    [(UIView *)self setNeedsLayout];
}
- (void)didMoveToWindow {
    [(SGRArtistLogoBinding *)objc_getAssociatedObject(self, &kLogoBindingKey) detach];
    %orig;
    [(UIView *)self setNeedsLayout];
}
- (void)layoutSubviews {
    %orig;
    applyHeader((UIView *)self, NO);
    SGRClearPageNavigationBar((UIView *)self);
}
%end

// Release rows can land after the header's last pass. Read their evidence then,
// rather than a timer which either guesses too early or keeps a page alive.
%hook _TtC12Element_List18CollectionViewCell
- (void)layoutSubviews {
    %orig;
    UIView *page = SGRArtistPageOf((UIView *)self);
    SGRArtistHeaderReference *reference = objc_getAssociatedObject(page, &kPageHeaderKey);
    UIView *header = reference.header;
    if (!header) return;
    UIView *container = containerOf(header);
    UIView *title = SGRFindByIdentifier(header, @"Encore.AdaptiveTitle", &kTitleKey);
    [(SGRArtistHero *)objc_getAssociatedObject(container, &kHeroKey) updateAppleArtwork:header name:SGRFirstLabelText(title)];
}
%end

%ctor {
    if (!SGRedesignedUI()) return;
    %init;
    SGRequireClasses(@[@"_TtC35CreativeWorkPlatform_ImageHeaderKit15ImageHeaderView"]);
}
#endif
