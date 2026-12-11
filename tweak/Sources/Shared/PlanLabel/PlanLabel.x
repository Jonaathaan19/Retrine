// Strictly cosmetic UIKit customization of the "Your plan" plan label in Account settings
// (Status Row and Current Plan Card) and the optional Side Drawer plan badge.
// Zero hooks are installed on a Default-mode launch; when active, original label state is snapshotted
// via a lightweight UILabel mirror and updated on async Spotify mutations so reverting to Default
// restores Spotify's latest original state and short-circuits every hook on `!active`.
#import <objc/runtime.h>
#import "Core/SGCore.h"
#import "PlanLabel.h"

static NSString *const kCurrentPlanCardTitleID = @"Components.UI.CurrentPlanCard.HeaderTitleLabel";
static NSString *const kSideDrawerBadgeID = @"Components.UI.SideDrawer.BadgeLabel";
static NSString *const kYourPlanRowSideDrawerID = @"Components.UI.YourPlanRowSideDrawer";
static NSString *const kEncoreLabelID = @"Encore.Label";
static NSString *const kEncoreInternalID = @"Encore.Label-internal";

@interface SGPlanLabelSnapshot : NSObject
@property (nonatomic, weak) UILabel *label;
@property (nonatomic, weak) UIView *badgeWrapper;
@property (nonatomic, weak) UIView *pill;
@property (nonatomic, strong) UIColor *originalBackground;
@property (nonatomic) BOOL originalPillHidden;
@property (nonatomic, strong) UILabel *mirror;
@property (nonatomic) BOOL originalHidden;
@property (nonatomic) BOOL originalIsAccessibilityElement;
@property (nonatomic) BOOL originalAccessibilityElementsHidden;
@property (nonatomic, copy) NSString *originalExplicitAccessibilityLabel;
@end

@implementation SGPlanLabelSnapshot
@end

static NSHashTable<UILabel *> *trackedLabels;
static char kSnapshotKey;
static NSMapTable<UIView *, SGPlanLabelSnapshot *> *badgeOwners;
static NSMapTable<UIView *, UILabel *> *detachedPills;
static BOOL applying;
static BOOL active;

static void installPlanLabelHooks(void);

static UIColor *srgbColor(NSInteger rgb) {
    CGColorRef cg = CGColorCreateSRGB(((rgb >> 16) & 0xFF) / 255.0,
                                      ((rgb >> 8) & 0xFF) / 255.0,
                                      (rgb & 0xFF) / 255.0, 1);
    UIColor *color = [UIColor colorWithCGColor:cg];
    CGColorRelease(cg);
    return color;
}

static NSString *explicitAccessibilityLabelOf(UILabel *label) {
    typedef NSString *(*SGA11yLabelIMP)(id, SEL);
    static SGA11yLabelIMP viewA11yLabelIMP;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // Bypass UILabel's fallback-to-text override so an explicit accessibilityLabel
        // that happens to equal label.text is distinguished from an unset (implicit) one.
        viewA11yLabelIMP = (SGA11yLabelIMP)[UIView instanceMethodForSelector:@selector(accessibilityLabel)];
    });
    return viewA11yLabelIMP ? viewA11yLabelIMP(label, @selector(accessibilityLabel)) : nil;
}

static BOOL isButtonLabel(UIView *view) {
    return SGClassNamed(view.class, @"UIButtonLabel");
}

static BOOL isEncoreInternalLabel(UILabel *label) {
    if ([label.accessibilityIdentifier isEqualToString:kEncoreInternalID]) return YES;
    UIView *parent = label.superview;
    if (!parent) return NO;
    return [parent.accessibilityIdentifier isEqualToString:kEncoreLabelID] || SGClassNamed(parent.class, @"EncoreLabel");
}

static UILabel *firstDirectLabelIn(UIView *container) {
    for (UIView *sub in container.subviews) {
        if ([sub isKindOfClass:UILabel.class] && !isButtonLabel(sub)) return (UILabel *)sub;
    }
    return nil;
}

static BOOL isPlanRow(UIView *view) {
    return SGClassNamed(view.class, @"YourPlanSideDrawer") ||
           [view.accessibilityIdentifier isEqualToString:kYourPlanRowSideDrawerID];
}

static BOOL isInsideYourPlanSideDrawer(UIView *view) {
    for (UIView *ancestor = view.superview; ancestor; ancestor = ancestor.superview) {
        if (isPlanRow(ancestor)) return YES;
    }
    return NO;
}

static BOOL containsCurrentPlanCard(UIView *view) {
    if (SGClassNamed(view.class, @"CurrentPlanCard") ||
        [view.accessibilityIdentifier isEqualToString:kCurrentPlanCardTitleID]) return YES;
    for (UIView *sub in view.subviews) {
        if (containsCurrentPlanCard(sub)) return YES;
    }
    return NO;
}

static UILabel *firstEncoreLabelIn(UIView *view) {
    if ([view isKindOfClass:UILabel.class] && !isButtonLabel(view) && isEncoreInternalLabel((UILabel *)view)) {
        return (UILabel *)view;
    }
    for (UIView *sub in view.subviews) {
        UILabel *found = firstEncoreLabelIn(sub);
        if (found) return found;
    }
    return nil;
}

BOOL SGPlanLabelIsTargetLabel(UILabel *label) {
    if (![label isKindOfClass:UILabel.class] || isButtonLabel(label)) return NO;

    NSString *identifier = label.accessibilityIdentifier;
    if ([identifier isEqualToString:kCurrentPlanCardTitleID]) {
        return YES;
    }
    if ([identifier isEqualToString:kSideDrawerBadgeID]) {
        return isInsideYourPlanSideDrawer(label);
    }

    UIView *parent = label.superview;
    if (parent && ![parent isKindOfClass:UILabel.class]) {
        NSString *parentID = parent.accessibilityIdentifier;
        if ([parentID isEqualToString:kCurrentPlanCardTitleID]) {
            return firstDirectLabelIn(parent) == label;
        }
        if ([parentID isEqualToString:kSideDrawerBadgeID]) {
            return firstDirectLabelIn(parent) == label && isInsideYourPlanSideDrawer(parent);
        }
    }

    if (!isEncoreInternalLabel(label)) return NO;

    for (UIView *ancestor = parent; ancestor; ancestor = ancestor.superview) {
        if (SGClassNamed(ancestor.class, @"CurrentPlanCard")) return NO;
        if (SGClassNamed(ancestor.class, @"PlanOverviewElement")) {
            if (containsCurrentPlanCard(ancestor)) return NO;
            return firstEncoreLabelIn(ancestor) == label;
        }
    }
    return NO;
}

static SGPlanLabelSnapshot *captureSnapshot(UILabel *label) {
    SGPlanLabelSnapshot *snap = [SGPlanLabelSnapshot new];
    snap.label = label;
    BOOL prevApplying = applying;
    applying = YES;
    UILabel *mirror = [UILabel new];
    mirror.font = label.font;
    mirror.textColor = label.textColor;
    mirror.textAlignment = label.textAlignment;
    mirror.lineBreakMode = label.lineBreakMode;
    if (label.attributedText) {
        mirror.attributedText = [label.attributedText copy];
    } else {
        mirror.text = [label.text copy];
    }
    applying = prevApplying;

    snap.mirror = mirror;
    snap.originalHidden = label.hidden;
    snap.originalIsAccessibilityElement = label.isAccessibilityElement;
    snap.originalAccessibilityElementsHidden = label.accessibilityElementsHidden;
    snap.originalExplicitAccessibilityLabel = [explicitAccessibilityLabelOf(label) copy];
    objc_setAssociatedObject(label, &kSnapshotKey, snap, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (!trackedLabels) trackedLabels = [NSHashTable weakObjectsHashTable];
    [trackedLabels addObject:label];
    return snap;
}

static void invalidateLayoutAround(UILabel *label, BOOL layoutNow) {
    [label invalidateIntrinsicContentSize];
    [label setNeedsLayout];
    UIView *layoutRoot = label.superview;
    NSUInteger depth = 0;
    for (UIView *v = label.superview; v && depth < 8; v = v.superview, depth++) {
        [v invalidateIntrinsicContentSize];
        [v setNeedsLayout];
        layoutRoot = v;
        if (SGClassNamed(v.class, @"PlanOverviewElement") ||
            SGClassNamed(v.class, @"CurrentPlanCard") ||
            [v isKindOfClass:UICollectionViewCell.class]) {
            break;
        }
    }
    if (layoutNow && label.window && layoutRoot) {
        [layoutRoot layoutIfNeeded];
    }
}

static BOOL sameObject(id a, id b) {
    return a == b || [a isEqual:b];
}

static void detachBadge(SGPlanLabelSnapshot *snap) {
    UIView *pill = snap.pill;
    if (pill) [badgeOwners removeObjectForKey:pill];
    if (snap.badgeWrapper) {
        [badgeOwners removeObjectForKey:snap.badgeWrapper];
        snap.badgeWrapper = nil;
    }
    if (!pill) return;
    if (!badgeOwners.count) badgeOwners = nil;
    // Moving a pill between rows in the same window need not move its label relative to the window.
    if (active && [snap.label isDescendantOfView:pill]) {
        if (!detachedPills) detachedPills = [NSMapTable weakToWeakObjectsMapTable];
        [detachedPills setObject:snap.label forKey:pill];
    }
    if (!sameObject(pill.backgroundColor, snap.originalBackground)) pill.backgroundColor = snap.originalBackground;
    if (pill.hidden != snap.originalPillHidden) pill.hidden = snap.originalPillHidden;
    snap.pill = nil;
    snap.originalBackground = nil;
}

static double linearChannel(NSInteger component) {
    double c = (component & 0xFF) / 255.0;
    return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4);
}

static NSInteger contrastingText(NSInteger rgb) {
    double luminance = 0.2126 * linearChannel(rgb >> 16) + 0.7152 * linearChannel(rgb >> 8) + 0.0722 * linearChannel(rgb);
    double blackContrast = (luminance + 0.05) / 0.05;
    double whiteContrast = 1.05 / (luminance + 0.05);
    return blackContrast > whiteContrast ? 0 : 0xFFFFFF;
}

static NSInteger styleBadge(SGPlanLabelSnapshot *snap, SGPlanLabelMode mode, NSInteger textRGB) {
    UILabel *label = snap.label;
    UIView *badge = [label.accessibilityIdentifier isEqualToString:kSideDrawerBadgeID] ? label : label.superview;
    UIView *pill = badge.superview;
    // Spotify's badge has its own rounded, single-child UIView, not the row or its layout stack.
    if (![badge.accessibilityIdentifier isEqualToString:kSideDrawerBadgeID] ||
        ![pill isMemberOfClass:UIView.class] || isPlanRow(pill) ||
        pill.layer.cornerRadius <= 0 || pill.subviews.count != 1 || !isInsideYourPlanSideDrawer(pill)) {
        detachBadge(snap);
        return textRGB;
    }
    if (snap.pill != pill) {
        detachBadge(snap);
        snap.pill = pill;
        snap.originalBackground = pill.backgroundColor;
        snap.originalPillHidden = pill.hidden;
        [detachedPills removeObjectForKey:pill];
        if (!detachedPills.count) detachedPills = nil;
        if (!badgeOwners) {
            badgeOwners = [NSMapTable mapTableWithKeyOptions:NSPointerFunctionsWeakMemory | NSPointerFunctionsObjectPointerPersonality
                                                valueOptions:NSPointerFunctionsStrongMemory];
        }
        [badgeOwners setObject:snap forKey:pill];
        if (badge != label) {
            snap.badgeWrapper = badge;
            [badgeOwners setObject:snap forKey:badge];
        }
    }
    NSInteger rgb = mode == SGPlanLabelModeCustom ? SGPlanLabelBackgroundColorRGB() : SGPlanLabelNoColor;
    UIColor *background = rgb == SGPlanLabelNoColor ? snap.originalBackground : srgbColor(rgb);
    if (!sameObject(pill.backgroundColor, background)) pill.backgroundColor = background;
    BOOL hidden = mode == SGPlanLabelModeHidden || snap.originalPillHidden;
    if (pill.hidden != hidden) pill.hidden = hidden;
    return rgb != SGPlanLabelNoColor && textRGB == SGPlanLabelNoColor ? contrastingText(rgb) : textRGB;
}

static void restoreLabel(UILabel *label, BOOL layoutNow) {
    SGPlanLabelSnapshot *snap = objc_getAssociatedObject(label, &kSnapshotKey);
    if (!snap) return;

    BOOL prevApplying = applying;
    applying = YES;
    detachBadge(snap);
    label.hidden = snap.originalHidden;
    label.isAccessibilityElement = snap.originalIsAccessibilityElement;
    label.accessibilityElementsHidden = snap.originalAccessibilityElementsHidden;
    label.font = snap.mirror.font;
    label.textColor = snap.mirror.textColor;
    if (snap.mirror.attributedText) {
        label.attributedText = [snap.mirror.attributedText copy];
    } else {
        label.attributedText = nil;
        label.text = snap.mirror.text;
    }
    label.accessibilityLabel = snap.originalExplicitAccessibilityLabel;
    applying = prevApplying;

    objc_setAssociatedObject(label, &kSnapshotKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [trackedLabels removeObject:label];
    invalidateLayoutAround(label, layoutNow);
}

static void applyCustomStyle(UILabel *label, SGPlanLabelSnapshot *snap, BOOL layoutNow) {
    SGPlanLabelMode mode = SGPlanLabelModeNow();
    NSString *customText = mode == SGPlanLabelModeCustom ? SGPlanLabelCustomText() : nil;
    NSInteger customRGB = mode == SGPlanLabelModeCustom ? SGPlanLabelCustomColorRGB() : SGPlanLabelNoColor;

    BOOL prevApplying = applying;
    applying = YES;

    customRGB = styleBadge(snap, mode, customRGB);
    BOOL geometryChanged = NO;
    if (mode == SGPlanLabelModeHidden) {
        if (!label.hidden) {
            label.hidden = YES;
            geometryChanged = YES;
        }
        if (label.isAccessibilityElement) label.isAccessibilityElement = NO;
        if (!label.accessibilityElementsHidden) label.accessibilityElementsHidden = YES;
    } else {
        if (label.hidden != snap.originalHidden) {
            label.hidden = snap.originalHidden;
            geometryChanged = YES;
        }
        if (label.isAccessibilityElement != snap.originalIsAccessibilityElement) {
            label.isAccessibilityElement = snap.originalIsAccessibilityElement;
        }
        if (label.accessibilityElementsHidden != snap.originalAccessibilityElementsHidden) {
            label.accessibilityElementsHidden = snap.originalAccessibilityElementsHidden;
        }

        UILabel *mirror = snap.mirror;
        NSAttributedString *origAttr = mirror.attributedText;
        UIColor *targetColor = customRGB != SGPlanLabelNoColor ? srgbColor(customRGB) : mirror.textColor;
        NSAttributedString *targetAttributed = nil;
        if (customText.length) {
            NSMutableDictionary<NSAttributedStringKey, id> *attrs = [NSMutableDictionary dictionary];
            if (origAttr.length > 0) {
                [attrs addEntriesFromDictionary:[origAttr attributesAtIndex:0 effectiveRange:NULL]];
            } else if (mirror.font) {
                attrs[NSFontAttributeName] = mirror.font;
            }
            if (customRGB != SGPlanLabelNoColor && targetColor) {
                attrs[NSForegroundColorAttributeName] = targetColor;
            } else if (!attrs[NSForegroundColorAttributeName] && targetColor) {
                attrs[NSForegroundColorAttributeName] = targetColor;
            }
            targetAttributed = [[NSAttributedString alloc] initWithString:customText attributes:attrs];
        } else if (origAttr.length > 0) {
            if (customRGB != SGPlanLabelNoColor && targetColor) {
                NSMutableAttributedString *recolored = [origAttr mutableCopy];
                [recolored addAttribute:NSForegroundColorAttributeName value:targetColor range:NSMakeRange(0, recolored.length)];
                targetAttributed = recolored;
            } else {
                targetAttributed = origAttr;
            }
        }

        if (mirror.font && !sameObject(label.font, mirror.font)) {
            label.font = mirror.font;
            geometryChanged = YES;
        }
        if (targetAttributed) {
            if (!sameObject(label.text, targetAttributed.string)) geometryChanged = YES;
            if (![label.attributedText isEqualToAttributedString:targetAttributed]) {
                label.attributedText = targetAttributed;
            }
            if (targetColor && !sameObject(label.textColor, targetColor)) {
                label.textColor = targetColor;
            }
        } else {
            NSString *targetText = customText.length ? customText : mirror.text;
            if (!sameObject(label.text, targetText)) {
                label.attributedText = nil;
                label.text = targetText;
                geometryChanged = YES;
            }
            if (targetColor && !sameObject(label.textColor, targetColor)) {
                label.textColor = targetColor;
            }
        }

        NSString *desiredExplicitA11y = customText.length
            ? (snap.originalExplicitAccessibilityLabel ? customText : nil)
            : snap.originalExplicitAccessibilityLabel;
        NSString *currentExplicitA11y = explicitAccessibilityLabelOf(label);
        if (!sameObject(currentExplicitA11y, desiredExplicitA11y)) {
            label.accessibilityLabel = desiredExplicitA11y;
        }
    }

    applying = prevApplying;

    if (geometryChanged) {
        invalidateLayoutAround(label, layoutNow);
    }
}

static void syncLabel(UILabel *label, BOOL layoutNow) {
    SGPlanLabelSnapshot *snap = objc_getAssociatedObject(label, &kSnapshotKey);
    BOOL shouldApply = active && SGPlanLabelIsTargetLabel(label);
    if (!shouldApply) {
        if (snap) restoreLabel(label, layoutNow);
        return;
    }
    if (!snap) snap = captureSnapshot(label);
    applyCustomStyle(label, snap, layoutNow);
}

static void applyHierarchy(UIView *root, BOOL layoutNow) {
    if (!root) return;
    SGForEachView(root, ^(UIView *view) {
        if ([view isKindOfClass:UILabel.class]) {
            syncLabel((UILabel *)view, layoutNow);
        }
    });
}

void SGPlanLabelApplyToViewHierarchy(UIView *root) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ SGPlanLabelApplyToViewHierarchy(root); });
        return;
    }
    active = SGPlanLabelIsActive();
    if (!active) {
        detachedPills = nil;
        for (UILabel *label in trackedLabels.allObjects) {
            restoreLabel(label, YES);
        }
        return;
    }
    installPlanLabelHooks();
    applyHierarchy(root, YES);
}

void SGRefreshPlanLabels(void) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ SGRefreshPlanLabels(); });
        return;
    }
    active = SGPlanLabelIsActive();
    if (!active) {
        detachedPills = nil;
        for (UILabel *label in trackedLabels.allObjects) {
            restoreLabel(label, YES);
        }
        return;
    }
    installPlanLabelHooks();
    for (UILabel *label in trackedLabels.allObjects) {
        syncLabel(label, YES);
    }
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            applyHierarchy(window, YES);
        }
    }
}

%hook UILabel

- (void)didMoveToWindow {
    %orig;
    if (!active || applying || !NSThread.isMainThread) return;
    syncLabel(self, NO);
}

- (void)didMoveToSuperview {
    %orig;
    if (!active || applying || !NSThread.isMainThread) return;
    syncLabel(self, NO);
}

- (void)layoutSubviews {
    %orig;
    if (!active || applying || !NSThread.isMainThread) return;
    syncLabel(self, NO);
}

- (void)setAccessibilityIdentifier:(NSString *)identifier {
    %orig;
    if (!active || applying || !NSThread.isMainThread) return;
    syncLabel(self, NO);
}

- (void)setText:(NSString *)text {
    if (!active || applying || !NSThread.isMainThread) {
        %orig(text);
        return;
    }
    SGPlanLabelSnapshot *snap = objc_getAssociatedObject(self, &kSnapshotKey);
    if (!SGPlanLabelIsTargetLabel(self)) {
        if (snap) restoreLabel(self, NO);
        %orig(text);
        return;
    }
    if (!snap) {
        applying = YES;
        %orig(text);
        applying = NO;
        snap = captureSnapshot(self);
    } else {
        applying = YES;
        snap.mirror.text = text;
        applying = NO;
    }
    applyCustomStyle(self, snap, NO);
}

- (void)setAttributedText:(NSAttributedString *)attributedText {
    if (!active || applying || !NSThread.isMainThread) {
        %orig(attributedText);
        return;
    }
    SGPlanLabelSnapshot *snap = objc_getAssociatedObject(self, &kSnapshotKey);
    if (!SGPlanLabelIsTargetLabel(self)) {
        if (snap) restoreLabel(self, NO);
        %orig(attributedText);
        return;
    }
    if (!snap) {
        applying = YES;
        %orig(attributedText);
        applying = NO;
        snap = captureSnapshot(self);
    } else {
        applying = YES;
        snap.mirror.attributedText = attributedText;
        applying = NO;
    }
    applyCustomStyle(self, snap, NO);
}

- (void)setFont:(UIFont *)font {
    if (!active || applying || !NSThread.isMainThread) {
        %orig(font);
        return;
    }
    SGPlanLabelSnapshot *snap = objc_getAssociatedObject(self, &kSnapshotKey);
    if (!SGPlanLabelIsTargetLabel(self)) {
        if (snap) restoreLabel(self, NO);
        %orig(font);
        return;
    }
    if (!snap) {
        applying = YES;
        %orig(font);
        applying = NO;
        snap = captureSnapshot(self);
    } else {
        applying = YES;
        snap.mirror.font = font;
        applying = NO;
    }
    applyCustomStyle(self, snap, NO);
}

- (void)setTextColor:(UIColor *)textColor {
    if (!active || applying || !NSThread.isMainThread) {
        %orig(textColor);
        return;
    }
    SGPlanLabelSnapshot *snap = objc_getAssociatedObject(self, &kSnapshotKey);
    if (!SGPlanLabelIsTargetLabel(self)) {
        if (snap) restoreLabel(self, NO);
        %orig(textColor);
        return;
    }
    if (!snap) {
        applying = YES;
        %orig(textColor);
        applying = NO;
        snap = captureSnapshot(self);
    } else {
        applying = YES;
        snap.mirror.textColor = textColor;
        applying = NO;
    }
    applyCustomStyle(self, snap, NO);
}

- (void)setHidden:(BOOL)hidden {
    if (!active || applying || !NSThread.isMainThread) {
        %orig(hidden);
        return;
    }
    SGPlanLabelSnapshot *snap = objc_getAssociatedObject(self, &kSnapshotKey);
    if (!SGPlanLabelIsTargetLabel(self)) {
        if (snap) restoreLabel(self, NO);
        %orig(hidden);
        return;
    }
    if (!snap) {
        applying = YES;
        %orig(hidden);
        applying = NO;
        snap = captureSnapshot(self);
    } else {
        snap.originalHidden = hidden;
    }
    applyCustomStyle(self, snap, NO);
}

- (void)setAccessibilityLabel:(NSString *)accessibilityLabel {
    if (!active || applying || !NSThread.isMainThread) {
        %orig(accessibilityLabel);
        return;
    }
    SGPlanLabelSnapshot *snap = objc_getAssociatedObject(self, &kSnapshotKey);
    if (!SGPlanLabelIsTargetLabel(self)) {
        if (snap) restoreLabel(self, NO);
        %orig(accessibilityLabel);
        return;
    }
    if (!snap) {
        applying = YES;
        %orig(accessibilityLabel);
        applying = NO;
        snap = captureSnapshot(self);
    } else {
        snap.originalExplicitAccessibilityLabel = [accessibilityLabel copy];
    }
    applyCustomStyle(self, snap, NO);
}

- (void)setIsAccessibilityElement:(BOOL)isAccessibilityElement {
    if (!active || applying || !NSThread.isMainThread) {
        %orig(isAccessibilityElement);
        return;
    }
    SGPlanLabelSnapshot *snap = objc_getAssociatedObject(self, &kSnapshotKey);
    if (!SGPlanLabelIsTargetLabel(self)) {
        if (snap) restoreLabel(self, NO);
        %orig(isAccessibilityElement);
        return;
    }
    if (!snap) {
        applying = YES;
        %orig(isAccessibilityElement);
        applying = NO;
        snap = captureSnapshot(self);
    } else {
        snap.originalIsAccessibilityElement = isAccessibilityElement;
    }
    applyCustomStyle(self, snap, NO);
}

- (void)setAccessibilityElementsHidden:(BOOL)accessibilityElementsHidden {
    if (!active || applying || !NSThread.isMainThread) {
        %orig(accessibilityElementsHidden);
        return;
    }
    SGPlanLabelSnapshot *snap = objc_getAssociatedObject(self, &kSnapshotKey);
    if (!SGPlanLabelIsTargetLabel(self)) {
        if (snap) restoreLabel(self, NO);
        %orig(accessibilityElementsHidden);
        return;
    }
    if (!snap) {
        applying = YES;
        %orig(accessibilityElementsHidden);
        applying = NO;
        snap = captureSnapshot(self);
    } else {
        snap.originalAccessibilityElementsHidden = accessibilityElementsHidden;
    }
    applyCustomStyle(self, snap, NO);
}

%end

static SGPlanLabelSnapshot *badgeOwner(UIView *view) {
    if (!active || applying || !NSThread.isMainThread || !badgeOwners) return nil;
    SGPlanLabelSnapshot *snap = [badgeOwners objectForKey:view];
    if (snap && !snap.label) {
        detachBadge(snap);
        return nil;
    }
    return snap;
}

%hook UIView

- (void)setBackgroundColor:(UIColor *)color {
    SGPlanLabelSnapshot *snap = badgeOwner(self);
    if (snap && snap.pill == self) {
        snap.originalBackground = color;
        syncLabel(snap.label, NO);
        return;
    }
    %orig(color);
}

- (void)setHidden:(BOOL)hidden {
    SGPlanLabelSnapshot *snap = badgeOwner(self);
    if (snap && snap.pill == self) {
        snap.originalPillHidden = hidden;
        syncLabel(snap.label, NO);
        return;
    }
    %orig(hidden);
}

- (void)didMoveToSuperview {
    %orig;
    if (!active || applying || !NSThread.isMainThread) return;
    SGPlanLabelSnapshot *snap = badgeOwner(self);
    UILabel *label = snap.label ?: [detachedPills objectForKey:self];
    if (label && [label isDescendantOfView:self]) syncLabel(label, NO);
}

- (void)setAccessibilityIdentifier:(NSString *)identifier {
    if (!active || applying || !NSThread.isMainThread || [self isKindOfClass:UILabel.class]) {
        %orig;
        return;
    }
    BOOL wasRow = [self.accessibilityIdentifier isEqualToString:kYourPlanRowSideDrawerID];
    %orig;
    if (wasRow && ![identifier isEqualToString:kYourPlanRowSideDrawerID]) {
        for (UILabel *label in trackedLabels.allObjects) {
            if ([label isDescendantOfView:self]) syncLabel(label, NO);
        }
        return;
    }
    SGPlanLabelSnapshot *snap = badgeOwner(self);
    if (snap) syncLabel(snap.label, NO);
    if ([identifier isEqualToString:kCurrentPlanCardTitleID] ||
        [identifier isEqualToString:kSideDrawerBadgeID] ||
        [identifier isEqualToString:kYourPlanRowSideDrawerID]) {
        applyHierarchy(self, NO);
    }
}

%end

static void installPlanLabelHooks(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        %init;
    });
}

%ctor {
    active = SGPlanLabelIsActive();
    if (active) installPlanLabelHooks();
    [NSNotificationCenter.defaultCenter addObserverForName:NSUserDefaultsDidChangeNotification
                                                    object:nil
                                                     queue:nil
                                                usingBlock:^(NSNotification *note) {
        dispatch_async(dispatch_get_main_queue(), ^{
            SGPrefsChanged();
            SGRefreshPlanLabels();
        });
    }];
}
