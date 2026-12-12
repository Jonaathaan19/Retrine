#pragma mark - the room under the cover

// Whether `view` shows: neither it nor any view above it up to `root` hidden or clear
// (ignoring alpha the lyrics overlay itself zeroed).
static BOOL showsIn(UIView *view, UIView *root) {
    for (UIView *v = view; v && v != root.superview; v = v.superview) {
        if (v.hidden || (!SGRPlayerOverlayFaded(v) && v.alpha < 0.01)) return NO;
    }
    return YES;
}

// The video switch owns its whole pill, not just the inset text or image. For other chips
// use the visible controls, labels and images. Carry clipping and visibility down the tree.
static BOOL layerOwnPaint(CALayer *layer) {
    if (!layer || layer.hidden || layer.opacity < .01 || CGRectIsEmpty(layer.bounds)) return NO;
    if (layer.contents || (layer.backgroundColor && CGColorGetAlpha(layer.backgroundColor) > .01) ||
        (layer.borderWidth > 0 && layer.borderColor && CGColorGetAlpha(layer.borderColor) > .01)) return YES;
    if ([layer isKindOfClass:CAShapeLayer.class]) {
        CAShapeLayer *shape = (CAShapeLayer *)layer;
        if (shape.path && !CGPathIsEmpty(shape.path) && ((shape.fillColor && CGColorGetAlpha(shape.fillColor) > .01) ||
            (shape.lineWidth > 0 && shape.strokeColor && CGColorGetAlpha(shape.strokeColor) > .01))) return YES;
    }
    if ([layer isKindOfClass:CAGradientLayer.class])
        for (id color in ((CAGradientLayer *)layer).colors) if (CGColorGetAlpha((__bridge CGColorRef)color) > .01) return YES;
    UIView *v = [layer.delegate isKindOfClass:UIView.class] ? (UIView *)layer.delegate : nil;
    if (([v isKindOfClass:UILabel.class] && [(UILabel *)v text].length) ||
        ([v isKindOfClass:UIImageView.class] && [(UIImageView *)v image])) return YES;
    return NO;
}
static BOOL layerPaints(CALayer *layer) {
    if (layer.hidden || layer.opacity < .01 || CGRectIsEmpty(layer.bounds) ||
        (layer.mask && !layerPaints(layer.mask))) return NO;
    if (layerOwnPaint(layer)) return YES;
    for (CALayer *child in layer.sublayers) if (layerPaints(child)) return YES;
    return NO;
}
static CGRect maskBox(UIView *v, UIView *host) {
    CALayer *mask = v.layer.mask;
    CGPathRef path = [mask isKindOfClass:CAShapeLayer.class] ? ((CAShapeLayer *)mask).path : NULL;
    if (!path) return [host convertRect:mask.frame fromView:v];
    CGRect box = CGPathGetPathBoundingBox(path);
    if (CGRectIsEmpty(box)) return CGRectNull;
    // A mask has no superlayer. Its anchor/position nevertheless place its local path in the owner's bounds.
    CGRect b = mask.bounds;
    box = CGRectOffset(box, -b.origin.x - b.size.width * mask.anchorPoint.x, -b.origin.y - b.size.height * mask.anchorPoint.y);
    box = CGRectApplyAffineTransform(box, mask.affineTransform);
    return [host convertRect:CGRectOffset(box, mask.position.x, mask.position.y) fromView:v];
}
static BOOL chipVisibleThrough(UIView *v, UIView *host, CGRect *clip, BOOL ignoreOverlayFade) {
    BOOL overlayFaded = ignoreOverlayFade && SGRPlayerOverlayFaded(v);
    if (v.hidden || v.layer.hidden || (!overlayFaded && (v.alpha < .01 || v.layer.opacity < .01)) || CGRectIsEmpty(v.bounds)) return NO;
    CGRect bounds = [host convertRect:v.bounds fromView:v];
    if (CGRectIsEmpty(bounds)) return NO;
    if (v.clipsToBounds) *clip = CGRectIntersection(*clip, bounds);
    CALayer *mask = v.layer.mask;
    if (mask) {
        if (!layerPaints(mask)) return NO;
        *clip = CGRectIntersection(*clip, maskBox(v, host));
    }
    return !CGRectIsEmpty(*clip);
}
#if SG_DRIVER
static __weak UIView *sg_chip;
static uint64_t sg_tree;
static void chipMix(uint64_t n) { sg_tree = (sg_tree ^ n) * UINT64_C(1099511628211); }
static void chipNumbers(const CGFloat *numbers, size_t count) {
    for (size_t i = 0; i < count; i++) {
        double value = numbers[i];
        uint64_t bits;
        memcpy(&bits, &value, sizeof(bits));
        chipMix(bits);
    }
}
static void fingerprintLayer(CALayer *l, CGRect frame) {
    chipMix((uintptr_t)(__bridge void *)l.class);
    chipMix(l.hidden | ((l.contents != nil) << 1) | ((l.backgroundColor && CGColorGetAlpha(l.backgroundColor) > 0) << 2));
    chipNumbers((CGFloat[]){frame.origin.x, frame.origin.y, frame.size.width, frame.size.height, l.opacity, l.cornerRadius}, 6);
    if ([l isKindOfClass:CAShapeLayer.class] && ((CAShapeLayer *)l).path) {
        CGRect b = CGPathGetPathBoundingBox(((CAShapeLayer *)l).path);
        chipNumbers((CGFloat[]){b.origin.x,b.origin.y,b.size.width,b.size.height},4);
    }
    if (l.mask) fingerprintLayer(l.mask, l.mask.frame);
}
enum { kChipPartBytes = 840, kChipParts = 4 };
static NSString *chipClass(id object) {
    NSString *name = NSStringFromClass([object class]);
    // Keep the informative type suffix, not a private Swift context hash.
    if ([name hasPrefix:@"_Tt"] && name.length > 48) return [@"…" stringByAppendingString:[name substringFromIndex:name.length-48]];
    return name;
}
static void appendChipTree(NSMutableString *tree, UIView *v, UIView *host, NSUInteger depth) {
    if (tree.length >= kChipPartBytes * kChipParts) return;
    CALayer *l = v.layer;
    NSMutableString *layers = [NSMutableString string];
    for (CALayer *child in l.sublayers) {
        if ([child.delegate isKindOfClass:UIView.class] && ((UIView *)child.delegate).layer == child) continue;
        if (layers.length >= 180) { [layers appendString:@"…"]; break; }
        [layers appendFormat:@"%@%@", layers.length ? @"," : @"", chipClass(child)];
    }
    [tree appendFormat:@"\nd%lu %@%@ %@", (unsigned long)depth, chipClass(v), v == sg_chip ? @"*" : @"",
        v.window == host.window ? NSStringFromCGRect([host convertRect:v.bounds fromView:v]) : @"unattached"];
    if (v.accessibilityIdentifier.length) [tree appendFormat:@" id=%@", [v.accessibilityIdentifier isEqual:SGVideoSwitchIdentifier] ? @"switch" : @"other"];
    if (v.hidden || l.hidden) [tree appendFormat:@" hidden=%d/%d",v.hidden,l.hidden];
    if (v.alpha != 1) [tree appendFormat:@" alpha=%.3g",v.alpha];
    if (v.clipsToBounds) [tree appendString:@" clips=1"];
    if (l.class != CALayer.class) [tree appendFormat:@" layer=%@",chipClass(l)];
    if (l.opacity != 1) [tree appendFormat:@" opacity=%.3g",l.opacity];
    if (l.mask) [tree appendFormat:@" mask=%@ box=%@",chipClass(l.mask),v.window == host.window ? NSStringFromCGRect(maskBox(v,host)) : @"unattached"];
    if (l.backgroundColor && CGColorGetAlpha(l.backgroundColor)>0) [tree appendString:@" bg=1"];
    if (l.contents) [tree appendString:@" contents=1"];
    if (l.cornerRadius) [tree appendFormat:@" radius=%.3g",l.cornerRadius];
    if (layers.length) [tree appendFormat:@" sub=%@",layers];
    for (UIView *child in v.subviews) {
        if (tree.length >= kChipPartBytes * kChipParts) break;
        appendChipTree(tree, child, host, depth + 1);
    }
}
// Structure and decision are independent of host translation. Keep the latest absolute pose
// separately so an animation costs one trailing snapshot, not one snapshot per layout.
static CGRect sg_area, sg_unitFrame;
static CGFloat sg_top;
static uint64_t sg_sentTree, sg_observedTree;
static CFTimeInterval sg_sentAt, sg_poseAt;
static BOOL sg_scheduled;
static NSData *sg_pending;
static void flushChip(BOOL leaving) {
    if (!sg_pending || (!leaving && sg_scheduled)) return;
    CFTimeInterval now = CACurrentMediaTime();
    CFTimeInterval due = sg_sentAt + 1;
    if (sg_observedTree == sg_sentTree) due = MAX(due, sg_poseAt + 1);
    if (!leaving && due > now) {
        sg_scheduled = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((due-now)*NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            sg_scheduled = NO; flushChip(NO);
        });
        return;
    }
    sg_sentTree = sg_observedTree; sg_sentAt = now;
    NSData *data = sg_pending;
    sg_pending = nil;
    const uint8_t *bytes = data.bytes;
    NSUInteger offset = 0;
    for (NSUInteger part = 1; part <= kChipParts && offset < data.length; part++) {
        NSUInteger end = MIN(offset + kChipPartBytes, data.length);
        while (end < data.length && (bytes[end] & 0xc0) == 0x80) end--;
        NSString *chunk = [[NSString alloc] initWithBytes:bytes+offset length:end-offset encoding:NSUTF8StringEncoding];
        SGLog(@"lyrics unit: %lu %@%@", (unsigned long)part, chunk, part == kChipParts && end < data.length ? @" [capped]" : @"");
        offset = end;
    }
}
static void reportChip(UIView *host, CGRect area, CGFloat top, CGFloat titleTop, CGRect stack, CGFloat normalSide) {
    if (!host.window) return;
    UIView *unit = resolveLiveFloatingUnit(host);
    BOOL attached = unit.window && unit.window == host.window;
    CGRect frame = attached ? [host convertRect:unit.bounds fromView:unit] : CGRectNull;
    chipMix(attached); chipMix((uintptr_t)(__bridge void *)sg_chip);
    if (sg_chip) chipNumbers((CGFloat[]){top - CGRectGetMinY(frame)}, 1);
    chipNumbers(&normalSide,1);
    static CGRect priorStack;
    static CGFloat priorTitle;
    BOOL pose = !CGRectEqualToRect(frame, sg_unitFrame) || !CGRectEqualToRect(area, sg_area) || top != sg_top ||
        !CGRectEqualToRect(stack,priorStack) || titleTop != priorTitle;
    priorStack = stack; priorTitle = titleTop;
    if (!pose && sg_tree == sg_observedTree) return;
    if (pose) sg_poseAt = CACurrentMediaTime();
    sg_unitFrame = frame; sg_area = area; sg_top = top;
    sg_observedTree = sg_tree;
    // The player can disappear before the coalescing deadline. Keep bytes, not its live views.
    NSMutableString *record = [NSMutableString stringWithFormat:@"loaded=%d attached=%d area=%@ top=%@ winner=%@ titleTop=%@ stack=%@ normalSide=%.3f",
        unit != nil, attached, NSStringFromCGRect(area), top == CGFLOAT_MAX ? @"none" : @(top).stringValue,
        sg_chip ? chipClass(sg_chip) : @"none", titleTop == CGFLOAT_MAX ? @"none" : @(titleTop).stringValue,
        NSStringFromCGRect(stack),normalSide];
    if (unit) appendChipTree(record, unit, host, 0);
    sg_pending = [record dataUsingEncoding:NSUTF8StringEncoding];
    flushChip(NO);
}
#endif
static NSHashTable<UIView *> *sg_pageRestoredFloating;

static CGFloat chipTopInBranch(UIView *view, UIView *host, CGRect clip, UIView **winner, BOOL placement, BOOL ignoreOverlayFade) {
    if (ignoreOverlayFade && view != host && (SGRPlayerPageOpen() || SGRPlayerOverlayFaded(host)) &&
        [sg_pageRestoredFloating containsObject:view]) return CGFLOAT_MAX;
    // Parent-local geometry preserves hierarchy and ignores a translation of the whole unit.
    BOOL identified = [view.accessibilityIdentifier isEqualToString:SGVideoSwitchIdentifier];
#if SG_DRIVER
    BOOL record = placement;
    if (record) {
        fingerprintLayer(view.layer, view == sg_floating.viewIfLoaded ? view.bounds : view.frame);
        chipMix(view.subviews.count); chipMix(view.layer.sublayers.count);
        chipMix((uintptr_t)(__bridge void *)view.class);
        chipMix(view.clipsToBounds | (view.hidden << 1) | (identified << 2) | ((view.accessibilityIdentifier.length != 0) << 3));
        chipNumbers((CGFloat[]){view.alpha}, 1);
    }
#else
    BOOL record = NO;
#endif
    if (!CGRectIsEmpty(clip) && !chipVisibleThrough(view, host, &clip, ignoreOverlayFade)) clip = CGRectNull;
    CGRect visible = CGRectIsEmpty(clip) ? CGRectNull : CGRectIntersection(clip, [host convertRect:view.bounds fromView:view]);
    if (!record && CGRectIsEmpty(clip)) return CGFLOAT_MAX;
    BOOL control = !placement && ([view isKindOfClass:UIControl.class] || [view isKindOfClass:UIVisualEffectView.class]);
    BOOL owns = !CGRectIsEmpty(visible) && (identified || control || layerOwnPaint(view.layer));
    CGFloat top = CGFLOAT_MAX;
    for (CALayer *layer in view.layer.sublayers) {
        if ([layer.delegate isKindOfClass:UIView.class] && ((UIView *)layer.delegate).layer == layer) continue;
#if SG_DRIVER
        if (record) fingerprintLayer(layer, layer.frame);
#endif
        if (owns || CGRectIsEmpty(clip) || !layerPaints(layer)) continue;
        CGRect rect = CGRectIntersection(clip, [host convertRect:layer.frame fromView:view]);
        if (!CGRectIsEmpty(rect) && CGRectGetMinY(rect) < top) { *winner = view; top = CGRectGetMinY(rect); }
    }
    for (UIView *child in view.subviews) {
        UIView *candidate = nil;
        CGFloat other = chipTopInBranch(child, host, clip, &candidate, placement, ignoreOverlayFade);
        if (other < top) { top = other; *winner = candidate; }
    }
    if (owns) { *winner = view; return CGRectGetMinY(visible); }
    return top;
}

static CGFloat visibleChipTop(UIView *host, CGRect area) {
    UIView *floating = resolveLiveFloatingUnit(host);
#if SG_DRIVER
    sg_chip = nil;
    sg_tree = UINT64_C(14695981039346656037);
#endif
    if (!floating) return CGFLOAT_MAX;
    CGRect clip = CGRectNull;
    if (!CGRectIsEmpty(area) && floating.window && floating.window == host.window) {
        clip = CGRectIntersection(area, [host convertRect:host.window.bounds fromView:host.window]);
        clip = CGRectIntersection(clip, [host convertRect:floating.bounds fromView:floating]);
        for (UIView *v = floating.superview; v; v = v.superview)
            if (!chipVisibleThrough(v, host, &clip, NO)) { clip = CGRectNull; break; }
    }
    UIView *winner = nil;
    CGFloat top = chipTopInBranch(floating, host, clip, &winner, YES, NO);
#if SG_DRIVER
    sg_chip = winner;
#endif
    return top;
}

static NSUInteger sg_writingFloatingMask;
static void refreshEmptyStrip(UIView *host);
static void keepRoomUnderCover(UIView *host);

// With the lyric clock off, follow the inputs to the same chip measurement.
// Watch only the floating unit (including its masks); sublayers changes catch
// insertions/removals even when neither controller is laid out again.
@interface SGRFloatingStripWatch : NSObject
- (void)follow:(CALayer *)root;
@end

@implementation SGRFloatingStripWatch {
    NSSet<CALayer *> *_layers;
    __weak CALayer *_root;
    BOOL _rescan;
    atomic_bool _pending;
}
static void collectStripLayers(CALayer *layer, NSMutableSet *layers) {
    if (!layer || [layers containsObject:layer]) return;
    [layers addObject:layer];
    collectStripLayers(layer.mask, layers);
    for (CALayer *child in layer.sublayers) collectStripLayers(child, layers);
}
static NSArray<NSString *> *stripKeys(CALayer *layer) {
    static NSArray *keys, *shape, *gradient;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        keys = @[@"sublayers", @"mask", @"hidden", @"opacity", @"bounds", @"position", @"anchorPoint",
                 @"transform", @"sublayerTransform", @"masksToBounds", @"contents", @"backgroundColor", @"borderColor", @"borderWidth"];
        shape = [keys arrayByAddingObjectsFromArray:@[@"path", @"fillColor", @"strokeColor", @"lineWidth"]];
        gradient = [keys arrayByAddingObject:@"colors"];
    });
    return [layer isKindOfClass:CAShapeLayer.class] ? shape : [layer isKindOfClass:CAGradientLayer.class] ? gradient : keys;
}
- (void)follow:(CALayer *)root {
    if (root == _root && !_rescan) return;
    _root = root;
    _rescan = NO;
    NSMutableSet *next = [NSMutableSet set];
    collectStripLayers(root, next);
    for (CALayer *layer in _layers) if (![next containsObject:layer])
        for (NSString *key in stripKeys(layer)) [layer removeObserver:self forKeyPath:key];
    for (CALayer *layer in next) if (![_layers containsObject:layer])
        for (NSString *key in stripKeys(layer)) [layer addObserver:self forKeyPath:key options:0 context:NULL];
    _layers = next;
}
- (void)observeValueForKeyPath:(NSString *)key ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    if (sg_writingFloatingMask > 0) return;
    if (atomic_exchange(&_pending, true)) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        atomic_store(&self->_pending, false);
        if (!self->_root) return;
        self->_rescan = YES;
        refreshFloatingHost();
    });
}
@end

static void watchLineChip(CALayer *root) {
    static SGRFloatingStripWatch *watch;
    if (root && !watch) watch = [SGRFloatingStripWatch new];
    [watch follow:root];
    if (!root) watch = nil;
}

#pragma mark - FloatingElementsUnit suppression (Redesigned sole writer)

static NSString *const kChaptersIdentifier = @"nowplaying-npv-entity-segments-navigation-button";
static NSString *const kContentVideoSurfaceID = @"now-playing-view";
static const CGFloat kVideoSwitchMinLiveAlpha = 0.5;
static const CGFloat kFloatingMinVisibleAlpha = 0.01;
static char kFloatingSuppressKey;

static BOOL floatingControlAlphaLive(CGFloat alpha, NSString *identifier) {
    if ([identifier isEqualToString:SGVideoSwitchIdentifier]) {
        return alpha >= kVideoSwitchMinLiveAlpha;
    }
    return alpha > kFloatingMinVisibleAlpha;
}

static Class scrollOwnerClass(void) {
    static Class cls;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cls = NSClassFromString(@"_TtC21NowPlaying_ScrollImpl23NPVScrollViewController"); });
    return cls;
}

static BOOL hostHasVisibleScrollOwner(UIView *host) {
    UIWindow *window = host.window;
    Class ownerClass = scrollOwnerClass();
    if (!host || !window || !ownerClass) return NO;
    for (UIView *v = host.superview; v; v = v.superview) {
        UIResponder *next = v.nextResponder;
        if ([next isKindOfClass:ownerClass]) {
            UIViewController *owner = (UIViewController *)next;
            UIView *ownerView = owner.viewIfLoaded;
            if (ownerView == v && ownerView.window == window && [host isDescendantOfView:ownerView]) {
                NSNumber *visible = objc_getAssociatedObject(owner, &kScrollOwnerVisibleKey);
                return visible != nil && visible.boolValue;
            }
        }
    }
    return NO;
}

static BOOL playerHostCovered(UIView *host) {
    if (!host) return NO;
    if (host == sg_coveredHost && host.window && host.window == sg_coveredWindow) return YES;
    if (!SGRPlayerLyricLineOn()) return NO;
    SGRLyricLineView *line = objc_getAssociatedObject(host, &kLineKey);
    return line.playerCovered;
}

static void uncoverPlayerHost(UIView *host) {
    if (!host) return;
    if (host == sg_coveredHost) {
        sg_coveredHost = nil;
        sg_coveredWindow = nil;
    }
    if (host == sg_detachedHost) sg_detachedHost = nil;
    [objc_getAssociatedObject(host, &kLineKey) setPlayerCovered:NO];
    if (host.window) {
        sg_host = host;
        refreshFloatingHost();
    }
}

static void reconcileCoveredDescendantInOwner(UIViewController *owner) {
    UIView *ownerView = owner.viewIfLoaded;
    UIWindow *window = ownerView.window;
    if (!ownerView || !window) return;
    UIView *candidates[3] = { sg_coveredHost, sg_host, sg_detachedHost };
    for (size_t i = 0; i < 3; i++) {
        UIView *host = candidates[i];
        if (!host) continue;
        BOOL seen = NO;
        for (size_t j = 0; j < i; j++) {
            if (candidates[j] == host) { seen = YES; break; }
        }
        if (seen) continue;
        if (host.window != window || ![host isDescendantOfView:ownerView]) continue;
        if (playerHostCovered(host) || (host == sg_detachedHost && !sg_host)) {
            uncoverPlayerHost(host);
            return;
        }
    }
}

@interface SGRFloatingSuppressedState : NSObject
@property (nonatomic, strong) CALayer *emptyMask;
@property (nonatomic, strong) CALayer *savedMask;
@property (nonatomic) BOOL savedUserInteraction;
@property (nonatomic) BOOL savedAccessibilityHidden;
@property (nonatomic, copy) NSString *suppressedIdentifier;
@property (nonatomic, weak) UIView *suppressedUnit;
@end
@implementation SGRFloatingSuppressedState @end

static NSHashTable<UIView *> *sg_suppressedFloating;
static BOOL sg_reconcilingFloating;
static BOOL sg_placingLine;
static atomic_bool sg_floatingRefreshQueued;
static BOOL sg_floatingRefreshFollowUp;
static NSUInteger sg_internalInteractionDepth;

static void setFloatingUserInteractionInternal(UIView *view, BOOL enabled) {
    if (!view || view.userInteractionEnabled == enabled) return;
    sg_internalInteractionDepth++;
    view.userInteractionEnabled = enabled;
    sg_internalInteractionDepth--;
}

static void setFloatingMaskInternal(UIView *view, CALayer *mask) {
    if (!view || view.layer.mask == mask) return;
    sg_writingFloatingMask++;
    view.layer.mask = mask;
    sg_writingFloatingMask--;
}

static BOOL floatingUnitAttached(UIView *host, UIView *unit) {
    return SGRedesignedUI() && host && unit && host.window && unit.window == host.window && [unit isDescendantOfView:host];
}

static UIViewController *findAttachedFloatingUnitIn(UIView *root, UIView *host, Class floatingClass) {
    if (!root || !floatingClass) return nil;
    UIResponder *next = root.nextResponder;
    if ([next isKindOfClass:floatingClass] && ((UIViewController *)next).viewIfLoaded == root
        && floatingUnitAttached(host, root)) {
        return (UIViewController *)next;
    }
    for (UIView *child in root.subviews) {
        UIViewController *found = findAttachedFloatingUnitIn(child, host, floatingClass);
        if (found) return found;
    }
    return nil;
}

static UIView *resolveLiveFloatingUnit(UIView *host) {
    UIView *unit = sg_floating.viewIfLoaded;
    if (floatingUnitAttached(host, unit)) return unit;
    if (!SGRedesignedUI() || !host || !host.window) return nil;
    static Class floatingClass;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ floatingClass = NSClassFromString(@"_TtC20NowPlaying_ModesImpl20FloatingElementsUnit"); });
    UIViewController *found = findAttachedFloatingUnitIn(host, host, floatingClass);
    if (found) {
        sg_floating = found;
        return found.viewIfLoaded;
    }
    return nil;
}

static BOOL eligibleForFloatingSuppression(UIView *host, UIView *unit) {
    if (playerHostCovered(host) || !floatingUnitAttached(host, unit) || SGRPlayerTwoColumns()
        || SGRPlayerPageOpen() || SGRPlayerOverlayFaded(unit)) return NO;
    UIUserInterfaceIdiom idiom = host.traitCollection.userInterfaceIdiom;
    if (idiom == UIUserInterfaceIdiomUnspecified) idiom = UIDevice.currentDevice.userInterfaceIdiom;
    if (idiom != UIUserInterfaceIdiomPhone) return NO;
    if (host.bounds.size.height <= host.bounds.size.width) return NO;
    return YES;
}

static BOOL floatingViewNativeUserInteraction(UIView *view) {
    SGRFloatingSuppressedState *state = objc_getAssociatedObject(view, &kFloatingSuppressKey);
    return state ? state.savedUserInteraction : view.userInteractionEnabled;
}

// Visually hides target pills with an empty 0x0 CALayer mask so Spotify's own alpha remains
// untouched (alpha fades to 0 are observed immediately, and alpha fades to 1 never flash).
static void suppressFloatingView(UIView *view, NSString *identifier, UIView *unit) {
    if (!view) return;
    SGRFloatingSuppressedState *state = objc_getAssociatedObject(view, &kFloatingSuppressKey);
    if (!state) {
        state = [SGRFloatingSuppressedState new];
        state.emptyMask = [CALayer layer];
        state.savedMask = view.layer.mask;
        state.savedUserInteraction = view.userInteractionEnabled;
        state.savedAccessibilityHidden = view.accessibilityElementsHidden;
        objc_setAssociatedObject(view, &kFloatingSuppressKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    state.suppressedIdentifier = identifier;
    state.suppressedUnit = unit;
    if (!sg_suppressedFloating) sg_suppressedFloating = [NSHashTable weakObjectsHashTable];
    [sg_suppressedFloating addObject:view];
    if (view.layer.mask != state.emptyMask) {
        state.savedMask = view.layer.mask;
        setFloatingMaskInternal(view, state.emptyMask);
    }
    if (view.userInteractionEnabled) setFloatingUserInteractionInternal(view, NO);
    if (!view.accessibilityElementsHidden) view.accessibilityElementsHidden = YES;
}

static void restoreFloatingView(UIView *view) {
    if (!view) return;
    SGRFloatingSuppressedState *state = objc_getAssociatedObject(view, &kFloatingSuppressKey);
    if (!state) return;
    objc_setAssociatedObject(view, &kFloatingSuppressKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [sg_suppressedFloating removeObject:view];
    if (view.layer.mask == state.emptyMask) setFloatingMaskInternal(view, state.savedMask);
    if (view.userInteractionEnabled != state.savedUserInteraction) setFloatingUserInteractionInternal(view, state.savedUserInteraction);
    if (view.accessibilityElementsHidden != state.savedAccessibilityHidden) view.accessibilityElementsHidden = state.savedAccessibilityHidden;
}

static BOOL floatingControlNativelyLive(UIControl *control, UIView *unit, NSString *expectedID) {
    if (![control isKindOfClass:UIControl.class]) return NO;
    if (!unit || !unit.window || control.window != unit.window) return NO;
    if (![control isDescendantOfView:unit]) return NO;
    if (![control.accessibilityIdentifier isEqualToString:expectedID]) return NO;
    if (control.hidden || !control.enabled || !floatingViewNativeUserInteraction(control)) return NO;
    if (CGRectIsEmpty(control.bounds)) return NO;
    if (!floatingControlAlphaLive(control.alpha, expectedID)) return NO;
    for (UIView *v = control.superview; v; v = v.superview) {
        if (v.hidden || v.alpha <= 0.01 || CGRectIsEmpty(v.bounds)) return NO;
        if (v == unit) break;
    }
    return YES;
}

static BOOL videoSurfaceIsAttached(UIView *view) {
    SEL sel = @selector(isAttached);
    if (![view respondsToSelector:sel]) return NO;
    IMP imp = [view methodForSelector:sel];
    return imp ? ((BOOL (*)(id, SEL))imp)(view, sel) : NO;
}

static BOOL videoSurfaceHasContentCellID(UIView *view) {
    SEL sel = @selector(identifier);
    if (![view respondsToSelector:sel]) return NO;
    IMP imp = [view methodForSelector:sel];
    id ident = imp ? ((id (*)(id, SEL))imp)(view, sel) : nil;
    return [ident isKindOfClass:NSString.class] && [(NSString *)ident isEqualToString:kContentVideoSurfaceID];
}

static BOOL videoSurfaceVisibleInWindow(UIView *surface, UIView *host) {
    UIWindow *window = host.window;
    if (!surface || !window || surface.window != window || CGRectIsEmpty(surface.bounds)) return NO;
    CGRect visible = [surface convertRect:surface.bounds toView:window];
    visible = CGRectIntersection(visible, window.bounds);
    visible = CGRectIntersection(visible, [host convertRect:host.bounds toView:window]);
    if (CGRectIsNull(visible) || visible.size.width < 1 || visible.size.height < 1) return NO;
    for (UIView *v = surface; v; v = v.superview) {
        if (v.hidden || v.alpha <= 0.01 || CGRectIsEmpty(v.bounds)) return NO;
        if (v != surface && v.clipsToBounds) {
            CGRect clip = [v convertRect:v.bounds toView:window];
            visible = CGRectIntersection(visible, clip);
            if (CGRectIsNull(visible) || visible.size.width < 1 || visible.size.height < 1) return NO;
        }
        if (v == window) break;
    }
    return YES;
}

static BOOL hasActivePlayerVideoSurface(UIView *root, UIView *host) {
    if (!root || !host || root.hidden || root.alpha <= 0.01) return NO;
    if ([NSStringFromClass(root.class) containsString:@"SPTVideoSurfaceImpl"]) {
        return videoSurfaceHasContentCellID(root) && videoSurfaceIsAttached(root) && videoSurfaceVisibleInWindow(root, host);
    }
    for (UIView *child in root.subviews) {
        if (hasActivePlayerVideoSurface(child, host)) return YES;
    }
    return NO;
}

static UIView *findFloatingByID(UIView *root, NSString *identifier, int depth) {
    if (!root || depth > 12) return nil;
    if ([root.accessibilityIdentifier isEqualToString:identifier]) return root;
    for (UIView *child in root.subviews) {
        UIView *found = findFloatingByID(child, identifier, depth + 1);
        if (found) return found;
    }
    return nil;
}

static void scheduleFloatingHostRefresh(void) {
    if (NSThread.isMainThread && (sg_reconcilingFloating || sg_placingLine)) {
        sg_floatingRefreshFollowUp = YES;
        return;
    }
    if (atomic_exchange(&sg_floatingRefreshQueued, true)) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        atomic_store(&sg_floatingRefreshQueued, false);
        refreshFloatingHost();
    });
}

static void deferHostPlace(UIView *host) {
    if (!host) return;
    SGViewDeferRefresh(host, &kHostPlaceRefreshKey, ^(UIView *h) {
        if (h != sg_host) return;
        refreshFloatingHost();
    });
}

static void refreshFloatingHost(void) {
    UIView *host = sg_host;
    if (!host) return;
    if (!lineActiveFor(host)) {
        deferHostPlace(host);
        return;
    }
    if (sg_reconcilingFloating || sg_placingLine) {
        sg_floatingRefreshFollowUp = YES;
        return;
    }
    if (playerHostCovered(host)) {
        if (sg_suppressedFloating.count > 0) reconcileFloatingControls(host);
        return;
    }
    if (SGRPlayerLyricLineOn()) placeLine();
    else refreshEmptyStrip(host);
}

static BOOL fireLiveVideoSwitch(UIControl *control, UIView *unit) {
    UIView *currentUnit = resolveLiveFloatingUnit(sg_host);
    if (!SGVideoSwitchHidden() && unit && unit == currentUnit && eligibleForFloatingSuppression(sg_host, currentUnit)
        && floatingControlNativelyLive(control, currentUnit, SGVideoSwitchIdentifier)) {
        SGRFireControl(control);
        return YES;
    }
    if (control) restoreFloatingView(control);
    SGRPlayerTitleSetVideoSwitch(nil, NO, nil);
    refreshFloatingHost();
    return NO;
}

// Single source of truth for both Chapters pill suppression and ... menu availability:
// suppressing and offering Chapters use the exact same criteria so a masked pill without a menu item cannot occur.
static UIControl *liveChaptersControlIn(UIView *host) {
    UIView *unit = resolveLiveFloatingUnit(host);
    if (!eligibleForFloatingSuppression(host, unit)) return nil;
    if (!SGRPlayerMenuAvailableIn(host.window)) return nil;
    if (!SGURIString(SGPlayerState().track.URI).length) return nil;
    UIView *chaptersView = findFloatingByID(unit, kChaptersIdentifier, 0);
    if (![chaptersView isKindOfClass:UIControl.class]) return nil;
    if (!floatingControlNativelyLive((UIControl *)chaptersView, unit, kChaptersIdentifier)) return nil;
    return (UIControl *)chaptersView;
}

static UIControl *liveChaptersControl(void) {
    return liveChaptersControlIn(sg_host);
}

static BOOL fireLiveChapters(void) {
    UIControl *chapters = liveChaptersControl();
    if (!chapters) {
        refreshFloatingHost();
        return NO;
    }
    SGRFireControl(chapters);
    return YES;
}

@interface SGRVideoSurfaceWatch : NSObject
- (void)followLayers:(NSSet<CALayer *> *)next;
@end

@implementation SGRVideoSurfaceWatch {
    NSSet<CALayer *> *_layers;
    BOOL _active;
}
static NSArray<NSString *> *videoSurfaceWatchKeys(void) {
    static NSArray<NSString *> *keys;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        keys = @[@"hidden", @"opacity", @"bounds", @"position", @"transform", @"masksToBounds"];
    });
    return keys;
}
- (void)followLayers:(NSSet<CALayer *> *)next {
    _active = next.count > 0;
    if (!next.count && !_layers.count) return;
    if ([_layers isEqualToSet:next]) return;
    NSArray<NSString *> *keys = videoSurfaceWatchKeys();
    for (CALayer *layer in _layers) if (![next containsObject:layer])
        for (NSString *key in keys) [layer removeObserver:self forKeyPath:key];
    for (CALayer *layer in next) if (![_layers containsObject:layer])
        for (NSString *key in keys) [layer addObserver:self forKeyPath:key options:0 context:NULL];
    _layers = next.count ? [next copy] : nil;
}
- (void)dealloc {
    NSArray<NSString *> *keys = videoSurfaceWatchKeys();
    for (CALayer *layer in _layers)
        for (NSString *key in keys) [layer removeObserver:self forKeyPath:key];
}
- (void)observeValueForKeyPath:(NSString *)key ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    if (!_active) return;
    scheduleFloatingHostRefresh();
}
@end

static BOOL containsContentVideoSurface(UIView *root) {
    if (!root) return NO;
    if ([NSStringFromClass(root.class) containsString:@"SPTVideoSurfaceImpl"]) {
        return videoSurfaceHasContentCellID(root) && videoSurfaceIsAttached(root);
    }
    for (UIView *child in root.subviews) {
        if (containsContentVideoSurface(child)) return YES;
    }
    return NO;
}

static void collectVideoSurfaceAncestorLayers(UIView *root, UIView *host, NSMutableSet<CALayer *> *layers) {
    if (!root) return;
    if ([NSStringFromClass(root.class) containsString:@"SPTVideoSurfaceImpl"]) {
        if (videoSurfaceHasContentCellID(root) && videoSurfaceIsAttached(root)) {
            UIWindow *window = host.window;
            for (UIView *v = root; v; v = v.superview) {
                if (v.layer) [layers addObject:v.layer];
                if (v == window) break;
            }
        }
        return;
    }
    for (UIView *child in root.subviews) {
        collectVideoSurfaceAncestorLayers(child, host, layers);
    }
}

static void watchVideoSurfaces(UIView *host, BOOL needed) {
    static SGRVideoSurfaceWatch *watch;
    NSMutableSet<CALayer *> *layers = nil;
    if (needed && host && host.window && lineActive() && !playerHostCovered(host)) {
        layers = [NSMutableSet set];
        collectVideoSurfaceAncestorLayers(host, host, layers);
    }
    if (layers.count) {
        if (!watch) watch = [SGRVideoSurfaceWatch new];
        [watch followLayers:layers];
    } else {
        [watch followLayers:nil];
        watch = nil;
    }
}

static BOOL reconcileFloatingControls(UIView *host) {
    if (sg_reconcilingFloating) return sg_suppressedFloating.count > 0;
    sg_reconcilingFloating = YES;
    UIView *unit = resolveLiveFloatingUnit(host);
    BOOL covered = playerHostCovered(host);
    BOOL attached = !covered && floatingUnitAttached(host, unit);
    BOOL eligible = !covered && eligibleForFloatingSuppression(host, unit);
    BOOL hideSwitch = SGVideoSwitchHidden();
    BOOL overlayHolding = SGRPlayerPageOpen() || SGRPlayerOverlayFaded(unit);
    if (!overlayHolding) [sg_pageRestoredFloating removeAllObjects];

    for (UIView *v in [sg_suppressedFloating.allObjects copy]) {
        SGRFloatingSuppressedState *state = objc_getAssociatedObject(v, &kFloatingSuppressKey);
        BOOL isHideSwitch = hideSwitch && [state.suppressedIdentifier isEqualToString:SGVideoSwitchIdentifier];
        BOOL attachedTarget = state && attached && v.window == unit.window && [v isDescendantOfView:unit]
            && [v.accessibilityIdentifier isEqualToString:state.suppressedIdentifier];
        BOOL nativelyVisible = !v.hidden && floatingControlAlphaLive(v.alpha, state.suppressedIdentifier) && !CGRectIsEmpty(v.bounds);
        if (!attachedTarget || (!eligible && !isHideSwitch)
            || (!isHideSwitch && !nativelyVisible)) {
            // Remember pills unmasked solely because the lyrics page took the title slot so
            // cover-room occupancy keeps reflecting the state that returns when lyrics close.
            if (overlayHolding && attachedTarget && !eligible && !isHideSwitch && nativelyVisible) {
                if (!sg_pageRestoredFloating) sg_pageRestoredFloating = [NSHashTable weakObjectsHashTable];
                [sg_pageRestoredFloating addObject:v];
            }
            restoreFloatingView(v);
        }
    }

    if (!attached) {
        SGRPlayerTitleSetVideoSwitch(nil, NO, nil);
        watchVideoSurfaces(nil, NO);
        sg_reconcilingFloating = NO;
        if (sg_floatingRefreshFollowUp && !sg_placingLine) {
            sg_floatingRefreshFollowUp = NO;
            scheduleFloatingHostRefresh();
        }
        return NO;
    }

    BOOL suppressedAny = NO;
    BOOL mountedVideoSwitch = NO;
    UIView *switchView = findFloatingByID(unit, SGVideoSwitchIdentifier, 0);
    UIView *chaptersView = findFloatingByID(unit, kChaptersIdentifier, 0);

    // SGVideoSwitchHidden() applies in all Redesigned presentations (including iPad and landscape),
    // keeping any attached switch control masked even if Spotify temporarily sets alpha=0 or hidden=YES.
    if (hideSwitch) {
        SGRPlayerTitleSetVideoSwitch(nil, NO, nil);
        if (switchView) {
            suppressFloatingView(switchView, SGVideoSwitchIdentifier, unit);
            suppressedAny = YES;
        }
    } else if (eligible && [switchView isKindOfClass:UIControl.class]
               && floatingControlNativelyLive((UIControl *)switchView, unit, SGVideoSwitchIdentifier)) {
        BOOL videoActive = hasActivePlayerVideoSurface(host, host);
        __weak UIControl *weakSwitch = (UIControl *)switchView;
        __weak UIView *weakUnit = unit;
        BOOL mounted = SGRPlayerTitleSetVideoSwitch((UIControl *)switchView, videoActive, ^BOOL {
            return fireLiveVideoSwitch(weakSwitch, weakUnit);
        });
        mountedVideoSwitch = mounted;
        if (mounted) {
            suppressFloatingView(switchView, SGVideoSwitchIdentifier, unit);
            suppressedAny = YES;
        } else {
            restoreFloatingView(switchView);
        }
    } else {
        SGRPlayerTitleSetVideoSwitch(nil, NO, nil);
        if (switchView) restoreFloatingView(switchView);
    }

    UIControl *chaptersCtrl = liveChaptersControlIn(host);
    if (chaptersCtrl) {
        suppressFloatingView(chaptersCtrl, kChaptersIdentifier, unit);
        suppressedAny = YES;
    } else if (chaptersView) {
        restoreFloatingView(chaptersView);
    }

    for (UIView *v in [sg_suppressedFloating.allObjects copy]) {
        if (v != switchView && v != chaptersCtrl) restoreFloatingView(v);
    }

    watchVideoSurfaces(host, mountedVideoSwitch);
    sg_reconcilingFloating = NO;
    if (sg_floatingRefreshFollowUp && !sg_placingLine) {
        sg_floatingRefreshFollowUp = NO;
        scheduleFloatingHostRefresh();
    }
    return suppressedAny;
}

static void refreshVideoSurfaceHost(void) {
    if (NSThread.isMainThread) refreshFloatingHost();
    else scheduleFloatingHostRefresh();
}

static void refreshVideoSurfaceFor(UIView *surface) {
    if (!videoSurfaceHasContentCellID(surface)) return;
    if (!surface.window) scheduleFloatingHostRefresh();
    else refreshVideoSurfaceHost();
}

static CALayer *floatingWatchRootFor(UIView *host) {
    if (!host || !lineActiveFor(host) || playerHostCovered(host)) return nil;
    UIView *unit = resolveLiveFloatingUnit(host);
    if (!floatingUnitAttached(host, unit)) return nil;
    SGRLyricLineView *line = SGRPlayerLyricLineOn() ? objc_getAssociatedObject(host, &kLineKey) : nil;
    BOOL needsSuppressionWatch = eligibleForFloatingSuppression(host, unit) || SGVideoSwitchHidden();
    BOOL needsLyricWatch = SGRPlayerLyricLineOn() && line.running;
    return (needsSuppressionWatch || needsLyricWatch) ? unit.layer : nil;
}

// Reconciles target floating pills and restores the artwork's ordinary square whenever
// nothing else paints in FloatingElementsUnit.
static void refreshEmptyStrip(UIView *host) {
    if (host && !lineActiveFor(host)) {
        deferHostPlace(host);
        return;
    }
    if (host) SGViewClearPendingRefresh(host, &kHostPlaceRefreshKey);
    BOOL suppressed = reconcileFloatingControls(host);
    UIView *unit = resolveLiveFloatingUnit(host);
    BOOL empty = NO;
    if (eligibleForFloatingSuppression(host, unit)) {
        UIView *stack = SGRFindByIdentifier(host, @"npv.bottomStackView", &kStackKey);
        if (stack && [unit isDescendantOfView:stack] && (SGVideoSwitchHidden() || suppressed)) {
            CGRect strip = [host convertRect:unit.bounds fromView:unit];
            UIView *winner = nil;
            empty = !CGRectIsEmpty(strip) && CGRectContainsRect([host convertRect:stack.bounds fromView:stack], strip) &&
                chipTopInBranch(unit, unit, unit.bounds, &winner, NO, NO) == CGFLOAT_MAX;
        }
    }
    watchLineChip(floatingWatchRootFor(host));
    SGRPlayerEmptyStripIn(empty ? host : nil);
    if (!SGRPlayerLyricLineOn()) keepRoomUnderCover(host);
}
