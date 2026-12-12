- (void)setScreenHeight:(CGFloat)height {
    if (height == _screenHeight) return;
    _screenHeight = height;
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect bounds = self.bounds;
    if (_inCover) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        _picture.frame = bounds;
        _still.frame = bounds;
        _clip.frame = _still.bounds;
        [CATransaction commit];
        return;
    }
    CGFloat width = bounds.size.width, total = MAX(1, bounds.size.height);
    CGFloat screen = _screenHeight > 0 ? _screenHeight : total;
    CGFloat height = round(width * _aspect);
    if (_aspect > kCanvasAspect) height = MAX(height, screen);
    BOOL tall = height < screen - 0.5;
    CGFloat from = tall ? kTallFootFrom : kFootFrom;
    CGFloat seam = round(height * from), blurFrom = MIN(seam, round(screen * kBlurByControls));
    _picture.frame = bounds;
    _seamBlur.frame = bounds;
    _seamBlur.maskView.frame = bounds;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _still.frame = CGRectMake(0, 0, width, height);
    _clip.frame = _still.bounds;
    _clipMask.frame = _still.bounds;
    _clipMask.locations = @[@0, @(from), @1];
    _foot.frame = CGRectMake(0, seam, width, MAX(0, total - seam));
    // A cover shorter than the screen gets the blurred foot below it, a Canvas (which fills the screen) none.
    BOOL shorter = _veilRow && height < screen - 0.5 && total > seam;
    _veil.hidden = !shorter;
    [self layoutSoftFor:shorter width:width height:height total:total];
    if (shorter) {
        _veil.frame = _foot.frame;
        CGRect geometry = CGRectMake(seam, height, width, total);
        if (!CGRectEqualToRect(geometry, _veilFor)) {
            _veilFor = geometry;
            _veilShade.rampTo = -1;   // drawn again below, once the ramp is laid out
        }
    }
    _dim.frame = bounds;
    _deepen.frame = bounds;
    _lift.frame = bounds;
    // The window's safe area: this view's own, on the field in the player's list, reads none.
    CGFloat safeTop = self.window.safeAreaInsets.top;
    _scrim.frame = CGRectMake(0, 0, width, safeTop + kStillScrimBelowSafeTop);
    NSNumber *(^at)(CGFloat) = ^NSNumber *(CGFloat y) { return @(MIN(1, y / total)); };
    // Whole again by where the seam's blur starts, so over the title and the controls below it.
    CGRect line = SGRPlayerVisibleClipLineIn(self);
    CGFloat dimFrom = CGRectIsNull(line) ? blurFrom : MIN(blurFrom, MAX(0, CGRectGetMinY(line)));
    // The band at the top reaches as far as there is something to read: the status bar, and the header while it
    // shows more than the grabber.
    CGFloat bandEnd = SGRPlayerHeaderShowsIn(self) ? screen * kDimTop : safeTop;
    CGFloat topEnd = MIN(bandEnd, dimFrom);
    CGFloat fadeEnd = topEnd + kDimFade, rampFrom = MAX(fadeEnd, screen * kBottomStart);
    NSMutableArray *stops = [NSMutableArray arrayWithObjects:@0, at(topEnd), nil];
    for (int i = 1; i <= kDimSteps; i++) [stops addObject:at(topEnd + (fadeEnd - topEnd) * i / kDimSteps)];
    [stops addObject:at(rampFrom)];
    for (int j = 1; j <= kRampSteps; j++) [stops addObject:at(rampFrom + (screen - rampFrom) * j / kRampSteps)];
    _dim.locations = stops;
    NSMutableArray *deepen = [NSMutableArray arrayWithObject:at(rampFrom)];
    for (int j = 1; j <= kRampSteps; j++) [deepen addObject:at(rampFrom + (screen - rampFrom) * j / kRampSteps)];
    _deepen.locations = deepen;
    _rampFrom = rampFrom;
    _rampTo = screen;
    [self redrawVeilIfShaded];
    CGFloat liftFrom = screen * kLiftFrom;
    NSMutableArray *lift = [NSMutableArray arrayWithObject:at(liftFrom)];
    for (int j = 1; j <= kRampSteps; j++) [lift addObject:at(liftFrom + (screen - liftFrom) * j / kRampSteps)];
    _lift.locations = lift;
    _seamMask.frame = bounds;
    _seamMask.locations = @[at(blurFrom), at(blurFrom + kBlurRamp)];
    [CATransaction commit];
}

// Lighter under the veil (kDeepenVeiled), except behind the lyrics and under Increase Contrast.
- (void)updateDeepen {
    BOOL veiled = !_veil.hidden && !_lyricsUp && !UIAccessibilityDarkerSystemColorsEnabled();
    float opacity = (float)([self adjusted] ? 0 : veiled ? kDeepenVeiled : kDeepenBottom);
    if (_deepen.opacity != opacity) _deepen.opacity = opacity;
}

// The blurred copies over a cover shorter than the screen (kSoftFrom), none over a Canvas or in the cover. Called
// inside the layout's transaction.
- (void)layoutSoftFor:(BOOL)shorter width:(CGFloat)width height:(CGFloat)height total:(CGFloat)total {
    BOOL shown = shorter && !_inCover && height > 0;
    _soft.hidden = !shown;
    if (shown && _player && !_softClip) {
        _softClip = [AVPlayerLayer layer];
        _softClip.videoGravity = AVLayerVideoGravityResizeAspectFill;
        [_softPicture addSublayer:_softClip];
    }
    if (_softClip.player != (shown ? _player : nil)) _softClip.player = shown ? _player : nil;
    [self updateDim];
    if (!shown) return;
    // Keep a whole raster texel beyond each edge so the blur never samples the underlayer on screen.
    CGFloat softWidth = (ceil(width * kSoftScale) + 2) / kSoftScale;
    _soft.frame = CGRectMake((width - softWidth) / 2, 0, softWidth, total);
    _soft.mask.frame = _soft.bounds;
    _softPicture.frame = CGRectMake(0, 0, softWidth, height);
    _softClip.frame = _softPicture.bounds;
    CATransform3D mirror = CATransform3DMakeTranslation(0, height * (1 + kMirrorStretch), 0);
    _soft.instanceTransform = CATransform3DScale(mirror, 1, -kMirrorStretch, 1);
    NSNumber *(^at)(CGFloat) = ^NSNumber *(CGFloat y) { return @(MIN(1, MAX(0, y / total))); };
    CGFloat screen = _screenHeight > 0 ? MIN(_screenHeight, total) : total, adjustFrom = screen * kAdjustFrom;
    arcRamp((CAGradientLayer *)_soft.mask, softWidth, total, height * kSoftFrom, height * kSoftWhole);
    NSMutableArray *adjustAt = [NSMutableArray arrayWithCapacity:1 + kAdjustSteps];
    for (int j = 0; j <= kAdjustSteps; j++) [adjustAt addObject:at(adjustFrom + (screen - adjustFrom) * j / kAdjustSteps)];
    for (CAGradientLayer *layer in @[_adjust, _adjustLift]) {
        layer.frame = CGRectMake(0, 0, width, total);
        layer.locations = adjustAt;
    }
}

// The veil's picture again from the foot's colors now, for the layout it was last placed in.
- (void)redrawVeil {
    if (_veil.hidden || !_veilRow || CGRectIsEmpty(_veilFor)) return;
    _veilShade = [self veilShadeNow];
    CGImageRef image = veilImage(_veilRow, _veilFor.origin.x, _veilFor.origin.y, _veilFor.size.height, _veilShade);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _veil.contents = (__bridge id)image;
    [CATransaction commit];
    CGImageRelease(image);
}

// The dim and the deepening over the veil now (kVeilFootLuma).
- (SGRVeilShade)veilShadeNow {
    if ([self adjusted]) return (SGRVeilShade){0, 0, _rampFrom, _rampTo, NO};   // the ramps stand aside there
    return (SGRVeilShade){_dim.opacity, _deepen.opacity, _rampFrom, _rampTo, _lyricsUp};
}

// Whether the Music app's color adjustment is over the lower half.
- (BOOL)adjusted {
    return !_adjust.hidden && !_lyricsUp;
}

// The veil's picture again when the dim or the deepening over it changed since it was drawn.
- (void)redrawVeilIfShaded {
    SGRVeilShade now = [self veilShadeNow], was = _veilShade;
    if (fabs(now.dim - was.dim) > 0.01 || fabs(now.deepen - was.deepen) > 0.01 || fabs(now.rampFrom - was.rampFrom) > 0.5
        || fabs(now.rampTo - was.rampTo) > 0.5 || now.wholeDim != was.wholeDim) [self redrawVeil];
}
