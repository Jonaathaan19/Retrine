// While the clip plays, the foot takes its colors from the clip's frames. The output is on the item the player has
// now (the looper swaps items, and an output belongs to one at a time).
- (void)startLive {
    if (_liveTimer) return;
    __weak SGRPlayerMotionView *weakSelf = self;
    _liveTimer = [NSTimer timerWithTimeInterval:kLiveEvery repeats:YES block:^(NSTimer *timer) { [weakSelf liveTick]; }];
    [NSRunLoop.mainRunLoop addTimer:_liveTimer forMode:NSRunLoopCommonModes];
}

- (void)stopLive {
    [_liveTimer invalidate];
    _liveTimer = nil;
}

// Also lets the item go of the output, for a player that is being replaced or a view that is going.
- (void)dropLive {
    [self stopLive];
    [_liveItem removeOutput:_liveOutput];
    _liveItem = nil;
}

- (void)liveTick {
    AVPlayerItem *item = _player.currentItem;
    if (_inCover || !item || !_veilRow || !self.window) return;
    if (!_liveOutput) {
        _liveOutput = [[AVPlayerItemVideoOutput alloc] initWithPixelBufferAttributes:@{(id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA)}];
    }
    if (item != _liveItem) {
        [_liveItem removeOutput:_liveOutput];
        _liveItem = nil;
        if (![item.outputs containsObject:_liveOutput]) [item addOutput:_liveOutput];
        _liveItem = item;
    }
    CMTime time = [_liveOutput itemTimeForHostTime:CACurrentMediaTime()];
    if (![_liveOutput hasNewPixelBufferForItemTime:time]) return;
    CVPixelBufferRef buffer = [_liveOutput copyPixelBufferForItemTime:time itemTimeForDisplay:NULL];
    if (!buffer) return;
    float now[kVeilSamples * 3], shown[kVeilSamples * 3];
    BOOL read = liveRow(buffer, now);
    CVPixelBufferRelease(buffer);
    if (!read || _veilRow.length != sizeof shown) return;
    memcpy(shown, _veilRow.bytes, sizeof shown);
    for (int i = 0; i < kVeilSamples * 3; i++) shown[i] += (now[i] - shown[i]) * kLiveFollow;
    _veilRow = [NSData dataWithBytes:shown length:sizeof shown];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _foot.colors = footColorsOf(_veilRow);
    [self redrawVeil];
    [CATransaction commit];
}

// The picture under the video, or the whole of a still, and the share of the width the view draws it tall.
- (void)takePicture:(UIImage *)picture aspect:(CGFloat)aspect {
    _aspect = aspect;
    _foot.colors = footColors(picture.CGImage);
    _veilRow = veilRow(picture.CGImage);
    _veilFor = CGRectZero;
    _still.contents = (__bridge id)picture.CGImage;
    _softPicture.contents = _still.contents;
    [self setNeedsLayout];
}

- (void)showStill:(UIImage *)cover {
    [self takePicture:cover aspect:MAX(cover.size.height / cover.size.width, kStillLeastAspect)];
    _scrim.hidden = NO;
    [self measurePoster:cover];
}

- (void)playFile:(NSURL *)file poster:(UIImage *)poster {
    CGFloat aspect = poster.size.height / poster.size.width;
    if (!_inCover && aspect <= kSquareAspect) aspect = kStillLeastAspect;
    [self takePicture:poster aspect:aspect];
    _file = file;
    SGRPlayerMotionRecoveryBegin(&_recovery);
    [self build];
    [self updateMotion];
    if (_inCover) {
        // The cover's own picture: nothing over it to keep readable, and nothing under it to fade into.
        _still.mask = nil;
        _foot.hidden = _dim.hidden = _deepen.hidden = _seamBlur.hidden = _soft.hidden = _adjust.hidden = _adjustLift.hidden = YES;
        return;
    }
    [self measure:file poster:poster];
}

// A player and a looper over the clip's own file. The looper hands the player its own copies of the item, so
// the item is watched where the player takes it: an item that fails says so, and so does a looper that cannot
// go on. What they watch goes before another is made, so an observer never outlives the object it was put on.
- (void)build {
    [self unwatch];
    [self dropLive];
    [_player pause];
    [_looper disableLooping];
    _clip.player = nil;
    _softClip.player = nil;
    _player = [AVQueuePlayer new];
    _player.muted = YES;
    _player.preventsDisplaySleepDuringVideoPlayback = NO;
    [_player addObserver:self forKeyPath:@"currentItem" options:NSKeyValueObservingOptionInitial | NSKeyValueObservingOptionNew
                 context:&SGRPlayerMotionPlayerContext];
    [_player addObserver:self forKeyPath:@"timeControlStatus" options:0 context:&SGRPlayerMotionPlayerContext];
    _playerWatched = YES;
    _looper = [AVPlayerLooper playerLooperWithPlayer:_player templateItem:[AVPlayerItem playerItemWithURL:_file]];
    [_looper addObserver:self forKeyPath:@"status" options:0 context:&SGRPlayerMotionLooperContext];
    _looperWatched = YES;
    _clip.player = _player;
    [self setNeedsLayout];
    // The layer's readiness belongs to the item it has now, and goes back to NO for every one the looper swaps
    // in: what is kept is that this clip drew a frame at all, not that this item has.
    [_clip addObserver:self forKeyPath:@"readyForDisplay" options:NSKeyValueObservingOptionInitial | NSKeyValueObservingOptionNew
               context:&SGRPlayerMotionDrewContext];
    _drawWatched = YES;
    // A looper made over a file it cannot read is failed before KVO reports anything; the item it hands the
    // player the same way, which `watchItem` reads where the player takes it.
    if (_looper.status == AVPlayerLooperStatusFailed) [self recover];
}

// Every observer this view added, taken off the object it was added to, and only those.
- (void)unwatch {
    if (_watchedItem) {
        [_watchedItem removeObserver:self forKeyPath:@"status" context:&SGRPlayerMotionItemContext];
        _watchedItem = nil;
    }
    if (_drawWatched) {
        [_clip removeObserver:self forKeyPath:@"readyForDisplay" context:&SGRPlayerMotionDrewContext];
        _drawWatched = NO;
    }
    if (_playerWatched) {
        [_player removeObserver:self forKeyPath:@"currentItem" context:&SGRPlayerMotionPlayerContext];
        [_player removeObserver:self forKeyPath:@"timeControlStatus" context:&SGRPlayerMotionPlayerContext];
        _playerWatched = NO;
    }
    if (_looperWatched) {
        [_looper removeObserver:self forKeyPath:@"status" context:&SGRPlayerMotionLooperContext];
        _looperWatched = NO;
    }
}

// The player changed item: watch the one it has now, and let go of the one it had.
- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    if (context != &SGRPlayerMotionPlayerContext && context != &SGRPlayerMotionItemContext
        && context != &SGRPlayerMotionLooperContext && context != &SGRPlayerMotionDrewContext) {
        [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
        return;
    }
    // AVFoundation reports these on a queue of its own, and the item a player hands over is read where it is
    // watched: all of it on main, where the clip's own state lives.
    __weak SGRPlayerMotionView *weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf mediaChanged:object context:context]; });
}

// What changed, with the object it changed on: one of the player's, its item's, the looper's or the layer's.
// Whoever reports it must still be the one this view plays with, so a callback from a player that a rebuild
// replaced says nothing about the new one.
- (void)mediaChanged:(id)object context:(void *)context {
    if (_stopped) return;
    if (context == &SGRPlayerMotionPlayerContext) {
        if (object != _player) return;
        [self watchItem:_player.currentItem];
        [self updateInkMotion];
    } else if (context == &SGRPlayerMotionItemContext) {
        if (object == _watchedItem && _watchedItem.status == AVPlayerItemStatusFailed) [self recover];
    } else if (context == &SGRPlayerMotionDrewContext) {
        // One decoded frame, on this player or an earlier one, stays this clip's. Read from the layer rather than
        // the change, so a swap that has already taken readiness away since does not lose it.
        if (object == _clip) {
            SGRPlayerMotionRecoverySaw(&_recovery, _clip.readyForDisplay);
            [self updateInkMotion];
            if (self == sg_motion) SGRBackdropInkFollow(0);
        }
    } else {
        if (object == _looper && _looper.status == AVPlayerLooperStatusFailed) [self recover];
    }
}

- (void)watchItem:(AVPlayerItem *)item {
    if (item == _watchedItem) return;
    if (_watchedItem) [_watchedItem removeObserver:self forKeyPath:@"status" context:&SGRPlayerMotionItemContext];
    _watchedItem = item;
    if (!item) return;
    [item addObserver:self forKeyPath:@"status" options:0 context:&SGRPlayerMotionItemContext];
    // A player can hand over an item that is failed already, which KVO does not report again.
    if (item.status == AVPlayerItemStatusFailed) [self recover];
}

// A failure of what the clip plays with, answered on the next pass, where the item and the looper are read
// again: a track replaced or a pause in between is seen there, so a clip that left, or one that may not play,
// is left alone. A clip that never drew a frame is the opening count's, kGiveUp, and a rebuild would only start
// that count over, so only one that has drawn is played again (`_recovery.drew`, kept across item swaps).
- (void)recover {
    // One answer at a time: the item and the looper both failing is one pass to read them.
    if (_checking || _recovery.over) return;
    _checking = YES;
    __weak SGRPlayerMotionView *weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf answerFailure]; });
}

// The pass that answers a failure: rebuild from the same file, give up when the rebuilds are spent (the owner
// then takes the clip away, so the poster or the Fluid field shows), or nothing where the clip may not play.
// The item and the looper are read here, so an answer is only for what is failed now, and a rebuild that has
// already made a healthy player is not rebuilt again.
- (void)answerFailure {
    _checking = NO;
    if (_recovery.over) return;
    if (_watchedItem.status != AVPlayerItemStatusFailed && _looper.status != AVPlayerLooperStatusFailed) return;
    // A frame that drew since the pass was queued is the clip's too, before the policy is asked.
    SGRPlayerMotionRecoverySaw(&_recovery, _clip.readyForDisplay);
    switch (SGRPlayerMotionRecoveryRuns(&_recovery, [self mayPlay])) {
        case SGRPlayerMotionRecoveryNothing:
            return;
        case SGRPlayerMotionRecoveryGiveUp:
            SGLog(@"redesign player: animated artwork %@ failed %lu times, given up", _file.lastPathComponent, (unsigned long)kRebuildsMost);
            if (self.gaveUp) self.gaveUp(@"its item or its looper kept failing");
            return;
        case SGRPlayerMotionRecoveryRebuild:
            SGLog(@"redesign player: animated artwork %@ failed, played again (%lu of %lu)", _file.lastPathComponent,
                  (unsigned long)_recovery.rebuilds, (unsigned long)kRebuildsMost);
            [self build];
            [self updateMotion];
            return;
    }
}
