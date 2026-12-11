// Artist redesign: the Music list without the artist's videos (and, each on its own switch, without the Artist pick,
// the Release Countdown and About), and nothing of it painted over the field.
//
// Tree (trees/clean/artist/05.txt, the Music list top to bottom): Popular, Artist pick, Popular releases and
// its Show all, Featuring, Release Countdown, Music videos, Watch more from…, About, Artist playlists, Fans
// also like, Appears on. Every section is three Element_List cells in a row -- a 16pt spacer, a heading
// (Components.UI.SectionHeadingHome) and what the section holds -- and every kind of content carries an
// identifier of its own, in any language: Components.UI.RetrievalRowElementUI (tracks), PinnedItemUI (the
// pick), HomeCard (a carousel), UpcomingReleaseRow, CreatorBiographyCard (About),
// Components.UI.MusicVideoShelfHeader and WatchFeedCarouselEntryPointElement (videos).
//
// So the rule is by kind, never by the heading's words, which are the app's language: a hidden section's content
// reports no height, and so do the heading and the spacer in the two cells before it. They were sized before it, so
// the list is asked to lay out again once they are known. Every carousel is the same kind whatever it holds,
// so the carousels all stay; merch has a tab of its own, which ArtistField.x takes away. With a section's switch
// off (Artist.h) its content is any other cell and stays. The pick's, the countdown's and About's identifiers are
// strings of the 9.1.78 and 9.1.90 binaries (About's as its two labels', so it matches by prefix).
//
// A dropped cell is 0 tall but what it holds keeps the height it measured at, hidden and cut off by the
// cell: content squeezed to 0 breaks Spotify's required constraints on every pass (Album/AlbumSections.x).
//
// A release the user hid from an artist (ArtistHiddenReleases.h) is dropped the same way, alone, from that artist's
// Music list and from the Show all page opened from it. Which release a cell is comes from the model it renders
// (ArtistReleaseRow.swift), read again on every pass, so a reused or reloaded cell answers for what it shows now.
// Holding a release row offers to hide it (SGRArtistAddReleaseHold).
#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRAnimatedCovers.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Redesigned/Kit/SGRRefit.h"
#import "Artist.h"
#import "ArtistArtwork.h"
#import "ArtistHiddenReleases.h"
#import "Redesigned/Kit/SGRPlayingBarsView.h"
#import "Shared/Player/PlayerState.h"
#import "Shared/SpotifyMetadata/SGSpotifyAlbumIdentity.h"

static char kSettledKey, kKindsKey, kDroppedKey, kInvalidateKey;

// The "You liked" row's heart sits on a 24pt black disc at the avatar's corner, a ring on any field but black
// (device 2026-10-08). The disc goes; a soft shadow keeps the heart readable on the photo.
static void clearLikedBadge(UIView *cell) {
    SGForEachView(cell, ^(UIView *row) {
        if (![row.accessibilityIdentifier isEqualToString:@"Components.UI.LikedSongs.Row"]) return;
        SGForEachView(row, ^(UIView *disc) {
            CGSize size = disc.bounds.size;
            if (size.width > 30 || size.width != size.height || !SGIsBaseSurface(disc.layer.backgroundColor)) return;
            disc.backgroundColor = UIColor.clearColor;
            disc.clipsToBounds = NO;
            disc.layer.shadowColor = UIColor.blackColor.CGColor;
            disc.layer.shadowOpacity = 0.5;
            disc.layer.shadowRadius = 2;
            disc.layer.shadowOffset = CGSizeZero;
        });
    });
}
typedef NS_ENUM(NSInteger, SGRArtistCell) {
    SGRArtistCellOther,
    SGRArtistCellSpacer,
    SGRArtistCellHeading,
    // The sections with a switch, from here on: dropped with their heading and spacer while it is on.
    SGRArtistCellVideos,
    SGRArtistCellPick,
    SGRArtistCellCountdown,
    SGRArtistCellAbout,
};
static BOOL hidden[SGRArtistCellAbout + 1];   // by kind, read at launch
static __unsafe_unretained NSString *const dropped[] = {nil, nil, nil, @"the videos", @"the Artist pick", @"the Release Countdown", @"About"};

static BOOL listenersInAbout;

BOOL SGRArtistListenersInAbout(void) {
    return listenersInAbout && !hidden[SGRArtistCellAbout];
}

static SGRArtistCell kindOf(UIView *content, CGFloat height) {
    __block SGRArtistCell kind = SGRArtistCellOther;
    SGForEachView(content, ^(UIView *v) {
        NSString *identifier = v.accessibilityIdentifier;
        if (kind != SGRArtistCellOther || !identifier.length) return;
        if ([identifier isEqualToString:@"Components.UI.MusicVideoShelfHeader"] ||
            [identifier isEqualToString:@"Music-Videos.Video-Card-Carousel"] ||
            [identifier isEqualToString:@"WatchFeedCarouselEntryPointElement"]) kind = SGRArtistCellVideos;
        else if ([identifier isEqualToString:@"Components.UI.PinnedItemUI"]) kind = SGRArtistCellPick;
        else if ([identifier isEqualToString:@"Components.UI.UpcomingReleaseRow"]) kind = SGRArtistCellCountdown;
        else if ([identifier hasPrefix:@"Components.UI.CreatorBiographyCard"]) kind = SGRArtistCellAbout;
        else if ([identifier isEqualToString:@"Components.UI.SectionHeadingHome"]) kind = SGRArtistCellHeading;
    });
    if (kind == SGRArtistCellOther && height <= 16.5 && content.subviews.count <= 1) {
        __block BOOL empty = YES;
        SGForEachView(content, ^(UIView *v) { if (v.accessibilityIdentifier.length) empty = NO; });
        if (empty) kind = SGRArtistCellSpacer;
    }
    return kind;
}

static NSMutableDictionary<NSIndexPath *, NSNumber *> *kindsOf(UICollectionView *list) {
    NSMutableDictionary *kinds = objc_getAssociatedObject(list, &kKindsKey);
    if (!kinds) {
        kinds = [NSMutableDictionary dictionary];
        objc_setAssociatedObject(list, &kKindsKey, kinds, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return kinds;
}

static NSMutableSet<NSIndexPath *> *droppedOf(UICollectionView *list) {
    NSMutableSet *dropped = objc_getAssociatedObject(list, &kDroppedKey);
    if (!dropped) {
        dropped = [NSMutableSet set];
        objc_setAssociatedObject(list, &kDroppedKey, dropped, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return dropped;
}

static UICollectionView *listOf(UIView *cell) {
    for (UIView *v = cell.superview; v; v = v.superview) {
        if ([v isKindOfClass:UICollectionView.class]) return (UICollectionView *)v;
    }
    return nil;
}

static char kPageListKey;

// Bumped each time a different page is found. A cell measured before Spotify names its page keeps a NO only until then.
static NSInteger pagesFound;
static __weak UIView *lastPage;

// Whether the cell is a row of the page's own list: a card inside a carousel is a cell of the same class, and its row
// decides. Worked out once the cell is in a window and kept on it, since a cell never leaves its list nor the list its
// page; every cell of the class asks on every pass, Home's and Search's included. Kept as -1 for YES, or as
// pagesFound when it said NO.
static BOOL onPageList(UICollectionViewCell *cell) {
    NSNumber *known = objc_getAssociatedObject(cell, &kPageListKey);
    if (known.integerValue == -1) return YES;
    if (known && known.integerValue == pagesFound) return NO;
    UICollectionView *list = listOf(cell);
    UIView *page = list && ![listOf(list) isKindOfClass:UICollectionView.class] ? SGRArtistPageOf(cell) : nil;
    if (page && page != lastPage) {
        lastPage = page;
        pagesFound++;
    }
    if (cell.window) objc_setAssociatedObject(cell, &kPageListKey, @(page ? -1 : pagesFound), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return page != nil;
}

// The cell `back` items before `path` in the list, across the end of a section if it has to.
static NSIndexPath *before(UICollectionView *list, NSIndexPath *path, NSInteger back) {
    NSInteger section = path.section, item = path.item - back;
    while (item < 0 && section > 0) {
        section--;
        item += [list numberOfItemsInSection:section];
    }
    return item >= 0 ? [NSIndexPath indexPathForItem:item inSection:section] : nil;
}

// Derive suppression from the current kinds, not from index paths that used to hold hidden content.
// A heading can be measured before or after its content; either order reaches the same answer.
static void recordKind(UICollectionView *list, NSIndexPath *path, SGRArtistCell kind) {
    NSMutableDictionary *kinds = kindsOf(list);
    if (kinds[path] && [kinds[path] integerValue] == kind) return;
    kinds[path] = @(kind);
    NSMutableSet *dropped = [NSMutableSet set];
    for (NSIndexPath *content in kinds) {
        if ([kinds[content] integerValue] < SGRArtistCellVideos) continue;
        [dropped addObject:content];
        NSIndexPath *heading = before(list, content, 1);
        if (!heading || [kinds[heading] integerValue] != SGRArtistCellHeading) continue;
        [dropped addObject:heading];
        NSIndexPath *spacer = before(list, content, 2);
        if (spacer && [kinds[spacer] integerValue] == SGRArtistCellSpacer) [dropped addObject:spacer];
    }
    NSSet *previous = droppedOf(list);
    if ([dropped isEqualToSet:previous]) return;
    objc_setAssociatedObject(list, &kDroppedKey, dropped, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSMutableSet *pending = objc_getAssociatedObject(list, &kInvalidateKey);
    BOOL scheduled = pending != nil;
    if (!pending) pending = [NSMutableSet set];
    for (NSIndexPath *old in previous) if (![dropped containsObject:old]) [pending addObject:old];
    for (NSIndexPath *added in dropped) if (![previous containsObject:added]) [pending addObject:added];
    [pending removeObject:path];
    if (scheduled || !pending.count) return;
    objc_setAssociatedObject(list, &kInvalidateKey, pending, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak UICollectionView *weakList = list;
    dispatch_async(dispatch_get_main_queue(), ^{
        UICollectionView *current = weakList;
        if (objc_getAssociatedObject(current, &kInvalidateKey) != pending) return;
        objc_setAssociatedObject(current, &kInvalidateKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if ([current.collectionViewLayout isKindOfClass:UICollectionViewCompositionalLayout.class]) {
            for (NSIndexPath *item in pending) {
                if (![droppedOf(current) containsObject:item]) continue;
                SGRFitHeight(current.collectionViewLayout, item, 0);
            }
            [pending minusSet:droppedOf(current)];
        }
        SGRRefitItems(current, pending.allObjects);
    });
}

@interface SGRReleaseSizes : NSObject
@property (nonatomic) CGFloat height;
@property (nonatomic) CGFloat headingHeight;
@property (nonatomic) CGFloat width;
@property (nonatomic, copy) NSString *category;
@property (nonatomic) BOOL scheduled;
@property (nonatomic, strong) NSDictionary<NSIndexPath *, id> *rows;
@property (nonatomic, strong) NSMutableDictionary<NSIndexPath *, id> *measured;
@end
@implementation SGRReleaseSizes @end

static char kReleaseSizesKey;
static void forgetKinds(UICollectionView *list, NSIndexPath *first) {
    SGRReleaseSizes *sizes = objc_getAssociatedObject(list, &kReleaseSizesKey);
    if (sizes && !first)
        objc_setAssociatedObject(list, &kReleaseSizesKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    else if (sizes) {
        sizes.rows = nil;
        [sizes.measured removeAllObjects];
    }
    if (!objc_getAssociatedObject(list, &kKindsKey)) return;
    if (first) {
        NSMutableDictionary *kinds = kindsOf(list);
        for (NSIndexPath *path in kinds.allKeys) {
            if ([path compare:first] == NSOrderedAscending) continue;
            [kinds removeObjectForKey:path];
            [droppedOf(list) removeObject:path];
            [objc_getAssociatedObject(list, &kInvalidateKey) removeObject:path];
        }
        return;
    }
    objc_setAssociatedObject(list, &kKindsKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(list, &kDroppedKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(list, &kInvalidateKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

%hook UICollectionView
- (void)reloadData {
    forgetKinds((UICollectionView *)self, nil);
    %orig;
}
%end

%hook UICollectionViewLayout
- (void)prepareForCollectionViewUpdates:(NSArray<UICollectionViewUpdateItem *> *)updates {
    UICollectionView *list = ((UICollectionViewLayout *)self).collectionView;
    if (updates.count && (objc_getAssociatedObject(list, &kKindsKey) || objc_getAssociatedObject(list, &kReleaseSizesKey)))
        forgetKinds(list, SGRFirstChangedItem(updates));
    %orig;
}
%end

static NSMutableSet<NSString *> *sg_loggedMessages;
static UIView *itemView(UIView *view, BOOL (^matches)(UIView *)) {
    if (!view || [view isKindOfClass:UIScrollView.class]) return nil;
    if (matches(view)) return view;
    for (UIView *child in view.subviews) {
        UIView *found = itemView(child, matches);
        if (found) return found;
    }
    return nil;
}

static UIView *itemIdentifier(UIView *view, NSString *identifier) {
    return itemView(view, ^BOOL(UIView *v) { return [v.accessibilityIdentifier isEqual:identifier]; });
}

static NSString *visiblePopularURI(UIView *cell, UIView **listRow, UIView **art, UIView **wrapper, UIView **rank) {
    UIView *loaded = itemIdentifier(cell, @"Components.UI.RetrievalRowElementUI_Loaded");
    UIView *row = itemView(loaded, ^BOOL(UIView *v) {
        return [v.accessibilityIdentifier isEqual:@"Encore.ListRow"] || [NSStringFromClass(v.class) hasSuffix:@"ListRow"];
    });
    UIView *leading = itemView(row, ^BOOL(UIView *v) {
        return [NSStringFromClass(v.class) containsString:@"LeadingView"] || [v.accessibilityIdentifier hasSuffix:@".LeadingView"];
    });
    if (!itemView(leading, ^BOOL(UIView *sub) {
        return [sub isKindOfClass:UILabel.class] && ((UILabel *)sub).text.integerValue > 0;
    })) return nil;
    *art = itemIdentifier(row, @"Encore.ImageView");
    if (!*art) return nil;
    NSString *prefix = @"Components.UI.ContextMenuButton-";
    NSString *menu = itemView(row, ^BOOL(UIView *v) { return [v.accessibilityIdentifier hasPrefix:prefix]; }).accessibilityIdentifier;
    if (!menu) return nil;
    NSString *uri = [@"spotify:track:" stringByAppendingString:[menu substringFromIndex:prefix.length]];
    if (!SGSpotifyValidURI(uri, @"track")) return nil;
    *wrapper = itemIdentifier(row, @"Components.UI.PlayIndicator");
    if (!*wrapper) return nil;
    *listRow = row;
    if (rank) *rank = leading;
    // A faded rank still needs its watch: it can reappear without a cell layout.
    return SGRVisibleThroughRow(leading, row) ? uri : nil;
}

static void popularBars(UICollectionViewCell *cell) {
    if ([SGRExtraCovers() watch:cell]) {
        UIView *row, *art, *wrapper;
        NSString *uri = visiblePopularURI(cell, &row, &art, &wrapper, NULL);
        __weak UIView *weakCell = cell, *weakArt = art;
        [SGRExtraCovers() trackRow:cell artwork:uri ? art : nil track:uri valid:^BOOL {
            UIView *liveRow, *liveArt, *liveWrapper;
            NSString *live = visiblePopularURI(weakCell, &liveRow, &liveArt, &liveWrapper, NULL);
            return [uri isEqual:live] && liveArt == weakArt;
        }];
    }
    SGRWatchBarsRow(cell, SGRBarsArtist);
    if (SGRPlayingBarsEnabled()) {
        UIView *row, *art, *wrapper, *leading;
        NSString *uri = visiblePopularURI(cell, &row, &art, &wrapper, &leading);
        UICollectionView *list = listOf(cell);
        SGRObserveIndicator(cell, wrapper, row, leading, list, uri);
        if ([uri isEqual:SGURIString(SGPlayerState().track.URI)] && SGRVisibleThroughRow(wrapper, row)) {
            for (UICollectionViewCell *other in list.visibleCells) {
                if (other == cell) continue;
                UIView *otherRow, *otherArt, *otherWrapper;
                if ([uri isEqual:visiblePopularURI(other, &otherRow, &otherArt, &otherWrapper, NULL)] && SGRVisibleThroughRow(otherWrapper, otherRow)) {
                    SGRWithdrawBars(other);
                    SGRWithdrawBars(cell);
                    return;
                }
            }
            SGRArtworkBars(cell, row, art, wrapper);
            return;
        }
    }
    SGRWithdrawBars(cell);
}
#define kLogFormat @"redesign artist: %@"

#pragma mark - releases the user hid

// ArtistReleaseRow.swift, looked up by name like the other Swift readers.
@interface SGRArtistReleaseRow : NSObject
+ (id)rowOf:(UIView *)content;
+ (NSDictionary<NSIndexPath *, id> *)rowsIn:(UICollectionView *)list controller:(UIViewController *)controller;
@end

static Class releasesController;   // CreatorPages_ReleasesPageImpl.ReleasesViewController, Show all's (9.2.2, 9.2.4)
static NSHashTable<UICollectionView *> *releaseLists;   // lists asked for an artist's releases, asked again on a change
static char kOriginKey, kHoldKey;

// The artist page a Show all list was opened from: the page in the navigation stack's entry right under the one
// holding the list's Releases controller. nil for any other list, or a Show all reached some other way.
static UIViewController *showAllController(UICollectionView *list) {
    if (!releasesController || ![list.accessibilityIdentifier isEqualToString:@"Releases.Page.CollectionView"]) return nil;
    UIResponder *responder = list.nextResponder;
    while (responder && ![responder isKindOfClass:UIViewController.class]) responder = responder.nextResponder;
    return [responder isKindOfClass:releasesController] ? (UIViewController *)responder : nil;
}

static UIView *showAllOrigin(UICollectionView *list) {
    UIViewController *controller = showAllController(list);
    if (!controller) return nil;
    UINavigationController *navigation = controller.navigationController;
    UIViewController *entry = controller;
    while (entry.parentViewController && entry.parentViewController != navigation) entry = entry.parentViewController;
    NSUInteger index = [navigation.viewControllers indexOfObjectIdenticalTo:entry];
    if (index == NSNotFound || index == 0) return nil;
    UIView *below = navigation.viewControllers[index - 1].viewIfLoaded;
    return below ? SGFindRemembered(below, &kOriginKey, ^BOOL(UIView *view) { return SGRArtistPageOf(view) == view; }) : nil;
}

// The cell's content view is the ElementContentView its content configuration made (9.2.2: CollectionViewCell >
// ElementContentView > ElementView).
static id releaseRow(UICollectionViewCell *cell) {
    id row = [NSClassFromString(@"SGRArtistReleaseRow") rowOf:cell.contentView];
    return row == NSNull.null || SGSpotifyValidURI(row, @"album") ? row : nil;
}

// The artist page whose releases the list `cell` is in lists: the page of its own Music list, or the one a Show all
// was opened from.
static UIView *releasesPage(UICollectionViewCell *cell, BOOL onPage) {
    return onPage ? SGRArtistPageOf(cell) : showAllOrigin(listOf(cell));
}

// Offscreen release slots stay estimated until UIKit has a preferred size. Submit the snapshot's
// slots after the current fitting pass, without materializing cells or resetting the rest of the page.
static void scheduleReleaseFit(UICollectionView *list, SGRReleaseSizes *sizes) {
    if (!sizes || sizes.scheduled) return;
    sizes.scheduled = YES;
    __weak UICollectionView *weakList = list;
    dispatch_async(dispatch_get_main_queue(), ^{
        sizes.scheduled = NO;
        UICollectionView *current = weakList;
        if (!current || objc_getAssociatedObject(current, &kReleaseSizesKey) != sizes) return;
        UIView *owner = SGRArtistPageOf(current) ?: showAllOrigin(current);
        if (!owner) return;
        NSString *artist = SGRArtistPageArtist(owner, NULL);
        NSDictionary *hiddenAlbums = artist ? SGRArtistHiddenReleases()[artist] : nil;
        UICollectionViewLayout *layout = current.collectionViewLayout;
        if (![layout isKindOfClass:UICollectionViewCompositionalLayout.class]) {
            SGRRefitItems(current, sizes.measured.allKeys);
            return;
        }
        if (!sizes.rows) {
            NSDictionary *rows = [NSClassFromString(@"SGRArtistReleaseRow") rowsIn:current controller:showAllController(current)];
            for (NSIndexPath *path in sizes.measured) {
                if (![rows[path] isEqual:sizes.measured[path]]) {
                    rows = nil;
                    break;
                }
            }
            sizes.rows = rows;
        }
        NSDictionary *rows = sizes.rows ?: sizes.measured;
        for (NSIndexPath *path in rows) {
            id album = rows[path];
            if (album == NSNull.null) {
                if (sizes.headingHeight) SGRFitHeight(layout, path, sizes.headingHeight);
            } else if (sizes.height && SGSpotifyValidURI(album, @"album")) {
                SGRFitHeight(layout, path, hiddenAlbums[album] ? 0 : sizes.height);
            }
        }
    });
}

static void measureRelease(UICollectionView *list, UICollectionViewCell *cell, id row, UICollectionViewLayoutAttributes *result) {
    NSIndexPath *path = result.indexPath;
    CGFloat height = result.size.height;
    if (!path || height <= 0) return;
    SGRReleaseSizes *sizes = objc_getAssociatedObject(list, &kReleaseSizesKey);
    NSString *category = cell.traitCollection.preferredContentSizeCategory;
    if (!sizes || sizes.width != result.size.width || ![sizes.category isEqual:category]) {
        sizes = [SGRReleaseSizes new];
        sizes.width = result.size.width;
        sizes.category = category;
        sizes.measured = [NSMutableDictionary dictionary];
        objc_setAssociatedObject(list, &kReleaseSizesKey, sizes, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [releaseLists addObject:list];
    }
    BOOL first = !sizes.measured.count;
    BOOL changed = sizes.rows && ![sizes.rows[path] isEqual:row];
    if (changed) sizes.rows = nil;
    sizes.measured[path] = row;
    if (![list.collectionViewLayout isKindOfClass:UICollectionViewCompositionalLayout.class]) return;
    BOOL heading = row == NSNull.null;
    CGFloat slot = heading ? sizes.headingHeight : sizes.height;
    // The loading row has a smaller thumbnail than its replacement. It shares the loaded row's slot.
    // Use one line box for all of Show all's headings, including when the script changes.
    if (height < slot && (heading || !SGRArtistRowTitle(cell.contentView).length))
        result.size = CGSizeMake(result.size.width, slot);
    if (height > slot || first || changed) {
        if (heading) sizes.headingHeight = MAX(slot, height);
        else sizes.height = MAX(slot, height);
        scheduleReleaseFit(list, sizes);
    }
}

static void refitReleaseLists(UIView *page) {
    for (UICollectionView *list in releaseLists) {
        if (!page || SGRArtistPageOf(list) == page || showAllOrigin(list) == page)
            scheduleReleaseFit(list, objc_getAssociatedObject(list, &kReleaseSizesKey));
    }
}

// What a hold on `cell` would hide, read as it is held (SGRHeldRelease).
static NSString *heldRelease(UICollectionViewCell *cell, NSString **artist, NSString **title, NSString **name) {
    UIView *page = releasesPage(cell, onPageList(cell));
    NSString *owner = page ? SGRArtistPageArtist(page, name) : nil;
    id album = owner ? releaseRow(cell) : nil;
    if (!album || album == NSNull.null) return nil;
    *artist = owner;
    if (title) *title = SGRArtistRowTitle(cell.contentView) ?: SGRFirstLabelText(cell.contentView);
    return album;
}

static void watchReleaseHold(UICollectionViewCell *cell, BOOL onPage) {
    if (objc_getAssociatedObject(cell, &kHoldKey)) return;
    UICollectionView *list = listOf(cell);
    if (!onPage && !showAllOrigin(list)) return;
    SGRArtistAddReleaseHold(cell, ^NSString *(UICollectionViewCell *held, NSString **artist, NSString **title, NSString **name) {
        return heldRelease(held, artist, title, name);
    });
    objc_setAssociatedObject(cell, &kHoldKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static UICollectionViewLayoutAttributes *dropCell(UICollectionViewCell *cell, UICollectionViewLayoutAttributes *result) {
    SGRCollapseCell(cell, MAX(1, result.size.height), &kSettledKey);
    result.size = CGSizeMake(result.size.width, 0);
    return result;
}

%hook _TtC12Element_List18CollectionViewCell
- (UICollectionViewLayoutAttributes *)preferredLayoutAttributesFittingAttributes:(UICollectionViewLayoutAttributes *)attributes {
    UICollectionViewCell *cell = (UICollectionViewCell *)self;
    // Only the page's own list: a card inside a carousel is a cell of the same class, and its row decides.
    BOOL page = onPageList(cell) && attributes.indexPath;
    UICollectionView *list = listOf(cell);
    UIView *owner = !attributes.indexPath ? nil : page ? SGRArtistPageOf(cell) : showAllOrigin(list);
    id row = owner ? releaseRow(cell) : nil;
    BOOL release = row && row != NSNull.null && SGRArtistReleaseHidden(SGRArtistPageArtist(owner, NULL), row);
    if (!page) {
        if (!release && objc_getAssociatedObject(cell, &kSettledKey)) SGRRestoreCell(cell, &kSettledKey);
        UICollectionViewLayoutAttributes *result = %orig;
        if (row) measureRelease(list, cell, row, result);
        if (release) {
            SGLogOnce(&sg_loggedMessages, @"a hidden release dropped from Show all", kLogFormat);
            return dropCell(cell, result);
        }
        return result;
    }
    UICollectionViewLayoutAttributes *result = %orig;
    NSIndexPath *path = attributes.indexPath;
    if (row) measureRelease(list, cell, row, result);
    UIView *content = cell.contentView.subviews.firstObject ?: cell.contentView;
    SGRArtistCell kind = kindOf(content, result.size.height);
    BOOL hide = kind >= SGRArtistCellVideos && hidden[kind];
    if (kind >= SGRArtistCellVideos && !hide) kind = SGRArtistCellOther;
    recordKind(list, path, kind);

    if (hide) {
        SGLogOnce(&sg_loggedMessages, [dropped[kind] stringByAppendingString:@" dropped from the Music list"], kLogFormat);
    }
    if (release) SGLogOnce(&sg_loggedMessages, @"a hidden release dropped from the Music list", kLogFormat);
    if (!hide && !release && ![droppedOf(list) containsObject:path]) {
        if (objc_getAssociatedObject(cell, &kSettledKey)) SGRRestoreCell(cell, &kSettledKey);
        return result;
    }
    return dropCell(cell, result);
}

// The cell's own passes size the content to the cell again.
- (void)layoutSubviews {
    %orig;
    UICollectionViewCell *cell = (UICollectionViewCell *)self;
    NSNumber *settled = objc_getAssociatedObject(self, &kSettledKey);
    if (settled) SGRCollapseCell(cell, settled.doubleValue, &kSettledKey);
    BOOL onPage = onPageList(cell);
    watchReleaseHold(cell, onPage);
    if (onPage) {
        popularBars(cell);
        // What the cell paints over the field -- the "You liked" row, every carousel's collection and the
        // fade Popular's "See more" draws over its last track (device, trees/continuous/3.txt 2026-09-18).
        SGRClearCellPaint(cell);
        clearLikedBadge(cell);
    } else SGRForgetBarsRow(cell, SGRBarsArtist);
}

- (void)didMoveToWindow {
    %orig;
    SGRBarsRowMoved((UIView *)self);
}
- (void)prepareForReuse {
    [SGRExtraCovers() forget:(UIView *)self];
    SGRForgetBarsRow((UIView *)self, SGRBarsArtist);
    %orig;
    if (objc_getAssociatedObject(self, &kSettledKey)) SGRRestoreCell((UICollectionViewCell *)self, &kSettledKey);
}
%end

%ctor {
    if (!SGRedesignedUI()) return;
    hidden[SGRArtistCellVideos] = SGEnabled(SGRKeyArtistHideVideos);
    hidden[SGRArtistCellPick] = SGHidden(SGRKeyArtistHidePick);
    hidden[SGRArtistCellCountdown] = SGHidden(SGRKeyArtistHideCountdown);
    hidden[SGRArtistCellAbout] = SGHidden(SGRKeyArtistHideAbout);
    listenersInAbout = SGFlag(SGRKeyArtistListenersInAbout, NO);
    releasesController = NSClassFromString(@"CreatorPages_ReleasesPageImpl.ReleasesViewController");
    releaseLists = [NSHashTable weakObjectsHashTable];
    [NSNotificationCenter.defaultCenter addObserverForName:SGRArtistHiddenReleasesDidChange object:nil queue:nil usingBlock:^(NSNotification *note) {
        refitReleaseLists(nil);
    }];
    [NSNotificationCenter.defaultCenter addObserverForName:SGRArtistPageArtistDidChange object:nil queue:nil usingBlock:^(NSNotification *note) {
        if (SGRArtistHiddenReleases().count) refitReleaseLists(note.object);
    }];
    %init;
    SGRequireClasses(@[@"_TtC12Element_List18CollectionViewCell"]);
}
