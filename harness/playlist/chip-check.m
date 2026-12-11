#import <UIKit/UIKit.h>
#import "../harness-fail.h"
#import "toolbar.inc"

NSString *const SGRPlaylistListIdentifier = @"Playlist.List";
UIView *SGRPlaylistPageOf(UIView *view) { return view.superview; }
CGFloat SGRPlaylistRestingOffset(UIScrollView *list) { return -list.adjustedContentInset.top; }

static void checkNestedToolbar(UIView *page) {
    UICollectionView *list = [[UICollectionView alloc] initWithFrame:CGRectMake(0, 0, 320, 480) collectionViewLayout:[UICollectionViewFlowLayout new]];
    list.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    list.accessibilityIdentifier = SGRPlaylistListIdentifier;
    [page addSubview:list];
    list.contentSize = CGSizeMake(320, 800);
    CGFloat edge = page.safeAreaInsets.top + 44;
    UIView *toolbar = [[UIView alloc] initWithFrame:CGRectMake(0, edge+32, 320, 32)];
    [list addSubview:toolbar];
    Class chips = objc_allocateClassPair(UIView.class, "Toolbar_Core.ToolbarChipCollectionView", 0);
    objc_registerClassPair(chips);
    UIView *row = [[chips alloc] initWithFrame:toolbar.bounds];
    [toolbar addSubview:row];
    toolbarPass(toolbar);
    list.contentOffset = CGPointMake(0, 48);
    HARNESS_CHECK(fabs(row.layer.opacity-0.5) < 0.001 && row.userInteractionEnabled);
    toolbar.frame = CGRectOffset(toolbar.frame, 0, 32);
    list.contentOffset = CGPointMake(0, 64);
    HARNESS_CHECK(row.layer.opacity == 0 && !row.userInteractionEnabled);
    list.contentOffset = CGPointZero;
    HARNESS_CHECK(row.layer.opacity == 1 && row.userInteractionEnabled);
}

@interface MockDefaultToolbarElement : UIView @end
@implementation MockDefaultToolbarElement @end

__attribute__((objc_runtime_name("_TtC35ListUXPlatform_FreeTierPlaylistImpl32FTPTouchCancellingCollectionView")))
@interface TestList : UICollectionView
@property(nonatomic, weak) UIView *toolbar;
@end
@implementation TestList
- (void)setContentOffset:(CGPoint)offset {
    [super setContentOffset:offset];
    // Spotify positions the sibling before returning to the hook.
    self.toolbar.frame = CGRectMake(0, MAX(60, 100 - offset.y), 320, 32);
}
@end

static void check(Class rowClass) {
    UIView *page = [UIView new];
    TestList *list = [[TestList alloc] initWithFrame:CGRectMake(0, 0, 320, 400)
                                collectionViewLayout:[UICollectionViewFlowLayout new]];
    UIView *row = [rowClass new];
    [page addSubview:list];
    [page addSubview:row];
    list.toolbar = row;
    list.contentSize = CGSizeMake(320, 800);
    BOOL isChip = rowClass == MockDefaultToolbarElement.class;
    if (!isChip) row.alpha = 0.75;
    const struct { CGFloat offset, alpha; } steps[] = {
        {0, 1}, {20, 1}, {40, 1}, {52, 0.5}, {64, 0}, {80, 0},
        {52, 0.5}, {41, 23./24}, {40, 1}, {39, 1}, {0, 1}
    };
    for (size_t i = 0; i < sizeof steps / sizeof steps[0]; i++) {
        list.contentOffset = CGPointMake(0, steps[i].offset);
        CGFloat alpha = isChip ? steps[i].alpha : 0.75;
        BOOL touches = !isChip || steps[i].alpha == 1;
        if (fabs(row.alpha - alpha) > 0.002 || row.userInteractionEnabled != touches)
            HARNESS_FAIL(@"%@ at %.0f: alpha %.3f (wanted %.3f), touches %d (wanted %d)",
                         rowClass, steps[i].offset, row.alpha, alpha, row.userInteractionEnabled, touches);
        HARNESS_CHECK(list.contentOffset.y == steps[i].offset && list.alpha == 1 && list.userInteractionEnabled);
    }
}

@interface ChipPage : UIViewController @end
@implementation ChipPage
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    check(MockDefaultToolbarElement.class);
    check(UIView.class);
    checkNestedToolbar(self.view);
    puts("Playlist chip row: passed");
    exit(0);
}
@end

@interface ChipApp : UIResponder <UIApplicationDelegate>
@property(nonatomic, strong) UIWindow *window;
@end
@implementation ChipApp
- (BOOL)application:(UIApplication *)app didFinishLaunchingWithOptions:(NSDictionary *)options {
    self.window = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 320, 480)];
    self.window.rootViewController = [ChipPage new];
    return YES;
}
@end

int main(int argc, char **argv) {
    @autoreleasepool { return UIApplicationMain(argc, argv, nil, NSStringFromClass(ChipApp.class)); }
}
