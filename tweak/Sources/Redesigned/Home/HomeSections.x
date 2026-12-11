// Home redesign: of the sections the feed sends, only the music ones stay: the grid of shortcuts, the
// DJ and the shelves of cards (Recents, Jump back in, Your playlists, New releases, the mixes, For fans
// of...). Every other section reports no height, so the list closes up around it: the medium density
// previews (a video or an episode playing muted under Unmute and Watch full episode, or a playlist to
// Preview), a heading over one of those (Fitness for you, Videos from your top artists), the episode
// cards, and any kind the server adds later.
//
// An allow list, as for the cards under the player (Redesigned/Player/PlayerCards.x): the feed is the
// server's, and a new kind should not turn up on a redesigned Home.
//
// Tree (trees/clean/home/10.txt): a section is an Element_List.CollectionViewCell of the page's list whose
// first subview is an ElementContentView over Home_EvoPageImpl.HomeStructure, then an
// ElementView<HomeStructure>, then the section's own root, which names its kind:
//   Home_CarouselKit.TouchCancellingCollectionView     a shelf of SimpleCards under a heading (:2274)
//   UICollectionView with no identifier                 the shortcuts grid, Home_AnchorsAndShortcutsKit cells (01.txt:33)
//   UICollectionView id=ActionCardCarouselElement        episode cards (:696)
//   UIStackView                                         a heading over the DJ card's LazyElementView (01.txt:460),
//                                                       or over a medium density card (:973, :1443)
//   Discovery_MediumDensityCardKit.MediumCardAnimatingLayout   a preview card (:1300, :1746, :1882)
//
// The DJ stays without its heading ("Your own personal DJ" over a card that says DJ): the stack is a plain
// UIStackView, so the heading's LazyElementView is hidden before the cell is measured and the stack closes up.
//
// A dropped section must also stop being estimated in the compositional layout. Returning zero only from the
// cell leaves UIKit recreating and self-sizing that cell at its original estimate on subsequent layout passes.
// Keep one absolute-height layout item for every snapshot item, including during animated differences.
#import <objc/runtime.h>
#import <objc/message.h>
#import "Core/SGCore.h"
#import "Shared/WireGuard/SGWGABI.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Home.h"

typedef NS_ENUM(NSInteger, SGRHomeKind) {
    SGRHomeKindPending,   // the section's root is not in the cell yet: left as it is
    SGRHomeKindKeep,
    SGRHomeKindDrop,
};

static char kCollapsedKey, kListState, kLatestReceipt, kHeadingStackKey, kRestoreHeadingKey;

@interface SGRHomeStoreReceipt : NSObject
@property (atomic) BOOL returned;
@property (nonatomic, strong) id inputGeneration;
@end
@implementation SGRHomeStoreReceipt
@end

@interface SGRHomeSectionsState : NSObject
@property (nonatomic, weak) UICollectionView *list;
@property (nonatomic, weak) UICollectionViewLayout *layout;
@property (nonatomic, weak) id source;
@property (nonatomic, strong) SGRHomeStoreReceipt *receipt;
@property (nonatomic, strong) NSMutableIndexSet *known, *dropped;
@property (nonatomic, strong) NSIndexSet *modelSections;
@property (nonatomic, strong) NSIndexPath *banner;
@property (nonatomic, strong) NSHashTable<UICollectionViewCell *> *refit;
@property (nonatomic, strong) CADisplayLink *link;
@property (nonatomic, strong) id backgroundObserver, foregroundObserver;
@property BOOL modelRead, hasModel, dirty, refitVisible, notify, scheduled, background;
- (void)requestDrain;
- (void)drain;
- (void)stopLink;
@end
@interface SGRHomeDrainWake : NSObject
@property (nonatomic, weak) SGRHomeSectionsState *owner;
@end
@implementation SGRHomeDrainWake
- (void)tick:(CADisplayLink *)link { [_owner drain]; }
@end

@interface SGRHomeFeed : NSObject
+ (NSArray *)sectionsOf:(id)page;
+ (NSArray *)sectionsOf:(id)page items:(NSArray *)identifiers generation:(id)generation;
@end
@interface __UIDiffableDataSource : NSObject
@end

static SGRHomeKind kindForEntry(id entry);

// UIKit's private diffable internals differ between iOS releases; a missing one leaves the model unavailable
// (cells then classify themselves) instead of an unrecognized selector in every diffable list of the app.
static id sendIfAnswered(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    Method method = class_getInstanceMethod(object_getClass(object), selector);
    return SGWGMethodMatches(method, "@", @[]) ? ((id (*)(id, SEL))objc_msgSend)(object, selector) : nil;
}

static UICollectionView *homeListOf(id source) {
    id list = sendIfAnswered(source, @"_collectionView");
    if (![list isKindOfClass:UICollectionView.class]) return nil;
    return [((UICollectionView *)list).delegate isKindOfClass:NSClassFromString(@"_TtC16Home_EvoPageImpl33EvoLoadableResourceViewController")] ? list : nil;
}

static NSArray *captureModel(UICollectionView *list, id source, id generation) {
    SEL itemSelector = @selector(itemIdentifierForIndexPath:);
    NSArray *model = nil;
    if (generation && [source respondsToSelector:@selector(numberOfSectionsInCollectionView:)] &&
        [source respondsToSelector:@selector(collectionView:numberOfItemsInSection:)]
        && SGWGMethodMatches(class_getInstanceMethod(object_getClass(source), itemSelector), "@", @[@"@"])) {
        NSMutableArray *identifiers = [NSMutableArray array];
        NSInteger count = [(id<UICollectionViewDataSource>)source numberOfSectionsInCollectionView:list];
        for (NSInteger section = 0; section < count; section++) {
            id identifier = [(id<UICollectionViewDataSource>)source collectionView:list numberOfItemsInSection:section] ?
                ((id (*)(id, SEL, NSIndexPath *))objc_msgSend)(source, itemSelector, [NSIndexPath indexPathForItem:0 inSection:section]) : nil;
            [identifiers addObject:identifier ?: NSNull.null];
        }
        model = [SGRHomeFeed sectionsOf:list.delegate items:identifiers generation:generation];
    }
    return model;
}

#pragma mark - the dropped sections' layout

static id installedSource(UICollectionView *list) {
    id wrapper = list.dataSource;
    Class impl = NSClassFromString(@"__UIDiffableDataSource");
    if ([wrapper isKindOfClass:impl]) return wrapper;
    if (![wrapper isKindOfClass:UICollectionViewDiffableDataSource.class]) return nil;
    id source = sendIfAnswered(wrapper, @"impl") ?: sendIfAnswered(wrapper, @"_impl");
    if (!source) {
        Ivar ivar = class_getInstanceVariable(object_getClass(wrapper), "_impl");
        const char *type = ivar ? ivar_getTypeEncoding(ivar) : NULL;
        if (type && type[0] == '@') source = object_getIvar(wrapper, ivar);
    }
    return [source isKindOfClass:impl] ? source : nil;
}

static SGRHomeSectionsState *stateForList(UICollectionView *list) {
    if (!list || !NSThread.isMainThread) return nil;
    SGRHomeSectionsState *state = objc_getAssociatedObject(list, &kListState);
    id source = [list.delegate isKindOfClass:NSClassFromString(@"_TtC16Home_EvoPageImpl33EvoLoadableResourceViewController")] ? installedSource(list) : nil;
    SGRHomeStoreReceipt *receipt = objc_getAssociatedObject(source, &kLatestReceipt);
    if (!receipt) {
        if (state) {
            [state stopLink];
            objc_setAssociatedObject(list, &kListState, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        return nil;
    }
    if (!state) {
        state = [SGRHomeSectionsState new];
        state.list = list;
        objc_setAssociatedObject(list, &kListState, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    BOOL changed = state.source != source || state.receipt != receipt;
    if (changed) {
        state.dirty |= state.dropped.count != 0;
        if (state.source != source) [state.refit removeAllObjects];
        else for (UICollectionViewCell *cell in state.refit.allObjects)
            if (![cell isDescendantOfView:list]) [state.refit removeObject:cell];
        state.source = source;
        state.receipt = receipt;
        state.known = [NSMutableIndexSet indexSet];
        state.dropped = [NSMutableIndexSet indexSet];
        state.banner = nil;
        state.modelRead = NO;
        state.hasModel = NO;
        state.modelSections = nil;
        state.notify = YES;
    }
    if (state.layout != list.collectionViewLayout) {
        state.layout = list.collectionViewLayout;
        [state.refit removeAllObjects];
    }
    if (changed) [state requestDrain];
    return state;
}

static void publishModel(SGRHomeSectionsState *state) {
    SGRHomeStoreReceipt *receipt = state.receipt;
    if (!receipt.returned || !receipt.inputGeneration || state.modelRead) return;
    state.modelRead = YES;
    UICollectionView *list = state.list;
    NSArray *model = captureModel(list, state.source, receipt.inputGeneration);
    if (!model || stateForList(list) != state || state.receipt != receipt) return;
    NSMutableIndexSet *classified = [NSMutableIndexSet indexSet];
    [model enumerateObjectsUsingBlock:^(id entry, NSUInteger i, BOOL *stop) {
        if ([entry isKindOfClass:NSArray.class] && [entry count] == 3 && [entry[2] isKindOfClass:NSIndexPath.class])
            state.banner = entry[2];
        if ([state.known containsIndex:i]) return;
        SGRHomeKind kind = kindForEntry(entry);
        if (kind != SGRHomeKindPending) [classified addIndex:i];
        if (kind == SGRHomeKindDrop) {
            [state.dropped addIndex:i];
            state.dirty = YES;
        }
    }];
    state.modelSections = classified;
    state.hasModel = YES;
    state.notify = YES;
    [state requestDrain];
}

static BOOL settled(SGRHomeSectionsState *state) {
    return state.receipt.returned && !sendIfAnswered(state.source, @"currentTransaction") && !state.list.hasUncommittedUpdates &&
        state.receipt == objc_getAssociatedObject(state.source, &kLatestReceipt);
}

id SGRHomeArtworkSlots(UICollectionView *list, NSIndexPath **banner, NSIndexPath **shelf, NSIndexPath **playlist) {
    SGRHomeSectionsState *state = stateForList(list);
    if (!state.hasModel || !settled(state)) return nil;
    if (banner) *banner = state.banner;
    // 9.2.2's shelf identifies its campaign, not the URI of a particular carousel item.
    if (shelf) *shelf = nil;
    if (playlist) *playlist = nil;
    return state.receipt;
}

@implementation SGRHomeSectionsState
- (instancetype)init {
    if (!(self = [super init])) return nil;
    _refit = [NSHashTable weakObjectsHashTable];
    _background = UIApplication.sharedApplication.applicationState == UIApplicationStateBackground;
    __weak typeof(self) weak = self;
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    _backgroundObserver = [center addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        dispatch_block_t stop = ^{ weak.background = YES; [weak stopLink]; };
        if (NSThread.isMainThread) stop(); else dispatch_async(dispatch_get_main_queue(), stop);
    }];
    _foregroundObserver = [center addObserverForName:UIApplicationWillEnterForegroundNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        dispatch_async(dispatch_get_main_queue(), ^{ weak.background = NO; [weak requestDrain]; });
    }];
    return self;
}
- (void)stopLink { [_link invalidate]; _link = nil; }
- (void)dealloc {
    [_link invalidate];
    [NSNotificationCenter.defaultCenter removeObserver:_backgroundObserver];
    [NSNotificationCenter.defaultCenter removeObserver:_foregroundObserver];
}
- (void)requestDrain {
    if (_scheduled || _link || _background || !_list.window || !(_dirty || _notify || _refit.count)) return;
    _scheduled = YES;
    __weak typeof(self) weak = self;
    dispatch_async(dispatch_get_main_queue(), ^{ weak.scheduled = NO; [weak drain]; });
}
- (void)drain {
    UICollectionView *list = _list;
    if (!list.window || _background || stateForList(list) != self || !(_dirty || _notify || _refit.count)) {
        [self stopLink];
        return;
    }
    if (!settled(self)) {
        if (!_link) {
            SGRHomeDrainWake *wake = [SGRHomeDrainWake new];
            wake.owner = self;
            _link = [CADisplayLink displayLinkWithTarget:wake selector:@selector(tick:)];
            [_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
        }
        return;
    }
    [self stopLink];
    UICollectionViewLayout *layout = _layout;
    SGRHomeStoreReceipt *epoch = _receipt;
    if (_refitVisible) {
        _refitVisible = NO;
        for (UICollectionViewCell *cell in list.visibleCells) [_refit addObject:cell];
    }
    NSArray *cells = _refit.allObjects;
    NSMutableArray *paths = [NSMutableArray array];
    for (UICollectionViewCell *cell in cells) {
        NSIndexPath *path = [list indexPathForCell:cell];
        if (!path) continue;
        [cell invalidateIntrinsicContentSize];
        [cell setNeedsLayout];
        [paths addObject:path];
    }
    if (stateForList(list) != self || epoch != _receipt || layout != list.collectionViewLayout || !settled(self)) {
        [self requestDrain];
        return;
    }
    BOOL geometry = _dirty, notify = _notify;
    _dirty = _notify = NO;
    [_refit removeAllObjects];
    if (paths.count) {
        UICollectionViewLayoutInvalidationContext *ctx = [[[layout.class invalidationContextClass] alloc] init];
        [ctx invalidateItemsAtIndexPaths:paths];
        [layout invalidateLayoutWithContext:ctx];
    }
    if (geometry && stateForList(list) == self && epoch == _receipt && layout == list.collectionViewLayout) {
        if (settled(self)) [layout invalidateLayout];
        else { _dirty = YES; [self requestDrain]; }
    }
    if (notify && SGBelowiOS26()) SGRHomeContentChanged(list);
}
@end

static NSMapTable<UIView *, UICollectionView *> *followingLists;

static BOOL isFollowingList(UICollectionView *list) {
    if (!followingLists.count) return NO;
    for (UIView *v = list.superview; v; v = v.superview)
        if ([followingLists objectForKey:v] == list) return YES;
    return NO;
}

static void refitFeed(UICollectionView *list) {
    if (!list) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        SGRHomeSectionsState *state = stateForList(list);
        if (state) {
            state.dirty = state.refitVisible = YES;
            [state requestDrain];
        } else [list.collectionViewLayout invalidateLayout];
    });
}

static void resolveFilter(NSNotification *note) {
    UICollectionView *next = note.userInfo[SGRHomeFollowingListKey];
    UICollectionView *old = [followingLists objectForKey:note.object];
    if (old == next) return;
    if (next) {
        if (!followingLists) followingLists = [NSMapTable weakToWeakObjectsMapTable];
        [followingLists setObject:next forKey:note.object];
    } else [followingLists removeObjectForKey:note.object];
    refitFeed(old);
    refitFeed(next);
}

static BOOL sectionDrops(UICollectionViewCompositionalLayout *layout, NSInteger section) {
    SGRHomeSectionsState *state = stateForList(layout.collectionView);
    if (state.layout != layout) return NO;
    publishModel(state);
    return [state.dropped containsIndex:section] && !isFollowingList(state.list);
}

// `layout` gives the layout once it is made. Hidden content has no estimated items to recreate.
static UICollectionViewCompositionalLayoutSectionProvider withoutDroppedSections(UICollectionViewCompositionalLayoutSectionProvider inner,
                                                                               UICollectionViewCompositionalLayout *(^layout)(void)) {
    return ^NSCollectionLayoutSection *(NSInteger section, id<NSCollectionLayoutEnvironment> environment) {
        UICollectionViewCompositionalLayout *owner = layout();
        if (sectionDrops(owner, section)) {
            NSCollectionLayoutSize *size = [NSCollectionLayoutSize
                sizeWithWidthDimension:[NSCollectionLayoutDimension fractionalWidthDimension:1]
                heightDimension:[NSCollectionLayoutDimension absoluteDimension:0]];
            return [NSCollectionLayoutSection sectionWithGroup:
                [NSCollectionLayoutGroup verticalGroupWithLayoutSize:size subitems:@[[NSCollectionLayoutItem itemWithLayoutSize:size]]]];
        }
        return inner(section, environment);
    };
}

%hook UICollectionViewCompositionalLayout
- (UICollectionViewLayoutAttributes *)layoutAttributesForItemAtIndexPath:(NSIndexPath *)path {
    UICollectionViewLayoutAttributes *attributes = %orig;
    if (attributes || !sectionDrops(self, path.section)) return attributes;
    // UIKit can omit even a standard item when its entire group has zero extent.
    // Diffable transitions still query it by index path, outside the visible rect.
    UICollectionView *list = ((UICollectionViewLayout *)self).collectionView;
    if (path.section >= list.numberOfSections || path.item >= [list numberOfItemsInSection:path.section]) return nil;
    attributes = [UICollectionViewLayoutAttributes layoutAttributesForCellWithIndexPath:path];
    attributes.frame = CGRectMake(0, 0, list.bounds.size.width, 0);
    attributes.hidden = YES;
    return attributes;
}
- (instancetype)initWithSectionProvider:(UICollectionViewCompositionalLayoutSectionProvider)provider
                          configuration:(UICollectionViewCompositionalLayoutConfiguration *)configuration {
    if (!provider) return %orig;
    __block __weak UICollectionViewCompositionalLayout *made = nil;
    UICollectionViewCompositionalLayout *layout = %orig(withoutDroppedSections(provider, ^{ return made; }), configuration);
    made = layout;
    return layout;
}
- (instancetype)initWithSectionProvider:(UICollectionViewCompositionalLayoutSectionProvider)provider {
    if (!provider) return %orig;
    __block __weak UICollectionViewCompositionalLayout *made = nil;
    UICollectionViewCompositionalLayout *layout = %orig(withoutDroppedSections(provider, ^{ return made; }));
    made = layout;
    return layout;
}
%end

// UIKit's transaction identifies the input generation even when committing advances the state ID.
// Resolve that generation once on main; layouts must not retry an unavailable model.
static SGRHomeStoreReceipt *beginStore(id source) {
    SGRHomeStoreReceipt *receipt = [SGRHomeStoreReceipt new];
    objc_setAssociatedObject(source, &kLatestReceipt, receipt, OBJC_ASSOCIATION_RETAIN);
    return receipt;
}
static void finishStore(id source, SGRHomeStoreReceipt *receipt) {
    if (NSThread.isMainThread) {
        id transaction = sendIfAnswered(source, @"currentTransaction");
        receipt.inputGeneration = sendIfAnswered(sendIfAnswered(sendIfAnswered(sendIfAnswered(transaction, @"finalSnapshot"), @"impl"), @"state"), @"generationID");
    }
    receipt.returned = YES;
    dispatch_block_t reconcile = ^{
        SGRHomeSectionsState *state = stateForList(homeListOf(source));
        publishModel(state);
        [state requestDrain];
    };
    if (NSThread.isMainThread) reconcile(); else dispatch_async(dispatch_get_main_queue(), reconcile);
}

%group HomeStore
%hook __UIDiffableDataSource
- (void)_storeState:(id)state {
    SGRHomeStoreReceipt *receipt = beginStore(self);
    %orig;
    finishStore(self, receipt);
}
%end
%end
%hook UICollectionView
- (void)didMoveToWindow {
    %orig;
    SGRHomeSectionsState *state = objc_getAssociatedObject(self, &kListState);
    if (self.window) [state requestDrain]; else [state stopLink];
}
%end

static UICollectionView *listAround(UIView *view) {
    for (UIView *v = view.superview; v; v = v.superview)
        if ([v isKindOfClass:UICollectionView.class]) return (UICollectionView *)v;
    return nil;
}

static BOOL isSection(UIView *content) {
    return [listAround(content).delegate isKindOfClass:NSClassFromString(@"_TtC16Home_EvoPageImpl33EvoLoadableResourceViewController")];
}

static NSMutableSet<NSString *> *sg_loggedMessages;
#define kLogFormat @"redesign home: %@"

// The shortcuts grid names no identifier; episode cards and whatever else comes as a bare list do.
static SGRHomeKind gridKind(UICollectionView *grid) {
    if (grid.accessibilityIdentifier.length) return SGRHomeKindDrop;
    UIView *cell = grid.visibleCells.firstObject;
    // A grid the list sized before it laid its own cells out: nothing but the shortcuts has come as one.
    if (cell && !SGRFindByIdentifier(cell, @"Shortcut.Card.Home", NULL)) return SGRHomeKindDrop;
    return SGHidden(SGRKeyHomeHideShortcuts) ? SGRHomeKindDrop : SGRHomeKindKeep;
}

// The previews (a video or a playlist playing as Home scrolls) are medium density cards, on their own or under a
// heading; the song suggestions are Spotify's content evaluation carousel. Each stays only when asked for.
static BOOL containsCard(UIView *root, Class cls) {
    if ([root isKindOfClass:cls]) return YES;
    if ([root isKindOfClass:UICollectionView.class]) return NO;
    for (UIView *child in root.subviews) if (containsCard(child, cls)) return YES;
    return NO;
}

static BOOL containsDJCard(UIView *root) {
    return containsCard(root, NSClassFromString(@"_TtGC13Element_UIKit15LazyElementViewVV22Discovery_DJElementKit12DJMDCElement5Props_")) ||
        containsCard(root, NSClassFromString(@"_TtC30Discovery_MediumDensityCardKit9DJMDCView"));
}

// Decide before constructing cells where the model names the kind. In particular, a hidden music preview
// must never be materialized merely because collapsing shelves brought it into the viewport: Spotify's
// DataElement can ask for its not-yet-ready data while creating the cell, before self-sizing can hide it.
static SGRHomeKind kindForEntry(id entry) {
    if (![entry isKindOfClass:NSArray.class]) return SGRHomeKindPending;
    NSString *kind = entry[0];
    if ([kind isEqual:@"yourDJ"]) return SGHidden(SGRKeyHomeHideDJ) ? SGRHomeKindDrop : SGRHomeKindKeep;
    if ([kind isEqual:@"fullBleedBanner"] && [entry count] == 3 && SGBelowiOS26() && SGUseLegacyGlass()) return SGRHomeKindKeep;
    if ([kind isEqualToString:@"musicPreview"] || [kind isEqualToString:@"singlePreview"] ||
        [kind isEqualToString:@"prereleasePreview"] || [kind isEqualToString:@"associatedPreview"])
        return SGHidden(SGRKeyHomePreviews) ? SGRHomeKindKeep : SGRHomeKindDrop;
    if ([kind isEqualToString:@"contentEvaluationList"]) return SGHidden(SGRKeyHomeSongSuggestions) ? SGRHomeKindKeep : SGRHomeKindDrop;
    if ([kind isEqualToString:@"shortcuts"]) return SGHidden(SGRKeyHomeHideShortcuts) ? SGRHomeKindDrop : SGRHomeKindKeep;
    if ([kind isEqualToString:@"shelf"] || [kind isEqualToString:@"recents"]) {
        NSArray *heading = entry[1];
        if (heading.count != 2) return SGRHomeKindPending;
        NSString *identity = SGRHomeShelfIdentityFrom(heading[0], heading[1]);
        SGRHomeNoteShelf(identity);
        return SGRHomeShelfHidden(identity) ? SGRHomeKindDrop : SGRHomeKindKeep;
    }
    return SGRHomeKindPending;
}

// A LazyElementView names the element it will hold before it holds it.
static SGRHomeKind stackKind(UIStackView *stack) {
    if (SGHidden(SGRKeyHomePreviews) && containsCard(stack, NSClassFromString(@"Discovery_MediumDensityCardKit.MediumCardAnimatingLayout")))
        return SGRHomeKindKeep;
    return stack.arrangedSubviews.count >= 2 ? SGRHomeKindDrop : SGRHomeKindPending;
}

// A shelf stays unless its heading names one that is switched off; one with no heading to read yet stays, and
// HomeHeadings.x asks the cell to measure again once there is one.
static SGRHomeKind shelfKind(UIView *shelf) {
    NSString *identity = SGRHomeShelfIdentity(shelf);
    if (!identity) return SGRHomeKindKeep;
    SGRHomeNoteShelf(identity);
    return SGRHomeShelfHidden(identity) ? SGRHomeKindDrop : SGRHomeKindKeep;
}

// Before the cell is measured, so the height it reports is without the heading.
static void restoreDJHeading(UIView *content) {
    dispatch_block_t restore = objc_getAssociatedObject(content, &kRestoreHeadingKey);
    if (!restore) return;
    objc_setAssociatedObject(content, &kRestoreHeadingKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(content, &kHeadingStackKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    restore();
}

static void dropDJHeading(UIView *content) {
    UIStackView *stack = (UIStackView *)content.subviews.firstObject.subviews.firstObject;
    BOOL dj = [stack isKindOfClass:UIStackView.class] && containsDJCard(stack);
    if (dj && objc_getAssociatedObject(content, &kHeadingStackKey) == stack) return;
    restoreDJHeading(content);
    if (!dj) return;
    for (UIView *part in stack.arrangedSubviews) {
        if (part.hidden || part != stack.arrangedSubviews.firstObject ||
            stack.arrangedSubviews.count != 2 || !containsDJCard(stack.arrangedSubviews.lastObject)) continue;
        NSUInteger index = [stack.arrangedSubviews indexOfObjectIdenticalTo:part];
        CGFloat alpha = part.alpha;
        BOOL interactive = part.userInteractionEnabled;
        [stack removeArrangedSubview:part];
        part.alpha = 0;
        part.userInteractionEnabled = NO;
        objc_setAssociatedObject(content, &kHeadingStackKey, stack, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(content, &kRestoreHeadingKey, ^{
            part.alpha = alpha;
            part.userInteractionEnabled = interactive;
            if (part.superview == stack && ![stack.arrangedSubviews containsObject:part])
                [stack insertArrangedSubview:part atIndex:MIN(index, stack.arrangedSubviews.count)];
        }, OBJC_ASSOCIATION_COPY_NONATOMIC);
        SGLogOnce(&sg_loggedMessages, @"DJ heading hidden", kLogFormat);
        break;
    }
}

static SGRHomeKind kindOf(UIView *content, NSString **rootName) {
    UIView *root = content.subviews.firstObject.subviews.firstObject;
    if (!root) return SGRHomeKindPending;
    *rootName = root.accessibilityIdentifier ?: @"Home element";
    if ([root isKindOfClass:NSClassFromString(@"_TtC19Discovery_BannerKit26FullBleedBannerElementView")] &&
        SGRHomeFridayBannerImage(root)) return SGRHomeKindKeep;
    if (containsDJCard(root)) return SGHidden(SGRKeyHomeHideDJ) ? SGRHomeKindDrop : SGRHomeKindKeep;
    static Class shelf;
    if (!shelf) shelf = NSClassFromString(@"_TtC16Home_CarouselKit29TouchCancellingCollectionView");
    if (shelf && [root isKindOfClass:shelf]) return shelfKind(root);
    if ([root isKindOfClass:UICollectionView.class]) return gridKind((UICollectionView *)root);
    if ([root isKindOfClass:UIStackView.class]) return stackKind((UIStackView *)root);
    if ([root isKindOfClass:NSClassFromString(@"_TtC36Home_ContentEvaluationListElementKit38ContentEvaluationListCarouselElementUI")])
        return SGHidden(SGRKeyHomeSongSuggestions) ? SGRHomeKindKeep : SGRHomeKindDrop;
    if (SGHidden(SGRKeyHomePreviews) && [root isKindOfClass:NSClassFromString(@"Discovery_MediumDensityCardKit.MediumCardAnimatingLayout")])
        return SGRHomeKindKeep;
    return SGRHomeKindDrop;
}

void SGRHomeMeasureAgain(UIView *view) {
    UIView *cell = view;
    while (cell && ![cell isKindOfClass:UICollectionViewCell.class]) cell = cell.superview;
    // A cell of a shelf's own list: the page's cell is the one around that.
    for (UIView *v = cell.superview; v; v = v.superview) {
        if ([v isKindOfClass:UICollectionViewCell.class]) cell = v;
    }
    if (!cell || !isSection(((UICollectionViewCell *)cell).contentView)) return;
    // The list asks a self-sizing cell for its size again once the cell's item is invalidated in the layout and the
    // cell lays out; the cell's intrinsic size alone was not enough for a cell already sized.
    UICollectionView *list = listAround(cell);
    SGRHomeSectionsState *state = stateForList(list);
    [state.refit addObject:(id)cell];
    [state requestDrain];
}

// A dropped section's cell is 0 tall, but what it holds keeps the height it measured at, hidden and cut off
// by the cell. Spotify's content squeezed to 0 with the cell (trees/continuous/1.txt:375-381, every stack,
// heading and card at {402, 0}) breaks its required constraints on every layout pass of the cell, which
// held the main thread for up to 1.5 s at a time where dropped sections scrolled in (home perf, 2026-09-17).
%hook _TtC12Element_List18CollectionViewCell
- (UICollectionViewLayoutAttributes *)preferredLayoutAttributesFittingAttributes:(UICollectionViewLayoutAttributes *)attributes {
    UICollectionViewCell *cell = (UICollectionViewCell *)self;
    UIView *content = cell.contentView;
    if (!isSection(content)) return %orig;
    CFTimeInterval began = SGRHomeProbeBegin();
    UICollectionView *list = listAround(cell);
    if (isFollowingList(list)) {
        if (SGRHomeSectionCollapsed(cell)) SGRRestoreCell(cell, &kCollapsedKey);
        restoreDJHeading(content);
        UICollectionViewLayoutAttributes *result = %orig;
        SGRHomeProbeEnd(SGRHomeProbeSections, began);
        return result;
    }
    dropDJHeading(content);
    UICollectionViewLayoutAttributes *result = %orig;

    NSString *rootName = nil;
    SGRHomeSectionsState *state = stateForList(list);
    NSIndexPath *live = [list indexPathForCell:cell];
    if (state && ![live isEqual:attributes.indexPath]) {
        [state.refit addObject:cell];
        [state requestDrain];
        SGRHomeProbeEnd(SGRHomeProbeSections, began);
        return result;
    }
    NSInteger section = attributes.indexPath.section;
    SGRHomeKind kind;
    if ([state.modelSections containsIndex:section]) {
        kind = [state.dropped containsIndex:section] ? SGRHomeKindDrop : SGRHomeKindKeep;
        rootName = @"feed section";
    } else {
        kind = kindOf(content, &rootName);
        if (state && kind != SGRHomeKindPending) {
            if (settled(state)) {
                [state.known addIndex:section];
                if ([state.dropped containsIndex:section] != (kind == SGRHomeKindDrop)) {
                    if (kind == SGRHomeKindDrop) [state.dropped addIndex:section];
                    else [state.dropped removeIndex:section];
                    state.dirty = YES;
                }
            } else [state.refit addObject:cell];
            [state requestDrain];
        }
    }
    BOOL collapsed = objc_getAssociatedObject(cell, &kCollapsedKey) != nil;
    static NSMutableSet<NSString *> *loggedKinds[SGRHomeKindDrop + 1];
    BOOL log = SGLogFirst(&loggedKinds[kind], rootName ?: @"no root");
    if (kind == SGRHomeKindDrop) {
        SGRCollapseCell(cell, MAX(1, result.size.height), &kCollapsedKey);
        result.size = CGSizeMake(result.size.width, 0);
        if (log) SGLog(@"redesign home: dropped a section of %@", rootName);
    } else if (kind == SGRHomeKindKeep) {
        // Cells are reused across kinds: one collapsed before holds a section to keep now.
        if (collapsed) SGRRestoreCell(cell, &kCollapsedKey);
        // The page's color (HomeHeader.x) shows through a kept section; Spotify paints a shelf black on each configure.
        UIView *root = content.subviews.firstObject.subviews.firstObject;
        if (SGRHomeLook() && [root isKindOfClass:UICollectionView.class] && ![root.backgroundColor isEqual:UIColor.clearColor]) root.backgroundColor = UIColor.clearColor;
        if (log) SGLog(@"redesign home: kept a section of %@", rootName);
    } else if (log) {
        SGLog(@"redesign home: sized a section before its root was in, left as it is: %@", rootName ?: @"no root");
    }
    SGRHomeProbeEnd(SGRHomeProbeSections, began);
    return result;
}

// The cell's own passes may size the content to the cell again. A section kept and laid out (a banner come into view)
// is what the page shows (HomeHeader.x).
- (void)layoutSubviews {
    %orig;
    NSNumber *natural = objc_getAssociatedObject(self, &kCollapsedKey);
    if (natural) SGRCollapseCell((UICollectionViewCell *)self, natural.doubleValue, &kCollapsedKey);
    else SGRHomeContentChanged((UIView *)self);
}

- (void)prepareForReuse {
    restoreDJHeading(((UICollectionViewCell *)self).contentView);
    %orig;
    if (objc_getAssociatedObject(self, &kCollapsedKey)) SGRRestoreCell((UICollectionViewCell *)self, &kCollapsedKey);
}
%end

BOOL SGRHomeSectionCollapsed(UIView *cell) {
    return objc_getAssociatedObject(cell, &kCollapsedKey) != nil;
}

%ctor {
    // Registered whatever the switch says: the flag rows elsewhere lock to these while it is on.
    SGRedesignForceFlags(@"home", @{
        // The badge on the DJ card.
        @"ios-home-evopage-impl.dj_mdc_beta_badge_enabled": @NO,
        // The prompt field for Spotify's AI on Home.
        @"ios-home-evopage-impl.interactive_entrypoint_enabled": @NO,
    });
    if (!SGRedesignedUI()) return;
    if (SGRHomeLook()) {
        [NSNotificationCenter.defaultCenter addObserverForName:SGRHomeFilterResolved object:nil queue:nil
            usingBlock:^(NSNotification *note) { resolveFilter(note); }];
    }
    %init;
    Class source = NSClassFromString(@"__UIDiffableDataSource");
    Method store = class_getInstanceMethod(source, NSSelectorFromString(@"_storeState:"));
    if (SGWGMethodMatches(store, "v", @[@"@"])) {
        %init(HomeStore, __UIDiffableDataSource = source);
    }
    SGRequireClasses(@[
        @"_TtC12Element_List18CollectionViewCell",
        @"_TtC16Home_CarouselKit29TouchCancellingCollectionView",
    ]);
}
