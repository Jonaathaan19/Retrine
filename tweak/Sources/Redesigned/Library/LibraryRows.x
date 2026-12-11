// Library redesign: the rows of Your Library and of a folder inside it, and the cards of its grid.
//
// Tree (trees/clean/library/03.txt:30-73, 06.txt:28-40): every cell of the list is a
// YourLibrarySwipeableCollectionViewCellContainer holding either a 402x80 row -- id=Playlist.Row.Library,
// Album.Row.Library or Podcast.Row.Library, all three an AutoLayoutStackView {16, 8} 370x64 of
// id=Artwork.Row.Library 64x64 r=4 and, 12pt after it, the title over its kind and its owner -- or a
// 112.67x161.33 card, id=Components.UI.CardLibrary, over id=Components.UI.CardLibrary.Artwork r=4.
//
// Two things are changed, both of them the Music app's library. The artwork takes the Kit's radius for its
// size with continuous corners, Spotify's 4pt being the square corner of its own look; an artist's picture
// already carries a radius half its side and is left the circle it is (r=32 in the trees, 2 of the 90 rows
// recorded). And a hairline runs between the rows from the text's leading edge, which is where a library list
// draws one -- a layer rather than a view, since the rows are reused as fast as the list scrolls, with its
// actions off so a reused row does not slide its line into place.
#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Library.h"
#import "Redesigned/Kit/SGRAnimatedCovers.h"

// What a row leaves between its artwork and its text (03.txt:36 and :39: the artwork ends at 64, the text
// starts at 76), and where the hairline starts with it.
static const CGFloat kTextGap = 12;

static char kThumbKey, kCoverKey, kLineKey;
static char kActionThumbKey, kActionGlassKey, kActionFillsKey;
static const CGFloat kActionSide = 64;

static BOOL actionThumb(UIView *cell, UIView *thumb) {
    if (!CGSizeEqualToSize(thumb.bounds.size, CGSizeMake(kActionSide, kActionSide))) return NO;
    for (UIView *v = thumb.superview; v && v != cell.superview; v = v.superview) {
        NSString *row = v.accessibilityIdentifier;
        if ([row isEqual:@"AddArtist.Row.Library"] || [row isEqual:@"AddPodcast.Row.Library"] ||
            [row isEqual:@"AddEvent.Row.Library"] || [row isEqual:@"ImportMusic.Row.Library"]) return YES;
    }
    return NO;
}

// Clear only the fill, not its view: an Encore image view draws the action glyph in that same layer.
static void actionFill(NSMapTable *saved, UIView *view, BOOL clear) {
    static UIColor *marker;
    if (!marker) {
        CGColorRef transparent = CGColorCreateGenericRGB(0, 0, 0, 0);
        marker = [UIColor colorWithCGColor:transparent];
        CGColorRelease(transparent);
    }
    UIColor *color = view.backgroundColor;
    CGColorRef layer = view.layer.backgroundColor;
    BOOL ours = layer == marker.CGColor && [color isEqual:marker];
    if (clear) {
        if (ours) return;
        if (!color && !layer) { [saved removeObjectForKey:view]; return; }
        [saved setObject:@[color ?: NSNull.null, (__bridge id)layer ?: NSNull.null] forKey:view];
        view.backgroundColor = marker;
        view.layer.backgroundColor = marker.CGColor;
    } else {
        NSArray *prior = [saved objectForKey:view];
        if (ours && prior) {
            view.backgroundColor = prior[0] == NSNull.null ? nil : prior[0];
            view.layer.backgroundColor = prior[1] == NSNull.null ? NULL : (__bridge CGColorRef)prior[1];
        }
        [saved removeObjectForKey:view];
    }
}

static void actionGlass(UIView *cell, UIView *thumb) {
    UIView *previous = objc_getAssociatedObject(cell, &kActionThumbKey);
    if (previous != thumb) {
        UIView *pane = objc_getAssociatedObject(previous, &kActionGlassKey);
        [pane removeFromSuperview];
        if (previous) {
            objc_setAssociatedObject(previous, &kActionGlassKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            NSMapTable *saved = objc_getAssociatedObject(previous, &kActionFillsKey);
            for (UIView *v in saved.keyEnumerator.allObjects) actionFill(saved, v, NO);
            objc_setAssociatedObject(previous, &kActionFillsKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        objc_setAssociatedObject(cell, &kActionThumbKey, thumb, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (!thumb) return;
    NSMapTable *saved = objc_getAssociatedObject(thumb, &kActionFillsKey);
    if (!saved) {
        saved = NSMapTable.weakToStrongObjectsMapTable;
        objc_setAssociatedObject(thumb, &kActionFillsKey, saved, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    for (UIView *v in saved.keyEnumerator.allObjects)
        if (v != thumb && (v.superview != thumb || !CGSizeEqualToSize(v.bounds.size, thumb.bounds.size))) actionFill(saved, v, NO);
    actionFill(saved, thumb, YES);
    UIView *pane = SGRGlassInside(thumb, &kActionGlassKey, kActionSide);
    if (pane.layer.cornerRadius != thumb.layer.cornerRadius) SGShapeGlass(pane, thumb.layer.cornerRadius, NO);
    for (UIView *v in thumb.subviews) {
        if (v != pane && CGSizeEqualToSize(v.bounds.size, thumb.bounds.size) &&
            ([v isMemberOfClass:UIView.class] || SGClassEndsWith(v.class, @"EncoreImageView"))) actionFill(saved, v, YES);
    }
}

// Spotify gives a cover a square corner and an artist's picture a circle. Only the square becomes the Kit's.
static void roundCorners(UIView *artwork, CGFloat radius) {
    if (!artwork) return;
    CGFloat side = MIN(artwork.bounds.size.width, artwork.bounds.size.height);
    CALayer *layer = artwork.layer;
    if (side < 1 || layer.cornerRadius >= side / 2 - 0.5) return;
    if (layer.cornerRadius != radius) layer.cornerRadius = radius;
    if (layer.cornerCurve != kCACornerCurveContinuous) layer.cornerCurve = kCACornerCurveContinuous;
    if (!layer.masksToBounds) layer.masksToBounds = YES;
}

// The line under a row, from its text's leading edge to the trailing edge of the page (mirrored right to left,
// where the artwork is on the right). A cell holding a card
// has none, and one reused from a row into a card loses the line it was left with.
static void hairline(UIView *cell, UIView *thumb) {
    CALayer *line = objc_getAssociatedObject(cell, &kLineKey);
    CGSize size = cell.bounds.size;
    CGRect artwork = thumb ? SGFrameIn(thumb, cell) : CGRectZero;
    BOOL wanted = thumb && size.width > 300 && size.height <= 120 && artwork.size.width > 1;
    if (!wanted) {
        if (line && !line.hidden) line.hidden = YES;
        return;
    }
    if (!line) {
        line = [CALayer layer];
        line.backgroundColor = SGRHairline().CGColor;
        objc_setAssociatedObject(cell, &kLineKey, line, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (line.superlayer != cell.layer) [cell.layer addSublayer:line];

    CGFloat thickness = 1.0 / MAX(1, cell.window.screen.scale ?: UIScreen.mainScreen.scale);
    // The text starts after the artwork on the artwork's own side: left to right that is its right edge and the
    // line runs to the right edge of the cell; right to left the artwork is on the right, the text ends at its
    // left edge and the line runs from the left edge of the cell to it.
    BOOL rtl = cell.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    CGFloat left = rtl ? 0 : CGRectGetMaxX(artwork) + kTextGap;
    CGFloat right = rtl ? CGRectGetMinX(artwork) - kTextGap : size.width;
    CGRect frame = CGRectMake(left, size.height - thickness, MAX(0, right - left), thickness);
    if (line.hidden || !CGRectEqualToRect(line.frame, frame)) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        line.hidden = NO;
        line.frame = frame;
        [CATransaction commit];
    }
}

static void style(UIView *cell) {
    UIView *thumb = SGRFindByIdentifier(cell, @"Artwork.Row.Library", &kThumbKey);
    UIView *art = thumb ?: SGRFindByIdentifier(cell, @"Components.UI.CardLibrary.Artwork", &kCoverKey);
    roundCorners(art, thumb ? SGRRadiusThumb : SGRRadiusCover);
    hairline(cell, thumb);
    actionGlass(cell, actionThumb(cell, thumb) ? thumb : nil);
    [SGRExtraCovers() libraryRow:cell artwork:thumb];

    // The first cell that held an artwork, so the line says what was found rather than what had not loaded yet.
    static BOOL logged;
    if (!logged && thumb && thumb.bounds.size.width > 1) {
        logged = YES;
        SGLog(@"redesign library: rows styled, first cell %@, thumbnail %@ at r=%.1f",
              NSStringFromCGSize(cell.bounds.size), NSStringFromCGSize(thumb.bounds.size), thumb.layer.cornerRadius);
    }
}

%hook _TtC21YourLibrary_CommonKit47YourLibrarySwipeableCollectionViewCellContainer
- (void)prepareForReuse {
    actionGlass((UIView *)self, nil);
    [SGRExtraCovers() forget:(UIView *)self];
    %orig;
}
- (void)didMoveToWindow {
    %orig;
    UIView *cell = (UIView *)self;
    if (!cell.window) [SGRExtraCovers() forget:cell];
    else if (SGFlag(SGRKeyAnimatedCoversEverywhere, NO)) [cell setNeedsLayout];
}
- (void)layoutSubviews {
    %orig;
    style((UIView *)self);
}
%end

%ctor {
    if (!SGRedesignedUI()) return;
    %init;
    SGRequireClasses(@[@"_TtC21YourLibrary_CommonKit47YourLibrarySwipeableCollectionViewCellContainer"]);
}
