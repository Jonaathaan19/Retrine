#pragma mark - the lines or the queue

// The queue page shares nothing with the two columns' list: it is the Music app's (PlayerQueue.m), with its toggles and
// rows of its own. Contained by the player that shows it, so UIKit hands it traits and its appearance.
static UIViewController *queuePageOf(SGRPlayerLyricsOverlay *overlay) {
    UIViewController *page = objc_getAssociatedObject(overlay, &kQueuePageKey);
    if (!page) {
        page = SGRPlayerQueuePage();
        page.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
        objc_setAssociatedObject(overlay, &kQueuePageKey, page, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    UIViewController *player = sg_player;
    if (player && page.parentViewController != player) {
        if (page.parentViewController) {
            [page willMoveToParentViewController:nil];
            [page removeFromParentViewController];
        }
        [player addChildViewController:page];
        [page didMoveToParentViewController:player];
    }
    return page;
}

// The lines' handlers, set each time they come into the stage: a scroll decides by its flick as the finger lifts
// (linesFlicked); once the lines follow the song again, a tap under them can bring the controls back.
static void armLines(SGRPlayerLyricsOverlay *overlay) {
    sg_flickedAlone = NO;
    SGRKaraokeView *lines = overlay.lines;
    lines.browsingBegan = nil;
    lines.tapYieldsToHost = ^BOOL(UITouch *touch) { return shouldWakeForTouch(touch); };
    lines.browsingFlicked = ^(CGFloat velocity) { linesFlicked(velocity); };
    lines.browsingEnded = ^{ sg_flickedAlone = NO; };
}

// The latest turn of the one column's stage: a turn asked for before the last one ended takes over from it, and the
// last one's completions do nothing more.
static NSUInteger sg_stageTurn;

// Another owner takes the stage (the page opening or closing, the two columns' side column): the turn running gives it
// up, and none of its completions touches the stage, its pages or what it carried again.
static void abandonStageTurn(void);

// The stage's fade outs still running, whichever turn began them, and what they fade: on screen until they end, though
// its alpha already reads 0. Once the last one ends, what the latest turn waits for them to hide goes on.
static NSUInteger sg_fadesOut;
static NSCountedSet<UIView *> *sg_fadingOut;
static void (^sg_afterFadesOut)(void);

static BOOL onScreen(UIView *view) {
    return view.alpha > 0 || [sg_fadingOut containsObject:view];
}

static void fadeOut(NSArray<UIView *> *views) {
    if (!sg_fadingOut) sg_fadingOut = [NSCountedSet set];
    for (UIView *view in views) [sg_fadingOut addObject:view];
    sg_fadesOut++;
    SGRAnimate(SGRMotionFade, ^{
        for (UIView *view in views) view.alpha = 0;
    }, ^(BOOL finished) {
        for (UIView *view in views) [sg_fadingOut removeObject:view];
        if (--sg_fadesOut) return;
        void (^next)(void) = sg_afterFadesOut;
        sg_afterFadesOut = nil;
        if (next) next();
    });
}

static void abandonStageTurn(void) {
    sg_stageTurn++;
    sg_afterFadesOut = nil;
}

// One turn of the stage from `going` to `coming`.
typedef struct {
    UIView *stage, *coming, *going;
    BOOL comingIn;                // `coming` was in the stage before this turn
    BOOL animated;
    void (^place)(void);          // lays the stage out for `coming`
    void (^prepare)(void);        // readies `coming` at its place, before it is laid out
    NSArray<UIView *> *carried;   // what stands over the stage with the page (the thumbnail, the title row)
    void (^settle)(void);         // moves `carried` while it is hidden; nil when it stays where it is
    void (^arrive)(void);         // `carried`'s alpha with `coming`, faded in with it
    void (^shown)(void);          // once `coming` has faded in
} SGRStageTurn;

// The stage turns as the Music app turns its lyrics and its queue: `going` fades out whole where it stands, as the
// stage is laid out for `coming` under it, and only then does `coming` fade in, laid out where it stays before it is
// seen, so the two are never drawn together and nothing moves under the eye. What is carried and has to move goes out
// with `going` and moves while hidden. Turned again before that ended, each fades from the alpha on screen, and a page
// coming back before it was gone is not readied again: it is still as it was drawn. `going` leaves the stage once
// gone, its alpha given back for its next turn in.
static void turnStage(SGRStageTurn t) {
    NSUInteger turn = ++sg_stageTurn;
    UIView *stage = t.stage, *coming = t.coming, *going = t.going;
    // Where `going` stands, in the outermost view holding the stage (the window), which laying the stage out leaves be.
    UIView *outer = stage;
    while (outer.superview) outer = outer.superview;
    BOOL held = going && going.superview == stage;
    CGRect stood = [stage convertRect:going.frame toView:outer];
    if (t.place) t.place();
    if (held) going.frame = [stage convertRect:stood fromView:outer];
    BOOL back = t.animated && t.comingIn;
    // Sized and readied before it enters the stage (and the window), so what it places on entering is placed for here.
    [UIView performWithoutAnimation:^{
        coming.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        coming.frame = stage.bounds;
        if (t.prepare && !back) t.prepare();
        if (!t.comingIn) coming.alpha = 0;
        if (coming.superview != stage) [stage addSubview:coming];
        [coming layoutIfNeeded];
    }];
    void (^fadeIn)(void) = ^{
        if (going.superview == stage) [going removeFromSuperview];
        going.alpha = 1;
        if (t.settle) [UIView performWithoutAnimation:t.settle];
        void (^arrival)(void) = ^{
            coming.alpha = 1;
            if (t.arrive) t.arrive();
        };
        if (!t.animated) {
            arrival();
            return;
        }
        SGRAnimate(SGRMotionFade, arrival, ^(BOOL finished) {
            if (finished && turn == sg_stageTurn && t.shown) t.shown();
        });
    };
    // `going`, and what is carried when it has to move, wait until they are off the screen: until they fade out now, or
    // until a fade out a turn before this one began has ended, which removing or moving them now would show. Nothing to
    // hide, the turn goes on at once, taking over whatever was fading out from where it is drawn.
    NSMutableArray<UIView *> *hiding = [NSMutableArray array];
    if (held && onScreen(going)) [hiding addObject:going];
    if (t.settle) for (UIView *view in t.carried) if (onScreen(view)) [hiding addObject:view];
    if (!t.animated || !hiding.count) {
        sg_afterFadesOut = nil;
        fadeIn();
        return;
    }
    sg_afterFadesOut = ^{
        if (turn == sg_stageTurn) fadeIn();
    };
    NSMutableArray<UIView *> *fading = [NSMutableArray array];
    for (UIView *view in hiding) if (view.alpha > 0) [fading addObject:view];
    if (fading.count) fadeOut(fading);
}

// The layout the queue page was last placed with, for moving the thumbnail and the title row as its list scrolls.
static SGRLyricsLayout sg_pageLayout;

static void ridePage(void) {
    SGRPlayerLyricsOverlay *overlay = objc_getAssociatedObject(sg_host, &kOverlayKey);
    SGRLyricsLayout l = sg_pageLayout;
    // Held through a turn, they wait until they are hidden to ride again.
    if (!overlay.superview || sg_moving || !l.ok || !sg_open || !sg_queuePage || !isnan(sg_heldShift)) return;
    overlay.thumb.transform = pageThumbTransform(l);
    placeTitleRow(l);
    CGFloat alpha = pageRideAlpha(l);
    if (overlay.thumb.alpha != alpha) overlay.thumb.alpha = alpha;
    UIView *info = sg_info.viewIfLoaded;
    if (info && info.alpha != alpha) info.alpha = alpha;
}

// The queue page told the room over its toggles, and given the way to move the thumbnail and title with its list.
static void configurePage(SGRPlayerLyricsOverlay *overlay, SGRLyricsLayout l) {
    sg_pageLayout = l;
    SGRPlayerQueuePageConfigure(queuePageOf(overlay), l.head, ^(CGFloat shift) {
        // Every pixel of the list's move (PlayerQueue.m reports it to the pixel), not every half point.
        if (fabs(shift - sg_pageShift) < 0.01) return;
        sg_pageShift = shift;
        ridePage();
    });
}

// Back to rest, the thumbnail and the title row seen whole.
static void stopRiding(void) {
    sg_pageShift = 0;
    sg_heldShift = NAN;
    SGRPlayerLyricsOverlay *overlay = objc_getAssociatedObject(sg_host, &kOverlayKey);
    if (overlay.thumb.alpha < 1 && !sg_alone) overlay.thumb.alpha = 1;
    UIView *info = sg_info.viewIfLoaded;
    if (info && info.alpha < 1 && !sg_alone) info.alpha = 1;
}

// The one column's stage shows the lines or the queue page. The one going leaves the stage, so the lines' display link
// stops while the queue shows and the queue's list stops asking for covers. `turn` brings what the caller moves with
// the page (its place, what it carries); the pages are filled in here, the queue readied with the room over its toggles
// in `l`.
static void fillStage(SGRPlayerLyricsOverlay *overlay, BOOL queue, SGRLyricsLayout l, SGRStageTurn turn) {
    // Made the first time the queue is asked for; the lines alone never make it.
    UIView *page = queue ? queuePageOf(overlay).view : ((UIViewController *)objc_getAssociatedObject(overlay, &kQueuePageKey)).viewIfLoaded;
    UIView *lines = overlay.madeLyrics;
    UIView *coming = queue ? page : lines;
    turn.stage = overlay.stage;
    turn.going = queue ? lines : page;
    turn.comingIn = coming && coming.superview == overlay.stage;
    if (!queue) {
        // Made if need be, and put in the stage by the turn only once sized and anchored for it.
        coming = overlay.lines;
        armLines(overlay);
        if (l.ok) turn.prepare = ^{ anchorLines(overlay, l); };
        turn.shown = ^{
            // The lines faded back in by their alpha: their corner buttons' glass drawn again (SGRRefreshGlass).
            if (sg_open && !sg_queuePage) [overlay.madeLyrics refreshGlass];
        };
    } else if (l.ok) {
        turn.prepare = ^{ configurePage(overlay, l); };
    }
    turn.coming = coming;
    turnStage(turn);
}

// The open page turns from the lines to the queue or back, the thumbnail and the title row staying where they are.
static void switchPage(BOOL queue) {
    SGRPlayerLyricsOverlay *overlay = objc_getAssociatedObject(sg_host, &kOverlayKey);
    if (!sg_open || sg_wide || sg_queuePage == queue || !overlay.superview) return;
    setAlone(NO, NO);
    UIView *page = ((UIViewController *)objc_getAssociatedObject(overlay, &kQueuePageKey)).viewIfLoaded;
    // Turned back to the queue before it was gone, its list is where it was and the thumbnail and title row ride on it
    // again; otherwise they stand at rest. Until they are hidden they stay where they are seen.
    BOOL back = queue && page.superview == overlay.stage;
    BOOL moves = turnRide(queue, back);
    // The queue's stage starts at the thumbnail's top, the lines' under the title row.
    SGRLyricsLayout l = layoutIn(sg_host, NO);
    SGRStageTurn turn = {.animated = YES};
    if (!l.ok) {
        // Nothing to measure them by (the cover's cell built again): seen whole at rest, for the next layout pass to place.
        stopRiding();
    } else {
        UIView *info = sg_info.viewIfLoaded;
        NSArray<UIView *> *carried = info ? @[overlay.thumb, info] : @[overlay.thumb];
        void (^pose)(void) = ^{
            overlay.thumb.transform = pageThumbTransform(l);
            placeTitleRow(l);
        };
        turn.place = ^{
            place(overlay, sg_host, l);
            pose();
        };
        turn.carried = carried;
        if (moves) turn.settle = ^{
            settleRide();
            pose();
        };
        turn.arrive = ^{
            CGFloat alpha = sg_queuePage ? pageRideAlpha(l) : 1;
            for (UIView *view in carried) view.alpha = alpha;
        };
    }
    fillStage(overlay, queue, l, turn);
    if (queue) {
        [sg_rest invalidate];
        sg_rest = nil;
    } else {
        restartRest();
    }
    SGRPlayerLyricsChanged();
    SGLog(@"redesign player: the page shows the %@", queue ? @"queue" : @"lyrics");
}

static void finishClose(UIView *host, SGRPlayerLyricsOverlay *overlay) {
    replaceCoverList(NO);
    UIViewController *queuePage = objc_getAssociatedObject(overlay, &kQueuePageKey);
    if (queuePage.viewIfLoaded.superview == overlay.stage) [queuePage.view removeFromSuperview];
    sg_queuePage = NO;
    // Keep the karaoke view's browsing position until UIKit commits the interactive dismissal.
    if (overlay == sg_dismissingPage) overlay.hidden = YES;
    else [overlay removeFromSuperview];
    [host setNeedsLayout];
}

static void setOpen(BOOL open, BOOL animated) {
    UIView *host = sg_host;
    if (open == sg_open) return;
    if (!host) {
        SGLog(@"redesign player: the lyrics were asked for before the player laid out");
        return;
    }
    SGRLyricsLayout l = layoutIn(host, sg_wide);
    if (open && !l.ok) {
        SGLog(@"redesign player: the lyrics have nowhere to go (stage %.0fx%.0f, lift %.0f)", l.stage.size.width, l.stage.size.height, l.lift);
        return;
    }
    NSUInteger generation = ++sg_openGeneration;
    abandonStageTurn();
    if (!open) setAlone(NO, NO);
    // Closing from a scrolled queue page, the thumbnail flies home from where the list carried it.
    CGFloat riding = pageShift();
    stopRiding();
    sg_moving = YES;
    sg_preparingFade = YES;
    sg_open = open;
    SGRPlayerLyricsChanged();

    if (!open) {
        [sg_rest invalidate];
        sg_rest = nil;
        if (!animated || !l.ok) {
            SGRPlayerLyricsOverlay *overlay = objc_getAssociatedObject(host, &kOverlayKey);
            [UIView performWithoutAnimation:^{
                [overlay.thumb.layer removeAllAnimations];
                [overlay.stage.layer removeAllAnimations];
                sg_preparingFade = NO;
                placeTitleRow((SGRLyricsLayout){0});
                fadeFloating(NO);
                finishClose(host, overlay);
            }];
            sg_moving = NO;
            return;
        }
    }

    SGRPlayerLyricsOverlay *overlay = overlayIn(host);
    place(overlay, host, l);
    CGAffineTransform away = thumbTransform(l);
    // Over an animated artwork the cover is hidden, so the thumbnail fades where it sits rather than flying
    // to or from an empty slot.
    BOOL fades = SGRPlayerMotionShowing();
    // The state it starts from, so the animation has both ends of every value and nothing jumps into it.
    overlay.thumb.transform = open && !fades ? CGAffineTransformIdentity
                            : CGAffineTransformConcat(away, CGAffineTransformMakeTranslation(0, open ? 0 : -riding));
    overlay.thumb.alpha = open && fades ? 0 : 1;
    overlay.cover.layer.cornerRadius = thumbRadius(l, fades || !open);
    // Under Reduce Motion the lines only fade, without growing.
    CGAffineTransform entering = SGRReduceMotion() ? CGAffineTransformIdentity : CGAffineTransformMakeScale(kLyricsEnterScale, kLyricsEnterScale);
    if (open) {
        // Spotify's cover goes as the thumbnail appears: the same picture, whether the Kit's has been read or not.
        overlay.cover.image = thumbPicture(YES);
        SGRPlayerRefreshFieldArtwork();
        overlay.stage.alpha = 0;
        overlay.stage.transform = entering;
        fillStage(overlay, sg_queuePage, l, (SGRStageTurn){.animated = NO});
        // Spotify's cover goes the moment the redesign's own takes its place: the same picture at the
        // same size with the same corners, so there is nothing to see in the swap. Coming back it waits
        // for the thumbnail to land on it, or the two would be on screen at once, one of them half size.
        replaceCoverList(YES);
    }

    // Moves and fades apart, as in setAlone: Reduce Motion takes the move and keeps the thumbnail's fade over
    // an animated artwork and the chips'.
    void (^move)(void) = ^{
        overlay.thumb.transform = open || fades ? away : CGAffineTransformIdentity;
        overlay.cover.layer.cornerRadius = thumbRadius(l, open || fades);
        placeTitleRow(l);
    };
    void (^fade)(void) = ^{
        sg_preparingFade = NO;
        overlay.thumb.alpha = !open && fades ? 0 : 1;
        fadeFloating(open);
    };
    void (^show)(void) = ^{
        overlay.stage.alpha = open ? 1 : 0;
        overlay.stage.transform = open ? CGAffineTransformIdentity : entering;
    };
    void (^settled)(BOOL) = ^(BOOL finished) {
        if (generation != sg_openGeneration) return;
        sg_moving = NO;
        // The stage faded in by its alpha, which can leave the corner buttons' glass undrawn (SGRRefreshGlass).
        if (sg_open && !sg_queuePage) [overlay.madeLyrics refreshGlass];
        if (sg_open) {
            fadeFloating(!sg_wide);
            return;   // opened again while it was going away
        }
        finishClose(host, overlay);
    };

    if (!animated) {
        move();
        fade();
        show();
        settled(YES);
    } else {
        // Settled once both the layout transition and the fade are done.
        __block NSInteger running = 2;
        void (^done)(BOOL) = ^(BOOL finished) {
            if (--running == 0) settled(finished);
        };
        SGRAnimateLayout(host, move, done);
        SGRAnimate(SGRMotionFade, fade, done);
        sg_preparingFade = NO;
        // The lines come in behind the cover leaving, and go before it comes back.
        [UIView animateWithDuration:open ? kLyricsIn : kLyricsOut delay:open ? kLyricsInDelay : 0
                            options:UIViewAnimationOptionCurveEaseInOut | UIViewAnimationOptionBeginFromCurrentState
                         animations:show completion:nil];
    }
    if (open) restartRest();
    SGLog(@"redesign player: %@ %@, thumbnail %.0fx%.0f at %.0f,%.0f, title row up %.0f and right %.0f, stage %.0fx%.0f",
          sg_queuePage ? @"queue" : @"lyrics", open ? @"up" : @"away", l.thumb.size.width, l.thumb.size.height, l.thumb.origin.x, l.thumb.origin.y,
          -l.lift, l.shift, l.stage.size.width, l.stage.size.height);
}

#pragma mark - the two columns

BOOL SGRPlayerTwoColumns(void) {
    return sg_wide;
}

BOOL SGRPlayerQueueSideShown(void) {
    return sg_wide && !sg_open;
}

// The side column's lyrics unless the queue was picked or the track has none: lines still being looked for keep the
// lyrics up through the grace a new track has (SGRPlayerLyricsNone), as the narrow player's lines stay up.
static BOOL sideWantsLyrics(void) {
    if (sg_sidePick == SGRSidePickQueue) return NO;
    return SGRPlayerLyricsAvailable() || (sg_open && !SGRPlayerLyricsNone());
}

// The queue shares its sheet's controller, contained by the existing player so UIKit delivers traits and lifecycle.
static UIViewController *queueListOf(SGRPlayerLyricsOverlay *overlay) {
    UIViewController *list = objc_getAssociatedObject(overlay, &kQueueKey);
    if (!list) {
        list = SGRPlayerQueueList();
        list.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
        [sg_player addChildViewController:list];
        [list didMoveToParentViewController:sg_player];
        objc_setAssociatedObject(overlay, &kQueueKey, list, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return list;
}

// The side column shows the lines or the queue, crossfading when animated; the one going leaves the column, so the
// lines' display link stops while the queue shows.
static void showSide(SGRPlayerLyricsOverlay *overlay, BOOL lyrics, BOOL animated) {
    abandonStageTurn();
    UIView *queue = queueListOf(overlay).view;
    UIView *showing = lyrics ? overlay.lyrics : queue, *going = lyrics ? queue : overlay.madeLyrics;
    if (showing.superview != overlay.stage) {
        showing.alpha = animated ? 0 : 1;
        [overlay.stage addSubview:showing];
    }
    showing.frame = overlay.stage.bounds;
    showing.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    BOOL changed = sg_open != lyrics;
    sg_open = lyrics;
    void (^swap)(void) = ^{
        showing.alpha = 1;
        going.alpha = 0;
    };
    void (^gone)(BOOL) = ^(BOOL finished) {
        if (animated && lyrics && sg_open) [overlay.madeLyrics refreshGlass];
        // Shown again before the fade ended: it stays.
        if (sg_wide && (going == queue ? !sg_open : sg_open)) return;
        [going removeFromSuperview];
        going.alpha = 1;
    };
    if (animated && going.superview) SGRAnimate(SGRMotionFade, swap, gone);
    else {
        swap();
        gone(YES);
    }
    if (!changed) return;
    SGRPlayerLyricsChanged();
    SGLog(@"redesign player: the side column shows the %@", lyrics ? @"lyrics" : @"queue");
}

static void refreshSide(BOOL animated) {
    UIView *host = sg_host;
    if (!host) return;
    if (!SGViewForegroundActive(host)) {
        deferLyricsHostRefresh(host, SGRLyricsPendingReplace);
        return;
    }
    SGRPlayerLyricsOverlay *overlay = objc_getAssociatedObject(host, &kOverlayKey);
    if (sg_wide && overlay.superview) showSide(overlay, sideWantsLyrics(), animated);
}

static void pickSide(SGRSidePick pick) {
    sg_sidePick = pick;
    refreshSide(YES);
}

// VoiceOver reads the leading column before the side column: it would otherwise go by position, row by row, and read
// the lines at the top of the side column before the controls at the foot of the leading one. The player's own views
// in the order they stand, then the overlay. Left alone when Spotify gives the player an order of its own.
static void orderForVoiceOver(UIView *host, UIView *overlay) {
    if (host.accessibilityElements && !sg_orderedForVoiceOver) {
        static dispatch_once_t once;
        dispatch_once(&once, ^{ SGLog(@"redesign player: the player has an accessibility order of Spotify's, kept"); });
        return;
    }
    NSMutableArray<UIView *> *views = [NSMutableArray array];
    for (UIView *view in host.subviews) if (view != overlay) [views addObject:view];
    [views sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(UIView *a, UIView *b) {
        CGFloat ya = CGRectGetMinY(a.frame), yb = CGRectGetMinY(b.frame);
        return ya < yb ? NSOrderedAscending : ya > yb ? NSOrderedDescending : NSOrderedSame;
    }];
    [views addObject:overlay];
    if (![host.accessibilityElements isEqualToArray:views]) host.accessibilityElements = views;
    sg_orderedForVoiceOver = YES;
}

static void leaveWide(UIView *host) {
    if (!sg_wide) return;
    abandonStageTurn();
    sg_wide = NO;
    sg_open = NO;
    SGRPlayerLyricsOverlay *overlay = objc_getAssociatedObject(host, &kOverlayKey);
    UIView *queue = queueListOf(overlay).view, *lines = overlay.madeLyrics;
    [queue removeFromSuperview];
    [lines removeFromSuperview];
    queue.alpha = lines.alpha = 1;
    [overlay removeFromSuperview];
    overlay.thumb.isAccessibilityElement = YES;
    placeColumn(host, NO);
    placeTitleRow((SGRLyricsLayout){0});
    if (sg_orderedForVoiceOver) host.accessibilityElements = nil;
    sg_orderedForVoiceOver = NO;
    replaceCoverList(NO);
    fadeFloating(NO);
    SGRPlayerLyricsChanged();
    SGRPlayerLookChanged();
    SGLog(@"redesign player: one column again (%.0f pt wide)", host.bounds.size.width);
}

// The columns put in place without animating: Spotify's stack in the leading one, the cover over it, the side column
// beside them. Nothing until the player can be measured and the cover's picture has been read.
static BOOL placeWide(UIView *host) {
    // Fit uses Spotify's vertical geometry, not our narrowed width. Reject before touching its stack
    // or closing an open narrow page, so a missing cover or a short opening frame cannot tear down
    // open lyrics or install and restore constraints on every pass.
    SGRLyricsLayout l = layoutIn(host, YES);
    UIImage *picture = thumbPicture(NO);
    if (!l.ok || (!sg_wide && !picture)) {
        if (!l.ok) leaveWide(host);
        return NO;
    }
    BOOL wasLyrics = !sg_wide && sg_open && !sg_queuePage;
    if (!sg_wide && sg_open) setOpen(NO, NO);
    placeColumn(host, YES);
    BOOL entering = !sg_wide;
    sg_wide = YES;
    SGRPlayerLyricsOverlay *overlay = overlayIn(host);
    // The cover stands where the column wants it, untransformed, with the player's own corners.
    l.cover = l.thumb;
    place(overlay, host, l);
    overlay.thumb.transform = CGAffineTransformIdentity;
    overlay.thumb.alpha = 1;
    overlay.thumb.isAccessibilityElement = NO;
    overlay.cover.layer.cornerRadius = thumbRadius(l, NO);
    if (overlay.cover.image != picture) overlay.cover.image = picture;
    overlay.stage.alpha = 1;
    overlay.stage.transform = CGAffineTransformIdentity;
    placeTitleRow(l);
    fadeFloating(NO);
    replaceCoverList(YES);
    showSide(overlay, sideWantsLyrics() || (wasLyrics && sg_sidePick != SGRSidePickQueue && !SGRPlayerLyricsNone()), NO);
    orderForVoiceOver(host, overlay);
    if (!entering) return YES;
    SGRPlayerRefreshFieldArtwork();
    // The footer lays out again for its queue glyph.
    SGRPlayerLookChanged();
    SGLog(@"redesign player: two columns, the stack %@, the cover %@, the side %@", NSStringFromCGRect(wideColumn(host)),
          NSStringFromCGRect(l.thumb), NSStringFromCGRect(l.stage));
    return YES;
}
