typedef NSString *(^SGRowVideo)(NSString *, NSString *);

// Main queue. A different track can prove the release while either the search or the
// file request is outstanding. Only identifier proof may write the album-wide answer.
static void deliverCoverFile(NSString *uri, NSUInteger generation, SGMotionTicket *ticket, NSURL *address,
                             SGMotionIdentifierOutcome outcome, void (^done)(NSURL *, SGMotionIdentifierOutcome)) {
    if (ticket.cancelled) return;
    if (generation != sg_generation) { done(nil, SGMotionIdentifierUnavailable); return; }
    BOOL proof = outcome == SGMotionIdentifierClip;
    NSURL *preferred = proof ? nil : verifiedClip(uri);
    NSURL *requested = preferred ?: address;
    ticket.child = SGMotionRequestFile(requested, ^(NSURL *file) {
        ticket.child = nil;
        if (ticket.cancelled) return;
        if (generation != sg_generation) { done(nil, SGMotionIdentifierUnavailable); return; }
        NSURL *now = proof ? nil : verifiedClip(uri);
        if (now && ![now isEqual:requested]) {
            deliverCoverFile(uri, generation, ticket, now, SGMotionIdentifierKnownTitle, done);
            return;
        }
        if (proof && file) keepDownloadedRelease(uri, address);
        done(file, (proof || preferred || now) ? (file ? SGMotionIdentifierClip : SGMotionIdentifierUnavailable) : outcome);
    });
}

// Distinct releases stay ambiguous even when only one moves. Duplicate songs on the
// same release (including its music videos) are one piece of evidence, not two.
static id mergeRecord(id a, id b) {
    if (!a || !b || [a isEqual:b]) return a ?: b;
    return NSNull.null;
}

// A full page may have left out the album beside its single, so only a complete result may fall back to one.
static SGRowVideo rowVideoIndex(NSArray *records, NSString *artist, NSString *album, NSNumber *tracks, NSString **exactVideo, BOOL *identified, BOOL *hadCandidates) {
    *identified = NO;
    if (hadCandidates) *hadCandidates = NO;
    NSMutableArray *candidates = [NSMutableArray array], *exactArtists = [NSMutableArray array], *foldedArtists = [NSMutableArray array];
    BOOL single = [album hasSuffix:@" - single"], complete = records.count < kCoverSearchLimit;
    NSString *singleVideo = nil, *foldedSingleVideo = nil;
    NSUInteger singles = 0, foldedSingles = 0;
    NSString *foldedArtist = foldedArtistCredit(artist);
    for (id record in records) {
        if (!sameRelease(record, album)) continue;
        id isSingle = dig(record, @"attributes/isSingle");
        id recordArtist = dig(record, @"attributes/artistName");
        BOOL exact = [coverKey(recordArtist) isEqual:artist];
        BOOL folded = !exact && foldedArtist.length && [foldedArtistCredit(recordArtist) isEqual:foldedArtist];
        if (!single && [isSingle isEqual:@YES]) {
            if (complete && namedSingle(record)) {
                if (exact) { singles++; singleVideo = videoOf(dig(record, @"attributes/editorialVideo")); }
                else if (folded) { foldedSingles++; foldedSingleVideo = videoOf(dig(record, @"attributes/editorialVideo")); }
            }
            continue;
        }
        if (exact) [exactArtists addObject:record];
        else if (folded) [foldedArtists addObject:record];
        if (!single && ![isSingle isEqual:@NO]) continue;
        [candidates addObject:record];
    }
    if (hadCandidates) *hadCandidates = candidates.count > 0;
    if (!exactArtists.count && foldedArtists.count) [exactArtists setArray:foldedArtists];
    if (exactArtists.count) {
        *identified = YES;
        NSArray *eligible = exactArtists.count > 1 && tracks.integerValue > 0 ? editionsWithCount(exactArtists, tracks) : exactArtists;
        id record = eligible.count == 1 ? eligible.firstObject : explicitCleanPair(eligible, NULL);
        *exactVideo = videoOf(dig(record, @"attributes/editorialVideo"));
    }
    if (!*identified && !candidates.count && singles == 1 && singleVideo) {
        *identified = YES;
        *exactVideo = singleVideo;
    }
    if (!*identified && !candidates.count && !singles && foldedSingles == 1 && foldedSingleVideo) {
        *identified = YES;
        *exactVideo = foldedSingleVideo;
    }
    if (*identified || !candidates.count) return nil;
    if (candidates.count > 1 && tracks.integerValue > 0) [candidates setArray:editionsWithCount(candidates, tracks)];
    id winner = explicitCleanPair(candidates, NULL);
    NSMutableArray *videos = [NSMutableArray array];
    if (winner) [videos addObject:videoOf(dig(winner, @"attributes/editorialVideo")) ?: (id)NSNull.null];
    NSMutableDictionary *exact = [NSMutableDictionary dictionary], *featured = [NSMutableDictionary dictionary];
    for (NSUInteger i = 0; i < candidates.count; i++) {
        if (!winner) [videos addObject:videoOf(dig(candidates[i], @"attributes/editorialVideo")) ?: (id)NSNull.null];
        NSNumber *release = winner ? @0 : @(i);
        id tracks = dig(candidates[i], @"relationships/tracks/data");
        if (![tracks isKindOfClass:NSArray.class]) continue;
        for (id track in tracks) {
            NSString *full = coverKey(dig(track, @"attributes/name")), *title = SGLyricsSimplifiedTitle(full);
            NSString *credit = joinedCredit(coverKey(dig(track, @"attributes/artistName")));
            if (!title.length || !credit.length) continue;
            NSArray *key = @[title, credit];
            exact[key] = mergeRecord(exact[key], release);
            for (NSString *other in featureAlternates(credit, full)) {
                key = @[title, other];
                featured[key] = mergeRecord(featured[key], release);
            }
        }
    }
    if (!exact.count) return nil;
    return ^NSString *(NSString *rowArtist, NSString *rowSong) {
        NSString *song = coverKey(rowSong), *title = SGLyricsSimplifiedTitle(song), *credit = joinedCredit(coverKey(rowArtist));
        if (!title.length || !credit.length) return nil;
        NSArray *key = @[title, credit];
        id record = mergeRecord(exact[key], featured[key]);
        for (NSString *other in featureAlternates(credit, song))
            record = mergeRecord(record, exact[@[title, other]]);
        id video = [record isKindOfClass:NSNumber.class] ? videos[[record unsignedIntegerValue]] : nil;
        return video == NSNull.null ? nil : video;
    };
}

static void matchAlbumRowsInStorefront(NSString *storefront, NSString *albumArtist, NSString *album, NSString *uri,
                                       CGFloat pixels, NSUInteger generation, void (^ready)(SGMotionRowMatch),
                                       void (^found)(NSURL *), void (^deliver)(NSURL *)) {
    NSString *albumKey = coverKey(album);
    songCoverRecordsInStorefront(storefront, album, ^(NSArray *records) {
        if (!records || generation != sg_generation) { ready(nil); return; }
        NSNumber *tracks = albumFact(uri, @"tracks");
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            NSString *exact = nil;
            BOOL identified, hadCandidates = NO;
            SGRowVideo lookup = rowVideoIndex(records, coverKey(albumArtist), albumKey, tracks, &exact, &identified, &hadCandidates);
            dispatch_async(dispatch_get_main_queue(), ^{
                if (generation != sg_generation) { ready(nil); return; }
                if (verifiedClip(uri)) { ready(nil); deliver(nil); return; }
                void (^fetchVideo)(NSString *) = ^(NSString *video) {
                    masterFile(video, pixels, ^(NSURL *remote) {
                        deliver(remote);
                    });
                };
                if (!lookup) {
                    if (!identified && !hadCandidates && ![storefront isEqualToString:@"us"]) {
                        matchAlbumRowsInStorefront(@"us", albumArtist, album, uri, pixels, generation, ready, found, deliver);
                        return;
                    }
                    ready(nil);
                    if (exact) fetchVideo(exact);
                    else if (!identified) found(nil);
                    return;
                }
                ready(^BOOL(NSString *artist, NSString *song) {
                    if (generation != sg_generation) return NO;
                    if (verifiedClip(uri)) { deliver(nil); return YES; }
                    NSString *video = lookup(artist, song);
                    if (!video) return NO;
                    fetchVideo(video);
                    return YES;
                });
            });
        });
    });
}

void SGMotionAlbumRowMatcher(NSString *albumArtist, NSString *album, NSString *uri, CGFloat pixels, void (^ready)(SGMotionRowMatch), void (^found)(NSURL *)) {
    NSUInteger generation = sg_generation;
    void (^deliver)(NSURL *) = ^(NSURL *remote) {
        deliverCoverFile(uri, generation, nil, remote, SGMotionIdentifierKnownTitle, ^(NSURL *file, SGMotionIdentifierOutcome outcome) {
            if (file) found(file);
        });
    };
    if (verifiedClip(uri)) { ready(nil); deliver(nil); return; }
    matchAlbumRowsInStorefront(deviceStorefront(), albumArtist, album, uri, pixels, generation, ready, found, deliver);
}
