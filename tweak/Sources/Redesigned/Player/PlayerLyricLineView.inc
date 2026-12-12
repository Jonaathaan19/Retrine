@interface SGRLyricLineView : UIView
@property (nonatomic, readonly) BOOL running;
@property (nonatomic, readonly) BOOL playerCovered;
@property (nonatomic) BOOL obscured;
@property (nonatomic) BOOL fits;   // set by the layout: there is room for it
@property (nonatomic) BOOL overClip;
@property (nonatomic) CGRect slot;
@property (nonatomic) CGFloat chipTop;
@property (nonatomic) CGRect chipArea;
@property (nonatomic, weak) UIView *ownedTilt;
@property (nonatomic) CGFloat normalSide;
- (void)setRightToLeft:(BOOL)rtl;
@property (nonatomic) CGRect room; // set by the layout: the gap under the cover, CGRectNull without one
- (void)tick;
- (void)setPlayerCovered:(BOOL)covered;
- (BOOL)place;
- (BOOL)placeWithChipTop:(CGFloat)top;
@end

@interface SGRLyricLineView () <SGPlayerStateObserver>
@end

@implementation SGRLyricLineView {
    UILabel *_label;
    NSTimer *_timer;   // one-shot, armed again after every update
    BOOL _running;     // in a foreground-active window: the timer runs
    BOOL _covered, _underQueue, _refreshAfterQueue, _pendingRestyle, _pendingLayout;
    UIView *_covers;
    NSArray<SGKaraokeLine *> *_source, *_ordered;
    BOOL _timed;
    NSInteger _index;
    NSString *_text;   // the line being sung, nil for none: what the label and VoiceOver name
    NSArray<SGRLyricPortion *> *_portions;   // that line's portions for the label's width and font
    CGFloat _portionWidth;                   // the width they were measured for
    BOOL _shown;
    UILabel *_translationLabel;
    NSString *_translation;      // the line being sung's translation, nil for none
    BOOL _translationShown;      // it is under the line: there is one and the room holds both
    // The kept lines the saved translations were last read onto, and in which language.
    NSArray<SGKaraokeLine *> *_restored;
    NSString *_restoredLanguage;
    // Where the timer was armed, to tell a seek, a pause or resume and a speed change from the report that follows.
    BOOL _armed;
    double _armedMs, _armedRate;
    CFAbsoluteTime _armedAt;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _index = NSNotFound;
    _room = CGRectNull;
    _chipTop = CGFLOAT_MAX;
    self.alpha = 0;
    self.userInteractionEnabled = NO;
    self.accessibilityElementsHidden = YES;
    self.isAccessibilityElement = YES;
    self.accessibilityTraits = UIAccessibilityTraitButton | UIAccessibilityTraitUpdatesFrequently;
    self.accessibilityHint = SGL(@"settings.player.lyric_line.hint", @"Opens the lyrics.");
    _label = [[UILabel alloc] initWithFrame:self.bounds];
    _label.numberOfLines = 2;
    _label.lineBreakMode = NSLineBreakByWordWrapping;
    _label.textColor = UIColor.whiteColor;
    _label.font = [self font];
    [self addSubview:_label];
    _translationLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    _translationLabel.numberOfLines = 1;
    _translationLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    _translationLabel.adjustsFontSizeToFitWidth = YES;
    _translationLabel.minimumScaleFactor = SGRLyricMinScale;
    _translationLabel.alpha = 0;
    [self styleTranslation];
    [self addSubview:_translationLabel];
    [self addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tapped)]];
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserver:self selector:@selector(queuePlaced:) name:SGRQueueSheetPlacedNotification object:nil];
    [center addObserver:self selector:@selector(sceneActivityChanged:) name:SGSceneActivityDidChangeNotification object:nil];
    // Lyrics kept for the track, or the Lyrics page's Delay changed: the line and its portions are read again.
    [center addObserver:self selector:@selector(linesChanged) name:SGKaraokeLinesKeptNotification object:nil];
    [center addObserver:self selector:@selector(linesChanged) name:SGLyricsOffsetsDidChangeNotification object:nil];
    // A translation saved, removed or deleted, or a job of the lyrics page's starting or ending (all posted on main):
    // the saved ones are read onto the lines again and the line looks again.
    for (NSNotificationName name in @[SGLyricsTranslationSavedNotification, SGLyricsTranslationsDidChangeNotification,
                                      SGRTranslationNotification]) {
        [center addObserver:self selector:@selector(translationsChanged) name:name object:nil];
    }
    // The menu's translation switch, or the Text sizes page's translation look.
    [center addObserver:self selector:@selector(lyricsTextChanged) name:SGRLyricsTextDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(sizeChanged) name:sizeChanged object:nil];
    SGAddPlayerStateObserver(self);
    return self;
}

- (UIFont *)font {
    return [UIFont systemFontOfSize:SGRPlayerLineSmall() ? 17 : kPreviewPoints weight:UIFontWeightBold];
}

- (void)styleTranslation {
    SGRLyricsTextLook look = SGRLyricsTextLookOf(SGRLyricsTextTranslation);
    _translationLabel.font = [UIFont systemFontOfSize:round([self font].pointSize * 0.8) weight:SGRLyricsTextFontWeight(look.weight)];
    // PlayerTitle.x gives the artist this same color, including under Increase Contrast.
    UIColor *dim = SGRSecondary();
    _translationLabel.textColor = [dim colorWithAlphaComponent:MIN(1, CGColorGetAlpha(dim.CGColor) * look.brightness / 100.0)];
}

- (CGFloat)translationHeight {
    return ceil(_translationLabel.font.lineHeight);
}

// Changing translation settings immediately updates the reserved rows.
- (void)lyricsTextChanged {
    _restored = nil;
    if (!SGViewForegroundActive(self)) {
        _pendingRestyle = YES;
        return;
    }
    [self styleTranslation];
    placeLine();
    [self setNeedsLayout];
    [self translationsChanged];
}

- (void)translationsChanged {
    _restored = nil;
    if (_running) [self tick];
}

// The saved translations of the playing track's kept lines read onto them, once for the lines and language: what
// the lyrics page shows for them even when it has not been opened this launch. A read from disk only.
- (void)restoreTranslations {
    NSString *track = SGKaraokePlayingTrack(), *language = SGLyricsGeminiLanguage();
    NSArray<SGKaraokeLine *> *lines = _source;
    if (!track.length || !lines.count || !language.length) return;
    if (lines == _restored && [language isEqualToString:_restoredLanguage]) return;
    _restored = lines;
    _restoredLanguage = language;
    __weak SGRLyricLineView *weakSelf = self;
    SGLyricsLoadTranslation(track, language, lines, ^BOOL {
        return [track isEqualToString:SGKaraokePlayingTrack()] && lines == SGKaraokeLinesForTrack(track)
            && [language isEqualToString:SGLyricsGeminiLanguage()] && SGFlag(SGRKeyLyricsTranslation, NO);
    }, ^{
        SGRLyricLineView *view = weakSelf;
        if (view && view->_running) [view tick];
    });
}

- (void)setRightToLeft:(BOOL)rtl {
    _label.textAlignment = _translationLabel.textAlignment = rtl ? NSTextAlignmentRight : NSTextAlignmentLeft;
}

- (BOOL)placeWithChipTop:(CGFloat)top {
    BOOL moving = _chipTop != top && self.userInteractionEnabled;
    _chipTop = top;
    if (!moving) return [self place];
    __block BOOL fits;
    SGRAnimate(SGRMotionLayout, ^{
        fits = [self place];
        [self layoutIfNeeded];
    }, nil);
    return fits;
}

- (BOOL)place {
    if (CGRectIsNull(_room)) return NO;
    // On the fallback path the room already starts below the unreserved artwork;
    // the same row budget applies, with no additional cover floor to subtract.
    CGFloat bottom = MIN(CGRectGetMaxY(_room), _chipTop) - SGRGrid;
    CGFloat row = ceil([self font].lineHeight);
    CGFloat tr = SGFlag(SGRKeyLyricsTranslation, NO) ? [self translationHeight] : 0;
    CGFloat floor = ceil(_normalSide * 2 / 3);
    CGFloat available = bottom - CGRectGetMinY(_room) - (_overClip ? 0 : SGRGrid + floor);
    NSInteger rows = SGRPlayerCompactRows(available, row, &tr);
    if (!rows) { SGRPlayerReserveCover(nil, 0); return NO; }
    CGRect slot = CGRectMake(_room.origin.x, bottom - rows * row - tr, _room.size.width, rows * row + tr);
    if (!CGRectEqualToRect(slot, _slot) || _label.numberOfLines != rows) {
        _slot = slot;
        _label.numberOfLines = rows;
        _portions = nil;
        [self setNeedsLayout];
    }
    CGFloat side = MIN(_normalSide, CGRectGetMinY(slot) - SGRGrid - CGRectGetMinY(_room));
    SGRPlayerReserveCover(_overClip ? nil : _ownedTilt, _overClip ? 0 : side);
    BOOL pair = tr > 0 && _translation.length;
    if (pair != _translationShown) {
        _translationShown = pair;
        _translationLabel.alpha = pair ? 1 : 0;
        [self setNeedsLayout];
    }
    self.accessibilityValue = pair ? _translation : nil;
    if (!CGRectEqualToRect(self.frame, slot)) {
        self.frame = slot;
        if (_overClip && _shown) SGRPlayerMotionLineMoved();
    }
    return YES;
}

// Give UILabel exactly Spotify's text rectangle. The translation never pushes it upwards.
- (void)layoutSubviews {
    [super layoutSubviews];
    if (!SGViewForegroundActive(self)) {
        _pendingLayout = YES;
        return;
    }
    _pendingLayout = NO;
    CGRect bounds = self.bounds;
    _label.frame = CGRectMake(0, 0, bounds.size.width,
        bounds.size.height - (_translationShown ? [self translationHeight] : 0));
    CGFloat width = MIN(bounds.size.width, ceil([_translationLabel sizeThatFits:CGSizeMake(bounds.size.width, CGFLOAT_MAX)].width));
    _translationLabel.frame = CGRectMake(_label.textAlignment == NSTextAlignmentRight ? bounds.size.width - width : 0,
        CGRectGetMidY(_label.frame) + [self lineHeight] / 2, width, [self translationHeight]);
}

- (NSInteger)lyricRows { return _label.numberOfLines; }

- (CGFloat)lineHeight {
    if (!_label.text.length || self.slot.size.width <= 0) return ceil([self font].lineHeight);
    return ceil([_label textRectForBounds:(CGRect){CGPointZero, self.slot.size}
                    limitedToNumberOfLines:_label.numberOfLines].size.height);
}

- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    [self restyle];
}

// The text size changed: the line is measured again for the room, and its portions for the new font.
- (void)restyle {
    if (!SGViewForegroundActive(self)) {
        _pendingRestyle = YES;
        return;
    }
    _pendingRestyle = NO;
    _label.font = [self font];
    [self styleTranslation];
    _portions = nil;
    // Over a clip the labels are sized to their text here, and the view's frame may not change with the font.
    [self setNeedsLayout];
    [self.superview setNeedsLayout];
}

// A size change shows at once, rather than at the line's next portion.
- (void)sizeChanged {
    if (!SGViewForegroundActive(self)) {
        _pendingRestyle = YES;
        return;
    }
    [self restyle];
    placeLine();
    if (_running) [self tick];
}

// Touches only over the words, a tap's height tall, so a swipe across the rest of the gap still reaches the covers.
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    CGFloat text = [_label sizeThatFits:self.bounds.size].width;
    if (_translationShown) text = MAX(text, [_translationLabel sizeThatFits:self.bounds.size].width);
    CGFloat width = MIN(self.bounds.size.width, text + 2 * SGRSideMargin);
    CGRect words = CGRectMake(_label.textAlignment == NSTextAlignmentRight ? self.bounds.size.width - width : 0,
                              0, width, self.bounds.size.height);
    return CGRectContainsPoint(words, point);
}

- (void)tapped {
    if (!_shown || SGRPlayerPageOpen()) return;
    SGLog(@"redesign player: the line under the cover opens the lyrics");
    SGRPlayerToggleLyrics();
}

- (BOOL)accessibilityActivate {
    if (!_shown || SGRPlayerPageOpen()) return NO;
    [self tapped];
    return YES;
}

- (CGRect)accessibilityFrame {
    CGRect rows = [_label textRectForBounds:_label.bounds limitedToNumberOfLines:_label.numberOfLines];
    rows = [self convertRect:rows fromView:_label];
    if (_translationShown) rows = CGRectUnion(rows, _translationLabel.frame);
    return UIAccessibilityConvertFrameToScreenCoordinates(rows, self);
}

#pragma mark - the clock

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (!self.window && self.superview == sg_host) flushChip(YES);
    [self clock];
    if (self.superview == sg_host) {
        CALayer *root = floatingWatchRootFor(sg_host);
        watchLineChip(root);
        if (!root) watchVideoSurfaces(nil, NO);
    }
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [_covers removeObserver:self forKeyPath:@"alpha"];
    [_timer invalidate];
}

- (void)watchCovers:(UIView *)covers {
    if (_covers == covers) return;
    [_covers removeObserver:self forKeyPath:@"alpha"];
    _covers = covers;
    [_covers addObserver:self forKeyPath:@"alpha" options:0 context:NULL];
}

// Full lyrics take the covers away and give them back by setting alpha, even at the same slot width.
- (void)observeValueForKeyPath:(NSString *)key ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    if (object == _covers) [self tick];
    else [super observeValueForKeyPath:key ofObject:object change:change context:context];
}

- (void)sceneActivityChanged:(NSNotification *)note {
    if (note.object && (!self.window || self.window.windowScene != note.object)) return;
    [self clock];
}

- (BOOL)playerCovered {
    return _covered;
}

- (void)setPlayerCovered:(BOOL)covered {
    _covered = covered;
    [self clock];
    if (self.superview == sg_host) {
        CALayer *root = floatingWatchRootFor(sg_host);
        watchLineChip(root);
        if (!root) watchVideoSurfaces(nil, NO);
    }
}

- (void)queuePlaced:(NSNotification *)note {
    UIView *sheet = note.object;
    BOOL covered = self.window && sheet.window == self.window &&
        CGRectContainsRect(sheet.bounds, [self convertRect:self.bounds toView:sheet]);
    if (_underQueue == covered) return;
    _underQueue = covered;
    if (covered) {
        _refreshAfterQueue = YES;
        [_label.layer removeAllAnimations];
        [_translationLabel.layer removeAllAnimations];
    }
    [self clock];
}

// Runs while the line is in a window and Spotify is in front; stopped otherwise. Coming back starts it over, which
// catches up with where the song went while it was away.
- (void)clock {
    BOOL run = SGViewForegroundActive(self) && !_covered && !_underQueue;
    if (!run) {
        if (!_running) return;
        _running = NO;
        [_timer invalidate];
        _timer = nil;
        _armed = NO;
        [self watchCovers:nil];
        if (self.superview == sg_host) watchLineChip(floatingWatchRootFor(sg_host));
        return;
    }
    BOOL becameRunning = !_running;
    _running = YES;
    BOOL needsPlace = NO;
    if (_pendingRestyle) {
        _pendingRestyle = NO;
        _label.font = [self font];
        [self styleTranslation];
        _portions = nil;
        _pendingLayout = YES;
        needsPlace = YES;
    }
    if (becameRunning) {
        [self tick];
    } else if (needsPlace) {
        placeLine();
        [self tick];
    }
    if (_pendingLayout) {
        _pendingLayout = NO;
        [self setNeedsLayout];
        [self.superview setNeedsLayout];
    }
}

// The next update, one shot, at the next portion or line the line being sung turns over at. Nothing nearer than
// SGRLyricMaxWait is a look every SGRLyricMaxWait, with its tolerance; a wait aimed at a boundary is not late.
- (void)armTimer:(SGRLyricWait)next {
    [_timer invalidate];
    _armedMs = SGKaraokePositionMs();
    _armedRate = [self rate];
    _armedAt = CFAbsoluteTimeGetCurrent();
    _armed = _armedMs >= 0;
    __weak SGRLyricLineView *weakSelf = self;
    _timer = [NSTimer timerWithTimeInterval:next.wait repeats:NO block:^(NSTimer *timer) { [weakSelf tick]; }];
    _timer.tolerance = next.tolerance;
    [NSRunLoop.mainRunLoop addTimer:_timer forMode:NSRunLoopCommonModes];
}

// The rate the song's time runs at: 0 while the player is paused or has not said, so nothing is aimed at.
- (double)rate {
    SPTPlayerState *state = SGPlayerState();
    if (!state || state.isPaused) return 0;
    double rate = state.playbackSpeed;
    return rate > 0 ? rate : 1;
}

// A report from the player: a seek re-aims the timer, and so does a speed change. A paused report carries the exact
// place the song was put, so any move of it while paused is a seek, however small: it can cross a portion's boundary.
- (void)playerStateDidChange:(SPTPlayerState *)state {
    if (_running) [self tick];  // a new track can start at exactly the last one's reported position
}

- (void)playerStateDidReport:(SPTPlayerState *)state {
    [self rearmForState:state];
}

- (void)rearmForState:(SPTPlayerState *)state {
    if (!_running || !_fits || !_timed || SGRPlayerPageOpen() || (_covers && _covers.alpha <= 0.01)) return;
    if (!_armed) {
        [self tick];
        return;
    }
    // Whole milliseconds, as SGKaraokePositionMs counts the position the timer was armed at.
    double position = (state.isPaused ? state.positionAsOfTimestamp : state.position) * 1000;
    if (SGRLyricRearmNeeded((NSInteger)_armedMs, _armedRate, (NSInteger)position, [self rate],
                            CFAbsoluteTimeGetCurrent() - _armedAt)) {
        [self tick];
    }
}

// The lines were kept or the Delay moved: read again from here, and aimed again from what is read. While the line is
// stopped the next clock does it.
- (void)linesChanged {
    if (_running) [self tick];
}

// The playing track's synced lines in time order, and the one being sung; NSNotFound when there is none to show.
- (NSInteger)currentIndex {
    NSArray<SGKaraokeLine *> *lines = SGKaraokeLinesForTrack(SGKaraokePlayingTrack());
    if (lines != _source) {
        _source = lines;
        _ordered = lines ? SGKaraokeInTimeOrder(lines) : nil;
        _timed = lines && SGKaraokeLinesTiming(lines) != SGKaraokeTimingNone;
    }
    if (!_timed) return NSNotFound;
    NSInteger ms = SGKaraokePositionMs();
    if (ms < 0) return NSNotFound;
    NSInteger index = SGKaraokeLeadLine(_ordered, ms - SGKaraokeDelayMs());
    return index < 0 ? NSNotFound : index;
}

- (CGFloat)textWidth {
    return CGRectGetWidth(self.slot);
}

- (void)showLine:(BOOL)shown {
    if (shown == _shown) return;
    _shown = shown;
    self.userInteractionEnabled = shown;
    self.accessibilityElementsHidden = !shown;
    if (_overClip) SGRPlayerMotionLineMoved();
    SGRAnimate(shown ? SGRMotionFade : SGRMotionRespond, ^{ self.alpha = shown ? 1 : 0; }, nil);
}

- (void)tick {
    if (!_running || !SGViewForegroundActive(self)) return;
    [self watchCovers:SGRPlayerCoverList()];
    _obscured = SGRPlayerPageOpen() || (_covers && _covers.alpha <= 0.01);
    if (_obscured) {
        [_timer invalidate];
        _timer = nil;
        _armed = NO;
        [self showLine:NO];
        return;
    }
    NSArray<SGKaraokeLine *> *before = _source;
    NSInteger index = [self currentIndex];
    if (index != _index || _source != before) {
        _index = index;
        NSString *text = index == NSNotFound ? nil
            : [SGKaraokeLineText(_ordered[(NSUInteger)index]) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        _text = text.length ? text : nil;
        _portions = nil;
        self.accessibilityLabel = _text;
    }
    // The portion of the line the label has room for, measured once for the line, the width and the font.
    SGKaraokeLine *line = _index == NSNotFound ? nil : _ordered[(NSUInteger)_index];
    if (line && (!_portions || _portionWidth != [self textWidth])) {
        _portionWidth = [self textWidth];
        _portions = SGRLyricPortionsInRows(line, _portionWidth, [self font], _label.numberOfLines);
    }
    SGRLyricPortion *following = nil;
    if (_portions.count) {
        // The portion holding the position, which is the first for a line just begun and after a seek back into it.
        NSUInteger at = (NSUInteger)SGRLyricPortionAt(_portions, SGKaraokePositionMs() - SGKaraokeDelayMs());
        SGRLyricPortion *shown = _portions[at];
        if (at + 1 < _portions.count) following = _portions[at + 1];
        [self showText:shown.text scale:shown.scale];
    } else if (line && _text) [self showText:_text scale:1];
    // Its translation, read again every update, so one that arrives mid-line shows at once. With no line the last one
    // stays, as the line's own text does, for the fade out.
    BOOL translations = SGFlag(SGRKeyLyricsTranslation, NO);
    if (translations && _source) [self restoreTranslations];
    if (line) {
        NSString *translation = SGRPlayerLineTranslation(line, translations);
        if (translation != _translation && ![translation isEqualToString:_translation]) [self showTranslation:translation];
    }
    // Spotify's own preview can come up with no pass of a view this file hooks (its cover cell unhidden as the song
    // changes), so every update looks again: while the line takes its place it is hidden again, else the line stands
    // down by its next portion at the latest. The layout gives the room back once the preview goes.
    if (objc_getAssociatedObject(self.superview, &kLineKey) == self) placeLine();
    [self showLine:_fits && _text];
    _refreshAfterQueue = NO;
    NSInteger position = SGKaraokePositionMs(), delay = SGKaraokeDelayMs();
    double rate = [self rate];
    // A hidden slot has no deadline. A visible slot before the first line does, even though its label is clear.
    BOOL future = _index == NSNotFound || _index + 1 < (NSInteger)_ordered.count || following != nil;
    if (_fits && _timed && position >= 0 && rate > 0 && future) {
        // Placement can straddle the boundary. Catch up to words not yet drawn instead of waiting past them.
        SGRLyricWait next = following && following.start <= position - delay ? (SGRLyricWait){SGRLyricMinWait, 0}
            : SGRLyricLineWaitInRows(_ordered, position, delay, [self textWidth], [self font], rate, _label.numberOfLines);
        [self armTimer:next];
    } else {
        [_timer invalidate];
        _timer = nil;
        _armedMs = position;
        _armedAt = CFAbsoluteTimeGetCurrent();
        _armedRate = rate;
        _armed = position >= 0;
    }
}

// A new line, or a new portion of it, crosses over the one before; one coming while the line is out of sight is set
// at once. With no line the last one stays in the label for the fade out.
- (void)showText:(NSString *)text scale:(CGFloat)scale {
    UIFont *font = SGRLyricFontAtScale([self font], scale);
    if (!text) return;
    NSDictionary *attributes = @{NSFontAttributeName:font};
    if (text.length && [text isEqual:_label.text] && _label.attributedText.length &&
        [[_label.attributedText attribute:NSFontAttributeName atIndex:0 effectiveRange:nil] isEqual:font] &&
        [_label.font isEqual:font]) return;
    _label.font = font;
    UILabel *label = _label;
    [self setNeedsLayout];
    NSAttributedString *styled = [[NSAttributedString alloc] initWithString:text attributes:attributes];
    if (!_shown || _refreshAfterQueue || [label.text isEqual:text]) label.attributedText = styled;
    else [UIView transitionWithView:label duration:SGRCrossfade
                       options:UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionAllowUserInteraction
                    animations:^{ label.attributedText = styled; } completion:nil];
    _fits = [self place];
}

// A new translation crosses over the one under the line, or comes in with its place; none fades the last one out.
// The pair settles into its place with a layout spring, at once under Reduce Motion, where only the fade is kept.
- (void)showTranslation:(NSString *)translation {
    BOOL crossing = _shown && !_refreshAfterQueue && _translationShown && translation;
    _translation = translation;
    [self setNeedsLayout];
    UILabel *label = _translationLabel;
    if (crossing) {
        [UIView transitionWithView:label duration:SGRCrossfade
                           options:UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionAllowUserInteraction
                        animations:^{ label.text = translation; } completion:nil];
    } else if (translation) {
        label.text = translation;
    }
    if (!_shown) {
        [self place];
        return;
    }
    SGRAnimate(SGRMotionLayout, ^{
        [self place];
        [self layoutIfNeeded];
    }, nil);
}

@end
