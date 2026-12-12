// Keep the original digits for Apple's filter (a real leading zero can be significant there).
// Only equality between the two services ignores padding.
static NSString *barcodeKey(id digits) {
    if (![digits isKindOfClass:NSString.class]) return nil;
    NSUInteger start = NSNotFound;
    for (NSUInteger i = 0; i < [digits length]; i++) {
        unichar c = [digits characterAtIndex:i];
        if (c < '0' || c > '9') return nil;
        if (start == NSNotFound && c != '0') start = i;
    }
    return start == NSNotFound ? nil : [digits substringFromIndex:start];
}

static NSString *albumUPC(id json) {
    id ids = dig(json, @"external_id");
    if ([ids isKindOfClass:NSArray.class]) for (id entry in ids) {
        if ([dig(entry, @"type") isEqual:@"upc"] && barcodeKey(dig(entry, @"id"))) return entry[@"id"];
    }
    return nil;
}

static NSString *firstTrackURI(id album) {
    id discs = dig(album, @"disc");
    if (![discs isKindOfClass:NSArray.class]) return nil;
    for (id disc in discs) {
        id tracks = dig(disc, @"track");
        if ([tracks isKindOfClass:NSArray.class] && [tracks count])
            return SGSpotifyTrackURIFromGID(dig([tracks firstObject], @"gid"));
    }
    return nil;
}

typedef void (^CoverAnswer)(id result, BOOL keep);

@interface SGMotionSelection : NSObject
@property(nonatomic, copy) NSString *video;
@property(nonatomic) BOOL uniqueRelease;
@end
@implementation SGMotionSelection
@end

// A complete, nonempty set of identifier matches can agree on the picture without proving the release.
static void selectIdentifierCover(NSArray *records, BOOL allowUnique, CoverAnswer answer) {
    NSMutableDictionary<NSString *, NSString *> *byID = [NSMutableDictionary dictionary];
    for (NSDictionary *record in records) {
        NSString *identifier = record[@"id"];
        if (!byID[identifier].length) byID[identifier] = videoOf(dig(record, @"attributes/editorialVideo")) ?: @"";
    }
    BOOL unique = allowUnique && byID.count == 1;
    NSSet<NSString *> *videos = [NSSet setWithArray:byID.allValues];
    NSString *video = videos.anyObject;
    if (videos.count != 1 || !video.length) { answer(unique ? @NO : @(SGMotionIdentifierAmbiguous), YES); return; }
    SGMotionSelection *selection = [SGMotionSelection new];
    selection.video = video;
    selection.uniqueRelease = unique;
    answer(selection, NO); // Only a verified, downloaded clip is kept for the release.
}

static NSNumber *yearIn(id json) {
    id year = dig(json, @"date/year");
    return [year isKindOfClass:NSNumber.class] && [year integerValue] > 0 ? year : nil;
}

// Spotify's album artists, track count and release year (0: none) of each album looked up this launch, by its URI, from
// the metadata the barcode was read from (or the year's): one entry per album.
static NSString *factsKey(NSString *uri) { return [@"album-facts\n" stringByAppendingString:uri]; }

static void keepAlbumFacts(NSString *uri, id json) {
    NSMutableArray *artists = [NSMutableArray array];
    id list = dig(json, @"artist");
    if ([list isKindOfClass:NSArray.class]) for (id artist in list) {
        id name = dig(artist, @"name");
        if ([name isKindOfClass:NSString.class] && [name length]) [artists addObject:name];
    }
    NSUInteger tracks = 0;
    id discs = dig(json, @"disc");
    if ([discs isKindOfClass:NSArray.class]) for (id disc in discs) {
        id list = dig(disc, @"track");
        if ([list isKindOfClass:NSArray.class]) tracks += [list count];
    }
    keepValue(factsKey(uri), @{@"artists": artists, @"tracks": @(tracks), @"year": yearIn(json) ?: @0});
}

static id albumFact(NSString *uri, NSString *name) {
    return [uri isKindOfClass:NSString.class] ? dig(sg_kept[factsKey(uri)], name) : nil;
}

// Apple's credit "A, B & C" names only artists Spotify credits the album to.
static BOOL creditedTo(id record, NSArray<NSString *> *artists) {
    id credit = dig(record, @"attributes/artistName");
    if (![credit isKindOfClass:NSString.class] || ![artists isKindOfClass:NSArray.class] || !artists.count) return NO;
    NSMutableSet *spotify = [NSMutableSet set];
    for (NSString *artist in artists) {
        NSString *key = artistNameKey(artist);
        if (key.length) [spotify addObject:key];
    }
    if (!spotify.count) return NO;
    NSString *whole = artistNameKey(credit);
    if (whole.length && [spotify containsObject:whole]) return YES;
    static NSRegularExpression *ampersand;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        ampersand = [NSRegularExpression regularExpressionWithPattern:@"\\s*&\\s*" options:0 error:nil];
    });
    NSString *joined = [ampersand stringByReplacingMatchesInString:credit options:0 range:NSMakeRange(0, [credit length]) withTemplate:@","];
    NSUInteger count = 0;
    for (NSString *part in [joined componentsSeparatedByString:@","]) {
        NSString *key = artistNameKey(part);
        if (!key.length || ![spotify containsObject:key]) return NO;
        count++;
    }
    return count > 0;
}

// A recording can be on several editions that share the edition-stripped name: the 2016 Moana soundtrack's ISRCs are on
// its standard and deluxe editions (moving) and on its Japanese, Korean and Maori editions (still). Spotify's whole title,
// then its album artists, choose among them; a step that would leave none is skipped.
static NSArray *closestEditions(NSArray *records, NSString *album, NSArray *artists, NSNumber *tracks, BOOL *displayOnly) {
    if (displayOnly) *displayOnly = NO;
    NSMutableArray *named = [NSMutableArray array], *credited = [NSMutableArray array];
    for (id record in records) if (sameRelease(record, coverKey(album))) [named addObject:record];
    if (named.count) records = named;
    for (id record in records) if (creditedTo(record, artists)) [credited addObject:record];
    if (credited.count) records = credited;
    NSMutableDictionary *byID = [NSMutableDictionary dictionary];
    for (id record in records) {
        NSString *identifier = record[@"id"];
        if (!byID[identifier] || (!videoOf(dig(byID[identifier], @"attributes/editorialVideo")) &&
                                  videoOf(dig(record, @"attributes/editorialVideo")))) byID[identifier] = record;
    }
    NSArray *distinct = byID.allValues;
    BOOL pairDisplayOnly = NO;
    id winner = explicitCleanPair(tracks.integerValue > 0 ? editionsWithCount(distinct, tracks) : distinct, &pairDisplayOnly);
    if (displayOnly) *displayOnly = pairDisplayOnly;
    return winner ? @[winner] : records;
}

static BOOL matchesLocalizedAlbumMetadata(NSArray *records, NSString *uri) {
    NSArray *artists = albumFact(uri, @"artists");
    NSNumber *tracks = albumFact(uri, @"tracks");
    NSNumber *year = albumFact(uri, @"year");
    if (![artists isKindOfClass:NSArray.class] || !artists.count ||
        ![tracks isKindOfClass:NSNumber.class] || tracks.integerValue <= 0 ||
        ![year isKindOfClass:NSNumber.class] || year.integerValue <= 0) return NO;
    for (id record in records) {
        if (!creditedTo(record, artists)) continue;
        if (positiveIntegerCount(dig(record, @"attributes/trackCount")) != tracks.integerValue) continue;
        NSNumber *appleYear = releaseDateYear(dig(record, @"attributes/releaseDate"));
        if (!appleYear || labs(appleYear.integerValue - year.integerValue) > kYearSlack) continue;
        return YES;
    }
    return NO;
}

static void askRecordingInStorefront(NSString *storefront, NSString *track, NSString *isrc, NSString *album,
                                     NSString *uri, NSUInteger generation, CoverAnswer answer) {
    NSString *url = [NSString stringWithFormat:@"https://amp-api.music.apple.com/v1/catalog/%@/songs?filter%%5Bisrc%%5D=%@&include=albums&extend%%5Balbums%%5D=editorialVideo", storefront, escaped(isrc)];
    askCatalogJSON(url, YES, ^(NSDictionary *json, NSInteger status) {
        if (generation != sg_generation || !SGMotionAppleMusicOn()) { answer(nil, NO); return; }
        NSString *wanted = SGMotionNameKey(album);
        NSMutableArray *albums = [NSMutableArray array], *singles = [NSMutableArray array];
        NSMutableDictionary<NSString *, NSMutableArray *> *nonSinglesByID = [NSMutableDictionary dictionary];
        NSArray *songs = json[@"data"];
        BOOL complete = status == 200 && [songs isKindOfClass:NSArray.class] && !json[@"next"];
        if (complete) for (id song in songs) {
            if (![dig(song, @"attributes/isrc") isEqual:isrc]) continue;
            id related = dig(song, @"relationships/albums/data");
            if (![related isKindOfClass:NSArray.class] || dig(song, @"relationships/albums/next")) { complete = NO; break; }
            for (id record in related) {
                NSString *name = dig(record, @"attributes/name");
                // The edition-stripped key would join "Rich Man - Single" to "Rich Man - The 6th Mini Album":
                // a single needs the whole name.
                BOOL single = namedSingle(record) && [releaseKey(name) isEqual:releaseKey(album)];
                BOOL isNonSingle = [dig(record, @"attributes/isSingle") isEqual:@NO];
                if (!single && !isNonSingle) continue;
                NSString *identifier = dig(record, @"id");
                if (![identifier isKindOfClass:NSString.class] || !identifier.length) { complete = NO; break; }
                if (isNonSingle) {
                    NSMutableArray *bucket = nonSinglesByID[identifier];
                    if (!bucket) nonSinglesByID[identifier] = bucket = [NSMutableArray array];
                    [bucket addObject:record];
                }
                NSString *key = SGMotionNameKey(name);
                if (!single && (wanted.length && key.length ? ![key isEqual:wanted] : ![coverKey(name) isEqual:coverKey(album)])) continue;
                [(single ? singles : albums) addObject:record];
            }
            if (!complete) break;
        }
        BOOL matchedAlbums = albums.count > 0;
        if (!albums.count) albums = singles;
        SGLog(@"motion: %@ ISRC %@ (%@): %lu matching records (%@)", track, isrc, storefront, (unsigned long)albums.count,
              complete ? @"complete" : @"incomplete catalog reply");
        if (!complete) { answer(nil, NO); return; }
        if (albums.count) {
            BOOL pairDisplayOnly = NO;
            NSArray *chosen = closestEditions(albums, album, albumFact(uri, @"artists"), albumFact(uri, @"tracks"), &pairDisplayOnly);
            BOOL usedAlternateTitle = NO;
            if (matchedAlbums) {
                NSMutableArray *resolved = [NSMutableArray arrayWithCapacity:chosen.count];
                for (id record in chosen) {
                    if (videoOf(dig(record, @"attributes/editorialVideo")).length) {
                        [resolved addObject:record];
                        continue;
                    }
                    id alternate = nil;
                    for (id sibling in nonSinglesByID[record[@"id"]]) {
                        if (videoOf(dig(sibling, @"attributes/editorialVideo")).length) { alternate = sibling; break; }
                    }
                    if (alternate) {
                        [resolved addObject:alternate];
                        usedAlternateTitle = YES;
                    } else {
                        [resolved addObject:record];
                    }
                }
                chosen = resolved;
            }
            selectIdentifierCover(chosen, !pairDisplayOnly && !usedAlternateTitle, answer);
            return;
        }
        if (nonSinglesByID.count == 1) {
            NSArray *uniqueRecords = nonSinglesByID.allValues.firstObject;
            BOOL hasVideo = NO;
            for (id record in uniqueRecords) {
                if (videoOf(dig(record, @"attributes/editorialVideo")).length) { hasVideo = YES; break; }
            }
            if (hasVideo && matchesLocalizedAlbumMetadata(uniqueRecords, uri)) {
                selectIdentifierCover(uniqueRecords, NO, answer);
                return;
            }
        }
        if (![storefront isEqualToString:@"us"]) {
            askRecordingInStorefront(@"us", track, isrc, album, uri, generation, answer);
            return;
        }
        answer(nil, YES);
    });
}

static void recordingCover(NSString *storefront, NSString *track, NSString *album, NSString *uri, NSUInteger generation, CoverAnswer answer) {
    if (!SGSpotifyValidURI(track, @"track")) {
        SGLog(@"motion: ISRC not read for %@: no track URI", album);
        answer(@(SGMotionIdentifierMetadataUnavailable), NO);
        return;
    }
    SGSpotifyISRCAllowConstrained(track, 1, SGFlag(SGKeyMotionLowData, NO), ^(NSString *isrc, BOOL answered) {
        if (generation != sg_generation || !SGMotionAppleMusicOn()) { answer(nil, NO); return; }
        if (!isrc.length) {
            SGLog(@"motion: no ISRC for %@ (%@)", track, answered ? @"none found" : @"metadata unavailable");
            answer(answered ? nil : @(SGMotionIdentifierMetadataUnavailable), answered);
            return;
        }
        askRecordingInStorefront(storefront, track, isrc, album, uri, generation, answer);
    });
}

// The album's release year, for the title search that follows a still edition (inYear), from Spotify's metadata (the one the barcode was read from, else asked for); nil when it
// has none or cannot be read. Main queue.
static void albumYear(NSString *uri, void (^done)(NSNumber *year)) {
    NSUInteger generation = sg_generation;
    NSNumber *known = albumFact(uri, @"year");
    if (known) { done(known.integerValue ? known : nil); return; }
    NSString *path = SGSpotifyAlbumMetadataPath(uri);
    if (!path) { done(nil); return; }
    SGSpotifyMetadataRequestAllowConstrained(path, nil, SGFlag(SGKeyMotionLowData, NO), ^(NSData *data, NSInteger status, NSError *error) {
        id json = status == 200 && !error && data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        NSNumber *year = yearIn(json);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (generation != sg_generation) { done(nil); return; }
            if ([json isKindOfClass:NSDictionary.class]) keepAlbumFacts(uri, json);
            done(year);
        });
    });
}

// Apple's releases within kYearSlack of `year`, nil `year` keeping them all. A release with no date is left out: the
// title search after a still edition takes a release by its year or not at all. Two catalogs' dates for one release can
// fall either side of a new year, never ten years apart (the 2016 and 2026 "Moana (Original Motion Picture
// Soundtrack)").
static NSArray *inYear(NSArray *records, NSNumber *year) {
    if (!year || ![records isKindOfClass:NSArray.class]) return records;
    NSMutableArray *kept = [NSMutableArray array];
    for (id record in records) {
        id date = dig(record, @"attributes/releaseDate");
        if (![date isKindOfClass:NSString.class] || [date length] < 4) continue;
        if (labs([[date substringToIndex:4] integerValue] - year.integerValue) <= kYearSlack) [kept addObject:record];
    }
    return kept;
}

static NSString *identifierKey(NSString *uri) { return [@"album\nverified4\n" stringByAppendingString:uri]; }

static NSURL *cachedAddress(NSString *key) {
    id kept = sg_kept[key];
    if ([kept isKindOfClass:NSURL.class]) return kept;
    NSString *url = sg_albumAnswers[key][@"url"];
    return url.length ? [NSURL URLWithString:url] : nil;
}
static NSURL *verifiedClip(NSString *uri) {
    return SGSpotifyValidURI(uri, @"album") ? cachedAddress(identifierKey(uri)) : nil;
}
NSURL *SGMotionCachedAlbumAddress(NSString *uri, NSDictionary *edition, CGFloat pixels) {
    if (!edition && !SGMotionAppleMusicOn()) return nil;
    setUp();
    return edition ? cachedAddress(editionKey(edition[@"storefront"], edition[@"id"], pixels)) : verifiedClip(uri);
}

static void askUPCInStorefront(NSString *storefront, NSString *upc, NSString *firstTrack, NSUInteger generation, CoverAnswer answer) {
    NSString *address = [NSString stringWithFormat:@"https://amp-api.music.apple.com/v1/catalog/%@/albums?filter%%5Bupc%%5D=%@&extend=editorialVideo", storefront, upc];
    askCatalogJSON(address, YES, ^(NSDictionary *reply, NSInteger status) {
        if (generation != sg_generation || !SGMotionAppleMusicOn()) { answer(nil, NO); return; }
        NSArray *records = reply[@"data"];
        if (status != 200 || ![records isKindOfClass:NSArray.class] || reply[@"next"]) { answer(nil, NO); return; }
        NSString *wanted = barcodeKey(upc);
        NSMutableArray *matches = [NSMutableArray array];
        for (id record in records) {
            if (![barcodeKey(dig(record, @"attributes/upc")) isEqual:wanted]) continue;
            NSString *candidate = dig(record, @"id");
            if (![candidate isKindOfClass:NSString.class] || !candidate.length) { answer(nil, NO); return; }
            [matches addObject:record];
        }
        if (matches.count) selectIdentifierCover(matches, YES, answer);
        else if (![storefront isEqualToString:@"us"]) askUPCInStorefront(@"us", upc, firstTrack, generation, answer);
        else answer(firstTrack, YES);
    });
}

static void identifierCover(NSString *uri, NSString *album, NSString *track, CGFloat pixels, void (^done)(NSURL *, SGMotionIdentifierOutcome)) {
    NSString *path = SGSpotifyAlbumMetadataPath(uri);
    if (!path || !SGMotionAppleMusicOn()) { done(nil, SGMotionIdentifierUnavailable); return; }
    setUp();
    NSUInteger generation = sg_generation;
    NSString *storefront = deviceStorefront();
    // The album lookup is shared even when the player and page will ask about different recordings.
    // A string means no UPC match; it carries the first track for a page without a playing track.
    void (^deliver)(id, BOOL) = ^(id result, BOOL miss) {
        if (generation != sg_generation || !SGMotionAppleMusicOn()) done(nil, SGMotionIdentifierUnavailable);
        else if ([result isKindOfClass:SGMotionSelection.class]) {
            SGMotionSelection *selection = result;
            masterFile(selection.video, pixels, ^(NSURL *file) {
                if (generation != sg_generation || !file) done(nil, SGMotionIdentifierUnavailable);
                else done(file, selection.uniqueRelease ? SGMotionIdentifierClip : SGMotionIdentifierAmbiguous);
            });
        }
        else if (isStillAnswer(result)) done(nil, SGMotionIdentifierStill);
        else if ([result isEqual:@(SGMotionIdentifierMetadataUnavailable)]) done(nil, SGMotionIdentifierMetadataUnavailable);
        else if ([result isEqual:@(SGMotionIdentifierAmbiguous)]) done(nil, SGMotionIdentifierAmbiguous);
        else done(nil, miss ? SGMotionIdentifierMiss : SGMotionIdentifierUnavailable);
    };
    lookUp([NSString stringWithFormat:@"release-upc\n%@\n%@", storefront, uri], ^(id result) {
        if (generation != sg_generation || ![result isKindOfClass:NSString.class]) { deliver(result, NO); return; }
        NSString *recording = track ?: result;
        NSString *key = [NSString stringWithFormat:@"album\nrecording\n%@\n%@\n%@\n%@", storefront, uri, recording, coverKey(album)];
        lookUp(key, ^(id record) { deliver(record, sg_kept[key] == NSNull.null); }, ^(CoverAnswer resolve) {
            recordingCover(storefront, recording, album, uri, generation, resolve);
        });
    }, ^(CoverAnswer answer) {
        SGSpotifyMetadataRequestAllowConstrained(path, nil, SGFlag(SGKeyMotionLowData, NO), ^(NSData *data, NSInteger status, NSError *error) {
            id json = status == 200 && !error && data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
            NSString *upc = albumUPC(json);
            NSString *firstTrack = firstTrackURI(json) ?: @"";
            SGLog(@"motion: Spotify album %@ UPC: %@", uri, upc ?: @"none found");
            dispatch_async(dispatch_get_main_queue(), ^{
                if (generation != sg_generation || !SGMotionAppleMusicOn()) { answer(nil, NO); return; }
                if (![json isKindOfClass:NSDictionary.class]) { answer(@(SGMotionIdentifierMetadataUnavailable), NO); return; }
                keepAlbumFacts(uri, json);
                if (!upc) { answer(firstTrack, YES); return; }
                askUPCInStorefront(storefront, upc, firstTrack, generation, answer);
            });
        });
    });
}

static void keepDownloadedRelease(NSString *uri, NSURL *remote) {
    NSString *key = identifierKey(uri);
    if (![sg_kept[key] isEqual:remote]) {
        keepValue(key, remote);
        keepAlbumAnswer(key, remote);
        [NSNotificationCenter.defaultCenter postNotificationName:SGMotionLocalAvailabilityChanged object:uri];
    }
}
