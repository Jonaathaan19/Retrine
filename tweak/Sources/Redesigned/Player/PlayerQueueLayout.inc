// Where the list rests: the player's thumbnail and title over the toggles at its top, History above, out of sight.
- (CGFloat)restOffset {
    UITableView *table = self.tableView;
    NSUInteger controls = [self controlsSection];
    if (controls == NSNotFound) return -table.adjustedContentInset.top;
    return CGRectGetMinY([table rectForSection:(NSInteger)controls]) - table.adjustedContentInset.top;
}

- (NSString *)placementKey:(SPTPlayerTrack *)track {
    return [NSString stringWithFormat:@"%@\t%.1f", SGURIString(track.URI) ?: @"", self.headHeight];
}

// The Music app's list opens at rest, and goes back to it for each new song while nobody is scrolling it. The rows
// under the toggles always reach the bottom of the list, so the rest can be scrolled to however few songs are left.
- (void)placeAtUpcomingForcingLayout:(BOOL)forceLayout {
    if (!_musicStyle || !self.isViewLoaded || _reordering) return;
    UITableView *table = self.tableView;
    if (table.bounds.size.height < 1) return;
    // Gliding back to rest already (returnToRest): a layout pass meanwhile does not jump it there.
    if (_returning) {
        [self reportScroll];
        return;
    }
    if (forceLayout) [table layoutIfNeeded];
    NSUInteger controls = [self controlsSection];
    CGFloat below = controls == NSNotFound ? 0 : table.contentSize.height - CGRectGetMinY([table rectForSection:(NSInteger)controls]);
    CGFloat room = MAX(0, table.bounds.size.height - table.adjustedContentInset.top - below);
    if (fabs(table.contentInset.bottom - room) > 0.5) {
        UIEdgeInsets inset = table.contentInset;
        inset.bottom = room;
        table.contentInset = inset;
    }
    NSString *track = [self placementKey:_current];
    if ([_placedFor isEqualToString:track] || table.tracking || table.dragging || table.decelerating) {
        if (_anchorKey) {
            SGLog(@"redesign queue: not placed (%@), the anchor is dropped; offset %.0f, rest %.0f",
                  [_placedFor isEqualToString:track] ? @"already placed for this song" : @"a finger is on the list", table.contentOffset.y, [self restOffset]);
        }
        _anchorKey = nil;
        _pickedSnap = nil;
        _skippedSnaps = nil;
        _skippedFrames = nil;
        [self reportScroll];
        return;
    }
    _placedFor = track;
    CGFloat rest = [self restOffset];
    SGLog(@"redesign queue: placing for %@ head %.0f; anchor %@; offset %.0f, rest %.0f", SGURIString(_current.URI), self.headHeight,
          _anchorKey ? @"set" : @"none", table.contentOffset.y, rest);
    // A new song is playing: how far the song after it stood below where it stands at rest. The list itself goes to rest
    // at once, so nothing that follows its offset (the thumbnail, the title, the toggles) moves; the rows slide instead.
    CGFloat slide = 0;
    if (_anchorKey) {
        NSIndexPath *path = [self pathOfKey:_anchorKey];
        if (path) slide = _anchorY - (CGRectGetMinY([table rectForRowAtIndexPath:path]) - rest);
        _anchorKey = nil;
    }
    table.contentOffset = CGPointMake(0, rest);
    [self reportScroll];
    [self slideRowsBy:slide forcingLayout:forceLayout];
    [self carryOffSkippedBy:slide];
    [self risePicked];
}

// The songs skipped by a pick, gone from the list once the song picked plays: their rows' pictures move up with the
// rows after them (by `slide`, the rows' own slide) and fade, cut off where the songs to come begin, as rows scrolled
// under it would be. Without it they vanished at once and the rows after them came up through an empty space.
// Not under Reduce Motion.
- (void)carryOffSkippedBy:(CGFloat)slide {
    NSArray<UIView *> *snaps = _skippedSnaps;
    NSArray<NSValue *> *frames = _skippedFrames;
    _skippedSnaps = nil;
    _skippedFrames = nil;
    UITableView *table = self.tableView;
    if (!snaps.count || snaps.count != frames.count || !table.window || SGRReduceMotion()) return;
    CGFloat offset = table.contentOffset.y, top = CGFLOAT_MAX;
    for (NSValue *frame in frames) top = MIN(top, CGRectGetMinY(frame.CGRectValue));
    top = MAX(top, _cut);
    UIView *clip = [[UIView alloc] initWithFrame:CGRectMake(0, offset + top, table.bounds.size.width, MAX(0, table.bounds.size.height - top))];
    clip.clipsToBounds = YES;
    clip.userInteractionEnabled = NO;
    // With the song picked rising (risePicked): over the rows, under what is held at the top.
    clip.layer.zPosition = 50;
    [table addSubview:clip];
    for (NSUInteger i = 0; i < snaps.count; i++) {
        UIView *snap = snaps[i];
        snap.userInteractionEnabled = NO;
        snap.frame = CGRectOffset(frames[i].CGRectValue, 0, -top);
        [clip addSubview:snap];
    }
    CGFloat rise = slide > 0.5 && slide <= table.bounds.size.height ? slide : 0;
    SGRAnimate(SGRMotionLayout, ^{
        for (UIView *snap in snaps) {
            snap.transform = CGAffineTransformMakeTranslation(0, -rise);
            snap.alpha = 0;
        }
    }, ^(BOOL finished) {
        [clip removeFromSuperview];
    });
}

// The new song's row, gone from the list once it plays, carried on from where it stood up into the room at the top where
// the player's thumbnail and title stand, fading as it goes and passing under the toggles, while the rows after it
// slide up into its place (slideRowsBy:): the song picked is seen going up to the top, not only its title changing
// over the list. Only for a row that was on screen; not under Reduce Motion.
- (void)risePicked {
    UIView *snap = _pickedSnap;
    CGRect frame = _pickedFrame;
    _pickedSnap = nil;
    UITableView *table = self.tableView;
    if (!snap || !table.window || SGRReduceMotion()) return;
    CGFloat offset = table.contentOffset.y;
    snap.userInteractionEnabled = NO;
    snap.frame = CGRectOffset(frame, 0, offset);
    // Under what is held at the top (kPinZ, 100), over the rows.
    snap.layer.zPosition = 50;
    [table addSubview:snap];
    CGFloat top = offset + MAX(0, (self.headHeight - frame.size.height) / 2);
    SGRAnimate(SGRMotionLayout, ^{
        snap.frame = (CGRect){CGPointMake(frame.origin.x, top), frame.size};
        snap.alpha = 0;
    }, ^(BOOL finished) {
        [snap removeFromSuperview];
    });
}

// The slide's length, SGRMotionLayout's (Kit/SGRTokens.m).
static const CFTimeInterval kSlideDuration = 0.45;

// The rows and headings shown, drawn `delta` lower than they are and moved up to where they are: a new song's following
// ones rising to the top of the list. Only transforms, so the list's offset stays at rest. The player's state and its
// queue report one after the other and each reloads the rows: one that comes while the slide is on its way, with nothing
// new to slide, takes the rest of the distance up from where the rows it replaces stood on screen (_slideRemaining, read
// before the reload; the spring is far ahead of a straight line, which drew the rows back down and slid them up twice).
// Not under Reduce Motion.
- (void)slideRowsBy:(CGFloat)delta forcingLayout:(BOOL)forceLayout {
    UITableView *table = self.tableView;
    CFTimeInterval now = CACurrentMediaTime();
    CGFloat remaining = _slideRemaining;
    _slideRemaining = 0;
    if (delta < 0.5 && remaining > 0.5) delta = remaining;
    _slideDelta = 0;
    if (delta < 0.5 || delta > table.bounds.size.height || !table.window || SGRReduceMotion()) return;
    _slideDelta = delta;
    _slideStart = now;
    if (forceLayout) [table layoutIfNeeded];
    NSMutableArray<UIView *> *moving = [NSMutableArray arrayWithArray:table.visibleCells];
    // A heading standing at the top under the toggles stays where it is, as the Music app pins it there (its layout's
    // boundary items, setPinToVisibleBounds:): it slid up from below with the rows, so Continue Playing seemed to come
    // with the songs rather than hold its place. Headings further down the list move with their rows.
    NSUInteger controls = [self controlsSection];
    CGFloat fixedBottom = self.headHeight + kMusicControlsHeight + kMusicControlsBelow + 0.5;
    for (NSInteger s = 0; s < table.numberOfSections; s++) {
        UIView *head = [table headerViewForSection:s];
        if (!head || (NSUInteger)s == controls) continue;
        if (_musicStyle && CGRectGetMinY([table rectForHeaderInSection:s]) - table.contentOffset.y <= fixedBottom) continue;
        [moving addObject:head];
    }
    CGAffineTransform from = CGAffineTransformMakeTranslation(0, delta);
    for (UIView *view in moving) view.transform = from;
    SGRAnimate(SGRMotionLayout, ^{
        for (UIView *view in moving) view.transform = CGAffineTransformIdentity;
    }, nil);
}

// How far below their places the rows of a slide on its way stand on screen now (their presentation), 0 with none.
- (CGFloat)slideOnScreen {
    if (_slideDelta <= 0 || CACurrentMediaTime() - _slideStart > kSlideDuration) return 0;
    CGFloat most = 0;
    for (UITableViewCell *cell in self.tableView.visibleCells) {
        CALayer *shown = cell.layer.presentationLayer;
        if (shown) most = MAX(most, (CGFloat)shown.transform.m42);
    }
    return most;
}

- (void)goToRest {
    if (self.isViewLoaded) [self updateHistoryVisibility];
    SGLog(@"redesign queue: the page asks the list back to rest (the room over the toggles is %.0f); offset %.0f, rest %.0f",
          self.headHeight, self.isViewLoaded ? self.tableView.contentOffset.y : 0, self.isViewLoaded ? [self restOffset] : 0);
    _placedFor = nil;
    [self placeAtUpcomingForcingLayout:YES];
}

- (void)reportScroll {
    if (!_musicStyle || !self.isViewLoaded) return;
    [self placePins];
    // To the pixel: the thumbnail and the title ride on it with the rows, which the list moves by the pixel. Whole points
    // stepped them against the rows (three pixels at a time on a 3x screen), which read as a lower frame rate.
    CGFloat pixels = self.tableView.traitCollection.displayScale ?: UIScreen.mainScreen.scale;
    if (self.scrolled) self.scrolled(round((self.tableView.contentOffset.y - [self restOffset]) * pixels) / pixels);
}

// The rows' fade into what is held at the top: they are gone this far over its bottom edge.
static const CGFloat kPinFade = 8;

static void clearCut(UIView *view) {
    if ([view.layer.mask isKindOfClass:SGRQueueCutMask.class]) view.layer.mask = nil;
}

// Hides the part of `view` (a row or a heading of the list) over `cut`, in the list's visible frame, fading over
// kPinFade; the whole view again for a cut of 0.
static void cutUnder(UIView *view, UITableView *table, CGFloat cut) {
    CGFloat top = CGRectGetMinY([table convertRect:view.bounds fromView:view]) - table.contentOffset.y;
    CGFloat hidden = cut - top;
    if (cut <= 0 || hidden <= -kPinFade) {
        clearCut(view);
        return;
    }
    CGFloat height = MAX(1, view.bounds.size.height);
    if (view.layer.mask && ![view.layer.mask isKindOfClass:SGRQueueCutMask.class]) return;
    SGRQueueCutMask *mask = (SGRQueueCutMask *)view.layer.mask;
    if (!mask) {
        mask = [SGRQueueCutMask layer];
        mask.colors = @[(id)UIColor.clearColor.CGColor, (id)UIColor.blackColor.CGColor];
        view.layer.mask = mask;
    }
    CGRect bounds = view.bounds;
    if (!CGRectEqualToRect(mask.frame, bounds)) mask.frame = bounds;
    CGFloat start = MAX(0, MIN(1, (hidden - kPinFade) / height));
    CGFloat end = MAX(0, MIN(1, hidden / height));
    if (!mask.hasCut || mask.cutStart != start || mask.cutEnd != end) {
        mask.cutStart = start;
        mask.cutEnd = end;
        mask.hasCut = YES;
        mask.locations = @[@(start), @(end)];
    }
}

// What is held at the top stands over the rows whatever order the list adds them in.
static const CGFloat kPinZ = 100;

// The toggles and the heading held at the top, as the Music app's layout pins them (see `controls`): placed after every
// move of the list, the rows under them hidden as they pass.
- (void)placePins {
    UITableView *table = self.tableView;
    UIView *controls = self.controls;
    NSUInteger section = [self controlsSection];
    if (!controls || section == NSNotFound || (NSInteger)section >= table.numberOfSections) {
        controls.hidden = YES;
        _pinnedHeading.hidden = YES;
        return;
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    CGFloat offset = table.contentOffset.y, width = table.bounds.size.width;
    // Where the toggles stand in the list, under the room the thumbnail and title stand in; once the list has carried
    // them to its top, held there.
    CGFloat natural = CGRectGetMinY([table rectForSection:(NSInteger)section]) + self.headHeight - offset;
    BOOL pinned = natural < 0;
    if (controls.superview != table) {
        [table addSubview:controls];
        controls.layer.zPosition = kPinZ;
    }
    controls.hidden = NO;
    controls.frame = CGRectMake(SGRPlayerSideMargin, offset + MAX(0, natural), MAX(0, width - 2 * SGRPlayerSideMargin), kMusicControlsHeight);
    CGFloat cut = 0, bottom = kMusicControlsHeight + kMusicControlsBelow;
    NSInteger held = NSNotFound;
    CGFloat heldY = 0, heldHeight = 0;
    if (pinned) {
        cut = bottom;
        // The heading held is the last one to have reached the toggles while its section still reaches under them; the
        // next one coming up pushes it out as its section ends.
        for (NSInteger s = (NSInteger)section + 1; s < table.numberOfSections; s++) {
            if (![self groupAt:s].tracks.count) continue;
            CGRect head = [table rectForHeaderInSection:s];
            if (CGRectGetMinY(head) - offset > bottom + 0.5) break;
            CGFloat end = CGRectGetMaxY([table rectForSection:s]) - offset;
            if (end <= bottom + 0.5) continue;
            held = s;
            heldHeight = head.size.height;
            heldY = MIN(bottom, end - heldHeight);
        }
        if (held != NSNotFound) cut = MAX(bottom, heldY + heldHeight);
    } else {
        // History pulled down: its heading (History and Clear) is held at the list's top while its songs pass under
        // it, as the Music app pins its headings, and leaves with History's end.
        for (NSInteger s = 0; s < (NSInteger)section; s++) {
            SGRQueueGroup *group = [self groupAt:s];
            if (!group.history || !group.tracks.count) continue;
            CGRect head = [table rectForHeaderInSection:s];
            if (CGRectGetMinY(head) - offset >= 0) break;
            CGFloat end = CGRectGetMaxY([table rectForSection:s]) - offset;
            if (end <= 0.5) continue;
            held = s;
            heldHeight = head.size.height;
            heldY = MIN(0, end - heldHeight);
            cut = MAX(0, heldY + heldHeight);
        }
    }
    // The held heading, set again only when it stands for another section or the list changed under it.
    if (held != NSNotFound) {
        BOOL headingNeedsLayout = NO;
        if (!_pinnedHeading) {
            _pinnedHeading = [[SGRQueueMusicHeader alloc] initWithReuseIdentifier:nil];
            _pinnedHeading.layer.zPosition = kPinZ;
            headingNeedsLayout = YES;
        }
        if (_pinnedSection != held) {
            _pinnedSection = held;
            [self configureHeading:_pinnedHeading section:held];
            headingNeedsLayout = YES;
        }
        if (_pinnedHeading.superview != table) {
            [table addSubview:_pinnedHeading];
            headingNeedsLayout = YES;
        }
        if (_pinnedHeading.hidden) {
            _pinnedHeading.hidden = NO;
            headingNeedsLayout = YES;
        }
        CGRect frame = CGRectMake(0, offset + heldY, width, heldHeight);
        BOOL sizeChanged = !CGSizeEqualToSize(_pinnedHeading.bounds.size, frame.size);
        if (!CGRectEqualToRect(_pinnedHeading.frame, frame)) _pinnedHeading.frame = frame;
        if (headingNeedsLayout || sizeChanged || [_pinnedHeading.layer needsLayout]) [_pinnedHeading layoutIfNeeded];
    } else {
        _pinnedHeading.hidden = YES;
    }
    _heldSection = held;
    _cut = cut;
    // The rows and headings in the list: hidden under what is held, the held section's own heading entirely while the
    // held one stands in for it.
    for (UITableViewCell *cell in table.visibleCells) {
        if (cell != _lifted) cutUnder(cell, table, cut);
    }
    for (NSInteger s = 0; s < table.numberOfSections; s++) {
        UIView *head = [table headerViewForSection:s];
        if (head) [self showHeading:head section:s];
    }
    // zPosition draws them over the rows, but a touch goes by the order of the list's subviews, where it adds rows as
    // they come: brought to the front so a tap on a toggle never reaches the row under it.
    // Both must be over every row: with the toggles last and the held heading behind rows the list added since, a tap on
    // History's Clear went to the row under it (Clear did nothing, or played that song).
    NSArray<UIView *> *subviews = table.subviews;
    BOOL heldShown = _pinnedHeading.superview == table && !_pinnedHeading.hidden;
    NSUInteger count = subviews.count;
    BOOL ordered = heldShown ? count >= 2 && subviews[count - 1] == _pinnedHeading && subviews[count - 2] == controls
                             : subviews.lastObject == controls;
    if (!ordered && !_reordering) {
        [table bringSubviewToFront:controls];
        if (heldShown) [table bringSubviewToFront:_pinnedHeading];
    }
    [CATransaction commit];
}

- (void)showHeading:(UIView *)head section:(NSInteger)section {
    CGFloat alpha = section == _heldSection ? 0 : 1;
    if (head.alpha != alpha) head.alpha = alpha;
    cutUnder(head, self.tableView, _cut);
}

- (void)tableView:(UITableView *)table willDisplayHeaderView:(UIView *)view forSection:(NSInteger)section {
    if (_musicStyle) [self showHeading:view section:section];
}

// The list's offsets as the Music app's are, from the top of its content: History above, the rest R where the songs to
// come begin, and History opened as far as one screen of it (R less the list's height, or the
// very top when History is shorter).
- (CGFloat)leastOffset {
    return -self.tableView.adjustedContentInset.top;
}

- (void)restoreOffsetY:(CGFloat)y {
    UITableView *table = self.tableView;
    CGFloat maxY = table.contentSize.height + table.adjustedContentInset.bottom - table.bounds.size.height;
    y = MAX([self leastOffset], MIN(maxY, y));
    if (table.contentOffset.y != y) table.contentOffset = CGPointMake(table.contentOffset.x, y);
}

- (CGFloat)historyOpenOffset {
    CGFloat least = [self leastOffset], rest = [self restOffset];
    return least + MAX(0, (rest - least) - self.tableView.bounds.size.height);
}

// The Music app ticks once a pull has gone kSnapDistance from where it would settle back to.
static const CGFloat kSnapDistance = 200;

// A glide back to rest (returnToRest) has ended, or a finger took the list over: what Spotify reported meanwhile is shown.
- (void)endReturning {
    if (!_returning) return;
    _returning = NO;
    [self applyHeldTracks];
}

- (void)applyHeldTracks {
    NSArray *held = _heldShow;
    _heldShow = nil;
    if (!held) return;
    id (^value)(id) = ^id(id object) { return object == NSNull.null ? nil : object; };
    [self showTracks:value(held[0]) past:value(held[1]) current:value(held[2]) dj:value(held[3])];
}

- (void)scrollViewDidEndScrollingAnimation:(UIScrollView *)scrollView {
    [self endReturning];
}

// History's song picked: the list glides down to rest, carrying the thumbnail, the title and the toggles back into view
// (reportScroll follows every step of the move). At once under Reduce Motion.
- (void)returnToRest {
    UITableView *table = self.tableView;
    CGFloat rest = [self restOffset];
    if (fabs(table.contentOffset.y - rest) < 0.5) return;
    if (!table.window || SGRReduceMotion()) {
        table.contentOffset = CGPointMake(0, rest);
        [self reportScroll];
        return;
    }
    _returning = YES;
    [table setContentOffset:CGPointMake(0, rest) animated:YES];
    // Should UIKit not report the move's end, the reports held are not held for good.
    NSUInteger generation = ++_returnGeneration;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        typeof(self) self = weakSelf;
        if (self && self->_returnGeneration == generation) [self endReturning];
    });
}

- (void)scrollViewWillBeginDragging:(UIScrollView *)scrollView {
    if (!_musicStyle) return;
    [self endReturning];
    _dragStart = scrollView.contentOffset.y;
    if (!_feedback) _feedback = [UIImpactFeedbackGenerator new];
    [_feedback prepare];
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    [self reportScroll];
    if (!_musicStyle || !scrollView.tracking) return;
    CGFloat rest = [self restOffset], y = scrollView.contentOffset.y;
    CGFloat pull = _dragStart >= rest ? rest - y : y - [self historyOpenOffset];
    if (pull < kSnapDistance) _hapticArmed = YES;
    else if (_hapticArmed) {
        [_feedback impactOccurred];
        _hapticArmed = NO;
    }
}

// Where a drag lets go, as the Music app decides it: from rest, a flick
// toward History opens it while the list is above rest; from History, a flick back that would reach rest closes it.
// Without a flick, a pull of kSnapDistance switches, a shorter one goes back. A stop inside the room the playing song's
// thumbnail and title stand in goes on past it, and any target moved settles fast.
- (void)scrollViewWillEndDragging:(UIScrollView *)scrollView withVelocity:(CGPoint)velocity targetContentOffset:(inout CGPoint *)target {
    if (!_musicStyle || !target) return;
    CGFloat rest = [self restOffset], open = [self historyOpenOffset], y = scrollView.contentOffset.y;
    CGFloat height = scrollView.bounds.size.height, start = _dragStart, v = velocity.y;
    CGFloat proposed = target->y, t = proposed;
    BOOL fromRest = start >= rest - 0.5, flicked = fabs(v) > 0.01;
    if (fromRest && flicked && v < 0) {
        if (y <= rest) t = open;
    } else if (!fromRest && flicked && v > 0) {
        if (t + height >= rest) t = rest;
    } else if (y < rest - 0.5 && open < y - 0.5) {
        if (fromRest) t = rest - t >= kSnapDistance ? open : rest;
        else t = y - open >= kSnapDistance ? rest : open;
    }
    CGFloat head = self.headHeight;
    if (head > 0 && t > rest + 0.5 && t < rest + head - 0.5) t = rest + head;
    target->y = t;
    scrollView.decelerationRate = fabs(t - proposed) > 0.5 ? UIScrollViewDecelerationRateFast : UIScrollViewDecelerationRateNormal;
}

- (void)setHeadHeight:(CGFloat)headHeight {
    if (fabs(headHeight - _headHeight) < 0.5) return;
    _headHeight = headHeight;
    if (!self.isViewLoaded || _reordering) return;
    [self.tableView reloadData];
    [self placeAtUpcomingForcingLayout:YES];
}

// The Music app's page with no song to come: the message under the toggles, as the list's footer, so it rides with the
// list and leaves History above it alone. Nothing while a song is to come, or while nothing plays at all.
- (void)placeEmpty {
    UITableView *table = self.tableView;
    BOOL shows = !_tracks.count && _current;
    if (table.backgroundView) table.backgroundView = nil;
    if (!shows) {
        if (table.tableFooterView) table.tableFooterView = nil;
        return;
    }
    UIView *footer = table.tableFooterView;
    if (_empty.superview != footer || !footer) {
        footer = [UIView new];
        footer.backgroundColor = UIColor.clearColor;
        [footer addSubview:_empty];
    }
    UIEdgeInsets margins = table.layoutMargins;
    CGFloat width = table.bounds.size.width, textWidth = MAX(1, width - margins.left - margins.right);
    CGFloat height = ceil([_empty sizeThatFits:CGSizeMake(textWidth, CGFLOAT_MAX)].height);
    CGFloat footerHeight = kMusicHeadTop + height + kMusicHeadBottom;
    _empty.frame = CGRectMake(margins.left, kMusicHeadTop, textWidth, height);
    // UITableView sets the footer's origin below the sections and fits its width. Only its height is ours.
    if (table.tableFooterView != footer || footer.bounds.size.height != footerHeight) {
        footer.frame = (CGRect){footer.frame.origin, CGSizeMake(width, footerHeight)};
        table.tableFooterView = footer;
    }
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (_musicStyle && self.tableView.tableFooterView) [self placeEmpty];
    [self placeAtUpcomingForcingLayout:NO];
}
