#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRPass.h"
#import "Redesigned/Kit/SGRChips.h"
#import "Redesigned/Kit/SGRRestyle.h"
#import "Redesigned/Kit/SGRGlass.h"
#import "Playlist.h"

static char kToolbarFade;
@interface SGRToolbarFade : NSObject
@property(nonatomic, weak) UICollectionView *list;
@property(nonatomic, weak) UIView *toolbar, *page;
@property(nonatomic, copy) NSIndexPath *path;
@property(nonatomic) CGFloat threshold, width;
- (void)update;
@end
@implementation SGRToolbarFade
- (void)dealloc { [_list removeObserver:self forKeyPath:@"contentOffset" context:&kToolbarFade]; }
- (void)observeValueForKeyPath:(NSString *)key ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    if (context == &kToolbarFade) [self update];
    else [super observeValueForKeyPath:key ofObject:object change:change context:context];
}
- (void)update {
    UICollectionView *list = self.list;
    UIView *toolbar = self.toolbar, *page = self.page;
    if (!toolbar.window || !page || ![toolbar isDescendantOfView:list]) return;
    NSIndexPath *path = nil;
    for (UIView *v = toolbar.superview; v && v != list; v = v.superview) {
        if ([v isKindOfClass:UICollectionViewCell.class] && (path = [list indexPathForCell:(id)v])) break;
    }
    UICollectionViewLayoutAttributes *item = path ? [list.collectionViewLayout layoutAttributesForItemAtIndexPath:path] : nil;
    CGRect frame = item ? [list convertRect:item.frame toView:page] : [toolbar convertRect:toolbar.bounds toView:page];
    CGFloat offset = list.contentOffset.y, height = MAX(1, CGRectGetHeight(frame));
    CGFloat candidate = CGRectGetMaxY(frame) + offset - (page.safeAreaInsets.top + 44);
    if (self.width != list.bounds.size.width || (path && ![path isEqual:self.path])) {
        self.path = path;
        self.width = list.bounds.size.width;
        self.threshold = candidate;
    } else {
        CGFloat rest = SGRPlaylistRestingOffset(list);
        self.threshold = offset <= rest + 2 && candidate-offset >= height ? candidate : MIN(self.threshold, candidate);
    }
    CGFloat alpha = MAX(0, MIN(1, (self.threshold-offset)/height));
    for (UIView *part in toolbar.subviews) {
        if (![part isKindOfClass:NSClassFromString(@"Toolbar_Core.ToolbarChipCollectionView")]) continue;
        [UIView performWithoutAnimation:^{ part.layer.opacity = alpha; }];
        part.userInteractionEnabled = alpha > 0.05;
    }
}
@end

static void toolbarPass(UIView *toolbar) {
    for (UIView *list = toolbar.superview; list; list = list.superview) {
        if (![list isKindOfClass:UICollectionView.class] || ![list.accessibilityIdentifier isEqual:SGRPlaylistListIdentifier]) continue;
        UIView *page = SGRPlaylistPageOf(list);
        if (!page) return;
        SGRToolbarFade *fade = objc_getAssociatedObject(list, &kToolbarFade);
        if (!fade) {
            fade = [SGRToolbarFade new];
            fade.list = (id)list;
            objc_setAssociatedObject(list, &kToolbarFade, fade, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            [list addObserver:fade forKeyPath:@"contentOffset" options:0 context:&kToolbarFade];
        }
        fade.page = page;
        fade.toolbar = toolbar;
        [fade update];
        return;
    }
}

%ctor {
    if (!SGRedesignedUI()) return;
    if (!SGBelowiOS26()) return;
    Class toolbar = NSClassFromString(@"Toolbar_Core.ToolbarBarView");
    SGRPassView(toolbar, ^(UIView *v) { toolbarPass(v); });
    SGRPassView(NSClassFromString(@"Toolbar_Core.ToolbarChipCollectionView"), ^(UIView *v) {
        if ([v.superview isKindOfClass:toolbar]) toolbarPass(v.superview);
    });
    SGRPassView(NSClassFromString(@"Toolbar_ChipKit.ToolbarChipControl"), ^(UIView *v) {
        if (!v.window || CGRectIsEmpty(v.bounds)) return;
        UIView *ancestor = v.superview;
        while (ancestor && ![ancestor isKindOfClass:toolbar]) ancestor = ancestor.superview;
        UIView *list = ancestor.superview;
        while (list && !([list isKindOfClass:UICollectionView.class] && [list.accessibilityIdentifier isEqual:SGRPlaylistListIdentifier]))
            list = list.superview;
        if (!list || !SGRPlaylistPageOf(list)) return;
        static char chipGlass;
        v.backgroundColor = UIColor.clearColor;
        UIView *glass = SGRGlassCapsuleInside(v, &chipGlass, v.bounds.size, NO);
        UIView *content = [glass isKindOfClass:UIVisualEffectView.class] ? ((UIVisualEffectView *)glass).contentView :
            [glass isKindOfClass:SGLegacyGlassView.class] ? ((SGLegacyGlassView *)glass).contentView : nil;
        if (content) {
            static char shadeKey;
            UIView *shade = objc_getAssociatedObject(content, &shadeKey);
            if (!shade) {
                shade = [[UIView alloc] initWithFrame:content.bounds];
                shade.backgroundColor = [UIColor colorWithWhite:0 alpha:0.45];
                shade.userInteractionEnabled = NO;
                shade.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
                [content insertSubview:shade atIndex:0];
                objc_setAssociatedObject(content, &shadeKey, shade, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            shade.layer.cornerRadius = v.bounds.size.height/2;
        }
        for (UIView *part in v.subviews) {
            if (SGRIsGlassShape(part) || !CGSizeEqualToSize(part.bounds.size, v.bounds.size) ||
                SGClassNamed(part.class, @"Loading")) continue;
            part.backgroundColor = UIColor.clearColor;
            for (UIView *sub in part.subviews) if ([sub isKindOfClass:UIVisualEffectView.class]) SGRConcealView(sub);
        }
    });
    Class chip = NSClassFromString(@"_TtCE15Encore_ChipsKitO16EncoreFoundation6Encore8ChipView");
    SGRPassView(chip, ^(UIView *v) {
        if (v.window && SGRPlaylistHeaderOf(v)) SGRGlassEncoreChip(v);
    });
    SGRPassView(NSClassFromString(@"_TtCCE16Encore_ButtonKitO16EncoreFoundation6Encore6Button7Primary"), ^(UIView *v) {
        for (UIView *row = v.superview; row; row = row.superview) {
            if ([row.accessibilityIdentifier isEqual:SGRPlaylistCurationIdentifier] && SGRPlaylistHeaderOf(row)) {
                SGRGlassFlatBox(v, NO);
                return;
            }
            if ([row isKindOfClass:UICollectionView.class]) break;
        }
    });
}
