// Keeps the areas the native look's tweaks stripped transparent when Spotify repaints them.
#import "Core/SGCore.h"
#import "Repaint.h"

__weak UIView *sg_lyricsCardRoot = nil;
__weak UIView *sg_lyricsPageRoot = nil;
__weak UIView *sg_homeRoot = nil;
__weak UIView *sg_npvBackdropRoot = nil;

%hook CALayer
- (void)setBackgroundColor:(CGColorRef)color {
    if (!NSThread.isMainThread) {
        %orig;
        return;
    }
    UIView *home = sg_homeRoot;
    if (home && !SGIsBaseSurface(color)) home = nil;
    if (color && (sg_lyricsCardRoot || sg_lyricsPageRoot || home || sg_npvBackdropRoot)) {
        UIView *view = (UIView *)self.delegate;
        if ([view isKindOfClass:UIView.class] && view.layer == self && !SGKeepsColor(view)) {
            UIView *card = sg_lyricsCardRoot, *page = sg_lyricsPageRoot, *plane = sg_npvBackdropRoot;
            for (UIView *v = view; v; v = v.superview) {
                if ([v isKindOfClass:UIVisualEffectView.class]) break;
                if (v == card || v == page || v == plane || v == home) {
                    color = NULL;
                    break;
                }
            }
        }
    }
    %orig(color);
}
%end

%ctor {
    if (!SGNativeUI()) return;
    %init;
}
