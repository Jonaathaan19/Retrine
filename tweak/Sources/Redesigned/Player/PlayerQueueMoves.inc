#pragma mark - moving a song

- (void)tableView:(UITableView *)table didEndDisplayingCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)path {
    ((SGRQueueTrackCell *)cell).motionSheet = nil;
    [SGRExtraCovers() forget:cell];
    ((SGRQueueTrackCell *)cell).currentOccurrence = nil;
    SGRForgetBarsRow(cell, SGRBarsQueue);
}

- (BOOL)tableView:(UITableView *)table canMoveRowAtIndexPath:(NSIndexPath *)path {
    SGRQueueGroup *group = [self groupAt:path.section];
    return _musicStyle && !_returning && group.upcoming && group.tracks.count > 1 && (_optimisticMove || queueEditable(_snapshot, _reportPlayer));
}

// Only rows that move take the table's editing mode: their grip, no indent and no delete button.
- (BOOL)tableView:(UITableView *)table canEditRowAtIndexPath:(NSIndexPath *)path {
    return [self tableView:table canMoveRowAtIndexPath:path];
}

- (UITableViewCellEditingStyle)tableView:(UITableView *)table editingStyleForRowAtIndexPath:(NSIndexPath *)path {
    return UITableViewCellEditingStyleNone;
}

- (BOOL)tableView:(UITableView *)table shouldIndentWhileEditingRowAtIndexPath:(NSIndexPath *)path {
    return NO;
}

// A song stays among its own: songs queued by hand, the album or playlist's, autoplay's. Moved past its section's end,
// it stops at the end.
- (NSIndexPath *)tableView:(UITableView *)table targetIndexPathForMoveFromRowAtIndexPath:(NSIndexPath *)from
       toProposedIndexPath:(NSIndexPath *)proposed {
    if (proposed.section != from.section) {
        NSInteger last = MAX(0, (NSInteger)[self groupAt:from.section].tracks.count - 1);
        proposed = [NSIndexPath indexPathForRow:proposed.section < from.section ? 0 : last inSection:from.section];
    }
    if ([_dragSource isEqual:from]) _dragDestination = proposed;
    return proposed;
}

// UIKit's own calls around a drag (the ones Spotify's queue screen answers), so a report coming in meanwhile does not
// reload the list under the finger.
- (void)tableView:(UITableView *)table willBeginReorderingRowAtIndexPath:(NSIndexPath *)path {
    if (!_musicStyle) return;
    if (_reordering) [self finishReordering:SGRQueueDragReplaced];
    _dragGeneration++;
    SGLog(@"redesign queue: drag %tu begin %ld:%ld", _dragGeneration, (long)path.section, (long)path.row);
    _reordering = YES;
    _dragSource = path;
    _dragSnapshot = _snapshot;
    _dragPlayer = _reportPlayer;
    [self lift:[table cellForRowAtIndexPath:path]];
}

- (void)tableView:(UITableView *)table didEndReorderingRowAtIndexPath:(NSIndexPath *)path {
    [self endReordering:SGRQueueDragEnd atPath:path];
}

- (void)tableView:(UITableView *)table didCancelReorderingRowAtIndexPath:(NSIndexPath *)path {
    [self endReordering:SGRQueueDragCancel atPath:path];
}

// The row a finger moves, drawn as the Music app draws its own while it is reordered: white at 0.05 under a black shadow of radius 12, opacity 0.3, 1 pt
// down. Its blur and its corners are not taken.
- (void)lift:(UITableViewCell *)cell {
    if (!cell) return;
    clearCut(cell);
    UIView *plate = [UIView new];
    plate.backgroundColor = [UIColor colorWithWhite:1 alpha:0.05];
    plate.layer.shadowColor = UIColor.blackColor.CGColor;
    plate.layer.shadowRadius = 12;
    plate.layer.shadowOpacity = 0.3;
    plate.layer.shadowOffset = CGSizeMake(0, 1);
    plate.layer.masksToBounds = NO;
    cell.backgroundView = plate;
    _lifted = cell;
}

- (void)endReordering:(SGRQueueDragFinish)reason atPath:(NSIndexPath *)path {
    BOOL matches = [_dragSource isEqual:path] || [_dragDestination isEqual:path];
    SGLog(@"redesign queue: drag %tu %@ at %@ (%@)", _dragGeneration, reason == SGRQueueDragEnd ? @"end" : @"cancel",
          path, matches ? @"matched" : @"ignored");
    if (!matches) return;
    // Finish outside UIKit's delegate stack, including its moveRow callback. A long hold has no timeout.
    NSUInteger generation = _dragGeneration;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_dragGeneration == generation) [self finishReordering:reason];
    });
}

- (void)logDrag:(NSUInteger)generation event:(NSString *)event {
    UITableView *table = self.tableView;
    CGRect viewport = UIEdgeInsetsInsetRect(table.bounds, UIEdgeInsetsMake(_cut, 0, 0, 0));
    NSMutableArray *rows = [NSMutableArray array], *cells = [NSMutableArray array], *cuts = [NSMutableArray array];
    for (NSIndexPath *path in [table indexPathsForRowsInRect:viewport])
        [rows addObject:[NSString stringWithFormat:@"%ld:%ld", (long)path.section, (long)path.row]];
    for (UITableViewCell *cell in table.visibleCells) {
        CGRect rect = [cell convertRect:cell.bounds toView:table];
        if (!CGRectIntersectsRect(rect, viewport) || cell.hidden || cell.alpha <= 0.01) continue;
        NSIndexPath *path = [table indexPathForCell:cell];
        NSString *row = path ? [NSString stringWithFormat:@"%ld:%ld", (long)path.section, (long)path.row] : @"?";
        [cells addObject:row];
        SGRQueueCutMask *mask = (id)cell.layer.mask;
        if ([mask isKindOfClass:SGRQueueCutMask.class]) {
            CGFloat fadeEnd = CGRectGetMinY(rect) + mask.locations.lastObject.doubleValue * CGRectGetHeight(rect);
            [cuts addObject:[NSString stringWithFormat:@"%@:%+.1f", row, fadeEnd - CGRectGetMinY(viewport)]];
        }
    }
    SGLog(@"redesign queue: drag %tu %@, active %d, offset %@ tracking %d dragging %d pin cut %.1f; rows [%@] cells [%@] mask ends relative to pin [%@]",
          generation, event, _reordering && _dragGeneration == generation, NSStringFromCGPoint(table.contentOffset),
          table.tracking, table.dragging, _cut, [rows componentsJoinedByString:@","], [cells componentsJoinedByString:@","],
          [cuts componentsJoinedByString:@","]);
}

- (void)finishReordering:(SGRQueueDragFinish)reason {
    if (!_reordering) return;
    NSString *event = @[@"finish end", @"finish cancel", @"finish new lift", @"finish disappearance"][reason];
    _reordering = NO;
    _dragSource = _dragDestination = nil;
    _dragSnapshot = nil;
    _dragPlayer = nil;
    _lifted.backgroundView = nil;
    _lifted = nil;
    // UIKit can have moved a row even though the snapshot changed and no command was sent.
    BOOL moved = _movedRow;
    if (!moved) _signature = nil;
    _movedRow = NO;
    if (reason == SGRQueueDragDisappear || ![self queueIsVisible]) {
        _signature = nil;
        [self suspendQueue];
        [self logDrag:_dragGeneration event:event];
        return;
    }
    if (reason == SGRQueueDragReplaced) {
        // UIKit is acquiring the next lift. Leave held rows for its own end.
        _signature = nil;
        [self logDrag:_dragGeneration event:event];
        return;
    }
    NSArray *before = _signature;
    _finishingDrop = YES;
    [self applyHeldTracks];
    [self takeState:SGPlayerState()];
    if (!_signature) [self showTracks:_tracks past:_past current:_current dj:_displayedDJ];
    if (_badgeRefreshPending) [self refreshBadgeStyle];
    if (moved && before == _signature) {
        // showTracks replaces the signature when it reloads and places the reconciled rows.
        // On a matching presentation UIKit still needs to rematerialize the autoscrolled cells.
        UITableView *table = self.tableView;
        CGFloat y = table.contentOffset.y;
        [table reloadData];
        [table layoutIfNeeded];
        [self restoreOffsetY:y];
        [table layoutIfNeeded];
    }
    _finishingDrop = NO;
    [self reconcileArtwork:SGPlayerState() repaint:NO];
    [self repaintVisibleArtwork];
    [self showBlend];
    [self reportScroll];
    [self logDrag:_dragGeneration event:event];
}

- (void)tableView:(UITableView *)table moveRowAtIndexPath:(NSIndexPath *)from toIndexPath:(NSIndexPath *)to {
    SGLog(@"redesign queue: drag %tu move %ld:%ld to %ld:%ld (active %d)", _dragGeneration, (long)from.section,
          (long)from.row, (long)to.section, (long)to.row, _reordering);
    // The frozen rows belong to the snapshot at lift. A report, a state-only fallback, or a fetch since
    // then cancels the move; endReordering shows Spotify's authoritative order after UIKit lets go.
    if (!_reordering) {
        // No matching lift (e.g. an accessibility move): no known base for this drop.
        if (![self queueIsVisible]) {
            _signature = nil;
            return;
        }
        NSUInteger generation = _dragGeneration;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (generation != self->_dragGeneration || self->_reordering) return;
            if ([self queueIsVisible]) [table reloadData];
            else self->_signature = nil;
        });
        return;
    }
    if (![_dragSource isEqual:from]) return;
    _dragDestination = to;
    if (!_dragSnapshot || _snapshot != _dragSnapshot || _heldShow ||
        _dragPlayer != SGPublishedPlayer() || _dragPlayer != _reportPlayer ||
        ![_reportedKey isEqual:reportKey(SGPlayerState())] || !queueEditable(_snapshot, _dragPlayer)) return;
    if ([from isEqual:to] || from.section != to.section) return;
    SGRQueueGroup *group = [self groupAt:from.section];
    NSMutableArray<SPTPlayerTrack *> *tracks = [group.tracks mutableCopy];
    if (from.row >= (NSInteger)tracks.count || to.row >= (NSInteger)tracks.count) return;
    SPTPlayerTrack *moving = tracks[(NSUInteger)from.row];
    [tracks removeObjectAtIndex:(NSUInteger)from.row];
    [tracks insertObject:moving atIndex:(NSUInteger)to.row];
    // Spotify's whole list, the song taken out and put back before the song now after it in its section (or after the
    // one now before it, at the section's end). Songs past the 50 shown keep their places.
    id<SGRQueueSnapshot> snapshot = _snapshot;
    NSMutableArray *next = [snapshot.nextTracks mutableCopy];
    NSUInteger at = [next indexOfObjectIdenticalTo:moving];
    SPTPlayerTrack *after = to.row + 1 < (NSInteger)tracks.count ? tracks[(NSUInteger)to.row + 1] : nil;
    SPTPlayerTrack *before = to.row > 0 ? tracks[(NSUInteger)to.row - 1] : nil;
    NSUInteger place = NSNotFound;
    if (at != NSNotFound) {
        [next removeObjectAtIndex:at];
        if (after) place = [next indexOfObjectIdenticalTo:after];
        else if (before) {
            place = [next indexOfObjectIdenticalTo:before];
            if (place != NSNotFound) place++;
        }
    }
    if (place == NSNotFound || place > next.count) return;
    [next insertObject:moving atIndex:place];
    _tracks = queueTracks(next, kMaxRows, NO);
    _groups = [self musicGroups];
    _movedRow = YES;
    _submittedKey = _reportedKey.firstObject;
    _submittedUntil = CACurrentMediaTime() + kSubmittedWait;
    _optimisticMove = YES;
    _snapshot = nil;
    _signature = [self signature];
    NSArray *submitted = _reportedKey;
    NSUInteger generation = _fetchGeneration;
    CFTimeInterval sendStart = CACurrentMediaTime();
    NSUInteger drag = _dragGeneration;
    sendMove(_dragPlayer, snapshot, next);
    SGLog(@"redesign queue: drag %tu sent %lu songs to come, setQueue took %.0f ms", drag, (unsigned long)next.count,
          (CACurrentMediaTime() - sendStart) * 1000);
    // A queue command can be rejected without changing the reported revision. Reconcile from a fresh
    // Spotify snapshot in that case too. Until it arrives the grips stay drawn but no lift has a write base.
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        [weakSelf logDrag:drag event:@"post-move sample"];
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        typeof(self) self = weakSelf;
        if (self && self->_fetchGeneration == generation && !self->_fetching &&
            self->_submittedKey == submitted.firstObject && self->_reportedKey == submitted) [self refreshQueue];
    });
}
