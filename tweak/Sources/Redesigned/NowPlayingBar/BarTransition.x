// The now playing bar and the tab bar keep their glass while the player opens and closes.
//
// Spotify does not move the real bars with the player: it hides them and moves stand-ins, made once at
// the start. CompactOverlayTransition holds them in npbSnapshotView and tabBarSnapshotView.
// renderInContext: cannot draw glass (UIVisualEffectView, UIKit's tab bar platters), so every close
// showed the bar's artwork and title and the tab bar's glyphs floating on nothing, and the glass
// popped back in when the real bars returned. Checked in the simulator: a snapshot view keeps the glass,
// a rendered image loses all of it.
//
// A stand-in that is an image gets live glass behind it, copied pane by pane from the view it was
// taken of, with the image moved into a child on top, so it moves and fades with Spotify's own frame
// and alpha changes. Live glass at half alpha still renders (simulator). The tab bar's selection bubble
// is not copied.
#import "Core/SGCore.h"
#import "Shared/WireGuard/SGWGABI.h"
#import "Redesigned/Kit/SGRGlass.h"
#import "NowPlayingBar.h"
#import "Redesigned/Player/Player.h"

// The panes to copy: glass views and UIKit's tab bar platters, whose glass is not a UIVisualEffectView.
// The source itself may be hidden: Spotify renders the closed bar and hides it again before handing
// the image over.
static void collectPanes(UIView *view, NSMutableArray<UIView *> *panes) {
    for (UIView *sub in view.subviews) {
        if (sub.hidden || sub.alpha < 0.01) continue;
        if (SGIsGlassSurface(sub) || (!SGBelowiOS26() && SGClassEndsWith(sub.class, @"PlatterView"))) {
            [panes addObject:sub];
            continue;
        }
        collectPanes(sub, panes);
    }
}

UIView *SGRCopyBarGlass(UIView *pane) {
    if ([pane conformsToProtocol:@protocol(SGAdaptiveGlass)]) {
        UIView *copy = SGNewLegacyPane();
        if ([pane isKindOfClass:SGLegacyGlassView.class] && [copy isKindOfClass:SGLegacyGlassView.class]) {
            SGLegacyGlassView *original = (id)pane, *surface = (id)copy;
            surface.clear = original.clear;
            surface.blurRadius = original.blurRadius;
            surface.contentView.backgroundColor = original.contentView.backgroundColor;
            SGShapeGlass(copy,original.cornerRadius,original.capsule);
        } else SGShapeGlass(copy,pane.layer.cornerRadius,NO);
        copy.userInteractionEnabled = NO;
        return copy;
    }
    BOOL platter = ![pane isKindOfClass:UIVisualEffectView.class];
    UIVisualEffect *effect = platter ? SGRGlassEffect() : ((UIVisualEffectView *)pane).effect;
    UIVisualEffectView *glass = [[UIVisualEffectView alloc] initWithEffect:effect];
    glass.userInteractionEnabled = NO;
    // The effect does not carry the appearance the pane was drawn in, dark for both bars, and the stand-in
    // would give the copy the system's.
    glass.overrideUserInterfaceStyle = SGBelowiOS26() ? UIUserInterfaceStyleDark : pane.traitCollection.userInterfaceStyle;
    if (platter) {
        SGShapeGlass(glass, pane.bounds.size.height / 2, YES);
    } else if ([pane respondsToSelector:@selector(cornerConfiguration)] && [glass respondsToSelector:@selector(setCornerConfiguration:)]) {
        [glass setCornerConfiguration:[(id)pane cornerConfiguration]];
    }
    glass.layer.cornerRadius = pane.layer.cornerRadius;
    glass.layer.cornerCurve = pane.layer.cornerCurve;
    glass.clipsToBounds = pane.clipsToBounds;
    return glass;
}

static char kAnimatorAttachments;
@implementation SGRMorphAttachment {
    id _background;
}
- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.userInteractionEnabled = NO;
    self.accessibilityElementsHidden = YES;
    __weak typeof(self) weak = self;
    _background = [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidEnterBackgroundNotification
        object:nil queue:nil usingBlock:^(NSNotification *note) { [weak retire]; }];
    return self;
}
- (void)retire {
    dispatch_block_t retired = self.retired;
    self.retired = nil;
    if (retired) retired();
}
- (void)retireOnStop:(UIViewPropertyAnimator *)animator {
    if (!animator) return;
    NSHashTable *attachments = objc_getAssociatedObject(animator,&kAnimatorAttachments);
    if (!attachments) {
        attachments = [NSHashTable weakObjectsHashTable];
        objc_setAssociatedObject(animator,&kAnimatorAttachments,attachments,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [attachments addObject:self];
}
- (void)willMoveToWindow:(UIWindow *)window {
    if (!window) [self retire];
    [super willMoveToWindow:window];
}
- (void)dealloc { [NSNotificationCenter.defaultCenter removeObserver:_background]; }
@end

@interface SGRStandInFollower : SGRMorphAttachment
@property(nonatomic,strong) UIView *holder;
@property(nonatomic,strong) CADisplayLink *link;
@property(nonatomic,weak) UIViewPropertyAnimator *animator;
@property(nonatomic,weak) UIView *hiddenSource;
@end
@interface SGRStandInTick : NSObject
@property(nonatomic,weak) SGRStandInFollower *follower;
@end
@implementation SGRStandInTick
- (void)tick:(CADisplayLink *)link {
    SGRStandInFollower *f = self.follower;
    CALayer *source = f.superview.layer.presentationLayer ?: f.superview.layer;
    if (!f || !f.window || f.animator.state != UIViewAnimatingStateActive) {
        [link invalidate];
        [f retire];
        return;
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    CALayer *layer = f.holder.layer;
    layer.bounds = source.bounds;
    layer.anchorPoint = source.anchorPoint;
    layer.position = source.position;
    layer.transform = source.transform;
    layer.opacity = source.opacity;
    layer.hidden = source.hidden;
    [CATransaction commit];
}
@end
@implementation SGRStandInFollower
static char kHideCount, kBeforeHiding;
- (void)setHiddenSource:(UIView *)view {
    _hiddenSource = view;
    NSUInteger count = [objc_getAssociatedObject(view,&kHideCount) unsignedIntegerValue];
    if (!count) {
        objc_setAssociatedObject(view,&kBeforeHiding,@(view.alpha),OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        view.alpha = .02;
    }
    objc_setAssociatedObject(view,&kHideCount,@(count+1),OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
- (void)retire {
    [self.link invalidate];
    self.link = nil;
    [self.holder removeFromSuperview];
    self.holder = nil;
    UIView *view = _hiddenSource;
    if (view) {
        _hiddenSource = nil;
        NSUInteger count = [objc_getAssociatedObject(view,&kHideCount) unsignedIntegerValue];
        if (count == 1) {
            if (fabs(view.alpha - .02) < .001) view.alpha = [objc_getAssociatedObject(view,&kBeforeHiding) doubleValue];
            objc_setAssociatedObject(view,&kBeforeHiding,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        objc_setAssociatedObject(view,&kHideCount,count > 1 ? @(count-1) : nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [super retire];
}
- (void)dealloc { [_link invalidate]; }
@end

static char kBacked, kDropped;

void SGRRetireBarStandIn(UIView *snapshot) {
    [(SGRStandInFollower *)objc_getAssociatedObject(snapshot,&kBacked) retire];
}

void SGRDropTabStandIn(UIView *snapshot) {
    snapshot.alpha = 0;
    if (!SGBelowiOS26() || !snapshot) return;
    snapshot.hidden = YES;
    objc_setAssociatedObject(snapshot,&kDropped,@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    SGRRetireBarStandIn(snapshot);
}

static void backWithGlass(UIView *snapshot, UIView *source, NSString *what, UIViewPropertyAnimator *animator, BOOL tab) {
    if (!snapshot || !source || objc_getAssociatedObject(snapshot,&kDropped) || objc_getAssociatedObject(snapshot,&kBacked)) return;
    BOOL drawnImage = [snapshot isKindOfClass:UIImageView.class];
    if (!drawnImage && (!SGBelowiOS26() || !snapshot.window || !animator)) return;
    UIImageView *image = (UIImageView *)snapshot;
    if (drawnImage && (!image.image || image.subviews.count)) return;
    NSMutableArray<UIView *> *panes = [NSMutableArray array];
    collectPanes(source, panes);
    if (!panes.count) return;

    UIView *holder = drawnImage ? image : [[UIView alloc] initWithFrame:snapshot.bounds];
    SGRStandInFollower *follower = nil;
    if (!drawnImage || (tab && animator && snapshot.window)) {
        follower = [SGRStandInFollower new];
        [snapshot addSubview:follower];
        objc_setAssociatedObject(snapshot,&kBacked,follower,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (tab) follower.hiddenSource = source;
        follower.animator = animator;
        [follower retireOnStop:animator];
        __weak typeof(follower) weak = follower;
        [animator addCompletion:^(UIViewAnimatingPosition position) { [weak retire]; }];
    }
    if (!drawnImage) {
        holder.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
        holder.userInteractionEnabled = NO;
        [snapshot.superview insertSubview:holder belowSubview:snapshot];
        follower.holder = holder;
        SGRStandInTick *tick = [SGRStandInTick new];
        tick.follower = follower;
        follower.link = [CADisplayLink displayLinkWithTarget:tick selector:@selector(tick:)];
        follower.link.preferredFrameRateRange = CAFrameRateRangeMake(80,120,120);
        [follower.link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
        [tick tick:follower.link];
    }
    CGSize from = source.bounds.size, to = snapshot.bounds.size;
    CGFloat sx = from.width > 0 ? to.width / from.width : 1, sy = from.height > 0 ? to.height / from.height : 1;
    for (UIView *pane in panes) {
        CGRect frame = [pane.superview convertRect:pane.frame toView:source];
        UIView *glass = SGRCopyBarGlass(pane);
        glass.frame = CGRectMake(frame.origin.x * sx, frame.origin.y * sy, frame.size.width * sx, frame.size.height * sy);
        glass.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin | UIViewAutoresizingFlexibleWidth
            | UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin | UIViewAutoresizingFlexibleHeight;
        [holder addSubview:glass];
    }
    if (!drawnImage) return;
    UIImageView *content = [[UIImageView alloc] initWithImage:image.image];
    content.frame = image.bounds;
    content.contentMode = image.contentMode;
    content.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    image.image = nil;
    [image addSubview:content];

    static NSUInteger logged;
    if (logged++ < 4) SGLog(@"player transition: %@ stand-in got %lu glass panes", what, (unsigned long)panes.count);
}

@interface SGStoredField : NSObject
+ (id)field:(NSString *)name on:(id)object ofClass:(Class)cls;
@end

static UIView *ivarNamed(id object, const char *name) {
    return [SGStoredField field:@(name) on:object ofClass:UIView.class];
}

void SGRSyncCompactStandIns(id transition, BOOL morph, BOOL inlineGlass) {
    UIViewPropertyAnimator *animator = SGBelowiOS26() ? [SGStoredField field:@"animator" on:transition ofClass:UIViewPropertyAnimator.class] : nil;
    UIView *mini = ivarNamed(transition,"npbSnapshotView"), *tab = ivarNamed(transition,"tabBarSnapshotView");
    if (animator) {
        static char key;
        NSHashTable *previous = objc_getAssociatedObject(transition,&key);
        if (!previous) {
            previous = [NSHashTable weakObjectsHashTable];
            objc_setAssociatedObject(transition,&key,previous,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        for (UIView *old in previous) if (old != mini && old != tab) SGRRetireBarStandIn(old);
        [previous removeAllObjects];
        if (mini) [previous addObject:mini];
        if (tab) [previous addObject:tab];
    }
    if (inlineGlass) SGRRetireBarStandIn(mini);
    else backWithGlass(mini,ivarNamed(transition,"npbView"),@"bar",animator,NO);
    if (morph) SGRDropTabStandIn(tab);
    else backWithGlass(tab,ivarNamed(transition,"tabBarView"),@"tab bar",animator,YES);
}

%group SGRCompactBarSnapshots
%hook _TtC19MainUI_TabBarUIImpl24CompactOverlayTransition
- (void)animateTransition:(id)context {
    %orig;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ SGLog(@"player transition: CompactOverlayTransition animates, snapshots %@ / %@",
                                  [ivarNamed(self, "npbSnapshotView") class], [ivarNamed(self, "tabBarSnapshotView") class]); });
    SGRSyncCompactStandIns(self,NO,NO);
}
%end
%end

%group SGRInteractiveBarSnapshots
%hook _TtC19MainUI_TabBarUIImpl24CompactOverlayTransition
- (void)startInteractiveTransition:(id)context {
    %orig;
    SGRSyncCompactStandIns(self,NO,NO);
}
%end
%end

%group SGRLegacyAnimatorStop
%hook UIViewPropertyAnimator
- (void)stopAnimation:(BOOL)withoutFinishing {
    %orig;
    for (SGRMorphAttachment *attachment in [objc_getAssociatedObject(self,&kAnimatorAttachments) allObjects])
        [attachment retire];
}
%end
%end

%ctor {
    if (!SGRedesignedUI()) return;
    Class compact = NSClassFromString(@"_TtC19MainUI_TabBarUIImpl24CompactOverlayTransition");
    if (SGBelowiOS26()) {
        %init(SGRLegacyAnimatorStop);
        // The supported compact morph synchronizes both snapshots after it decides who owns the glass.
        if (SGRCompactMorphSupported(compact)) return;
    }
    if (SGWGMethodMatches(class_getInstanceMethod(compact, @selector(animateTransition:)), "v", @[@"@"])) {
        %init(SGRCompactBarSnapshots);
    }
    if (SGBelowiOS26() && SGWGMethodMatches(class_getInstanceMethod(compact,@selector(startInteractiveTransition:)), "v", @[@"@"])) {
        %init(SGRInteractiveBarSnapshots);
    }
    SGRequireClasses(@[
        @"_TtC19MainUI_TabBarUIImpl24CompactOverlayTransition",
    ]);
}
