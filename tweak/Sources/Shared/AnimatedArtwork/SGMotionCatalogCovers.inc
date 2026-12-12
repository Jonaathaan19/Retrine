static NSString *videoOf(NSDictionary *editorialVideo) {
    NSArray<NSString *> *names = @[@"motionTallVideo3x4", @"motionDetailTall", @"motionSquareVideo1x1", @"motionDetailSquare"];
    for (NSString *name in names) {
        id video = dig(editorialVideo, [name stringByAppendingString:@"/video"]);
        if ([video isKindOfClass:NSString.class] && [video length]) return video;
    }
    return nil;
}

// The master playlist names a stream per size and codec; the chosen stream's playlist names one file.
static void wholeFileOf(NSURL *master, CGFloat pixels, void (^answer)(id file, BOOL keep)) {
    fetch(requestFor(master), ^id(NSData *data) {
        NSString *uri = SGMotionStreamIn(textOf(data), pixels);
        return uri ? [NSURL URLWithString:uri relativeToURL:master].absoluteURL : nil;
    }, ^(NSURL *stream, NSInteger status) {
        if (!stream) {
            answer(nil, status == 200);
            return;
        }
        fetch(requestFor(stream), ^id(NSData *data) {
            NSString *uri = SGMotionWholeFileIn(textOf(data));
            return uri ? [NSURL URLWithString:uri relativeToURL:stream].absoluteURL : nil;
        }, ^(NSURL *file, NSInteger streamStatus) {
            answer(file, streamStatus == 200);
        });
    });
}

BOOL SGMotionValidEdition(id storefront, id identifier) {
    return [storefront isKindOfClass:NSString.class] && [storefront length] == 2 &&
        [storefront rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyz"] invertedSet]].location == NSNotFound &&
        [identifier isKindOfClass:NSString.class] && [identifier length] &&
        [identifier rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:@"0123456789"] invertedSet]].location == NSNotFound;
}

void SGAlbumCoverEditions(NSString *artist, NSString *album, void (^done)(NSArray *)) {
    NSString *creator = artistNameKey(artist), *title = SGMotionNameKey(album);
    if (!creator.length || !title.length) { done(@[]); return; }
    albumRecords(artist, album, ^(NSArray *records) {
        if (!records) { done(nil); return; }
        NSMutableArray *rows = [NSMutableArray array];
        NSMutableSet *seen = [NSMutableSet set];
        for (id record in records) {
            id attrs = dig(record, @"attributes"), identifier = dig(record, @"id");
            id name = dig(attrs, @"name"), author = dig(attrs, @"artistName");
            if (!SGMotionValidEdition(@"us", identifier) || [seen containsObject:identifier] ||
                ![author isKindOfClass:NSString.class] || ![artistNameKey(author) isEqual:creator] ||
                ![SGMotionNameKey(name) isEqual:title] || !videoOf(dig(attrs, @"editorialVideo"))) continue;
            NSMutableDictionary *row = [@{@"id":identifier, @"storefront":@"us", @"title":name} mutableCopy];
            id date = dig(attrs, @"releaseDate"), count = dig(attrs, @"trackCount"), art = dig(attrs, @"artwork/url");
            if ([date isKindOfClass:NSString.class] && [date length] >= 4) row[@"year"] = [date substringToIndex:4];
            if ([count isKindOfClass:NSNumber.class]) row[@"trackCount"] = count;
            if ([art isKindOfClass:NSString.class]) row[@"artwork"] = art;
            [rows addObject:row]; [seen addObject:identifier];
        }
        done(rows);
    });
}

static NSString *editionKey(NSString *store, NSString *identifier, CGFloat pixels) {
    return [NSString stringWithFormat:@"album\nedition\n%@\n%@\n%.0f", store, identifier, pixels];
}
static void requestEditionFile(SGMotionTicket *ticket, NSString *store, NSString *identifier, CGFloat pixels,
                               NSUInteger generation, NSURL *failed, void (^done)(NSURL *)) {
    NSString *key = editionKey(store, identifier, pixels);
    setUp();
    BOOL reused = sg_kept[key] != nil;
    lookUp(key, ^(NSURL *remote) {
        if (ticket.cancelled) return;
        if (!remote || sg_generation != generation || [remote isEqual:failed]) { done(nil); return; }
        ticket.child = SGMotionRequestFile(remote, ^(NSURL *file) {
            if (ticket.cancelled) return;
            if (sg_generation != generation) { done(nil); return; }
            if (file) { done(file); return; }
            if (sg_kept[key] == remote) {
                [sg_kept removeObjectForKey:key];
                [sg_keptOrder removeObject:key];
            }
            if ([sg_albumAnswers[key][@"url"] isEqual:remote.absoluteString]) {
                [sg_albumAnswers removeObjectForKey:key];
                saveAlbumAnswers();
            }
            if (reused && !failed) requestEditionFile(ticket, store, identifier, pixels, generation, remote, done);
            else done(nil);
        });
    }, ^(void (^answer)(id, BOOL)) {
        NSString *address = [NSString stringWithFormat:@"https://amp-api.music.apple.com/v1/catalog/%@/albums/%@?extend=editorialVideo", store, identifier];
        askCatalog(address, @"data", YES, ^(NSArray *records, BOOL answered) {
            for (id record in records) {
                if (![dig(record, @"id") isEqual:identifier]) continue;
                NSString *video = videoOf(dig(record, @"attributes/editorialVideo"));
                NSURL *master = video ? [NSURL URLWithString:video] : nil;
                if (master) { wholeFileOf(master, pixels, ^(id file, BOOL keep) { answer(file, file && keep); }); return; }
            }
            answer(nil, NO);
        });
    });
}

SGMotionTicket *SGMotionExactEdition(NSString *store, NSString *identifier, CGFloat pixels, void (^done)(NSURL *)) {
    SGMotionTicket *ticket = [SGMotionTicket new];
    if (!SGMotionValidEdition(store, identifier)) { done(nil); return ticket; }
    requestEditionFile(ticket, store, identifier, pixels, sg_generation, nil, done);
    return ticket;
}

void SGMotionAlbumCover(NSString *artist, NSString *album, CGFloat pixels, void (^done)(NSURL *file)) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ SGMotionAlbumCover(artist, album, pixels, done); });
        return;
    }
    SGMotionRequestAlbumCover(artist, album, pixels, done);
}

SGMotionTicket *SGMotionRequestAlbumCover(NSString *artist, NSString *album, CGFloat pixels, void (^done)(NSURL *file)) {
    return SGMotionRequestSongCover(artist, album, nil, nil, nil, pixels, done);
}
