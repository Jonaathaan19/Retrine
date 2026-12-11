#import "Core/SGCore.h"
#import "SGRPass.h"
#import "SGRSurface.h"

// The graphics belong to SwiftUI. Keep the underlay outside its reconciled row.
static void shareAction(UIView *image, Class nativeShare) {
    static char key;
    UIView *plate = objc_getAssociatedObject(image, &key);
    UIView *row = image.superview;
    UIView *scroll = row.superview;
    CGRect frame = image.frame;
    BOOL small = CGSizeEqualToSize(image.bounds.size, CGSizeMake(24, 24));
    BOOL large = CGSizeEqualToSize(image.bounds.size, CGSizeMake(56, 56));
    BOOL slot = (small && fabs(frame.origin.y - 16) <= 2 &&
                 (fabs(frame.origin.x - 32) <= 2 || fabs(frame.origin.x - 112) <= 2)) ||
                (large && fabs(frame.origin.y - 8) <= 2 &&
                 (fabs(frame.origin.x - 16) <= 2 || fabs(frame.origin.x - 256) <= 2)) ||
                (large && fabs(frame.origin.x - 176) <= 2 && fabs(frame.origin.y) <= 2);
    BOOL owned = NO;
    if (slot && image.window && !image.hidden && image.alpha >= 0.5 && [scroll isKindOfClass:UIScrollView.class] &&
        row.bounds.size.width >= 300 && row.bounds.size.height >= 90 && row.bounds.size.height < 130)
        for (UIResponder *r = scroll; r; r = r.nextResponder)
            if ([r isKindOfClass:nativeShare]) { owned = YES; break; }
    if (!owned) {
        [plate removeFromSuperview];
        return;
    }
    if (small) {
        [plate removeFromSuperview];
        for (UIView *circle in row.subviews) {
            if (![circle isKindOfClass:NSClassFromString(@"_TtC7SwiftUIP33_A34643117F00277B93DEBAB70EC0697122_UIShapeHitTestingView")] ||
                !CGSizeEqualToSize(circle.bounds.size, CGSizeMake(56, 56)) || !CGRectContainsRect(circle.frame, frame)) continue;
            SGRSurfaceIn(circle, 28);
            return;
        }
        return;
    }
    if (!plate) {
        plate = [UIView new];
        plate.userInteractionEnabled = NO;
        plate.accessibilityElementsHidden = YES;
        objc_setAssociatedObject(image, &key, plate, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (plate.superview != scroll) [scroll insertSubview:plate belowSubview:row];
    CGRect target = [row convertRect:frame toView:scroll];
    if (!CGRectEqualToRect(plate.frame, target)) plate.frame = target;
    SGRSurfaceIn(plate, 28);
}

%ctor {
    if (!SGRedesignedUI()) return;
    if (!SGBelowiOS26()) return;
    SGRPassController(NSClassFromString(@"SmartShuffle_CoreImpl.PlayModePickerViewController"), ^(UIViewController *c) {
        UIView *root = c.viewIfLoaded;
        if (!root.window) return;
        UIView *picker = SGFirstView(root, ^BOOL(UIView *v) { return SGClassEndsWith(v.class, @"PlayModePickerView"); });
        UIView *outer = SGRSheetAround(picker ?: root);
        if (outer) {
            if (picker && outer != picker) {
                SGRRemoveSurface(picker);
                picker.backgroundColor = UIColor.clearColor;
                SGRClearSheetBands(picker, CGRectGetWidth(picker.bounds));
            }
            SGRSheetPaneSurface(outer);
        } else if (picker) SGRSurfaceIn(picker, picker.layer.cornerRadius ?: 28);
    });
    if (SGUseLegacyGlass())
        SGRPassController(NSClassFromString(@"SongDNAPages_AboutSongDNAPageImpl.AboutSongDNASheetViewController"),
            ^(UIViewController *c) { if (c.viewIfLoaded.window) SGRSheetSurface(c); });
    Class share = NSClassFromString(@"Share_MenuImpl.NativeShareMenuViewController");
    if (share) SGRPassView(NSClassFromString(@"SwiftUI._UIGraphicsView"), ^(UIView *image) { shareAction(image, share); });
    for (NSString *name in @[@"Share_MenuImpl.NativeShareMenuViewController",
                              @"PlaylistCuration_AddToPlaylistImpl.ATPContainerViewController",
                              @"Campfire_ChatEntityPickerPageImpl.ChatEntityPickerViewController",
                              @"Campfire_ChatContentPickerPageImpl.ChatContentPickerViewController",
                              @"Campfire_ChatDisclaimerImpl.ChatDisclaimerSheetViewController",
                              @"Campfire_ChatSettingsPageImpl.ChatSettingsViewController",
                              @"Campfire_ChatSettingsPageImpl.ChatSettingsConsolidatedViewController",
                              @"Campfire_ChatGifPickerPageImpl.ChatGifPickerViewController",
                              @"Scannables_ScannablesImpl.ScannablesImageViewController",
                              @"PodcastInteractivity_ReactionSheetPageImpl.ReactionSheetPageViewController"])
        SGRPassController(NSClassFromString(name), ^(UIViewController *c) { SGRSheetSurface(c); });
    for (NSString *name in @[@"ColorPickerViewController", @"ImagePickerViewController", @"FontPickerViewController", @"StickerPickerViewController"])
        SGRPassController(NSClassFromString([@"Stickers_EnhancedShareCardPageImpl." stringByAppendingString:name]), ^(UIViewController *c) {
            UIView *card = c.presentationController.presentedView;
            if (card.window && c.presentationController.presentedViewController == c) SGRSurfaceIn(card, card.layer.cornerRadius);
        });
    SGRPassView(NSClassFromString(@"AIPlaylist_PlaylistCreationPageImpl.PlaylistCreationMoreOptionsView"), ^(UIView *card) {
        if (card.window) SGRSurfaceIn(card, 16);
    });
}
