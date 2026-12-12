@interface SGRPlayerMotionView : UIView <SGPlayerStateObserver>
@property (nonatomic, readonly) BOOL inkMoving;
@property (nonatomic) CGFloat screenHeight;
// Plays inside the cover, filling it: no foot, dim or blur. Set before -playFile:poster:.
@property (nonatomic) BOOL inCover;
// Runs when the clip is given up: it drew nothing kGiveUp seconds after it was first on screen in front, or
// its item or the looper failed kRebuildsMost times. The owner takes the clip away, so the poster or Fluid
// shows instead; `why` says which, for the log.
@property (nonatomic, copy) void (^gaveUp)(NSString *why);
- (void)playFile:(NSURL *)file poster:(UIImage *)poster;
// The cover alone, with no video: drawn and dimmed as a poster is, at least kStillLeastAspect tall. Called again, it
// draws the new picture in place.
- (void)showStill:(UIImage *)cover;
- (void)appear:(BOOL)animated then:(void (^)(void))done;
- (void)setBlurred:(BOOL)blurred animated:(BOOL)animated;
// The clip is leaving the player (another track's replaces it, or the background changed): it plays nothing
// more, and no failure of it is played again.
- (void)stop;
// Another track began while this clip stood for the last one: it stays kHandOver for the next clip to cross
// over it, but its recovery stops now, so a failure during the handover is not played again behind the next.
- (void)handover;
@end

@implementation SGRPlayerMotionView {
    AVQueuePlayer *_player;
    AVPlayerLooper *_looper;
    NSURL *_file;   // the clip's local file, played again from the start after a failure
    SGRPlayerMotionRecovery _recovery;
    UIView *_picture;   // the clip over its foot, faded in as one
    CALayer *_still;    // the poster, with the video drawn over it
    AVPlayerLayer *_clip;
    CAGradientLayer *_clipMask, *_seamMask;
    CAReplicatorLayer *_soft;
    CAGradientLayer *_adjust, *_adjustLift;   // the Music app's color adjustment over the mirror (kAdjustKeep)
    CALayer *_softPicture;
    AVPlayerLayer *_softClip;
    CAGradientLayer *_foot;   // the colors of the poster's last rows, from side to side, from the seam down
    SGRVeilShade _veilShade;   // what the veil's picture was drawn for of the dim and the deepening over it
    CGFloat _rampFrom, _rampTo;   // the dim's and the deepening's ramp down the lower half, as last laid out
    CALayer *_veil;   // under a cover shorter than the screen: the foot blurred, more the further down, over _foot
    NSData *_veilRow;   // the foot's colors now (the poster's last rows at first, then the clip's), kVeilSamples (floats) left to right
    AVPlayerItemVideoOutput *_liveOutput;   // reads the playing clip's frames, on the item it is on
    AVPlayerItem *_liveItem;
    NSTimer *_liveTimer;
    CGRect _veilFor;   // the layout _veil's picture was drawn for (seam, cover's bottom, width, height of the view)
    CAGradientLayer *_dim;   // black over the clip's top and from above the title down, as dark as the clip is bright
    CAGradientLayer *_deepen;   // more black over the dim, from where it is whole down to the bottom of the screen
    CAGradientLayer *_lift;   // white over a dark clip's lower part, so a black one ends in the Music app's gray
    CAGradientLayer *_scrim;   // a still's only: black from the top fading out under the header's controls
    NSMutableData *_luminances;   // of the frames measured so far
    BOOL _lyricsUp;
    BOOL _dimTopOnly;   // the dim's colors are the band's only (dimColors)
    NSUInteger _blurTurn;   // counts the lyrics' turns, so a fade cut short leaves the filter to the turn after it
    UIVisualEffectView *_seamBlur;
    CGFloat _aspect;
    NSTimer *_firstFrameDeadline;
    BOOL _checking;   // a failure's pass is on its way, so the item and the looper are read once for it
    BOOL _stopped;
    BOOL _drawWatched;   // the layer's readiness is observed, so it comes off once
    BOOL _playerWatched;
    BOOL _looperWatched;
    AVPlayerItem *_watchedItem;   // the item the player has, watched for failing
}

// What fades is the effect views' effect, never their alpha or an ancestor's: UIKit draws a blur under a
// fading alpha or a mask wrongly or not at all.
// The dim's stops, top to bottom (15 of them; SGRPlayerMotionView's layout puts each at its place): the very top
// (whole), the end of the band over the status bar (kDimBandShare), kDimSteps down the fade to nothing, where the
// lower half starts (nothing), and kRampSteps down it to the whole dim at the foot of the screen. `whole` (the
// lyrics, which run down the whole screen) is black at every stop; `topOnly` (under the color adjustment,
// kAdjustKeep) keeps the band and leaves out the ramp.
static NSArray *dimColors(BOOL whole, BOOL topOnly) {
    NSMutableArray *colors = [NSMutableArray arrayWithCapacity:3 + kDimSteps + kRampSteps];
    void (^add)(CGFloat) = ^(CGFloat alpha) {
        [colors addObject:(__bridge id)[UIColor colorWithWhite:0 alpha:whole ? 1 : alpha].CGColor];
    };
    add(kDimTopShare);
    add(kDimBandShare);
    for (int i = 1; i <= kDimSteps; i++) add(kDimBandShare * pow(1 - (CGFloat)i / kDimSteps, kDimCurve));
    add(0);
    for (int j = 1; j <= kRampSteps; j++) add(topOnly ? 0 : pow((CGFloat)j / kRampSteps, kDimEase));
    return colors;
}

// The black over the dim: the same curve down the lower half, from nothing to whole (its opacity is kDeepenBottom).
static NSArray *deepenColors(void) {
    NSMutableArray *colors = [NSMutableArray arrayWithCapacity:1 + kRampSteps];
    [colors addObject:(__bridge id)UIColor.clearColor.CGColor];
    for (int j = 1; j <= kRampSteps; j++) [colors addObject:(__bridge id)[UIColor colorWithWhite:0 alpha:pow((CGFloat)j / kRampSteps, kDimEase)].CGColor];
    return colors;
}

// The adjustment's stops (kAdjustEase): nothing where it starts, then the curve to whole, `white` at `alpha` when whole.
static NSArray *adjustColors(CGFloat white, CGFloat alpha) {
    NSMutableArray *colors = [NSMutableArray arrayWithCapacity:1 + kAdjustSteps];
    for (int j = 0; j <= kAdjustSteps; j++)
        [colors addObject:(__bridge id)[UIColor colorWithWhite:white alpha:alpha * pow((CGFloat)j / kAdjustSteps, kAdjustEase)].CGColor];
    return colors;
}

// The white that lifts a dark clip's foot: nothing where it starts, then the curve to whole (its opacity is kLiftFoot).
static NSArray *liftColors(void) {
    NSMutableArray *colors = [NSMutableArray arrayWithCapacity:1 + kRampSteps];
    [colors addObject:(__bridge id)UIColor.clearColor.CGColor];
    for (int j = 1; j <= kRampSteps; j++) [colors addObject:(__bridge id)[UIColor colorWithWhite:1 alpha:pow((CGFloat)j / kRampSteps, kLiftEase)].CGColor];
    return colors;
}

static UIBlurEffect *blurEffect(void) {
    return [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterialDark];
}

// `mask` comes in from `from` to `to` (points down a layer `width` by `total`) in the middle, kBlurArc higher at the sides.
static void arcRamp(CAGradientLayer *mask, CGFloat width, CGFloat total, CGFloat from, CGFloat to) {
    CGFloat half = width / 2, radius = (half * half + kBlurArc * kBlurArc) / (2 * kBlurArc), outer = radius + MAX(1, to - from);
    if (width <= 0 || total <= 0) return;
    mask.type = kCAGradientLayerRadial;
    mask.startPoint = CGPointMake(0.5, (from - radius) / total);
    mask.endPoint = CGPointMake(0.5 + outer / width, (from - radius + outer) / total);
    mask.locations = @[@(radius / outer), @1];
}

static CAReplicatorLayer *softCopy(void) {
    CAReplicatorLayer *copy = [CAReplicatorLayer layer];
    copy.anchorPoint = CGPointZero; // layoutSoftFor: reflects about the cover's edge in top-origin coordinates.
    copy.instanceCount = 2;
    // The stretched mirror runs far past the view's foot, where its mask hides it anyway; clipped, the blurred
    // surface stays the view's size however long the mirror is.
    copy.masksToBounds = YES;
    copy.hidden = YES;
    CAFilter *blur = [NSClassFromString(@"CAFilter") filterWithType:@"gaussianBlur"];
    if (blur) {
        [blur setValue:@(kSoftRadius) forKey:@"inputRadius"];
        // The copy's edges blur against themselves, not against the clear around it.
        [blur setValue:@YES forKey:@"inputNormalizeEdges"];
        copy.filters = @[blur];
        copy.rasterizationScale = kSoftScale;
        copy.shouldRasterize = YES;
    }
    CAGradientLayer *mask = [CAGradientLayer layer];
    mask.colors = @[(id)UIColor.clearColor.CGColor, (id)UIColor.blackColor.CGColor];
    copy.mask = mask;
    return copy;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.userInteractionEnabled = NO;
    self.accessibilityElementsHidden = YES;
    _picture = [[UIView alloc] initWithFrame:frame];
    [self addSubview:_picture];
    _foot = [CAGradientLayer layer];
    _foot.startPoint = CGPointMake(0, 0.5);
    _foot.endPoint = CGPointMake(1, 0.5);
    NSMutableArray *footAt = [NSMutableArray arrayWithCapacity:kFootSamples];
    for (size_t s = 0; s < kFootSamples; s++) [footAt addObject:@((s + 0.5) / kFootSamples)];
    _foot.locations = footAt;
    [_picture.layer addSublayer:_foot];
    _veil = [CALayer layer];
    _veil.magnificationFilter = kCAFilterLinear;
    _veil.hidden = YES;
    [_picture.layer addSublayer:_veil];
    // An AVPlayerLayer draws nothing until its first frame is decoded, so the poster, the clip's first
    // frame and where the looper starts, is the contents of the layer the video draws in: there is a
    // picture from the first frame, and the video covers it exactly.
    _still = [CALayer layer];
    _still.contentsGravity = kCAGravityResizeAspectFill;
    _still.masksToBounds = YES;
    _clip = [AVPlayerLayer layer];
    _clip.videoGravity = AVLayerVideoGravityResizeAspectFill;
    [_still addSublayer:_clip];
    _clipMask = [CAGradientLayer layer];
    _clipMask.colors = @[(id)UIColor.blackColor.CGColor, (id)UIColor.blackColor.CGColor, (id)UIColor.clearColor.CGColor];
    _clipMask.locations = @[@0, @(kFootFrom), @1];
    _still.mask = _clipMask;
    [_picture.layer addSublayer:_still];
    _soft = softCopy();
    _softPicture = [CALayer layer];
    _softPicture.contentsGravity = kCAGravityResizeAspectFill;
    _softPicture.masksToBounds = YES;
    [_soft addSublayer:_softPicture];
    [_picture.layer addSublayer:_soft];
    _adjust = [CAGradientLayer layer];
    _adjust.colors = adjustColors(0, 1 - kAdjustKeep);
    _adjust.hidden = YES;
    [_picture.layer addSublayer:_adjust];
    _adjustLift = [CAGradientLayer layer];
    _adjustLift.colors = adjustColors(1, kAdjustLift);
    _adjustLift.compositingFilter = @"plusL";
    _adjustLift.hidden = YES;
    [_picture.layer addSublayer:_adjustLift];
    _dim = [CAGradientLayer layer];
    _dim.colors = dimColors(NO, NO);
    _dim.opacity = kDimLeast;
    [_picture.layer addSublayer:_dim];
    _deepen = [CAGradientLayer layer];
    _deepen.colors = deepenColors();
    _deepen.opacity = kDeepenBottom;
    [_picture.layer addSublayer:_deepen];
    _lift = [CAGradientLayer layer];
    _lift.colors = liftColors();
    _lift.opacity = 0;
    [_picture.layer addSublayer:_lift];
    _scrim = [CAGradientLayer layer];
    _scrim.colors = @[(id)UIColor.blackColor.CGColor, (id)UIColor.clearColor.CGColor];
    _scrim.hidden = YES;
    [_picture.layer addSublayer:_scrim];

    _seamBlur = [[UIVisualEffectView alloc] initWithEffect:nil];
    _seamBlur.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    UIView *mask = [UIView new];
    _seamMask = [CAGradientLayer layer];
    _seamMask.colors = @[(id)UIColor.clearColor.CGColor, (id)UIColor.blackColor.CGColor];
    [mask.layer addSublayer:_seamMask];
    _seamBlur.maskView = mask;
    [self addSubview:_seamBlur];

    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    for (NSNotificationName name in @[UIApplicationDidBecomeActiveNotification, UIApplicationWillResignActiveNotification,
                                      NSProcessInfoPowerStateDidChangeNotification, NSProcessInfoThermalStateDidChangeNotification,
                                      UIAccessibilityReduceMotionStatusDidChangeNotification]) {
        [center addObserver:self selector:@selector(updateMotionSoon) name:name object:nil];
    }
    [center addObserver:self selector:@selector(updateDim) name:UIAccessibilityDarkerSystemColorsStatusDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(updateMotion) name:SGRPlayerVisibilityDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(updateMotion) name:SGPlayerTransitionNotification object:nil];
    [center addObserver:self selector:@selector(updateMotion) name:SGPlayerTransitionEndedNotification object:nil];
    [center addObserver:self selector:@selector(updateDim) name:UIAccessibilityReduceTransparencyStatusDidChangeNotification object:nil];
    SGAddPlayerStateObserver(self);
    return self;
}

- (void)playerStateDidChange:(SPTPlayerState *)state {
    [self updateMotion];
}

- (void)dealloc {
    // A looper let go while it plays is what AVFoundation minds: the player stops, the looper stops watching it,
    // and the layer lets the player go before any of them can be freed playing.
    [self unwatch];
    [self dropLive];
    [_firstFrameDeadline invalidate];
    [_player pause];
    [_looper disableLooping];
    _clip.player = nil;
    _softClip.player = nil;
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

// A clip that is leaving the player plays nothing more, and no failure of it is played again: the owner is
// taking it off, and a rebuild would only be taken off with it.
- (void)stop {
    _stopped = YES;
    SGRPlayerMotionRecoveryCancel(&_recovery);
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [self unwatch];
    [self dropLive];
    [_firstFrameDeadline invalidate];
    _firstFrameDeadline = nil;
    [_player pause];
    [_looper disableLooping];
    [self updateInkMotion];
}

- (void)handover {
    SGRPlayerMotionRecoveryTrack(&_recovery, NO);
}

#import "Redesigned/Player/PlayerMotionViewLayout.inc"

#import "Redesigned/Player/PlayerMotionViewPlayback.inc"

// The poster alone, so the clip comes in already dimmed; a measure of another clip still on its way is dropped.
- (void)measurePoster:(UIImage *)poster {
    _luminances = [NSMutableData data];
    addLuminances(poster.CGImage, _luminances);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [self updateDim];
    [CATransaction commit];
}

// The poster now, and two later frames as they are read.
- (void)measure:(NSURL *)file poster:(UIImage *)poster {
    [self measurePoster:poster];
    AVAssetImageGenerator *generator = [AVAssetImageGenerator assetImageGeneratorWithAsset:[AVURLAsset assetWithURL:file]];
    generator.appliesPreferredTrackTransform = YES;
    generator.maximumSize = CGSizeMake(64, 64);
    __weak SGRPlayerMotionView *weakSelf = self;
    NSMutableData *into = _luminances;
    for (size_t i = 0; i < sizeof kMeasuredAt / sizeof *kMeasuredAt; i++) {
        [generator generateCGImageAsynchronouslyForTime:CMTimeMakeWithSeconds(kMeasuredAt[i], 600)
                                      completionHandler:^(CGImageRef image, CMTime actual, NSError *error) {
            if (!image) return;
            NSMutableData *frame = [NSMutableData data];
            addLuminances(image, frame);
            dispatch_async(dispatch_get_main_queue(), ^{
                SGRPlayerMotionView *view = weakSelf;
                if (!view || view->_luminances != into) return;
                [into appendData:frame];
                [view updateDim];
            });
        }];
    }
}

- (void)updateDim {
    // Reduce Transparency puts the lyrics on black, as the material it replaced went opaque there.
    BOOL contrast = UIAccessibilityDarkerSystemColorsEnabled();
    BOOL hideAdjustment = _soft.hidden || _lyricsUp || contrast;
    BOOL changed = _adjust.hidden != hideAdjustment;
    if (changed) _adjust.hidden = _adjustLift.hidden = hideAdjustment;
    CGFloat bright = brightEnd(_luminances);
    CGFloat dim = _lyricsUp && SGRReduceTransparency() ? 1 : SGRPlayerClipDim(bright, contrast, _lyricsUp);
    // Eased toward the Music app's look, except where the text's contrast is a setting's (Increase Contrast) or the
    // lyrics' own.
    if (!_lyricsUp && !contrast) dim *= kDimSoften;
    if (_dim.opacity != (float)dim) { _dim.opacity = (float)dim; changed = YES; }
    // Behind the lyrics their own colors stand (setBlurred:animated:).
    if (!_lyricsUp) {
        BOOL topOnly = [self adjusted];
        if (topOnly != _dimTopOnly) {
            _dimTopOnly = topOnly;
            _dim.colors = dimColors(NO, topOnly);
            changed = YES;
        }
    }
    float beforeDeepen = _deepen.opacity;
    [self updateDeepen];
    changed |= beforeDeepen != _deepen.opacity;
    // The gray a dark clip ends in: all of it for a black one, less up to kLiftNone, none behind the lyrics.
    CGFloat share = MIN(1, MAX(0, (kLiftNone - bright) / (kLiftNone - kLiftDark)));
    // Under the color adjustment its own lift (kAdjustLift) stands for this one.
    float lift = _lyricsUp || !_adjust.hidden ? 0 : (float)(kLiftFoot * share);
    if (_lift.opacity != lift) { _lift.opacity = lift; changed = YES; }
    [self redrawVeilIfShaded];
    float scrim = (float)(contrast ? kStillScrimTop * SGRPlayerClipDim(1, YES, NO) / SGRPlayerClipDim(1, NO, NO) : kStillScrimTop);
    if (_scrim.opacity != scrim) { _scrim.opacity = scrim; changed |= !_scrim.hidden; }
    if (changed && self == sg_motion) {
        SGRArtworkField *field = SGRPlayerField();
        if (field.backdropChanged) field.backdropChanged(CATransaction.disableActions ? 0 : CATransaction.animationDuration);
    }
}

// `done` runs once the clip is opaque, unless something cut the fade in short.
- (void)appear:(BOOL)animated then:(void (^)(void))done {
    _picture.alpha = 0;
    void (^apply)(void) = ^{
        self->_picture.alpha = 1;
        if (!self->_inCover && kSeamBlur) self->_seamBlur.effect = blurEffect();
    };
    if (animated) {
        SGRAnimate(SGRMotionFade, apply, ^(BOOL finished) {
            if (finished) done();
        });
    } else {
        apply();
        done();
    }
}

// The clip and the seam's blur fade out; `done` runs once they have.
- (void)disappear:(void (^)(void))done {
    SGRAnimate(SGRMotionFade, ^{
        self->_picture.alpha = 0;
        self->_seamBlur.effect = nil;
    }, ^(BOOL finished) { done(); });
}

// The lyrics' blur, and their share of the dim, which a layer's own animation carries over the same fade. The
// filter is on the clip only while the lyrics are up, so a closed lyrics page costs no blur pass a frame.
- (void)setBlurred:(BOOL)blurred animated:(BOOL)animated {
    // Asked again on every footer layout pass: the same state again would restart the fade.
    if (blurred == _lyricsUp) return;
    if (self == sg_motion) SGRBackdropInkFollow(animated ? SGRCrossfade : 0);
    _lyricsUp = blurred;
    // Behind the lyrics the whole clip is blurred and dimmed instead (the dim's lyrics share).
    NSUInteger turn = ++_blurTurn;
    CALayer *layer = _picture.layer;
    if (blurred && !layer.filters && !SGRReduceTransparency()) {
        CAFilter *blur = [NSClassFromString(@"CAFilter") filterWithType:@"gaussianBlur"];
        [blur setValue:@0 forKey:@"inputRadius"];
        // The clip's edges blur against themselves, not against the clear around it.
        [blur setValue:@YES forKey:@"inputNormalizeEdges"];
        if (blur) {
            layer.filters = @[blur];
            // The clip changes every video frame, so the blur runs every frame either way: rendered at one pixel a
            // point it blurs a ninth of a 3x screen's pixels, as cheap as the material's quarter-scale backdrop
            // was. Nothing sharp is left to lose.
            layer.rasterizationScale = 1;
            layer.shouldRasterize = YES;
        }
    }
    id shown = [layer.presentationLayer valueForKeyPath:kLyricsBlurPath];
    CGFloat from = [shown isKindOfClass:NSNumber.class] ? [shown doubleValue] : 0, to = blurred ? kLyricsBlurRadius : 0;
    [CATransaction begin];
    [CATransaction setDisableActions:!animated];
    [CATransaction setAnimationDuration:SGRCrossfade];
    _dim.colors = dimColors(blurred, NO);
    _dimTopOnly = NO;
    [self updateDim];
    if (layer.filters) {
        __weak SGRPlayerMotionView *weakSelf = self;
        [CATransaction setCompletionBlock:^{
            SGRPlayerMotionView *view = weakSelf;
            if (!view || view->_blurTurn != turn || view->_lyricsUp) return;
            view->_picture.layer.filters = nil;
            view->_picture.layer.shouldRasterize = NO;
        }];
        [layer setValue:@(to) forKeyPath:kLyricsBlurPath];
        if (animated) {
            CABasicAnimation *ease = [CABasicAnimation animationWithKeyPath:kLyricsBlurPath];
            ease.fromValue = @(from);
            ease.toValue = @(to);
            ease.duration = SGRCrossfade;
            ease.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
            [layer addAnimation:ease forKey:@"lyricsBlur"];
        }
    }
    [CATransaction commit];
}

// The power state is reported off the main thread.
- (void)updateMotionSoon {
    __weak SGRPlayerMotionView *weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf updateMotion]; });
}

// Whether the clip plays: in a window with the app in front, the player not opening or closing, no stand-down
// and the song not paused. A locked phone keeps the player in its window, so being in front counts as much as
// being in one. A failure is rebuilt only while this holds, so a pause, a detachment or a stand-down cancels
// the recovery it would have had.
- (BOOL)mayPlay {
    return !_stopped && seen(self) && !SGRPlayerIsTransitioning() && !SGRReduceMotion() && !SGRMotionHeldForPowerOrHeat()
        && !SGPlayerState().isPaused;
}

- (void)updateInkMotion {
    BOOL inkMoving = !_stopped && sg_motion == self && _clip.readyForDisplay && _player.timeControlStatus == AVPlayerTimeControlStatusPlaying;
    if (_inkMoving != inkMoving) {
        _inkMoving = inkMoving;
        SGRPlayerHoldField();
    }
}

- (void)updateMotion {
    BOOL may = [self mayPlay];
    if (may) [_player play];
    else [_player pause];
    [self updateInkMotion];
    if (may && _player && !_inCover && SGRPlayerIsVisible()) [self startLive];
    else [self stopLive];
    // A clip that plays again is asked whether its item or looper failed while it could not: the failure is
    // answered here, on the pass that puts it back on screen, and never behind a paused song or off screen.
    // This reads a state, it does not poll a clock.
    if (may) {
        SGRPlayerMotionRecoverySaw(&_recovery, _clip.readyForDisplay);
        if (_watchedItem.status == AVPlayerItemStatusFailed || _looper.status == AVPlayerLooperStatusFailed) [self recover];
    }
    // A paused player still draws the clip's first frame, so the count runs whenever it is on screen in front.
    if (_stopped || !_player || !seen(self) || _clip.readyForDisplay) {
        [_firstFrameDeadline invalidate];
        _firstFrameDeadline = nil;
    } else if (!_firstFrameDeadline) {
        __weak SGRPlayerMotionView *weakSelf = self;
        _firstFrameDeadline = [NSTimer timerWithTimeInterval:kGiveUp repeats:NO block:^(NSTimer *timer) {
            SGRPlayerMotionView *view = weakSelf;
            if (!view) return;
            view->_firstFrameDeadline = nil;
            if (seen(view) && !view->_clip.readyForDisplay && view.gaveUp)
                view.gaveUp([NSString stringWithFormat:@"drew nothing in %.0f s", kGiveUp]);
        }];
        [NSRunLoop.mainRunLoop addTimer:_firstFrameDeadline forMode:NSRunLoopCommonModes];
    }
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    [self updateMotion];
    // The scrim ends under the window's safe area top, which it has only now.
    [self setNeedsLayout];
}

@end
