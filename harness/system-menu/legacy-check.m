#import "Core/SGCore.h"
#import "Core/SGGlassThumb.h"
#import "Redesigned/Kit/SGRGlass.h"
#import "Redesigned/Kit/SGRRestyle.h"
#import "Redesigned/Kit/SGRAlertScreen.h"
#import "Redesigned/Kit/SGRSurface.h"
#import "Redesigned/ContextMenu/SGRDropdownController.h"
#import "Shared/Player/DJQueueHeader.h"
#import "../harness-fail.h"
#import "../harness-wait.h"
#import "Settings/SGPage.h"

BOOL SGRedesignAvailable(void) { return ![NSUserDefaults.standardUserDefaults boolForKey:@"legacy-dropdown"]; }
BOOL SGRedesignedUI(void) { return YES; }
BOOL SGNativeUI(void) { return NO; }
BOOL SGMotionAppleMusicOn(void) { return YES; }
UIImage *SGPlaceholderArtwork(UIColor *tint) { return nil; }

__attribute__((objc_runtime_name("_TtC7Fixture4Peer")))
@interface FixturePeer : UIView
@end
@implementation FixturePeer
@end

static void check(BOOL ok, NSString *message) { if (!ok) HARNESS_FAIL(@"%@", message); }

static NSHashTable *activeLinks;
static void watchDisplayLinks(void) {
    activeLinks = [NSHashTable weakObjectsHashTable];
    SEL make = @selector(displayLinkWithTarget:selector:);
    Method factory = class_getClassMethod(CADisplayLink.class, make);
    IMP create = method_getImplementation(factory);
    method_setImplementation(factory, imp_implementationWithBlock(^CADisplayLink *(Class cls, id target, SEL tick) {
        CADisplayLink *link = ((id (*)(Class, SEL, id, SEL))create)(cls, make, target, tick);
        if ([NSBundle bundleForClass:[target class]] == NSBundle.mainBundle) [activeLinks addObject:link];
        return link;
    }));
    SEL stop = @selector(invalidate);
    Method invalidate = class_getInstanceMethod(CADisplayLink.class, stop);
    IMP original = method_getImplementation(invalidate);
    method_setImplementation(invalidate, imp_implementationWithBlock(^(CADisplayLink *link) {
        [activeLinks removeObject:link];
        ((void (*)(id, SEL))original)(link, stop);
    }));
}

static BOOL legacyExpected(void) {
    return [NSUserDefaults.standardUserDefaults boolForKey:@"legacy-dropdown"] && [NSUserDefaults.standardUserDefaults boolForKey:SGKeyLegacyGlass];
}

void testPageSlider(UIWindow *window) {
    UIViewController *root = window.rootViewController;
    SGPage *page = [SGPage new];
    [root addChildViewController:page];
    [root.view addSubview:page.view];
    [page didMoveToParentViewController:root];
    UISlider *slider = [[UISlider alloc] initWithFrame:CGRectMake(20, 260, 180, 44)];
    UIImage *original = [slider thumbImageForState:UIControlStateNormal];
    [page.view addSubview:slider];
    [slider layoutIfNeeded];
    check(([slider thumbImageForState:UIControlStateNormal] != original) == legacyExpected(), @"SGPage slider thumb did not match the requested OS/material lane");
    [slider removeFromSuperview];
    check([slider thumbImageForState:UIControlStateNormal] == original, @"slider removed from settings kept its Legacy thumb");
    [page willMoveToParentViewController:nil];
    [page.view removeFromSuperview];
    [page removeFromParentViewController];
}

static void testControls(UIView *host) {
    UISwitch *toggle = [UISwitch new];
    // Test the pre-26 51pt native switch, not the host runtime's wider intrinsic size.
    toggle.bounds = CGRectMake(0, 0, 51, 31);
    toggle.center = CGPointMake(70, 200);
    [host addSubview:toggle];
    UISlider *slider = [[UISlider alloc] initWithFrame:CGRectMake(20, 260, 180, 44)];
    [host addSubview:slider];
    slider.value = 0.25;
    UIImage *original = [slider thumbImageForState:UIControlStateNormal];
    SGGlassThumbAttach(slider, CGSizeMake(34, 22));
    SGGlassSwitchAttach(toggle);
    check(slider.value == 0.25 && !toggle.on, @"installing the thumb changed the control value");
    if (legacyExpected()) {
        check([slider thumbImageForState:UIControlStateNormal] != original, @"Legacy slider did not replace its native thumb");
        check(SGGlassSwitchContains(toggle, CGPointMake(-4, CGRectGetMidY(toggle.bounds))), [NSString stringWithFormat:@"Legacy switch did not cover the extra track outside %@", NSStringFromCGRect(toggle.bounds)]);
        SGGlassSwitchDetach(toggle);
        check(!SGGlassSwitchContains(toggle, CGPointMake(-4, CGRectGetMidY(toggle.bounds))), @"detached switch kept its extended hit target");
    } else check([slider thumbImageForState:UIControlStateNormal] == original && !SGGlassSwitchContains(toggle, CGPointZero), @"Chrome restyled a native control");
    [slider removeFromSuperview];
    [toggle removeFromSuperview];
}

static NSUInteger djTaps;
void SGDJQueueNextSetTapped(void) { djTaps++; }
CGFloat SGDJQueueActionLeadingEdge(UIView *page, UIView *edit) { return CGRectGetMinX([edit convertRect:edit.bounds toView:page]); }

static void testDJ(UIView *page) {
    UIStackView *stack = [[UIStackView alloc] initWithFrame:CGRectMake(330, 200, 50, 32)];
    UILabel *edit = [UILabel new];
    edit.text = @"편집";
    [stack addArrangedSubview:edit];
    [page addSubview:stack];
    [stack layoutIfNeeded];
    SGRDJQueueDrawNextSet(page, edit, YES, YES, NO, @"다음 DJ 세트");
    UIButton *button = (id)page.subviews.lastObject;
    check([button.accessibilityLabel isEqual:@"다음 DJ 세트"] && ![button isDescendantOfView:stack], @"DJ action is not on the queue page");
    CGPoint lowerEdge = CGPointMake(button.center.x, CGRectGetMaxY(button.frame)-1);
    check(button.bounds.size.height == 44 && [page hitTest:lowerEdge withEvent:nil] == button, @"DJ glass lost the 44pt tap target");
    [button sendActionsForControlEvents:UIControlEventTouchUpInside];
    check(djTaps == 1, @"DJ tap did not reach its owner");
    SGRDJQueueDrawNextSet(page, edit, YES, NO, NO, @"다음 DJ 세트");
    check([page hitTest:lowerEdge withEvent:nil] != button, @"unavailable DJ action swallowed the touch");
    [stack removeFromSuperview];
    [button removeFromSuperview];
}

static UIButton *row(UIView *root, NSString *title) {
    if ([root isKindOfClass:UIButton.class] && [((UIButton *)root).configuration.title isEqual:title]) return (id)root;
    for (UIView *child in root.subviews) {
        UIButton *found = row(child, title);
        if (found) return found;
    }
    return nil;
}

static void testAlert(UIWindow *window) {
    UIViewController *presenter = window.rootViewController;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"삭제" message:nil preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:nil];
    UIAlertAction *cancel = [UIAlertAction actionWithTitle:@"취소" style:UIAlertActionStyleCancel handler:^(UIAlertAction *a) {
        HARNESS_FAIL(@"Cancel ran for a destructive pick");
    }];
    __weak UIAlertController *original = alert;
    UIAlertAction *remove = [UIAlertAction actionWithTitle:@"삭제" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        check(a == original.actions.lastObject && [original.textFields.firstObject.text isEqual:@"확인"], @"original alert action or field changed");
        check(!presenter.presentedViewController, @"destructive handler fired before dismissal");
        printf("[harness] PASS legacy dropdown, peer policy and alert\n");
        exit(0);
    }];
    [alert addAction:cancel];
    [alert addAction:remove];
    [presenter presentViewController:alert animated:NO completion:^{
        check(presenter.presentedViewController == alert, @"system no longer recognizes the presented alert");
        UIView *screen = alert.textFields.firstObject;
        while (screen && ![screen isKindOfClass:SGRAlertScreen.class]) screen = screen.superview;
        check(screen.window != nil, @"glass card did not retain the original text field");
        alert.textFields.firstObject.text = @"확인";
        UIButton *choice = row(screen, @"삭제");
        check(choice.enabled, @"destructive button missing");
        remove.enabled = NO;
        check(!choice.enabled, @"disabled destructive action still tappable");
        remove.enabled = YES;
        [choice sendActionsForControlEvents:UIControlEventTouchUpInside];
    }];
}

static void testCancellation(UIWindow *window) {
    UIViewController *presenter = window.rootViewController;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"확인" message:nil preferredStyle:UIAlertControllerStyleAlert];
    __weak UIAlertController *original = alert;
    [alert addAction:[UIAlertAction actionWithTitle:@"취소" style:UIAlertActionStyleCancel handler:^(UIAlertAction *action) {
        check(original.actions.firstObject == action && !presenter.presentedViewController, @"cancel changed its action or fired before dismissal");
        testAlert(window);
    }]];
    [presenter presentViewController:alert animated:NO completion:^{
        UIButton *button = row(window, @"취소");
        check(button != nil, @"missing cancel action");
        [button sendActionsForControlEvents:UIControlEventTouchUpInside];
    }];
}

static void testLateAlertContent(UIWindow *window) {
    UIViewController *presenter = window.rootViewController;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"진행" message:nil preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:nil];
    [alert addAction:[UIAlertAction actionWithTitle:@"취소" style:UIAlertActionStyleCancel handler:nil]];
    [presenter presentViewController:alert animated:NO completion:^{
        UIButton *overlayAction = row(window, @"취소");
        check(overlayAction.window && alert.view.alpha == 0, @"plain alert did not start on glass");
        UIProgressView *progress = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
        [alert.view addSubview:progress];
        [alert.view setNeedsLayout];
        [alert.view layoutIfNeeded];
        check(progress.window && alert.view.alpha == 1 && !alert.view.accessibilityElementsHidden && !overlayAction.window &&
              [alert.textFields.firstObject isDescendantOfView:alert.view], @"late custom content did not restore the native alert and field");
        [alert dismissViewControllerAnimated:NO completion:^{ testCancellation(window); }];
    }];
}

static void testAlertFallback(UIWindow *window) {
    UIViewController *presenter = window.rootViewController;
    UIAlertController *custom = [UIAlertController alertControllerWithTitle:@"콘텐츠" message:nil preferredStyle:UIAlertControllerStyleAlert];
    UIViewController *child = [UIViewController new];
    [custom setValue:child forKey:@"contentViewController"];
    [custom addAction:[UIAlertAction actionWithTitle:@"취소" style:UIAlertActionStyleCancel handler:^(UIAlertAction *action) {
        HARNESS_FAIL(@"programmatic dismissal fired Cancel");
    }]];
    check(![SGRAlertScreen screenForAlert:custom], @"custom alert content was claimed");
    UIAlertController *popover = [UIAlertController alertControllerWithTitle:nil message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    popover.popoverPresentationController.sourceView = presenter.view;
    [popover addAction:custom.actions.firstObject];
    check(![SGRAlertScreen screenForAlert:popover], @"anchored action sheet was claimed");
    UIAlertController *progress = [UIAlertController alertControllerWithTitle:@"진행" message:nil preferredStyle:UIAlertControllerStyleAlert];
    UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    [progress.view addSubview:spinner];
    [spinner startAnimating];
    [progress addAction:custom.actions.firstObject];
    check(![SGRAlertScreen screenForAlert:progress] && spinner.superview == progress.view && progress.view.alpha == 1,
          @"custom progress alert claimed or hidden before presentation");
    [presenter presentViewController:custom animated:NO completion:^{
        check(presenter.presentedViewController == custom && child.view.window, @"UIKit fallback lost its original content");
        [custom dismissViewControllerAnimated:NO completion:^{ testLateAlertContent(window); }];
    }];
}

@interface CommandTrigger : UIButton
@property(nonatomic, strong) UICommand *received;
@end
@implementation CommandTrigger
- (void)chooseSource:(UICommand *)command { self.received = command; }
@end

static void testDeferredCommand(UIWindow *window, UIButton *anchor) {
    CommandTrigger *trigger = [[CommandTrigger alloc] initWithFrame:anchor.frame];
    [anchor.superview addSubview:trigger];
    UICommand *command = [UICommand commandWithTitle:@"소스" image:nil action:@selector(chooseSource:) propertyList:nil];
    UIDeferredMenuElement *pending = [UIDeferredMenuElement elementWithUncachedProvider:^(void (^reply)(NSArray *)) { reply(@[command]); }];
    check(SGRDropdownPresent(trigger, trigger, [UIMenu menuWithChildren:@[pending]], ^{
        check(trigger.received == command, @"deferred command did not reach its responder");
        testAlertFallback(window);
    }), @"deferred command menu did not open");
    HarnessWhen(@"deferred source command", ^BOOL { return row(window, @"소스") != nil; }, ^{
        [row(window, @"소스") sendActionsForControlEvents:UIControlEventTouchUpInside];
    });
}

@interface SGRQueueShade : UIView
@property(nonatomic, strong) CALayer *dimmer;
@end
static void testDetentFilm(UIView *host) {
    UIView *dim = [[UIView alloc] initWithFrame:host.bounds];
    dim.backgroundColor = UIColor.blackColor;
    [host addSubview:dim];
    SGRQueueShade *shade = [[SGRQueueShade alloc] initWithFrame:dim.bounds];
    [host addSubview:shade];
    shade.dimmer = dim.layer;
    dim.layer.speed = 0;
    CABasicAnimation *move = [CABasicAnimation animationWithKeyPath:@"opacity"];
    move.beginTime = 1;
    move.duration = 1;
    move.removedOnCompletion = NO;
    move.fillMode = kCAFillModeForwards;
    move.fromValue = @0;
    move.toValue = @0.5;
    move.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear];
    dim.layer.timeOffset = 1.5;
    [dim.layer addAnimation:move forKey:@"detent"];
    dim.layer.opacity = 0.3;
    [CATransaction flush];
    // At half progress Spotify contributes .25 black. A .60 film makes .25 + .75 * .60 = .70.
    HARNESS_AWAIT(shade.backgroundColor && fabs(CGColorGetAlpha(shade.backgroundColor.CGColor)-0.60) < 0.01);
    dim.layer.timeOffset = 1.8;
    [CATransaction flush];
    HARNESS_AWAIT(fabs(CGColorGetAlpha(shade.backgroundColor.CGColor)-0.50) < 0.01);
    dim.layer.timeOffset = 2.1;
    [CATransaction flush];
    HARNESS_AWAIT(!activeLinks.count && fabs(CGColorGetAlpha(shade.backgroundColor.CGColor)-0.4) < 0.01);
    check([dim.layer animationForKey:@"detent"] != nil, @"retained detent did not outlive its tracking link");
    dim.layer.timeOffset = 1.5;
    [dim.layer addAnimation:move forKey:@"detent"];
    dim.layer.opacity = 0.4;
    check(activeLinks.count > 0, @"detent did not start tracking");
    [NSNotificationCenter.defaultCenter postNotificationName:UIApplicationDidEnterBackgroundNotification object:nil];
    check(!activeLinks.count, @"background queue kept its display link");
    dim.layer.opacity = 0.3;
    [shade removeFromSuperview];
    check(!activeLinks.count, @"detached queue kept its display link");
    [dim removeFromSuperview];
}

@interface InkFixtureLeaf : UIView
@end
@implementation InkFixtureLeaf
@end

// Only framework ownership is doubled; foreground discovery, observation and rendering run unchanged.
static const char *fixtureImageName(Class cls) {
    return cls == InkFixtureLeaf.class ? "/System/Library/Frameworks/SwiftUI.framework/SwiftUI" : class_getImageName(cls);
}
#define class_getImageName fixtureImageName
#import "Redesigned/Kit/SGRSurface.m"
#undef class_getImageName

static void testRedrawnInk(UIView *host) {
    __weak UIView *releasedLeaf;
    __weak CALayer *releasedLayer;
    @autoreleasepool {
        CALayer *layer;
        @autoreleasepool {
            UIView *leaf = [[InkFixtureLeaf alloc] initWithFrame:CGRectMake(0, 0, 32, 16)];
            [host addSubview:leaf];
            [host.window layoutIfNeeded];
            releasedLeaf = leaf;
            releasedLayer = layer = leaf.layer;
            UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:leaf.bounds.size];
            UIImage *(^glyph)(UIColor *) = ^UIImage *(UIColor *color) {
                return [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
                    [color setFill];
                    UIRectFill(CGRectMake(4, 4, 16, 4));
                }];
            };
            layer.contents = (__bridge id)glyph(UIColor.blackColor).CGImage;
            SGRSurfaceForeground(leaf);
            check([[layer.filters.firstObject valueForKey:@"type"] isEqual:@"colorInvert"], @"initial dark ink was not lightened");
            layer.contents = (__bridge id)glyph(UIColor.whiteColor).CGImage;
            CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0, true);
            check(!layer.filters.count, @"display-only light redraw kept a stale inversion");
            layer.contents = (__bridge id)glyph(UIColor.blackColor).CGImage;
            CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0, true);
            check([[layer.filters.firstObject valueForKey:@"type"] isEqual:@"colorInvert"], @"display-only dark redraw was not lightened");
            [leaf removeFromSuperview];
            [CATransaction flush];
        }
        check(!releasedLeaf, @"drawn-ink watcher retained its leaf");
        layer.contents = nil;
        [CATransaction flush];
    }
    check(!releasedLayer, @"retired drawn-ink watcher kept its observed layer");
}

static void checkOpening(UIView *window, UIView *anchor, UIButton *item) {
    UIScrollView *panel = (id)item.superview;
    while (panel && ![panel isKindOfClass:UIScrollView.class]) panel = (id)panel.superview;
    check(panel != nil, @"no live menu surface");
    CGRect end = (CGRect){CGPointMake(panel.center.x-panel.bounds.size.width/2, panel.center.y-panel.bounds.size.height/2), panel.bounds.size};
    CGRect source = [anchor convertRect:anchor.bounds toView:panel.superview];
    [CATransaction flush];
    CFTimeInterval until = CACurrentMediaTime() + 1;
    CGRect live = CGRectZero;
    do {
        CALayer *presentation = panel.layer.presentationLayer;
        if (presentation && presentation.opacity > 0 && presentation.frame.size.width < end.size.width-1) {
            live = presentation.frame;
            break;
        }
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.005, true);
    } while (CACurrentMediaTime() < until);
    check(!CGRectIsEmpty(live), @"dropdown did not visibly animate");
    if (legacyExpected()) {
        CGFloat progress = (live.size.width-source.size.width)/(end.size.width-source.size.width);
        CGPoint expected = CGPointMake(CGRectGetMidX(source)+(CGRectGetMidX(end)-CGRectGetMidX(source))*progress,
                                       CGRectGetMidY(source)+(CGRectGetMidY(end)-CGRectGetMidY(source))*progress);
        check(fabs(CGRectGetMidX(live)-expected.x)<2 && fabs(CGRectGetMidY(live)-expected.y)<2, @"Legacy surface did not morph from the source");
    } else {
        CGFloat edgeX = CGRectGetMidX(source)>=CGRectGetMidX(end) ? CGRectGetMaxX(live)-CGRectGetMaxX(end) : CGRectGetMinX(live)-CGRectGetMinX(end);
        CGFloat edgeY = CGRectGetMidY(source)>=CGRectGetMidY(end) ? CGRectGetMaxY(live)-CGRectGetMaxY(end) : CGRectGetMinY(live)-CGRectGetMinY(end);
        check(fabs(edgeX)<2 && fabs(edgeY)<2, @"Chrome scaled about the center instead of the source-facing corner");
    }
}

static void testHostedReturn(UIWindow *window, UIButton *anchor) {
    __block NSInteger previews = 0;
    UIAction *back = [UIAction actionWithTitle:@"돌아가기" image:nil identifier:SGRDropdownDJBackAction
        handler:^(UIAction *item) { check(SGRDropdownReturnHostedRows(anchor), @"hosted back failed"); }];
    UIAction *voice = [UIAction actionWithTitle:@"음성" image:nil identifier:[SGRDropdownDJVoicePrefix stringByAppendingString:@"1"]
        handler:^(UIAction *item) { HARNESS_FAIL(@"preview selected a voice"); }];
    UIAction *preview = [UIAction actionWithTitle:@"미리 듣기" image:nil identifier:[SGRDropdownDJPreviewPrefix stringByAppendingString:@"1"]
        handler:^(UIAction *item) { previews++; }];
    NSString *changed = @"harness.voices";
    UIAction *open = [UIAction actionWithTitle:@"선택" image:nil identifier:SGRDropdownDJPickerAction handler:^(UIAction *item) {
        check(SGRDropdownHoldForRows(anchor), @"picker did not hold its source");
        check(SGRDropdownMorphToRows(anchor, ^{ return [UIMenu menuWithChildren:@[back, voice, preview]]; }, changed, nil), @"picker did not open");
    }];
    UIMenu *more = [UIMenu menuWithTitle:@"더 보기" children:@[open]];
    check(SGRDropdownPresent(anchor, anchor, [UIMenu menuWithChildren:@[more]], nil), @"hosted source did not open");
    [row(window, @"더 보기") sendActionsForControlEvents:UIControlEventTouchUpInside];
    [row(window, @"선택") sendActionsForControlEvents:UIControlEventTouchUpInside];
    UIButton *button = (id)SGFirstView(window, ^BOOL(UIView *v) { return [v isKindOfClass:UIButton.class] && [v.accessibilityLabel isEqual:@"미리 듣기"]; });
    [button sendActionsForControlEvents:UIControlEventTouchUpInside];
    check(previews == 1 && row(window, @"음성"), @"preview closed the picker");
    [row(window, @"돌아가기") sendActionsForControlEvents:UIControlEventTouchUpInside];
    [NSNotificationCenter.defaultCenter postNotificationName:changed object:nil];
    check(row(window, @"선택") && !row(window, @"돌아가기"), @"late picker refresh replaced the returned submenu");
    SGRDropdownDismissFrom(anchor);
}

void runLegacyCheck(UIWindow *window) {
    UIView *host = window.rootViewController.view;
    watchDisplayLinks();
    testRedrawnInk(host);
    testDetentFilm(host);
    testControls(host);
    testDJ(host);
    printf("[harness] material %s\n", SGUseLegacyGlass() ? "Legacy" : "Chrome");
    UIButton *anchor = [[UIButton alloc] initWithFrame:CGRectMake(200, 100, 44, 44)];
    anchor.accessibilityLabel = @"홈 필터";
    anchor.accessibilityIdentifier = SGRHomeFilterAnchorID;
    FixturePeer *opaque = [[FixturePeer alloc] initWithFrame:CGRectMake(150, 100, 44, 44)];
    FixturePeer *transparent = [[FixturePeer alloc] initWithFrame:CGRectMake(100, 100, 44, 44)];
    [host addSubview:opaque];
    [host addSubview:transparent];
    [host addSubview:anchor];
    if (legacyExpected()) testHostedReturn(window, anchor);
    SGRKeepOpaque(opaque);
    SGRSuppress(transparent);
    static char group;
    UIView *holder = SGRGlassGroupPill(host, @[anchor, opaque, transparent], &group, 44, 0).superview;
    check(CGRectEqualToRect(holder.frame, CGRectMake(100, 100, 144, 44)), @"Library capsule omitted the leading held-transparent peer");
    __block NSInteger picks = 0;
    UIAction *action = [UIAction actionWithTitle:@"음악" image:nil identifier:nil handler:^(UIAction *a) { picks++; }];
    __block void (^late)(NSArray *);
    UIDeferredMenuElement *pending = [UIDeferredMenuElement elementWithUncachedProvider:^(void (^completion)(NSArray *)) { late = completion; }];
    UIMenu *heading = [UIMenu menuWithTitle:@"타이밍" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[action]];
    UIMenu *menu = [UIMenu menuWithChildren:@[heading, pending]];
    void (^during)(void) = ^{
        opaque.alpha = 1;
        transparent.alpha = 1;
        check(opaque.alpha == 0 && transparent.alpha == 0 && holder.hidden, @"playback made a grouped peer visible");
        check(SGRGlassGroupPeerHasSlot(transparent) && SGRGlassGroupAlpha(opaque) == 1, @"hidden peers lost layout slots");
    };
    void (^after)(void) = ^{
        check(activeLinks.count == 0, @"dropdown return left a display link running");
        opaque.alpha = 0.2;
        transparent.alpha = 0.8;
        check(!holder.hidden && opaque.alpha == 1 && transparent.alpha == 0, @"prior held-alpha policies lost on return");
    };
    for (NSUInteger i = 0; i < 3; i++) {
        check(SGRDropdownPresent(anchor, anchor, menu, nil), @"Korean Home anchor didn't open");
        during();
        if (i == 0) {
            __block BOOL header = NO;
            SGForEachView(window, ^(UIView *view) {
                if ((view.accessibilityTraits & UIAccessibilityTraitHeader) && [view.accessibilityLabel isEqual:@"타이밍"]) header = YES;
            });
            check(header, @"localized inline section title missing");
            checkOpening(window, anchor, row(window, @"음악"));
        }
        if (i == 0) [anchor removeFromSuperview];
        else if (i == 1) [NSNotificationCenter.defaultCenter postNotificationName:UIApplicationDidEnterBackgroundNotification object:nil];
        else SGRDropdownInterrupt(window);
        after();
        late(@[[UIAction actionWithTitle:@"만료" image:nil identifier:nil handler:^(UIAction *sender) { HARNESS_FAIL(@"retired provider fired"); }]]);
        late = nil;
        if (i == 0) [host addSubview:anchor];
    }
    check(SGRDropdownPresent(anchor, anchor, menu, ^{
        after();
        check(!row(window, @"만료"), @"late deferred completion resurrected a dismissed menu");
        check(picks == 0, @"outside tap executed an action");
        check(SGRDropdownPresent(anchor, anchor, menu, ^{
            after();
            check(picks == 1, @"selection didn't dispatch the original action exactly once");
            testDeferredCommand(window, anchor);
        }), @"could not reopen menu");
        UIButton *pick = row(window, @"음악");
        check(pick.enabled && (pick.accessibilityTraits & UIAccessibilityTraitButton), @"rendered row not accessible");
        [pick sendActionsForControlEvents:UIControlEventTouchUpInside];
    }), @"outside-tap menu didn't open");
    during();
    UIView *outside = [window hitTest:CGPointMake(10, 60) withEvent:nil];
    check([outside isKindOfClass:UIControl.class] && outside.accessibilityViewIsModal, @"outside tap not owned by menu");
    [(UIControl *)outside sendActionsForControlEvents:UIControlEventTouchUpInside];
}
