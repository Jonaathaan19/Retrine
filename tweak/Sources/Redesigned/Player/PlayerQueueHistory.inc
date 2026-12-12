#pragma mark - the player

// Two reports of one song: by its queue identity, or by its URI where Spotify gave it a new uid (autoplay's songs take
// one as they start).
static BOOL sameSong(SPTPlayerTrack *a, SPTPlayerTrack *b) {
    if (!a || !b) return NO;
    NSString *keyA = historyKey(a), *keyB = historyKey(b);
    if (keyA && [keyA isEqualToString:keyB ?: @""]) return YES;
    NSString *uriA = SGURIString(a.URI);
    return uriA.length && [uriA isEqualToString:SGURIString(b.URI) ?: @""];
}

// The state's History, oldest first (Spotify lists it newest first).
static NSArray *statePast(SPTPlayerState *state) {
    return [state.reverse isKindOfClass:NSArray.class] ? state.reverse.reverseObjectEnumerator.allObjects : @[];
}

// Where `track` last stands in `tracks`: by identity, or by URI when no identity matches.
static NSUInteger lastIndexOf(NSArray<SPTPlayerTrack *> *tracks, SPTPlayerTrack *track) {
    if (!track) return NSNotFound;
    NSString *key = historyKey(track), *uri = SGURIString(track.URI);
    NSUInteger byURI = NSNotFound;
    for (NSUInteger i = tracks.count; i-- > 0;) {
        if (key && [historyKey(tracks[i]) isEqualToString:key]) return i;
        if (byURI == NSNotFound && uri.length && [SGURIString(tracks[i].URI) isEqualToString:uri]) byURI = i;
    }
    return byURI;
}

- (void)djQueueChanged {
    if ([self queueIsVisible] && djOwnsQueue(SGPlayerState())) [self takeState:SGPlayerState()];
}

- (void)showPlayerState:(SPTPlayerState *)state key:(NSArray *)key {
    BOOL keepHistory = _musicStyle && key && [historyKey(_current) isEqualToString:historyKey(state.track)];
    if (!keepHistory) _optimisticMove = NO;
    NSArray *past = keepHistory ? _past : statePast(state);
    BOOL dj = djOwnsQueue(state);
    SGDJPlayableSnapshot *snapshot = dj ? SGDJQueuePlayableSnapshot() : nil;
    NSArray *next = dj ? snapshot.tracks : (_optimisticMove ? _tracks : SGPlayerUpcomingTracks(state, kMaxRows));
    [self showTracks:next past:past current:state.track dj:snapshot];
}

// The songs Spotify recorded after the carry's base: everything it has when there was none (its History began anew),
// nothing when the base has left it (Spotify went back past it, from the lock screen or another device: the carry is
// let go, noteHistory:current:).
- (NSArray<SPTPlayerTrack *> *)carriedOn:(NSArray<SPTPlayerTrack *> *)history {
    if (!_carryBase) return history;
    NSUInteger at = lastIndexOf(history, _carryBase);
    return at == NSNotFound ? @[] : [history subarrayWithRange:NSMakeRange(at + 1, history.count - at - 1)];
}

// History as the Music page keeps it, followed on every report (shown or not) so a song played while the page is away
// still counts: a song playing is no longer hidden as skipped, and the carry follows the song picked (see _carry).
- (void)noteHistory:(NSArray *)past current:(SPTPlayerTrack *)current {
    if (!_musicStyle || !current) return;
    NSString *key = historyKey(current);
    if (key) [_hiddenHistory removeObject:key];
    if (!_carry) return;
    NSArray<SPTPlayerTrack *> *history = queueTracks(past, NSUIntegerMax, YES);
    if (_carryPhase < 2 && sameSong(current, _carryTarget)) {
        _carryPhase = 1;
        _carryBase = history.lastObject;
        return;
    }
    if (_carryPhase == 0) {
        // Not yet the song picked. Anything but the song that was playing means the pick did not take.
        if (!sameSong(current, _carryFrom)) [self dropCarry];
        return;
    }
    _carryPhase = 2;
    // Spotify's History no longer holds the newest song it had while the song picked played: it went back past it
    // (the lock screen, another device), and what it holds now is History again.
    BOOL rewound = _carryBase && lastIndexOf(history, _carryBase) == NSNotFound;
    if (rewound || [self carriedOn:history].count >= kHistoryRows) [self dropCarry];
}

- (void)dropCarry {
    _carry = nil;
    _carryTarget = _carryFrom = _carryBase = nil;
    _carryPhase = 0;
}

// A song picked on this page: History as shown, less `replayed`, with the song playing after it, carried on until
// Spotify has recorded enough of its own (noteHistory:current:).
- (void)carryHistoryTo:(SPTPlayerTrack *)target replaying:(SPTPlayerTrack *)replayed {
    if (!_musicStyle || !target) return;
    NSMutableArray<SPTPlayerTrack *> *carry = [(_history ?: @[]) mutableCopy];
    if (replayed) {
        NSUInteger at = [carry indexOfObjectIdenticalTo:replayed];
        if (at == NSNotFound) at = lastIndexOf(carry, replayed);
        if (at != NSNotFound) [carry removeObjectAtIndex:at];
    }
    [carry addObjectsFromArray:queueTracks(_current ? @[_current] : @[], 1, YES)];
    _carry = carry;
    _carryTarget = target;
    _carryFrom = _current;
    _carryBase = nil;
    _carryPhase = 0;
}

- (void)takeState:(SPTPlayerState *)state {
    BOOL dj = djOwnsQueue(state);
    if (state != SGPlayerState()) return;
    id source = SGPublishedPlayer();
    if (dj != _djOwned || _reportPlayer != source) {
        _reportPlayer = source;
        _djOwned = dj;
        ++_fetchGeneration;
        _fetching = _optimisticMove = NO;
        _reportedKey = _completedKey = nil;
        _snapshot = nil;
        [self releaseSubmission];
    }
    [self noteHistory:_carry ? statePast(state) : nil current:state.track];
    if (![self queueIsVisible]) {
        [self suspendQueue];
        return;
    }
    NSArray *key = reportKey(state);
    BOOL sameReport = [_reportedKey isEqual:key];
    BOOL needsSync = _needsSync;
    _needsSync = NO;
    if (sameReport) {
        if (needsSync) {
            [self showPlayerState:state key:key];
            if (!_fetching && ![_completedKey isEqual:key]) [self refreshQueue];
        } else {
            if (SGAlbumCoverHasStills()) [self reconcileArtwork:state repaint:YES];
            [self updateHistoryVisibility];
        }
        return;
    }
    _reportedKey = key;
    _snapshot = nil;
    _completedKey = nil;
    [self showPlayerState:state key:key];
    if (key && !_fetching) [self refreshQueue];
}

- (void)updateHistoryVisibility {
    if (!_heldShow && _showsHistory != SGFlag(SGRKeyPlayerQueueHistory, YES))
        [self showTracks:_tracks past:_past current:_current dj:_displayedDJ];
}
