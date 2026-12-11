#import "SGRDropdownController.h"
#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRGlass.h"
#import "Redesigned/Kit/SGRRestyle.h"
#import "Redesigned/Kit/SGRSurface.h"

static char kProvider, kShowing;
static const CGFloat kPanelWidth = 250, kPanelRadius = 30, kPanelMaximumHeight = 520;

void SGRDropdownCapture(UIDeferredMenuElement *element, SGRMenuProvider provider, BOOL cache) {
    if (cache && provider) {
        __block NSArray *saved;
        SGRMenuProvider load = provider;
        provider = ^(void (^reply)(NSArray *)) {
            if (saved) { reply(saved); return; }
            load(^(NSArray *items) {
                dispatch_async(dispatch_get_main_queue(), ^{ saved = [items copy]; reply(saved); });
            });
        };
    }
    objc_setAssociatedObject(element, &kProvider, provider, OBJC_ASSOCIATION_COPY_NONATOMIC);
}

BOOL SGRDropdownSupports(UIMenu *menu) {
    if (!menu.children.count) return NO;
    for (UIMenuElement *element in menu.children) {
        if ([element isKindOfClass:UIMenu.class]) {
            if (((UIMenu *)element).children.count && !SGRDropdownSupports((UIMenu *)element)) return NO;
        } else if (![element isKindOfClass:UIAction.class] && ![element isKindOfClass:UICommand.class] && !objc_getAssociatedObject(element, &kProvider)) return NO;
    }
    return YES;
}

@class SGRDropdown;
@interface SGRDropdownAttachment : UIView
@property(nonatomic, weak) SGRDropdown *overlay;
@end

@interface SGRDropdown : UIControl
@property(nonatomic, weak) UIControl *source;
@property(nonatomic, weak) UIView *trigger;
@property(nonatomic, weak) UIWindow *host;
@property(nonatomic, strong) UIScrollView *panel;
@property(nonatomic, strong) UIStackView *rows;
@property(nonatomic, strong) NSMutableArray<UIMenu *> *pages;
@property(nonatomic, strong) NSMutableArray<NSValue *> *origins;
@property(nonatomic, strong) SGRDropdownAttachment *attachment;
@property(nonatomic, strong) UIViewPropertyAnimator *motion;
@property(nonatomic, strong) id background;
@property(nonatomic, strong) id rowObserver;
@property(nonatomic, copy) UIMenu *(^liveRows)(void);
@property(nonatomic) CGPoint sourceOffset;
@property(nonatomic, strong) UIStackView *sourceRows;
@property(nonatomic) BOOL waiting;
@property(nonatomic, copy) dispatch_block_t ended;
@property(nonatomic) BOOL closing;
- (void)finish:(UIMenuElement *)item;
- (void)drawMenu;
- (void)clearLiveRows;
@end

@implementation SGRDropdownAttachment
- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.window != self.overlay.host) [self.overlay finish:nil];
}
@end

void SGRDropdownReturnFocus(UIView *trigger) {
    if (!trigger.window || !trigger.isAccessibilityElement) return;
    for (UIView *view = trigger; view; view = view.superview)
        if (view.accessibilityElementsHidden || view.hidden || view.alpha <= 0.01) return;
    UIAccessibilityPostNotification(UIAccessibilityScreenChangedNotification, trigger);
}

@implementation SGRDropdown
- (void)freezeMotion {
    [self.motion stopAnimation:YES];
    self.motion = nil;
    self.panel.transform = CGAffineTransformIdentity;
}
- (void)dealloc {
    if (_background) [NSNotificationCenter.defaultCenter removeObserver:_background];
    if (_rowObserver) [NSNotificationCenter.defaultCenter removeObserver:_rowObserver];
}
- (void)clearLiveRows {
    if (self.rowObserver) [NSNotificationCenter.defaultCenter removeObserver:self.rowObserver];
    self.rowObserver = nil;
    self.liveRows = nil;
    self.sourceRows = nil;
    self.waiting = NO;
}
- (void)finish:(UIMenuElement *)item {
    UIWindow *host = self.host;
    if (!host || objc_getAssociatedObject(host, &kShowing) != self) return;
    self.host = nil;
    objc_setAssociatedObject(host, &kShowing, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    self.closing = YES;
    [self clearLiveRows];
    [self freezeMotion];
    [NSNotificationCenter.defaultCenter removeObserver:self.background];
    self.background = nil;
    self.attachment.overlay = nil;
    [self.attachment removeFromSuperview];
    UIControl *anchor = self.source;
    SGRGlassGroupMenuClosed(anchor);
    [self removeFromSuperview];
    if (self.trigger.window == host) SGRDropdownReturnFocus(self.trigger);
    if ([item isKindOfClass:UIAction.class]) [anchor sendAction:(UIAction *)item];
    if ([item isKindOfClass:UICommand.class]) {
        UICommand *command = (UICommand *)item;
        id target = [anchor targetForAction:command.action withSender:command];
        [UIApplication.sharedApplication sendAction:command.action to:target from:command forEvent:nil];
    }
    if (self.ended) self.ended();
}
- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.host && self.window != self.host) [self finish:nil];
}
- (CGAffineTransform)transformFrom:(CGRect)box {
    CGSize size = self.panel.bounds.size;
    if (UIAccessibilityIsReduceMotionEnabled() || size.width <= 0 || size.height <= 0) return CGAffineTransformIdentity;
    CGPoint center = self.panel.center;
    if (SGUseLegacyGlass()) {
        return CGAffineTransformMake(box.size.width / size.width, 0, 0, box.size.height / size.height,
                                     CGRectGetMidX(box) - center.x, CGRectGetMidY(box) - center.y);
    }
    CGFloat scale = 0.6;
    return CGAffineTransformMake(scale, 0, 0, scale,
        (1-scale)*size.width*(CGRectGetMidX(box) >= center.x ? 0.5 : -0.5),
        (1-scale)*size.height*(CGRectGetMidY(box) >= center.y ? 0.5 : -0.5));
}
- (void)animateOpen:(BOOL)open from:(CGRect)rect finished:(dispatch_block_t)finished {
    [self freezeMotion];
    CGAffineTransform source = [self transformFrom:rect];
    self.panel.transform = open ? source : CGAffineTransformIdentity;
    self.panel.alpha = open ? 0 : 1;
    __weak SGRDropdown *weak = self;
    self.motion = [[UIViewPropertyAnimator alloc] initWithDuration:0.22 curve:UIViewAnimationCurveEaseOut animations:^{
        weak.panel.alpha = open ? 1 : 0;
        weak.panel.transform = open ? CGAffineTransformIdentity : source;
    }];
    [self.motion addCompletion:^(UIViewAnimatingPosition position) {
        weak.motion = nil;
        if (position == UIViewAnimatingPositionEnd && finished) finished();
    }];
    [self.motion startAnimation];
}
- (void)morphRowsFrom:(CGRect)from {
    [self setNeedsLayout];
    [self layoutIfNeeded];
    self.panel.transform = [self transformFrom:from];
    self.panel.alpha = 1;
    self.rows.alpha = 0;
    __weak SGRDropdown *weak = self;
    self.motion = [[UIViewPropertyAnimator alloc] initWithDuration:0.26 curve:UIViewAnimationCurveEaseInOut animations:^{
        weak.panel.transform = CGAffineTransformIdentity;
        weak.rows.alpha = 1;
    }];
    [self.motion startAnimation];
}
- (void)close:(UIMenuElement *)action {
    if (self.closing) return;
    self.closing = YES;
    __weak SGRDropdown *weak = self;
    [self animateOpen:NO from:[self.source convertRect:self.source.bounds toView:self] finished:^{ [weak finish:action]; }];
}
- (void)outside { [self close:nil]; }
- (BOOL)accessibilityPerformEscape {
    if (self.liveRows || self.waiting) [self outside];
    else if (self.pages.count > 1) [self back];
    else [self outside];
    return YES;
}
- (void)back {
    if (self.pages.count < 2 || self.closing) return;
    CGRect target = self.origins.lastObject.CGRectValue;
    [self.pages removeLastObject];
    [self.origins removeLastObject];
    [self drawMenu];
    [self layoutIfNeeded];
    [self animateOpen:YES from:target finished:nil];
}
- (void)layoutSubviews {
    [super layoutSubviews];
    if (!self.source.window || self.closing) return;
    CGRect room = CGRectInset(UIEdgeInsetsInsetRect(self.bounds, self.safeAreaInsets), 8, 8);
    CGRect box = [self.source convertRect:self.source.bounds toView:self];
    BOOL filter = self.pages.count == 1 && [self.source.accessibilityIdentifier isEqual:SGRHomeFilterAnchorID];
    CGFloat width = MIN(kPanelWidth, CGRectGetWidth(room));
    CGFloat height = [self.rows systemLayoutSizeFittingSize:CGSizeMake(width-16, 0)
        withHorizontalFittingPriority:UILayoutPriorityRequired verticalFittingPriority:UILayoutPriorityFittingSizeLevel].height;
    CGFloat below = CGRectGetMaxY(room) - CGRectGetMaxY(box) - 4, above = CGRectGetMinY(box) - CGRectGetMinY(room) - 4;
    BOOL down = below >= height + 16 || below >= above;
    CGFloat shown = MAX(0, MIN(kPanelMaximumHeight, MIN(height + 16, filter ? CGRectGetHeight(room) : down ? below : above)));
    CGFloat x = MAX(CGRectGetMinX(room), MIN(CGRectGetMaxX(room)-width, CGRectGetMidX(box) < CGRectGetMidX(room) ? CGRectGetMinX(box) : CGRectGetMaxX(box)-width));
    CGFloat y = down ? CGRectGetMaxY(box)+4 : CGRectGetMinY(box)-4-shown;
    if (filter) y = MAX(self.safeAreaInsets.top, MIN(CGRectGetMinY(box), CGRectGetMaxY(room)-shown));
    self.panel.bounds = (CGRect){self.panel.bounds.origin, {width, shown}};
    self.panel.center = CGPointMake(x+width/2, y+shown/2);
    self.rows.frame = CGRectMake(8, 8, width-16, height);
    self.panel.contentSize = CGSizeMake(width, height+16);
    SGRSurfaceIn(self.panel, kPanelRadius);
}
- (UIButton *)row:(NSString *)title image:(UIImage *)image subtitle:(NSString *)subtitle stack:(UIStackView *)stack tap:(dispatch_block_t)tap {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    UIButtonConfiguration *style = UIButtonConfiguration.plainButtonConfiguration;
    style.title = title;
    style.subtitle = subtitle;
    style.image = image;
    style.imagePadding = 12;
    style.baseForegroundColor = UIColor.whiteColor;
    button.configuration = style;
    button.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
    [button.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
    [button addAction:[UIAction actionWithHandler:^(__unused UIAction *sender){ tap(); }] forControlEvents:UIControlEventTouchUpInside];
    [stack addArrangedSubview:button];
    return button;
}
- (void)addItems:(NSArray *)items to:(UIStackView *)stack {
    __weak SGRDropdown *weak = self;
    UIStackView *voiceRow = nil;
    NSString *voice = nil;
    for (UIMenuElement *item in items) {
        if ([item isKindOfClass:UIMenu.class]) {
            UIMenu *menu = (UIMenu *)item;
            if (menu.options & UIMenuOptionsDisplayInline) {
                if (menu.title.length) {
                    UILabel *title = [UILabel new];
                    title.text = menu.title;
                    title.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
                    title.adjustsFontForContentSizeCategory = YES;
                    title.numberOfLines = 0;
                    title.textColor = UIColor.secondaryLabelColor;
                    title.accessibilityTraits |= UIAccessibilityTraitHeader;
                    [stack addArrangedSubview:title];
                }
                if (menu.preferredElementSize == UIMenuElementSizeMedium) {
                    UIStackView *quick = [UIStackView new];
                    quick.axis = UILayoutConstraintAxisHorizontal;
                    quick.distribution = UIStackViewDistributionFillEqually;
                    [stack addArrangedSubview:quick];
                    [self addItems:menu.children to:quick];
                } else [self addItems:menu.children to:stack];
            } else {
                __block __weak UIButton *source;
                source = [self row:menu.title image:menu.image subtitle:menu.subtitle stack:stack tap:^{
                    CGRect rect = [source convertRect:source.bounds toView:weak];
                    [weak.origins addObject:[NSValue valueWithCGRect:rect]];
                    [weak.pages addObject:menu];
                    [weak drawMenu];
                    [weak layoutIfNeeded];
                    [weak animateOpen:YES from:rect finished:nil];
                }];
            }
        } else if ([item isKindOfClass:UIAction.class] || [item isKindOfClass:UICommand.class]) {
            UIAction *action = [item isKindOfClass:UIAction.class] ? (UIAction *)item : nil;
            UICommand *command = action ? nil : (UICommand *)item;
            UIMenuElementAttributes attributes = action ? action.attributes : command.attributes;
            if (attributes & UIMenuElementAttributesHidden) continue;
            NSString *key = action.identifier;
            BOOL preview = [key hasPrefix:SGRDropdownDJPreviewPrefix];
            BOOL paired = preview && voiceRow && [[key substringFromIndex:SGRDropdownDJPreviewPrefix.length] isEqual:voice];
            voice = [key hasPrefix:SGRDropdownDJVoicePrefix] ? [key substringFromIndex:SGRDropdownDJVoicePrefix.length] : nil;
            UIStackView *destination = paired ? voiceRow : stack;
            voiceRow = nil;
            if (voice && SGUseLegacyGlass()) {
                destination = voiceRow = [UIStackView new];
                [stack addArrangedSubview:voiceRow];
            }
            UIButton *button = [self row:item.title image:item.image subtitle:item.subtitle stack:destination tap:^{
                if (weak.waiting || weak.closing) return;
                if (SGUseLegacyGlass() && (preview || [key isEqual:@"Vitrine.Dropdown.DJPreview"] ||
                    (weak.liveRows && [key isEqual:SGRDropdownDJBackAction]))) {
                    [weak.source sendAction:action];
                } else if (SGUseLegacyGlass() && ([key isEqual:SGRDropdownDJPickerAction] ||
                    (weak.pages.count == 1 && [key isEqual:SGRDropdownSortAction]))) {
                    [weak.source sendAction:action];
                    if (!weak.waiting && !weak.liveRows) [weak close:nil];
                } else [weak close:item];
            }];
            if (paired) {
                [destination insertArrangedSubview:button atIndex:0];
                [button.widthAnchor constraintEqualToConstant:44].active = YES;
                UIButtonConfiguration *style = button.configuration;
                style.title = nil;
                button.configuration = style;
                button.accessibilityLabel = item.title;
            }
            if (stack.axis == UILayoutConstraintAxisHorizontal) {
                UIButtonConfiguration *config = button.configuration;
                config.imagePlacement = NSDirectionalRectEdgeTop;
                config.titleAlignment = UIButtonConfigurationTitleAlignmentCenter;
                config.imagePadding = 4;
                button.configuration = config;
                button.contentHorizontalAlignment = UIControlContentHorizontalAlignmentCenter;
            }
            button.enabled = !(attributes & UIMenuElementAttributesDisabled);
            if (attributes & UIMenuElementAttributesDestructive) {
                UIButtonConfiguration *style = button.configuration;
                style.baseForegroundColor = UIColor.systemRedColor;
                button.configuration = style;
            }
            if ((action ? action.state : command.state) == UIMenuElementStateOn) {
                button.accessibilityTraits |= UIAccessibilityTraitSelected;
                UIButtonConfiguration *style = button.configuration;
                style.title = [@"✓  " stringByAppendingString:item.title ?: @""];
                button.configuration = style;
                button.accessibilityLabel = item.title;
            }
        } else {
            SGRMenuProvider provider = objc_getAssociatedObject(item, &kProvider);
            if (!provider) continue;
            UIStackView *pending = [UIStackView new];
            pending.axis = UILayoutConstraintAxisVertical;
            [stack addArrangedSubview:pending];
            UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
            [pending addArrangedSubview:spinner];
            [spinner startAnimating];
            __weak UIStackView *slot = pending;
            provider(^(NSArray *result) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    SGRDropdown *overlay = weak;
                    UIStackView *live = slot;
                    if (!overlay.window || overlay.closing || ![live isDescendantOfView:overlay.rows]) return;
                    [live.arrangedSubviews.firstObject removeFromSuperview];
                    [overlay addItems:result to:live];
                    [overlay setNeedsLayout];
                });
            });
        }
    }
}
- (void)drawMenu {
    [self.rows removeFromSuperview];
    self.rows = [UIStackView new];
    self.rows.axis = UILayoutConstraintAxisVertical;
    [self.panel addSubview:self.rows];
    __weak SGRDropdown *weak = self;
    if (self.pages.count > 1 && !self.liveRows) [self row:SGL(@"menu.dropdown.back", @"Back") image:[UIImage systemImageNamed:@"chevron.backward"] subtitle:nil stack:self.rows tap:^{
        [weak back];
    }];
    [self addItems:self.pages.lastObject.children to:self.rows];
    [self setNeedsLayout];
    UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, self.rows.arrangedSubviews.firstObject);
}
@end

void SGRDropdownInterrupt(UIWindow *window) {
    [(SGRDropdown *)objc_getAssociatedObject(window, &kShowing) finish:nil];
}

static UIMenu *childPage(UIMenu *parent, NSString *identifier) {
    for (UIMenuElement *item in parent.children) {
        if (![item isKindOfClass:UIMenu.class]) continue;
        UIMenu *menu = (UIMenu *)item;
        if (!(menu.options & UIMenuOptionsDisplayInline)) {
            if ([menu.identifier isEqual:identifier]) return menu;
        } else {
            UIMenu *match = childPage(menu, identifier);
            if (match) return match;
        }
    }
    return nil;
}

UIControl *SGRDropdownSource(UIWindow *window) {
    return ((SGRDropdown *)objc_getAssociatedObject(window, &kShowing)).source;
}

BOOL SGRDropdownPresent(UIControl *anchor, UIView *trigger, UIMenu *menu, dispatch_block_t ended) {
    UIWindow *window = anchor.window;
    if (!SGRedesignedUI() || !SGBelowiOS26() || !window.windowScene || !SGRDropdownSupports(menu)) return NO;
    SGRDropdownInterrupt(window);
    SGRDropdown *overlay = [[SGRDropdown alloc] initWithFrame:window.bounds];
    overlay.host = window;
    overlay.source = anchor;
    overlay.trigger = trigger;
    overlay.ended = ended;
    overlay.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    overlay.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    overlay.accessibilityViewIsModal = YES;
    overlay.isAccessibilityElement = NO;
    overlay.pages = [NSMutableArray arrayWithObject:menu];
    overlay.origins = [NSMutableArray array];
    overlay.panel = [UIScrollView new];
    [overlay addSubview:overlay.panel];
    [overlay addTarget:overlay action:@selector(outside) forControlEvents:UIControlEventTouchUpInside];
    objc_setAssociatedObject(window, &kShowing, overlay, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [window addSubview:overlay];
    overlay.attachment = [SGRDropdownAttachment new];
    overlay.attachment.userInteractionEnabled = NO;
    overlay.attachment.overlay = overlay;
    [anchor addSubview:overlay.attachment];
    __weak SGRDropdown *weak = overlay;
    overlay.background = [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        if (NSThread.isMainThread) [weak finish:nil]; else dispatch_async(dispatch_get_main_queue(), ^{ [weak finish:nil]; });
    }];
    SGRGlassGroupDropdownOpened(anchor, SGRHideDropdownPeer);
    [overlay drawMenu];
    [overlay layoutIfNeeded];
    [overlay animateOpen:YES from:[anchor convertRect:anchor.bounds toView:overlay] finished:nil];
    return YES;
}

void SGRDropdownUpdate(UIControl *anchor, UIMenu *menu) {
    SGRDropdown *showing = objc_getAssociatedObject(anchor.window, &kShowing);
    if (!showing || showing.source != anchor || showing.closing || showing.liveRows || showing.waiting) return;
    NSArray<UIMenu *> *prior = showing.pages.copy;
    showing.pages = [NSMutableArray arrayWithObject:menu];
    for (NSUInteger i = 1; i < prior.count; i++) {
        UIMenu *next = childPage(showing.pages.lastObject, prior[i].identifier);
        if (!next) break;
        [showing.pages addObject:next];
    }
    while (showing.origins.count >= showing.pages.count) [showing.origins removeLastObject];
    [showing drawMenu];
}

static SGRDropdown *dropdownFor(UIView *anchor) {
    SGRDropdown *overlay = objc_getAssociatedObject(anchor.window, &kShowing);
    return overlay && overlay.source == anchor && !overlay.closing ? overlay : nil;
}

void SGRDropdownDismissFrom(UIView *anchor) { [dropdownFor(anchor) finish:nil]; }

BOOL SGRDropdownHoldForRows(UIView *anchor) {
    SGRDropdown *overlay = dropdownFor(anchor);
    if (!overlay || !SGUseLegacyGlass() || overlay.liveRows || overlay.waiting) return NO;
    overlay.waiting = YES;
    overlay.rows.userInteractionEnabled = NO;
    return YES;
}

BOOL SGRDropdownMorphToRows(UIView *anchor, UIMenu *(^builder)(void), NSNotificationName name, id object) {
    SGRDropdown *overlay = dropdownFor(anchor);
    if (!overlay.waiting || !builder) return NO;
    UIMenu *menu = builder();
    if (!SGRDropdownSupports(menu)) return NO;
    [overlay freezeMotion];
    CGRect from = overlay.panel.frame;
    overlay.sourceOffset = overlay.panel.contentOffset;
    overlay.sourceRows = overlay.rows;
    overlay.liveRows = builder;
    overlay.waiting = NO;
    [overlay.pages addObject:menu];
    if (name) {
        __weak SGRDropdown *weak = overlay;
        overlay.rowObserver = [NSNotificationCenter.defaultCenter addObserverForName:name object:object queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
            SGRDropdown *live = weak;
            if (!live.liveRows || live.closing) return;
            UIMenu *next = live.liveRows();
            if (!SGRDropdownSupports(next)) return;
            live.pages[live.pages.count-1] = next;
            [live drawMenu];
        }];
    }
    [overlay drawMenu];
    overlay.panel.contentOffset = CGPointZero;
    [overlay morphRowsFrom:from];
    return YES;
}

BOOL SGRDropdownReturnHostedRows(UIView *anchor) {
    SGRDropdown *overlay = dropdownFor(anchor);
    if (!overlay.liveRows) return NO;
    [overlay freezeMotion];
    CGRect from = overlay.panel.frame;
    UIStackView *source = overlay.sourceRows;
    [overlay clearLiveRows];
    [overlay.pages removeLastObject];
    [overlay.rows removeFromSuperview];
    overlay.rows = source;
    overlay.rows.userInteractionEnabled = YES;
    [overlay.panel addSubview:source];
    [overlay morphRowsFrom:from];
    overlay.panel.contentOffset = overlay.sourceOffset;
    UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, source.arrangedSubviews.firstObject);
    return YES;
}
