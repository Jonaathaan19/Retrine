// The redesign's ⋯ as the system menu (ContextMenu.h says what and why).
//
// The player's ⋯ is a pull-down button of the mod's (SGRMenuFront) and its sheet lives in a window of the
// mod's (SGRSheetWindow); everything below about opening the menu over a sheet already up is a page's ⋯.
//
// The sheet is ContextMenu_InternalImpl.ContextMenuViewController, presented on its own or as the root of
// ContextMenuNativeNavigationController; its rows are a table sized to its content (Shared/Player/
// SpeedPitchMenu.x and harness/menu say more), each a ContextMenuTableViewCell whose only ivar is the
// containedView Spotify draws the row in (nm on 9.1.78). So a row is read off the cell it fills -- its words
// from its labels, its glyph from its image view or else drawn off the small view at its leading edge -- and
// picked through the table's own delegate, as a tap on it would be.
//
// What UIKit does was checked in the simulator against harness/system-menu/ (iOS 27): a presentation's
// container exists from the presented controller's viewWillAppear: on, not when presentViewController: returns,
// so that is where the sheet is hidden; a menu asked for while the sheet's presentation is still under way
// comes up only some of the time (most of the time on a first showing, not on a second right after a first),
// and the presentation takes 0.2 s and more to end even unanimated, so the menu is asked for a turn after
// viewWillAppear: and, when that does not come, again from the presentation's completion, the sheet going up
// unanimated for that to be soon; -performPrimaryAction brings the menu up over the hidden sheet and calls
// willDisplayMenuForConfiguration: before it returns; a pick runs the action's handler before
// willEndForConfiguration:, so by the end of the menu's dismissal it is known whether there was one; a deferred
// element in the menu's first level, as the player's rows are, is asked for its items as the menu is built, before
// it is up, so they come from the last sheet stored or wait for this one's.
#import <objc/message.h>
#import <objc/runtime.h>
#import "Core/SGCore.h"
#import "Shared/WireGuard/SGWGABI.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Shared/Player/SpeedPitch.h"
#import "Shared/AlbumQueue/AlbumQueue.h"
#import "ContextMenu.h"
#import "MenuLayout.h"
#import "SGRContextMenuRows.h"
#import "SGRDropdownController.h"

// After a pick of Spotify's, how long its sheet has to start going, or to push a page of its own (which shows
// it at once), before it is taken to have stayed up for some other reason and is shown.
static const NSTimeInterval kSettle = 1;
// Poll within the quick-wait budget; after that, sheet layout reports late rows.
static const NSTimeInterval kRowsPoll = 0.1;
// How long a pick made before the sheet has its live rows waits for them before the sheet is shown.
static const NSTimeInterval kQuickWait = 4;
// How long the player's menu waits for Spotify's sheet to be up in the mod's window once its ⋯ action has been run
// for it.
static const NSTimeInterval kRequestWindow = 3;

static NSString *const kSheetClass = @"_TtC24ContextMenu_InternalImpl25ContextMenuViewController";
// The sheet the Library header's + brings up (9.1.90 to 9.2.2), whose rows SGRContextMenuCreateRows reads.
static NSString *const kCreateSheetClass = @"_TtC30PlaylistCreation_SheetPageImpl35BICreatePlaylistSheetViewController";
// How recent a touch on the Library's + must be for the Create sheet that comes to be its menu's.
static const NSTimeInterval kCreateTouchWindow = 2;
static NSString *const kTopMenu = @"com.retrine.systemmenu.top";
static NSString *const kQuickMenu = @"com.retrine.systemmenu.quick";
static NSString *const kLeadMenu = @"com.retrine.systemmenu.lead";
static NSString *const kMoreMenu = @"com.retrine.systemmenu.more";
static NSString *const kUserMore = @"com.retrine.systemmenu.userMore";
// The last complete set of Spotify's rows for each kind of sheet, for More to show before the live ones come.
static NSString *const kStoredRowsKey = @"spotifyglass.redesign.player.menuRows";

static char kAnchorKey, kFrontKey, kSessionKey, kDismissedFocus, kSuccessorWatchKey;
static char kCreateCache, kDimmerMask;
static void noteCreateSource(UIView *source);
static UIView *takeCreateSource(void);

static NSString *createKind(UIView *source) {
    NSString *page = nil, *identity = nil;
    for (UIResponder *r = source.nextResponder; r; r = r.nextResponder) {
        if (![r isKindOfClass:UIViewController.class]) continue;
        if (!page) page = NSStringFromClass(r.class);
        for (NSString *key in @[@"spt_pageURI", @"URI"]) {
            SEL selector = NSSelectorFromString(key);
            if (!SGWGMethodMatches(class_getInstanceMethod(object_getClass(r), selector), "@", @[])) continue;
            id uri = ((id (*)(id, SEL))objc_msgSend)(r, selector);
            if ([uri isKindOfClass:NSURL.class]) uri = [uri absoluteString];
            if ([uri isKindOfClass:NSString.class] && [uri length]) { identity = uri; break; }
        }
        if (identity) break;
    }
    if (!page.length) return nil;
    NSBundle *bundle = NSBundle.mainBundle;
    return [NSString stringWithFormat:@"special.create.%@.%@.%@", [bundle objectForInfoDictionaryKey:@"CFBundleVersion"] ?: @"unknown",
            bundle.preferredLocalizations.firstObject ?: NSLocale.preferredLanguages.firstObject, identity ?: page];
}

@class SGRMenuSession;
// The session whose pick is being fired on its hidden sheet, for a page the row pushes inside the sheet.
static __weak SGRMenuSession *sg_firing;
// Own the outstanding request after the anchor releases its menu. Adoption transfers ownership to the
// sheet; timeout or a newer request releases it. The timeout and row callbacks stay weak (no cycle).
static SGRMenuSession *sg_requesting;
static __weak SGRMenuSession *sg_dispatchingCreate;
static CFTimeInterval sg_requestedAt;
// The session whose sheet is in the mod's own window, and the presentation the mod is making itself.
static __weak SGRMenuSession *sg_hosted;
static BOOL sg_redirecting;

// The player's quick items: what the item says, its symbol, the title of Spotify's row it fires (compared
// without case) and that row's item number, the accessibility identifier of its Encore ListRow on 9.1.78. The
// number is matched first, so a sheet in another language still finds them; the title is the fallback.
static NSArray<NSArray<NSString *> *> *quickItems(void) {
    return @[@[SGL(@"settings.player.hide.share.title", @"Share"), @"square.and.arrow.up", @"share", @"9"],
             @[SGL(@"settings.context_menu.quick.add_to_playlist", @"Add to Playlist"), @"text.badge.plus", @"add to playlist", @"19"],
             @[SGL(@"settings.album.queue.add", @"Add to Queue"), @"text.line.last.and.arrowtriangle.forward", @"add to queue", @"11"]];
}

// Which quick items (their rows' titles) the last sheet of each kind had.
static NSMutableDictionary<NSString *, NSArray<NSString *> *> *sg_quickSeen;

#pragma mark - the sheet

static BOOL isCreateSheet(UIViewController *controller) {
    static Class createClass;
    if (!createClass) createClass = NSClassFromString(kCreateSheetClass);
    return createClass && [controller isKindOfClass:createClass];
}

// Spotify's ContextMenuViewController, or its Create sheet, in what was presented: itself, the root of its navigation
// controller, or a child of a controller wrapped around either.
// Matched by class, not by name: NSStringFromClass gives a Swift class's readable name ("Module.Class") on
// iOS 27, never the mangled one kSheetClass holds.
static UIViewController *sheetIn(UIViewController *presented) {
    static Class sheetClass;
    if (!sheetClass) sheetClass = NSClassFromString(kSheetClass);
    if (!presented) return nil;
    if ((sheetClass && [presented isKindOfClass:sheetClass]) || isCreateSheet(presented)) return presented;
    if ([presented isKindOfClass:UINavigationController.class]) {
        UIViewController *root = ((UINavigationController *)presented).viewControllers.firstObject;
        if ((sheetClass && [root isKindOfClass:sheetClass]) || isCreateSheet(root)) return root;
    }
    for (UIViewController *child in presented.childViewControllers) {
        UIViewController *sheet = sheetIn(child);
        if (sheet) return sheet;
    }
    return nil;
}

static UIViewController *outerController(UIViewController *vc) {
    while (vc.parentViewController) vc = vc.parentViewController;
    return vc;
}

static UIViewController *presentedInTree(UIViewController *vc) {
    UIViewController *presented = vc.presentedViewController;
    if (presented) return presentedInTree(presented) ?: presented;
    for (UIViewController *child in vc.childViewControllers) {
        UIViewController *successor = presentedInTree(child);
        if (successor) return successor;
    }
    return nil;
}

static UITableView *tableIn(UIView *root, int depth) {
    if ([root isKindOfClass:UITableView.class]) return (UITableView *)root;
    if (!root || depth > 5) return nil;
    for (UIView *child in root.subviews) {
        UITableView *table = tableIn(child, depth + 1);
        if (table) return table;
    }
    return nil;
}

static NSInteger rowCount(UITableView *table) {
    NSInteger rows = 0;
    for (NSInteger section = 0; section < table.numberOfSections; section++) rows += [table numberOfRowsInSection:section];
    return rows;
}

// Picks the row as a tap would; a row that answers to no delegate is tapped through the first control in it.
// Only the cells on screen exist, so a row further down is scrolled to first (the table is hidden).
static void selectRow(UITableView *table, NSIndexPath *path) {
    id<UITableViewDelegate> delegate = table.delegate;
    if ([delegate respondsToSelector:@selector(tableView:willSelectRowAtIndexPath:)]) path = [delegate tableView:table willSelectRowAtIndexPath:path];
    if (!path) return;
    if ([delegate respondsToSelector:@selector(tableView:didSelectRowAtIndexPath:)]) {
        [table selectRowAtIndexPath:path animated:NO scrollPosition:UITableViewScrollPositionNone];
        [delegate tableView:table didSelectRowAtIndexPath:path];
        return;
    }
    UITableViewCell *cell = [table cellForRowAtIndexPath:path];
    if (!cell && path.section < table.numberOfSections && path.row < [table numberOfRowsInSection:path.section]) {
        [table scrollToRowAtIndexPath:path atScrollPosition:UITableViewScrollPositionMiddle animated:NO];
        [table layoutIfNeeded];
        cell = [table cellForRowAtIndexPath:path];
    }
    UIControl *control = (UIControl *)SGFirstView(cell, ^BOOL(UIView *view) {
        return [view isKindOfClass:UIControl.class] && view.userInteractionEnabled;
    });
    // Fired outside the log line: a log type that is off skips its arguments.
    NSString *fired = SGRFireControl(control);
    SGLog(@"system menu: the sheet's table has no didSelect, so %@ (row %ld%@)", fired, (long)path.row, cell ? @"" : @", no cell");
}

// The mod's own rows in the table's header or footer view: the view itself or its children, controls of the
// mod's (SG…) with a label. Spotify's own header (the track it is for) is not one.
static NSArray<UIControl *> *modRowsIn(UIView *slot) {
    if (!slot || slot.bounds.size.height < 1) return @[];
    NSMutableArray<UIControl *> *rows = [NSMutableArray array];
    for (UIView *view in [slot isKindOfClass:UIControl.class] ? @[slot] : slot.subviews) {
        if ([view isKindOfClass:UIControl.class] && SGRContextMenuShows(view) && view.accessibilityLabel.length
            && SGClassStartsWith(view.class, @"SG")) [rows addObject:(UIControl *)view];
    }
    return rows;
}

static NSString *controllersIn(UIViewController *presented);

static UIMenu *inlineGroup(NSArray<UIMenuElement *> *children) {
    return [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:children];
}

#pragma mark - one menu

@class SGRMenuAnchor;

// One ⋯ tap: the sheet Spotify presented, the anchor the menu comes from, and what was picked.
//
// The player's ⋯ (`direct`) opens its menu itself, from a button of the mod's (SGRMenuFront), before Spotify has
// done anything: Spotify's sheet is asked for (requestSheet, Spotify's ⋯ action run from
// code) once the menu is up, and presented in a window of the mod's own under the app's (adoptSheet), unseen,
// for its rows and to run them. A page's ⋯ is the other way round: Spotify's sheet comes first, from its tap,
// and the menu is opened over it, hidden (takeOver, open).
@interface SGRMenuSession : NSObject
@property (nonatomic) BOOL direct;
@property (nonatomic) BOOL libraryCreate;
// Spotify's ⋯ (direct), whose action brings its sheet up, and the controller Spotify presented that sheet from.
@property (nonatomic, weak) UIControl *spotify;
@property (nonatomic, weak) UIViewController *presenter;
@property (nonatomic, weak) UIViewController *presented;
@property (nonatomic, weak) SGRMenuAnchor *anchor;
// The player's: its lead items before Spotify's rows, and its own items after them.
@property (nonatomic, copy) SGRMenuItems lead, items;
@property (nonatomic, copy) NSString *kind;
@property (nonatomic) BOOL displayed, revealed, ended, opened;
@property (nonatomic, copy) void (^pick)(void);
// When the ⋯ was touched (0 for a pinned ⋯, whose touch is the Kit's) and when the sheet was taken over, for
// the log of where the time to the menu goes.
@property (nonatomic) CFTimeInterval touchedAt, takenAt;
- (void)open;
- (void)tryEarly;
- (void)present;
- (void)shown;
- (void)reveal;
- (void)hide;
- (void)menuEnded;
- (UIView *)container;
- (void)requestSheet;
- (void)adoptSheet:(UIViewController *)presented from:(UIViewController *)presenter completion:(void (^)(void))completion;
- (void)rowPresented;
- (void)restorePresenterDimmers;
- (void)sheetArrived;
- (UIViewController *)watchSuccessor;
- (UIMenu *)menu;
@end

// An invisible button over the ⋯ that only hosts the menu. It takes touches only while the menu is up
// (UIKit will not present a menu from a view that takes none), so a tap on the ⋯ reaches the ⋯.
@interface SGRMenuAnchor : UIButton <SGRDropdownSessionSource>
@property (nonatomic, strong) SGRMenuSession *session;
- (BOOL)openDropdown;
@end

// The player's ⋯ as a pull-down button of the mod's own (HIG, Pull-down buttons), which opens the menu on touch down,
// as UIKit opens any button's menu, so the menu waits for nothing of Spotify's and Spotify's ⋯ action does not run on
// the tap. Its menu is made afresh as it opens, with a session of its own.
@interface SGRMenuFront : SGRMenuAnchor
@property (nonatomic) BOOL libraryCreate;
@property (nonatomic, weak) UIControl *spotify;
@property (nonatomic, copy) SGRMenuItems lead, items;
@property (nonatomic, copy) SGRMenuKind kind;
@end

@implementation SGRMenuAnchor

- (BOOL)openDropdown {
    SGRMenuSession *session = self.session;
    __weak SGRMenuAnchor *weak = self;
    if (!SGRDropdownPresent(self, session.direct && !session.libraryCreate ? self : nil, [session menu], ^{
        SGRMenuAnchor *anchor = weak;
        if (anchor.session == session) anchor.session = nil;
        anchor.userInteractionEnabled = [anchor isKindOfClass:SGRMenuFront.class];
        [session menuEnded];
        if (anchor.userInteractionEnabled) [anchor sendActionsForControlEvents:UIControlEventTouchUpOutside];
    })) return NO;
    [session shown];
    return YES;
}

- (void)contextMenuInteraction:(UIContextMenuInteraction *)interaction willDisplayMenuForConfiguration:(UIContextMenuConfiguration *)configuration
                      animator:(id<UIContextMenuInteractionAnimating>)animator {
    [super contextMenuInteraction:interaction willDisplayMenuForConfiguration:configuration animator:animator];
    // A header's control on a group's capsule (the Library's +): the capsule and the rest of the group go while it is up.
    SGRGlassGroupMenuOpened(self, animator);
    [self.session shown];
}

- (void)contextMenuInteraction:(UIContextMenuInteraction *)interaction willEndForConfiguration:(UIContextMenuConfiguration *)configuration
                      animator:(id<UIContextMenuInteractionAnimating>)animator {
    [super contextMenuInteraction:interaction willEndForConfiguration:configuration animator:animator];
    SGRGlassGroupMenuClosed(self);
    SGRMenuSession *session = self.session;
    self.session = nil;
    self.userInteractionEnabled = [self isKindOfClass:SGRMenuFront.class];
    // At once, not at the end of the menu's dismissal: on the phone that end never came (the animator's
    // completion never ran), so every pick and close waited out a 3 s limit with the hidden sheet over the
    // player. The pick fires a turn later, which the sheet takes while the menu is still fading.
    [session menuEnded];
    // The player's ⋯ is pressed for as long as its menu is up (the touch that opened it was canceled at once,
    // as the menu came): its targets for the press are told now that it is let go.
    if ([self isKindOfClass:SGRMenuFront.class]) [self sendActionsForControlEvents:UIControlEventTouchUpOutside];
}

@end

@implementation SGRMenuFront

- (void)beginSession {
    SGRMenuSession *session = [SGRMenuSession new];
    session.direct = YES;
    session.opened = YES;
    session.touchedAt = session.takenAt = CACurrentMediaTime();
    session.anchor = self;
    session.spotify = self.spotify;
    session.libraryCreate = self.libraryCreate;
    session.lead = self.lead;
    session.items = self.items;
    session.kind = self.libraryCreate ? createKind(self.spotify) : self.kind ? self.kind() : nil;
    self.session = session;
}

- (void)openPlayerDropdown {
    if (self.session) return;
    [self beginSession];
    if (self.libraryCreate && ![self.session menu]) {
        [self.session requestSheet];
        return;
    }
    if (![self openDropdown]) {
        self.session = nil;
        if (self.libraryCreate) noteCreateSource(self.spotify);
        SGRFireControl(self.spotify);
    }
}

- (BOOL)accessibilityActivate {
    if (!SGBelowiOS26()) return [super accessibilityActivate];
    [self openPlayerDropdown];
    return YES;
}

- (UIContextMenuConfiguration *)contextMenuInteraction:(UIContextMenuInteraction *)interaction configurationForMenuAtLocation:(CGPoint)location {
    [self beginSession];
    self.menu = [self.session menu];
    return [super contextMenuInteraction:interaction configurationForMenuAtLocation:location];
}

// Touch-down diagnostics show the button's state and placement without doing a window hit test on every layout.
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesBegan:touches withEvent:event];
    CGRect frame = [self convertRect:self.bounds toView:nil];
    UIView *hit = [self.window hitTest:CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame)) withEvent:nil];
    SGLog(@"system menu: touch down on the mod's ⋯ at %@ in the window (menu %@, %@, Spotify's ⋯ %@); a touch at its middle reaches %@",
          NSStringFromCGRect(frame), self.menu ? @"held" : @"none", self.enabled && self.userInteractionEnabled ? @"taking touches" : @"not taking touches",
          self.spotify ? @"known" : @"not laid out yet", hit == self ? @"it" : NSStringFromClass(hit.class));
}

// UIKit cancels the touch as the menu comes up, and the press holds until the menu ends (willEndForConfiguration:).
// A touch canceled with no menu up is a touch let go.
- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesCancelled:touches withEvent:event];
    if (!self.session) [self sendActionsForControlEvents:UIControlEventTouchUpOutside];
}

@end


#pragma mark - the mod's window for Spotify's sheet

// The player's menu is a presentation of UIKit's own from the player, so while it is up nothing else can be
// presented there: Spotify's sheet, asked for once the menu is up, would be turned down (simulator, iOS 27). It is
// presented instead in a window of the mod's under the app's, where it lays out and gets its rows unseen. Shown,
// the window comes up over the app's until the sheet is gone. A touch that lands on nothing of the sheet's goes
// through it.
@interface SGRSheetWindow : UIWindow
@end
@implementation SGRSheetWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    return hit == self || hit == self.rootViewController.viewIfLoaded ? nil : hit;
}
@end

static SGRSheetWindow *sg_host;

static SGRSheetWindow *hostWindow(UIWindowScene *scene) {
    if (!scene) return nil;
    if (sg_host.windowScene != scene) {
        sg_host = [[SGRSheetWindow alloc] initWithWindowScene:scene];
        UIViewController *root = [UIViewController new];
        root.view.backgroundColor = UIColor.clearColor;
        sg_host.rootViewController = root;
        sg_host.backgroundColor = UIColor.clearColor;
        sg_host.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    }
    sg_host.windowLevel = UIWindowLevelNormal - 1;
    sg_host.hidden = NO;
    return sg_host;
}

// The presentation container leaves the window on dismissal, whether programmatic or interactive.
@interface SGRSheetLifetime : UIView
@end
@implementation SGRSheetLifetime
- (void)willMoveToWindow:(UIWindow *)window {
    if (!window) self.window.windowLevel = UIWindowLevelNormal - 1;
    [super willMoveToWindow:window];
}
@end

static void raiseHost(UIView *container) {
    UIWindow *window = container.window;
    if (!window || window != sg_host || sg_host.windowLevel >= UIWindowLevelNormal) return;
    sg_host.windowLevel = UIWindowLevelNormal + 1;
    [container addSubview:[SGRSheetLifetime new]];
}

@implementation SGRMenuSession {
    // The sheet's rows in its groups (the mod's header rows, each section, the mod's footer rows), nil until
    // the sheet has them; read once.
    NSArray<NSArray<SGRSheetRow *> *> *_groups;
    __weak UITableView *_table;
    // Run once the rows are read: More's items, a quick pick waiting for its row.
    NSMutableArray<dispatch_block_t> *_whenRead;
    // A quick pick is waiting for the rows, which keeps the poll going after the menu has gone.
    BOOL _waiting;
    SGRMenuLayout *_layout;
    NSArray<UIMenuElement *> *_leadItems, *_modItems;
    NSTimer *_poll;
    BOOL _rowsActive, _rowsRequested, _rowsExhausted, _readingRows;
    NSUInteger _rowAttempts;
    CFTimeInterval _openedAt, _askedAt;
    // The menu is asked for while the sheet's presentation is still under way, which UIKit takes only some of
    // the time; if it does not come, it is asked for again once the sheet is up.
    BOOL _early, _wasEarly;
    // Direct: Spotify's sheet asked for, and when; it is up in the mod's window; it did not come or come up; the menu
    // closed with nothing for it to do, so it goes as it comes; a row picked on it presented something of Spotify's.
    BOOL _requested, _arrived, _failed, _dropOnArrival, _rowPresented;
    NSMapTable<UIView *, NSArray *> *_dimmers;
    CFTimeInterval _requestedAt;
}

- (instancetype)init {
    if (!(self = [super init])) return nil;
    // The player's rows are in its menu's first level, so UIKit asks for them as the menu is built, before it is up.
    _whenRead = [NSMutableArray array];
    _rowsActive = UIApplication.sharedApplication.applicationState == UIApplicationStateActive;
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserver:self selector:@selector(rowsResigned) name:UIApplicationWillResignActiveNotification object:nil];
    [center addObserver:self selector:@selector(rowsActivated) name:UIApplicationDidBecomeActiveNotification object:nil];
    return self;
}

- (void)dealloc {
    [_poll invalidate];
    [self restorePresenterDimmers];
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)rowsResigned {
    _rowsActive = NO;
    [_poll invalidate];
    _poll = nil;
}

- (void)rowsActivated {
    _rowsActive = YES;
    [self rowsChanged];
    if (_rowsRequested) [self pollRows];
}

- (void)completeRowWaiters {
    NSArray<dispatch_block_t> *waiting = _whenRead;
    _whenRead = [NSMutableArray array];
    for (dispatch_block_t block in waiting) block();
}

- (void)rowsChanged {
    if (!_groups && !(self.ended && !_waiting)) [self readRows];
}

- (UIViewController *)sheet {
    return sheetIn(self.presented);
}

// The presentation's container, which the sheet is hidden in. Asked of the controller UIKit presented: a
// controller inside it (the sheet, taken over as it appeared inside one of Spotify's) would answer with a
// presentation controller of its own, made then, holding nothing.
- (UIView *)container {
    return outerController(self.presented).presentationController.containerView;
}

- (void)open {
    if (self.opened) return;
    self.opened = YES;
    SGRMenuAnchor *anchor = self.anchor;
    if (!anchor.window || !self.presented.presentingViewController) {
        SGLog(@"system menu: the ⋯ left the screen before its menu could open, Spotify's sheet shown");
        [self reveal];
        return;
    }
    _openedAt = CACurrentMediaTime();
    // A turn later, so the menu never comes up in the same turn as the touch that opened Spotify's sheet.
    dispatch_async(dispatch_get_main_queue(), ^{ [self present]; });
}

// The first try, a turn after the sheet starts to appear, before its presentation is over: the wait for that is
// the most the mod adds between the touch and the menu (0.2 s and more in the simulator, even unanimated). UIKit
// brings a menu up then only some of the time, so a try that does not come is let go and open asks again once
// the sheet is up.
- (void)tryEarly {
    if (self.opened || self.displayed || self.ended || self.revealed) return;
    _early = _wasEarly = YES;
    [self present];
}

// The menu up from the anchor, at once, with what needs nothing of the sheet; Spotify's rows are read after it is
// asked for, so the time they take is not the menu's.
- (void)present {
    if (self.displayed || self.ended || self.revealed) return;
    // The Create sheet is up by now: rows it does not have are rows it never will in a way the menu can read.
    if (isCreateSheet(self.sheet) && ![self readRows]) {
        SGLog(@"system menu: the Create sheet has no rows to read, Spotify's sheet shown");
        [self reveal];
        return;
    }
    if (!_whenRead) _whenRead = [NSMutableArray array];
    SGRMenuAnchor *anchor = self.anchor;
    if (!anchor.window || !self.presented.presentingViewController) {
        SGLog(@"system menu: the ⋯ left the screen before its menu could open, Spotify's sheet shown");
        [self reveal];
        return;
    }
    if (!_askedAt) _askedAt = CACurrentMediaTime();
    anchor.session = self;
    if (SGBelowiOS26()) {
        if (![anchor openDropdown]) { anchor.session = nil; [self reveal]; }
        else if (![self readRows]) [self pollRows];
        return;
    }
    anchor.menu = [self menu];
    anchor.userInteractionEnabled = YES;
    SEL perform = NSSelectorFromString(@"performPrimaryAction");
    if ([anchor respondsToSelector:perform]) ((void (*)(id, SEL))objc_msgSend)(anchor, perform);
    if (!self.displayed) {
        UIContextMenuInteraction *interaction = anchor.contextMenuInteraction;
        for (id<UIInteraction> each in anchor.interactions) {
            if (!interaction && [(id)each isKindOfClass:UIContextMenuInteraction.class]) interaction = (UIContextMenuInteraction *)each;
        }
        SEL present = NSSelectorFromString(@"_presentMenuAtLocation:");
        if ([interaction respondsToSelector:present]) {
            CGPoint middle = CGPointMake(CGRectGetMidX(anchor.bounds), CGRectGetMidY(anchor.bounds));
            ((void (*)(id, SEL, CGPoint))objc_msgSend)(interaction, present, middle);
        }
    }
    // Both ways answer before they return; one more turn is given for an OS that answers a moment later.
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!self.displayed && !self.ended && self->_early) {
            self->_early = NO;
            anchor.userInteractionEnabled = NO;
            anchor.session = nil;
            static int logged;
            if (logged++ < 3) SGLog(@"system menu: the menu asked for while Spotify's sheet came up did not come, asked again once it is up");
            return;
        }
        self->_early = NO;
        if (!self.displayed && !self.ended) {
            SGLog(@"system menu: the menu did not come up, Spotify's sheet shown");
            anchor.userInteractionEnabled = NO;
            anchor.session = nil;
            [self reveal];
            return;
        }
        if (![self readRows]) [self pollRows];
    });
}

// Where the time from the ⋯ touch to the menu on screen went, in seconds after the touch (after the takeover for
// a pinned ⋯).
- (void)shown {
    if (self.displayed) return;
    self.displayed = YES;
    if (!_whenRead) _whenRead = [NSMutableArray array];
    if (self.direct) {
        SGLog(@"system menu: the player's menu is up %.3f s after the touch down on its ⋯ (Spotify's sheet not asked for yet)",
              CACurrentMediaTime() - self.touchedAt);
        // A turn later, so nothing of Spotify's stands in the way of the menu's first frames.
        dispatch_async(dispatch_get_main_queue(), ^{ [self requestSheet]; });
        return;
    }
    CFTimeInterval now = CACurrentMediaTime(), from = self.touchedAt ?: self.takenAt;
    SGLog(@"system menu: the menu is up %.2f s after the %@: Spotify's sheet taken over at %.2f, first asked for at %.2f%@, %@",
          now - from, self.touchedAt ? @"⋯ touch" : @"takeover", self.takenAt - from, _askedAt - from,
          _wasEarly ? @" while the sheet came up" : @"", _openedAt ? [NSString stringWithFormat:@"the sheet up at %.2f", _openedAt - from] : @"before the sheet was up");
}

#pragma mark Spotify's sheet, for the player's menu

// Runs Spotify's ⋯ action from code, as the tap the menu kept from it would have: its sheet comes up, is taken
// for this menu (the presentation hook) and goes into the mod's window.
- (void)requestSheet {
    if (!self.direct || self.presented || _requested || (self.libraryCreate && self.ended && !_waiting && !self.pick)) return;
    _requested = YES;
    _requestedAt = CACurrentMediaTime();
    sg_requesting = self;
    sg_requestedAt = _requestedAt;
    // Speed and pitch's sheet test (and Edit info's) counts the ⋯'s touch, which the menu kept from Spotify's ⋯.
    if (self.libraryCreate) noteCreateSource(self.spotify);
    else SGPlayerMenuMarkPlayers();
    if (self.libraryCreate) sg_dispatchingCreate = self;
    NSString *how = SGRFireControl(self.spotify);
    if (sg_dispatchingCreate == self) sg_dispatchingCreate = nil;
    SGLog(@"system menu: Spotify's sheet asked for, %.3f s after the touch down, by %@", _requestedAt - self.touchedAt, how);
    __weak SGRMenuSession *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kRequestWindow * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        SGRMenuSession *session = weakSelf;
        // The sheet up in the mod's window, or a newer request, ended this one; its old timeout must do nothing.
        if (!session || session->_arrived || (!session.libraryCreate && sg_requesting && sg_requesting != session)) return;
        // Taken and being presented there (UIKit gave it a presenting controller), only not done yet: what waits goes
        // on to the rows' own bounded wait, as for a sheet that is up, so a pick made before keeps waiting for its row.
        if (session.presented.presentingViewController) {
            SGLog(@"system menu: Spotify's sheet is still being presented in the mod's window %.0f s after it was asked for, its rows waited for",
                  kRequestWindow);
            [session pollRows];
            return;
        }
        // Taken but never presented (UIKit dropped it) is no more use than a sheet that never came: the rows are
        // waited for from its arrival on (pollRows), and nothing else would end the wait.
        BOOL came = sg_requesting != session;
        if (sg_requesting == session) sg_requesting = nil;
        session->_failed = YES;
        SGLog(came ? @"system menu: Spotify's sheet came but was not up in the mod's window %.0f s after it was asked for"
                   : @"system menu: Spotify's sheet did not come %.0f s after it was asked for", kRequestWindow);
        session->_waiting = NO;
        if (session.libraryCreate && !session.displayed && session.anchor.session == session) {
            session.ended = YES;
            session.anchor.session = nil;
        }
        [session completeRowWaiters];
        [session refreshPlayerMenu];
    });
}

// Spotify's sheet, asked for, on its way up from `presenter`: presented in the mod's window instead, unseen.
- (void)adoptSheet:(UIViewController *)presented from:(UIViewController *)presenter completion:(void (^)(void))completion {
    self.presented = presented;
    self.presenter = presenter;
    self.takenAt = CACurrentMediaTime();
    objc_setAssociatedObject(presented, &kSessionKey, self, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    sg_hosted = self;
    SGRSheetWindow *host = hostWindow(presenter.viewIfLoaded.window.windowScene ?: self.anchor.window.windowScene);
    SGLog(@"system menu: Spotify's sheet (%@) came %.3f s after it was asked for, %.3f s after the touch down; kept in the mod's window",
          controllersIn(presented), self.takenAt - _requestedAt, self.takenAt - self.touchedAt);
    UIViewController *root = host.rootViewController;
    // On an iPad the sheet is a popover from Spotify's ⋯: its transition (a custom presentation) makes a
    // NavigationUI_SheetImpl.PopoverPresentationController, a UIPopoverPresentationController whose source view is the
    // ⋯, and a popover presented from the mod's window with its source view in the app's is dropped by UIKit without
    // a word: no presenting controller, no completion (Spotify 9.2.0, iPad simulator). Its presentation controller is
    // made now, as UIKit makes it on presenting and then uses, and its source becomes the same place on screen in the
    // mod's window, so it points where it would have.
    UIPresentationController *made = presented.presentationController;
    UIPopoverPresentationController *popover = [made isKindOfClass:UIPopoverPresentationController.class] ? (UIPopoverPresentationController *)made : nil;
    UIView *source = popover.sourceView;
    if (source && source.window != host) {
        CGRect rect = [source convertRect:CGRectIsEmpty(popover.sourceRect) ? source.bounds : popover.sourceRect toCoordinateSpace:root.view];
        popover.sourceView = root.view;
        popover.sourceRect = rect;
        SGLog(@"system menu: Spotify's sheet is a popover, its source (%@) moved into the mod's window at %@", NSStringFromClass(source.class), NSStringFromCGRect(rect));
    }
    void (^present)(void) = ^{
        sg_redirecting = YES;
        [root presentViewController:presented animated:NO completion:^{
            if (completion) completion();
            [self sheetArrived];
        }];
        sg_redirecting = NO;
        [self hide];
    };
    // An earlier sheet still there (its menu closed while it came) goes first.
    if (root.presentedViewController) [root dismissViewControllerAnimated:NO completion:present];
    else present();
}

- (void)sheetArrived {
    _arrived = YES;
    if (_dropOnArrival && !_waiting) {
        [self.presented.presentingViewController dismissViewControllerAnimated:NO completion:nil];
        return;
    }
    if (![self readRows]) [self pollRows];
}

// Something of Spotify's was presented while a row picked on this sheet fired: the row's own sheet.
- (void)rowPresented {
    _rowPresented = YES;
}

- (UIViewController *)watchSuccessor {
    UIViewController *successor = presentedInTree(outerController(self.presented));
    if (successor) {
        __weak SGRMenuSession *weak = self;
        objc_setAssociatedObject(successor, &kSuccessorWatchKey, ^{
            [weak settleRowPresentation];
        }, OBJC_ASSOCIATION_COPY_NONATOMIC);
    }
    return successor;
}

- (UIViewController *)settleRowPresentation {
    UIViewController *outer = outerController(self.presented);
    UIViewController *from = outer.presentingViewController;
    BOOL ownsSheet = from && from.presentedViewController == outer && !outer.isBeingDismissed &&
                     !self.revealed && objc_getAssociatedObject(outer, &kSessionKey) == self;
    if (ownsSheet && (!self.direct || self.libraryCreate)) {
        UIViewController *successor = [self watchSuccessor];
        if (successor) return successor;
    }
    if (sg_firing == self) sg_firing = nil;
    if (ownsSheet) [from dismissViewControllerAnimated:NO completion:nil];
    return nil;
}

#pragma mark the menu

static UIMenuElement *withoutIcon(UIMenuElement *item) {
    if ([item isKindOfClass:UIAction.class]) {
        ((UIAction *)item).image = nil;
        return item;
    }
    UIMenu *menu = (UIMenu *)item;
    NSMutableArray *children = [NSMutableArray array];
    for (UIMenuElement *child in menu.children) [children addObject:withoutIcon(child)];
    UIMenu *plain = [UIMenu menuWithTitle:menu.title image:nil identifier:menu.identifier options:menu.options children:children];
    plain.subtitle = menu.subtitle;
    plain.preferredElementSize = menu.preferredElementSize;
    return plain;
}

// Only the default layout leaves Like (18) and Hide (7) in Spotify's group.
- (NSArray *)arrangeRows:(NSArray *)groups slots:(NSMutableDictionary *)slots {
    BOOL custom = !SGRPlayerMenuLayoutIsDefault(_layout);
    NSMutableArray *result = [NSMutableArray array];
    for (UIMenuElement *element in groups) {
        if (![element isKindOfClass:UIMenu.class]) {
            [result addObject:element];
            continue;
        }
        UIMenu *group = (UIMenu *)element;
        NSMutableArray *kept = [NSMutableArray array];
        for (UIAction *action in group.children) {
            NSString *slot = [action.identifier isEqual:@"18"] ? @"save" : [action.identifier isEqual:@"7"] ? @"hide" : nil;
            if (slot && (_groups || (!_failed && !_rowsExhausted))) {
                if (!(action.attributes & UIMenuElementAttributesDisabled)) {
                    if (custom && SGRShowMenuIcons() && !action.image) action.image = ((UIAction *)slots[slot]).image;
                    slots[slot] = custom ? action : nil;
                }
                if (custom) continue;
            }
            [kept addObject:action];
        }
        if (kept.count) [result addObject:kept.count == group.children.count ? group : [group menuByReplacingChildren:kept]];
    }
    return result;
}

- (UIMenu *)playerMenuWithRows:(NSArray *)rows {
    NSMutableDictionary *slots = [NSMutableDictionary dictionary];
    for (UIAction *item in _leadItems) slots[item.identifier] = item;
    NSArray *spotify = rows ? [self arrangeRows:rows slots:slots] : @[[self deferredRows]];
    BOOL defaultLayout = SGRPlayerMenuLayoutIsDefault(_layout);
    if (spotify.count || defaultLayout) slots[@"spotify"] = [UIMenu menuWithTitle:@"" image:nil identifier:kMoreMenu options:UIMenuOptionsDisplayInline children:spotify];
    NSMutableArray *main = [NSMutableArray array];
    UIMenu *quick = [self quickRow];
    if (quick) [main addObject:quick];
    if (defaultLayout) {
        NSMutableArray *lead = [NSMutableArray array];
        for (UIAction *item in _leadItems) if (slots[item.identifier]) [lead addObject:item];
        if (lead.count) [main addObject:[UIMenu menuWithTitle:@"" image:nil identifier:kLeadMenu options:UIMenuOptionsDisplayInline children:lead]];
        if (slots[@"spotify"]) [main addObject:slots[@"spotify"]];
        if (_modItems.count) [main addObject:inlineGroup(_modItems)];
    } else {
        for (UIMenuElement *item in _modItems) {
            NSString *key = [item isKindOfClass:UIMenu.class] ? ((UIMenu *)item).identifier : ((UIAction *)item).identifier;
            slots[key] = item;
        }
        NSMutableArray *more = [NSMutableArray array];
        for (NSString *key in _layout[@"main"]) if (slots[key]) [main addObject:slots[key]];
        for (NSString *key in _layout[@"more"]) if (slots[key]) [more addObject:slots[key]];
        if (more.count) [main addObject:[UIMenu menuWithTitle:SGL(@"menu.more", @"More")
            image:SGRShowMenuIcons() ? [UIImage systemImageNamed:@"ellipsis.circle"] : nil identifier:kUserMore options:0 children:more]];
    }
    return [UIMenu menuWithTitle:@"" image:nil identifier:kTopMenu options:0 children:main];
}

- (UIMenu *)menu {
    if (self.direct && self.libraryCreate) {
        NSArray *rows = _groups ? [self rowElements] : [self storedElements];
        return rows.count ? [UIMenu menuWithChildren:rows] : nil;
    }
    if (SGBelowiOS26() && !self.items && _groups) return [UIMenu menuWithChildren:[self rowElements]];
    if (!self.items) return [UIMenu menuWithChildren:@[[self deferredRows]]];
    _layout = SGRPlayerMenuLayout();
    _leadItems = self.lead ? self.lead(self.anchor) : @[];
    _modItems = self.items(self.anchor);
    if (!SGRShowMenuIcons()) {
        NSMutableArray *plain = [NSMutableArray array];
        for (UIMenuElement *item in _modItems) [plain addObject:withoutIcon(item)];
        _modItems = plain;
        for (UIAction *action in _leadItems) action.image = nil;
    }
    NSArray *stored = [self storedElements];
    return [self playerMenuWithRows:_groups ? [self rowElements] : stored.count ? stored : nil];
}

static UIMenu *findMenu(UIMenu *menu, NSString *identifier) {
    if ([menu.identifier isEqual:identifier]) return menu;
    for (UIMenuElement *item in menu.children) if ([item isKindOfClass:UIMenu.class]) {
        UIMenu *match = findMenu((UIMenu *)item, identifier);
        if (match) return match;
    }
    return nil;
}

- (UIMenu *)visibleMenu:(UIMenu *)visible withRows:(NSArray *)rows {
    if (!self.items) return [visible menuByReplacingChildren:rows];
    UIMenu *replacement = findMenu([self playerMenuWithRows:rows], visible.identifier);
    return replacement ? [visible menuByReplacingChildren:replacement.children] : visible;
}

// The sheet's rows as menu items, but for the quick ones. Uncached: every menu reads the sheet it was opened with.
- (UIDeferredMenuElement *)deferredRows {
    __weak SGRMenuSession *weakSelf = self;
    return [UIDeferredMenuElement elementWithUncachedProvider:^(void (^completion)(NSArray<UIMenuElement *> *)) {
        SGRMenuSession *session = weakSelf;
        if (!session || session->_groups) {
            NSArray *rows = session ? [session rowElements] : @[];
            completion(session.items ? [session arrangeRows:rows slots:nil] : rows);
            return;
        }
        // Asked as the menu is built, before it is up: the sheet is asked for once it is (shown).
        if (session.direct && session.displayed) [session requestSheet];
        if (session->_failed || session->_rowsExhausted) {
            completion([session unavailable]);
            return;
        }
        SGLog(@"system menu: Spotify's rows asked for before the sheet has them");
        [session->_whenRead addObject:^{
            SGRMenuSession *read = weakSelf;
            NSArray<UIMenuElement *> *elements = read ? (read->_groups ? [read rowElements] : [read unavailable]) : @[];
            completion(read.items ? [read arrangeRows:elements slots:nil] : elements);
            if (SGBelowiOS26()) return;
            // UIKit can leave its loading row up although the rows were handed to it: the menu it shows is built
            // again after this one, and its deferred element is never asked (the songs liked by one artist, device
            // 2026-10-23). The visible menu is then given the rows in place of it, tried as the menu comes on screen.
            for (NSNumber *after in @[@0.15, @0.45, @0.9]) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(after.doubleValue * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    SGRMenuSession *later = weakSelf;
                    if (!later || later.ended) return;
                    [later.anchor.contextMenuInteraction updateVisibleMenuWithBlock:^UIMenu *(UIMenu *visible) {
                        UIMenu *group = later.items ? findMenu(visible, kMoreMenu) : visible;
                        return [group.children.firstObject isKindOfClass:UIDeferredMenuElement.class]
                            ? [later visibleMenu:visible withRows:later->_groups ? [later rowElements] : [later unavailable]] : visible;
                    }];
                });
            }
        }];
    }];
}

- (NSArray<UIMenuElement *> *)rowElements {
    NSMutableArray<UIMenuElement *> *groups = [NSMutableArray array];
    for (NSArray<SGRSheetRow *> *group in _groups) {
        NSMutableArray<UIMenuElement *> *actions = [NSMutableArray array];
        for (SGRSheetRow *row in group) {
            if (!row.quick) [actions addObject:[self actionFor:row]];
        }
        if (actions.count) [groups addObject:inlineGroup(actions)];
    }
    return groups;
}

// Shown when Spotify's sheet never came, so More is not left loading.
- (NSArray<UIMenuElement *> *)unavailable {
    UIAction *none = [UIAction actionWithTitle:SGL(@"settings.context_menu.options_not_loaded", @"Spotify's options did not load") image:nil identifier:nil handler:^(UIAction *action) {}];
    none.attributes = UIMenuElementAttributesDisabled;
    return @[none];
}

static NSString *storedKey(NSString *kind) {
    return [NSString stringWithFormat:@"%@.%@", kStoredRowsKey, kind.length ? kind : @"track"];
}

// The rows the last sheet of this kind had, as stored: title, subtitle, enabled and glyph, but for the quick ones.
// Picking one waits for the live rows and fires the row of that title (fireTitle).
- (NSArray<UIMenuElement *> *)storedElements {
    NSArray<NSArray<NSDictionary *> *> *groups = self.libraryCreate && !self.kind ? objc_getAssociatedObject(self.spotify, &kCreateCache)
        : [NSUserDefaults.standardUserDefaults arrayForKey:storedKey(self.kind)];
    if (![groups isKindOfClass:NSArray.class]) return nil;
    __weak SGRMenuSession *weakSelf = self;
    NSMutableArray<UIMenuElement *> *elements = [NSMutableArray array];
    for (NSArray<NSDictionary *> *group in groups) {
        if (![group isKindOfClass:NSArray.class]) continue;
        NSMutableArray<UIMenuElement *> *actions = [NSMutableArray array];
        for (NSDictionary *row in group) {
            NSString *title = [row isKindOfClass:NSDictionary.class] ? row[@"title"] : nil;
            if (![title isKindOfClass:NSString.class]) continue;
            NSString *identifier = [row[@"identifier"] isKindOfClass:NSString.class] ? row[@"identifier"] : nil;
            UIAction *action = [UIAction actionWithTitle:title image:SGRShowMenuIcons() ? SGRContextMenuStoredGlyph(row) : nil identifier:identifier handler:^(UIAction *picked) {
                weakSelf.pick = ^{ [weakSelf fireTitle:title]; };
            }];
            NSString *subtitle = row[@"subtitle"];
            if ([subtitle isKindOfClass:NSString.class]) action.subtitle = subtitle;
            if ([row[@"enabled"] isEqual:@NO]) action.attributes = UIMenuElementAttributesDisabled;
            [actions addObject:action];
        }
        if (actions.count) [elements addObject:inlineGroup(actions)];
    }
    return elements;
}

// Keeps a complete read of the rows (all but the quick ones) for the next menu of this kind, when it differs.
- (void)storeRows {
    NSMutableArray *groups = [NSMutableArray array];
    for (NSArray<SGRSheetRow *> *group in _groups) {
        NSMutableArray *rows = [NSMutableArray array];
        for (SGRSheetRow *row in group) {
            if (row.quick || !row.title.length) continue;
            NSMutableDictionary *stored = [@{@"title": row.title, @"enabled": @(row.enabled)} mutableCopy];
            if (row.subtitle.length) stored[@"subtitle"] = row.subtitle;
            if (row.identifier.length) stored[@"identifier"] = row.identifier;
            NSData *glyph = SGRContextMenuGlyphData(row.image);
            if (glyph) stored[@"image"] = glyph;
            [rows addObject:stored];
        }
        if (rows.count) [groups addObject:rows];
    }
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if (self.libraryCreate && !self.kind) {
        objc_setAssociatedObject(self.spotify, &kCreateCache, groups.copy, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    if (!groups.count || [[defaults arrayForKey:storedKey(self.kind)] isEqual:groups]) return;
    [defaults setObject:groups forKey:storedKey(self.kind)];
}

// The live rows came while the player's menu shows the stored ones or the loading row: they are put right in place.
- (void)refreshPlayerMenu {
    if (!self.direct || !self.displayed || self.ended) return;
    if (self.libraryCreate) {
        if (_failed) SGRDropdownUpdate(self.anchor, [UIMenu menuWithChildren:[self unavailable]]);
        return;
    }
    // The original flat menu keeps cached options on timeout, but its title controls come back.
    NSArray<UIMenuElement *> *live = _groups ? [self rowElements]
        : SGRPlayerMenuLayoutIsDefault(_layout) ? [self storedElements] : nil;
    if (!_groups && !live.count) live = [self unavailable];
    if (SGBelowiOS26()) { SGRDropdownUpdate(self.anchor, [self playerMenuWithRows:live]); return; }
    [self.anchor.contextMenuInteraction updateVisibleMenuWithBlock:^UIMenu *(UIMenu *visible) {
        return [self visibleMenu:visible withRows:live];
    }];
}

- (UIAction *)actionFor:(SGRSheetRow *)row {
    __weak SGRMenuSession *weakSelf = self;
    UIAction *action = [UIAction actionWithTitle:row.title image:SGRShowMenuIcons() ? row.image : nil identifier:self.items ? row.identifier : nil handler:^(UIAction *picked) {
        weakSelf.pick = ^{ [weakSelf fire:row]; };
    }];
    action.subtitle = row.subtitle;
    if (!row.enabled) action.attributes = UIMenuElementAttributesDisabled;
    return action;
}

- (SGRSheetRow *)rowForQuick:(NSString *)quick {
    for (NSArray<SGRSheetRow *> *group in _groups) {
        for (SGRSheetRow *row in group) if ([row.quick isEqualToString:quick]) return row;
    }
    return nil;
}

// Share, Add to playlist and Add to queue as a row of three, those this sheet has: once it has its rows, the
// ones found in them; before, the ones the last sheet of this kind had, or all three.
- (UIMenu *)quickRow {
    NSArray<NSString *> *seen = sg_quickSeen[self.kind ?: @""];
    NSMutableArray<UIMenuElement *> *actions = [NSMutableArray array];
    __weak SGRMenuSession *weakSelf = self;
    for (NSArray<NSString *> *item in quickItems()) {
        NSString *quick = item[2];
        SGRSheetRow *row = [self rowForQuick:quick];
        if (_groups ? !row : (seen && ![seen containsObject:quick])) continue;
        UIAction *action = [UIAction actionWithTitle:item[0] image:[UIImage systemImageNamed:item[1]] identifier:nil handler:^(UIAction *picked) {
            weakSelf.pick = ^{ [weakSelf fireQuick:quick]; };
        }];
        if (row && !row.enabled) action.attributes = UIMenuElementAttributesDisabled;
        [actions addObject:action];
    }
    if (!actions.count) return nil;
    UIMenu *row = [UIMenu menuWithTitle:@"" image:nil identifier:kQuickMenu options:UIMenuOptionsDisplayInline children:actions];
    // Medium, a symbol over a short label: the HIG keeps small, symbols alone, for actions as closely related
    // as Bold and Italic, and gives medium to three important ones, which these are.
    row.preferredElementSize = UIMenuElementSizeMedium;
    return row;
}

#pragma mark the rows

- (void)pollRows {
    _rowsRequested = YES;
    if (_poll || !_rowsActive || UIApplication.sharedApplication.applicationState != UIApplicationStateActive
        || _groups || self.revealed || (self.ended && !_waiting) || _rowAttempts >= (NSUInteger)ceil(kQuickWait / kRowsPoll)) return;
    __weak SGRMenuSession *weakSelf = self;
    // In the common modes, so a scroll through the menu does not hold the rows back.
    _poll = [NSTimer timerWithTimeInterval:kRowsPoll repeats:YES block:^(NSTimer *timer) {
        SGRMenuSession *session = weakSelf;
        if (session) session->_rowAttempts++;
        if (!session || !session->_rowsActive || UIApplication.sharedApplication.applicationState != UIApplicationStateActive
            || session.revealed || (session.ended && !session->_waiting) || [session readRows]
            || session->_rowAttempts >= (NSUInteger)ceil(kQuickWait / kRowsPoll)) {
            [timer invalidate];
            if (session) {
                session->_poll = nil;
                session->_rowsRequested = NO;
                if (!session->_groups && session->_rowAttempts >= (NSUInteger)ceil(kQuickWait / kRowsPoll)) {
                    session->_rowsExhausted = YES;
                    [session completeRowWaiters];
                    if (session.libraryCreate && !session.ended) [session reveal];
                    else [session refreshPlayerMenu];
                }
            }
        }
    }];
    [NSRunLoop.mainRunLoop addTimer:_poll forMode:NSRunLoopCommonModes];
}

// Reads the sheet's rows once it has them, and runs what waited for them. Whether they are read.
- (BOOL)readRows {
    if (_readingRows || !_rowsActive || UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return NO;
    if (_groups) return YES;
    UIViewController *sheet = self.sheet;
    CFTimeInterval started = CACurrentMediaTime();
    NSUInteger read = 0, mod = 0;
    if (isCreateSheet(sheet)) {
        _readingRows = YES;
        NSArray<SGRSheetRow *> *rows = SGRContextMenuCreateRows(sheet.viewIfLoaded);
        _readingRows = NO;
        if (!rows.count) return NO;
        _groups = @[rows];
        read = rows.count;
    } else {
        UITableView *table = tableIn(sheet.viewIfLoaded, 0);
        if (!table || rowCount(table) == 0) return NO;
        _readingRows = YES;
        SGAlbumQueueInstall(sheet);
        [table layoutIfNeeded];
        _table = table;
        NSMutableArray<NSArray<SGRSheetRow *> *> *groups = [NSMutableArray array];
        NSArray<SGRSheetRow *> *header = [self modRows:modRowsIn(table.tableHeaderView)];
        if (header.count) [groups addObject:header];
        for (NSInteger section = 0; section < table.numberOfSections; section++) {
            NSMutableArray<SGRSheetRow *> *rows = [NSMutableArray array];
            for (NSInteger index = 0; index < [table numberOfRowsInSection:section]; index++) {
                SGRSheetRow *row = SGRContextMenuReadRow(table, [NSIndexPath indexPathForRow:index inSection:section]);
                if (row) [rows addObject:row];
            }
            read += rows.count;
            if (rows.count) [groups addObject:rows];
        }
        NSArray<SGRSheetRow *> *footer = [self modRows:modRowsIn(table.tableFooterView)];
        if (footer.count) [groups addObject:footer];
        mod = header.count + footer.count;
        _groups = groups;
        _readingRows = NO;
    }
    _rowsRequested = _rowsExhausted = NO;
    [_poll invalidate];
    _poll = nil;
    CFTimeInterval now = CACurrentMediaTime(), from = self.touchedAt ?: self.takenAt;
    SGLog(@"system menu: %lu of Spotify's rows and %lu of the mod's read in %.0f ms, %.2f s after the %@", (unsigned long)read,
          (unsigned long)mod, (now - started) * 1000, now - from, self.touchedAt ? @"⋯ touch" : @"takeover");
    if (self.items) [self matchQuick];
    if (self.direct || (self.libraryCreate && SGBelowiOS26())) [self storeRows];
    // A page's menu: its anchor's menu becomes the rows themselves. UIKit builds the menu it shows again from the
    // anchor's (the one asked for while the sheet came up is never on screen), so the menu comes up whole instead of
    // from its loading row, growing down as the rows come (device, 2026-10-23).
    if (self.libraryCreate && self.direct && !self.ended && !self.revealed) {
        if (self.displayed) SGRDropdownUpdate(self.anchor, [self menu]);
        else if (!self.anchor.window || ![self.anchor openDropdown]) [self reveal];
    } else if (!self.direct && !self.items && self.anchor && !self.ended) {
        NSArray<UIMenuElement *> *elements = [self rowElements];
        UIMenu *menu = [UIMenu menuWithChildren:elements];
        if (SGBelowiOS26()) SGRDropdownUpdate(self.anchor, menu);
        else self.anchor.menu = menu;
        if (!SGBelowiOS26() && self.displayed) [self.anchor.contextMenuInteraction updateVisibleMenuWithBlock:^UIMenu *(UIMenu *visible) {
            return [visible menuByReplacingChildren:elements];
        }];
    }

    [self completeRowWaiters];
    [self refreshPlayerMenu];
    return YES;
}

- (NSArray<SGRSheetRow *> *)modRows:(NSArray<UIControl *> *)controls {
    NSMutableArray<SGRSheetRow *> *rows = [NSMutableArray array];
    for (UIControl *control in controls) {
        SGRSheetRow *row = [SGRSheetRow new];
        row.control = control;
        row.title = control.accessibilityLabel;
        row.image = SGRContextMenuGlyph(control, row.title);
        row.enabled = YES;
        [rows addObject:row];
    }
    return rows;
}

// Marks Spotify's rows that are quick items, remembers which this kind of sheet has, and says so in the log,
// once a kind.
- (void)matchQuick {
    NSString *kind = self.kind ?: @"";
    NSMutableArray<NSString *> *found = [NSMutableArray array];
    NSMutableArray<NSString *> *every = [NSMutableArray array];
    for (NSArray<SGRSheetRow *> *group in _groups) {
        for (SGRSheetRow *row in group) {
            if (!row.path) continue;
            [every addObject:[NSString stringWithFormat:@"%@ (%@)", row.title, row.identifier ?: @"no id"]];
            NSString *title = [row.title.lowercaseString stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            for (NSArray<NSString *> *item in quickItems()) {
                if (!([row.identifier isEqualToString:item[3]] || [title isEqualToString:item[2]]) || [found containsObject:item[2]]) continue;
                row.quick = item[2];
                [found addObject:item[2]];
            }
        }
    }
    if (!sg_quickSeen) sg_quickSeen = [NSMutableDictionary dictionary];
    sg_quickSeen[kind] = found;
    static NSMutableSet<NSString *> *logged;
    if (!logged) logged = [NSMutableSet set];
    if ([logged containsObject:kind] || logged.count >= 4) return;
    [logged addObject:kind];
    SGLog(@"system menu: the rows of a %@ sheet: %@", kind.length ? kind : @"player", [every componentsJoinedByString:@", "]);
    SGLog(@"system menu: quick items matched by number or title: %@", found.count ? [found componentsJoinedByString:@", "] : @"none");
}

#pragma mark the pick

- (void)waitForRowsNamed:(NSString *)name requestSheet:(BOOL)request then:(dispatch_block_t)pick {
    if (_rowsExhausted) {
        _waiting = NO;
        [self reveal];
        return;
    }
    _waiting = YES;
    _rowAttempts = 0;
    __weak SGRMenuSession *weakSelf = self;
    if (!_whenRead) _whenRead = [NSMutableArray array];
    [_whenRead addObject:pick];
    if (request) [self requestSheet];
    if (self.presented) [self pollRows];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kQuickWait * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        SGRMenuSession *session = weakSelf;
        if (!session || !session->_waiting) return;
        session->_waiting = NO;
        SGLog(@"system menu: the sheet had no rows %.0f s after %@ was picked, Spotify's sheet shown", kQuickWait, name);
        [session reveal];
    });
}

// A quick item picked: its row fired, after the rows come in if they are not in yet, for up to kQuickWait;
// with no such row, or none in time, Spotify's sheet is shown, so the pick is never lost.
- (void)fireQuick:(NSString *)quick {
    if (_groups) {
        [self fireQuickNow:quick];
        return;
    }
    SGLog(@"system menu: %@ picked before the sheet had its rows, waiting up to %.0f s", quick, kQuickWait);
    __weak SGRMenuSession *weakSelf = self;
    [self waitForRowsNamed:quick requestSheet:self.direct then:^{ [weakSelf fireQuickNow:quick]; }];
}

// A stored row picked: the live row of that title is fired once the rows are in.
- (void)fireTitle:(NSString *)title {
    if (_failed) return;
    if (!_groups) {
        SGLog(@"system menu: %@ picked from the stored rows, waiting up to %.0f s for Spotify's", title, kQuickWait);
        __weak SGRMenuSession *weakSelf = self;
        [self waitForRowsNamed:title requestSheet:YES then:^{ [weakSelf fireTitle:title]; }];
        return;
    }
    _waiting = NO;
    for (NSArray<SGRSheetRow *> *group in _groups) {
        for (SGRSheetRow *row in group) {
            if ([row.title isEqualToString:title]) {
                [self fire:row];
                return;
            }
        }
    }
    SGLog(@"system menu: Spotify's rows no longer have %@, its sheet shown", title);
    [self reveal];
}

- (void)fireQuickNow:(NSString *)quick {
    _waiting = NO;
    SGRSheetRow *row = [self rowForQuick:quick];
    if (row) {
        [self fire:row];
        return;
    }
    SGLog(@"system menu: this sheet has no %@ row, Spotify's sheet shown", quick);
    [self reveal];
}

// A row of the sheet's fired, on the sheet still hidden under where the menu was.
- (void)fire:(SGRSheetRow *)row {
    UIViewController *presented = self.presented;
    if (!presented.presentingViewController || self.revealed) return;
    // A stored action can have been enabled for the previous track but disabled in this sheet.
    if (!row.enabled) {
        [self reveal];
        return;
    }
    sg_firing = self;
    [self restorePresenterDimmers];
    _rowPresented = NO;
    if (row.control && isCreateSheet(self.sheet)) {
        NSString *fired = SGRFireControl(row.control);
        SGLog(@"system menu: the Create sheet's %@ fired, by %@", row.title, fired);
    } else if (row.control) {
        [row.control sendActionsForControlEvents:UIControlEventTouchUpInside];
    } else {
        UITableView *table = _table;
        if (table.window) selectRow(table, row.path);
    }
    // A row that pushes a page of its own inside the sheet shows it as it pushes (the push hook below); one that
    // leaves the sheet up some other way shows it after kSettle.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kSettle * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (sg_firing == self) sg_firing = nil;
        UIViewController *still = self.presented;
        if (self->_rowPresented) {
            // Disappearance may already have run this turn, before the presentation link clears.
            if ([self settleRowPresentation].isBeingDismissed)
                dispatch_async(dispatch_get_main_queue(), ^{ [self settleRowPresentation]; });
            return;
        }
        if (self.revealed || !still.presentingViewController || still.isBeingDismissed || !still.viewIfLoaded.window) return;
        UINavigationController *navigation = self.sheet.navigationController;
        SGLog(@"system menu: the row picked (%@) left Spotify's sheet up without pushing a page, so it is shown (it holds %@%@)", row.title,
              navigation ? [[navigation.viewControllers valueForKey:@"class"] componentsJoinedByString:@" > "] : NSStringFromClass(self.sheet.class),
              still.presentedViewController ? [NSString stringWithFormat:@", and presents %@", NSStringFromClass(still.presentedViewController.class)] : @"");
        [self reveal];
    });
}

// The menu is gone. A pick is fired now, on the sheet still hidden under it; anything else leaves the sheet
// nothing to do, so it goes. Done a turn later, once the menu's own presentation is off the sheet.
- (void)menuEnded {
    if (self.ended) return;
    self.ended = YES;
    void (^pick)(void) = self.pick;
    self.pick = nil;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *presented = self.presented;
        if (self.revealed) return;
        // The player's menu with no sheet yet: a pick asks for it and waits for its rows; with no pick, a sheet
        // still on its way goes as it comes.
        if (self.direct && !presented) {
            if (pick) pick();
            else self->_dropOnArrival = YES;
            return;
        }
        if (!presented.presentingViewController) return;
        UIView *trigger = SGBelowiOS26() && (!self.direct || self.libraryCreate) ? self.anchor.superview : nil;
        if (!pick) {
            [presented.presentingViewController dismissViewControllerAnimated:NO completion:^{
                [self restorePresenterDimmers];
                SGRDropdownReturnFocus(trigger);
            }];
            // Never a hidden sheet left behind: should UIKit have turned the dismissal down, it is asked again.
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                UIViewController *still = self.presented;
                if (!still.presentingViewController || still.isBeingDismissed || self.revealed || [self watchSuccessor] ||
                    objc_getAssociatedObject(still, &kSessionKey) != self) return;
                SGLog(@"system menu: Spotify's hidden sheet was still up after the menu closed, dismissed again");
                [still.presentingViewController dismissViewControllerAnimated:NO completion:nil];
            });
            return;
        }
        if (trigger) {
            __weak UIViewController *from = presented.presentingViewController;
            __weak UIView *weakTrigger = trigger;
            objc_setAssociatedObject(from.presentedViewController, &kDismissedFocus, ^{
                if (!self.revealed && from && !from.presentedViewController &&
                    (!self.libraryCreate || !self.presenter.presentedViewController)) SGRDropdownReturnFocus(weakTrigger);
            }, OBJC_ASSOCIATION_COPY_NONATOMIC);
        }
        pick();
    });
}

// Spotify's sheet as it would have been: what the menu falls back to, and what a row that opens a page of
// the sheet's own leads to. Speed and pitch's block comes back into it (SGPlayerMenuReplaced).
// The sheet unseen and out of the way of touches, so one left up for any reason never stands between a finger
// and the player.
- (void)hide {
    if (self.revealed || (self.ended && sg_firing == self)) return;
    UIView *container = self.container;
    container.alpha = 0;
    container.userInteractionEnabled = NO;
    if (!self.libraryCreate || !SGUseLegacyGlass() || !container.window || container.window == sg_host || self.ended) return;
    UIView *root = outerController(self.presented).presentingViewController.viewIfLoaded;
    if (root.window != container.window || [root isDescendantOfView:container]) return;
    for (UIView *branch = root; branch && branch != root.window; branch = branch.superview) {
        if (![branch isKindOfClass:NSClassFromString(@"UIDropShadowView")]) continue;
        for (UIView *dimmer in branch.subviews) {
            if ([dimmer isKindOfClass:NSClassFromString(@"UIDimmingView")] && ![root isDescendantOfView:dimmer])
                [self maskDimmer:dimmer];
        }
    }
    for (UIView *v in container.superview.subviews) {
        NSString *name = NSStringFromClass(v.class).lowercaseString;
        if (v != container && ([name containsString:@"dimming"] || [name containsString:@"dimview"])) [self maskDimmer:v];
    }
}

- (void)maskDimmer:(UIView *)dimmer {
    if (!_dimmers) _dimmers = [NSMapTable weakToStrongObjectsMapTable];
    NSArray *prior = objc_getAssociatedObject(dimmer, &kDimmerMask);
    if (prior && prior == [_dimmers objectForKey:dimmer] && dimmer.layer.mask == prior[0]) return;
    id original = prior && dimmer.layer.mask == prior[0] ? prior[1] : (id)dimmer.layer.mask ?: NSNull.null;
    NSArray *record = @[[CALayer layer], original];
    [_dimmers setObject:record forKey:dimmer];
    objc_setAssociatedObject(dimmer, &kDimmerMask, record, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    dimmer.layer.mask = record[0];
}
- (void)restorePresenterDimmers {
    for (UIView *dimmer in _dimmers) {
        NSArray *record = [_dimmers objectForKey:dimmer];
        if (record != objc_getAssociatedObject(dimmer, &kDimmerMask)) continue;
        if (dimmer.layer.mask == record[0]) dimmer.layer.mask = record[1] == NSNull.null ? nil : record[1];
        objc_setAssociatedObject(dimmer, &kDimmerMask, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [_dimmers removeAllObjects];
}

- (void)reveal {
    if (self.revealed || !self.presented) return;
    self.revealed = YES;
    [self restorePresenterDimmers];
    if (self.libraryCreate && self.direct) {
        SGRDropdownDismissFrom(self.anchor);
        if (self.anchor.session == self) self.anchor.session = nil;
    }
    UIView *container = self.container;
    raiseHost(container);
    container.userInteractionEnabled = YES;
    SGRAnimate(SGRMotionFade, ^{ container.alpha = 1; }, nil);
    [self.sheet.viewIfLoaded setNeedsLayout];
}

@end

// The session on the sheet or a controller it is inside of. With `fresh`, as the sheet appears, a session whose
// menu has opened is an earlier showing's (a controller Spotify kept and shows again): it is let go, so this
// showing is looked at afresh rather than left to a session that is over.
static SGRMenuSession *sessionFor(UIViewController *controller, BOOL fresh) {
    for (UIViewController *vc = controller; vc; vc = vc.parentViewController) {
        SGRMenuSession *session = objc_getAssociatedObject(vc, &kSessionKey);
        if (!session) continue;
        if (!fresh || !session.opened || session.direct || presentedInTree(outerController(vc))) return session;
        SGLog(@"system menu: a ⋯ sheet appears again holding an earlier showing's session (on %@), let go", NSStringFromClass(vc.class));
        objc_setAssociatedObject(vc, &kSessionKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return nil;
}

BOOL SGPlayerMenuReplaced(UIViewController *menu) {
    SGRMenuSession *session = sessionFor(menu, NO);
    return session && !session.revealed;
}

#pragma mark - the ⋯

UIButton *SGRSystemMenuButtonIn(UIView *host, UIView *spotify, SGRMenuItems lead, SGRMenuItems items, SGRMenuKind kind) {
    if (!host) return nil;
    SGRMenuFront *front = objc_getAssociatedObject(host, &kFrontKey);
    if (!front) {
        front = [SGRMenuFront buttonWithType:UIButtonTypeCustom];
        front.showsMenuAsPrimaryAction = !SGBelowiOS26();
        if (SGBelowiOS26()) [front addTarget:front action:@selector(openPlayerDropdown) forControlEvents:UIControlEventTouchDown];
        // UIKit opens a button's menu on touch down only while the button holds one; a finger's touch on a
        // button with none is taken and opens nothing (phone, and harness/system-menu with a finger's touch,
        // 2026-10-06; -performPrimaryAction, which the harness tapped with before, opens the menu either way).
        // This one stands in until the touch down asks for the session's (configurationForMenuAtLocation:).
        if (!SGBelowiOS26()) front.menu = [UIMenu menuWithChildren:@[]];
        front.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
        front.isAccessibilityElement = YES;
        front.accessibilityTraits = UIAccessibilityTraitButton;
        objc_setAssociatedObject(host, &kFrontKey, front, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        SGLog(@"system menu: the player's ⋯ is a button of the mod's in %@", NSStringFromClass(host.class));
    }
    if (front.superview != host) [host addSubview:front];
    else if (host.subviews.lastObject != front) [host bringSubviewToFront:front];
    if (spotify && front.spotify != spotify) {
        front.spotify = [spotify isKindOfClass:UIControl.class] ? (UIControl *)spotify : nil;
        if (!front.spotify) SGLog(@"system menu: Spotify's ⋯ is a %@, not a control: its rows cannot be asked for", NSStringFromClass(spotify.class));
    }
    front.lead = lead;
    front.items = items;
    front.kind = kind;
    // VoiceOver reads it with the ⋯'s own words.
    NSString *label = front.spotify.accessibilityLabel.length ? front.spotify.accessibilityLabel : SGL(@"settings.playlist.hide.more.title", @"More");
    if (![front.accessibilityLabel isEqualToString:label]) front.accessibilityLabel = label;
    return front;
}

static SGRMenuAnchor *anchorIn(UIView *host) {
    SGRMenuAnchor *anchor = objc_getAssociatedObject(host, &kAnchorKey);
    if (!anchor) {
        anchor = [SGRMenuAnchor buttonWithType:UIButtonTypeCustom];
        anchor.showsMenuAsPrimaryAction = YES;
        anchor.userInteractionEnabled = NO;
        // VoiceOver reaches the ⋯ itself, whose tap brings the menu up the same way.
        anchor.isAccessibilityElement = NO;
        anchor.accessibilityElementsHidden = YES;
        anchor.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
        anchor.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        objc_setAssociatedObject(host, &kAnchorKey, anchor, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (anchor.superview != host) [host addSubview:anchor];
    anchor.frame = host.bounds;
    return anchor;
}

// A page's ⋯ was tapped this recently and no sheet taken for it yet: a context menu sheet that is not taken over now is
// worth a line saying why.
static BOOL claimRecent(void) {
    return SGRPinnedMoreRecentButton() != nil;
}

// Why a sheet was not taken over: every time while a ⋯ touch is recent, so the next log of a ⋯ that opened
// Spotify's sheet says why; a few times otherwise, since every other context menu in the app passes here too.
static void whyNot(NSString *via, BOOL recent, NSString *reason) {
    static int logged;
    if (recent || logged++ < 4) SGLog(@"system menu: a sheet %@, not taken over: %@", via, reason);
}

// The controllers from `presented` down, for the log of a presentation that held no sheet.
static NSString *controllersIn(UIViewController *presented) {
    NSMutableArray<NSString *> *names = [NSMutableArray arrayWithObject:NSStringFromClass(presented.class)];
    if ([presented isKindOfClass:UINavigationController.class]) {
        for (UIViewController *vc in ((UINavigationController *)presented).viewControllers) [names addObject:NSStringFromClass(vc.class)];
    }
    for (UIViewController *child in presented.childViewControllers) [names addObject:NSStringFromClass(child.class)];
    return [names componentsJoinedByString:@" > "];
}

#pragma mark - the Library's +

// The Library header's + touched last, and when: a Create sheet that comes within kCreateTouchWindow is its menu's.
// Spotify's + brings that sheet up on its own action, so the touch is watched beside it, never in its way.
static __weak UIView *sg_createSource;
static CFTimeInterval sg_createTouchedAt;

static void noteCreateSource(UIView *source) {
    sg_createSource = source;
    sg_createTouchedAt = CACurrentMediaTime();
}

void SGRWatchLegacyLibraryCreateDropdown(UIView *button) {
    if (!SGBelowiOS26() || ![button isKindOfClass:UIControl.class]) return;
    SGRMenuFront *front = (id)SGRSystemMenuButtonIn(button, button, nil, nil, nil);
    front.libraryCreate = YES;
    front.frame = button.bounds;
    front.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    front.accessibilityLabel = button.accessibilityLabel ?: SGL(@"settings.tabbar.tab.create", @"Create");
}

@interface SGRCreateTouchWatcher : NSObject <UIGestureRecognizerDelegate>
@end

@implementation SGRCreateTouchWatcher
- (void)touched:(UILongPressGestureRecognizer *)touch {
    if (touch.state != UIGestureRecognizerStateBegan) return;
    noteCreateSource(touch.view);
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    return YES;
}
@end

void SGRSystemMenuWatchCreate(UIView *button) {
    static char kWatcherKey;
    if (![button isKindOfClass:UIControl.class] || objc_getAssociatedObject(button, &kWatcherKey)) return;
    SGRCreateTouchWatcher *watcher = [SGRCreateTouchWatcher new];
    UILongPressGestureRecognizer *touch = [[UILongPressGestureRecognizer alloc] initWithTarget:watcher action:@selector(touched:)];
    touch.minimumPressDuration = 0;
    touch.cancelsTouchesInView = NO;
    touch.delaysTouchesEnded = NO;
    touch.delegate = watcher;
    [button addGestureRecognizer:touch];
    objc_setAssociatedObject(button, &kWatcherKey, watcher, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

// The + touched within the window, on screen; its claim ends with this sheet.
static UIView *takeCreateSource(void) {
    UIView *source = sg_createSource;
    sg_createSource = nil;
    return source.window && CACurrentMediaTime() - sg_createTouchedAt < kCreateTouchWindow ? source : nil;
}

// Whether this sheet is a watched ⋯'s or the Library +'s Create sheet, and if so its session, with the sheet's
// presentation now the menu's. `via` says which way in asked, for the log.
static SGRMenuSession *takeOver(UIViewController *presented, NSString *via) {
    BOOL recent = claimRecent();
    UIViewController *sheet = sheetIn(presented);
    if (!sheet) {
        if (recent) SGLog(@"system menu: %@ presented soon after a page's ⋯ touch holds no ⋯ sheet (%@)", NSStringFromClass(presented.class),
                          controllersIn(presented));
        return nil;
    }
    // While a row picked on a menu's sheet fires, what comes up is that row's (Sleep timer's own sheet), never
    // a new ⋯ menu.
    if (sg_firing) {
        whyNot(via, YES, @"it came while a picked row fired, so it is the row's");
        return nil;
    }
    // The Create sheet is the Library +'s alone, a ⋯ sheet a pinned ⋯'s alone.
    BOOL create = isCreateSheet(sheet);
    UIView *button = create ? takeCreateSource() : SGRPinnedMoreRecentButton();
    CFTimeInterval touchedAt = 0;
    if (!button) {
        whyNot(via, recent, create ? @"the Library's + was not touched" : @"no page's ⋯ was touched");
        return nil;
    }
    if (!button.window) {
        whyNot(via, YES, [NSString stringWithFormat:@"the ⋯ touched (%@) is off screen", NSStringFromClass(button.class)]);
        return nil;
    }
    static BOOL canPresent, checked;
    if (!checked) {
        checked = YES;
        canPresent = [UIControl instancesRespondToSelector:NSSelectorFromString(@"performPrimaryAction")]
                  || [UIContextMenuInteraction instancesRespondToSelector:NSSelectorFromString(@"_presentMenuAtLocation:")];
    }
    if (!SGBelowiOS26() && !canPresent) {
        whyNot(via, YES, @"this iOS has no way to open a button's menu from code");
        return nil;
    }
    SGRMenuSession *session = [SGRMenuSession new];
    session.touchedAt = touchedAt;
    session.libraryCreate = create;
    if (create && SGBelowiOS26()) {
        session.spotify = (UIControl *)button;
        session.kind = createKind(button);
    }
    session.takenAt = CACurrentMediaTime();
    session.presented = presented;
    session.anchor = anchorIn(button);
    objc_setAssociatedObject(presented, &kSessionKey, session, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    // The tap's claim is this sheet's: a track row's ⋯ tapped while it still runs gets Spotify's sheet, not this menu.
    if (!create) SGRPinnedMoreTaken();
    SGLog(@"system menu: the %@ taken over %@", create ? @"Library +'s Create sheet" : @"⋯ sheet", via);
    return session;
}

// Should neither appearance call come to a sheet taken over as it laid out, its menu opens once its
// presentation is over all the same: looked at every tenth of a second for up to 3 s.
static void openWhenUp(SGRMenuSession *session, UIViewController *sheet, int tries) {
    __weak UIViewController *weakSheet = sheet;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIViewController *up = weakSheet;
        if (session.opened || !up) return;
        UIViewController *outer = outerController(up);
        if ((!up.viewIfLoaded.window || outer.isBeingPresented) && tries < 30) {
            openWhenUp(session, up, tries + 1);
            return;
        }
        SGLog(@"system menu: the ⋯ sheet taken over as it laid out did not say it appeared, its menu opened anyway");
        [session open];
    });
}

// A row picked on the hidden sheet that pushes a page inside it (Sleep timer's options): the page goes in without
// its slide, so the sheet is shown on that page rather than on the card it covers, and the sheet is shown.
%hook UINavigationController
- (void)pushViewController:(UIViewController *)page animated:(BOOL)animated {
    SGRMenuSession *session = sg_firing;
    UIView *container = session.container;
    if (!session || session.revealed || !container || ![self.viewIfLoaded isDescendantOfView:container]) {
        %orig;
        return;
    }
    sg_firing = nil;
    SGLog(@"system menu: the row picked pushed %@ inside Spotify's sheet, which is shown on it", NSStringFromClass(page.class));
    %orig(page, NO);
    [session reveal];
}
%end

static void passCreateSheet(UIViewController *sheet);

%hook UIViewController
- (void)viewDidDisappear:(BOOL)animated {
    %orig;
    SGRMenuSession *retired = objc_getAssociatedObject(self, &kSessionKey);
    if (retired.libraryCreate && (self.isBeingDismissed || !self.presentingViewController)) {
        [retired restorePresenterDimmers];
        if (retired.direct && !retired.ended && !retired.revealed) {
            retired.ended = YES;
            SGRDropdownDismissFrom(retired.anchor);
            if (retired.anchor.session == retired) retired.anchor.session = nil;
        }
    }
    dispatch_block_t watch = objc_getAssociatedObject(self, &kSuccessorWatchKey);
    if (watch) {
        objc_setAssociatedObject(self, &kSuccessorWatchKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        dispatch_async(dispatch_get_main_queue(), watch);
    }
    dispatch_block_t restore = objc_getAssociatedObject(self, &kDismissedFocus);
    if (!restore) return;
    objc_setAssociatedObject(self, &kDismissedFocus, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    // UIKit releases the presentation after delivering disappearance to the hidden sheet.
    dispatch_async(dispatch_get_main_queue(), restore);
}
- (void)presentViewController:(UIViewController *)presented animated:(BOOL)animated completion:(void (^)(void))completion {
    if (sg_redirecting) {
        %orig;
        return;
    }
    UIWindow *in = self.viewIfLoaded.window;
    // The sheet the player's menu asked Spotify for: into the mod's window, unseen.
    SGRMenuSession *requesting = sg_requesting;
    UIViewController *candidate = requesting ? sheetIn(presented) : nil;
    BOOL wrapper = requesting && [presented isKindOfClass:NSClassFromString(@"NavigationUI_SheetImpl.ContainerViewController")];
    BOOL pending = requesting && in != sg_host && CACurrentMediaTime() - sg_requestedAt <= kRequestWindow;
    BOOL create = pending && requesting.libraryCreate && in && in == requesting.spotify.window;
    if (pending && (requesting.libraryCreate ? (create && (isCreateSheet(candidate) ||
            (!candidate && wrapper && sg_dispatchingCreate == requesting))) : (candidate || wrapper))) {
        sg_requesting = nil;
        if (requesting.libraryCreate) takeCreateSource();
        [requesting adoptSheet:presented from:self completion:completion];
        return;
    }
    // A wrapper can install its first child in Spotify's presentation completion.
    // Keep the cached menu until that child identifies the presentation.
    if (create && !candidate && requesting.displayed && !requesting.ended && !presented.childViewControllers.count &&
        ![presented isKindOfClass:UIAlertController.class]) {
        %orig(presented, animated, ^{
            if (completion) completion();
            if (sg_requesting != requesting) return;
            UIViewController *child = sheetIn(presented);
            if (isCreateSheet(child)) passCreateSheet(child);
            else if (requesting.anchor.session == requesting) SGRDropdownDismissFrom(requesting.anchor);
        });
        return;
    }
    SGRMenuSession *firing = sg_firing;
    if (firing) {
        SGLog(@"system menu: while a picked row fires, %@ presents %@", NSStringFromClass(self.class), NSStringFromClass(presented.class));
        [firing rowPresented];
    }
    // Spotify presenting from its sheet in the mod's window, or from under it, while that sheet is hidden: it goes
    // up from Spotify's own presenter instead, in Spotify's window, where it can be seen.
    SGRMenuSession *hosted = sg_hosted;
    if (in && in == sg_host && hosted && !hosted.revealed && presented != hosted.presented) {
        UIViewController *from = hosted.presenter;
        while (from.presentedViewController && !from.presentedViewController.isBeingDismissed) from = from.presentedViewController;
        if (from) {
            SGLog(@"system menu: %@ presented from Spotify's hidden sheet goes up from %@ instead", NSStringFromClass(presented.class), NSStringFromClass(from.class));
            sg_redirecting = YES;
            [from presentViewController:presented animated:animated completion:completion];
            sg_redirecting = NO;
            return;
        }
    }
    SGRMenuSession *session = takeOver(presented, @"as it is presented");
    if (!session) {
        if (SGBelowiOS26()) {
            UIControl *source = SGRDropdownSource(in);
            SGRMenuSession *active = [source isKindOfClass:SGRMenuAnchor.class] ? ((SGRMenuAnchor *)source).session : nil;
            UIViewController *hidden = outerController(active.presented);
            UIViewController *presenter = hidden.presentingViewController;
            if ((!active.direct || (active.libraryCreate && hidden.viewIfLoaded.window == in)) && !active.revealed && presenter && presenter.presentedViewController == hidden) {
                active.ended = YES;
                [active restorePresenterDimmers];
                SGRDropdownInterrupt(in);
                [presenter dismissViewControllerAnimated:NO completion:^{
                    [presenter presentViewController:presented animated:animated completion:completion];
                }];
                return;
            }
            SGRDropdownInterrupt(in);
        }
        %orig;
        if (firing && (!firing.direct || firing.libraryCreate) && !firing.revealed) [firing watchSuccessor];
        return;
    }
    %orig(presented, NO, ^{
        if (completion) completion();
        if (session.libraryCreate && !session.revealed) [session hide];
        [session open];
    });
    if (session.libraryCreate) [session hide];
}
%end

%hook _TtC24ContextMenu_InternalImpl25ContextMenuViewController
// A sheet Spotify puts up some other way than presentViewController: (the player's ⋯ on a phone), or inside a
// controller of its own that held no sheet yet when it was presented, is taken over as it first lays out or
// appears, from the same claim, and its menu opened once it has appeared.
//
// Its first layout can come before its presentation's container exists, so it is hidden at each layout and in
// viewWillAppear:, the first moment the container does exist, before it has drawn a frame; its dimming too, so
// the screen does not darken under the menu.
- (void)viewDidLayoutSubviews {
    %orig;
    UIViewController *sheet = (UIViewController *)self;
    SGRMenuSession *session = sessionFor(sheet, NO);
    // Only a sheet on its way up, not one that was up before the ⋯ was tapped laying out again.
    UIViewController *outer = outerController(sheet);
    if (!session && claimRecent() && (!sheet.viewIfLoaded.window || outer.isBeingPresented)) {
        session = takeOver(outer, @"as it lays out");
        if (session) openWhenUp(session, sheet, 0);
    }
    // Until its menu opens: a session that has opened hides its sheet itself, or is an earlier showing's. The
    // player's sheet stays hidden at every layout until it is shown.
    if (session && (!session.opened || session.direct) && !session.revealed) [session hide];
    [session rowsChanged];
}

- (void)viewWillAppear:(BOOL)animated {
    %orig;
    SGRMenuSession *session = sessionFor((UIViewController *)self, YES);
    if (!session) session = takeOver(outerController((UIViewController *)self), @"as it appears");
    if (session && !session.revealed) [session hide];
    if (session && !session.direct) dispatch_async(dispatch_get_main_queue(), ^{ [session tryEarly]; });
}

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    SGRMenuSession *session = sessionFor((UIViewController *)self, NO);
    if (session && !session.opened) [session open];
}
%end

// The Library +'s Create sheet, its own viewWillAppear: and viewDidLayoutSubviews on 9.1.90 to 9.2.2. Spotify may put
// it up inside a controller of its own, presented before the sheet is in it, so it is taken over as it lays out or
// appears while that presentation is under way or once it is on screen, and hidden at each pass until its menu opens,
// as the ⋯ sheet is; its menu opens once its presentation is over (openWhenUp), the rows read as it lays out. Only a
// sheet a touch on the + just asked for is taken (takeOver).
static void passCreateSheet(UIViewController *sheet) {
    SGRMenuSession *session = sessionFor(sheet, NO);
    UIViewController *outer = outerController(sheet);
    if (!session && sg_requesting.libraryCreate && outer.presentingViewController &&
        outer.presentingViewController.viewIfLoaded.window == sg_requesting.spotify.window &&
        CACurrentMediaTime() - sg_requestedAt <= kRequestWindow) {
        session = sg_requesting;
        sg_requesting = nil;
        takeCreateSource();
        session.presented = outer;
        session.presenter = outer.presentingViewController;
        objc_setAssociatedObject(outer, &kSessionKey, session, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [session hide];
        dispatch_async(dispatch_get_main_queue(), ^{ [session sheetArrived]; });
    }
    if (!session && (outer.isBeingPresented || sheet.viewIfLoaded.window)) {
        session = takeOver(outer, @"as it appears");
        if (session) openWhenUp(session, sheet, 0);
    }
    if (session && !session.ended && !session.revealed) [session hide];
    [session rowsChanged];
}

%hook _TtC30PlaylistCreation_SheetPageImpl35BICreatePlaylistSheetViewController
- (void)viewDidLayoutSubviews {
    %orig;
    passCreateSheet((UIViewController *)self);
}

- (void)viewWillAppear:(BOOL)animated {
    %orig;
    passCreateSheet((UIViewController *)self);
}
%end

@interface SGRLegacyNavigationSheetContainer : UIViewController @end
%group SGRLegacyHiddenSheetLifecycle
%hook SGRLegacyNavigationSheetContainer
- (void)viewDidDisappear:(BOOL)animated {
    %orig;
    UIViewController *sheet = (UIViewController *)self;
    SGRMenuSession *session = sessionFor(sheet, NO);
    if (session.presented == sheet) [session restorePresenterDimmers];
}
%end
%end

%ctor {
    if (!SGRedesignedUI()) return;
    %init;
    Class sheet = NSClassFromString(@"NavigationUI_SheetImpl.ContainerViewController");
    if (SGBelowiOS26() && sheet) {
        %init(SGRLegacyHiddenSheetLifecycle, SGRLegacyNavigationSheetContainer = sheet);
    }
    SGRequireClasses(@[kSheetClass, kCreateSheetClass]);
}
