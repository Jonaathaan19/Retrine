#import "Redesigned/Kit/SGRStretchHero.h"
#import "Redesigned/Album/SGRCoverBeside.h"
#import "Core/SGPrefs.h"
#import <objc/runtime.h>

@interface PageHeader : UIView
@property (nonatomic) BOOL regularPad;
@end
@implementation PageHeader
- (UITraitCollection *)traitCollection {
    if (!self.regularPad) return super.traitCollection;
    return [UITraitCollection traitCollectionWithTraitsFromCollections:@[super.traitCollection,
        [UITraitCollection traitCollectionWithUserInterfaceIdiom:UIUserInterfaceIdiomPad],
        [UITraitCollection traitCollectionWithHorizontalSizeClass:UIUserInterfaceSizeClassRegular]]];
}
@end

@interface FixtureShowController : UIViewController
@end
@implementation FixtureShowController
- (NSURL *)spt_pageURI { return [NSURL URLWithString:@"spotify:show:1234567890"]; }
@end

static UIImage *bottomBandedStaticCover(void) {
    return fixture(^(CGContextRef c, CGFloat side) {
        CGContextSetRGBFillColor(c, 20 / 255.0, 210 / 255.0, 20 / 255.0, 1);
        CGContextFillRect(c, CGRectMake(0, 0, side, side * 0.75));
        CGContextSetRGBFillColor(c, 20 / 255.0, 20 / 255.0, 230 / 255.0, 1);
        CGContextFillRect(c, CGRectMake(0, side * 0.75, side, side * 0.25));
    });
}

// Predominantly solid dark blue cover with fine white vertical lettering strokes in the bottom 88%..95% strip
// (past SGRCoverRead's 86% solid sharp cap) so any bottom blur or early fade destroys stroke contrast.
static UIImage *solidWithBottomLetteringCover(void) {
    return fixture(^(CGContextRef c, CGFloat side) {
        CGContextSetRGBFillColor(c, 20 / 255.0, 40 / 255.0, 180 / 255.0, 1);
        CGContextFillRect(c, CGRectMake(0, 0, side, side));
        CGContextSetRGBFillColor(c, 1, 1, 1, 1);
        CGFloat pitch = side * 8.0 / 390.0, stroke = side * 4.0 / 390.0;
        CGFloat top = side * 0.88, height = side * 0.07;
        for (CGFloat x = side * 120.0 / 390.0; x < side * 270.0 / 390.0; x += pitch)
            CGContextFillRect(c, CGRectMake(x, top, stroke, height));
    });
}

static void checkBottomStrokesSharp(SGRStretchHero *hero, CGFloat heroHeight, NSInteger sampleY, int minContrast, NSString *label) {
    NSData *band = pixels(390, (size_t)lround(heroHeight), 1, ^(CGContextRef c) { [hero.layer renderInContext:c]; });
    const uint8_t *row = (const uint8_t *)band.bytes + (390 * sampleY) * 4;
    int minR = 255, maxR = 0, minG = 255, maxG = 0;
    for (int x = 124; x < 264; x++) {
        minR = MIN(minR, row[x * 4 + 0]); maxR = MAX(maxR, row[x * 4 + 0]);
        minG = MIN(minG, row[x * 4 + 1]); maxG = MAX(maxG, row[x * 4 + 1]);
    }
    if (maxR - minR < minContrast || maxG - minG < minContrast)
        HARNESS_FAIL(@"%@: fine bottom strokes at y=%ld/%.0fpt lost contrast (r=%d..%d, g=%d..%d, min=%d)",
                     label, (long)sampleY, heroHeight, minR, maxR, minG, maxG, minContrast);
}

static NSLayoutConstraint *pinEdges(UIView *child, UIView *parent, CGFloat top, CGFloat foot, UILayoutPriority priority) {
    child.translatesAutoresizingMaskIntoConstraints = NO;
    NSLayoutConstraint *bottom = [parent.bottomAnchor constraintEqualToAnchor:child.bottomAnchor constant:foot];
    bottom.priority = priority;
    [NSLayoutConstraint activateConstraints:@[
        [child.leadingAnchor constraintEqualToAnchor:parent.leadingAnchor],
        [child.trailingAnchor constraintEqualToAnchor:parent.trailingAnchor],
        [child.topAnchor constraintEqualToAnchor:parent.topAnchor constant:top],
        bottom]];
    return bottom;
}

typedef struct {
    UIView *page, *element, *firstRow, *art, *anchor, *group;
    UIScrollView *scroll;
    PageHeader *header;
    UIStackView *stack;
    UILabel *title;
    UIImageView *cover;
    NSLayoutConstraint *artHeight, *groupHeight;
} AlbumPageFixture;

// Models Spotify's PCFFTabLayoutViewController scroll -> vertical stack (30pt gap) -> arranged ElementView
// directly wrapping CreativeWorkHeader, with Graduation's W=390 baseline (header 474, title 325, firstRow 504).
static AlbumPageFixture makeAlbumPageFixture(UIImage *coverImage) {
    UIView *page = [[_TtC28CreativeWorkPlatform_PageKit24CreativeWorkTemplateView alloc] initWithFrame:CGRectMake(0, 0, 390, 844)];
    page.accessibilityIdentifier = @"CreativeWorkPlatform.CreativeWorkTemplateView";
    UIScrollView *scroll = [[UIScrollView alloc] initWithFrame:page.bounds];
    scroll.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    scroll.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    scroll.accessibilityIdentifier = @"PCFFTabLayoutViewController.overlayScrollView";
    [page addSubview:scroll];

    UIView *element = [UIView new], *firstRow = [UIView new];
    element.accessibilityIdentifier = @"CreativeWorkPlatform.Header";
    UIStackView *outer = [[UIStackView alloc] initWithArrangedSubviews:@[element, firstRow]];
    outer.axis = UILayoutConstraintAxisVertical;
    outer.spacing = 30;
    [scroll addSubview:outer];
    outer.translatesAutoresizingMaskIntoConstraints = NO;
    [NSLayoutConstraint activateConstraints:@[
        [outer.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor],
        [outer.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor],
        [outer.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor],
        [outer.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor],
        [outer.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor],
        [firstRow.heightAnchor constraintEqualToConstant:900]]];

    PageHeader *header = [PageHeader new];
    header.accessibilityIdentifier = @"CreativeWorkPlatform.Components.UI.CreativeWorkHeader";
    [element addSubview:header];
    pinEdges(header, element, 0, 0, UILayoutPriorityRequired);

    UIView *art = [UIView new], *anchor = [UIView new], *group = [UIView new];
    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(0, 0, 300, 32)];
    title.text = @"Graduation";
    title.accessibilityIdentifier = @"CreativeWorkPlatform.Components.UI.TitleRow";
    [group addSubview:title];
    UILabel *creator = [[UILabel alloc] initWithFrame:CGRectMake(0, 32, 300, 28)];
    creator.text = @"Kanye West";
    creator.accessibilityIdentifier = @"CreativeWorkPlatform.Components.UI.ParentRow";
    [group addSubview:creator];
    UIImageView *cover = [[UIImageView alloc] initWithFrame:CGRectMake(71, 0, 248, 248)];
    cover.accessibilityIdentifier = @"CreativeWorkPlatform.Components.UI.ArtWorkElement.WithCoverArt";
    cover.image = coverImage;
    [art addSubview:cover];

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[art, anchor, group]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 8;
    UIView *topGroup = [UIView new], *metadata = [UIView new], *action = [UIView new];
    metadata.accessibilityIdentifier = @"Components.UI.MetadataRow";
    UILabel *metaLabel = [[UILabel alloc] initWithFrame:CGRectMake(0, 0, 200, 16)];
    metaLabel.text = @"Album • 2007";
    [metadata addSubview:metaLabel];
    UIStackView *bottomGroup = [[UIStackView alloc] initWithArrangedSubviews:@[metadata, action]];
    bottomGroup.axis = UILayoutConstraintAxisVertical;
    bottomGroup.spacing = 2;
    [NSLayoutConstraint activateConstraints:@[
        [metadata.heightAnchor constraintEqualToConstant:16],
        [action.heightAnchor constraintEqualToConstant:48]]];
    UIStackView *contentStack = [[UIStackView alloc] initWithArrangedSubviews:@[topGroup, bottomGroup]];
    contentStack.axis = UILayoutConstraintAxisVertical;
    [contentStack setCustomSpacing:9 afterView:topGroup];
    [topGroup addSubview:stack];
    pinEdges(stack, topGroup, 0, 0, UILayoutPriorityRequired);

    UIView *container = [UIView new];
    [container addSubview:contentStack];
    pinEdges(contentStack, container, 0, 0, UILayoutPriorityRequired);
    [header addSubview:container];
    pinEdges(container, header, 61, 8, UILayoutPriorityDefaultHigh);
    NSLayoutConstraint *artHeight = [art.heightAnchor constraintEqualToConstant:248];
    NSLayoutConstraint *groupHeight = [group.heightAnchor constraintEqualToConstant:66];
    [NSLayoutConstraint activateConstraints:@[
        artHeight, [anchor.heightAnchor constraintEqualToConstant:0], groupHeight]];

    UIButton *nativePlay = [[UIButton alloc] initWithFrame:CGRectMake(326, 420, 48, 48)];
    nativePlay.accessibilityIdentifier = @"header-play-button";
    [page addSubview:nativePlay];

    return (AlbumPageFixture){page, element, firstRow, art, anchor, group, scroll, header, stack, title, cover, artHeight, groupHeight};
}

static NSURL *writeLandscapeEdgeMovie(NSURL *url, size_t width, size_t height) {
    [NSFileManager.defaultManager removeItemAtURL:url error:nil];
    NSError *error = nil;
    AVAssetWriter *writer = [AVAssetWriter assetWriterWithURL:url fileType:AVFileTypeMPEG4 error:&error];
    HARNESS_CHECK(writer && !error);
    AVAssetWriterInput *input = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeVideo outputSettings:@{
        AVVideoCodecKey: AVVideoCodecTypeH264,
        AVVideoWidthKey: @(width),
        AVVideoHeightKey: @(height),
    }];
    AVAssetWriterInputPixelBufferAdaptor *adaptor = [AVAssetWriterInputPixelBufferAdaptor
        assetWriterInputPixelBufferAdaptorWithAssetWriterInput:input sourcePixelBufferAttributes:@{
            (id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA),
            (id)kCVPixelBufferWidthKey: @(width),
            (id)kCVPixelBufferHeightKey: @(height),
        }];
    [writer addInput:input];
    HARNESS_CHECK([writer startWriting]);
    [writer startSessionAtSourceTime:kCMTimeZero];
    size_t edge = width / 10, bottomBand = height * 3 / 4;
    for (int f = 0; f < 6; f++) {
        CVPixelBufferRef buf = NULL;
        HARNESS_CHECK(CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, NULL, &buf) == kCVReturnSuccess);
        HARNESS_CHECK(CVPixelBufferLockBaseAddress(buf, 0) == kCVReturnSuccess);
        uint8_t *base = CVPixelBufferGetBaseAddress(buf);
        size_t stride = CVPixelBufferGetBytesPerRow(buf);
        for (size_t y = 0; y < height; y++) {
            uint8_t *row = base + y * stride;
            for (size_t x = 0; x < width; x++) {
                uint8_t r = 20, g = 210, b = 20;
                if (x < edge) { r = 230; g = 20; b = 20; }
                else if (x >= width - edge) { r = 230; g = 220; b = 20; }
                else if (y >= bottomBand) { r = 20; g = 20; b = 230; }
                row[x * 4 + 0] = b; row[x * 4 + 1] = g; row[x * 4 + 2] = r; row[x * 4 + 3] = 255;
            }
        }
        CVPixelBufferUnlockBaseAddress(buf, 0);
        HARNESS_CHECK(HarnessRunUntil(^BOOL { return input.readyForMoreMediaData; }));
        HARNESS_CHECK([adaptor appendPixelBuffer:buf withPresentationTime:CMTimeMake(f, 12)]);
        CVPixelBufferRelease(buf);
    }
    [input markAsFinished];
    __block BOOL done = NO;
    [writer finishWritingWithCompletionHandler:^{ done = YES; }];
    HARNESS_CHECK(HarnessRunUntil(^BOOL { return done; }));
    HARNESS_CHECK(writer.status == AVAssetWriterStatusCompleted);
    return url;
}

static void checkLandscapeEdgesVisible(SGRStretchHero *hero, CGFloat heroHeight, NSString *label) {
    NSData *band = pixels(390, (size_t)lround(heroHeight), 1, ^(CGContextRef c) { [hero.layer renderInContext:c]; });
    const uint8_t *bytes = (const uint8_t *)band.bytes;
    NSInteger midY = (NSInteger)lround(heroHeight * 0.45);
    NSInteger bottomY = (NSInteger)lround(heroHeight * 0.84);
    const uint8_t *left = bytes + (390 * midY + 12) * 4;
    const uint8_t *right = bytes + (390 * midY + 378) * 4;
    const uint8_t *bottom = bytes + (390 * bottomY + 195) * 4;
    if (!(left[0] > left[1] + 40 && left[0] > left[2] + 40))
        HARNESS_FAIL(@"%@: left edge at x=12,y=%ld/%.0fpt cropped or lost (rgb=%u,%u,%u)",
                     label, (long)midY, heroHeight, left[0], left[1], left[2]);
    if (!(right[0] > right[2] + 40 && right[1] > right[2] + 40))
        HARNESS_FAIL(@"%@: right edge at x=378,y=%ld/%.0fpt cropped or lost (rgb=%u,%u,%u)",
                     label, (long)midY, heroHeight, right[0], right[1], right[2]);
    if (!(bottom[2] > bottom[0] + 40 && bottom[2] > bottom[1] + 40))
        HARNESS_FAIL(@"%@: bottom detail at x=195,y=%ld/%.0fpt lost or faded (rgb=%u,%u,%u)",
                     label, (long)bottomY, heroHeight, bottom[0], bottom[1], bottom[2]);
}

static void checkBottomBlueVisible(SGRStretchHero *hero, CGFloat heroHeight, NSInteger sampleY, NSString *label) {
    NSData *band = pixels(390, (size_t)lround(heroHeight), 1, ^(CGContextRef c) { [hero.layer renderInContext:c]; });
    const uint8_t *pixel = (const uint8_t *)band.bytes + (390 * sampleY + 195) * 4;
    if (!(pixel[2] > pixel[0] + 40 && pixel[2] > pixel[1] + 40))
        HARNESS_FAIL(@"%@: bottom detail at y=%ld/%0.fpt lost or faded (rgb=%u,%u,%u)",
                     label, (long)sampleY, heroHeight, pixel[0], pixel[1], pixel[2]);
}

static void layoutAlbumFixture(AlbumPageFixture fx) {
    [fx.page setNeedsLayout];
    [fx.page layoutIfNeeded];
    [fx.header layoutIfNeeded];
}

static void findHeaderOverlays(UIView *header, SGRHeaderInfo **outInfo, SGRStretchHero **outHero) {
    for (UIView *v in header.subviews) {
        if ([v isKindOfClass:SGRHeaderInfo.class]) *outInfo = (id)v;
        if ([v isKindOfClass:SGRStretchHero.class]) *outHero = (id)v;
    }
    HARNESS_CHECK(*outInfo && *outHero);
}

static void setAlbumLaunchFlag(NSString *key, BOOL on, BOOL notify) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSMutableDictionary *arguments = [[defaults volatileDomainForName:NSArgumentDomain] mutableCopy] ?: [NSMutableDictionary dictionary];
    arguments[key] = @(on);
    [defaults setVolatileDomain:arguments forName:NSArgumentDomain];
    SGPrefsChanged();
    if (notify) {
        [NSNotificationCenter.defaultCenter postNotificationName:NSUserDefaultsDidChangeNotification object:defaults];
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    }
}

static void checkTallPage(UIWindow *window, BOOL unused) {
    (void)unused;
    BOOL fullCover = SGRPageFullCover(SGRKeyAlbumFullCover);
    BOOL adaptive = [NSUserDefaults.standardUserDefaults boolForKey:@"spotifyglass.redesign.album.adaptiveCover"];
    NSURL *dir = [SGDataRoot(NSCachesDirectory) URLByAppendingPathComponent:@"page-movies" isDirectory:YES];
    NSURL *tall = [dir URLByAppendingPathComponent:@"tall.mp4"];

    if (window) {
        AlbumPageFixture f = makeAlbumPageFixture(bottomBandedStaticCover());
        [window addSubview:f.page];
        layoutAlbumFixture(f); layoutAlbumFixture(f);
        SGRHeaderInfo *info = nil;
        SGRStretchHero *hero = nil;
        findHeaderOverlays(f.header, &info, &hero);
        UIView *play = [info valueForKey:@"play"], *name = [info valueForKey:@"title"];
        CGFloat expectedFullH = 398 + [info stackedContentHeightForWidth:390] + SGRHeaderInfoBottom;
        CGFloat expectedTallH = expectedFullH + 130;

        // 1. Rest geometry: static full-bleed grows header & firstRow preserving 30pt gap; card keeps native 474/504/325.
        HARNESS_CHECK([f.stack customSpacingAfterView:f.anchor] == UIStackViewSpacingUseDefault);
        HARNESS_CHECK(fabs(f.firstRow.frame.origin.y - (f.header.bounds.size.height + 30)) <= 0.5);
        if (fullCover) {
            HARNESS_CHECK(hero.restHeight == 390 && fabs(name.frame.origin.y - 398) <= 0.5);
            HARNESS_CHECK(fabs(f.header.bounds.size.height - expectedFullH) <= 0.5);
            HARNESS_CHECK(hero.dissolveHeight > 0 && hero.dissolveHeight <= 32.5);
            checkBottomBlueVisible(hero, 390, 370, @"windowed static square");
        } else {
            HARNESS_CHECK(fabs(f.header.bounds.size.height - 474) <= 0.5 && fabs(f.firstRow.frame.origin.y - 504) <= 0.5);
            HARNESS_CHECK(fabs(name.frame.origin.y - 325) <= 0.5);
        }
        HARNESS_CHECK(!play.hidden && play.frame.origin.y > CGRectGetMaxY(name.frame) &&
                      CGRectGetMaxY(play.frame) <= f.header.bounds.size.height - SGRHeaderInfoBottom + 0.5);

        // 2. Relayout idempotence: repeated passes never accumulate offsets.
        CGFloat baseH = f.header.bounds.size.height, baseTitle = name.frame.origin.y;
        CGFloat basePlay = play.frame.origin.y, baseRow = f.firstRow.frame.origin.y;
        layoutAlbumFixture(f); layoutAlbumFixture(f);
        HARNESS_CHECK(f.header.bounds.size.height == baseH && name.frame.origin.y == baseTitle &&
                      play.frame.origin.y == basePlay && f.firstRow.frame.origin.y == baseRow);

        // 3. Controls hit-testing and scroll (+200 -> 0) stay responsive and restore cleanly.
        CGPoint playInPage = [f.page convertPoint:CGPointMake(CGRectGetMidX(play.bounds), CGRectGetMidY(play.bounds)) fromView:play];
        UIView *hitAtRest = [f.page hitTest:playInPage withEvent:nil];
        HARNESS_CHECK(hitAtRest && [hitAtRest isDescendantOfView:play]);
        f.scroll.contentOffset = CGPointMake(0, 200);
        layoutAlbumFixture(f);
        CGPoint playScrolled = [f.page convertPoint:CGPointMake(CGRectGetMidX(play.bounds), CGRectGetMidY(play.bounds)) fromView:play];
        HARNESS_CHECK(fabs((playInPage.y - playScrolled.y) - 200) <= 0.5);
        UIView *hitScrolled = [f.page hitTest:playScrolled withEvent:nil];
        HARNESS_CHECK(hitScrolled && [hitScrolled isDescendantOfView:play]);
        f.scroll.contentOffset = CGPointZero;
        layoutAlbumFixture(f);
        HARNESS_CHECK(f.header.bounds.size.height == baseH && name.frame.origin.y == baseTitle &&
                      f.firstRow.frame.origin.y == baseRow);

        // 4. Required collapse on the arranged ElementView overrides our request cleanly and restores on release.
        CGFloat collapsedH = [info stackedContentHeightForWidth:390] + SGRHeaderInfoBottom;
        NSLayoutConstraint *collapse = [f.element.heightAnchor constraintEqualToConstant:collapsedH];
        collapse.priority = UILayoutPriorityRequired;
        collapse.active = YES;
        layoutAlbumFixture(f); layoutAlbumFixture(f);
        HARNESS_CHECK(fabs(f.header.bounds.size.height - collapsedH) <= 0.5 && name.frame.origin.y == 0);
        if (fullCover) HARNESS_CHECK(CGRectGetMaxY([hero sgr_coverArea]) == 0);
        collapse.active = NO;
        layoutAlbumFixture(f); layoutAlbumFixture(f);
        HARNESS_CHECK(f.header.bounds.size.height == baseH && name.frame.origin.y == baseTitle &&
                      f.firstRow.frame.origin.y == baseRow);

        // 5. Tall 3:4 motion grows to 520 / title 528, yields to collapse, keeps controls hit-testable, and restores on drop/reuse.
        f.scroll.contentOffset = CGPointMake(0, 200);
        layoutAlbumFixture(f);
        [hero showMotion:tall];
        layoutAlbumFixture(f); layoutAlbumFixture(f);
        HARNESS_CHECK(f.firstRow.frame.origin.y == baseRow && f.scroll.contentOffset.y == 200);
        f.scroll.contentOffset = CGPointZero;
        layoutAlbumFixture(f); layoutAlbumFixture(f);
        HARNESS_CHECK(hero.restHeight == 520 && fabs(name.frame.origin.y - 528) <= 0.5);
        HARNESS_CHECK(fabs(f.header.bounds.size.height - expectedTallH) <= 0.5);
        HARNESS_CHECK(fabs(f.firstRow.frame.origin.y - (expectedTallH + 30)) <= 0.5);
        HARNESS_CHECK([f.stack customSpacingAfterView:f.anchor] == UIStackViewSpacingUseDefault);
        CGPoint tallPlayInPage = [f.page convertPoint:CGPointMake(CGRectGetMidX(play.bounds), CGRectGetMidY(play.bounds)) fromView:play];
        UIView *hitTall = [f.page hitTest:tallPlayInPage withEvent:nil];
        HARNESS_CHECK(hitTall && [hitTall isDescendantOfView:play]);
        collapse.active = YES;
        layoutAlbumFixture(f); layoutAlbumFixture(f);
        HARNESS_CHECK(fabs(f.header.bounds.size.height - collapsedH) <= 0.5 && CGRectGetMaxY([hero sgr_coverArea]) == 0);
        collapse.active = NO;
        layoutAlbumFixture(f); layoutAlbumFixture(f);
        HARNESS_CHECK(fabs(f.header.bounds.size.height - expectedTallH) <= 0.5 && fabs(name.frame.origin.y - 528) <= 0.5);
        [hero sgr_dropMotion];
        layoutAlbumFixture(f); layoutAlbumFixture(f);
        HARNESS_CHECK(fabs(f.header.bounds.size.height - baseH) <= 0.5 && fabs(name.frame.origin.y - baseTitle) <= 0.5 &&
                      fabs(f.firstRow.frame.origin.y - baseRow) <= 0.5);

        // Reuse drops motion cleanly without accumulating offsets.
        [hero showMotion:tall];
        layoutAlbumFixture(f); layoutAlbumFixture(f);
        HARNESS_CHECK(fabs(f.header.bounds.size.height - expectedTallH) <= 0.5);
        [hero playMotionForArtist:@"Reused Artist" album:@"Reused Album"];
        layoutAlbumFixture(f); layoutAlbumFixture(f);
        HARNESS_CHECK(fabs(f.header.bounds.size.height - baseH) <= 0.5 && fabs(f.firstRow.frame.origin.y - baseRow) <= 0.5);

        // 6. Live full-cover pref toggle switches between 474/504/325 Card and full-bleed 398/30pt-gap cleanly.
        setAlbumLaunchFlag(SGRKeyAlbumFullCover, !fullCover, YES);
        layoutAlbumFixture(f); layoutAlbumFixture(f);
        if (!fullCover) {
            HARNESS_CHECK(hero.restHeight == 390 && fabs(name.frame.origin.y - 398) <= 0.5);
            HARNESS_CHECK(fabs(f.header.bounds.size.height - expectedFullH) <= 0.5 &&
                          fabs(f.firstRow.frame.origin.y - (expectedFullH + 30)) <= 0.5);
        } else {
            HARNESS_CHECK(fabs(f.header.bounds.size.height - 474) <= 0.5 &&
                          fabs(f.firstRow.frame.origin.y - 504) <= 0.5 && fabs(name.frame.origin.y - 325) <= 0.5);
        }
        setAlbumLaunchFlag(SGRKeyAlbumFullCover, fullCover, YES);
        layoutAlbumFixture(f); layoutAlbumFixture(f);
        HARNESS_CHECK(fabs(f.header.bounds.size.height - baseH) <= 0.5 &&
                      fabs(name.frame.origin.y - baseTitle) <= 0.5 && fabs(f.firstRow.frame.origin.y - baseRow) <= 0.5);

        // 7. Width resize with transient cover removal settles without stale height caching.
        [f.cover removeFromSuperview];
        f.page.frame = CGRectMake(0, 0, 400, 844);
        layoutAlbumFixture(f);
        [f.art addSubview:f.cover];
        layoutAlbumFixture(f); layoutAlbumFixture(f);
        if (fullCover) HARNESS_CHECK(hero.restHeight == 400 && fabs(name.frame.origin.y - 408) <= 0.5);
        else HARNESS_CHECK(fabs(f.header.bounds.size.height - 474) <= 0.5 && fabs(f.firstRow.frame.origin.y - 504) <= 0.5);
        f.page.frame = CGRectMake(0, 0, 390, 844);
        layoutAlbumFixture(f); layoutAlbumFixture(f);
        HARNESS_CHECK(fabs(f.header.bounds.size.height - baseH) <= 0.5 && fabs(f.firstRow.frame.origin.y - baseRow) <= 0.5);

        // 8. Windowed short regular-width iPad header respects same-header native growth without engine feedback.
        AlbumPageFixture shortWin = makeAlbumPageFixture(bottomBandedStaticCover());
        shortWin.artHeight.constant = 152;
        shortWin.page.frame = CGRectMake(0, 0, 820, 1000);
        shortWin.header.regularPad = YES;
        [window addSubview:shortWin.page];
        setAlbumLaunchFlag(SGRKeyCoverBeside, YES, NO);
        layoutAlbumFixture(shortWin); layoutAlbumFixture(shortWin);
        SGRHeaderInfo *swInfo = nil;
        SGRStretchHero *swHero = nil;
        findHeaderOverlays(shortWin.header, &swInfo, &swHero);
        CGFloat swContentH = [swInfo stackedContentHeightForWidth:820];
        CGFloat swSquareH = 828 + swContentH + SGRHeaderInfoBottom;
        CGFloat swTallH = 1101 + swContentH + SGRHeaderInfoBottom;
        if (!fullCover) {
            [swHero showMotion:tall];
            layoutAlbumFixture(shortWin); layoutAlbumFixture(shortWin);
        }
        CGFloat swExpandedH = fullCover ? swSquareH : swTallH;
        HARNESS_CHECK(CGRectIsEmpty([[swHero valueForKey:@"besideFrame"] CGRectValue]));
        HARNESS_CHECK(fabs(shortWin.header.bounds.size.height - swExpandedH) <= 0.5 &&
                      fabs(shortWin.firstRow.frame.origin.y - (swExpandedH + 30)) <= 0.5);
        shortWin.groupHeight.constant = 84;
        layoutAlbumFixture(shortWin); layoutAlbumFixture(shortWin);
        HARNESS_CHECK(!CGRectIsEmpty([[swHero valueForKey:@"besideFrame"] CGRectValue]));
        HARNESS_CHECK(fabs(shortWin.header.bounds.size.height - 396) <= 0.5 &&
                      fabs(shortWin.firstRow.frame.origin.y - 426) <= 0.5);
        shortWin.groupHeight.constant = 66;
        layoutAlbumFixture(shortWin); layoutAlbumFixture(shortWin);
        HARNESS_CHECK(CGRectIsEmpty([[swHero valueForKey:@"besideFrame"] CGRectValue]));
        HARNESS_CHECK(fabs(shortWin.header.bounds.size.height - swExpandedH) <= 0.5 &&
                      fabs(shortWin.firstRow.frame.origin.y - (swExpandedH + 30)) <= 0.5);
        [shortWin.page removeFromSuperview];
        setAlbumLaunchFlag(SGRKeyCoverBeside, NO, NO);

        [f.page removeFromSuperview];
        printf("[harness] PASS windowed ElementView (%s): rest, scroll, hit-test, collapse, tall motion, reuse, live pref toggle and resize\n",
               fullCover ? "full-screen" : "card-mode");
        return;
    }

    HARNESS_CHECK([NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil]);
    writeBandedMovie(tall, 96, 128, CGAffineTransformIdentity, NO);
    NSURL *square = writeBandedMovie([dir URLByAppendingPathComponent:@"square.mp4"], 96, 96, CGAffineTransformIdentity, NO);
    NSURL *portrait = writeBandedMovie([dir URLByAppendingPathComponent:@"portrait.mp4"], 90, 160, CGAffineTransformIdentity, NO);
    NSURL *landscape = writeLandscapeEdgeMovie([dir URLByAppendingPathComponent:@"landscape.mp4"], 160, 90);

    // Podcast show pages never reserve album full-bleed artwork space, even with album fullCover enabled.
    if (fullCover) {
        AlbumPageFixture show = makeAlbumPageFixture(bottomBandedStaticCover());
        __attribute__((objc_precise_lifetime)) FixtureShowController *showOwner = [FixtureShowController new];
        showOwner.view = show.page;
        layoutAlbumFixture(show); layoutAlbumFixture(show);
        HARNESS_CHECK(fabs(show.header.bounds.size.height - 474) <= 0.5 && fabs(show.firstRow.frame.origin.y - 504) <= 0.5);
    }

    // Adaptive full-bleed predominantly solid cover with fine lettering near the bottom keeps its adaptive
    // field color while preserving crisp unblurred lettering past SGRCoverRead's 86% solid cap.
    if (fullCover && adaptive) {
        UIImage *solidLettered = solidWithBottomLetteringCover();
        SGRCoverReading *solidReading = readingOf(solidLettered);
        HARNESS_CHECK(SGRCoverKindIsSolid(solidReading.kind));
        AlbumPageFixture solid = makeAlbumPageFixture(solidLettered);
        layoutAlbumFixture(solid); layoutAlbumFixture(solid);
        SGRHeaderInfo *sInfo = nil;
        SGRStretchHero *sHero = nil;
        findHeaderOverlays(solid.header, &sInfo, &sHero);
        Page pg = {.page = solid.page, .hero = sHero};
        HARNESS_AWAIT([(SGRCoverReading *)[sHero valueForKey:@"coverReading"] final] && fieldIsBlue(pg));
        layoutAlbumFixture(solid);
        UIView *sName = [sInfo valueForKey:@"title"];
        HARNESS_CHECK(sHero.restHeight == 390 && fabs(sName.frame.origin.y - 398) <= 0.5);
        HARNESS_CHECK(sHero.dissolveHeight > 0 && sHero.dissolveHeight <= 32.5 && !renderOf(sHero));
        checkBottomStrokesSharp(sHero, 390, 350, 160, @"adaptive solid cover past 86% cap");
        checkBottomStrokesSharp(sHero, 390, 365, 100, @"adaptive solid cover near foot");
    }

    AlbumPageFixture p = makeAlbumPageFixture(bottomBandedStaticCover());
    layoutAlbumFixture(p); layoutAlbumFixture(p);
    SGRHeaderInfo *pInfo = nil;
    SGRStretchHero *pHero = nil;
    findHeaderOverlays(p.header, &pInfo, &pHero);
    UIView *pPlay = [pInfo valueForKey:@"play"], *pName = [pInfo valueForKey:@"title"];
    CGFloat contentH = [pInfo stackedContentHeightForWidth:390];
    CGFloat squareFullH = 398 + contentH + SGRHeaderInfoBottom;
    CGFloat tallFullH = 528 + contentH + SGRHeaderInfoBottom;
    CGFloat portraitFullH = 701 + contentH + SGRHeaderInfoBottom;
    CGFloat baseNameY = pName.frame.origin.y, basePlayY = pPlay.frame.origin.y;
    CGFloat baseHeight = p.header.bounds.size.height, baseRowY = p.firstRow.frame.origin.y, baseHero = pHero.restHeight;
    HARNESS_CHECK(fabs(baseRowY - (baseHeight + 30)) <= 0.5);
    HARNESS_CHECK([p.stack customSpacingAfterView:p.anchor] == UIStackViewSpacingUseDefault);
    // Repeated relayout never accumulates offsets.
    layoutAlbumFixture(p); layoutAlbumFixture(p);
    HARNESS_CHECK(p.header.bounds.size.height == baseHeight && pName.frame.origin.y == baseNameY &&
                  pPlay.frame.origin.y == basePlayY && p.firstRow.frame.origin.y == baseRowY && pHero.restHeight == baseHero);

    if (fullCover) {
        HARNESS_CHECK(pHero.restHeight == 390 && fabs(pName.frame.origin.y - 398) <= 0.5);
        HARNESS_CHECK(fabs(baseHeight - squareFullH) <= 0.5 && fabs(baseRowY - (squareFullH + 30)) <= 0.5);
        HARNESS_CHECK(pPlay.frame.origin.y > CGRectGetMaxY(pName.frame) && CGRectGetMaxY(pPlay.frame) < p.header.bounds.size.height);
        HARNESS_CHECK(CGRectGetMaxY([pHero sgr_coverArea]) == 390);
        if (adaptive) {
            HARNESS_AWAIT([(SGRCoverReading *)[pHero valueForKey:@"coverReading"] final]);
            layoutAlbumFixture(p);
            HARNESS_CHECK(!renderOf(pHero));
        }
        HARNESS_CHECK(pHero.dissolveHeight > 0 && pHero.dissolveHeight <= 32.5);
        checkBottomBlueVisible(pHero, 390, 370, adaptive ? @"square static adaptive" : @"square static");
    } else {
        HARNESS_CHECK(fabs(baseHeight - 474) <= 0.5 && fabs(baseRowY - 504) <= 0.5 && pName.frame.origin.y < 390);
    }

    void (^checkBase)(void) = ^{
        layoutAlbumFixture(p); layoutAlbumFixture(p);
        HARNESS_CHECK([p.stack customSpacingAfterView:p.anchor] == UIStackViewSpacingUseDefault);
        HARNESS_CHECK(fabs(pName.frame.origin.y - baseNameY) <= 0.5 && fabs(pPlay.frame.origin.y - basePlayY) <= 0.5);
        HARNESS_CHECK(fabs(p.header.bounds.size.height - baseHeight) <= 0.5 && fabs(p.firstRow.frame.origin.y - baseRowY) <= 0.5);
        HARNESS_CHECK(fabs(pHero.restHeight - baseHero) <= 0.5);
    };
    void (^checkSquareMotion)(void) = ^{
        layoutAlbumFixture(p); layoutAlbumFixture(p);
        HARNESS_CHECK(fabs(pName.frame.origin.y - 398) <= 0.5 && pPlay.frame.origin.y > CGRectGetMaxY(pName.frame));
        HARNESS_CHECK(fabs(p.header.bounds.size.height - squareFullH) <= 0.5 && fabs(p.firstRow.frame.origin.y - (squareFullH + 30)) <= 0.5);
        HARNESS_CHECK(pHero.restHeight == 390 && pHero.dissolveHeight > 0 && pHero.dissolveHeight <= 32.5);
        HARNESS_CHECK(CGRectGetMaxY([pHero sgr_coverArea]) == 390);
        HARNESS_CHECK(CGSizeEqualToSize(p.cover.bounds.size, CGSizeMake(248, 248)));
    };
    void (^checkTallMotion)(void) = ^{
        layoutAlbumFixture(p); layoutAlbumFixture(p);
        HARNESS_CHECK(fabs(pName.frame.origin.y - 528) <= 0.5 && pPlay.frame.origin.y > CGRectGetMaxY(pName.frame));
        HARNESS_CHECK(fabs(p.header.bounds.size.height - tallFullH) <= 0.5 && fabs(p.firstRow.frame.origin.y - (tallFullH + 30)) <= 0.5);
        HARNESS_CHECK(pHero.restHeight == 520 && pHero.dissolveHeight > 0 && pHero.dissolveHeight <= 32.5);
        HARNESS_CHECK(CGRectGetMaxY([pHero sgr_coverArea]) == 520);
        HARNESS_CHECK(CGSizeEqualToSize(p.cover.bounds.size, CGSizeMake(248, 248)));
    };

    // 1. Square animation: reserves full 390pt space (including from Card mode) and preserves bottom blue detail.
    [pHero showMotion:square];
    checkBase();
    PageClip *sqClip = [pHero valueForKey:@"clip"];
    [sqClip playInFixture];
    checkSquareMotion();
    if (adaptive) {
        Page pg = {.page = p.page, .hero = pHero};
        HARNESS_AWAIT(fieldIsRed(pg));
        HARNESS_CHECK(pHero.dissolveHeight > 0 && pHero.dissolveHeight <= 32.5);
    }
    AVPlayer *sqPlayer = [sqClip valueForKey:@"player"];
    AVPlayerItemVideoOutput *sqOutput = [sqClip valueForKey:@"output"];
    HARNESS_AWAIT([sqOutput hasNewPixelBufferForItemTime:sqPlayer.currentItem.currentTime]);
    [sqClip leaveFixture];
    HARNESS_CHECK(sqClip.layer.contents);
    checkSquareMotion();
    checkBottomBlueVisible(pHero, 390, 370, fullCover ? @"square motion full" : @"square motion from card");
    [pHero sgr_dropMotion];
    checkBase();

    // 2. Tall 3:4 animation -> freeze failure recovery -> replace with square or drop -> restore cleanly.
    for (id replacement in @[NSNull.null, square]) {
        [pHero showMotion:tall];
        checkBase();
        PageClip *clip = [pHero valueForKey:@"clip"];
        [clip playInFixture];
        checkTallMotion();
        CGRect rest = pHero.frame;
        pHero.frame = CGRectMake(0, -40, 390, 560);
        HARNESS_CHECK(CGRectGetMaxY([pHero sgr_coverArea]) == 560);
        pHero.frame = rest;
        if (adaptive) {
            Page pg = {.page = p.page, .hero = pHero};
            HARNESS_AWAIT(fieldIsRed(pg));
            HARNESS_CHECK(pHero.dissolveHeight > 0 && pHero.dissolveHeight <= 32.5);
        }
        [clip pauseInFixture];
        checkTallMotion();
        AVPlayer *player = [clip valueForKey:@"player"];
        AVPlayerItemVideoOutput *output = [clip valueForKey:@"output"];
        HARNESS_AWAIT([output hasNewPixelBufferForItemTime:player.currentItem.currentTime]);
        [clip leaveFixture];
        HARNESS_CHECK(clip.layer.contents);
        checkTallMotion();
        checkBottomBlueVisible(pHero, 520, 500, fullCover ? @"tall motion full" : @"tall motion from card");

        // Offscreen freeze failure keeps page layout stable while falling back hero surface, then recovers.
        [clip playInFixture];
        Method copy = class_getInstanceMethod(AVPlayerItemVideoOutput.class, @selector(copyPixelBufferForItemTime:itemTimeForDisplay:));
        IMP failed = imp_implementationWithBlock(^CVPixelBufferRef(id out, CMTime time, CMTime *pts) { return NULL; });
        IMP real = method_setImplementation(copy, failed);
        [clip leaveFixture];
        method_setImplementation(copy, real);
        imp_removeBlock(failed);
        HARNESS_CHECK(!clip.layer.contents && clip.layer.opacity == 0);
        layoutAlbumFixture(p); layoutAlbumFixture(p);
        HARNESS_CHECK(fabs(p.header.bounds.size.height - tallFullH) <= 0.5 && fabs(p.firstRow.frame.origin.y - (tallFullH + 30)) <= 0.5);
        HARNESS_CHECK(fabs(pHero.restHeight - baseHero) <= 0.5);
        [clip playInFixture];
        checkTallMotion();

        if (replacement == NSNull.null) {
            [pHero sgr_dropMotion];
            checkBase();
        } else {
            [pHero showMotion:replacement];
            [(PageClip *)[pHero valueForKey:@"clip"] playInFixture];
            checkSquareMotion();
            [pHero sgr_dropMotion];
            checkBase();
        }
    }

    // 3. Imported 9:16 portrait animation: reserves full 693pt height (no 4:3 clip) and shows bottom blue quarter.
    [pHero showMotion:portrait];
    checkBase();
    PageClip *portraitClip = [pHero valueForKey:@"clip"];
    [portraitClip playInFixture];
    layoutAlbumFixture(p); layoutAlbumFixture(p);
    HARNESS_CHECK(fabs(pName.frame.origin.y - 701) <= 0.5 && pPlay.frame.origin.y > CGRectGetMaxY(pName.frame));
    HARNESS_CHECK(CGRectGetMaxY(pPlay.frame) < p.header.bounds.size.height);
    HARNESS_CHECK(fabs(p.header.bounds.size.height - portraitFullH) <= 0.5 && fabs(p.firstRow.frame.origin.y - (portraitFullH + 30)) <= 0.5);
    HARNESS_CHECK(pHero.restHeight == 693 && pHero.dissolveHeight > 0 && pHero.dissolveHeight <= 32.5);
    HARNESS_CHECK(CGRectGetMaxY([pHero sgr_coverArea]) == 693);
    AVPlayer *pPlayer = [portraitClip valueForKey:@"player"];
    AVPlayerItemVideoOutput *pOutput = [portraitClip valueForKey:@"output"];
    HARNESS_AWAIT([pOutput hasNewPixelBufferForItemTime:pPlayer.currentItem.currentTime]);
    [portraitClip leaveFixture];
    HARNESS_CHECK(portraitClip.layer.contents);
    layoutAlbumFixture(p); layoutAlbumFixture(p);
    checkBottomBlueVisible(pHero, 693, 670, fullCover ? @"9:16 portrait motion full" : @"9:16 portrait motion from card");
    [pHero sgr_dropMotion];
    checkBase();

    // 4. Imported 16:9 landscape animation: keeps 219pt full-frame height without horizontal crop,
    // stays at native 474/504 when native header already clears it, and recovers on drop/reuse.
    void (^checkLandscapeMotion)(void) = ^{
        layoutAlbumFixture(p); layoutAlbumFixture(p);
        HARNESS_CHECK(fabs(p.header.bounds.size.height - 474) <= 0.5 && fabs(p.firstRow.frame.origin.y - 504) <= 0.5);
        HARNESS_CHECK(pHero.restHeight == 219 && pHero.dissolveHeight > 0 && pHero.dissolveHeight <= 32.5);
        HARNESS_CHECK(pName.frame.origin.y >= 227 && pPlay.frame.origin.y > CGRectGetMaxY(pName.frame));
        HARNESS_CHECK(CGRectGetMaxY(pPlay.frame) < p.header.bounds.size.height);
        HARNESS_CHECK(CGRectGetMaxY([pHero sgr_coverArea]) == 219);
    };
    [pHero showMotion:landscape];
    checkBase();
    PageClip *landClip = [pHero valueForKey:@"clip"];
    [landClip playInFixture];
    checkLandscapeMotion();
    CGRect landRest = pHero.frame;
    pHero.frame = CGRectMake(0, -40, 390, 259);
    HARNESS_CHECK(CGRectGetMaxY([pHero sgr_coverArea]) == 259);
    pHero.frame = landRest;
    AVPlayer *lPlayer = [landClip valueForKey:@"player"];
    AVPlayerItemVideoOutput *lOutput = [landClip valueForKey:@"output"];
    HARNESS_AWAIT([lOutput hasNewPixelBufferForItemTime:lPlayer.currentItem.currentTime]);
    [landClip leaveFixture];
    HARNESS_CHECK(landClip.layer.contents);
    checkLandscapeMotion();
    checkLandscapeEdgesVisible(pHero, 219, fullCover ? @"16:9 landscape motion full" : @"16:9 landscape motion from card");
    [pHero sgr_dropMotion];
    checkBase();

    // 5. Tall 3:4 -> 16:9 landscape replacement and album reuse drop prior motion without accumulating offsets.
    [pHero showMotion:tall];
    [(PageClip *)[pHero valueForKey:@"clip"] playInFixture];
    checkTallMotion();
    [pHero showMotion:landscape];
    [(PageClip *)[pHero valueForKey:@"clip"] playInFixture];
    checkLandscapeMotion();
    [pHero playMotionForArtist:@"Reused Artist" album:@"Reused Album"];
    checkBase();

    // 6. Short regular-width iPad header (303pt available < 312pt beside cover) stays stacked without oscillating.
    AlbumPageFixture shortPad = makeAlbumPageFixture(bottomBandedStaticCover());
    shortPad.artHeight.constant = 152;
    shortPad.page.frame = CGRectMake(0, 0, 820, 1000);
    shortPad.header.regularPad = YES;
    setAlbumLaunchFlag(SGRKeyCoverBeside, YES, NO);
    layoutAlbumFixture(shortPad); layoutAlbumFixture(shortPad);
    SGRHeaderInfo *shortInfo = nil;
    SGRStretchHero *shortHero = nil;
    findHeaderOverlays(shortPad.header, &shortInfo, &shortHero);
    UIView *shortName = [shortInfo valueForKey:@"title"];
    CGFloat shortContentH = [shortInfo stackedContentHeightForWidth:820];
    CGFloat shortSquareH = 828 + shortContentH + SGRHeaderInfoBottom;
    CGFloat shortTallH = 1101 + shortContentH + SGRHeaderInfoBottom;
    for (int i = 0; i < 6; i++) {
        layoutAlbumFixture(shortPad);
        HARNESS_CHECK(CGRectIsEmpty([[shortHero valueForKey:@"besideFrame"] CGRectValue]));
        if (fullCover) {
            HARNESS_CHECK(shortHero.restHeight == 820 && fabs(shortName.frame.origin.y - 828) <= 0.5);
            HARNESS_CHECK(fabs(shortPad.header.bounds.size.height - shortSquareH) <= 0.5 &&
                          fabs(shortPad.firstRow.frame.origin.y - (shortSquareH + 30)) <= 0.5);
        } else {
            HARNESS_CHECK(fabs(shortPad.header.bounds.size.height - 378) <= 0.5 &&
                          fabs(shortPad.firstRow.frame.origin.y - 408) <= 0.5);
        }
    }
    [shortHero showMotion:tall];
    [(PageClip *)[shortHero valueForKey:@"clip"] playInFixture];
    layoutAlbumFixture(shortPad); layoutAlbumFixture(shortPad);
    for (int i = 0; i < 6; i++) {
        layoutAlbumFixture(shortPad);
        HARNESS_CHECK(CGRectIsEmpty([[shortHero valueForKey:@"besideFrame"] CGRectValue]));
        HARNESS_CHECK(shortHero.restHeight == 1093 && fabs(shortName.frame.origin.y - 1101) <= 0.5);
        HARNESS_CHECK(fabs(shortPad.header.bounds.size.height - shortTallH) <= 0.5 &&
                      fabs(shortPad.firstRow.frame.origin.y - (shortTallH + 30)) <= 0.5);
    }
    // Resizing from expanded phone width to short regular width measures 378pt without feedback and stays stable.
    shortPad.header.regularPad = NO;
    shortPad.page.frame = CGRectMake(0, 0, 390, 844);
    layoutAlbumFixture(shortPad); layoutAlbumFixture(shortPad);
    shortPad.page.frame = CGRectMake(0, 0, 820, 1000);
    shortPad.header.regularPad = YES;
    layoutAlbumFixture(shortPad); layoutAlbumFixture(shortPad);
    for (int i = 0; i < 4; i++) {
        layoutAlbumFixture(shortPad);
        HARNESS_CHECK(CGRectIsEmpty([[shortHero valueForKey:@"besideFrame"] CGRectValue]));
        HARNESS_CHECK(fabs(shortPad.header.bounds.size.height - shortTallH) <= 0.5 &&
                      fabs(shortPad.firstRow.frame.origin.y - (shortTallH + 30)) <= 0.5);
    }
    // Same-header native content growth (+18pt -> 396pt, 321pt available >= 312pt beside cover) clears the active
    // request and enters Cover Beside; shrinking back (-18pt -> 378pt, 303pt < 312pt) re-expands without oscillating.
    shortPad.groupHeight.constant = 84;
    layoutAlbumFixture(shortPad); layoutAlbumFixture(shortPad);
    for (int i = 0; i < 4; i++) {
        layoutAlbumFixture(shortPad);
        HARNESS_CHECK(!CGRectIsEmpty([[shortHero valueForKey:@"besideFrame"] CGRectValue]));
        HARNESS_CHECK(fabs(shortPad.header.bounds.size.height - 396) <= 0.5 &&
                      fabs(shortPad.firstRow.frame.origin.y - 426) <= 0.5);
    }
    shortPad.groupHeight.constant = 66;
    layoutAlbumFixture(shortPad); layoutAlbumFixture(shortPad);
    for (int i = 0; i < 4; i++) {
        layoutAlbumFixture(shortPad);
        HARNESS_CHECK(CGRectIsEmpty([[shortHero valueForKey:@"besideFrame"] CGRectValue]));
        HARNESS_CHECK(fabs(shortPad.header.bounds.size.height - shortTallH) <= 0.5 &&
                      fabs(shortPad.firstRow.frame.origin.y - (shortTallH + 30)) <= 0.5);
    }
    [shortHero sgr_dropMotion];
    layoutAlbumFixture(shortPad); layoutAlbumFixture(shortPad);
    if (fullCover) {
        HARNESS_CHECK(CGRectIsEmpty([[shortHero valueForKey:@"besideFrame"] CGRectValue]));
        HARNESS_CHECK(shortHero.restHeight == 820 && fabs(shortPad.header.bounds.size.height - shortSquareH) <= 0.5 &&
                      fabs(shortPad.firstRow.frame.origin.y - (shortSquareH + 30)) <= 0.5);
        // Same-header growth while static full-bleed request is active also restores to Cover Beside and back cleanly.
        shortPad.groupHeight.constant = 84;
        layoutAlbumFixture(shortPad); layoutAlbumFixture(shortPad);
        HARNESS_CHECK(!CGRectIsEmpty([[shortHero valueForKey:@"besideFrame"] CGRectValue]));
        HARNESS_CHECK(fabs(shortPad.header.bounds.size.height - 396) <= 0.5 &&
                      fabs(shortPad.firstRow.frame.origin.y - 426) <= 0.5);
        shortPad.groupHeight.constant = 66;
        layoutAlbumFixture(shortPad); layoutAlbumFixture(shortPad);
        HARNESS_CHECK(CGRectIsEmpty([[shortHero valueForKey:@"besideFrame"] CGRectValue]));
        HARNESS_CHECK(shortHero.restHeight == 820 && fabs(shortPad.header.bounds.size.height - shortSquareH) <= 0.5 &&
                      fabs(shortPad.firstRow.frame.origin.y - (shortSquareH + 30)) <= 0.5);
    } else {
        HARNESS_CHECK(CGRectIsEmpty([[shortHero valueForKey:@"besideFrame"] CGRectValue]));
        HARNESS_CHECK(fabs(shortPad.header.bounds.size.height - 378) <= 0.5 &&
                      fabs(shortPad.firstRow.frame.origin.y - 408) <= 0.5);
    }

    // 7. Ordinary Cover Beside on regular iPad clears height request and does not drift across repeated toggles.
    AlbumPageFixture pad = makeAlbumPageFixture(bottomBandedStaticCover());
    layoutAlbumFixture(pad); layoutAlbumFixture(pad);
    SGRHeaderInfo *padInfo = nil;
    SGRStretchHero *padHero = nil;
    findHeaderOverlays(pad.header, &padInfo, &padHero);
    UIView *padName = [padInfo valueForKey:@"title"];
    CGFloat padBaseHero = padHero.restHeight;
    [padHero showMotion:tall];
    [(PageClip *)[padHero valueForKey:@"clip"] playInFixture];
    pad.page.frame = CGRectMake(0, 0, 820, 1000);
    pad.header.regularPad = YES;
    layoutAlbumFixture(pad); layoutAlbumFixture(pad);
    HARNESS_CHECK(!CGRectIsEmpty([[padHero valueForKey:@"besideFrame"] CGRectValue]));
    HARNESS_CHECK(fabs(pad.header.bounds.size.height - 474) <= 0.5 && fabs(pad.firstRow.frame.origin.y - 504) <= 0.5);
    pad.header.regularPad = NO;
    pad.page.frame = CGRectMake(0, 0, 390, 844);
    layoutAlbumFixture(pad); layoutAlbumFixture(pad);
    HARNESS_CHECK(fabs(padName.frame.origin.y - 528) <= 0.5 && padHero.restHeight == 520);
    [padHero sgr_dropMotion];
    layoutAlbumFixture(pad); layoutAlbumFixture(pad);
    if (fullCover) HARNESS_CHECK(padHero.restHeight == 390 && fabs(padName.frame.origin.y - 398) <= 0.5);
    else HARNESS_CHECK(fabs(pad.header.bounds.size.height - 474) <= 0.5 && fabs(padHero.restHeight - padBaseHero) <= 0.5);
    HARNESS_CHECK(fabs(pad.firstRow.frame.origin.y - (pad.header.bounds.size.height + 30)) <= 0.5);

    // Same-width CoverBeside toggle on a two-line wrapped title never drifts static hero height.
    UILabel *drawnTitle = (UILabel *)padName;
    CGFloat glyphWidth = [@"W" sizeWithAttributes:@{NSFontAttributeName:drawnTitle.font}].width;
    pad.title.text = [@"" stringByPaddingToLength:(NSUInteger)floor(815 / glyphWidth) withString:@"W" startingAtIndex:0];
    pad.header.regularPad = YES;
    setAlbumLaunchFlag(SGRKeyCoverBeside, NO, NO);
    pad.page.frame = CGRectMake(0, 0, 820, 1000);
    layoutAlbumFixture(pad); layoutAlbumFixture(pad);
    CGFloat singleLine = [drawnTitle sizeThatFits:CGSizeMake(820, CGFLOAT_MAX)].height;
    CGFloat wrapped = [drawnTitle sizeThatFits:CGSizeMake(780, CGFLOAT_MAX)].height;
    HARNESS_CHECK(singleLine <= ceil(drawnTitle.font.lineHeight) && wrapped > singleLine && drawnTitle.bounds.size.height == ceil(wrapped));
    CGFloat stackedHero = padHero.restHeight;
    HARNESS_CHECK(CGRectIsEmpty([[padHero valueForKey:@"besideFrame"] CGRectValue]) && pad.header.bounds.size.width == 820);
    setAlbumLaunchFlag(SGRKeyCoverBeside, YES, NO);
    layoutAlbumFixture(pad); layoutAlbumFixture(pad);
    HARNESS_CHECK(!CGRectIsEmpty([[padHero valueForKey:@"besideFrame"] CGRectValue]));
    setAlbumLaunchFlag(SGRKeyCoverBeside, NO, NO);
    layoutAlbumFixture(pad); layoutAlbumFixture(pad);
    HARNESS_CHECK(CGRectIsEmpty([[padHero valueForKey:@"besideFrame"] CGRectValue]) && pad.header.bounds.size.width == 820);
    if (padHero.restHeight != stackedHero)
        HARNESS_FAIL(@"same-width CoverBeside toggle raised two-line static hero from %.0f to %.0f", stackedHero, padHero.restHeight);
    printf("[harness] PASS %s full-bleed album layout, bottom detail, motion transitions, reuse and preservation\n",
           fullCover ? (adaptive ? "full-screen adaptive" : "full-screen") : "card-mode");
}

@interface TallPageHost : UIResponder <UIApplicationDelegate>
@end
@implementation TallPageHost
- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)options {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *window = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 390, 844)];
        window.hidden = NO;
        checkTallPage(window, NO);
        exit(0);
    });
    return YES;
}
@end
