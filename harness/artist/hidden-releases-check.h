// `verify-hidden-releases`: a release saved hidden before the page opened drops once the header names the artist,
// not before. A release hidden by holding its row -- a finger's touches through UIKit's recognizers (../tabbar/touch.m),
// against the hold Spotify keeps on every row -- leaves the artist's Music list and the Show all page opened from it,
// and only it -- not the other releases, not a track row, not the same album under a model the redesign does not
// know -- through a reload that hands its cell to another row, and comes back on both when shown again. The rows carry
// 9.2.2's models under Spotify's module names (release-rows-*.swift).
#import "Redesigned/Artist/ArtistHiddenReleases.h"
#import "../tabbar/touch.h"
#import "../shared/scroll-list.h"

// Spotify's own hold on a row (RetrievalRowElement's didLongPressRow), inside the cell as on the phone; each one that
// begins is noted by the title of its row.
static NSMutableArray<NSString *> *nativeHolds;
@interface SGRNativeRowHold : NSObject @end
@implementation SGRNativeRowHold
+ (void)held:(UILongPressGestureRecognizer *)hold {
    if (hold.state == UIGestureRecognizerStateBegan) [nativeHolds addObject:hold.name];
}
@end

@interface SGRCreatorReleaseFixture : NSObject
+ (UIView *)releaseRow:(NSString *)album downloaded:(BOOL)downloaded in:(UICollectionViewCell *)cell;
+ (UIView *)trackRow:(NSString *)track in:(UICollectionViewCell *)cell;
+ (UIView *)legacyReleaseRow:(NSString *)album in:(UICollectionViewCell *)cell;
@end

@interface SGRReleasesPageFixture : NSObject
+ (UIView *)releaseRow:(NSString *)album albumV4:(BOOL)albumV4 in:(UICollectionViewCell *)cell;
+ (UIView *)titleRow:(NSString *)title in:(UICollectionViewCell *)cell;
+ (UIViewController *)controller;
+ (void)setAlbums:(NSArray<NSString *> *)albums on:(UIViewController *)controller;
@end

static NSString *const kHiddenArtist = @"spotify:artist:7n2wHs1TKAczGzO7Dd2rGr";
static NSString *const kAlbumShawn = @"spotify:album:4uLU6hMCjMI75M1A2tKUQC";
static NSString *const kAlbumWonder = @"spotify:album:7cR5j6Ix5nMyrmT9JDsGSd";
static NSString *const kAlbumHandwritten = @"spotify:album:2QRedhP5RmKJiJ1i8VgDGR";

// Gives `cell` a fixture row's content configuration, as Element_List does, so its contentView is the
// ElementContentView the configuration made; its ElementView gets the row's title where Spotify's rows have it, and
// Spotify's hold. NO for any other row.
static BOOL configureReleaseFixture(NSArray *item, UICollectionViewCell *cell, CGFloat width) {
    NSString *kind = item[0];
    UIView *content = [kind isEqual:@"Fixture.Release"] ? [SGRCreatorReleaseFixture releaseRow:item[3] downloaded:NO in:cell]
        : [kind isEqual:@"Fixture.Downloaded"] ? [SGRCreatorReleaseFixture releaseRow:item[3] downloaded:YES in:cell]
        : [kind isEqual:@"Fixture.Track"] ? [SGRCreatorReleaseFixture trackRow:item[3] in:cell]
        : [kind isEqual:@"Fixture.Legacy"] ? [SGRCreatorReleaseFixture legacyReleaseRow:item[3] in:cell]
        : [kind isEqual:@"Fixture.ShowAll"] ? [SGRReleasesPageFixture releaseRow:item[3] albumV4:NO in:cell]
        : [kind isEqual:@"Fixture.ShowAllV4"] ? [SGRReleasesPageFixture releaseRow:item[3] albumV4:YES in:cell]
        : [kind isEqual:@"Fixture.Title"] ? [SGRReleasesPageFixture titleRow:item[2] in:cell] : nil;
    if (!content) return NO;
    HARNESS_CHECK(content == cell.contentView);
    UIView *element = content.subviews.firstObject;
    for (UIView *old in element.subviews) [old removeFromSuperview];
    for (UIGestureRecognizer *old in element.gestureRecognizers) [element removeGestureRecognizer:old];
    UILongPressGestureRecognizer *native = [[UILongPressGestureRecognizer alloc] initWithTarget:SGRNativeRowHold.class action:@selector(held:)];
    native.name = item[2];
    [element addGestureRecognizer:native];
    UIView *title = [[UIView alloc] initWithFrame:CGRectMake(72, 8, width - 88, 20)];
    title.accessibilityIdentifier = @"EncoreConsumerMobile.View.Granular.Title";
    UILabel *text = [[UILabel alloc] initWithFrame:title.bounds];
    text.text = item[2];
    text.textColor = UIColor.whiteColor;
    [title addSubview:text];
    [element addSubview:title];
    return YES;
}

static NSArray<NSArray *> *hiddenReleasesMusicList(void) {
    return @[@[@"Components.UI.SectionHeadingHome", @36, @"Popular releases"],
             @[@"Fixture.Release", @64, @"Shawn", kAlbumShawn],
             @[@"Fixture.Release", @64, @"Wonder", kAlbumWonder],
             @[@"Fixture.Downloaded", @64, @"Handwritten", kAlbumHandwritten],
             @[@"Fixture.Track", @64, @"Stitches", @"spotify:track:5673WA8EEUSPx1ir26lhGW"],
             @[@"Fixture.Legacy", @64, @"Wonder, another model", kAlbumWonder]];
}

// Each item's height in `list`, with the title it shows: 0 only for "Wonder".
static void expectOnlyWonderDropped(UICollectionView *list, NSArray<NSArray *> *items, BOOL dropped) {
    [list layoutIfNeeded];
    for (NSUInteger i = 0; i < items.count; i++) {
        NSIndexPath *path = [NSIndexPath indexPathForItem:(NSInteger)i inSection:0];
        CGFloat height = [list layoutAttributesForItemAtIndexPath:path].size.height;
        UICollectionViewCell *cell = [list cellForItemAtIndexPath:path];
        BOOL wonder = dropped && [items[i][2] isEqual:@"Wonder"];
        CGFloat expected = wonder ? 0 : [items[i][1] doubleValue];
        if (fabs(height - expected) > 0.5 || cell.contentView.hidden != wonder)
            HARNESS_FAIL(@"%@ is %.1fpt (content hidden %d), not %.1fpt with Wonder dropped=%d", items[i][2], height, cell.contentView.hidden, expected, dropped);
    }
}

static BOOL wonderHeight(UICollectionView *list, NSArray<NSArray *> *items, CGFloat height) {
    [list layoutIfNeeded];
    for (NSUInteger i = 0; i < items.count; i++) {
        if (![items[i][2] isEqual:@"Wonder"]) continue;
        return fabs([list layoutAttributesForItemAtIndexPath:[NSIndexPath indexPathForItem:(NSInteger)i inSection:0]].size.height - height) < 0.5;
    }
    return NO;
}

static UILongPressGestureRecognizer *holdOn(UICollectionViewCell *cell) {
    for (UIGestureRecognizer *recognizer in cell.gestureRecognizers)
        if ([recognizer isKindOfClass:UILongPressGestureRecognizer.class]) return (UILongPressGestureRecognizer *)recognizer;
    return nil;
}

// Whether a hold on the row would engage: what UIKit asks the recognizer before it gives it a touch.
static BOOL holdEngages(UICollectionViewCell *cell) {
    UILongPressGestureRecognizer *hold = holdOn(cell);
    return hold && [hold.delegate gestureRecognizer:hold shouldReceiveTouch:[UITouch new]];
}

// A finger held on `cell` until `done`, then lifted.
static void holdRow(UICollectionViewCell *cell, NSString *what, BOOL (^done)(void), dispatch_block_t then) {
    UIWindow *window = cell.window;
    CGPoint point = [cell convertPoint:CGPointMake(CGRectGetMidX(cell.bounds), 16) toView:nil];
    if (![[window hitTest:point withEvent:nil] isDescendantOfView:cell]) HARNESS_FAIL(@"a finger at %@ misses the row for %@", NSStringFromCGPoint(point), what);
    UITouch *touch = SGHarnessTouchDown(window, point);
    HarnessWhen(what, done, ^{
        SGHarnessTouchUp(touch, point);
        then();
    });
}

static UILabel *labelTitled(UIView *root, NSString *text) {
    if ([root isKindOfClass:UILabel.class] && [((UILabel *)root).text isEqual:text]) return (UILabel *)root;
    for (UIView *sub in root.subviews) {
        UILabel *found = labelTitled(sub, text);
        if (found) return found;
    }
    return nil;
}

static void verifyHeldRelease(UINavigationController *navigation, UICollectionView *list, SGRListSource *source);
static void verifyDroppedRelease(UINavigationController *navigation, UICollectionView *list, SGRListSource *source);

static void verifyDiscographyScroll(UINavigationController *navigation) {
    UIViewController *releases = [SGRReleasesPageFixture controller];
    UICollectionView *list = scrollList(releases.view, 120);
    list.accessibilityIdentifier = @"Releases.Page.CollectionView";
    SGRListSource *source = [SGRListSource new];
    NSMutableArray *albums = [NSMutableArray array], *rows = [NSMutableArray array];
    NSMutableArray *heights = [NSMutableArray array];
    for (NSInteger i = 0; i < 24; i++) {
        NSString *uri = i == 20 ? kAlbumWonder : [NSString stringWithFormat:@"spotify:album:%022ld", (long)i];
        [albums addObject:uri];
        [rows addObject:@[@"Fixture.ShowAll", @72, @"Release", uri]];
        [heights addObject:i == 20 ? @0 : @72];
    }
    [SGRReleasesPageFixture setAlbums:albums on:releases];
    source.items = rows;
    static char sourceKey;
    objc_setAssociatedObject(list, &sourceKey, source, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    list.dataSource = source;
    [navigation pushViewController:releases animated:NO];
    HarnessWhen(@"first discography rows", ^BOOL { return list.visibleCells.count > 0; }, ^{
        SGRArtistSetReleaseHidden(kHiddenArtist, kAlbumWonder, @"Wonder", @"Shawn Mendes", YES);
        dispatch_async(dispatch_get_main_queue(), ^{
            scrollExpect(list, 0, heights, YES);
            CGFloat end = 23 * 72 - list.bounds.size.height;
            for (CGFloat y = 144; y < end; y += 144) {
                list.contentOffset = CGPointMake(0, y);
                scrollExpect(list, y, heights, YES);
            }
            for (CGFloat y = end; y > 0; y -= 144) {
                list.contentOffset = CGPointMake(0, y);
                scrollExpect(list, y, heights, YES);
            }
            list.contentOffset = CGPointZero;
            scrollExpect(list, 0, heights, YES);
            SGRArtistSetReleaseHidden(kHiddenArtist, kAlbumWonder, nil, nil, NO);
            dispatch_async(dispatch_get_main_queue(), ^{
                heights[20] = @72;
                scrollExpect(list, 0, heights, YES);
                NSLog(@"[harness] PASS artist hidden releases: Music and Show all, reuse, offscreen hide/show and stable scroll");
                exit(0);
            });
        });
    });
}

static void scrollMusic(UICollectionView *list, NSArray<NSNumber *> *heights, CGFloat y, CGFloat step,
                        UINavigationController *navigation) {
    list.contentOffset = CGPointMake(0, y);
    [list layoutIfNeeded];
    // A video row can suppress its already measured heading and spacer on the next main-queue turn.
    dispatch_async(dispatch_get_main_queue(), ^{
        CGFloat end = [[heights valueForKeyPath:@"@sum.self"] doubleValue] - list.bounds.size.height;
        scrollExpect(list, y, heights, step < 0 || y == end);
        if (y == end && step > 0) {
            [list.collectionViewLayout invalidateLayout];
            scrollExpect(list, end, heights, YES);
            scrollMusic(list, heights, end - step, -step, navigation);
        } else if (step < 0 && y == 0) {
            verifyDiscographyScroll(navigation);
        } else {
            scrollMusic(list, heights, step > 0 ? MIN(y + step, end) : MAX(y + step, 0), step, navigation);
        }
    });
}

static void verifyMusicScroll(UINavigationController *navigation, UICollectionView *flow, SGRListSource *source) {
    UICollectionView *list = scrollList(flow.superview, 150);
    [flow removeFromSuperview];
    NSMutableArray *items = [NSMutableArray array], *heights = [NSMutableArray array];
    for (NSInteger i = 0; i < 24; i++) {
        if (i == 8) {
            [items addObjectsFromArray:@[@[@"", @16], @[@"Components.UI.SectionHeadingHome", @36, @"Videos"],
                                         @[@"Components.UI.MusicVideoShelfHeader", @224]]];
            [heights addObjectsFromArray:@[@0, @0, @0]];
        }
        NSString *title = [NSString stringWithFormat:@"Track %ld", (long)i];
        [items addObject:@[@"Components.UI.RetrievalRowElementUI", @64, title]];
        [heights addObject:@64];
    }
    source.items = items;
    list.dataSource = source;
    scrollMusic(list, heights, 0, 128, navigation);
}

static void verifyHiddenReleases(UINavigationController *navigation, UIView *header, UICollectionView *list, SGRListSource *source) {
    NSArray<NSArray *> *items = source.items;
    // Saved hidden before the page opened, and the header has not named the artist yet: nothing drops until it does.
    expectOnlyWonderDropped(list, items, NO);
    HARNESS_CHECK(!SGRArtistPageArtist(SGRArtistPageOf(list), NULL));
    SGRFindByIdentifier(header, @"Components.UI.ContextMenuButton", NULL).accessibilityIdentifier = @"Components.UI.ContextMenuButton-7n2wHs1TKAczGzO7Dd2rGr";
    [header setNeedsLayout];
    HarnessWhen(@"the release saved hidden dropped once the header named the artist", ^BOOL { return wonderHeight(list, items, 0); }, ^{
        expectOnlyWonderDropped(list, items, YES);
        SGRArtistSetReleaseHidden(kHiddenArtist, kAlbumWonder, nil, nil, NO);
        HarnessWhen(@"the Music list showed the release again", ^BOOL { return wonderHeight(list, items, 64); }, ^{
            verifyHeldRelease(navigation, list, source);
        });
    });
}

static void verifyHeldRelease(UINavigationController *navigation, UICollectionView *list, SGRListSource *source) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSArray<NSArray *> *items = source.items;
    expectOnlyWonderDropped(list, items, NO);
    for (NSUInteger i = 0; i < items.count; i++) {
        UICollectionViewCell *cell = [list cellForItemAtIndexPath:[NSIndexPath indexPathForItem:(NSInteger)i inSection:0]];
        BOOL release = [@[@"Fixture.Release", @"Fixture.Downloaded"] containsObject:items[i][0]];
        if (holdEngages(cell) != release) HARNESS_FAIL(@"a hold on %@ engages: %d", items[i][2], holdEngages(cell));
    }

    nativeHolds = [NSMutableArray array];
    UICollectionViewCell *track = [list cellForItemAtIndexPath:[NSIndexPath indexPathForItem:4 inSection:0]];
    UICollectionViewCell *wonder = [list cellForItemAtIndexPath:[NSIndexPath indexPathForItem:2 inSection:0]];
    // A track row keeps Spotify's hold.
    holdRow(track, @"Spotify's hold on the track row", ^BOOL { return [nativeHolds containsObject:@"Stitches"]; }, ^{
        HARNESS_CHECK(!navigation.presentedViewController);
        holdRow(wonder, @"the hide sheet from holding the release", ^BOOL {
            return [navigation.presentedViewController isKindOfClass:UIAlertController.class];
        }, ^{
            UIAlertController *sheet = (UIAlertController *)navigation.presentedViewController;
            HARNESS_CHECK([sheet.title isEqual:@"Wonder"]);
            UIAlertAction *hide = sheet.actions.firstObject;
            HARNESS_CHECK([hide.title isEqual:@"Hide release"] && hide.style == UIAlertActionStyleDestructive);
            HarnessWhen(@"the hide sheet presented", ^BOOL {
                return sheet.view.window && !sheet.isBeingPresented && labelTitled(sheet.view, @"Hide release").window;
            }, ^{
                UILabel *label = labelTitled(sheet.view, @"Hide release");
                SGHarnessTap(label.window, [label convertPoint:CGPointMake(CGRectGetMidX(label.bounds), CGRectGetMidY(label.bounds)) toView:nil]);
                HarnessWhen(@"the sheet's Hide release hid the release", ^BOOL {
                    return !navigation.presentedViewController && [defaults dictionaryForKey:SGRKeyArtistHiddenReleases] != nil;
                }, ^{
                    HARNESS_CHECK(([[defaults dictionaryForKey:SGRKeyArtistHiddenReleases] isEqual:@{kHiddenArtist: @{kAlbumWonder: @[@"Wonder", @"Shawn Mendes"]}}]));
                    if ([nativeHolds containsObject:@"Wonder"]) HARNESS_FAIL(@"Spotify's hold began on the release the sheet was for");
                    verifyDroppedRelease(navigation, list, source);
                });
            });
        });
    });
}

static void verifyDroppedRelease(UINavigationController *navigation, UICollectionView *list, SGRListSource *source) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSArray<NSArray *> *items = source.items;
    HarnessWhen(@"the hidden release dropped from the Music list", ^BOOL { return wonderHeight(list, items, 0); }, ^{
        expectOnlyWonderDropped(list, items, YES);
        // Every row moves: the cells, the dropped one with them, go to other releases.
        source.items = @[items[0], items[2], items[1], items[4], items[3], items[5]];
        [list reloadData];
        HarnessWhen(@"the reloaded Music list laid out", ^BOOL { return list.visibleCells.count == items.count && wonderHeight(list, source.items, 0); }, ^{
            expectOnlyWonderDropped(list, source.items, YES);

            UIViewController *releases = [SGRReleasesPageFixture controller];
            UICollectionViewFlowLayout *flow = [UICollectionViewFlowLayout new];
            flow.minimumLineSpacing = 0;
            flow.estimatedItemSize = CGSizeMake(list.bounds.size.width, 60);
            UICollectionView *showAll = [[UICollectionView alloc] initWithFrame:navigation.view.bounds collectionViewLayout:flow];
            showAll.accessibilityIdentifier = @"Releases.Page.CollectionView";
            [showAll registerClass:_TtC12Element_List18CollectionViewCell.class forCellWithReuseIdentifier:@"cell"];
            SGRListSource *showAllSource = [SGRListSource new];
            showAllSource.items = @[@[@"Fixture.Title", @48, @"Albums"], @[@"Fixture.ShowAll", @72, @"Shawn", kAlbumShawn],
                                    @[@"Fixture.ShowAllV4", @72, @"Wonder", kAlbumWonder], @[@"Fixture.ShowAll", @72, @"Handwritten", kAlbumHandwritten]];
            static char sourceKey;
            objc_setAssociatedObject(showAll, &sourceKey, showAllSource, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            showAll.dataSource = showAllSource;
            [releases.view addSubview:showAll];
            [navigation pushViewController:releases animated:NO];
            HarnessWhen(@"Show all dropped the hidden release", ^BOOL {
                return showAll.visibleCells.count == showAllSource.items.count && wonderHeight(showAll, showAllSource.items, 0);
            }, ^{
                expectOnlyWonderDropped(showAll, showAllSource.items, YES);
                for (NSUInteger i = 0; i < showAllSource.items.count; i++) {
                    UICollectionViewCell *cell = [showAll cellForItemAtIndexPath:[NSIndexPath indexPathForItem:(NSInteger)i inSection:0]];
                    if (holdEngages(cell) != (i != 0)) HARNESS_FAIL(@"a hold on Show all's %@ engages: %d", showAllSource.items[i][2], holdEngages(cell));
                }
                SGRArtistSetReleaseHidden(kHiddenArtist, kAlbumWonder, nil, nil, NO);
                HARNESS_CHECK(![defaults objectForKey:SGRKeyArtistHiddenReleases]);
                HarnessWhen(@"Show all brought the release back", ^BOOL { return wonderHeight(showAll, showAllSource.items, 72); }, ^{
                    expectOnlyWonderDropped(showAll, showAllSource.items, NO);
                    [navigation popViewControllerAnimated:NO];
                    HarnessWhen(@"the Music list brought the release back", ^BOOL { return wonderHeight(list, source.items, 64); }, ^{
                        expectOnlyWonderDropped(list, source.items, NO);
                        verifyMusicScroll(navigation, list, source);
                    });
                });
            });
        });
    });
}
