#import <UIKit/UIKit.h>
#import "../harness-fail.h"

static UICollectionView *scrollList(UIView *host, CGFloat estimate) {
    NSCollectionLayoutSize *size = [NSCollectionLayoutSize
        sizeWithWidthDimension:[NSCollectionLayoutDimension fractionalWidthDimension:1]
        heightDimension:[NSCollectionLayoutDimension estimatedDimension:estimate]];
    NSCollectionLayoutItem *row = [NSCollectionLayoutItem itemWithLayoutSize:size];
    NSCollectionLayoutGroup *group = [NSCollectionLayoutGroup verticalGroupWithLayoutSize:size subitems:@[row]];
    NSCollectionLayoutSection *section = [NSCollectionLayoutSection sectionWithGroup:group];
    UICollectionViewCompositionalLayout *layout = [[UICollectionViewCompositionalLayout alloc] initWithSection:section];
    UICollectionView *list = [[UICollectionView alloc] initWithFrame:CGRectMake(0, 0, host.bounds.size.width, 320)
                                              collectionViewLayout:layout];
    list.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    [list registerClass:_TtC12Element_List18CollectionViewCell.class forCellWithReuseIdentifier:@"cell"];
    [host addSubview:list];
    return list;
}

static void scrollExpect(UICollectionView *list, CGFloat y, NSArray<NSNumber *> *rows, BOOL settled) {
    [list layoutIfNeeded];
    if (fabs(list.contentOffset.y - y) > 0.5)
        HARNESS_FAIL(@"list moved to %.1f, requested %.1f", list.contentOffset.y, y);
    CGFloat top = 0;
    for (NSUInteger i = 0; i < rows.count; i++) {
        CGFloat height = rows[i].doubleValue;
        if (height > 0 && top < y + list.bounds.size.height && top + height > y) {
            NSIndexPath *path = [NSIndexPath indexPathForItem:i inSection:0];
            UICollectionViewCell *cell = [list cellForItemAtIndexPath:path];
            if (!cell || cell.hidden || cell.contentView.hidden)
                HARNESS_FAIL(@"row %lu missing at offset %.1f", (unsigned long)i, y);
            CGFloat visibleTop = [cell convertRect:cell.bounds toView:list].origin.y - list.bounds.origin.y;
            if (fabs(visibleTop - (top - y)) > 0.5 || fabs(cell.bounds.size.height - height) > 0.5)
                HARNESS_FAIL(@"row %lu at offset %.1f: top/height %.1f/%.1f, expected %.1f/%.1f",
                             (unsigned long)i, y, visibleTop, cell.bounds.size.height, top - y, height);
        }
        top += height;
    }
    if (settled && fabs(list.contentSize.height - top) > 0.5)
        HARNESS_FAIL(@"list height %.1f at %.1f, expected %.1f", list.contentSize.height, y, top);
}
