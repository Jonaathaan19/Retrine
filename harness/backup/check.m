#import <UIKit/UIKit.h>
#import <sys/stat.h>
static NSString *exportDirectory;
static NSUInteger restartCount;
static void recordRestart(void) { restartCount++; }
#define NSTemporaryDirectory() exportDirectory
#define SGRestartSpotify recordRestart
#import "App/About/Backup.m"
#import "App/About/AboutSettings.m"
#undef SGRestartSpotify
#undef NSTemporaryDirectory
#import "../harness-fail.h"
#import "Redesigned/Navbar/Navbar.h"
#import "flag-conversions.inc"
#import "mod-state.inc"
static id oldOverride;
void SGAutoMixApply(BOOL on) {}
void SGLosslessLowerQuality(BOOL lower) {}
id SGForcedFlagValue(NSString *key) { return oldOverride; }
const SGFlagDef SGFlagTable[] = {{"bad", SGFlagBool, 0, 0, 1}};
const NSUInteger SGFlagCount = 1;

@interface ExportPresenter : UIViewController
@property UIViewController *last;
@end
@implementation ExportPresenter
- (void)presentViewController:(UIViewController *)controller animated:(BOOL)animated completion:(void (^)(void))completion {
    self.last = controller;
}
@end
static ExportPresenter *owner;
UIViewController *SGTopController(void) { return owner; }

// Model UIKit forwarding presentation from a pushed page to its navigation controller.
@interface ImportNavigation : UINavigationController
@property (nonatomic, strong) UIViewController *modal;
@end
@implementation ImportNavigation
- (UIViewController *)presentedViewController { return self.modal; }
@end

@interface ImportPresenter : UIViewController <UIAdaptivePresentationControllerDelegate>
@property (nonatomic) BOOL suppliesPresentationDelegate;
@property (nonatomic) NSUInteger alertPresentations;
@property (nonatomic, copy) void (^attach)(void);
@end
@implementation ImportPresenter
- (UIViewController *)presentedViewController { return nil; }
- (void)presentViewController:(UIViewController *)controller animated:(BOOL)animated completion:(void (^)(void))completion {
    if (self.suppliesPresentationDelegate && [controller isKindOfClass:UIDocumentPickerViewController.class]) {
        controller.presentationController.delegate = self;
    }
    if ([controller isKindOfClass:UIAlertController.class]) self.alertPresentations++;
    HARNESS_CHECK(!self.attach);
    ImportNavigation *nav = (ImportNavigation *)self.navigationController;
    self.attach = ^{
        nav.modal = controller;
        if (completion) completion();
    };
}
- (void)attachModal {
    HARNESS_CHECK(self.attach != nil);
    self.attach();
    self.attach = nil;
}
@end

@interface AbandoningPresenter : ImportPresenter
@property (nonatomic, weak) UIView *settingsView;
@end
@implementation AbandoningPresenter
- (UIView *)viewIfLoaded { return self.settingsView; }
@end

@interface DismissingPicker : UIDocumentPickerViewController
@property (nonatomic) BOOL remotelyDismissing;
@property (nonatomic) NSUInteger dismissalCalls;
@property (nonatomic) NSUInteger statusReads;
@end
@implementation DismissingPicker
- (BOOL)isBeingDismissed {
    self.statusReads++;
    return self.remotelyDismissing;
}
- (id<UIViewControllerTransitionCoordinator>)transitionCoordinator { return nil; }
- (void)dismissViewControllerAnimated:(BOOL)animated completion:(void (^)(void))completion {
    self.dismissalCalls++;
}
@end

static void waitForPickerStatusRead(DismissingPicker *picker) {
    NSUInteger reads = picker.statusReads;
    NSTimeInterval deadline = NSProcessInfo.processInfo.systemUptime + 2;
    while (picker.statusReads == reads && NSProcessInfo.processInfo.systemUptime < deadline) {
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, false);
    }
    HARNESS_CHECK(picker.statusReads > reads);
}

static UIDocumentPickerViewController *startImport(ImportPresenter *presenter, ImportNavigation *nav) {
    SGImportSettings(presenter);
    [presenter attachModal];
    HARNESS_CHECK([nav.modal isKindOfClass:UIDocumentPickerViewController.class]);
    UIDocumentPickerViewController *picker = (UIDocumentPickerViewController *)nav.modal;
    HARNESS_CHECK(picker.overrideUserInterfaceStyle == UIUserInterfaceStyleDark);
    HARNESS_CHECK(((SGSettingsPicker *)picker.delegate).pending);
    return picker;
}

static void waitForAlertRequest(ImportPresenter *presenter) {
    NSTimeInterval deadline = NSProcessInfo.processInfo.systemUptime + 4;
    while (!presenter.attach && NSProcessInfo.processInfo.systemUptime < deadline) {
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, false);
    }
    HARNESS_CHECK(presenter.attach != nil);
}

static UIAlertController *waitForImportAlert(ImportNavigation *nav, NSString *title) {
    ImportPresenter *presenter = (ImportPresenter *)nav.topViewController;
    waitForAlertRequest(presenter);
    SGImportSettings(presenter);
    [presenter attachModal];
    HARNESS_CHECK([nav.modal isKindOfClass:UIAlertController.class]);
    UIAlertController *alert = (UIAlertController *)nav.modal;
    HARNESS_CHECK(alert.overrideUserInterfaceStyle == UIUserInterfaceStyleDark);
    HARNESS_CHECK([alert.title isEqualToString:title]);
    return alert;
}

static void chooseAlertAction(UIAlertAction *action) {
    HARNESS_CHECK(action != nil);
    void (^handler)(UIAlertAction *) = [action valueForKey:@"handler"];
    HARNESS_CHECK(handler != nil);
    handler(action);
}

static void checkImport(void) {
    ImportPresenter *presenter = [ImportPresenter new];
    ImportNavigation *nav = [[ImportNavigation alloc] initWithRootViewController:presenter];
    __attribute__((objc_precise_lifetime)) UIWindow *window = [UIWindow new];
    [window addSubview:nav.view];
    [nav.view addSubview:presenter.view];
    HARNESS_CHECK(presenter.view.window == window && presenter.parentViewController == nav);

    NSString *directory = exportDirectory;
    NSURL *valid = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"import.json"]];
    NSURL *invalid = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"invalid.json"]];
    HARNESS_CHECK([@"{\"settings\":{\"spotifyglass.sponsorblock.enabled\":true}}" writeToURL:valid
        atomically:YES encoding:NSUTF8StringEncoding error:nil]);
    HARNESS_CHECK([@"{invalid" writeToURL:invalid atomically:YES encoding:NSUTF8StringEncoding error:nil]);
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSString *domain = NSBundle.mainBundle.bundleIdentifier;
    NSDictionary *saved = [defaults persistentDomainForName:domain];
    [defaults setPersistentDomain:@{SGKeySponsorBlock: @NO} forName:domain];

    presenter.suppliesPresentationDelegate = YES;
    SGImportSettings(presenter);
    UIDocumentPickerViewController *picker = startImport(presenter, nav);
    HARNESS_CHECK(picker.presentationController.delegate == presenter);
    presenter.suppliesPresentationDelegate = NO;
    SGSettingsPicker *delegate = (SGSettingsPicker *)picker.delegate;
    HARNESS_CHECK(!presenter.presentedViewController && nav.presentedViewController == picker);
    [delegate documentPicker:picker didPickDocumentsAtURLs:@[valid]];
    nav.modal = nil;
    UIAlertController *alert = waitForImportAlert(nav, SGL(@"settings.mod.backup.import_confirm.alert.title", @"Import settings?"));
    HARNESS_CHECK(![defaults boolForKey:SGKeySponsorBlock] && restartCount == 0 && presenter.alertPresentations == 1);
    chooseAlertAction(alert.actions.firstObject);
    HARNESS_CHECK([defaults boolForKey:SGKeySponsorBlock] && restartCount == 1 && !delegate.pending);
    nav.modal = nil;
    NSDictionary *beforeCancel = @{SGKeySponsorBlock: @NO};
    [defaults setPersistentDomain:beforeCancel forName:domain];

    SGImportSettings(presenter);
    picker = startImport(presenter, nav);
    DismissingPicker *dismissing = [[DismissingPicker alloc] initForOpeningContentTypes:@[UTTypeJSON] asCopy:YES];
    dismissing.remotelyDismissing = YES;
    nav.modal = dismissing;
    delegate.picker = dismissing;
    NSUInteger previousAlerts = presenter.alertPresentations;
    [presenter.view removeFromSuperview];
    HARNESS_CHECK(!presenter.view.window);
    [delegate documentPicker:dismissing didPickDocumentsAtURLs:@[valid]];
    SGImportSettings(presenter);
    waitForPickerStatusRead(dismissing);
    HARNESS_CHECK(delegate.reading && nav.modal == dismissing && dismissing.dismissalCalls == 0);
    dismissing.remotelyDismissing = NO;
    waitForPickerStatusRead(dismissing);
    HARNESS_CHECK(nav.modal == dismissing && dismissing.dismissalCalls == 0);
    nav.modal = nil;
    waitForPickerStatusRead(dismissing);
    HARNESS_CHECK(delegate.reading && !nav.modal && !presenter.view.window &&
                  presenter.alertPresentations == previousAlerts);
    [nav.view addSubview:presenter.view];
    alert = waitForImportAlert(nav, SGL(@"settings.mod.backup.import_confirm.alert.title", @"Import settings?"));
    HARNESS_CHECK(presenter.alertPresentations == previousAlerts + 1 && dismissing.dismissalCalls == 0);
    chooseAlertAction(alert.actions.lastObject);
    HARNESS_CHECK(!delegate.pending);
    HARNESS_CHECK([[defaults persistentDomainForName:domain] isEqual:beforeCancel] && restartCount == 1);
    if (saved) [defaults setPersistentDomain:saved forName:domain];
    else [defaults removePersistentDomainForName:domain];
    nav.modal = nil;

    picker = startImport(presenter, nav);
    [delegate documentPicker:picker didPickDocumentsAtURLs:@[invalid]];
    nav.modal = nil;
    alert = waitForImportAlert(nav, SGL(@"settings.mod.backup.invalid_file.alert.title", @"Not a settings file"));
    chooseAlertAction(alert.actions.lastObject);
    HARNESS_CHECK(!delegate.pending && restartCount == 1);
    nav.modal = nil;

    @autoreleasepool {
        startImport(presenter, nav);
        nav.modal = nil;
    }
    HARNESS_CHECK(!delegate.picker && delegate.pending);
    picker = startImport(presenter, nav);
    UIDocumentPickerViewController *detachedPicker = picker;
    nav.modal = nil;
    HARNESS_CHECK(delegate.picker == detachedPicker && delegate.pending);
    picker = startImport(presenter, nav);
    previousAlerts = presenter.alertPresentations;
    [delegate documentPicker:detachedPicker didPickDocumentsAtURLs:@[invalid]];
    [delegate documentPickerWasCancelled:detachedPicker];
    [delegate presentationControllerDidDismiss:detachedPicker.presentationController];
    [delegate documentPicker:picker didPickDocumentsAtURLs:@[valid]];
    nav.modal = nil;
    alert = waitForImportAlert(nav, SGL(@"settings.mod.backup.import_confirm.alert.title", @"Import settings?"));
    HARNESS_CHECK(presenter.alertPresentations == previousAlerts + 1);
    nav.modal = nil;
    @autoreleasepool {
        picker = startImport(presenter, nav);
        [delegate documentPicker:picker didPickDocumentsAtURLs:@[valid]];
        nav.modal = nil;
        waitForAlertRequest(presenter);
        presenter.attach = nil;
    }
    picker = startImport(presenter, nav);
    [delegate documentPickerWasCancelled:picker];
    HARNESS_CHECK(!delegate.pending);
    nav.modal = nil;
    __attribute__((objc_precise_lifetime)) void (^abandonedPresentation)(void);
    @autoreleasepool {
        AbandoningPresenter *original = [AbandoningPresenter new];
        original.settingsView = presenter.view;
        SGImportSettings(original);
        abandonedPresentation = original.attach;
        HARNESS_CHECK(abandonedPresentation != nil);
    }
    picker = startImport(presenter, nav);
    [delegate presentationControllerDidDismiss:picker.presentationController];
    HARNESS_CHECK(!delegate.pending);
    puts("backup import: ok");
}

static void checkPresetBackups(NSUserDefaults *store, NSString *suite) {
    NSString *key = @"spotifyglass.audioPresets", *gain = @"spotifyglass.dsp.bass.gain";
    NSString *file = @"spotifyglass.dsp.convolver.file";
    NSDictionary *old = @{@"Car": @{gain: @3}, @"Night": @{gain: @4}};
    NSDictionary *local = @{key: old, SGKeySponsorBlock: @YES};
    [store setPersistentDomain:local forName:suite];
    NSString *longName = [@"" stringByPaddingToLength:512 withString:@"é" startingAtIndex:0];
    NSString *oversized = [longName stringByAppendingString:@"2"];
    NSDictionary *input = @{@"Car": @{file: @"Hall.wav", gain: @"loud", @"spotifyglass.dsp": @YES},
                            @" Desk ": @{gain: @8, file: @"../outside.wav", @"spotifyglass.unknown": @2},
                            @"Desk": @{gain: @7}, @"Empty": @{}, @"Night": NSNull.null, longName: @{gain: @1},
                            oversized: @{gain: @2}, @"": @{gain: @1}, @" ": @{gain: @6}};
    NSDictionary *clean = @{@"Car": @{file: @"Hall.wav"}, @" Desk ": @{gain: @8}, @"Desk": @{gain: @7},
                            longName: @{gain: @1}, @" ": @{gain: @6}};
    HARNESS_CHECK([exportSettings(@{key: input})[key] isEqual:clean]);
    importSettings(@{key: input}, store, local);
    NSMutableDictionary *expected = [clean mutableCopy];
    expected[@"Night"] = @{gain: @4};
    NSDictionary *merged = @{key: expected};
    HARNESS_CHECK([[store persistentDomainForName:suite] isEqual:merged]);
    NSMutableDictionary *tooMany = [NSMutableDictionary dictionary];
    for (NSUInteger i = 0; i < 1025; i++) tooMany[@(i).stringValue] = @{gain: @5};
    HARNESS_CHECK([exportSettings(@{key: tooMany})[key] isEqual:tooMany]);
    for (NSDictionary *invalid in @[@{}, @{key: @[]}, @{key: tooMany}]) {
        importSettings(invalid, store, merged);
        HARNESS_CHECK([[store persistentDomainForName:suite] isEqual:merged]);
    }
    NSDictionary *foreign = @{@"foreign": @{@"preset": @"Bass boost", @"path": @"foreign/hp", @"nodes": @"GraphicEQ: 100 -3"}};
    NSDictionary *catalog = @{@"Bass boost": @{gain: @4}};
    NSDictionary *exported = exportSettings(@{key: catalog, SGKeyDSPOutputs: foreign});
    HARNESS_CHECK(([exported isEqual:@{key: catalog}]));
    NSDictionary *bindings = @{@"local1": @{@"preset": @{@"factory": @"bass_boost"}, @"path": @"local/hp", @"nodes": @"GraphicEQ: 70 4"},
                               @"local2": @{@"preset": @"Bass boost", @"path": @"", @"nodes": @""}};
    NSDictionary *destination = @{SGKeyDSPOutputs: bindings, key: @{@"Bass boost": @{gain: @1}, @"Other": @{gain: @3}}};
    for (NSDictionary *backup in @[exported, @{key: catalog, SGKeyDSPOutputs: foreign}]) {
        [store setPersistentDomain:destination forName:suite];
        importSettings(backup, store, destination);
        HARNESS_CHECK(([[store persistentDomainForName:suite] isEqual:
                        @{SGKeyDSPOutputs: bindings, key: @{@"Bass boost": @{gain: @4}, @"Other": @{gain: @3}}}]));
    }
    puts("G4: replacement import merges colliding user name and preserves only device-local routes");
    [store removePersistentDomainForName:suite];
}

// Releases hidden from an artist's page travel with the settings as they are; a file with any other shape for them
// leaves the install's list alone while the rest of the file is still applied, and a file without them shows them all.
static void checkHiddenReleaseBackups(NSUserDefaults *store, NSString *suite) {
    NSString *key = @"spotifyglass.redesign.artist.hiddenReleases";
    NSString *artist = @"spotify:artist:1dfeR4HaWDbWqFHLkxsg1d", *album = @"spotify:album:6i6folBtxKV28WX3msQ4FE";
    NSDictionary *hidden = @{artist: @{album: @[@"Live Killers", @"Queen"]}};
    NSDictionary *local = @{key: hidden, SGKeySponsorBlock: @YES};
    NSDictionary *exported = exportSettings(local);
    HARNESS_CHECK([exported isEqual:local]);
    NSData *document = [NSJSONSerialization dataWithJSONObject:@{@"settings": exported} options:0 error:nil];
    [store removePersistentDomainForName:suite];
    importSettings([NSJSONSerialization JSONObjectWithData:document options:0 error:nil][@"settings"], store, @{});
    HARNESS_CHECK([[store persistentDomainForName:suite] isEqual:local]);
    NSArray *invalid = @[@[], @{@"spotify:artist:short": @{album: @[@"Live Killers", @"Queen"]}}, @{artist: @{}},
                         @{artist: @{album: @[@"Live Killers"]}}, @{artist: @{@"spotify:track:6i6folBtxKV28WX3msQ4FE": @[@"Live Killers", @"Queen"]}},
                         @{artist: @{album: @[@1, @"Queen"]}}, @{artist: @[album]}];
    for (id value in invalid) {
        [store setPersistentDomain:local forName:suite];
        importSettings(@{key: value, SGKeySponsorBlock: @NO}, store, local);
        HARNESS_CHECK([[store persistentDomainForName:suite] isEqual:(@{key: hidden, SGKeySponsorBlock: @NO})]);
        HARNESS_CHECK(!exportSettings(@{key: value})[key]);
    }
    [store setPersistentDomain:local forName:suite];
    importSettings(@{SGKeySponsorBlock: @YES}, store, local);
    HARNESS_CHECK([[store persistentDomainForName:suite] isEqual:@{SGKeySponsorBlock: @YES}]);
    [store removePersistentDomainForName:suite];
    puts("backup: hidden releases round-trip; a malformed list is skipped alone");
}

void SGRRefreshTabBar(void) {}

static void checkMovingCustomTab(NSDictionary *entry, NSString *main, NSString *apart, NSString *legacy) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSString *domain = NSBundle.mainBundle.bundleIdentifier;
    NSDictionary *saved = [defaults persistentDomainForName:domain];
    [defaults setObject:@[entry] forKey:main];
    [defaults removeObjectForKey:apart];
    [defaults setObject:@[] forKey:legacy];
    __block BOOL lostEntry = NO;
    BOOL savedBothMoves = YES;
    id observer = [NSNotificationCenter.defaultCenter addObserverForName:NSUserDefaultsDidChangeNotification
        object:defaults queue:nil usingBlock:^(NSNotification *note) {
            NSDictionary *state = [defaults persistentDomainForName:domain];
            if (![state[main] containsObject:entry] && ![state[apart] containsObject:entry]) lostEntry = YES;
        }];
    for (NSNumber *place in @[@1, @0]) {
        SGRNavbarGroups *groups = @[[NSMutableArray array], [NSMutableArray array]];
        [groups[place.unsignedIntegerValue] addObject:entry];
        SGRSaveNavbarGroups(groups);
        NSDictionary *state = [defaults persistentDomainForName:domain];
        savedBothMoves &= [state[main] isEqual:groups[0]] && [state[apart] isEqual:groups[1]] && !state[legacy];
    }
    [NSNotificationCenter.defaultCenter removeObserver:observer];
    if (saved) [defaults setPersistentDomain:saved forName:domain];
    else [defaults removePersistentDomainForName:domain];
    HARNESS_CHECK(!lostEntry && savedBothMoves);
}

static void runChecks(void) {
    @autoreleasepool {
        NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
        NSString *domain = NSBundle.mainBundle.bundleIdentifier;
        NSDictionary *initialDomain = [defaults persistentDomainForName:domain];
        NSString *correctionsKey = @"spotifyglass.redesign.lyrics.lineCorrections";
        NSDictionary *corrections = @{@"spotify:track:private123": @{@"1000|source|0": @"private edited words"}};
        [defaults setObject:@{@"currentUID":@"private"} forKey:SGKeyDJQueueSession];
        [defaults setObject:corrections forKey:correctionsKey];
        [defaults setBool:YES forKey:SGKeyDJQueuePickButton];
        NSMutableString *dump = [NSMutableString string];
        appendModState(dump);
        HARNESS_CHECK([dump containsString:SGKeyDJQueuePickButton] && ![dump containsString:SGKeyDJQueueSession]);
        HARNESS_CHECK(![dump containsString:correctionsKey] && ![dump containsString:@"private123"] && ![dump containsString:@"private edited words"]);
        HARNESS_CHECK(([exportSettings(@{correctionsKey: corrections, SGKeySponsorBlock: @YES}) isEqual:@{SGKeySponsorBlock: @YES}]));
        resetAll();
        HARNESS_CHECK(![defaults objectForKey:SGKeyDJQueueSession] && ![defaults objectForKey:correctionsKey]);
        if (initialDomain) [defaults setPersistentDomain:initialDomain forName:domain];
        else [defaults removePersistentDomainForName:domain];
        restartCount = 0;
        NSArray *messages = @[@{@"composedMessage": @"[spotifyglass]"},
                              @{@"composedMessage": @"[spotifyglass] settings opened"},
                              @{@"composedMessage": @"[spotifyglass] screen dump 1"}];
        NSArray *exportable = [messages filteredArrayUsingPredicate:diagnosticLogPredicate()];
        HARNESS_CHECK([exportable isEqual:@[messages[1]]]);
        for (oldOverride in @[@[], @{}]) {
            @try {
                HARNESS_CHECK(boolFor(@"bad", YES) && intFor(@"bad", 0, 10, 7) == 7);
            } @catch (NSException *exception) {
                HARNESS_FAIL(@"an invalid stored flag raised an exception");
            }
        }
        NSString *suite = [@"retrine.backup.check." stringByAppendingString:NSUUID.UUID.UUIDString];
        NSUserDefaults *store = [[NSUserDefaults alloc] initWithSuiteName:suite];
        NSDictionary *optedIn = @{SGKeyRedesign:@YES, SGKeyRedesignUntested:@YES, SGKeyRedesignStarting:@"active", SGKeyLegacyGlass:@YES};
        NSDictionary *portableGlass = exportSettings(optedIn);
        HARNESS_CHECK(([portableGlass isEqual:@{SGKeyRedesign:@YES, SGKeyLegacyGlass:@YES}]));
        for (NSDictionary *settings in @[@{}, @{SGKeyRedesign:@NO}, @{SGKeyRedesign:@[]}]) {
            [store setPersistentDomain:optedIn forName:suite];
            importSettings(settings, store, optedIn);
            BOOL invalid = [settings[SGKeyRedesign] isKindOfClass:NSArray.class];
            HARNESS_CHECK([store boolForKey:SGKeyRedesign] == invalid && [store boolForKey:SGKeyRedesignUntested] == invalid);
            HARNESS_CHECK([[store objectForKey:SGKeyRedesignStarting] isEqual:@"active"]);
        }
        [store removePersistentDomainForName:suite];
        importSettings(portableGlass, store, @{});
        HARNESS_CHECK([store boolForKey:SGKeyRedesign] && [store boolForKey:SGKeyLegacyGlass] && ![store objectForKey:SGKeyRedesignUntested]);
        NSString *main = @"spotifyglass.redesign.navbar.layout", *apart = @"spotifyglass.redesign.navbar.apart";
        NSString *legacy = @"spotifyglass.redesign.navbar.split", *stock = @"spotifyglass.redesign.navbar.stock";
        NSDictionary *home = @{@"id":@"Home", @"hidden":@YES};
        NSDictionary *search = @{@"id":@"검색하기", @"title":@"Find music", @"icon":@"house", @"iconSet":@"symbols"};
        NSDictionary *own = @{@"id":@"7D66B003-742F-4DC3-A988-84EE985E946A", @"title":@"Queue",
                              @"uri":@"spotify:queue", @"icon":@"queue"};
        NSDictionary *old = @{main:@[home, search, own], legacy:@[@"Home", @"검색하기", @"Create"]};
        checkMovingCustomTab(own, main, apart, legacy);
        [store setPersistentDomain:old forName:suite];
        HARNESS_CHECK(([SGRReadNavbarGroups(store, @[]) isEqual:@[@[home, own], @[search, @{@"id":@"Create", @"title":@"Create"}]]]));
        HARNESS_CHECK([[store persistentDomainForName:suite] isEqual:old]);
        [store setObject:@[] forKey:apart];
        HARNESS_CHECK(([SGRReadNavbarGroups(store, @[]) isEqual:@[old[main], @[]]]));
        [store setObject:@[search, search] forKey:apart];
        HARNESS_CHECK(([SGRReadNavbarGroups(store, @[@"Library"]) isEqual:@[@[home, own, @{@"id":@"Library", @"title":@"Library"}], @[search]]]));
        checkPresetBackups(store, suite);
        checkHiddenReleaseBackups(store, suite);
        NSDictionary *switches = @{@"spotifyglass.speed.remember":@NO, @"spotifyglass.redesign.player.litDevice":@NO,
                                   SGKeyDJQueue:@YES, SGKeyDJQueuePickButton:@NO, SGKeyDJQueueSetMode:@1};
        NSDictionary *sliders = @{@"spotifyglass.speed.savedRate":@1.75, @"spotifyglass.speed.savedPitch":@3,
                                  SGKeyDJQueueSession:@{@"currentUID":@"local-only"}};
        NSMutableDictionary *player = [switches mutableCopy];
        [player addEntriesFromDictionary:sliders];
        HARNESS_CHECK([exportSettings(player) isEqual:switches]);
        [store setPersistentDomain:sliders forName:suite];
        NSMutableDictionary *incoming = [switches mutableCopy];
        incoming[SGKeyDJQueueSession] = @{@"currentUID":@"foreign"};
        importSettings(incoming, store, sliders);
        HARNESS_CHECK([[store persistentDomainForName:suite] isEqual:player]);
        NSString *wg = @"spotifyglass.wireguard", *server = SGKeySponsorBlockServer;
        NSString *ordinary = SGKeySponsorBlock;
        NSDictionary *local = @{wg: @{@"host": @"local.example"}, server: @"https://local.example", ordinary: @NO};
        [store setPersistentDomain:local forName:suite];
        NSDictionary *exported = exportSettings(local);
        importSettings(@{wg: @{@"host": @"import.example"}, server: @"https://import.example", ordinary: @YES}, store, local);
        NSDictionary *after = [store persistentDomainForName:suite];
        [store removePersistentDomainForName:suite];
        BOOL exportOK = [exported isEqual:@{ordinary: @NO}];
        BOOL importOK = [after isEqual:@{wg: local[wg], server: local[server], ordinary: @YES}];
        if (!exportOK || !importOK) HARNESS_FAIL(@"private settings: export %d, import %d", exportOK, importOK);
        NSString *base = @"spotifyglass.lyrics.openai.baseURL";
        NSDictionary *historyDefaults = @{SGKeySearchRecents:@[], SGKeySeenNew:@{}};
        [NSUserDefaults.standardUserDefaults registerDefaults:historyDefaults];
        [store registerDefaults:historyDefaults];
        NSDictionary *install = @{base:@"https://local.example", @"spotifyglass.font.files":@[@"old.ttf"],
                                  @"spotifyglass.font.files.revision":@"installed",
                                  SGKeySearchRecents:@[@[@"page.mod"]], SGKeySeenNew:@{@"reportProblem":@YES},
                                  @"spotifyglass.localFiles.lrcLinks":@{@"track":@"kept.lrc"}};
        [store setPersistentDomain:install forName:suite];
        [store registerDefaults:@{@"spotifyglass.registered":@1}];
        NSData *json = [@"{\"settings\":{\"spotifyglass.flag.bad\":[],\"spotifyglass.amoled\":{},"
            "\"spotifyglass.unrecognized\":12,\"spotifyglass.registered\":\"no\","
            "\"spotifyglass.lyrics.openai.baseURL\":\"https://other.example\","
            "\"spotifyglass.settings.seenNew\":{},"
            "\"spotifyglass.font.files\":[\"other.ttf\"],\"spotifyglass.font.files.revision\":\"other\",\"spotifyglass.localFiles.lrcLinks\":{},"
            "\"spotifyglass.dsp.convolver.file\":\"other.wav\",\"spotifyglass.redesign.untested\":true,"
            "\"spotifyglass.sponsorblock.enabled\":true}}" dataUsingEncoding:NSUTF8StringEncoding];
        importSettings([NSJSONSerialization JSONObjectWithData:json options:0 error:nil][@"settings"], store, install);
        NSMutableDictionary *expected = [install mutableCopy];
        expected[ordinary] = @YES;
        BOOL safe = [[store persistentDomainForName:suite] isEqual:expected] && !exportSettings(install).count;
        [store removePersistentDomainForName:suite];
        HARNESS_CHECK(safe);
        importSettings(@{@"spotifyglass.registered":@2, @"spotifyglass.flag.bad":@YES,
                         @"spotifyglass.artistBlock.list":@[@{@"name":@"Artist",@"uri":@"spotify:artist:test"}],
                         @"spotifyglass.motion.sources":@[@"canvas",@{}]}, store, @{});
        NSDictionary *portable = [store persistentDomainForName:suite];
        [store removePersistentDomainForName:suite];
        HARNESS_CHECK([portable[@"spotifyglass.registered"] isEqual:@2] && [portable[@"spotifyglass.flag.bad"] isEqual:@YES] &&
            [portable[@"spotifyglass.artistBlock.list"] count] == 1 && !portable[@"spotifyglass.motion.sources"]);
        NSDictionary *choices = @{@"spotifyglass.homeGradientTint":@3, @"spotifyglass.homeGradientStrength":@2,
            main:@[own, search], apart:@[@{@"id":@"Create", @"title":@"New", @"icon":@"plus"}, home],
            @"spotifyglass.lockscreen.lyricsSize":@2, @"spotifyglass.lockscreen.keepWidgetCover":@YES,
            @"spotifyglass.homeGradientHeight":@1, @"spotifyglass.navbar.layout":@[@{@"id":@"home", @"hidden":@NO}],
            @"spotifyglass.navbar.split":@[@"home"], @"spotifyglass.redesign.fluid.speed":@125,
            @"spotifyglass.lyrics.pip.original.size":@64, @"spotifyglass.lyrics.pip.original.weight":@2,
            @"spotifyglass.lyrics.pip.pronunciation.size":@16, @"spotifyglass.lyrics.pip.pronunciation.weight":@0,
            @"spotifyglass.lyrics.pip.translation.size":@48, @"spotifyglass.lyrics.pip.translation.weight":@3,
            @"spotifyglass.redesign.fluid.renderer":@1, @"spotifyglass.redesign.haptics.controls.strength":@2,
            @"spotifyglass.planLabel.mode":@1, @"spotifyglass.planLabel.color":@0xFFD700, @"spotifyglass.planLabel.text":@"Spotify Ultra",
            @"spotifyglass.planLabel.backgroundColor":@0x1A1A2E,
            SGRKeyPlayerNoClipBackground:@(SGRPlayerBackgroundColours), SGRKeyPlayerHoldNoClip:@YES, @"spotifyglass.redesign.liveActivity":@YES, @"spotifyglass.flag.bad":@NO};
        NSMutableDictionary *snapshot = [choices mutableCopy];
        snapshot[stock] = @[@"Source install"];
        [snapshot addEntriesFromDictionary:install];
        snapshot[@"spotifyglass.unknown.unschematized"] = @[];
        NSDictionary *full = exportSettings(snapshot);
        NSData *document = [NSJSONSerialization dataWithJSONObject:full options:0 error:nil];
        [store setObject:@[@"Local install"] forKey:stock];
        importSettings([NSJSONSerialization JSONObjectWithData:document options:0 error:nil], store, @{stock:@[@"Local install"]});
        NSMutableDictionary *restored = [choices mutableCopy];
        restored[stock] = @[@"Local install"];
        HARNESS_CHECK([full isEqual:choices] && [[store persistentDomainForName:suite] isEqual:restored]);
        NSDictionary *boolWeights = [NSJSONSerialization JSONObjectWithData:
            [@"{\"spotifyglass.lyrics.pip.original.weight\":true,\"spotifyglass.lyrics.pip.translation.weight\":false}"
             dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
        NSMutableDictionary *changedWeights = [choices mutableCopy];
        [changedWeights addEntriesFromDictionary:boolWeights];
        importSettings(changedWeights, store, choices);
        for (NSString *key in boolWeights) HARNESS_CHECK([[store objectForKey:key] isEqual:choices[key]]);
        NSDictionary *invalidRoles = @{@"spotifyglass.lyrics.pip.original.size":@23, @"spotifyglass.lyrics.pip.translation.size":@49,
            @"spotifyglass.lyrics.pip.pronunciation.size":@22.5, @"spotifyglass.lyrics.pip.translation.weight":@4,
            @"spotifyglass.lyrics.pip.original.weight":@"2",
            @"spotifyglass.planLabel.mode":@"custom", @"spotifyglass.planLabel.color":@"#FFD700", @"spotifyglass.planLabel.text":@123,
            @"spotifyglass.planLabel.backgroundColor":@"#1A1A2E"};
        importSettings(invalidRoles, store, choices);
        for (NSString *key in invalidRoles) HARNESS_CHECK([[store objectForKey:key] isEqual:choices[key]]);
        NSString *flag = @"spotifyglass.flag.bad", *background = @"spotifyglass.redesign.player.background";
        [store setObject:@NO forKey:flag];
        importSettings(@{flag:@2}, store, @{flag:@NO});
        HARNESS_CHECK([[store objectForKey:flag] isEqual:@NO]);
        for (id invalid in @[@"not numeric", @[], @2]) {
            [store setObject:@(SGRPlayerBackgroundAnimated) forKey:background];
            importSettings(@{@"spotifyglass.redesign.player.backdrop":invalid}, store, @{background:@(SGRPlayerBackgroundAnimated)});
            HARNESS_CHECK([store integerForKey:background] == SGRPlayerBackgroundAnimated);
        }
        [store removePersistentDomainForName:suite];
        owner = [ExportPresenter new];
        exportDirectory = NSProcessInfo.processInfo.environment[@"EXPORT_DIR"];
        NSString *path = [exportDirectory stringByAppendingPathComponent:@"spotifyglass-settings.json"];
        HARNESS_CHECK([@"stale" writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil]);
        HARNESS_CHECK(chmod(exportDirectory.fileSystemRepresentation, 0500) == 0);
        SGExportSettings();
        HARNESS_CHECK(chmod(exportDirectory.fileSystemRepresentation, 0700) == 0);
        HARNESS_CHECK([owner.last isKindOfClass:UIAlertController.class]);
        HARNESS_CHECK(owner.last.overrideUserInterfaceStyle == UIUserInterfaceStyleDark);
        HARNESS_CHECK([[(UIAlertController *)owner.last message] length] > 0);
        HARNESS_CHECK([[NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] isEqual:@"stale"]);
        checkImport();
        puts("backup: ok");
    }
    exit(0);
}

@interface BackupApp : UIResponder <UIApplicationDelegate>
@property (nonatomic, strong) UIWindow *window;
@end
@implementation BackupApp
- (void)runChecks { runChecks(); }
- (BOOL)application:(UIApplication *)app didFinishLaunchingWithOptions:(NSDictionary *)options {
    self.window = [UIWindow new];
    self.window.rootViewController = [UIViewController new];
    [self performSelector:@selector(runChecks) withObject:nil afterDelay:0];
    return YES;
}
@end

int main(int argc, char **argv) {
    @autoreleasepool { return UIApplicationMain(argc, argv, nil, NSStringFromClass(BackupApp.class)); }
}
