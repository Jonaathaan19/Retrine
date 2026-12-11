#import "Core/SGCore.h"
#import "SGRContextMenuRows.h"

// A stored glyph larger than this is left out of the stored row.
static const NSUInteger kGlyphBytes = 32 * 1024;
// The Create sheet's rows (PlaylistCreation_SheetPageImpl.BICreatePlaylistSheetViewController).
static NSString *const kCreateRowIdentifier = @"Components.UI.CreateMenuItemRow";

@implementation SGRSheetRow
@end

BOOL SGRContextMenuShows(UIView *view) {
    return !view.hidden && view.alpha > 0.01;
}

// The visible labels' words in reading order: the row's title first, a line under it second.
static NSArray<UILabel *> *labelsIn(UIView *root) {
    NSMutableArray<UILabel *> *labels = [NSMutableArray array];
    SGForEachView(root, ^(UIView *view) {
        if ([view isKindOfClass:UILabel.class] && SGRContextMenuShows(view) && ((UILabel *)view).text.length) [labels addObject:(UILabel *)view];
    });
    [labels sortUsingComparator:^NSComparisonResult(UILabel *a, UILabel *b) {
        CGRect ra = [a convertRect:a.bounds toView:root], rb = [b convertRect:b.bounds toView:root];
        if (fabs(CGRectGetMinY(ra) - CGRectGetMinY(rb)) > 4) return CGRectGetMinY(ra) < CGRectGetMinY(rb) ? NSOrderedAscending : NSOrderedDescending;
        return CGRectGetMinX(ra) < CGRectGetMinX(rb) ? NSOrderedAscending : NSOrderedDescending;
    }];
    return labels;
}

// The first accessibility identifier in the row, for the log.
static NSString *identifierIn(UIView *root) {
    __block NSString *found = nil;
    SGFirstView(root, ^BOOL(UIView *view) {
        if (view.accessibilityIdentifier.length) found = view.accessibilityIdentifier;
        return found != nil;
    });
    return found;
}

static BOOL glyphSize(CGSize size, CGFloat maximum) {
    return size.width >= 12 && size.height >= 12 && size.width <= maximum && size.height <= maximum;
}

static BOOL hasInk(CGImageRef image) {
    size_t w = CGImageGetWidth(image), h = CGImageGetHeight(image);
    CGContextRef mask = CGBitmapContextCreate(NULL, w, h, 8, w, NULL, (CGBitmapInfo)kCGImageAlphaOnly);
    if (!mask) return NO;
    CGContextDrawImage(mask, CGRectMake(0, 0, w, h), image);
    const uint8_t *alpha = CGBitmapContextGetData(mask);
    size_t i = 0;
    while (i < w * h && !alpha[i]) i++;
    CGContextRelease(mask);
    return i < w * h;
}

// An image view's picture, else the small view at the row's leading edge drawn into one (Encore draws its icons into
// a view of its own, Redesigned/Playlist/PlaylistMenu.x).
UIImage *SGRContextMenuGlyph(UIView *root, NSString *title) {
    __block UIImageView *image = nil;
    __block CGFloat imageX = CGFLOAT_MAX;
    SGForEachView(root, ^(UIView *view) {
        if (view == root || !SGRContextMenuShows(view) || ![view isKindOfClass:UIImageView.class]) return;
        UIImageView *candidate = (UIImageView *)view;
        if (!candidate.image) return;
        CGSize size = view.bounds.size;
        if (!glyphSize(size, 48)) {
            if (size.width > 64 || size.height > 64 || !glyphSize(candidate.image.size, 40)) return;
            if (size.width >= 1 && size.height >= 1 && !glyphSize(size, 64)) return;
        }
        CGFloat x = [view convertRect:view.bounds toView:root].origin.x;
        if (!image || (root.bounds.size.width > 0 && x < imageX)) {
            image = candidate;
            imageX = x;
        }
    });
    // A cover (Encore's media image view, as Liked Songs' own) would draw as a solid square: a symbol in the
    // menu's color stands in for it.
    if (image && [image.superview.accessibilityIdentifier isEqualToString:@"Encore.ImageView"]) {
        NSString *name = @"music.note.list";
        if ([title containsString:@"Liked Songs"]) name = [title hasPrefix:@"Remove"] ? @"heart.fill" : @"heart";
        UIImageSymbolConfiguration *size = [UIImageSymbolConfiguration configurationWithPointSize:17 weight:UIImageSymbolWeightRegular];
        return [UIImage systemImageNamed:name withConfiguration:size];
    }
    if (image) return [image.image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    __block UIImage *picture = nil;
    __block CGFloat drawnX = CGFLOAT_MAX;
    SGForEachView(root, ^(UIView *view) {
        if (view == root || !SGRContextMenuShows(view) || view.subviews.count || !glyphSize(view.bounds.size, 40)
            || [view isKindOfClass:UILabel.class] || [view isKindOfClass:UIImageView.class]) return;
        CGFloat x = [view convertRect:view.bounds toView:root].origin.x;
        if (x >= drawnX || x > root.bounds.size.width / 3) return;
        UIImage *snapshot = [[[UIGraphicsImageRenderer alloc] initWithSize:view.bounds.size] imageWithActions:^(UIGraphicsImageRendererContext *context) {
            [view.layer renderInContext:context.CGContext];
        }];
        if (hasInk(snapshot.CGImage)) {
            picture = snapshot;
            drawnX = x;
        }
    });
    return [picture imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

// Spotify grays a row out (lyrics for a track no source has them for) rather than leaving it out.
static BOOL rowEnabled(UITableView *table, NSIndexPath *path, UITableViewCell *cell, UILabel *title) {
    if (!cell.userInteractionEnabled) return NO;
    id<UITableViewDelegate> delegate = table.delegate;
    if ([delegate respondsToSelector:@selector(tableView:shouldHighlightRowAtIndexPath:)] && ![delegate tableView:table shouldHighlightRowAtIndexPath:path]) return NO;
    CGFloat alpha = 1;
    [title.textColor getRed:NULL green:NULL blue:NULL alpha:&alpha];
    return title.enabled && title.alpha * alpha >= 0.6;
}

SGRSheetRow *SGRContextMenuReadRow(UITableView *table, NSIndexPath *path) {
    UITableViewCell *cell = [table cellForRowAtIndexPath:path];
    BOOL detached = !cell;
    if (detached && [table.dataSource respondsToSelector:@selector(tableView:cellForRowAtIndexPath:)])
        cell = [table.dataSource tableView:table cellForRowAtIndexPath:path];
    if (!cell) return nil;
    if (detached || cell.bounds.size.width < 1 || cell.bounds.size.height < 1) {
        CGRect frame = cell.frame;
        frame.size.width = table.bounds.size.width > 0 ? table.bounds.size.width : 375;
        if (frame.size.height < 1) frame.size.height = table.rowHeight > 0 ? table.rowHeight : 44;
        cell.frame = frame;
        [cell setNeedsLayout];
        [cell layoutIfNeeded];
    }
    NSArray<UILabel *> *labels = labelsIn(cell);
    if (!labels.count) return nil;
    SGRSheetRow *row = [SGRSheetRow new];
    row.path = path;
    row.title = labels[0].text;
    if (labels.count > 1) row.subtitle = labels[1].text;
    row.image = SGRContextMenuGlyph(cell, row.title);
    row.identifier = identifierIn(cell);
    row.enabled = rowEnabled(table, path, cell, labels[0]);
    return row;
}

// A Create row's title is its largest text: a badge Spotify sets beside or above it ("New", "Beta", or its words in
// the app's language) is set smaller, so no badge's words need knowing. Of two the same size, the first that reads.
static UILabel *createTitleIn(UIView *row) {
    UILabel *title = nil;
    for (UILabel *label in labelsIn(row)) {
        if (!title || label.font.pointSize > title.font.pointSize) title = label;
    }
    return title;
}

NSArray<SGRSheetRow *> *SGRContextMenuCreateRows(UIView *root) {
    [root layoutIfNeeded];
    NSMutableArray<UIControl *> *controls = [NSMutableArray array];
    SGForEachView(root, ^(UIView *view) {
        if (![view isKindOfClass:UIControl.class] || ![view.accessibilityIdentifier isEqualToString:kCreateRowIdentifier]) return;
        for (UIView *v = view; v && v != root; v = v.superview) if (!SGRContextMenuShows(v)) return;
        [controls addObject:(UIControl *)view];
    });
    [controls sortUsingComparator:^NSComparisonResult(UIView *a, UIView *b) {
        CGFloat ay = CGRectGetMinY([a convertRect:a.bounds toView:root]), by = CGRectGetMinY([b convertRect:b.bounds toView:root]);
        return ay < by ? NSOrderedAscending : ay > by ? NSOrderedDescending : NSOrderedSame;
    }];
    NSMutableArray<SGRSheetRow *> *rows = [NSMutableArray array];
    for (UIControl *control in controls) {
        UILabel *title = createTitleIn(control);
        if (!title) continue;
        SGRSheetRow *row = [SGRSheetRow new];
        row.control = control;
        row.title = title.text;
        row.image = SGRContextMenuGlyph(control, row.title);
        row.enabled = control.enabled && control.userInteractionEnabled;
        [rows addObject:row];
    }
    return rows;
}

NSData *SGRContextMenuGlyphData(UIImage *glyph) {
    NSData *data = glyph ? [NSKeyedArchiver archivedDataWithRootObject:glyph requiringSecureCoding:YES error:nil] : nil;
    return data.length && data.length < kGlyphBytes ? data : nil;
}

UIImage *SGRContextMenuStoredGlyph(NSDictionary *row) {
    NSData *data = row[@"image"];
    return [data isKindOfClass:NSData.class] ? [NSKeyedUnarchiver unarchivedObjectOfClass:UIImage.class fromData:data error:nil] : nil;
}
