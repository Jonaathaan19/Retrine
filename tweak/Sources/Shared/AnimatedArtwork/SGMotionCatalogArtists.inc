#pragma mark - artist logos

static void artistRecords(NSString *artist, void (^done)(NSArray *records)) {
    lookUp([@"artist-records\n" stringByAppendingString:artistNameKey(artist)], done, ^(void (^answer)(id, BOOL)) {
        search(@"artists", artist, @"editorialArtwork,editorialVideo", YES,
               ^(NSArray *found, BOOL answered) { answer(found, answered); });
    });
}

// The URL is a template ending in {w}x{h}bb.jpg; the same image comes as a PNG with its transparency.
static NSURL *logoURL(id logo, CGFloat pixels) {
    id url = dig(logo, @"url"), width = dig(logo, @"width"), height = dig(logo, @"height");
    if (![url isKindOfClass:NSString.class] || ![width isKindOfClass:NSNumber.class] || ![height isKindOfClass:NSNumber.class]) return nil;
    if ([width doubleValue] <= 0 || [height doubleValue] <= 0) return nil;
    long w = MAX(1, lround(pixels)), h = MAX(1, lround(pixels * [height doubleValue] / [width doubleValue]));
    NSString *filled = [[url stringByReplacingOccurrencesOfString:@"{w}" withString:@(w).stringValue]
                        stringByReplacingOccurrencesOfString:@"{h}" withString:@(h).stringValue];
    if ([filled hasSuffix:@".jpg"]) filled = [[filled substringToIndex:filled.length - 4] stringByAppendingString:@".png"];
    return [NSURL URLWithString:filled];
}

void SGMotionArtistLogo(NSString *artist, CGFloat pixels, void (^done)(UIImage *logo)) {
    SGMotionArtistLogoLookup(artist, pixels, ^(UIImage *logo, BOOL definitive) { done(logo); });
}

void SGMotionArtistLogoLookup(NSString *artist, CGFloat pixels, void (^done)(UIImage *logo, BOOL definitive)) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ SGMotionArtistLogoLookup(artist, pixels, done); });
        return;
    }
    NSString *artistKey = SGMotionNameKey(artist);
    if (!artistKey.length) {
        done(nil, YES);
        return;
    }
    lookUpWithStatus([@"logo\n" stringByAppendingString:artistKey], done, ^(void (^answer)(id, BOOL)) {
        artistRecords(artist, ^(NSArray *found) {
            if (!found) {
                answer(nil, NO);
                return;
            }
            NSURL *url = nil;
            for (id result in found) {
                id attributes = dig(result, @"attributes");
                if (![SGMotionNameKey(dig(attributes, @"name")) isEqualToString:artistKey]) continue;
                url = logoURL(dig(attributes, @"editorialArtwork/musicContentColorLogoTrimmed"), pixels);
                break;
            }
            SGLog(@"motion: %@ has %@", artist, url ? @"a logo" : @"no logo");
            if (!url) {
                answer(nil, YES);
                return;
            }
            fetch(requestFor(url), ^id(NSData *data) { return [UIImage imageWithData:data]; }, ^(UIImage *logo, NSInteger status) {
                answer(logo, logo != nil && status == 200);
            });
        });
    });
}

static const NSUInteger kArtistCandidateLimit = 3, kArtistAlbumPages = 3;

// Search relationships may only contain the first 25 releases. Follow the
// relationship endpoint's actual cursor, never infer completeness from count.
static void artistAlbumPage(NSString *identifier, NSURL *url, NSUInteger page,
                            NSMutableArray *albums, void (^done)(NSArray *, BOOL)) {
    SGLog(@"catalog artist id=%@: albums request page=%lu/%lu", identifier, (unsigned long)page, (unsigned long)kArtistAlbumPages);
    askCatalogJSON(url.absoluteString, YES, ^(NSDictionary *json, NSInteger status) {
        SGLog(@"catalog artist id=%@: albums page=%lu HTTP=%ld%@", identifier, (unsigned long)page, (long)status,
            status ? @"" : @" (network/unavailable)");
        if (status == 404 && page == 1) {
            SGLog(@"catalog artist id=%@: albums complete pages=1 releases=0 (HTTP 404)", identifier);
            done(@[], YES);
            return;
        }
        id data = json[@"data"], next = json[@"next"];
        if (status != 200 || ![data isKindOfClass:NSArray.class]) { done(nil, NO); return; }
        [albums addObjectsFromArray:data];
        if (![data count] || !next || next == NSNull.null || [next isEqual:@""]) {
            SGLog(@"catalog artist id=%@: albums complete pages=%lu releases=%lu", identifier, (unsigned long)page, (unsigned long)albums.count);
            done(albums, YES);
            return;
        }
        if (page == kArtistAlbumPages) {
            SGLog(@"catalog artist id=%@: refuse: album page budget exhausted", identifier);
            done(nil, YES);
            return;
        }
        NSURL *following = [next isKindOfClass:NSString.class] ? [NSURL URLWithString:next relativeToURL:url].absoluteURL : nil;
        if (![following.scheme isEqual:@"https"] || ![following.host isEqual:url.host] ||
            following.port || ![following.path isEqual:url.path] || following.user || following.password) {
            SGLog(@"catalog artist id=%@: refuse: invalid album cursor", identifier);
            done(nil, YES);
            return;
        }
        artistAlbumPage(identifier, following, page + 1, albums, done);
    });
}

void SGMotionArtistArtwork(NSString *artist, NSArray<NSString *> *titles, CGFloat pixels,
                          BOOL photo, BOOL motion, void (^done)(UIImage *, NSURL *, SGMotionArtistArtworkOutcome)) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ SGMotionArtistArtwork(artist, titles, pixels, photo, motion, done); });
        return;
    }
    if ((!photo && !motion) || titles.count < 2 || !artist.length) {
        done(nil, nil, titles.count < 2 ? SGMotionArtistArtworkNeedsEvidence : SGMotionArtistArtworkFinished); return;
    }
    // A request that began before a clear starts no further lookup or download after it, at any step below. It is
    // answered as a metadata failure, which nothing keeps, so a later request asks again.
    NSUInteger generation = sg_generation;
    artistRecords(artist, ^(NSArray *records) {
        if (generation != sg_generation) { done(nil, nil, SGMotionArtistArtworkMetadataFailed); return; }
        NSString *identity = [@"artist " stringByAppendingString:artist];
        catalogDiagnostic(identity, @"records", [NSString stringWithFormat:@"artist search records=%lu extend=editorialArtwork,editorialVideo", (unsigned long)records.count]);
        if (!records) {
            catalogDiagnostic(identity, @"selection", @"no Apple artist chosen: catalog unavailable/error");
            done(nil, nil, SGMotionArtistArtworkMetadataFailed); return;
        }
        NSMutableArray *namesakes = [NSMutableArray array];
        // A non-exact normalized name is not a namesake; its missing/failed
        // discography cannot veto the verified artist. Exact names still can.
        for (id record in records)
            if ([artistNameKey(dig(record, @"attributes/name")) isEqual:artistNameKey(artist)]) [namesakes addObject:record];
        if (namesakes.count > kArtistCandidateLimit) {
            catalogDiagnostic(identity, @"candidate-budget", @"refuse: namesake budget exceeded");
            done(nil, nil, SGMotionArtistArtworkMetadataFailed);
            return;
        }
        catalogDiagnostic(identity, @"request-budget", [NSString stringWithFormat:@"request budget search=1 albums<=%lu (%lu per namesake) resource<=1; cached results reused",
            (unsigned long)(kArtistCandidateLimit * kArtistAlbumPages), (unsigned long)kArtistAlbumPages]);
        NSMutableArray *candidates = [NSMutableArray array];
        dispatch_group_t group = dispatch_group_create();
        __block BOOL failed = NO;
        for (id record in namesakes) {
            id name = dig(record, @"attributes/name"), identifier = dig(record, @"id");
            catalogDiagnostic(identity, [NSString stringWithFormat:@"search-fields-%@", identifier],
                [NSString stringWithFormat:@"search candidate id=%@ name=%@ editorialArtwork=%d editorialVideo=%d motionArtistSquare1x1=%d",
                    identifier, name, dig(record, @"attributes/editorialArtwork") != nil,
                    dig(record, @"attributes/editorialVideo") != nil,
                    dig(record, @"attributes/editorialVideo/motionArtistSquare1x1/video") != nil]);
            if (![identifier isKindOfClass:NSString.class] || ![identifier length]) { failed = YES; continue; }
            dispatch_group_enter(group);
            lookUp([@"artist-albums\n" stringByAppendingString:identifier], ^(NSArray *albums) {
                if (!albums) failed = YES;
                else {
                    NSMutableDictionary *candidate = [record mutableCopy];
                    candidate[@"relationships"] = @{@"albums": @{@"data": albums}};
                    [candidates addObject:candidate];
                }
                dispatch_group_leave(group);
            }, ^(void (^answer)(id, BOOL)) {
                NSString *url = [NSString stringWithFormat:@"https://amp-api.music.apple.com/v1/catalog/us/artists/%@/albums?limit=100", escaped(identifier)];
                artistAlbumPage(identifier, [NSURL URLWithString:url], 1, [NSMutableArray array],
                    ^(NSArray *albums, BOOL answered) { answer(albums, answered); });
            });
        }
        dispatch_group_notify(group, dispatch_get_main_queue(), ^{
            if (generation != sg_generation) { done(nil, nil, SGMotionArtistArtworkMetadataFailed); return; }
            NSDictionary *match = SGMotionArtistMatch(candidates, artist, titles);
            if (failed) match = nil; // still log successful candidates' overlaps
            SGLog(@"catalog %@: %@", identity, match ?
                [NSString stringWithFormat:@"chosen Apple artist id=%@", dig(match, @"id")] :
                [NSString stringWithFormat:@"no Apple artist chosen: %@", failed ? @"release lookup failed/incomplete" : @"wait: no unique namesake with two release matches"]);
            if (!match) {
                done(nil, nil, failed ? SGMotionArtistArtworkMetadataFailed : SGMotionArtistArtworkNeedsEvidence);
                return;
            }
            void (^assetsForResource)(NSDictionary *) = ^(NSDictionary *resource) {
            if (generation != sg_generation) { done(nil, nil, SGMotionArtistArtworkMetadataFailed); return; }
            dispatch_group_t assets = dispatch_group_create();
            __block UIImage *image = nil;
            __block NSURL *file = nil;
            NSURL *imageURL = photo ? logoURL(dig(match, @"attributes/artwork"), pixels) : nil;
            if (imageURL) {
                dispatch_group_enter(assets);
                lookUp([@"artist-photo\n" stringByAppendingString:imageURL.absoluteString], ^(UIImage *value) {
                    image = value;
                    dispatch_group_leave(assets);
                }, ^(void (^answer)(id, BOOL)) {
                    fetch(requestFor(imageURL), ^id(NSData *data) { return [UIImage imageWithData:data]; },
                          ^(UIImage *value, NSInteger status) { answer(value, status == 200); });
                });
            }
            id video = dig(resource, @"attributes/editorialVideo/motionArtistSquare1x1/video");
            if (![video isKindOfClass:NSString.class]) video = dig(resource, @"attributes/editorialVideo/motionSquareVideo1x1/video");
            catalogDiagnostic(identity, @"fields", [NSString stringWithFormat:@"artwork=%d editorialArtwork=%d editorialVideo=%d motionArtistSquare1x1=%d squareVideo=%d",
                dig(match, @"attributes/artwork") != nil, dig(match, @"attributes/editorialArtwork") != nil,
                dig(resource, @"attributes/editorialVideo") != nil,
                dig(resource, @"attributes/editorialVideo/motionArtistSquare1x1/video") != nil,
                dig(resource, @"attributes/editorialVideo/motionSquareVideo1x1/video") != nil]);
            NSURL *master = motion && [video isKindOfClass:NSString.class] ? [NSURL URLWithString:video] : nil;
            if (master) {
                dispatch_group_enter(assets);
                NSString *key = [NSString stringWithFormat:@"artist-motion\n%@\n%.0f", master.absoluteString, pixels];
                lookUp(key, ^(NSURL *remote) {
                    if (generation != sg_generation) { dispatch_group_leave(assets); return; }   // asked before a clear
                    SGMotionFile(remote, ^(NSURL *local) { file = local; dispatch_group_leave(assets); });
                }, ^(void (^answer)(id, BOOL)) { wholeFileOf(master, pixels, answer); });
            }
            dispatch_group_notify(assets, dispatch_get_main_queue(), ^{
                catalogDiagnostic(identity, @"assets", [NSString stringWithFormat:@"assets photo=%@ motion=%@ LowDataDownloads=%@",
                    !photo ? @"off" : image ? @"ready" : imageURL ? @"failed" : @"absent",
                    !motion ? @"off" : file ? @"ready (download/cache)" : master ? @"failed (playlist/download)" : @"absent",
                    SGFlag(SGKeyMotionLowData, NO) ? @"allowed" : @"blocked on constrained networks"]);
                done(image, file, motion && !resource ? SGMotionArtistArtworkMetadataFailed : SGMotionArtistArtworkFinished);
            });
            };
            if (!motion) { assetsForResource(nil); return; }
            NSString *identifier = dig(match, @"id");
            lookUp([@"artist-resource\n" stringByAppendingString:identifier], assetsForResource, ^(void (^answer)(id, BOOL)) {
                SGLog(@"catalog artist %@: resource request id=%@ extend=editorialVideo", artist, identifier);
                NSString *url = [NSString stringWithFormat:@"https://amp-api.music.apple.com/v1/catalog/us/artists/%@?extend=editorialVideo", escaped(identifier)];
                askCatalog(url, @"data", YES, ^(NSArray *found, BOOL answered) {
                    NSDictionary *resource = nil;
                    for (id item in found) if ([dig(item, @"id") isEqual:identifier]) { resource = item; break; }
                    SGLog(@"catalog artist %@: resource id=%@ answered=%d editorialVideo=%d motionArtistSquare1x1=%d",
                        artist, identifier, answered, dig(resource, @"attributes/editorialVideo") != nil,
                        dig(resource, @"attributes/editorialVideo/motionArtistSquare1x1/video") != nil);
                    answer(resource, answered && resource != nil);
                });
            });
        });
    });
}
