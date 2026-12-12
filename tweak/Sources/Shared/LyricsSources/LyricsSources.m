// The chain: sources asked in order or all at once, with timed lyrics answering promptly.
//
// Stopping at the first answer is what makes the lyrics card under the player appear at all. For a
// track Spotify has no lyrics of its own for, the card is only offered when the answer to Spotify's
// lyrics request arrives within about a second of the player building its list of cards; a walk that
// went on through every source for word timing took three seconds and more, and the card never came.
// Word timing first (the default) answers just as soon, then keeps looking for finer timing,
// keeping source priority for ties. All at once keeps the first word-timed answer to arrive.
#import "Core/SGCore.h"
#import "LyricsSources.h"
#import "LyricsHosts.h"
#import "Shared/Lyrics/Lyrics.h"
#import "Shared/Lyrics/LyricsStore.h"
#import "Shared/LocalFiles/LocalFiles.h"
#import "Shared/LocalFiles/LocalLyrics.h"
#import "Settings/SGPageStyle.h"
#import "Headers/SPTPlayer.h"
#import <errno.h>
#import <stdatomic.h>

static const NSTimeInterval kTimeout = SGLyricsRequestTimeoutSeconds;
static const NSUInteger kKeptTracks = 40;

BOOL SGLyricsMayStartRequest(void) {
    return UIApplication.sharedApplication.applicationState == UIApplicationStateActive || SGLyricsBackgroundNeeded();
}

@implementation SGLyricsLink
@end

// Only an interrupted prefetch carries its completed provider replies into the next walk.
@interface SGLyricsResult ()
@property (nonatomic) BOOL resumed;
@property (nonatomic, copy) NSDictionary<NSString *, id> *prefetchReplies;
@end

@interface SGLyricsQuery ()
@property (nonatomic, copy) NSDictionary<NSString *, id> *prefetchReplies;
@end

@implementation SGLyricsResult
@end

@implementation SGLyricsQuery
@end

@implementation SGLyricsProvider
@end

static SGLyricsRequestContext *invoke(SGLyricsRequestContext *context, SGLyricsProvider *provider, SGLyricsQuery *query, BOOL (^current)(void), void (^done)(SGLyricsResult *, BOOL)) {
    SGLyricsQuery *invocation = [SGLyricsQuery new];
    invocation.trackID = query.trackID;
    invocation.title = query.title; invocation.artist = query.artist; invocation.album = query.album;
    invocation.seconds = query.seconds;
    invocation.requestContext = context;
    // One deadline covers the entire adapter, including token/ISRC/search/lyrics subrequests.
    // A late provider callback cannot re-enter the walk after it has fallen through.
    __block BOOL completed = NO;
    dispatch_source_t deadline = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    void (^complete)(SGLyricsResult *, BOOL) = ^(SGLyricsResult *result, BOOL failed) {
        if (completed) return;
        completed = YES;
        dispatch_source_cancel(deadline);
        dispatch_source_set_event_handler(deadline, nil);
        [context finishRequests];
        done(result, failed);
    };
    dispatch_source_set_timer(deadline, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kTimeout * NSEC_PER_SEC)),
                              DISPATCH_TIME_FOREVER, 0);
    dispatch_source_set_event_handler(deadline, ^{
        [context cancelRequests];
    });
    [context onCancel:^{
        if (NSThread.isMainThread) complete(nil, YES);
        else dispatch_async(dispatch_get_main_queue(), ^{ complete(nil, YES); });
    }];
    dispatch_resume(deadline);
    provider.ask(invocation, ^(SGLyricsResult *result) {
        void (^deliver)(void) = ^{
            if (completed || context.cancelled) return;
            SGLyricsAsk search = context.emptyNameSearch;
            NSString *title = !result && !context.failed && search && (!current || current())
                ? SGLyricsBareTitleWithOptions(invocation.title, YES) : invocation.title;
            if (title.length && ![title isEqualToString:invocation.title]) {
                invocation.title = title;
                context.emptyNameSearch = nil;
                search(invocation, ^(SGLyricsResult *retry) {
                    void (^finish)(void) = ^{ if (!completed && !context.cancelled) complete(retry, context.failed); };
                    if (NSThread.isMainThread) finish();
                    else dispatch_async(dispatch_get_main_queue(), finish);
                });
            } else complete(result, context.failed);
        };
        if (NSThread.isMainThread) deliver();
        else dispatch_async(dispatch_get_main_queue(), deliver);
    });
    return context;
}

static BOOL providerConfirmedMiss(SGLyricsProvider *provider, SGLyricsRequestContext *context, SGLyricsResult *result, BOOL failed) {
    if (failed || context.cancelled) return NO;
    if ([provider.key isEqualToString:SGImportedLRCKey]) return YES;
    if (([provider.key isEqualToString:SGSpicyLyricsKey] && !SGSpicyLyricsKeySet()) ||
        ([provider.key isEqualToString:@"deezer"] && !SGDeezerARLSet())) return YES;
    if (result.karaokeLines.count || result.texts.count || result.instrumental) return YES;
    return context.definiteMiss || context.emptyNameSearch != nil;
}

static SGLyricsRequestContext *invokeWalk(SGLyricsProvider *provider, SGLyricsQuery *query, BOOL (^current)(void),
                                          void (^done)(SGLyricsResult *, BOOL, BOOL)) {
    id cached = provider.key ? query.prefetchReplies[provider.key] : nil;
    if (cached) {
        done(cached == NSNull.null ? nil : cached, NO, YES);
        return SGLyricsRequestContext.new;
    }
    if (SGLyricsRemotePathBlocked() && ![provider.key isEqualToString:SGImportedLRCKey]) {
        SGLyricsRequestContext *context = SGLyricsRequestContext.new;
        [context noteFailure:YES];
        done(nil, YES, NO);
        return context;
    }
    SGLyricsRequestContext *context = SGLyricsRequestContext.new;
    return invoke(context, provider, query, current, ^(SGLyricsResult *result, BOOL failed) {
        done(result, failed, providerConfirmedMiss(provider, context, result, failed));
    });
}

SGLyricsRequestContext *SGLyricsInvoke(SGLyricsProvider *provider, SGLyricsQuery *query, BOOL (^current)(void), void (^done)(SGLyricsResult *, BOOL)) {
    return invokeWalk(provider, query, current, ^(SGLyricsResult *result, BOOL failed, BOOL confirmedMiss) {
        done(result, failed);
    });
}

SGLyricsRequestContext *SGLyricsAskDownloaded(NSString *key, SGLyricsQuery *query,
    void (^done)(SGBulkReply, SGLyricsResult *, NSTimeInterval)) {
    SGLyricsProvider *provider = SGLyricsProviderFor(key);
    SGLyricsRequestContext *context = SGLyricsRequestContext.new;
    context.bulk = YES;
    return invoke(context, provider, query, nil, ^(SGLyricsResult *result, BOOL failed) {
        SGBulkReply reply = SGBulkTemporary;
        if (result.karaokeLines.count) {
            SGLyricsTypes filter = SGLyricsSourceTypes(key);
            SGKaraokeTiming timing = SGKaraokeLinesTiming(result.karaokeLines);
            reply = ((filter == SGLyricsTypesWords && timing != SGKaraokeTimingWords) ||
                (filter == SGLyricsTypesSynced && timing == SGKaraokeTimingNone)) ? SGBulkFiltered : SGBulkFound;
            result = SGLyricsSnapshot(result);
            if (!result.provider) result.provider = provider.name;
        } else if (context.credentialRejected) reply = SGBulkCredentialRejected;
        else if (context.rateLimitUntil > 0) reply = SGBulkRateLimited;
        else if (!failed && (context.definiteMiss || context.emptyNameSearch || result.instrumental)) reply = SGBulkMiss;
        done(reply, result, context.rateLimitUntil);
    });
}

static SGLyricsRequestContext *invokePin(NSNumber *pin, BOOL alsong, SGLyricsQuery *query, BOOL (^current)(void),
                      void (^done)(SGLyricsResult *, BOOL, BOOL)) {
    SGLyricsProvider *provider = [SGLyricsProvider new];
    provider.ask = ^(SGLyricsQuery *invocation, void (^answer)(SGLyricsResult *)) {
        if (alsong) SGAlsongSheetIn(invocation.requestContext, pin.stringValue, answer);
        else SGLrcLibGetIDIn(invocation.requestContext, pin, answer);
    };
    return invokeWalk(provider, query, current, done);
}

SGLyricsResult *SGLyricsSnapshot(SGLyricsResult *result) {
    if (!result) return nil;
    SGLyricsResult *copy = [SGLyricsResult new];
    copy.provider = result.provider; copy.pageProvider = result.pageProvider;
    copy.creditLinks = result.creditLinks; copy.creditRequired = result.creditRequired;
    copy.synced = result.synced; copy.wordTimed = result.wordTimed;
    copy.starts = result.starts; copy.texts = result.texts; copy.karaokeLines = result.karaokeLines;
    copy.title = result.title; copy.artist = result.artist; copy.album = result.album; copy.seconds = result.seconds;
    copy.instrumental = result.instrumental; copy.picked = result.picked; copy.provisional = result.provisional;
    copy.selection = result.selection; copy.fetchedAt = result.fetchedAt; copy.destination = result.destination;
    copy.walkLease = result.walkLease;
    copy.offlineCopy = result.offlineCopy;
    copy.sourceChoice = result.sourceChoice; copy.recordID = result.recordID;
    return copy;
}

static SGLyricsResult *pickedSnapshot(SGLyricsResult *result) {
    result = SGLyricsSnapshot(result);
    if (!result.texts.count && result.karaokeLines.count) {
        NSArray *starts, *texts;
        SGLyricsPageLines(result.karaokeLines, &starts, &texts);
        result.starts = starts; result.texts = texts;
        result.synced = SGKaraokeLinesTiming(result.karaokeLines) != SGKaraokeTimingNone;
    }
    result.picked = YES;
    result.selection = nil;
    result.destination = nil;
    result.walkLease = nil;
    result.offlineCopy = NO;
    result.provisional = NO;
    return result;
}

#import "Shared/LyricsSources/LyricsTransport.inc"

// A pause this long between two lines gets a ♪, so Spotify's page does not hold the last one.
static const NSInteger kBreakMs = 3000;

void SGLyricsPageLines(NSArray<SGKaraokeLine *> *lines, NSArray<NSNumber *> **starts, NSArray<NSString *> **texts) {
    NSMutableArray<NSNumber *> *at = [NSMutableArray array];
    NSMutableArray<NSString *> *said = [NSMutableArray array];
    SGKaraokeLine *last = nil;
    for (SGKaraokeLine *line in lines) {
        if (last && line.start - last.end >= kBreakMs) {
            [at addObject:@(last.end)];
            [said addObject:@"♪"];
        }
        NSString *text = SGKaraokeLineText(line);
        // The backing vocals read on the same line on Spotify's own page, which has one row a line.
        if (line.backing) text = [text stringByAppendingFormat:@" %@", SGKaraokeLineText(line.backing)];
        [at addObject:@(line.start)];
        [said addObject:text];
        last = line;
    }
    if (last) {
        [at addObject:@(last.end)];
        [said addObject:@""];
    }
    *starts = at;
    *texts = said;
}

#pragma mark - what is known about the track

// The player knows every track it has played by name, which is what every source but Musixmatch
// searches by. The track is looked up by id rather than compared with the one playing now: a lyrics
// request often lands a beat before the player moves on to its track, and comparing then left the
// query nameless. A track the player has not reported starts with nothing, and the first source
// that matches by id fills the rest in.
// Main queue. Small: a name is only needed until the track's walk has started.
static NSCache<NSString *, NSArray<NSString *> *> *sg_names;

void SGLyricsNoteTrackNames(NSString *trackID, NSString *title, NSString *artist) {
    if (!trackID.length || !title.length || !artist.length) return;
    if (!sg_names) {
        sg_names = [NSCache new];
        sg_names.countLimit = 64;
    }
    [sg_names setObject:@[title, artist] forKey:trackID];
}

SGLyricsQuery *SGLyricsQueryFor(NSString *trackID) {
    SGLyricsQuery *query = [SGLyricsQuery new];
    query.trackID = trackID;
    // A local file is named by its own key: its tags, and the names the user gave it over them.
    NSDictionary *local = SGLocalFileInfo(trackID);
    if (local) {
        query.title = local[@"title"];
        query.artist = local[@"artist"];
        query.album = local[@"album"];
        query.seconds = [local[@"seconds"] integerValue];
        return query;
    }
    SPTPlayerTrack *track = SGKaraokeTrackFor(trackID);
    if (!track) {
        NSArray<NSString *> *names = [sg_names objectForKey:trackID];
        query.title = names.firstObject;
        query.artist = names.lastObject;
        return query;
    }
    query.title = track.trackTitle;
    query.artist = track.artistName;
    NSDictionary<NSString *, NSString *> *metadata = track.metadata;
    // With "every track" on, the metadata hook has just noted Spotify's own verdict and forced has_lyrics on;
    // off, nothing notes it and has_lyrics is Spotify's own.
    id has = metadata[@"has_lyrics"];
    if (has && SGLyricsSpotifyHas(trackID) < 0) SGLyricsNoteSpotifyHas(trackID, [@"true" isEqual:has]);
    id album = metadata[@"album_title"];
    id length = metadata[@"duration"];
    if ([album isKindOfClass:NSString.class]) query.album = album;
    if ([length respondsToSelector:@selector(integerValue)]) query.seconds = [length integerValue] / 1000;
    return query;
}

static void learnFrom(SGLyricsQuery *query, SGLyricsResult *result) {
    if (!query.title.length && result.title.length) query.title = result.title;
    if (!query.artist.length && result.artist.length) query.artist = result.artist;
    if (!query.album.length && result.album.length) query.album = result.album;
    if (query.seconds <= 0 && result.seconds > 0) query.seconds = result.seconds;
}

#pragma mark - the walk

// Main queue only, except sg_missing and sg_credits.
@interface SGLyricsInterest : NSObject
@property (nonatomic, copy) NSString *track;
@property (nonatomic, strong) id owner;
@property (nonatomic, copy) BOOL (^valid)(void);
@property (nonatomic, copy) void (^completion)(SGLyricsResult *, BOOL retired);
@property (nonatomic) BOOL advance, retired;
@end
@implementation SGLyricsInterest
@end

extern id SGLyricsResolveAnswer(NSString *track, NSArray **display, BOOL *protectedAnswer);
extern void SGKaraokeReconcile(NSString *track, SGLyricsInterest *interest);
extern SGLyricsInterest *SGKaraokeAssignedInterest(NSString *track);
extern void SGKaraokeLeavePlayback(NSString *track);
extern void SGKaraokePruneRequests(void);
extern NSArray *SGKaraokeInstalledLines(NSString *track);

SGLyricsInterest *SGLyricsNewInterest(NSString *track, id owner, BOOL (^valid)(void)) {
    SGLyricsInterest *interest = [SGLyricsInterest new];
    interest.track = track;
    interest.owner = owner ?: [NSObject new];
    interest.valid = valid;
    return interest;
}

BOOL SGLyricsInterestCurrent(SGLyricsInterest *interest) {
    return interest && !interest.retired && (!interest.valid || interest.valid());
}

BOOL SGLyricsInterestForTrack(SGLyricsInterest *interest, NSString *track) {
    return [interest.track isEqual:track];
}

BOOL SGLyricsMayStart(SGLyricsInterest *interest) {
    return SGLyricsInterestCurrent(interest) && SGLyricsMayStartRequest();
}

static void settle(NSArray<SGLyricsInterest *> *interests, SGLyricsResult *answer, BOOL retired) {
    NSMutableArray<dispatch_block_t> *deliveries = [NSMutableArray array];
    for (SGLyricsInterest *interest in interests) {
        void (^done)(SGLyricsResult *, BOOL) = interest.completion;
        interest.completion = nil;
        if (done) [deliveries addObject:^{
            BOOL skipped = retired || !SGLyricsInterestCurrent(interest);
            interest.retired = YES;
            done(skipped ? nil : answer, skipped);
        }];
    }
    for (dispatch_block_t deliver in deliveries) deliver();
}

static NSMutableDictionary<NSString *, id> *sg_kept;
static NSMutableDictionary<NSString *, NSMutableArray *> *sg_waiting;
NSNotificationName const SGLyricsPlaybackRequestsDidIdleNotification = @"spotifyglass.lyrics.playbackRequestsDidIdle";
static void playbackRequestEnded(void) {
    static BOOL queued;
    if (queued || sg_waiting.count) return;
    queued = YES;
    // A retiring walk can synchronously restart or deliver into another fetch.
    dispatch_async(dispatch_get_main_queue(), ^{
        queued = NO;
        if (!SGLyricsPlaybackRequestsActive())
            [NSNotificationCenter.defaultCenter postNotificationName:SGLyricsPlaybackRequestsDidIdleNotification object:nil];
    });
}

static NSMutableArray *takeWaiters(NSString *track) {
    NSMutableArray *waiting = sg_waiting[track];
    if (waiting) {
        [sg_waiting removeObjectForKey:track];
        playbackRequestEnded();
    }
    return waiting;
}

static NSMutableArray *takePendingRecipients(NSString *track) {
    NSMutableArray *pending = nil;
    for (SGLyricsInterest *interest in takeWaiters(track)) {
        if (!interest.completion) continue;
        if (!pending) pending = [NSMutableArray array];
        [pending addObject:interest];
    }
    return pending;
}
@class SGLyricsWalk;
static NSMutableDictionary<NSString *, SGLyricsWalk *> *sg_walks;
static NSString *sg_playing;
static NSObject *sg_visit;
static void trimKept(NSString *track);
// A definite miss carries its originating selection to a later Spotify timing request.
static NSMutableDictionary<NSString *, id> *sg_missing;
static NSMutableSet<NSString *> *sg_failed;
static NSMutableSet<NSString *> *sg_spotifyFailed;
static NSMutableDictionary<NSString *, NSNumber *> *sg_pins;
// ALSong pins stored separately from LRCLIB's sg_pins, sharing sg_pins' lock and combined 500-pin cap.
static NSMutableDictionary<NSString *, NSNumber *> *sg_alsongPins;
// A request, walk or pending callback owns its stamp and the stamp owns the
// canonical track key. With no reader there is no generation to remember.
static NSMapTable<NSString *, SGLyricsPinStamp *> *sg_pinGenerations;
// Main-owned, only outstanding preparations. Tokens distinguish overlapping choices for one track.
static NSMutableDictionary<NSString *, NSObject *> *sg_pinSelections;
NSNotificationName const SGLyricsPinDidChangeNotification = @"spotifyglass.lyrics.pinDidChange";
NSNotificationName const SGLyricsDidReloadNotification = @"spotifyglass.lyrics.didReload";
static NSMutableDictionary<NSString *, NSString *> *sg_credits;
// Spotify's own has_lyrics per track, as its metadata said. The player's metadata is read many
// times a second while a list scrolls, so a value already noted costs one lookup and no write.
static NSMutableDictionary<NSString *, NSNumber *> *sg_spotifyHas;
static const NSUInteger kNotedTracks = 200;
static const NSUInteger kMissingTracks = 200;

// Main queue; missing marks outlive the answer cache, but not an unlimited number of completed tracks.
static void pruneMissing(NSString *newest) {
    NSString *playing = SGKaraokePlayingTrack();
    @synchronized (sg_missing) {
        NSMutableSet<NSString *> *completed = [NSMutableSet setWithArray:sg_missing.allKeys];
        [completed minusSet:[NSSet setWithArray:sg_waiting.allKeys]];
        NSUInteger count = completed.count;
        for (NSString *track in completed) {
            if (count <= kMissingTracks) break;
            if ([track isEqualToString:playing] || [track isEqualToString:newest]) continue;
            [sg_missing removeObjectForKey:track];
            if (sg_kept[track] == NSNull.null) [sg_kept removeObjectForKey:track];
            count--;
        }
    }
}

static NSNumber *positivePinNumber(id value) {
    if ([value isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID()) return nil;
    NSString *decimal = SGLyricsDecimalID(value);
    if (!decimal.length) return nil;
    errno = 0;
    char *end = NULL;
    long long parsed = strtoll(decimal.UTF8String, &end, 10);
    if (errno == ERANGE || !end || *end != '\0' || parsed <= 0) return nil;
    return @(parsed);
}

// Under sg_pins' lock: both pin stores as they stand.
static void savePins(void) {
    [NSUserDefaults.standardUserDefaults setObject:[sg_pins copy] forKey:SGKeyLyricsPins];
    [NSUserDefaults.standardUserDefaults setObject:[sg_alsongPins copy] forKey:SGKeyLyricsAlsongPins];
}

static void loadPins(void) {
    @synchronized (sg_pins) {
        NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
        [sg_pins removeAllObjects];
        [sg_alsongPins removeAllObjects];
        id stored = [defaults objectForKey:SGKeyLyricsPins];
        if ([stored isKindOfClass:NSDictionary.class]) {
            for (id track in stored) {
                if (sg_pins.count >= 500) break;
                NSNumber *pin = [stored[track] isKindOfClass:NSNumber.class] ? positivePinNumber(stored[track]) : nil;
                if ([track isKindOfClass:NSString.class] && [track length] && pin) sg_pins[track] = pin;
            }
        }
        id alsong = [defaults objectForKey:SGKeyLyricsAlsongPins];
        if ([alsong isKindOfClass:NSArray.class]) {
            // Migrate legacy array of ALSong track IDs out of SGKeyLyricsPins into its own dictionary.
            for (id track in alsong) {
                if ([track isKindOfClass:NSString.class] && sg_pins[track]) {
                    sg_alsongPins[track] = sg_pins[track];
                    [sg_pins removeObjectForKey:track];
                }
            }
            savePins();
        } else if ([alsong isKindOfClass:NSDictionary.class]) {
            BOOL splitChanged = NO;
            for (id track in alsong) {
                NSNumber *pin = [alsong[track] isKindOfClass:NSNumber.class] ? positivePinNumber(alsong[track]) : nil;
                if (![track isKindOfClass:NSString.class] || ![track length] || !pin) continue;
                if (sg_pins[track]) {
                    [sg_pins removeObjectForKey:track];
                    splitChanged = YES;
                } else if (sg_pins.count + sg_alsongPins.count >= 500) {
                    continue;
                }
                sg_alsongPins[track] = pin;
            }
            if (splitChanged) savePins();
        }
    }
}

static void setUp(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sg_kept = [NSMutableDictionary dictionary];
        sg_waiting = [NSMutableDictionary dictionary];
        sg_walks = [NSMutableDictionary dictionary];
        [NSNotificationCenter.defaultCenter addObserverForName:SGLyricsCredentialDidChange object:nil queue:nil
            usingBlock:^(NSNotification *note) { SGLyricsRevokeChangedRefreshes(); }];
        sg_missing = [NSMutableDictionary dictionary];
        sg_failed = [NSMutableSet set];
        sg_spotifyFailed = [NSMutableSet set];
        sg_credits = [NSMutableDictionary dictionary];
        sg_spotifyHas = [NSMutableDictionary dictionary];
        sg_pins = [NSMutableDictionary dictionary];
        sg_alsongPins = [NSMutableDictionary dictionary];
        sg_pinGenerations = [NSMapTable weakToWeakObjectsMapTable];
        sg_pinSelections = [NSMutableDictionary dictionary];
        loadPins();
    });
}

static NSNumber *pinForTrack(NSString *trackID, BOOL *alsong) {
    if (!trackID) { if (alsong) *alsong = NO; return nil; }
    setUp();
    @synchronized (sg_pins) {
        NSNumber *alsongPin = sg_alsongPins[trackID];
        if (alsongPin) { if (alsong) *alsong = YES; return alsongPin; }
        if (alsong) *alsong = NO;
        return sg_pins[trackID];
    }
}

BOOL SGLyricsPinIsAlsong(NSString *trackID) {
    if (!trackID) return NO;
    setUp();
    @synchronized (sg_pins) { return sg_alsongPins[trackID] != nil; }
}

NSNumber *SGLyricsPinnedID(NSString *trackID) {
    return pinForTrack(trackID, NULL);
}

SGLyricsPinStamp *SGLyricsPinGeneration(NSString *trackID) {
    if (!trackID) return nil;
    setUp();
    @synchronized (sg_pins) {
        SGLyricsPinStamp *stamp = [sg_pinGenerations objectForKey:trackID];
        if (!stamp) {
            stamp = @[[trackID copy], NSUUID.UUID.UUIDString];
            [sg_pinGenerations removeObjectForKey:trackID];
            [sg_pinGenerations setObject:stamp forKey:stamp.firstObject];
        }
        return stamp;
    }
}

void SGLyricsInvalidateDelivery(NSString *trackID) {
    if (!trackID.length) return;
    setUp();
    SGLyricsRetire(trackID);
    @synchronized (sg_pins) {
        [sg_pinGenerations removeObjectForKey:trackID];
    }
}

static void whenNamed(NSString *trackID, NSTimeInterval waited, NSMutableArray *waiting);

static BOOL pinResult(NSString *trackID, NSDictionary *record, SGLyricsResult *result, BOOL alsong) {
    if (!trackID.length || ![record isKindOfClass:NSDictionary.class]) return NO;
    // The menu may hand back its shaped entry or the raw record it carries.
    if ([record[@"record"] isKindOfClass:NSDictionary.class]) record = record[@"record"];
    id rawID = record[@"id"];
    NSNumber *identifier = [rawID isKindOfClass:NSNumber.class] ? positivePinNumber(rawID) : nil;
    if (!identifier) return NO;
    if (!result.instrumental && !result.karaokeLines.count) return NO;
    setUp();
    SGLyricsRetire(trackID);
    SGLyricsDropChoice(trackID, SGLyricsChosenSource(trackID));
    @synchronized (sg_pins) {
        if (alsong) {
            [sg_pins removeObjectForKey:trackID];
            sg_alsongPins[trackID] = identifier;
        } else {
            [sg_alsongPins removeObjectForKey:trackID];
            sg_pins[trackID] = identifier;
        }
        while (sg_pins.count + sg_alsongPins.count > 500) {
            NSString *evict = nil;
            NSMutableDictionary *from = nil;
            for (NSString *other in sg_pins) {
                if (![other isEqualToString:trackID]) { evict = other; from = sg_pins; break; }
            }
            if (!evict) {
                for (NSString *other in sg_alsongPins) {
                    if (![other isEqualToString:trackID]) { evict = other; from = sg_alsongPins; break; }
                }
            }
            if (!evict) break;
            [from removeObjectForKey:evict];
        }
        savePins();
    }
    NSArray *waiting = takeWaiters(trackID);
    SGKaraokeForgetLyrics(trackID);
    trimKept(trackID);
    result.recordID = identifier;
    sg_kept[trackID] = result;
    @synchronized (sg_missing) { [sg_missing removeObjectForKey:trackID]; }
    SGKaraokeKeepSourceLines(trackID, result.karaokeLines ?: @[], result);
    [NSNotificationCenter.defaultCenter postNotificationName:SGLyricsPinDidChangeNotification object:trackID];
    settle(waiting, result, NO);
    return YES;
}

void SGLyricsPickRecord(NSString *trackID, NSDictionary *record, BOOL (^current)(void), void (^done)(BOOL)) {
    if (!trackID.length || ![record isKindOfClass:NSDictionary.class]) { done(NO); return; }
    setUp();
    trackID = [trackID copy];
    record = [record[@"record"] isKindOfClass:NSDictionary.class] ? record[@"record"] : record;
    record = [record copy];
    NSObject *selection = [NSObject new];
    sg_pinSelections[trackID] = selection;
    SGLyricsPinStamp *generation = SGLyricsPinGeneration(trackID);
    SGLyricsTransform(^id { return SGLrcLibRecordResult(record); }, ^(SGLyricsResult *result) {
        BOOL latest = sg_pinSelections[trackID] == selection;
        if (latest) [sg_pinSelections removeObjectForKey:trackID];
        BOOL valid = latest && [generation isEqual:SGLyricsPinGeneration(trackID)] && (!current || current());
        done(valid && pinResult(trackID, record, result, NO));
    });
}

void SGLyricsPickAlsong(NSString *trackID, NSString *identifier, BOOL (^current)(void), void (^done)(BOOL)) {
    NSString *decimal = [identifier isKindOfClass:NSString.class] ? SGLyricsDecimalID(identifier) : nil;
    NSNumber *pin = decimal ? positivePinNumber(decimal) : nil;
    if (!trackID.length || !pin) { done(NO); return; }
    setUp();
    trackID = [trackID copy];
    NSObject *selection = [NSObject new];
    sg_pinSelections[trackID] = selection;
    SGLyricsPinStamp *generation = SGLyricsPinGeneration(trackID);
    SGAlsongGetID(decimal, ^(SGLyricsResult *result) {
        BOOL latest = sg_pinSelections[trackID] == selection;
        if (latest) [sg_pinSelections removeObjectForKey:trackID];
        BOOL valid = latest && [generation isEqual:SGLyricsPinGeneration(trackID)] && (!current || current());
        done(valid && pinResult(trackID, @{@"id": pin}, result, YES));
    });
}

static void reloadTrack(NSString *trackID, BOOL unpin) {
    if (!trackID.length) return;
    setUp();
    SGLyricsRetire(trackID);
    @synchronized (sg_pins) {
        if (unpin) {
            [sg_pins removeObjectForKey:trackID];
            [sg_alsongPins removeObjectForKey:trackID];
            savePins();
        }
    }
    [sg_kept removeObjectForKey:trackID];
    @synchronized (sg_missing) { [sg_missing removeObjectForKey:trackID]; }
    @synchronized (sg_credits) { [sg_credits removeObjectForKey:trackID]; }
    // A new waiter array retires the old walk while keeping everyone who still needs its answer.
    NSMutableArray *waiting = takePendingRecipients(trackID);
    SGKaraokeForgetLyrics(trackID);
    [NSNotificationCenter.defaultCenter postNotificationName:unpin ? SGLyricsPinDidChangeNotification : SGLyricsDidReloadNotification object:trackID];
    if (waiting) {
        sg_waiting[trackID] = waiting;
        whenNamed(trackID, 0, waiting);
    }
    SGKaraokeRequestLyrics(trackID);
}

void SGLyricsUnpin(NSString *trackID) { reloadTrack(trackID, YES); }
void SGLyricsReload(NSString *trackID) { reloadTrack(trackID, NO); }

// Whether the source's lines are better than what the walk already has: any lines beat none, and
// finer timing beats coarser — words timed beat a line's start, which beats plain text. Read off the
// lines themselves, which say how they were really timed, rather than off what the source claimed.
static BOOL betterLines(SGLyricsResult *merged, SGLyricsResult *fresh) {
    if (!fresh.karaokeLines.count) return NO;
    return !merged.karaokeLines.count || SGKaraokeLinesTiming(fresh.karaokeLines) < SGKaraokeLinesTiming(merged.karaokeLines);
}

// The same for the text Spotify's own page shows: any text beats none, timed beats untimed.
static BOOL betterTexts(SGLyricsResult *merged, SGLyricsResult *fresh) {
    if (!fresh.texts.count) return NO;
    return !merged.texts.count || (fresh.synced && !merged.synced);
}

// How long a lyrics request waits for the player to name its track before the walk starts without a
// name. The request routinely lands a few hundred milliseconds before the player reports the track
// it belongs to, and a walk started in that gap passes over every source that searches by name.
static const NSTimeInterval kNameWait = 1.5, kNamePoll = 0.1;

static BOOL named(SGLyricsQuery *query) {
    return query.title.length && query.artist.length;
}

// The credits that carry links or must show, by their text, as their sources answered. Main queue.
static NSMutableDictionary<NSString *, SGLyricsResult *> *sg_noted;
static const NSUInteger kNotedCredits = 100;

void SGLyricsNoteCredit(SGLyricsResult *result) {
    if (!result.provider.length || !(result.creditRequired || result.creditLinks.count)) return;
    if (!sg_noted) sg_noted = [NSMutableDictionary dictionary];
    if (sg_noted.count >= kNotedCredits) [sg_noted removeAllObjects];
    SGLyricsResult *credit = [SGLyricsResult new];
    credit.provider = result.provider;
    credit.creditLinks = result.creditLinks;
    credit.creditRequired = result.creditRequired;
    sg_noted[credit.provider] = credit;
}

BOOL SGLyricsCreditRequired(NSString *credit) {
    return credit && sg_noted[credit].creditRequired;
}

NSArray<SGLyricsLink *> *SGLyricsCreditLinks(NSString *text) {
    if (!text.length) return nil;
    SGLyricsResult *exact = sg_noted[text];
    if (exact) return exact.creditLinks;
    // The longest credit the text holds, so "Spicy Lyrics, synced by a" is not read as a shorter one.
    SGLyricsResult *found = nil;
    for (NSString *credit in sg_noted) {
        if ([text containsString:credit] && credit.length > found.provider.length) found = sg_noted[credit];
    }
    return found.creditLinks;
}

void SGLyricsOpenCreditLinks(NSArray<SGLyricsLink *> *links, UIView *from) {
    if (!links.count) return;
    if (links.count == 1) {
        [UIApplication.sharedApplication openURL:links.firstObject.url options:@{} completionHandler:nil];
        return;
    }
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:nil message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    for (SGLyricsLink *link in links) {
        NSURL *url = link.url;
        [sheet addAction:[UIAlertAction actionWithTitle:link.title style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:SGL(@"common.cancel", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = from;
    sheet.popoverPresentationController.sourceRect = from.bounds;
    SGPresentDark(sheet);
    [SGTopController() presentViewController:sheet animated:YES completion:nil];
}

// One walk down the order for one track.
@interface SGLyricsWalk : NSObject
@property (nonatomic, copy) NSArray<NSString *> *order;
@property (nonatomic) NSUInteger index;
@property (nonatomic) BOOL typeFirst;
@property (nonatomic) BOOL concurrent, finished, instrumental;
@property (nonatomic) BOOL budgetReached;
@property (nonatomic) BOOL deferred;
@property (nonatomic, strong) NSMutableSet<NSString *> *started, *inFlight;
@property (nonatomic, strong) dispatch_source_t hedgeTimer, budgetTimer;
@property (nonatomic, strong) NSMutableSet<SGLyricsRequestContext *> *invocations;
@property (nonatomic) BOOL answered;
@property (nonatomic, copy) NSArray<NSString *> *originalOrder;
@property (nonatomic) NSUInteger lineRank, pageRank;
@property (nonatomic) SGKaraokeTiming pageTiming;
@property (nonatomic, strong) SGLyricsQuery *query;
@property (nonatomic, strong) SGLyricsResult *merged;
// Released once; sg_walks and the delivery generation remain the identity after they are drained.
@property (nonatomic, strong) NSMutableArray *waiting;
// Sources that needed a name the query did not have when their turn came.
@property (nonatomic, strong) NSMutableArray<NSString *> *passedOver;
@property (nonatomic, strong) SGLyricsPinStamp *generation;
@property (nonatomic) NSUInteger retries;
@property (nonatomic, copy) void (^remainingRecoveryRequests)(SGLyricsWalk *);
@property (nonatomic, strong) SGLyricsLease *lease;
@property (nonatomic, copy) NSArray *selection;
@property (nonatomic, strong) SGLyricsResult *offline;
@property (nonatomic, strong) SGLyricsDiskRecord *destination;
@property (nonatomic) BOOL awaitingName;
@property (nonatomic, strong) NSMutableSet<NSString *> *failures;
@property (nonatomic, strong) NSMutableSet<NSString *> *confirmedMisses;
@property (nonatomic, strong) NSMutableDictionary<NSString *, SGLyricsResult *> *answers;
@property (nonatomic, strong) NSMutableArray<NSString *> *sequence;
@property (nonatomic, strong) SGLyricsResult *pending;
@property (nonatomic, strong) NSNumber *pin;
@property (nonatomic) BOOL pinAlsong, pinnedAnswered, unconfirmedPinMiss, replaying, terminal, settled, retryScheduled;
// The source picked for the track when the walk started, asked first.
@property (nonatomic, copy) NSString *picked;
// The picked source answered with lines, which are the walk's answer however they are timed.
@property (nonatomic) BOOL pickedAnswered;
@end

@implementation SGLyricsWalk
@end

static void cancelTimer(dispatch_source_t timer) {
    if (!timer) return;
    dispatch_source_cancel(timer);
    dispatch_source_set_event_handler(timer, nil);
}

static dispatch_source_t afterSeconds(NSTimeInterval seconds, dispatch_block_t block) {
    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)),
                              DISPATCH_TIME_FOREVER, 0);
    dispatch_source_set_event_handler(timer, ^{
        cancelTimer(timer);
        block();
    });
    dispatch_resume(timer);
    return timer;
}

static BOOL ownsWalk(SGLyricsWalk *walk) {
    return sg_walks[walk.query.trackID] == walk && [walk.generation isEqual:SGLyricsPinGeneration(walk.query.trackID)];
}

void SGLyricsRevokeChangedRefreshes(void) {
    NSArray *selection = nil;
    for (SGLyricsWalk *walk in sg_walks.allValues) {
        if (!walk.offline || sg_kept[walk.query.trackID] != walk.offline) continue;
        if (!selection) selection = SGLyricsSelection();
        if (![walk.selection isEqual:selection]) SGLyricsRetire(walk.query.trackID);
    }
}

static void retireWalk(NSString *track) {
    SGLyricsWalk *walk = sg_walks[track];
    cancelTimer(walk.hedgeTimer);
    cancelTimer(walk.budgetTimer);
    [walk.lease invalidate];
    if (walk && sg_waiting[track] == walk.waiting) {
        if (walk.offline) {
            for (SGLyricsInterest *interest in [walk.waiting copy])
                if (!interest.completion) [walk.waiting removeObject:interest];
        }
        if (!walk.waiting.count) takeWaiters(track);
    }
    [sg_walks removeObjectForKey:track];
    if (walk.inFlight.count) playbackRequestEnded();
    for (SGLyricsRequestContext *context in [walk.invocations copy]) [context cancelRequests];
    [walk.invocations removeAllObjects];
    SGKaraokeCancelStoreWrite(track);
}

void SGLyricsRetire(NSString *track) {
    if (!track.length) return;
    id kept = sg_kept[track];
    if (!sg_walks[track].finished && [kept isKindOfClass:SGLyricsResult.class] && [kept provisional])
        [kept setResumed:NO];
    retireWalk(track);
}

static SGLyricsInterest *pruneInterests(NSMutableArray<SGLyricsInterest *> *interests) {
    NSMutableArray *invalid = [NSMutableArray array];
    for (SGLyricsInterest *interest in interests)
        if (!SGLyricsInterestCurrent(interest)) [invalid addObject:interest];
    [interests removeObjectsInArray:invalid];
    settle(invalid, nil, YES);
    return interests.firstObject;
}

static void retireUnowned(NSString *trackID);
static BOOL pruneWalk(SGLyricsWalk *walk) {
    if (!ownsWalk(walk)) return NO;
    if (pruneInterests(walk.waiting)) return ownsWalk(walk);
    if (ownsWalk(walk)) {
        retireUnowned(walk.query.trackID);
    }
    return NO;
}

void SGLyricsForgetAnswer(NSString *track) {
    if (!track.length) return;
    SGLyricsInvalidateDelivery(track);
    [sg_kept removeObjectForKey:track];
    NSArray *pending = takeWaiters(track);
    [sg_failed removeObject:track];
    [sg_spotifyFailed removeObject:track];
    @synchronized (sg_missing) { [sg_missing removeObjectForKey:track]; }
    settle(pending, nil, YES);
}

void SGLyricsForgetAnswerForImportChange(NSString *track) {
    // Detach the old consumers before retiring the walk. Their held responses see the
    // invalidated generation; a reentrant fetch belongs to the new one.
    NSMutableArray *pending = sg_waiting[track];
    NSArray *waiting = [pending copy];
    [pending removeAllObjects];
    SGLyricsForgetAnswer(track);
    settle(waiting, nil, YES);
}

static void trimKept(NSString *track) {
    if (sg_kept.count < kKeptTracks || sg_kept[track]) return;
    for (NSString *other in sg_kept.allKeys) if (![other isEqualToString:track]) SGLyricsRetire(other);
    [sg_kept removeAllObjects];
}

id SGLyricsPersistenceAuthority(NSString *track) {
    id kept = sg_kept[track];
    if ([kept isKindOfClass:SGLyricsResult.class]) return kept;
    return sg_walks[track] ? NSNull.null : nil;
}

BOOL SGLyricsMayPersist(NSString *track, id authority) {
    SGLyricsWalk *walk = sg_walks[track];
    id current = SGLyricsPersistenceAuthority(track);
    if (!current) return !authority;
    if ([authority isKindOfClass:SGLyricsResult.class] && [authority offlineCopy] && ![authority selection]) return NO;
    return [authority isKindOfClass:SGLyricsResult.class] && [current isKindOfClass:SGLyricsResult.class]
        && SGLyricsSameSheet(authority, current) && ![current provisional]
        && (!walk || (walk.settled && !walk.pending && (!walk.offline || walk.offline != authority)));
}

BOOL SGLyricsRecovering(NSString *track) {
    SGLyricsWalk *walk = sg_walks[track];
    return walk && !walk.offline && !walk.settled && (walk.merged.karaokeLines.count || walk.merged.texts.count);
}

BOOL SGLyricsSameSheet(SGLyricsResult *a, SGLyricsResult *b) {
    return a && b && a.walkLease == b.walkLease && a.destination == b.destination &&
        a.karaokeLines == b.karaokeLines && (a.texts == b.texts || [a.texts isEqual:b.texts])
        && (a.starts == b.starts || [a.starts isEqual:b.starts])
        && a.synced == b.synced && a.picked == b.picked && a.instrumental == b.instrumental
        && (a.provider == b.provider || [a.provider isEqual:b.provider])
        && (a.pageProvider == b.pageProvider || [a.pageProvider isEqual:b.pageProvider])
        && a.creditRequired == b.creditRequired
        && (a.creditLinks == b.creditLinks || [a.creditLinks isEqual:b.creditLinks]);
}

BOOL SGLyricsUseSpotify(NSArray<SGKaraokeLine *> *source, NSArray<SGKaraokeLine *> *spotify, BOOL protected) {
    return !protected && spotify.count && (!source.count
        || SGKaraokeLinesTiming(spotify) < SGKaraokeLinesTiming(source));
}

NSArray *SGLyricsWalkSelection(NSString *track) {
    SGLyricsWalk *walk = sg_walks[track];
    if (walk) return walk.pin || walk.picked ? nil : walk.selection;
    id kept = sg_kept[track];
    if ([kept isKindOfClass:SGLyricsResult.class]) return [kept selection];
    @synchronized (sg_missing) {
        id selection = kept == NSNull.null ? sg_missing[track] : nil;
        return [selection isKindOfClass:NSArray.class] ? selection : nil;
    }
}

static BOOL acceptsSpotifyLines(NSArray *incumbent, NSString *provider, NSArray *candidate) {
    return SGLyricsUseSpotify(incumbent, candidate, NO) ||
        (candidate.count && [provider isEqual:@"Spotify"] && SGKaraokeLinesTiming(candidate) == SGKaraokeLinesTiming(incumbent));
}

SGLyricsResult *SGLyricsAcceptSpotify(NSString *track, NSArray<SGKaraokeLine *> *lines, id previousAuthority, NSArray *selection) {
    setUp();
    NSArray *display = nil;
    BOOL protectedAnswer = NO;
    id resolved = SGLyricsResolveAnswer(track, &display, &protectedAnswer);
    SGLyricsResult *accepted = [resolved isKindOfClass:SGLyricsResult.class] ? resolved : nil;
    if (protectedAnswer || !acceptsSpotifyLines(display, accepted.provider, lines)) return nil;
    NSArray *installed = SGKaraokeInstalledLines(track);
    if (installed && !acceptsSpotifyLines(installed, SGLyricsCreditFor(track), lines)) return nil;
    SGLyricsWalk *walk = sg_walks[track];
    SGLyricsResult *answer = SGLyricsResultWithLines(lines, @"Spotify");
    if (walk && accepted.walkLease != walk.lease) accepted = nil;
    answer.selection = selection ?: SGLyricsWalkSelection(track) ?: accepted.selection;
    answer.destination = walk.destination ?: accepted.destination;
    answer.walkLease = walk.lease ?: accepted.walkLease;
    answer.fetchedAt = !selection && accepted.selection ? accepted.fetchedAt : NSDate.date;
    if (walk.pending && SGLyricsUseSpotify(walk.pending.karaokeLines, lines,
        walk.pinnedAnswered || walk.pending.picked || walk.pending.instrumental)) walk.pending = nil;
    answer.provisional = walk ? !walk.settled || walk.pending != nil
        : previousAuthority && !SGLyricsMayPersist(track, previousAuthority);
    trimKept(track);
    sg_kept[track] = answer;
    @synchronized (sg_missing) { [sg_missing removeObjectForKey:track]; }
    return answer;
}

// Only sources that were actually eligible and asked can be blockers. Keep the separate page
// requirement: a word-only answer can still need a timed page from a later provider.
static BOOL failureMatters(SGLyricsWalk *walk, NSString *key) {
    if (walk.pickedAnswered || walk.pinnedAnswered) return NO;
    SGLyricsResult *answer = walk.merged;
    SGKaraokeTiming timing = SGKaraokeLinesTiming(answer.karaokeLines);
    if ([key isEqualToString:@"@pin"]) return YES;
    if ([key isEqualToString:walk.picked] && [walk.picked isEqualToString:SGLyricsChosenSource(walk.query.trackID)]) return YES;
    if (walk.concurrent && answer.karaokeLines.count && timing == SGKaraokeTimingWords) return NO;
    SGLyricsProvider *provider = SGLyricsProviderFor(key);
    NSUInteger rank = [walk.originalOrder indexOfObject:key];
    BOOL earlier = rank <= walk.lineRank;
    if (provider.untimed) {
        if (SGLyricsSourceTypes(key) != SGLyricsTypesAny) return NO;
        BOOL page = !answer.texts.count;
        if (!page && walk.typeFirst) page = walk.pageTiming == SGKaraokeTimingNone && rank < walk.pageRank;
        if (!page && !walk.typeFirst && !answer.synced && walk.pageRank != NSNotFound)
            page = [walk.sequence indexOfObject:key] < [walk.sequence indexOfObject:walk.originalOrder[walk.pageRank]];
        BOOL lines = !answer.karaokeLines.count || (timing == SGKaraokeTimingNone &&
            (walk.typeFirst ? earlier :
             [walk.sequence indexOfObject:key] < [walk.sequence indexOfObject:walk.originalOrder[walk.lineRank]]));
        return page || lines;
    }
    // A timed imported file ends a sequential walk even when it has only line timing.
    if (!walk.concurrent && walk.terminal && walk.lineRank != NSNotFound
        && [walk.originalOrder[walk.lineRank] isEqualToString:SGImportedLRCKey]
        && timing != SGKaraokeTimingWords) return YES;
    if (!answer.karaokeLines.count || timing == SGKaraokeTimingNone) return YES;
    if (walk.typeFirst) {
        if (timing != SGKaraokeTimingWords || earlier) return YES;
        return !answer.texts.count || !answer.synced || rank <= walk.pageRank;
    }
    // In-order stops at the first complete timed answer, including a deferred-by-name source.
    if (!answer.synced || !answer.texts.count) return YES;
    NSString *winner = walk.lineRank == NSNotFound ? nil : walk.originalOrder[walk.lineRank];
    NSString *page = walk.pageRank == NSNotFound ? nil : walk.originalOrder[walk.pageRank];
    NSUInteger stop = MAX(winner ? [walk.sequence indexOfObject:winner] : 0,
                          page ? [walk.sequence indexOfObject:page] : 0);
    return [walk.sequence indexOfObject:key] <= stop;
}

static NSArray<NSString *> *blockers(SGLyricsWalk *walk) {
    NSMutableArray *keys = [NSMutableArray array];
    for (NSString *key in walk.failures) if (failureMatters(walk, key)) [keys addObject:key];
    return keys;
}

static SGLyricsResult *playbackAnswer(SGLyricsWalk *walk, SGLyricsResult *source) {
    NSArray *spotify = SGKaraokeSpotifyLines(walk.query.trackID);
    BOOL protected = walk.offline || walk.pinnedAnswered || source.picked || source.instrumental;
    SGLyricsResult *answer = SGLyricsSnapshot(source);
    if (SGLyricsUseSpotify(source.karaokeLines, spotify, protected)) {
        answer = SGLyricsResultWithLines(spotify, @"Spotify");
        id current = sg_kept[walk.query.trackID];
        if ([current isKindOfClass:SGLyricsResult.class]) answer.fetchedAt = [current fetchedAt];
    }
    answer.selection = !walk.picked && !walk.pin ? walk.selection : nil;
    answer.recordID = walk.pinnedAnswered ? walk.pin : nil;
    answer.sourceChoice = walk.pickedAnswered ? walk.picked : nil;
    answer.destination = walk.destination;
    answer.offlineCopy = walk.offline != nil;
    answer.walkLease = walk.lease;
    return answer;
}

static void publishAnswer(SGLyricsWalk *walk, BOOL settled) {
    if (!ownsWalk(walk)) return;
    NSString *track = walk.query.trackID;
    if (walk.offline && (!settled || walk.settled || ![walk.selection isEqual:SGLyricsSelection()])) return;
    SGLyricsResult *answer = playbackAnswer(walk, walk.merged);
    if (!answer.karaokeLines.count && !answer.texts.count && !answer.instrumental) return;
    answer.provisional = !settled;
    SGLyricsResult *displayed = [sg_kept[track] isKindOfClass:SGLyricsResult.class] ? sg_kept[track] : nil;
    NSArray *keeperLines = SGKaraokeInstalledLines(track);
    NSArray *shown = keeperLines ?: displayed.karaokeLines;
    BOOL playing = [track isEqualToString:sg_playing ?: SGKaraokePlayingTrack()];
    SGKaraokeTiming answerTiming = SGKaraokeLinesTiming(answer.karaokeLines);
    SGKaraokeTiming shownTiming = SGKaraokeLinesTiming(shown);
    BOOL upgrade = answer.karaokeLines.count && (!shown.count || answerTiming < shownTiming);
    BOOL same = SGLyricsSameSheet(displayed, answer) && (!keeperLines.count
        || (shownTiming == answerTiming && [SGLyricsCreditFor(track) isEqual:answer.provider]));
    // Hedged answers are provisional: priority can still change during the initial walk.
    // Recovery after a finished walk retains the existing next-playback replacement rule.
    // While replaying cached providers, retain the displayed timing until selection catches up.
    BOOL selecting = !walk.concurrent && !walk.finished &&
        (!walk.query.prefetchReplies || (answer.karaokeLines.count && answerTiming <= shownTiming));
    BOOL defer = playing && shown.count && !upgrade && !same && !selecting;
    if (settled) {
        if (walk.offline) {
            if (!SGFlag(SGKeyLyricsOffline, YES) || !answer.karaokeLines.count) { walk.settled = YES; return; }
            SGLyricsInterest *owner = pruneInterests(walk.waiting);
            if (!owner) { retireUnowned(track); return; }
            walk.waiting = [NSMutableArray arrayWithObject:owner];
            BOOL (^current)(void) = ^BOOL {
                return ownsWalk(walk) && SGLyricsInterestCurrent(owner) && [walk.selection isEqual:SGLyricsSelection()];
            };
            SGLyricsStoreSaveAnswer(track, answer.karaokeLines, answer.provider, answer, walk.lease,
                current, ^(BOOL written) {
                walk.settled = YES;
                if (!written || !current()) return;
                sg_kept[track] = answer;
                SGLyricsNoteCredit(answer);
                SGKaraokeKeepSourceLines(track, answer.karaokeLines, answer);
                if (current()) SGKaraokeReconcile(track, owner);
            });
            return;
        }
        walk.settled = YES;
        walk.pending = defer ? answer : nil;
        SGKaraokeCancelStoreWrite(track);
        if (!SGLocalFileIs(track) && SGFlag(SGKeyLyricsOffline, YES)) {
            SGLyricsNoteCredit(answer);
            SGLyricsStoreSaveAnswer(track, answer.karaokeLines, answer.provider, answer, walk.lease, nil, nil);
        }
    }
    if (defer) return;
    // Before settlement, even changes to the page projection alone must not mutate a delivered sheet.
    if (!settled && displayed && shown.count && !upgrade && !selecting) return;
    trimKept(track);
    sg_kept[track] = answer;
    @synchronized (sg_missing) { [sg_missing removeObjectForKey:track]; }
    if (walk.answered && (!same || upgrade || !shown)) {
        SGKaraokeKeepSourceLines(track, answer.karaokeLines ?: @[], answer);
        SGKaraokeReconcile(track, pruneInterests(walk.waiting));
    }
}

void SGLyricsPlaybackChanged(NSString *track) {
    if (sg_playing == track || [sg_playing isEqualToString:track]) return;
    NSString *left = sg_playing;
    sg_playing = [track copy];
    sg_visit = [NSObject new];
    if (left) SGKaraokeLeavePlayback(left);
    SGLyricsWalk *walk = left ? sg_walks[left] : nil;
    if (left && !walk.settled && (sg_waiting[left] || walk) &&
        !pruneInterests(sg_waiting[left] ?: walk.waiting)) retireUnowned(left);
    if (left && !sg_waiting[left].count &&
        (SGKaraokeCancelOfflineRead(left, NO) || walk.offline)) {
        takeWaiters(left);
        SGLyricsRetire(left);
    }
    if (!walk.pending || !ownsWalk(walk)) return;
    SGLyricsResult *answer = playbackAnswer(walk, walk.pending);
    if (!SGLyricsSameSheet(answer, walk.pending) && !SGLocalFileIs(left) && SGFlag(SGKeyLyricsOffline, YES))
        SGLyricsStoreSaveAnswer(left, answer.karaokeLines, answer.provider, answer, walk.lease, nil, nil);
    walk.pending = nil;
    trimKept(left);
    sg_kept[left] = answer;
    SGKaraokeKeepSourceLines(left, answer.karaokeLines ?: @[], answer);
}

static void recoverLater(SGLyricsWalk *walk);

// Musixmatch's community translations are not waited for here: the lines take them as they are kept
// for the lyrics view (Shared/Lyrics/KaraokeSource.x), whichever source won, Spotify included.
static void finish(SGLyricsWalk *walk) {
    if (walk.finished || !pruneWalk(walk)) return;
    cancelTimer(walk.hedgeTimer);
    cancelTimer(walk.budgetTimer);
    walk.finished = YES;
    walk.deferred = NO;
    NSString *trackID = walk.query.trackID;
    BOOL hasAnswer = walk.merged.karaokeLines.count || walk.merged.texts.count || walk.merged.instrumental;
    SGLyricsNoteLoadFailure(trackID, !hasAnswer && (walk.failures.count || walk.passedOver.count));
    if (!ownsWalk(walk)) return;
    NSArray *waiting = [walk.waiting copy];
    takeWaiters(trackID);
    if (hasAnswer) {
        publishAnswer(walk, blockers(walk).count == 0);
        if (!ownsWalk(walk)) { settle(waiting, nil, YES); return; }
    } else if (!walk.passedOver.count && !walk.failures.count && !walk.unconfirmedPinMiss && walk.originalOrder.count) {
        BOOL allConfirmed = YES;
        for (NSString *key in walk.originalOrder) {
            if (![walk.confirmedMisses containsObject:key]) { allConfirmed = NO; break; }
        }
        if (allConfirmed) {
            trimKept(trackID);
            if (![sg_kept[trackID] isKindOfClass:SGLyricsResult.class]) {
                sg_kept[trackID] = NSNull.null;
                @synchronized (sg_missing) { sg_missing[trackID] = SGLyricsWalkSelection(trackID) ?: NSNull.null; }
            }
        }
    }
    pruneMissing(trackID);
    id answer = SGLyricsResolveAnswer(trackID, NULL, NULL);
    settle(waiting, answer == NSNull.null ? nil : answer, NO);
    walk.answered = hasAnswer;
    if (!ownsWalk(walk)) return;
    SGLyricsInterest *owner = pruneInterests(walk.waiting) ?: SGKaraokeAssignedInterest(trackID);
    if (hasAnswer && owner && !walk.offline) SGKaraokeReconcile(trackID, owner);
    if (walk.offline) return;
    if (hasAnswer && !walk.settled) recoverLater(walk);
    else if (!hasAnswer) SGLyricsRetire(trackID);
}

// Both schedulers share delivery, filtering, ranking and upgrade publication.
static BOOL currentWalk(SGLyricsWalk *walk) {
    return ownsWalk(walk) && (!walk.finished || walk.replaying);
}

static BOOL releaseAnswer(SGLyricsWalk *walk) {
    SGLyricsQuery *query = walk.query;
    SGLyricsResult *merged = walk.merged;
    BOOL ready = merged.synced && merged.texts.count && merged.karaokeLines.count;
    BOOL hedged = !walk.concurrent && walk.inFlight.count && merged.karaokeLines.count;
    if (!walk.offline && !walk.answered && ((walk.typeFirst && ready) || hedged)) {
        publishAnswer(walk, NO);
        walk.answered = YES;
        settle([walk.waiting copy], sg_kept[query.trackID], NO);
        // A waiter may itself have pinned or reloaded the track.
        if (!currentWalk(walk)) return NO;
        SGKaraokeReconcile(query.trackID, SGKaraokeAssignedInterest(query.trackID));
    }
    return currentWalk(walk) && pruneWalk(walk);
}

static BOOL mergeReply(SGLyricsWalk *walk, SGLyricsProvider *provider, SGLyricsResult *fresh) {
    if (!currentWalk(walk)) return NO;
    SGLyricsQuery *query = walk.query;
    SGLyricsResult *merged = walk.merged;
    // Even a filtered reply can name the track for a deferred source.
    learnFrom(query, fresh);
    BOOL pick = [provider.key isEqualToString:walk.picked]
        && [walk.picked isEqualToString:SGLyricsChosenSource(query.trackID)];
    // Sequential walks prefer words from providers, not over the user's own timed file.
    // An equally timed source already above the file still wins; All at once keeps its race.
    BOOL imported = !walk.concurrent && fresh.synced
        && [provider.key isEqualToString:SGImportedLRCKey] && betterLines(merged, fresh);
    if (fresh.karaokeLines.count && (pick || imported)) {
        fresh = pick ? pickedSnapshot(fresh) : SGLyricsSnapshot(fresh);
        if (!fresh.provider) fresh.provider = provider.name;
        if (!walk.offline) SGLyricsNoteCredit(fresh);
        walk.merged = fresh;
        walk.pickedAnswered = pick;
        walk.merged.picked = pick;
        walk.lineRank = walk.pageRank = [walk.originalOrder indexOfObject:provider.key];
        walk.terminal = YES;
        return NO;
    }
    SGLyricsTypes allowed = SGLyricsSourceTypes(provider.key);
    SGKaraokeTiming timing = fresh.karaokeLines.count ? SGKaraokeLinesTiming(fresh.karaokeLines)
        : fresh.synced ? SGKaraokeTimingLine : SGKaraokeTimingNone;
    if (![provider.key isEqualToString:SGImportedLRCKey] &&
        ((allowed == SGLyricsTypesSynced && timing == SGKaraokeTimingNone) ||
         (allowed == SGLyricsTypesWords && timing != SGKaraokeTimingWords))) return YES;
    if (!walk.offline) SGLyricsNoteCredit(fresh);
    if (fresh.instrumental) {
        if (walk.concurrent) {
            walk.instrumental = YES;
            return YES;
        }
        if (walk.typeFirst && (merged.karaokeLines.count || merged.texts.count)) return YES;
        SGLog(@"lyrics: %@ is instrumental, by %@", query.trackID, provider.key);
        merged.instrumental = YES;
        walk.terminal = YES;
        return NO;
    }
    NSUInteger rank = [walk.originalOrder indexOfObject:provider.key];
    BOOL finer = betterLines(merged, fresh) || (walk.typeFirst && fresh.karaokeLines.count &&
        timing == SGKaraokeLinesTiming(merged.karaokeLines) && rank < walk.lineRank);
    // In concurrent mode the first actual word timing wins, regardless of source priority.
    if (walk.concurrent && merged.karaokeLines.count &&
        SGKaraokeLinesTiming(merged.karaokeLines) == SGKaraokeTimingWords) finer = NO;
    // Decide both replacements against the old merged answer, not the newly selected lines.
    BOOL replaceText = walk.typeFirst ? fresh.texts.count && (!merged.texts.count || timing < walk.pageTiming ||
        (timing == walk.pageTiming && rank < walk.pageRank)) : betterTexts(merged, fresh);
    if (finer) {
        walk.lineRank = rank;
        merged.karaokeLines = fresh.karaokeLines;
        merged.wordTimed = timing == SGKaraokeTimingWords;
        merged.provider = fresh.provider ?: provider.name;
        merged.creditLinks = fresh.creditLinks;
        merged.creditRequired = fresh.creditRequired;
        merged.fetchedAt = fresh.fetchedAt;
        if (walk.typeFirst && !walk.concurrent && timing == SGKaraokeTimingLine && walk.index < walk.order.count) {
            SGLog(@"lyrics: %@ line timed by %@, asking on for words timed", query.trackID, merged.provider);
        }
    }
    if (replaceText) {
        walk.pageRank = rank;
        walk.pageTiming = timing;
        merged.starts = fresh.starts;
        merged.texts = fresh.texts;
        merged.synced = fresh.synced;
        if (!merged.provider) merged.provider = fresh.provider ?: provider.name;
        merged.pageProvider = fresh.provider ?: provider.name;
    }
    return currentWalk(walk);
}

static void reselect(SGLyricsWalk *walk) {
    walk.replaying = YES;
    walk.merged = [SGLyricsResult new];
    walk.lineRank = walk.pageRank = NSNotFound;
    walk.pageTiming = SGKaraokeTimingNone;
    walk.terminal = walk.instrumental = walk.pickedAnswered = NO;
    for (NSString *key in walk.sequence) {
        if (!mergeReply(walk, SGLyricsProviderFor(key), walk.answers[key])) break;
        if (!walk.typeFirst && walk.merged.synced && walk.merged.texts.count && walk.merged.karaokeLines.count) break;
    }
    if (walk.concurrent && !walk.merged.karaokeLines.count && !walk.merged.texts.count)
        walk.merged.instrumental = walk.instrumental;
    walk.replaying = NO;
}

static SGLyricsResult *fetchedSnapshot(SGLyricsResult *fresh) {
    SGLyricsResult *answer = SGLyricsSnapshot(fresh);
    answer.fetchedAt = fresh.fetchedAt ?: NSDate.date;
    return answer;
}

static BOOL acceptReply(SGLyricsWalk *walk, SGLyricsProvider *provider, SGLyricsResult *fresh) {
    if (!currentWalk(walk) || !pruneWalk(walk)) return NO;
    if (walk.concurrent || ![walk.sequence containsObject:provider.key]) [walk.sequence addObject:provider.key];
    if (fresh) walk.answers[provider.key] = fetchedSnapshot(fresh);
    reselect(walk);
    if (walk.terminal && (walk.concurrent || !walk.inFlight.count)) {
        if (!walk.concurrent && walk.answered) publishAnswer(walk, NO);
        finish(walk);
        return NO;
    }
    if (walk.answered) publishAnswer(walk, NO);
    return currentWalk(walk);
}

static void scheduleWalk(SGLyricsWalk *walk);

static void recovered(SGLyricsWalk *walk, BOOL roundFinished) {
    if (!ownsWalk(walk)) return;
    if (!walk.pinnedAnswered) reselect(walk);
    BOOL deferred = !walk.pinnedAnswered && !walk.pickedAnswered && named(walk.query) && walk.passedOver.count;
    BOOL settled = blockers(walk).count == 0 && !deferred;
    if (settled) {
        walk.deferred = NO;
        walk.remainingRecoveryRequests = nil;
    }
    publishAnswer(walk, settled);
    if (!ownsWalk(walk)) return;
    if (deferred && roundFinished) {
        walk.order = [walk.passedOver copy];
        [walk.passedOver removeAllObjects];
        walk.index = 0;
        walk.finished = NO;
        scheduleWalk(walk);
        return;
    }
    if (ownsWalk(walk) && !settled && roundFinished) recoverLater(walk);
}

static BOOL refinementMayWait(SGLyricsWalk *walk) {
    if (UIApplication.sharedApplication.applicationState == UIApplicationStateActive || !walk.typeFirst || !walk.answered)
        return NO;
    SGLyricsResult *kept = sg_kept[walk.query.trackID];
    if ([kept isKindOfClass:SGLyricsResult.class] && kept.provisional && kept.synced && kept.karaokeLines.count) return YES;
    SGLyricsResult *answer = playbackAnswer(walk, walk.merged);
    return answer.synced && answer.karaokeLines.count;
}

static BOOL deferWalk(SGLyricsWalk *walk, BOOL workPending) {
    if (SGLyricsMayStartRequest() && !SGLyricsRemotePathBlocked() && !(workPending && refinementMayWait(walk))) return NO;
    walk.deferred = YES;
    return YES;
}

static void retryKeys(SGLyricsWalk *walk, NSArray<NSString *> *keys, NSUInteger start, BOOL (^lastReply)(void)) {
    for (NSUInteger i = start; i < keys.count; i++) {
        if (deferWalk(walk, YES)) {
            // A partial round still owes its unstarted requests, even on the last retry.
            if (i) walk.remainingRecoveryRequests = ^(SGLyricsWalk *current) { retryKeys(current, keys, i, lastReply); };
            return;
        }
        if (!i) walk.retries++;
        NSString *key = keys[i];
        void (^done)(SGLyricsResult *, BOOL) = ^(SGLyricsResult *fresh, BOOL failed) {
            if (walk.settled || !pruneWalk(walk)) return;
            if (!failed) [walk.failures removeObject:key];
            if ([key isEqualToString:@"@pin"]) {
                if (fresh.karaokeLines.count || fresh.instrumental) {
                    walk.pinnedAnswered = YES;
                    walk.merged = SGLyricsSnapshot(fresh);
                }
            } else {
                if (fresh) walk.answers[key] = fetchedSnapshot(fresh);
                // A concurrent recovery enters the arrival race now, not in its original failure slot.
                if (walk.concurrent && fresh) {
                    [walk.sequence removeObject:key];
                    [walk.sequence addObject:key];
                }
            }
            recovered(walk, lastReply());
        };
        if ([key isEqualToString:@"@pin"]) {
            [walk.invocations addObject:invokePin(walk.pin, walk.pinAlsong, walk.query, ^BOOL { return ownsWalk(walk) && !walk.settled; }, ^(SGLyricsResult *fresh, BOOL failed, BOOL confirmedMiss) { done(fresh, failed); })];
        } else [walk.invocations addObject:SGLyricsInvoke(SGLyricsProviderFor(key), walk.query, ^BOOL { return ownsWalk(walk) && !walk.settled; }, done)];
        if (!ownsWalk(walk) || walk.settled) return;
    }
}

static void recoverLater(SGLyricsWalk *walk) {
    if (!ownsWalk(walk) || walk.settled || walk.retryScheduled) return;
    void (^resume)(SGLyricsWalk *) = walk.remainingRecoveryRequests;
    if (resume) {
        walk.remainingRecoveryRequests = nil;
        resume(walk);
        return;
    }
    if (walk.retries >= SGLyricsRecoveryTries) return;
    NSArray *keys = blockers(walk);
    if (!keys.count) { recovered(walk, YES); return; }
    if (SGLyricsRemotePathBlocked() && deferWalk(walk, YES)) return;
    NSTimeInterval pause = MIN(SGLyricsRetryPause * pow(2, walk.retries), SGLyricsRetryPauseMost);
    walk.retryScheduled = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(pause * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (!pruneWalk(walk)) return;
        walk.retryScheduled = NO;
        __block NSUInteger remaining = keys.count;
        retryKeys(walk, keys, 0, ^BOOL { return --remaining == 0; });
    });
}

static void step(SGLyricsWalk *walk) {
    if (!currentWalk(walk) || !pruneWalk(walk)) return;
    SGLyricsQuery *query = walk.query;
    SGLyricsResult *merged = walk.merged;
    // A source that learned the name lets earlier sources search before type first settles a tie.
    if (walk.typeFirst && walk.passedOver.count && named(query)) {
        walk.order = [walk.passedOver arrayByAddingObjectsFromArray:
            [walk.order subarrayWithRange:NSMakeRange(walk.index, walk.order.count - walk.index)]];
        walk.index = 0;
        walk.passedOver = [NSMutableArray array];
    }
    BOOL earlierPending = walk.index < walk.order.count &&
        [walk.originalOrder indexOfObject:walk.order[walk.index]] < walk.lineRank;
    if (walk.terminal || (merged.synced && merged.texts.count && merged.karaokeLines.count &&
        (!walk.typeFirst || (SGKaraokeLinesTiming(merged.karaokeLines) == SGKaraokeTimingWords && !earlierPending)))) {
        if (walk.inFlight.count) releaseAnswer(walk);
        else finish(walk);
        return;
    }
    if (!releaseAnswer(walk)) return;
    if (walk.budgetReached) {
        if (!walk.inFlight.count) finish(walk);
        return;
    }
    if (deferWalk(walk, walk.index < walk.order.count || walk.inFlight.count)) return;
    if (walk.index >= walk.order.count) {
        // A source that matches by id named the track partway down: the ones passed over ask now,
        // in the order they came in. Once, since they cannot be passed over again with a name.
        if (walk.passedOver.count && named(query)) {
            SGLog(@"lyrics: %@ named partway as \"%@\" by \"%@\", asking %@ after all", query.trackID,
                  query.title, query.artist, [walk.passedOver componentsJoinedByString:@", "]);
            walk.order = walk.passedOver;
            walk.index = 0;
            walk.passedOver = [NSMutableArray array];
            step(walk);
            return;
        }
        if (!walk.inFlight.count) finish(walk);
        return;
    }
    SGLyricsProvider *provider = SGLyricsProviderFor(walk.order[walk.index++]);
    // Not yet known asks: wrongly passing Genius over would keep "no lyrics" for a track Spotify has none for.
    // The source picked for the track is asked whatever Spotify has: the pick stands timed or not.
    if (provider.untimed && ![provider.key isEqualToString:walk.picked]
        && (merged.karaokeLines.count || merged.texts.count || SGKaraokeSpotifyLines(query.trackID).count)) {
        step(walk);
        return;
    }
    if (provider.needsName && !named(query)) {
        [walk.passedOver addObject:provider.key];
        step(walk);
        return;
    }
    [walk.started addObject:provider.key];
    [walk.inFlight addObject:provider.key];
    [walk.sequence addObject:provider.key];
    cancelTimer(walk.hedgeTimer);
    __weak SGLyricsWalk *weakWalk = walk;
    NSUInteger nextIndex = walk.index;
    walk.hedgeTimer = afterSeconds(SGLyricsHedgeDelaySeconds, ^{
        SGLyricsWalk *active = weakWalk;
        if (active && currentWalk(active) && active.index == nextIndex &&
            [active.inFlight containsObject:provider.key]) step(active);
    });
    [walk.invocations addObject:invokeWalk(provider, query, ^BOOL { return currentWalk(walk); }, ^(SGLyricsResult *fresh, BOOL failed, BOOL confirmedMiss) {
        if (!ownsWalk(walk)) return;
        [walk.inFlight removeObject:provider.key];
        if (!walk.inFlight.count) playbackRequestEnded();
        if (!currentWalk(walk)) return;
        if (failed) [walk.failures addObject:provider.key];
        else if (confirmedMiss) [walk.confirmedMisses addObject:provider.key];
        // Instrumental counts as no lines here; a failed request does not, as the server may only be busy.
        if ([provider.key isEqualToString:walk.picked] && !fresh.karaokeLines.count && !failed) {
            SGLyricsDropChoice(query.trackID, walk.picked);
        }
        if (acceptReply(walk, provider, fresh)) step(walk);
    })];
}

static void askAll(SGLyricsWalk *walk) {
    if (!currentWalk(walk) || !pruneWalk(walk)) return;
    if (!releaseAnswer(walk)) return;
    SGLyricsResult *merged = walk.merged;
    if (merged.karaokeLines.count && SGKaraokeLinesTiming(merged.karaokeLines) == SGKaraokeTimingWords &&
        merged.synced && merged.texts.count) {
        finish(walk);
        return;
    }
    if (walk.budgetReached) {
        if (!walk.inFlight.count) finish(walk);
        return;
    }
    for (NSString *key in walk.originalOrder) {
        if (!pruneWalk(walk)) return;
        if ([walk.started containsObject:key]) continue;
        SGLyricsProvider *provider = SGLyricsProviderFor(key);
        if (provider.needsName && !named(walk.query)) continue;
        // Genius is a fallback even in concurrent mode, not another speculative request.
        if (provider.untimed && ![key isEqualToString:walk.picked]) {
            if (walk.merged.karaokeLines.count || walk.merged.texts.count || SGKaraokeSpotifyLines(walk.query.trackID).count) {
                [walk.started addObject:key];
                continue;
            }
            BOOL pending = walk.inFlight.count != 0;
            for (NSString *other in walk.originalOrder) {
                SGLyricsProvider *candidate = SGLyricsProviderFor(other);
                if (!candidate.untimed && ![walk.started containsObject:other] &&
                    (!candidate.needsName || named(walk.query))) pending = YES;
            }
            if (pending) continue;
        }
        if (deferWalk(walk, YES)) return;
        [walk.started addObject:key];
        [walk.inFlight addObject:key];
        [walk.invocations addObject:invokeWalk(provider, walk.query, ^BOOL { return currentWalk(walk) && [walk.inFlight containsObject:key]; }, ^(SGLyricsResult *fresh, BOOL failed, BOOL confirmedMiss) {
            // Imported files, missing keys and cached replies may answer synchronously. Every
            // initial eligible ask must start before any reply can merge or exhaust the walk.
            dispatch_async(dispatch_get_main_queue(), ^{
                if (!ownsWalk(walk) || ![walk.inFlight containsObject:key]) return;
                [walk.inFlight removeObject:key];
                if (!walk.inFlight.count) playbackRequestEnded();
                if (!currentWalk(walk)) return;
                if (failed) [walk.failures addObject:key];
                else if (confirmedMiss) [walk.confirmedMisses addObject:key];
                if (acceptReply(walk, provider, fresh)) askAll(walk);
            });
        })];
        if (!currentWalk(walk)) return;
    }
    if (!releaseAnswer(walk)) return;
    if (deferWalk(walk, walk.inFlight.count != 0) || walk.inFlight.count) return;
    // All eligible sources have started. Still-unnamed sources are not a cached miss.
    for (NSString *key in walk.originalOrder) {
        if (![walk.started containsObject:key]) [walk.passedOver addObject:key];
    }
    if (!merged.karaokeLines.count && !merged.texts.count) merged.instrumental = walk.instrumental;
    finish(walk);
}

static void scheduleWalk(SGLyricsWalk *walk) {
    if (walk.concurrent) askAll(walk);
    else step(walk);
}

static SGLyricsWalk *reserveWalk(NSString *trackID, SGLyricsQuery *query, NSArray *selection, SGLyricsResult *offline) {
    SGLyricsWalk *walk = [SGLyricsWalk new];
    walk.selection = selection;
    walk.offline = offline;
    walk.destination = offline.destination ?: SGLyricsStoreNewDestination();
    walk.awaitingName = YES;
    walk.query = query;
    walk.waiting = sg_waiting[trackID];
    walk.generation = SGLyricsPinGeneration(trackID);
    walk.lease = [SGLyricsLease new];
    retireWalk(trackID);
    sg_walks[trackID] = walk;
    return walk;
}

static void armWalkBudget(SGLyricsWalk *walk) {
    NSString *trackID = walk.query.trackID;
    __weak SGLyricsWalk *weakWalk = walk;
    walk.budgetTimer = afterSeconds(SGLyricsWalkBudgetSeconds, ^{
        SGLyricsWalk *active = weakWalk;
        if (!active || !currentWalk(active) || !pruneWalk(active)) return;
        if (!SGLyricsMayStartRequest() || SGLyricsRemotePathBlocked()) {
            NSArray *waiting = [active.waiting copy];
            retireUnowned(trackID);
            id retained = SGLyricsResolveAnswer(trackID, NULL, NULL);
            settle(waiting, retained == NSNull.null ? nil : retained, !retained);
            return;
        }
        if (refinementMayWait(active)) {
            active.deferred = YES;
            active.budgetTimer = nil;
            return;
        }
        active.budgetReached = YES;
        cancelTimer(active.hedgeTimer);
        for (NSString *key in active.originalOrder) {
            if ([active.started containsObject:key]) continue;
            [active.failures addObject:key];
            // Recovery replays sequential answers in this order, including asks the budget cut off.
            if (!active.concurrent) [active.sequence addObject:key];
        }
        if (!active.inFlight.count) { finish(active); return; }
        publishAnswer(active, NO);
        if (!currentWalk(active)) return;
        BOOL usable = [sg_kept[trackID] isKindOfClass:SGLyricsResult.class];
        SGLyricsNoteLoadFailure(trackID, !usable);
        NSArray *waiting = [active.waiting copy];
        takeWaiters(trackID);
        active.answered = YES;
        settle(waiting, usable ? sg_kept[trackID] : nil, NO);
    });
}

static void launchWalk(SGLyricsWalk *walk, SGLyricsQuery *query) {
    NSString *trackID = query.trackID;
    NSArray *selection = walk.selection;
    walk.awaitingName = NO;
    walk.query = query;
    NSMutableArray<NSString *> *order = [selection[0] mutableCopy];
    NSString *chosen = SGLyricsChosenSource(trackID);
    if (chosen && [order containsObject:chosen]) {
        [order removeObject:chosen];
        [order insertObject:chosen atIndex:0];
    } else if (chosen) {
        SGLyricsDropChoice(trackID, chosen);
        chosen = nil;
    }
    SGLog(@"lyrics: asking %@ for %@ as \"%@\" by \"%@\", album \"%@\", %lds",
          [order componentsJoinedByString:@", "], trackID, query.title, query.artist, query.album, (long)query.seconds);
    walk.order = order;
    NSInteger mode = SGInt(SGKeyLyricsAskMode, 1);
    walk.typeFirst = [selection[1] boolValue];
    walk.concurrent = mode == 2 && !chosen && UIApplication.sharedApplication.applicationState == UIApplicationStateActive;
    walk.started = [NSMutableSet set];
    walk.inFlight = [NSMutableSet set];
    walk.invocations = [NSMutableSet set];
    walk.originalOrder = walk.order;
    walk.lineRank = walk.pageRank = NSNotFound;
    walk.pageTiming = SGKaraokeTimingNone;
    walk.picked = chosen;
    walk.merged = [SGLyricsResult new];
    walk.passedOver = [NSMutableArray array];
    walk.failures = [NSMutableSet set];
    walk.confirmedMisses = [NSMutableSet set];
    walk.answers = [NSMutableDictionary dictionary];
    walk.sequence = [NSMutableArray array];
    SGLyricsResult *kept = [sg_kept[trackID] isKindOfClass:SGLyricsResult.class] ? sg_kept[trackID] : nil;
    query.prefetchReplies = walk.offline ? nil : kept.prefetchReplies;
    walk.answered = kept.provisional;
    if (!walk.offline) SGKaraokeDeferPersistence(trackID);
    armWalkBudget(walk);
    BOOL pinAlsong = NO;
    NSNumber *pin = chosen ? nil : pinForTrack(trackID, &pinAlsong);
    walk.pin = pin;
    walk.pinAlsong = pinAlsong;
    if (pin) {
        [walk.invocations addObject:invokePin(pin, pinAlsong, query, ^BOOL { return currentWalk(walk); }, ^(SGLyricsResult *result, BOOL failed, BOOL confirmedMiss) {
            if (!currentWalk(walk) || !pruneWalk(walk)) return;
            if (result.karaokeLines.count || result.instrumental) {
                walk.merged = SGLyricsSnapshot(result);
                walk.pinnedAnswered = YES;
                finish(walk);
            } else {
                if (failed) [walk.failures addObject:@"@pin"];
                else if (!confirmedMiss) walk.unconfirmedPinMiss = YES;
                scheduleWalk(walk);
            }
        })];
    } else scheduleWalk(walk);
}

// A Spotify page can request a track the player will never name.
static void whenNamed(NSString *trackID, NSTimeInterval waited, NSMutableArray *waiting) {
    SGLyricsWalk *walk = sg_walks[trackID];
    if (sg_waiting[trackID] != waiting || (walk && !walk.awaitingName) || SGKaraokeReadingOffline(trackID)) return;
    SGLyricsInterest *owner = pruneInterests(waiting);
    if (sg_waiting[trackID] != waiting || sg_walks[trackID] != walk) return;
    if (!SGLyricsMayStart(owner) || SGLyricsRemotePathBlocked()) {
        NSArray *callbacks = [takeWaiters(trackID) copy];
        SGLyricsRetire(trackID);
        settle(callbacks, nil, YES);
        return;
    }
    SGLyricsQuery *query = SGLyricsQueryFor(trackID);
    if (named(query) || waited >= kNameWait) {
        if (!named(query)) SGLog(@"lyrics: the player never named %@ in %.1fs", trackID, waited);
        launchWalk(walk ?: reserveWalk(trackID, query, SGLyricsSelection(), nil), query);
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kNamePoll * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        whenNamed(trackID, waited + kNamePoll, waiting);
    });
}

SGLyricsInterest *SGLyricsDeliverOfflineAnswer(NSString *track, SGLyricsResult *answer) {
    setUp();
    NSMutableArray *waiting = takeWaiters(track);
    retireWalk(track);
    trimKept(track);
    sg_kept[track] = answer;
    @synchronized (sg_missing) { [sg_missing removeObjectForKey:track]; }
    settle(waiting, answer, NO);
    return pruneInterests(waiting);
}

void SGLyricsUseOfflineAnswer(NSString *track, SGLyricsResult *answer) {
    SGLyricsDeliverOfflineAnswer(track, answer);
}

SGLyricsInterest *SGLyricsPlaybackInterest(NSString *track) {
    id visit = sg_visit;
    if (![track isEqual:SGKaraokePlayingTrack() ?: sg_playing]) return nil;
    return SGLyricsNewInterest(track, visit, ^BOOL {
        return visit == sg_visit && [track isEqual:SGKaraokePlayingTrack() ?: sg_playing] &&
            (UIApplication.sharedApplication.applicationState != UIApplicationStateBackground || SGLyricsBackgroundNeeded());
    });
}

SGLyricsInterest *SGLyricsDiskInterest(NSString *track) {
    return pruneInterests(sg_waiting[track]);
}

static void checkFreshness(NSString *track, SGLyricsResult *answer, NSDate *now, SGLyricsInterest *interest) {
    if (!answer.selection || !answer.destination || SGLyricsResolveAnswer(track, NULL, NULL) != answer ||
        !SGLyricsMayStart(interest) || SGLyricsRemotePathBlocked() || SGLyricsPinnedID(track) || SGLyricsChosenSource(track)) return;
    NSArray *selection = SGLyricsSelection();
    SGLyricsWalk *walk = sg_walks[track];
    if (walk.offline == answer && [walk.selection isEqual:selection]) return;
    if (walk.offline && ![walk.selection isEqual:selection]) SGLyricsRetire(track);
    static const NSTimeInterval refreshAge = 30 * 24 * 60 * 60;
    if ([answer.selection isEqual:selection] && (!now || SGKaraokeLinesTiming(answer.karaokeLines) == SGKaraokeTimingWords ||
        [now timeIntervalSinceDate:answer.fetchedAt] < refreshAge)) return;
    sg_waiting[track] = [NSMutableArray arrayWithObject:interest];
    SGLyricsQuery *query = [SGLyricsQuery new];
    query.trackID = track;
    reserveWalk(track, query, selection, answer);
    whenNamed(track, 0, sg_waiting[track]);
}

void SGLyricsCheckOfflineFreshness(NSString *track, SGLyricsResult *answer, NSDate *now) {
    checkFreshness(track, answer, now, SGLyricsPlaybackInterest(track));
}

void SGLyricsImprove(NSString *track, SGLyricsResult *answer, SGLyricsInterest *interest) {
    if (!SGLyricsMayStart(interest) || SGLyricsRemotePathBlocked() || SGLyricsResolveAnswer(track, NULL, NULL) != answer) return;
    SGLyricsWalk *active = sg_walks[track];
    if (active && !active.settled && !(active.offline && active.finished)) {
        BOOL found = NO;
        for (SGLyricsInterest *existing in active.waiting)
            if (existing == interest || (interest.owner && existing.owner == interest.owner)) { found = YES; break; }
        if (!found) [active.waiting addObject:interest];
    }
    if (answer.offlineCopy && SGFlag(SGKeyLyricsOffline, YES)) checkFreshness(track, answer, NSDate.date, interest);
    if (!interest.advance && answer == sg_kept[track] && answer.provisional && !answer.resumed && !sg_walks[track] && !sg_waiting[track]) {
        answer.resumed = YES;
        sg_waiting[track] = [NSMutableArray arrayWithObject:interest];
        whenNamed(track, 0, sg_waiting[track]);
    }
}

static void resumeDeferredWalk(SGLyricsWalk *walk) {
    if (!walk.deferred || !pruneWalk(walk) || deferWalk(walk, YES)) return;
    walk.deferred = NO;
    if (walk.finished) recoverLater(walk);
    else {
        if (!walk.budgetTimer && !walk.budgetReached) armWalkBudget(walk);
        scheduleWalk(walk);
    }
}

static void admitLyrics(SGLyricsInterest *interest, BOOL disk) {
    NSString *trackID = interest.track;
    setUp();
    if (!trackID.length || !SGLyricsMayStart(interest)) {
        id kept = SGLyricsResolveAnswer(trackID, NULL, NULL);
        settle(@[interest], kept == NSNull.null ? nil : kept, !kept || !trackID.length);
        return;
    }
    SGLyricsWalk *walk = sg_walks[trackID];
    if (walk && !walk.settled && !(walk.offline && walk.finished) && ![walk.waiting containsObject:interest])
        [walk.waiting addObject:interest];
    resumeDeferredWalk(walk);
    id kept = SGLyricsResolveAnswer(trackID, NULL, NULL);
    if (kept || (walk.budgetReached && walk.answered && currentWalk(walk))) {
        settle(@[interest], kept == NSNull.null ? nil : kept, NO);
        if ([kept isKindOfClass:SGLyricsResult.class])
            SGKaraokeReconcile(trackID, SGLyricsInterestCurrent(interest) ? interest : SGKaraokeAssignedInterest(trackID));
        return;
    }
    NSMutableArray *waiting = sg_waiting[trackID];
    if (!waiting && disk && !walk && SGKaraokeSourceRetryPaused(trackID)) {
        settle(@[interest], nil, YES);
        return;
    }
    BOOL reading = SGKaraokeReadingOffline(trackID);
    if (waiting) {
        if (![waiting containsObject:interest]) [waiting addObject:interest];
        if (!reading) return;
    } else waiting = sg_waiting[trackID] = [NSMutableArray arrayWithObject:interest];
    if ((disk || reading) && SGKaraokeReadBeforeWalk(trackID, ^{
        if (sg_waiting[trackID] != waiting) return;
        id current = SGLyricsResolveAnswer(trackID, NULL, NULL);
        if (current) {
            settle(takeWaiters(trackID), current == NSNull.null ? nil : current, NO);
        } else whenNamed(trackID, 0, waiting);
    })) return;
    whenNamed(trackID, 0, waiting);
}

void SGLyricsRequestOwned(SGLyricsInterest *interest, BOOL disk, void (^done)(SGLyricsResult *, BOOL)) {
    interest.completion = done;
    dispatch_async(dispatch_get_main_queue(), ^{ admitLyrics(interest, disk); });
}

void SGLyricsFetchWithStatus(NSString *trackID, void (^done)(SGLyricsResult *result, BOOL retired)) {
    SGLyricsRequestOwned(SGLyricsNewInterest(trackID, nil, nil), NO, ^(SGLyricsResult *answer, BOOL retired) {
        NSArray *display = nil;
        if (answer && SGLyricsResolveAnswer(trackID, &display, NULL) == answer && display && display != answer.karaokeLines) {
            answer = SGLyricsSnapshot(answer);
            answer.karaokeLines = display;
        }
        done(answer, retired);
    });
}

void SGLyricsFetch(NSString *trackID, void (^done)(SGLyricsResult *result)) {
    SGLyricsFetchWithStatus(trackID, ^(SGLyricsResult *answer, BOOL retired) { done(answer); });
}

void SGLyricsFetchForSpotify(NSString *trackID, void (^done)(SGLyricsResult *result)) {
    SGLyricsRequestOwned(SGLyricsNewInterest(trackID, nil, nil), YES, ^(SGLyricsResult *answer, BOOL retired) { done(answer); });
}

BOOL SGLyricsPlaybackRequestsActive(void) {
    if (sg_waiting.count) return YES;
    for (NSString *track in sg_walks) if (sg_walks[track].inFlight.count) return YES;
    return NO;
}

BOOL SGLyricsLoadFailed(NSString *trackID) {
    setUp();
    if (!trackID.length || SGKaraokeInstalledLines(trackID).count) return NO;
    SGLyricsResult *kept = [sg_kept[trackID] isKindOfClass:SGLyricsResult.class] ? sg_kept[trackID] : nil;
    return !kept.karaokeLines.count && !kept.texts.count && !kept.instrumental &&
        ([sg_failed containsObject:trackID] || [sg_spotifyFailed containsObject:trackID]);
}

static void noteLoadFailure(NSString *trackID, BOOL failed, NSMutableSet *source) {
    if (!trackID.length) return;
    BOOL previous = [sg_failed containsObject:trackID] || [sg_spotifyFailed containsObject:trackID];
    if (failed) {
        if (source.count >= kMissingTracks && ![source containsObject:trackID])
            [source removeObject:source.anyObject];
        [source addObject:trackID];
    } else [source removeObject:trackID];
    BOOL changed = previous != ([sg_failed containsObject:trackID] || [sg_spotifyFailed containsObject:trackID]);
    if (changed) [NSNotificationCenter.defaultCenter postNotificationName:SGKaraokeLinesKeptNotification object:trackID];
}

void SGLyricsNoteLoadFailure(NSString *trackID, BOOL failed) {
    setUp();
    noteLoadFailure(trackID, failed, sg_failed);
}

void SGLyricsNoteSpotifyLoadFailure(NSString *trackID, BOOL failed) {
    setUp();
    noteLoadFailure(trackID, failed, sg_spotifyFailed);
}

void SGLyricsRetry(NSString *trackID) {
    if (!trackID.length) return;
    if (SGKaraokeInstalledLines(trackID).count) return;
    if ([SGLyricsKeptAnswer(trackID) isKindOfClass:SGLyricsResult.class]) {
        SGKaraokeAskAgain(trackID);
        return;
    }
    SGLyricsReload(trackID);
}

static void resumeTrack(NSString *track) {
    if (!track) return;
    resumeDeferredWalk(sg_walks[track]);
    if (sg_waiting[track]) whenNamed(track, 0, sg_waiting[track]);
}

static void retireUnowned(NSString *trackID) {
    SGLyricsWalk *walk = sg_walks[trackID];
    SGKaraokeCancelOfflineRead(trackID, YES);
    if (walk && !walk.offline && ownsWalk(walk) && !walk.settled && walk.merged.synced &&
        walk.merged.texts.count && walk.merged.karaokeLines.count) {
        SGLyricsResult *answer = playbackAnswer(walk, walk.merged);
        answer.provisional = YES;
        NSMutableDictionary *replies = [NSMutableDictionary dictionary];
        for (NSString *key in walk.sequence) {
            if ([walk.started containsObject:key] && ![walk.inFlight containsObject:key] &&
                ![walk.failures containsObject:key]) {
                if (walk.answers[key]) replies[key] = walk.answers[key];
                else if ([walk.confirmedMisses containsObject:key]) replies[key] = NSNull.null;
            }
        }
        answer.prefetchReplies = replies;
        trimKept(trackID);
        sg_kept[trackID] = answer;
        @synchronized (sg_missing) { [sg_missing removeObjectForKey:trackID]; }
    }
    SGLyricsRetire(trackID);
    takeWaiters(trackID);
}

static void reconcileInterests(BOOL resume) {
    NSMutableSet *tracks = [NSMutableSet setWithArray:sg_waiting.allKeys ?: @[]];
    for (SGLyricsWalk *walk in sg_walks.allValues)
        if (!walk.settled) [tracks addObject:walk.query.trackID];
    for (NSString *track in tracks) {
        NSMutableArray *owners = sg_waiting[track] ?: sg_walks[track].waiting;
        SGLyricsInterest *owner = pruneInterests(owners);
        if (owners != (sg_waiting[track] ?: sg_walks[track].waiting)) continue;
        if (!owner) retireUnowned(track);
        else if (resume) resumeTrack(track);
    }
    SGKaraokePruneRequests();
}

void SGLyricsOwnersChanged(void) { reconcileInterests(NO); }
void SGLyricsResumeDeferred(void) { reconcileInterests(YES); }

void SGLyricsCancelPrefetch(NSString *trackID) {
    if (!trackID.length) return;
    dispatch_block_t cancel = ^{
        SGLyricsWalk *walk = sg_walks[trackID];
        NSMutableArray *owners = sg_waiting[trackID] ?: walk.waiting;
        if (!owners.count) return;
        for (SGLyricsInterest *interest in owners) if (interest.advance) interest.retired = YES;
        if (!pruneInterests(owners) && !walk.settled) retireUnowned(trackID);
    };
    if (NSThread.isMainThread) cancel();
    else dispatch_async(dispatch_get_main_queue(), cancel);
}

BOOL SGLyricsMayHave(NSString *trackID) {
    setUp();
    @synchronized (sg_missing) { return !sg_missing[trackID]; }
}

void SGLyricsPrefetchReportedTrack(SGLyricsInterest *interest) {
    if (!interest) return;
    interest.advance = YES;
    admitLyrics(interest, YES);
}

NSInteger SGLyricsSpotifyHas(NSString *trackID) {
    setUp();
    if (!trackID) return -1;
    @synchronized (sg_spotifyHas) {
        NSNumber *has = sg_spotifyHas[trackID];
        return has ? has.integerValue : -1;
    }
}

void SGLyricsNoteSpotifyHas(NSString *trackID, BOOL has) {
    setUp();
    if (!trackID.length) return;
    @synchronized (sg_spotifyHas) {
        NSNumber *noted = sg_spotifyHas[trackID];
        if (noted && noted.boolValue == has) return;
        if (sg_spotifyHas.count >= kNotedTracks) [sg_spotifyHas removeAllObjects];
        sg_spotifyHas[trackID] = @(has);
    }
}

NSString *const SGLyricsOwnRequestKey = @"spotifyglass.ownRequest";

// The cards under the player load together, and the list is shown without any card still loading
// once this many milliseconds have passed (NowPlaying_ScrollImpl's scrollCardsAsyncLoadingTimeoutMs,
// 2 s unless the server says otherwise, 1 s at the least). The lyrics card is one of them and waits
// for the color-lyrics reply, which with a source of the mod's on comes after the chain has answered;
// so the wait is set to the most the flag allows.
id SGLyricsForcedFlag(NSString *key) {
    static BOOL on;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ on = SGLyricsEnabled(); });
    if (!on) return nil;
    if ([key isEqualToString:@"ios-nowplaying-scroll-impl.scroll_cards_async_loading_timeout_ms"]) return @5000;
    return nil;
}

// After an override; no row shows the timeout, so nothing is locked.
__attribute__((constructor)) static void registerForcer(void) {
    SGRegisterFlagForcer(NO, ^id(NSString *key) { return SGLyricsForcedFlag(key); }, nil);
}

NSString *SGLyricsCreditFor(NSString *trackID) {
    setUp();
    @synchronized (sg_credits) { return trackID ? sg_credits[trackID] : nil; }
}

void SGLyricsSetCredit(NSString *trackID, NSString *name) {
    setUp();
    if (!trackID.length) return;
    @synchronized (sg_credits) {
        if (sg_credits.count >= kKeptTracks) [sg_credits removeAllObjects];
        sg_credits[trackID] = name ?: @"Spotify";
    }
}

#pragma mark - a source picked for a track (LyricsPick.m)

// The picked answer stands in for the walk's, so a later request for the track, Spotify's own page's included,
// gets the same lines. A source that times words but has no page text gets the page lines made from its own.
void SGLyricsKeepChosen(NSString *trackID, SGLyricsResult *result) {
    setUp();
    SGLyricsRetire(trackID);
    result = pickedSnapshot(result);
    result.sourceChoice = SGLyricsChosenSource(trackID);
    SGLyricsNoteCredit(result);
    trimKept(trackID);
    sg_kept[trackID] = result;
    @synchronized (sg_missing) { [sg_missing removeObjectForKey:trackID]; }
    NSArray *waiting = [takeWaiters(trackID) copy];
    settle(waiting, result, NO);
}

id SGLyricsKeptAnswer(NSString *trackID) {
    setUp();
    return sg_kept[trackID];
}

void SGLyricsRestoreKept(NSString *trackID, id kept) {
    setUp();
    SGLyricsRetire(trackID);
    // Automatic changes the order, even when a saved answer can be shown immediately.
    // Retire the promoted-source walk, preserving its consumers for a fresh configured-order walk.
    NSMutableArray *waiting = takePendingRecipients(trackID);
    // Preserve the old consumers before the keeper retires the picked sheet and its disk entry.
    SGKaraokeForgetLyrics(trackID);
    if ([kept isKindOfClass:SGLyricsResult.class]) {
        kept = SGLyricsSnapshot(kept);
        // Automatic is an explicit restoration here; the picked file has just been deleted.
        [(SGLyricsResult *)kept setDestination:nil];
        [(SGLyricsResult *)kept setWalkLease:nil];
        [(SGLyricsResult *)kept setOfflineCopy:NO];
    }
    if (kept) sg_kept[trackID] = kept;
    else [sg_kept removeObjectForKey:trackID];
    @synchronized (sg_missing) {
        if (kept == NSNull.null) sg_missing[trackID] = NSNull.null;
        else [sg_missing removeObjectForKey:trackID];
    }
    BOOL provisional = [kept isKindOfClass:SGLyricsResult.class] && [kept provisional];
    if (waiting || (provisional && SGLyricsMayStartRequest())) {
        SGLyricsInterest *owner = SGKaraokeAssignedInterest(trackID);
        if (!waiting && !owner) { pruneMissing(trackID); return; }
        if (!waiting) waiting = [NSMutableArray arrayWithObject:owner];
        sg_waiting[trackID] = waiting;
        whenNamed(trackID, 0, waiting);
    }
    pruneMissing(trackID);
}
