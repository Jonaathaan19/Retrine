#import "Core/SGCore.h"
#import "SGRKit.h"
#import "SGRRefit.h"

// Element_List can rebuild all estimates as a lazy section arrives. Re-submit the measurements
// before UIKit chooses its scroll anchor, not after PCFF has propagated the new offset to its overlay.
@implementation SGRPageRowSizes @end

static BOOL pageList(UICollectionView *list, UICollectionViewCell *cell) {
    if ([list.accessibilityIdentifier isEqual:@"Releases.Page.CollectionView"]) return YES;
    if (!SGClassNamed(list.superview.class, @"CreativeWorkTemplateListView")) return NO;
    for (UIView *v = list.superview; v; v = v.superview) {
        if ([v.accessibilityIdentifier isEqual:@"creator-page"]) return YES;
        if ([v.accessibilityIdentifier isEqual:@"CreativeWorkPlatform.CreativeWorkTemplateView"]) {
            Class content = cell.contentView.subviews.firstObject.class;
            return SGClassNamed(content, @"RetrievalListStructuredData") || SGClassNamed(content, @"Album_PageImpl20FooterStructuredData");
        }
    }
    return NO;
}

%hook _TtC12Element_List18CollectionViewCell
- (UICollectionViewLayoutAttributes *)preferredLayoutAttributesFittingAttributes:(UICollectionViewLayoutAttributes *)attrs {
    UICollectionViewLayoutAttributes *next = %orig;
    UIView *parent = ((UIView *)self).superview;
    while (parent && ![parent isKindOfClass:UICollectionView.class]) parent = parent.superview;
    UICollectionView *list = (id)parent;
    UICollectionViewLayout *layout = list.collectionViewLayout;
    if (next.indexPath && [layout isKindOfClass:UICollectionViewCompositionalLayout.class] && pageList(list, (id)self)) {
        SGRPageRowSizes *rows = SGRPageMeasurements(layout);
        if (!rows) {
            rows = [SGRPageRowSizes new];
            rows.sgr_pageRowHeights = [NSMutableDictionary dictionary];
            rows.width = list.bounds.size.width;
            rows.category = list.traitCollection.preferredContentSizeCategory;
            objc_setAssociatedObject(layout, @selector(sgr_pageRowHeights), rows, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (!rows.preparing) rows.sgr_pageRowHeights[next.indexPath] = @(next.size.height);
    }
    return next;
}
%end

%hook UICollectionViewCompositionalLayout
- (void)prepareLayout {
    %orig;
    UICollectionViewLayout *layout = (id)self;
    UICollectionView *list = layout.collectionView;
    SGRPageRowSizes *rows = SGRPageMeasurements(layout);
    if (!rows || rows.preparing) return;
    if (rows.width != list.bounds.size.width || ![rows.category isEqual:list.traitCollection.preferredContentSizeCategory]) {
        objc_setAssociatedObject(layout, @selector(sgr_pageRowHeights), nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    if (rows.contentHeight == layout.collectionViewContentSize.height) return;
    rows.preparing = YES;
    for (NSIndexPath *path in rows.sgr_pageRowHeights) {
        if (path.section >= list.numberOfSections || path.item >= [list numberOfItemsInSection:path.section]) continue;
        SGRFitHeight(layout, path, rows.sgr_pageRowHeights[path].doubleValue);
    }
    rows.contentHeight = layout.collectionViewContentSize.height;
    rows.preparing = NO;
}
- (void)prepareForCollectionViewUpdates:(NSArray<UICollectionViewUpdateItem *> *)updates {
    NSMutableDictionary *heights = SGRPageMeasurements((id)self).sgr_pageRowHeights;
    if (heights && updates.count) {
        NSIndexPath *first = SGRFirstChangedItem(updates);
        for (NSIndexPath *path in heights.allKeys)
            if (!first || [path compare:first] != NSOrderedAscending) [heights removeObjectForKey:path];
    }
    %orig;
}
%end

%hook UICollectionView
- (void)reloadData {
    UICollectionViewLayout *layout = ((UICollectionView *)self).collectionViewLayout;
    if (SGRPageMeasurements(layout)) objc_setAssociatedObject(layout, @selector(sgr_pageRowHeights), nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    %orig;
}
%end

%ctor {
    if (!SGRedesignedUI()) return;
    %init;
}
