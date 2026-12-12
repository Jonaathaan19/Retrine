// The card's one clip and the file it plays: a tap on another background choice takes the view off the card
// and the next tap puts it back, so the same file is not made a playing looper a second time.
static SGRPlayerMotionView *sg_previewView;
static NSURL *sg_previewViewFile;

static UIView *previewOf(NSURL *file, UIImage *poster) {
    // A view the card has just taken off is still the one for this file: it comes back as it is, so nothing it
    // was playing is let go while it plays. Out of whatever held it before, in case it is another card's.
    if (sg_previewView && [sg_previewViewFile isEqual:file]) {
        SGRPlayerMotionView *preview = sg_previewView;
        [preview removeFromSuperview];
        [preview appear:NO then:^{}];
        return preview;
    }
    [sg_previewView stop];
    [sg_previewView removeFromSuperview];
    SGRPlayerMotionView *preview = [[SGRPlayerMotionView alloc] initWithFrame:CGRectZero];
    [preview playFile:file poster:poster];
    [preview appear:NO then:^{}];
    sg_previewView = preview;
    sg_previewViewFile = file;
    return preview;
}

// The playing track's clip the Player page looked up itself while the player had none, and its poster; the
// file is nil while the walk is out or after it found nothing. The walk is the player's (SGMotionClipFor, at
// the size SGMotionFollower asks for), so its file lands in the store, where the player's own walk finds it.
// With no track playing, the track is the last one played (Shared/Player/SGLastTrack.h).
static NSString *sg_previewTrack;
static NSURL *sg_previewFile;
static UIImage *sg_previewPoster;
static void (^sg_previewArrived)(BOOL);
static SGMotionTicket *sg_previewTicket;
static BOOL sg_previewLooking;
static NSUInteger sg_previewGeneration;

void SGRPlayerMotionPreviewStop(void) {
    sg_previewGeneration++;
    [sg_previewTicket cancel];
    sg_previewTicket = nil;
    sg_previewLooking = NO;
    sg_previewArrived = nil;
    sg_previewTrack = nil;
    sg_previewFile = nil;
    sg_previewPoster = nil;
    [sg_previewView stop];
    [sg_previewView removeFromSuperview];
    sg_previewView = nil;
    sg_previewViewFile = nil;
}

UIView *SGRPlayerMotionPreview(void (^arrived)(BOOL)) {
    SGShownTrack *shown = SGShownTrackNow();
    NSString *track = shown.uri;
    if (![track isEqualToString:sg_previewTrack]) {
        SGRPlayerMotionPreviewStop();
        sg_previewTrack = track;
    }
    if (!track) return nil;
    // The real player deliberately retains the previous clip during handover. The preview must not borrow it.
    NSError *error = nil;
    NSDictionary *choice = SGAlbumCoverChoice(shown.albumURI, &error);
    if (!error && sg_motionFile && [track isEqualToString:sg_shown] && (choice == sg_shownChoice || [choice isEqual:sg_shownChoice]))
        return previewOf(sg_motionFile, sg_motionPoster);
    if (sg_previewFile) return previewOf(sg_previewFile, sg_previewPoster);
    if (!arrived) return nil;
    // The newest page's to be told; a walk already out for this track is waited on rather than asked again.
    sg_previewArrived = [arrived copy];
    if (sg_previewLooking) return nil;
    sg_previewLooking = YES;
    NSUInteger generation = sg_previewGeneration;
    SGLog(@"redesign player: the Player page looks up the clip of %@%@", track, shown.current ? @"" : @", the last played");
    void (^receive)(NSURL *, NSString *) = ^(NSURL *file, NSString *source) {
        if (generation != sg_previewGeneration) return;
        // Nothing found is not kept: the page asks again the next time it shows Animated.
        if (!file) {
            sg_previewLooking = NO;
            void (^done)(BOOL) = sg_previewArrived;
            sg_previewArrived = nil;
            if (done) done(NO);
            return;
        }
        SGMotionPoster(file, ^(UIImage *poster) {
            if (generation != sg_previewGeneration) return;
            sg_previewLooking = NO;
            sg_previewTicket = nil;
            void (^done)(BOOL) = sg_previewArrived;
            sg_previewArrived = nil;
            if (!poster || poster.size.width <= 0) {
                return;
            }
            sg_previewFile = file;
            sg_previewPoster = poster;
            SGLog(@"redesign player: the Player page's clip from %@, %@", source, file.lastPathComponent);
            if (done) done(YES);
        });
    };
    sg_previewTicket = SGAlbumCoverResolve(shown.albumURI, SGMotionPixels(), ^(NSURL *file) { receive(file, @"choice"); });
    if (!sg_previewTicket) sg_previewTicket = SGMotionRequestSongClip(track, shown.canvasURL, shown.artist, shown.album, shown.title, SGMotionPixels(), receive);
    return nil;
}
