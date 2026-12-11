#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "Core/SGCore.h"
#import "Settings/SGModPage.h"
#import "Settings/SGPageStyle.h"
#import "Shared/PlanLabel/PlanLabel.h"
#import "../harness-fail.h"

static NSUInteger checks;
static NSUInteger associatedObjectLookups;

id SGHarnessGetAssociatedObject(id object, const void *key) {
    associatedObjectLookups++;
    return objc_getAssociatedObject(object, key);
}

static void expect(BOOL ok, NSString *label) {
    checks++;
    if (!ok) HARNESS_FAIL(@"%@", label);
}

static BOOL sameRGB(UIColor *color, NSInteger expectedRGB) {
    if (!color) return NO;
    CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGColorRef converted = CGColorCreateCopyByMatchingToColorSpace(srgb, kCGRenderingIntentDefault, color.CGColor, NULL);
    CGColorSpaceRelease(srgb);
    if (!converted) return NO;
    const CGFloat *c = CGColorGetComponents(converted);
    NSInteger r = llround(c[0] * 255.0);
    NSInteger g = llround(c[1] * 255.0);
    NSInteger b = llround(c[2] * 255.0);
    CGColorRelease(converted);
    return r == ((expectedRGB >> 16) & 0xFF) && g == ((expectedRGB >> 8) & 0xFF) && b == (expectedRGB & 0xFF);
}

// Spotify 9.2.4 view classes mirrored with exact runtime class name markers.
@interface _TtGC13Element_UIKit11ElementViewVV34SubscriptionManagement_SettingsKit19PlanOverviewElement5PropsP_P__ : UIView
@end
@implementation _TtGC13Element_UIKit11ElementViewVV34SubscriptionManagement_SettingsKit19PlanOverviewElement5PropsP_P__
@end

@interface InteractableLayoutBackingButton : UIButton
@end
@implementation InteractableLayoutBackingButton
@end

@interface AutoLayoutStackView : UIStackView
@end
@implementation AutoLayoutStackView
@end

@interface SPTEncoreLabel : UIView
@property (nonatomic, strong) UILabel *internalLabel;
@end
@implementation SPTEncoreLabel
- (instancetype)initWithInternalLabel:(UILabel *)label {
    self = [super initWithFrame:CGRectZero];
    if (self) {
        self.accessibilityIdentifier = @"Encore.Label";
        self.translatesAutoresizingMaskIntoConstraints = NO;
        _internalLabel = label;
        label.accessibilityIdentifier = @"Encore.Label-internal";
        label.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:label];
        [NSLayoutConstraint activateConstraints:@[
            [label.topAnchor constraintEqualToAnchor:self.topAnchor],
            [label.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
            [label.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [label.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        ]];
    }
    return self;
}
@end

@interface CurrentPlanCardContentView : UIView
@end
@implementation CurrentPlanCardContentView
@end

@interface YourPlanSideDrawerItemContainerView : UIView
@end
@implementation YourPlanSideDrawerItemContainerView
@end

// Probe label to confirm Default mode installs no global UILabel hook at launch.
@interface ProbeLabel : UILabel
@property (nonatomic) NSUInteger identifierReads;
@end
@implementation ProbeLabel
- (NSString *)accessibilityIdentifier {
    self.identifierReads++;
    return super.accessibilityIdentifier;
}
@end

// Simulate a badge discarded during styling, while nested move callbacks are suppressed.
@interface DiscardingBadge : UILabel
@end
@implementation DiscardingBadge
- (void)setHidden:(BOOL)hidden {
    [super setHidden:hidden];
    if (hidden) [self removeFromSuperview];
}
@end

// Records modals presented through SGTopController() for alert & color picker verification.
@interface PresenterController : UIViewController
@property (nonatomic, strong) UIViewController *lastPresented;
@end
@implementation PresenterController
- (void)presentViewController:(UIViewController *)viewControllerToPresent animated:(BOOL)flag completion:(void (^)(void))completion {
    self.lastPresented = viewControllerToPresent;
    if (completion) completion();
}
@end

static void clearPlanLabelDefaults(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    [defaults removeObjectForKey:SGKeyPlanLabelMode];
    [defaults removeObjectForKey:SGKeyPlanLabelText];
    [defaults removeObjectForKey:SGKeyPlanLabelColor];
    [defaults removeObjectForKey:SGKeyPlanLabelBackgroundColor];
    SGPrefsChanged();
    SGRefreshPlanLabels();
}

static NSAttributedString *encoreAttributed(NSString *text, CGFloat size, UIColor *color, CGFloat kern) {
    UIFont *font = [UIFont systemFontOfSize:size weight:UIFontWeightSemibold];
    NSMutableParagraphStyle *para = [NSMutableParagraphStyle new];
    para.lineBreakMode = NSLineBreakByTruncatingTail;
    return [[NSAttributedString alloc] initWithString:text attributes:@{
        NSFontAttributeName: font,
        NSForegroundColorAttributeName: color,
        NSKernAttributeName: @(kern),
        NSParagraphStyleAttributeName: para,
    }];
}

static UIView *makePill(UIView *badge) {
    UIView *pill = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 120, 24)];
    pill.layer.cornerRadius = 5;
    pill.backgroundColor = UIColor.grayColor;
    [pill addSubview:badge];
    return pill;
}

static void checkDefaultPill(UIWindow *window) {
    YourPlanSideDrawerItemContainerView *row = [YourPlanSideDrawerItemContainerView new];
    UILabel *label = [UILabel new];
    label.accessibilityIdentifier = @"Components.UI.SideDrawer.BadgeLabel";
    UIView *pill = makePill(label);
    [row addSubview:pill];
    [window.rootViewController.view addSubview:row];
    pill.hidden = YES;
    pill.backgroundColor = UIColor.redColor;
    label.backgroundColor = UIColor.blueColor;
    label.hidden = NO;
    expect(pill.hidden && sameRGB(pill.backgroundColor, 0xFF0000), @"Default leaves pill setters untouched");
    expect(!label.hidden && sameRGB(label.backgroundColor, 0x0000FF), @"Default leaves badge setters untouched");
    [row removeFromSuperview];
}

static void checkZeroDefaultOverhead(UIWindow *window) {
    expect(SGPlanLabelModeNow() == SGPlanLabelModeDefault, @"fresh launch is Default mode");
    expect(!SGPlanLabelIsActive(), @"Default mode is inactive");

    UIView *overview = [_TtGC13Element_UIKit11ElementViewVV34SubscriptionManagement_SettingsKit19PlanOverviewElement5PropsP_P__ new];
    ProbeLabel *probe = [[ProbeLabel alloc] initWithFrame:CGRectMake(0, 0, 120, 24)];
    SPTEncoreLabel *encore = [[SPTEncoreLabel alloc] initWithInternalLabel:probe];
    [overview addSubview:encore];
    [window.rootViewController.view addSubview:overview];
    [overview setNeedsLayout];
    [overview layoutIfNeeded];

    associatedObjectLookups = 0;
    checkDefaultPill(window);
    probe.identifierReads = 0;
    probe.text = @"Spotify Free";
    probe.textColor = UIColor.whiteColor;
    probe.hidden = NO;
    [probe setNeedsLayout];
    [probe layoutIfNeeded];
    expect(probe.identifierReads == 0, @"Default mode installs zero UILabel hooks before first activation");
    expect(associatedObjectLookups == 0, @"Fresh Default makes no associated object lookups");
    expect([probe.text isEqualToString:@"Spotify Free"], @"Default mode never mutates label text");

    [overview removeFromSuperview];
}

static void checkConfigAndSanitization(void) {
    expect(SGPlanLabelSanitizedText(nil) == nil, @"nil text sanitizes to nil");
    expect(SGPlanLabelSanitizedText(@123) == nil, @"non-string sanitizes to nil");
    expect(SGPlanLabelSanitizedText(@"   \n\t  ") == nil, @"whitespace-only sanitizes to nil");
    expect([SGPlanLabelSanitizedText(@"  Spotify\nUltra\t ") isEqualToString:@"Spotify Ultra"], @"trims whitespace and collapses newlines");

    NSString *longASCII = [@"" stringByPaddingToLength:80 withString:@"A" startingAtIndex:0];
    expect(SGPlanLabelSanitizedText(longASCII).length == SGPlanLabelMaxLength, @"caps ASCII text at SGPlanLabelMaxLength");

    // 63 'a' chars + 2-UTF16-unit emoji: must not split surrogate pair at index 64.
    NSString *prefix63 = [@"" stringByPaddingToLength:SGPlanLabelMaxLength - 1 withString:@"a" startingAtIndex:0];
    NSString *withEmoji = [prefix63 stringByAppendingString:@"🎵"];
    NSString *sanitizedEmoji = SGPlanLabelSanitizedText(withEmoji);
    expect(sanitizedEmoji.length == SGPlanLabelMaxLength - 1 && [sanitizedEmoji isEqualToString:prefix63],
           @"truncation does not split UTF-16 surrogate pair");

    // B4: ZWJ emoji, variation selectors, skin tones preserved; C0/C1 controls stripped; newlines collapsed.
    NSString *zwjSinger = @"\U0001F469\u200D\U0001F3A4";
    expect([SGPlanLabelSanitizedText(zwjSinger) isEqualToString:zwjSinger], @"preserves ZWJ emoji (U+200D)");
    NSString *styledEmoji = @"\U0001F469\U0001F3FD\u200D\U0001F3A4 \u2764\uFE0F \U0001F3F3\uFE0F\u200D\U0001F308";
    expect([SGPlanLabelSanitizedText(styledEmoji) isEqualToString:styledEmoji], @"preserves skin tone, variation selector, and ZWJ sequences");
    NSString *prefix61 = [@"" stringByPaddingToLength:SGPlanLabelMaxLength - 3 withString:@"a" startingAtIndex:0];
    expect([SGPlanLabelSanitizedText([prefix61 stringByAppendingString:zwjSinger]) isEqualToString:prefix61],
           @"truncation does not split multi-code-unit ZWJ emoji");
    const unichar controlChars[] = {' ', ' ', 0x0000, 'S', 'p', 'o', 't', 0x0007, 'i', 'f', 'y', '\r', '\n',
                                    0x001B, 0x007F, 'F', 'r', 0x0080, 0x009F, 'e', 'e', '\t', ' '};
    NSString *withControls = [NSString stringWithCharacters:controlChars length:sizeof(controlChars) / sizeof(controlChars[0])];
    expect([SGPlanLabelSanitizedText(withControls) isEqualToString:@"Spotify Free"],
           @"strips C0/C1 control chars and collapses CRLF/tabs cleanly");
    const unichar onlyControls[] = {0x0000, 0x0007, 0x007F, 0x009F};
    NSString *controlOnly = [NSString stringWithCharacters:onlyControls length:sizeof(onlyControls) / sizeof(onlyControls[0])];
    expect(SGPlanLabelSanitizedText(controlOnly) == nil, @"control-only string sanitizes to nil");

    // Out-of-range stored values fall back cleanly.
    SGSetInt(SGKeyPlanLabelMode, 99);
    expect(SGPlanLabelModeNow() == SGPlanLabelModeDefault, @"out-of-range mode falls back to Default");
    SGSetInt(SGKeyPlanLabelColor, 0x1FFFFFF);
    expect(SGPlanLabelCustomColorRGB() == SGPlanLabelNoColor, @"out-of-range color falls back to NoColor");
    SGSetInt(SGKeyPlanLabelColor, -42);
    expect(SGPlanLabelCustomColorRGB() == SGPlanLabelNoColor, @"negative color falls back to NoColor");

    clearPlanLabelDefaults();
    expect([SGPlanLabelSummary() isEqualToString:@"Default"], @"Default mode summary");

    SGPlanLabelSetMode(SGPlanLabelModeCustom);
    expect(!SGPlanLabelIsActive(), @"Custom mode with empty text and default color stays inactive");
    expect([SGPlanLabelSummary() isEqualToString:@"Custom"], @"Custom mode without overrides shows Custom");

    SGPlanLabelSetCustomColorRGB(0x1ED760);
    expect(SGPlanLabelIsActive(), @"Custom mode with color is active");
    expect([SGPlanLabelSummary() isEqualToString:@"#1ED760"], @"Custom color-only summary shows hex");

    SGPlanLabelSetCustomText(@"Spotify HiFi");
    expect([SGPlanLabelSummary() isEqualToString:@"Spotify HiFi"], @"Custom text summary shows custom text");

    SGPlanLabelSetMode(SGPlanLabelModeHidden);
    expect(SGPlanLabelIsActive(), @"Hidden mode is active");
    expect([SGPlanLabelSummary() isEqualToString:@"Hidden"], @"Hidden mode summary");

    clearPlanLabelDefaults();
}

static void pickColor(PresenterController *presenter, SGModRow *row, NSInteger rgb) {
    presenter.lastPresented = nil;
    row.action();
    expect([presenter.lastPresented isKindOfClass:UINavigationController.class], @"color row presents picker nav");
    UINavigationController *pickerNav = (UINavigationController *)presenter.lastPresented;
    expect(pickerNav.overrideUserInterfaceStyle == UIUserInterfaceStyleDark, @"color picker uses SGPresentDark");
    UIColorPickerViewController *picker = (UIColorPickerViewController *)pickerNav.topViewController;
    expect([picker isKindOfClass:UIColorPickerViewController.class], @"picker nav wraps UIColorPickerViewController");
    picker.selectedColor = SGColorRGB(rgb);
    UIBarButtonItem *done = picker.navigationItem.rightBarButtonItem;
    expect(done != nil && done.target != nil && done.action != NULL, @"color picker has confirm button");
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
    [done.target performSelector:done.action withObject:done];
#pragma clang diagnostic pop
}

static void checkSettingsUI(PresenterController *presenter) {
    clearPlanLabelDefaults();

    SGModRow *entryRow = SGPlanLabelRow();
    expect([entryRow.title isEqualToString:@"Plan label"], @"entry row title");
    expect([entryRow.searchIdentifier isEqualToString:@"page.planLabel"], @"entry row shared searchIdentifier");
    expect([entryRow.searchKeywords containsString:@"spotify free"], @"entry row search keywords");
    expect([entryRow.value() isEqualToString:@"Default"], @"entry row initial summary");
    expect(entryRow.page != nil, @"entry row opens settings page");

    SGModPage *page = (SGModPage *)entryRow.page();
    expect([page isKindOfClass:SGModPage.class], @"settings page is SGModPage");
    expect(page.sections.count == 2, @"settings page has Display and Custom appearance sections");
    [page loadViewIfNeeded];
    page.tableView.frame = CGRectMake(0, 0, 390, 800);
    [page.tableView layoutIfNeeded];

    SGModRow *modeRow = page.sections[0].rows[0];
    SGModRow *textRow = page.sections[1].rows[0];
    SGModRow *backgroundRow = page.sections[1].rows[1];
    SGModRow *colorRow = page.sections[1].rows[2];
    SGModRow *resetColorRow = page.sections[1].rows[3];

    expect([page.tableView numberOfRowsInSection:0] == 1, @"Display section shows Mode row");
    expect([page.tableView numberOfRowsInSection:1] == 0, @"Custom section hidden in Default mode");
    expect([modeRow.searchIdentifier isEqualToString:SGKeyPlanLabelMode], @"mode row searchIdentifier");
    expect([textRow.searchIdentifier isEqualToString:SGKeyPlanLabelText], @"text row searchIdentifier");
    expect([colorRow.searchIdentifier isEqualToString:SGKeyPlanLabelColor], @"color row searchIdentifier");
    expect([backgroundRow.searchIdentifier isEqualToString:SGKeyPlanLabelBackgroundColor], @"background search identifier");
    expect([backgroundRow.title isEqualToString:@"Badge background"] && [colorRow.title isEqualToString:@"Text color"],
           @"picker titles distinguish background from text");
    expect([resetColorRow.searchIdentifier isEqualToString:@"action.planLabel.resetColor"], @"reset color searchIdentifier");

    // Switch Mode -> Custom: refreshVisibility reveals text & color rows (reset color stays hidden).
    modeRow.chosen(SGPlanLabelModeCustom);
    expect([page.tableView numberOfRowsInSection:1] == 3, @"Custom mode shows text and both color rows");
    expect([textRow.value() isEqualToString:@"Default"], @"text row shows Default initially");
    expect([colorRow.value() isEqualToString:@"Default"], @"color row shows Default initially");
    expect(sameRGB(colorRow.swatch(), 0xFFFFFF), @"color swatch defaults to white");
    expect([backgroundRow.value() isEqualToString:@"Default"], @"badge background starts at Default");
    pickColor(presenter, backgroundRow, 0x1A1A2E);
    expect([backgroundRow.value() isEqualToString:@"#1A1A2E"] && sameRGB(backgroundRow.swatch(), 0x1A1A2E),
           @"background picker updates its hex and swatch");
    expect([entryRow.value() isEqualToString:@"#1A1A2E"] && SGPlanLabelIsActive(), @"background alone activates and updates summary");
    expect([page.tableView numberOfRowsInSection:1] == 4, @"background alone reveals Reset");

    // Tap Label text row -> dark alert presented, save custom text.
    presenter.lastPresented = nil;
    textRow.action();
    expect([presenter.lastPresented isKindOfClass:UIAlertController.class], @"text row presents alert");
    UIAlertController *alert = (UIAlertController *)presenter.lastPresented;
    expect(alert.overrideUserInterfaceStyle == UIUserInterfaceStyleDark, @"text alert uses SGPresentDark");
    expect(alert.textFields.count == 1, @"text alert has one text field");
    alert.textFields.firstObject.text = @"  Spotify Ultra  ";
    UIAlertAction *saveAction = alert.actions.lastObject;
    void (^saveHandler)(UIAlertAction *) = [saveAction valueForKey:@"handler"];
    expect(saveHandler != nil, @"save action has handler");
    saveHandler(saveAction);
    expect([SGPlanLabelCustomText() isEqualToString:@"Spotify Ultra"], @"saving alert stores sanitized text");
    expect([textRow.value() isEqualToString:@"Spotify Ultra"], @"text row reflects saved text");
    expect([entryRow.value() isEqualToString:@"Spotify Ultra"], @"Appearance row summary updates immediately");

    pickColor(presenter, colorRow, 0xFFD700);
    expect(SGPlanLabelCustomColorRGB() == 0xFFD700, @"confirming color picker saves RGB");
    expect([colorRow.value() isEqualToString:@"#FFD700"], @"color row displays hex");
    expect(sameRGB(colorRow.swatch(), 0xFFD700), @"color swatch reflects picked color");
    expect(SGPlanLabelBackgroundColorRGB() == 0x1A1A2E, @"text color does not overwrite badge background");

    // Tap Reset color row -> clears color and hides reset color row.
    resetColorRow.action();
    expect(SGPlanLabelCustomColorRGB() == SGPlanLabelNoColor, @"reset color clears stored color");
    expect([colorRow.value() isEqualToString:@"Default"], @"color row reverts to Default");
    expect([backgroundRow.value() isEqualToString:@"Default"] && SGPlanLabelBackgroundColorRGB() == SGPlanLabelNoColor,
           @"reset clears background");
    expect([page.tableView numberOfRowsInSection:1] == 3, @"Reset color row hides after reset");

    // Switch Mode -> Hidden: hides Custom section rows.
    modeRow.chosen(SGPlanLabelModeHidden);
    expect([page.tableView numberOfRowsInSection:1] == 0, @"Hidden mode hides Custom appearance rows");
    expect([entryRow.value() isEqualToString:@"Hidden"], @"entry row summary shows Hidden");

    // Switch Mode -> Default.
    modeRow.chosen(SGPlanLabelModeDefault);
    expect([page.tableView numberOfRowsInSection:1] == 0, @"Default mode hides Custom appearance rows");
    expect([entryRow.value() isEqualToString:@"Default"], @"entry row summary reverts to Default");

    clearPlanLabelDefaults();
}

static void checkDiscoveryAndRuntimeBehavior(UIWindow *window) {
    clearPlanLabelDefaults();

    UIView *root = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 390, 844)];
    [window.rootViewController.view addSubview:root];

    // 1. Sibling section heading ("Your plan") & account detail cell (must NEVER be touched).
    UILabel *sectionHeading = [[UILabel alloc] initWithFrame:CGRectMake(16, 10, 200, 22)];
    sectionHeading.text = @"Your plan";
    sectionHeading.textColor = UIColor.whiteColor;
    [root addSubview:sectionHeading];

    UILabel *usernameLabel = [[UILabel alloc] initWithFrame:CGRectMake(16, 40, 200, 20)];
    usernameLabel.text = @"testuser";
    usernameLabel.textColor = UIColor.lightGrayColor;
    [root addSubview:usernameLabel];

    // 2. Status Row variant inside PlanOverviewElement with Auto Layout container width 275pt.
    UIView *statusOverview = [[_TtGC13Element_UIKit11ElementViewVV34SubscriptionManagement_SettingsKit19PlanOverviewElement5PropsP_P__ alloc]
        initWithFrame:CGRectMake(0, 70, 375, 64)];
    InteractableLayoutBackingButton *backingButton = [InteractableLayoutBackingButton buttonWithType:UIButtonTypeCustom];
    backingButton.translatesAutoresizingMaskIntoConstraints = NO;
    [backingButton setTitle:@"(null)" forState:UIControlStateNormal];
    backingButton.titleLabel.hidden = YES;

    AutoLayoutStackView *outerStack = [AutoLayoutStackView new];
    outerStack.axis = UILayoutConstraintAxisHorizontal;
    outerStack.alignment = UIStackViewAlignmentCenter;
    outerStack.spacing = 12;
    outerStack.translatesAutoresizingMaskIntoConstraints = NO;

    UIView *logoBox = [UIView new];
    logoBox.translatesAutoresizingMaskIntoConstraints = NO;
    [NSLayoutConstraint activateConstraints:@[
        [logoBox.widthAnchor constraintEqualToConstant:40],
        [logoBox.heightAnchor constraintEqualToConstant:40],
    ]];

    AutoLayoutStackView *textStack = [AutoLayoutStackView new];
    textStack.axis = UILayoutConstraintAxisVertical;
    textStack.alignment = UIStackViewAlignmentLeading;
    textStack.spacing = 2;
    textStack.translatesAutoresizingMaskIntoConstraints = NO;

    UILabel *statusLabel = [UILabel new];
    NSAttributedString *origStatusAttr = encoreAttributed(@"Spotify Free", 16, UIColor.whiteColor, -0.2);
    statusLabel.attributedText = origStatusAttr;
    statusLabel.textColor = UIColor.whiteColor;
    statusLabel.isAccessibilityElement = YES;
    SPTEncoreLabel *statusEncore = [[SPTEncoreLabel alloc] initWithInternalLabel:statusLabel];

    // Secondary trailing Encore label inside PlanOverviewElement (must NOT be touched).
    UILabel *statusSubtitle = [UILabel new];
    statusSubtitle.attributedText = encoreAttributed(@"Free account", 12, UIColor.lightGrayColor, 0);
    SPTEncoreLabel *subtitleEncore = [[SPTEncoreLabel alloc] initWithInternalLabel:statusSubtitle];

    UITextView *hiddenTextView = [UITextView new];
    hiddenTextView.hidden = YES;
    hiddenTextView.text = @"Spotify Free";

    [textStack addArrangedSubview:statusEncore];
    [textStack addArrangedSubview:subtitleEncore];
    [textStack addArrangedSubview:hiddenTextView];
    [outerStack addArrangedSubview:logoBox];
    [outerStack addArrangedSubview:textStack];
    [backingButton addSubview:outerStack];
    [statusOverview addSubview:backingButton];
    [root addSubview:statusOverview];

    [NSLayoutConstraint activateConstraints:@[
        [backingButton.topAnchor constraintEqualToAnchor:statusOverview.topAnchor],
        [backingButton.bottomAnchor constraintEqualToAnchor:statusOverview.bottomAnchor],
        [backingButton.leadingAnchor constraintEqualToAnchor:statusOverview.leadingAnchor],
        [backingButton.trailingAnchor constraintEqualToAnchor:statusOverview.trailingAnchor],
        [outerStack.topAnchor constraintEqualToAnchor:backingButton.topAnchor constant:8],
        [outerStack.bottomAnchor constraintEqualToAnchor:backingButton.bottomAnchor constant:-8],
        [outerStack.leadingAnchor constraintEqualToAnchor:backingButton.leadingAnchor constant:16],
        [outerStack.trailingAnchor constraintEqualToAnchor:backingButton.trailingAnchor constant:-16],
        [textStack.widthAnchor constraintEqualToConstant:275],
    ]];
    [statusOverview setNeedsLayout];
    [statusOverview layoutIfNeeded];
    CGFloat initialEncoreWidth = statusEncore.bounds.size.width;
    expect(initialEncoreWidth > 40 && initialEncoreWidth < 130, @"initial SPTEncoreLabel sizes tightly to Spotify Free");

    // 3. Current Plan Card variant inside PlanOverviewElement.
    UIView *cardOverview = [[_TtGC13Element_UIKit11ElementViewVV34SubscriptionManagement_SettingsKit19PlanOverviewElement5PropsP_P__ alloc]
        initWithFrame:CGRectMake(0, 150, 375, 100)];
    CurrentPlanCardContentView *cardContent = [[CurrentPlanCardContentView alloc] initWithFrame:cardOverview.bounds];
    UILabel *cardTitleLabel = [UILabel new];
    cardTitleLabel.attributedText = encoreAttributed(@"Spotify Free", 20, UIColor.whiteColor, -0.3);
    SPTEncoreLabel *cardTitleEncore = [[SPTEncoreLabel alloc] initWithInternalLabel:cardTitleLabel];
    cardTitleEncore.accessibilityIdentifier = @"Components.UI.CurrentPlanCard.HeaderTitleLabel";
    UILabel *cardSubLabel = [UILabel new];
    cardSubLabel.attributedText = encoreAttributed(@"Individual billing", 13, UIColor.lightGrayColor, 0);
    SPTEncoreLabel *cardSubEncore = [[SPTEncoreLabel alloc] initWithInternalLabel:cardSubLabel];
    [cardContent addSubview:cardTitleEncore];
    [cardContent addSubview:cardSubEncore];
    [cardOverview addSubview:cardContent];
    [root addSubview:cardOverview];

    // Direct UILabel variant for CurrentPlanCard.HeaderTitleLabel.
    UILabel *directCardTitle = [[UILabel alloc] initWithFrame:CGRectMake(16, 260, 200, 24)];
    directCardTitle.accessibilityIdentifier = @"Components.UI.CurrentPlanCard.HeaderTitleLabel";
    directCardTitle.text = @"Spotify Free";
    directCardTitle.textColor = UIColor.whiteColor;
    [root addSubview:directCardTitle];

    // 4. Side Drawer variant: "Your plan" row title + BadgeLabel inside YourPlanSideDrawerItemContainerView,
    //    plus an accessibilityIdentifier-marked container and a generic unrelated drawer item.
    YourPlanSideDrawerItemContainerView *drawerItem = [[YourPlanSideDrawerItemContainerView alloc] initWithFrame:CGRectMake(0, 300, 300, 48)];
    UILabel *drawerRowTitle = [[UILabel alloc] initWithFrame:CGRectMake(16, 12, 120, 22)];
    drawerRowTitle.text = @"Your plan";
    drawerRowTitle.textColor = UIColor.whiteColor;
    UILabel *drawerBadge = [[UILabel alloc] initWithFrame:CGRectMake(150, 12, 100, 22)];
    drawerBadge.accessibilityIdentifier = @"Components.UI.SideDrawer.BadgeLabel";
    drawerBadge.attributedText = encoreAttributed(@"Free", 13, UIColor.whiteColor, 0);
    [drawerItem addSubview:drawerRowTitle];
    [drawerItem addSubview:drawerBadge];
    [root addSubview:drawerItem];

    UIView *idDrawerItem = [[UIView alloc] initWithFrame:CGRectMake(0, 350, 300, 48)];
    idDrawerItem.accessibilityIdentifier = @"Components.UI.YourPlanRowSideDrawer";
    UILabel *idDrawerBadge = [[UILabel alloc] initWithFrame:CGRectMake(150, 12, 100, 22)];
    idDrawerBadge.accessibilityIdentifier = @"Components.UI.SideDrawer.BadgeLabel";
    idDrawerBadge.text = @"Free";
    idDrawerBadge.textColor = UIColor.whiteColor;
    [idDrawerItem addSubview:idDrawerBadge];
    [root addSubview:idDrawerItem];

    UIView *unrelatedDrawerItem = [[UIView alloc] initWithFrame:CGRectMake(0, 400, 300, 48)];
    UILabel *unrelatedDrawerBadge = [[UILabel alloc] initWithFrame:CGRectMake(150, 12, 100, 22)];
    unrelatedDrawerBadge.accessibilityIdentifier = @"Components.UI.SideDrawer.BadgeLabel";
    unrelatedDrawerBadge.text = @"New";
    unrelatedDrawerBadge.textColor = UIColor.whiteColor;
    [unrelatedDrawerItem addSubview:unrelatedDrawerBadge];
    [root addSubview:unrelatedDrawerItem];

    // Discovery checks.
    expect(SGPlanLabelIsTargetLabel(statusLabel), @"matches Status Row primary Encore label");
    expect(!SGPlanLabelIsTargetLabel(backingButton.titleLabel), @"ignores UIButtonLabel inside PlanOverviewElement");
    expect(!SGPlanLabelIsTargetLabel(statusSubtitle), @"ignores trailing subtitle inside PlanOverviewElement");
    expect(!SGPlanLabelIsTargetLabel(sectionHeading), @"ignores Your plan section heading");
    expect(!SGPlanLabelIsTargetLabel(usernameLabel), @"ignores sibling account detail label");
    expect(SGPlanLabelIsTargetLabel(cardTitleLabel), @"matches CurrentPlanCard HeaderTitleLabel internal label");
    expect(SGPlanLabelIsTargetLabel(directCardTitle), @"matches direct CurrentPlanCard HeaderTitleLabel");
    expect(!SGPlanLabelIsTargetLabel(cardSubLabel), @"ignores CurrentPlanCard subtitle label");
    expect(SGPlanLabelIsTargetLabel(drawerBadge), @"matches SideDrawer BadgeLabel inside YourPlanSideDrawer container");
    expect(SGPlanLabelIsTargetLabel(idDrawerBadge), @"matches SideDrawer BadgeLabel inside YourPlanRowSideDrawer container");
    expect(!SGPlanLabelIsTargetLabel(unrelatedDrawerBadge), @"ignores SideDrawer BadgeLabel inside unrelated container");
    expect(!SGPlanLabelIsTargetLabel(drawerRowTitle), @"ignores SideDrawer Your plan row title");

    // Activate Custom text longer than "Spotify Free" (text only, original color & typography preserved).
    NSString *longCustom = @"Spotify Ultra Lossless Edition";
    SGPlanLabelSetMode(SGPlanLabelModeCustom);
    SGPlanLabelSetCustomText(longCustom);

    expect([statusLabel.text isEqualToString:longCustom], @"Status Row shows custom text");
    expect([cardTitleLabel.text isEqualToString:longCustom], @"CurrentPlanCard wrapper shows custom text");
    expect([directCardTitle.text isEqualToString:longCustom], @"CurrentPlanCard direct label shows custom text");
    expect([drawerBadge.text isEqualToString:longCustom], @"SideDrawer badge shows custom text");
    expect([idDrawerBadge.text isEqualToString:longCustom], @"YourPlanRowSideDrawer badge shows custom text");
    expect([unrelatedDrawerBadge.text isEqualToString:@"New"], @"unrelated SideDrawer badge untouched");
    expect([sectionHeading.text isEqualToString:@"Your plan"], @"section heading untouched");
    expect([drawerRowTitle.text isEqualToString:@"Your plan"], @"drawer row title untouched");
    expect([statusSubtitle.text isEqualToString:@"Free account"], @"status subtitle untouched");
    expect([cardSubLabel.text isEqualToString:@"Individual billing"], @"card subtitle untouched");

    // Verify typography preservation on attributedText.
    NSDictionary *statusAttrs = [statusLabel.attributedText attributesAtIndex:0 effectiveRange:NULL];
    UIFont *preservedFont = statusAttrs[NSFontAttributeName];
    NSNumber *preservedKern = statusAttrs[NSKernAttributeName];
    expect(preservedFont != nil && fabs(preservedFont.pointSize - 16.0) < 0.01, @"preserves 16pt font size");
    expect(preservedKern != nil && fabs(preservedKern.doubleValue - (-0.2)) < 0.01, @"preserves kerning");
    expect(sameRGB(statusAttrs[NSForegroundColorAttributeName], 0xFFFFFF), @"preserves original white color when color is Default");

    // Verify Auto Layout expanded SPTEncoreLabel beyond initial "Spotify Free" width without clipping.
    expect(statusEncore.bounds.size.width > initialEncoreWidth + 50, @"SPTEncoreLabel expands for longer custom text");
    expect(statusLabel.bounds.size.width > initialEncoreWidth + 50, @"Encore internal UILabel expands without clipping");

    SGPlanLabelSetBackgroundColorRGB(0x1A1A2E);
    for (UIView *view in @[statusOverview, textStack, statusEncore, statusLabel, cardContent, cardTitleEncore,
                           cardTitleLabel, directCardTitle, drawerItem, idDrawerItem, unrelatedDrawerItem]) {
        expect(!sameRGB(view.backgroundColor, 0x1A1A2E), @"no background on plain plan labels, rows or stacks");
    }

    // Combine custom text + custom color (#FFD700).
    SGPlanLabelSetCustomColorRGB(0xFFD700);
    expect(sameRGB(cardTitleLabel.textColor, 0xFFD700) && sameRGB(directCardTitle.textColor, 0xFFD700),
           @"both Current Plan Card variants honor text color");
    expect([statusLabel.text isEqualToString:longCustom], @"custom text remains with custom color");
    expect(sameRGB(statusLabel.textColor, 0xFFD700), @"label.textColor updated to #FFD700");
    NSDictionary *coloredAttrs = [statusLabel.attributedText attributesAtIndex:0 effectiveRange:NULL];
    expect(sameRGB(coloredAttrs[NSForegroundColorAttributeName], 0xFFD700), @"attributedText foreground color updated to #FFD700");
    expect(fabs([coloredAttrs[NSFontAttributeName] pointSize] - 16.0) < 0.01, @"font preserved with custom color");

    // Clear custom text -> original text returns while keeping custom color (#1ED760).
    SGPlanLabelSetCustomColorRGB(0x1ED760);
    SGPlanLabelSetCustomText(@"");
    expect([statusLabel.text isEqualToString:@"Spotify Free"], @"clearing custom text restores original text");
    expect(sameRGB(statusLabel.textColor, 0x1ED760), @"color-only mode applies #1ED760");
    expect(fabs(statusEncore.bounds.size.width - initialEncoreWidth) < 2.0, @"SPTEncoreLabel shrinks back cleanly to original width");

    // Switch to Hidden mode.
    SGPlanLabelSetMode(SGPlanLabelModeHidden);
    expect(statusLabel.hidden && !statusLabel.isAccessibilityElement && statusLabel.accessibilityElementsHidden,
           @"Hidden mode hides status label and removes it from accessibility");
    expect(cardTitleLabel.hidden && directCardTitle.hidden && drawerBadge.hidden,
           @"Hidden mode hides all target plan labels");
    expect(!statusOverview.hidden && !backingButton.hidden && !sectionHeading.hidden && !drawerRowTitle.hidden,
           @"Hidden mode preserves interactive row and headings");

    // Async Spotify mutation resilience while Hidden: Spotify tries to unhide and change text.
    statusLabel.hidden = NO;
    statusLabel.isAccessibilityElement = YES;
    statusLabel.accessibilityElementsHidden = NO;
    statusLabel.attributedText = encoreAttributed(@"Spotify Premium", 18, UIColor.greenColor, 0.5);
    expect(statusLabel.hidden && !statusLabel.isAccessibilityElement && statusLabel.accessibilityElementsHidden,
           @"Hidden mode resists async Spotify unhide and text updates");

    // Revert to Default: must restore Spotify's LATEST async original state ("Spotify Premium", 18pt, green, +0.5 kern, visible).
    SGPlanLabelSetMode(SGPlanLabelModeDefault);
    expect(!statusLabel.hidden && statusLabel.isAccessibilityElement && !statusLabel.accessibilityElementsHidden,
           @"Default mode restores visibility and accessibility");
    expect([statusLabel.text isEqualToString:@"Spotify Premium"], @"Default restores Spotify's latest async text");
    NSDictionary *restoredAttrs = [statusLabel.attributedText attributesAtIndex:0 effectiveRange:NULL];
    expect(fabs([restoredAttrs[NSFontAttributeName] pointSize] - 18.0) < 0.01, @"Default restores latest async font");
    expect(fabs([restoredAttrs[NSKernAttributeName] doubleValue] - 0.5) < 0.01, @"Default restores latest async kern");
    expect([cardTitleLabel.text isEqualToString:@"Spotify Free"] && !cardTitleLabel.hidden, @"card title restored cleanly");
    expect([drawerBadge.text isEqualToString:@"Free"] && !drawerBadge.hidden, @"drawer badge restored cleanly");

    // Async Spotify mutation resilience while Custom (text + color).
    SGPlanLabelSetMode(SGPlanLabelModeCustom);
    SGPlanLabelSetCustomText(@"VIP Plan");
    SGPlanLabelSetCustomColorRGB(0xFF3B30);
    expect([statusLabel.text isEqualToString:@"VIP Plan"] && sameRGB(statusLabel.textColor, 0xFF3B30), @"Custom mode active");

    statusLabel.attributedText = encoreAttributed(@"Spotify Duo", 17, UIColor.cyanColor, -0.1);
    statusLabel.textColor = UIColor.magentaColor;
    expect([statusLabel.text isEqualToString:@"VIP Plan"], @"Custom text resists async Spotify attributedText update");
    expect(sameRGB(statusLabel.textColor, 0xFF3B30), @"Custom color resists async Spotify textColor update");
    expect(fabs([[statusLabel.attributedText attribute:NSFontAttributeName atIndex:0 effectiveRange:NULL] pointSize] - 17.0) < 0.01,
           @"Custom text adopts updated font from async Spotify attributedText");

    // Dynamic identifier assignment on wrapper view inside YourPlanRowSideDrawer while active.
    UIView *lateDrawerContainer = [[UIView alloc] initWithFrame:CGRectMake(0, 450, 300, 44)];
    lateDrawerContainer.accessibilityIdentifier = @"Components.UI.YourPlanRowSideDrawer";
    [root addSubview:lateDrawerContainer];
    UILabel *lateBadgeInner = [UILabel new];
    lateBadgeInner.text = @"Free";
    lateBadgeInner.textColor = UIColor.whiteColor;
    SPTEncoreLabel *lateBadgeWrapper = [[SPTEncoreLabel alloc] initWithInternalLabel:lateBadgeInner];
    [lateDrawerContainer addSubview:lateBadgeWrapper];
    expect([lateBadgeInner.text isEqualToString:@"Free"], @"unidentified Encore label inside YourPlanRowSideDrawer is untouched");
    lateBadgeWrapper.accessibilityIdentifier = @"Components.UI.SideDrawer.BadgeLabel";
    expect([lateBadgeInner.text isEqualToString:@"VIP Plan"] && sameRGB(lateBadgeInner.textColor, 0xFF3B30),
           @"setting SideDrawer.BadgeLabel identifier inside YourPlanRowSideDrawer applies customization immediately");

    // Cell reuse / reparenting while active: moving tracked label out of PlanOverviewElement restores it.
    UIView *reusedCell = [[UIView alloc] initWithFrame:CGRectMake(0, 500, 300, 44)];
    [root addSubview:reusedCell];
    [statusEncore removeFromSuperview];
    [reusedCell addSubview:statusEncore];
    expect(!SGPlanLabelIsTargetLabel(statusLabel), @"reparented label is no longer a target");
    expect([statusLabel.text isEqualToString:@"Spotify Duo"], @"reparenting restores latest Spotify text");
    expect(sameRGB(statusLabel.textColor, 0xFF00FF), @"reparenting restores latest Spotify textColor");
    statusLabel.text = @"Notifications";
    expect([statusLabel.text isEqualToString:@"Notifications"], @"reused label accepts new non-plan text cleanly");

    // Revert to Default cleans up remaining tracked labels.
    SGPlanLabelSetMode(SGPlanLabelModeDefault);
    expect([lateBadgeInner.text isEqualToString:@"Free"] && sameRGB(lateBadgeInner.textColor, 0xFFFFFF),
           @"late badge restores on Default");

    [root removeFromSuperview];
    clearPlanLabelDefaults();
}

static void checkUntrackedViews(void) {
    clearPlanLabelDefaults();
    SGPlanLabelSetMode(SGPlanLabelModeHidden);
    UILabel *title = [UILabel new];
    title.accessibilityIdentifier = @"Components.UI.CurrentPlanCard.HeaderTitleLabel";
    expect(title.hidden, @"account card active without drawer");
    UIView *parent = [UIView new];
    UIView *view = [UIView new];
    associatedObjectLookups = 0;
    [parent addSubview:view];
    view.backgroundColor = UIColor.blueColor;
    view.hidden = YES;
    [view removeFromSuperview];
    expect(associatedObjectLookups == 0 && view.hidden && sameRGB(view.backgroundColor, 0x0000FF),
           @"account-only customization leaves UIView setters and moves free of associated-object lookups");
    clearPlanLabelDefaults();
}

static void checkDiscardedBadge(BOOL backgroundFirst) {
    SGPlanLabelSetMode(SGPlanLabelModeHidden);
    UIView *row = [YourPlanSideDrawerItemContainerView new];
    UIView *pill;
    __weak UILabel *discarded;
    @autoreleasepool {
        UILabel *badge = [DiscardingBadge new];
        discarded = badge;
        badge.accessibilityIdentifier = @"Components.UI.SideDrawer.BadgeLabel";
        pill = makePill(badge);
        [row addSubview:pill];
        SGPlanLabelApplyToViewHierarchy(row);
    }
    expect(!discarded && pill.hidden, @"discarded badge leaves a hidden pill without a live label");
    if (backgroundFirst) {
        pill.backgroundColor = UIColor.redColor;
        expect(!pill.hidden && sameRGB(pill.backgroundColor, 0xFF0000), @"orphaned pill restores visibility and accepts background");
    } else {
        pill.hidden = NO;
        expect(!pill.hidden, @"orphaned pill accepts Spotify unhide");
    }
    clearPlanLabelDefaults();
}

static void checkPills(UIWindow *window, BOOL wrapped) {
    clearPlanLabelDefaults();
    UIView *row = [UIView new];
    row.accessibilityIdentifier = @"Components.UI.YourPlanRowSideDrawer";
    UILabel *label = [UILabel new];
    label.attributedText = encoreAttributed(@"Free", 13, UIColor.cyanColor, 0);
    UIView *badge = wrapped ? (UIView *)[[SPTEncoreLabel alloc] initWithInternalLabel:label] : label;
    badge.accessibilityIdentifier = @"Components.UI.SideDrawer.BadgeLabel";
    UIView *pill = makePill(badge);
    if (wrapped) pill.layer.cornerRadius = 6;
    [row addSubview:pill];
    [window.rootViewController.view addSubview:row];

    SGPlanLabelSetMode(SGPlanLabelModeCustom);
    SGPlanLabelSetBackgroundColorRGB(0xFFD700);
    expect(sameRGB(pill.backgroundColor, 0xFFD700) && sameRGB(label.textColor, 0), @"gold pill uses black text");
    expect(sameRGB([label.attributedText attribute:NSForegroundColorAttributeName atIndex:0 effectiveRange:NULL], 0),
           @"automatic contrast recolors attributed text");
    SGPlanLabelSetBackgroundColorRGB(0x1A1A2E);
    expect(sameRGB(pill.backgroundColor, 0x1A1A2E) && sameRGB(label.textColor, 0xFFFFFF), @"dark pill uses white text");
    SGPlanLabelSetCustomColorRGB(0xFFD700);
    expect(sameRGB(label.textColor, 0xFFD700), @"explicit text overrides automatic contrast");
    pill.backgroundColor = UIColor.redColor;
    pill.hidden = YES;
    expect(sameRGB(pill.backgroundColor, 0x1A1A2E) && pill.hidden, @"custom background survives Spotify update without forcing visibility");
    SGPlanLabelSetMode(SGPlanLabelModeDefault);
    expect(sameRGB(pill.backgroundColor, 0xFF0000) && pill.hidden && sameRGB(label.textColor, 0x00FFFF),
           @"Default restores latest background, visibility and original text color");

    SGPlanLabelSetMode(SGPlanLabelModeHidden);
    pill.hidden = NO;
    expect(pill.hidden && label.hidden && !row.hidden, @"Hidden resists unhide without hiding row");
    SGPlanLabelSetMode(SGPlanLabelModeDefault);
    expect(!pill.hidden && !label.hidden, @"Default restores latest Spotify unhide");

    SGPlanLabelSetMode(SGPlanLabelModeCustom);
    SGPlanLabelSetCustomText(@"VIP");
    label.text = @"Duo";
    label.textColor = UIColor.magentaColor;
    label.font = [UIFont systemFontOfSize:19];
    pill.backgroundColor = UIColor.blueColor;
    UIView *other = [UIView new];
    [window.rootViewController.view addSubview:other];
    [other addSubview:pill];
    expect(sameRGB(pill.backgroundColor, 0x0000FF) && [label.text isEqualToString:@"Duo"] &&
           sameRGB(label.textColor, 0xFF00FF) && label.font.pointSize == 19, @"moving pill to unrelated row restores latest Spotify state");
    [row addSubview:pill];
    expect(sameRGB(pill.backgroundColor, 0x1A1A2E) && [label.text isEqualToString:@"VIP"],
           @"reattachment rediscovers the pill without a preference update");
    ProbeLabel *unrelated = [ProbeLabel new];
    [row addSubview:unrelated];
    unrelated.identifierReads = 0;
    row.accessibilityIdentifier = nil;
    expect(unrelated.identifierReads == 0, @"removing row identity does not inspect untracked descendants");
    expect(sameRGB(pill.backgroundColor, 0x0000FF) && [label.text isEqualToString:@"Duo"] && sameRGB(label.textColor, 0xFF00FF),
           @"removing row identity restores tracked pill and badge");
    [unrelated removeFromSuperview];
    pill.layer.cornerRadius = 0;
    row.accessibilityIdentifier = @"Components.UI.YourPlanRowSideDrawer";
    expect(sameRGB(pill.backgroundColor, 0x0000FF) && [label.text isEqualToString:@"VIP"],
           @"an unrounded single-child container is not a pill");
    pill.layer.cornerRadius = 6;
    SGPlanLabelSetMode(SGPlanLabelModeHidden);
    expect(pill.hidden, @"Hidden hides visible pill");
    [other addSubview:badge];
    expect(!pill.hidden && !label.hidden, @"moving badge out restores pill and badge visibility");
    SGPlanLabelSetMode(SGPlanLabelModeCustom);
    row.layer.cornerRadius = 5;
    row.backgroundColor = UIColor.redColor;
    [pill removeFromSuperview];
    [row addSubview:badge];
    SGPlanLabelApplyToViewHierarchy(row);
    expect(sameRGB(row.backgroundColor, 0xFF0000), @"rounded single-child plan row is not a pill");
    UIStackView *stack = [UIStackView new];
    stack.layer.cornerRadius = 5;
    stack.backgroundColor = UIColor.redColor;
    [row addSubview:stack];
    [stack addArrangedSubview:badge];
    SGPlanLabelApplyToViewHierarchy(row);
    expect(sameRGB(stack.backgroundColor, 0xFF0000), @"rounded single-child stack is not a pill");
    [row removeFromSuperview];
    [other removeFromSuperview];
    clearPlanLabelDefaults();
}

static void checkSetterSequenceTypographyRestore(UIWindow *window) {
    clearPlanLabelDefaults();
    UIView *root = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 390, 200)];
    [window.rootViewController.view addSubview:root];

    // B2: attributedText with new font/attributes followed by plain setText: while Hidden, then revert to Default.
    UIView *overview = [[_TtGC13Element_UIKit11ElementViewVV34SubscriptionManagement_SettingsKit19PlanOverviewElement5PropsP_P__ alloc]
        initWithFrame:CGRectMake(0, 0, 375, 64)];
    UILabel *tracked = [UILabel new];
    UILabel *untouched = [UILabel new];
    NSAttributedString *initial = encoreAttributed(@"Spotify Free", 16, UIColor.whiteColor, -0.2);
    tracked.attributedText = initial;
    untouched.attributedText = initial;
    SPTEncoreLabel *encore = [[SPTEncoreLabel alloc] initWithInternalLabel:tracked];
    [overview addSubview:encore];
    [root addSubview:overview];

    SGPlanLabelSetMode(SGPlanLabelModeHidden);
    expect(tracked.hidden, @"B2: label hidden");

    NSAttributedString *updatedAttr = encoreAttributed(@"Spotify Premium", 22, UIColor.cyanColor, 0.5);
    tracked.attributedText = updatedAttr;
    untouched.attributedText = updatedAttr;
    tracked.text = @"Spotify Family";
    untouched.text = @"Spotify Family";
    expect(tracked.hidden, @"B2: label remains hidden across attributedText -> setText:");

    SGPlanLabelSetMode(SGPlanLabelModeDefault);
    expect(!tracked.hidden, @"B2: label visible after revert from Hidden");
    expect([tracked.text isEqualToString:untouched.text], @"B2: text matches untouched label");
    expect([tracked.font isEqual:untouched.font] && fabs(tracked.font.pointSize - 22.0) < 0.01,
           @"B2: font matches untouched label (22pt preserved after setText:)");
    expect(sameRGB(tracked.textColor, 0x00FFFF), @"B2: textColor matches untouched label");
    expect([tracked.attributedText isEqualToAttributedString:untouched.attributedText],
           @"B2: full attributedText (font, color, kern) matches untouched label after Hidden revert");

    // B2 in Custom mode as well: attributedText -> setText: -> setFont: while Custom, then revert to Default.
    SGPlanLabelSetMode(SGPlanLabelModeCustom);
    SGPlanLabelSetCustomText(@"Custom Plan");
    SGPlanLabelSetCustomColorRGB(0xFFD700);
    expect([tracked.text isEqualToString:@"Custom Plan"], @"B2 Custom: shows custom text");

    NSAttributedString *attr2 = encoreAttributed(@"Spotify Student", 19, UIColor.orangeColor, 0.3);
    tracked.attributedText = attr2;
    untouched.attributedText = attr2;
    tracked.text = @"Spotify Duo";
    untouched.text = @"Spotify Duo";
    UIFont *bold24 = [UIFont systemFontOfSize:24 weight:UIFontWeightBold];
    tracked.font = bold24;
    untouched.font = bold24;
    expect([tracked.text isEqualToString:@"Custom Plan"], @"B2 Custom: keeps custom text across setter sequence");
    expect(fabs([[tracked.attributedText attribute:NSFontAttributeName atIndex:0 effectiveRange:NULL] pointSize] - 24.0) < 0.01,
           @"B2 Custom: adopts updated 24pt font");

    SGPlanLabelSetMode(SGPlanLabelModeDefault);
    expect([tracked.text isEqualToString:untouched.text], @"B2 Custom revert: text matches untouched label");
    expect([tracked.font isEqual:untouched.font] && fabs(tracked.font.pointSize - 24.0) < 0.01,
           @"B2 Custom revert: font matches untouched label");
    expect([tracked.attributedText isEqualToAttributedString:untouched.attributedText],
           @"B2 Custom revert: full attributedText matches untouched label");

    [root removeFromSuperview];
    clearPlanLabelDefaults();
}

static void checkAccessibilityRestore(UIWindow *window) {
    clearPlanLabelDefaults();
    UIView *root = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 390, 200)];
    [window.rootViewController.view addSubview:root];

    // B3 (i): implicit accessibilityLabel (never explicitly set) still tracks subsequent setText: after revert.
    UILabel *implicitLabel = [[UILabel alloc] initWithFrame:CGRectMake(0, 0, 200, 24)];
    implicitLabel.accessibilityIdentifier = @"Components.UI.CurrentPlanCard.HeaderTitleLabel";
    implicitLabel.text = @"Spotify Free";
    [root addSubview:implicitLabel];

    // B3 (ii): explicit accessibilityLabel equal to originalText stays fixed across subsequent setText: after revert.
    UILabel *explicitSameLabel = [[UILabel alloc] initWithFrame:CGRectMake(0, 40, 200, 24)];
    explicitSameLabel.accessibilityIdentifier = @"Components.UI.CurrentPlanCard.HeaderTitleLabel";
    explicitSameLabel.text = @"Spotify Free";
    explicitSameLabel.accessibilityLabel = @"Spotify Free";
    [root addSubview:explicitSameLabel];

    SGPlanLabelSetMode(SGPlanLabelModeCustom);
    SGPlanLabelSetCustomText(@"VIP");
    expect([implicitLabel.accessibilityLabel isEqualToString:@"VIP"], @"B3: implicit label speaks custom text while Custom");
    expect([explicitSameLabel.accessibilityLabel isEqualToString:@"VIP"], @"B3: explicit-same label speaks custom text while Custom");

    SGPlanLabelSetMode(SGPlanLabelModeDefault);
    expect([implicitLabel.accessibilityLabel isEqualToString:@"Spotify Free"], @"B3: implicit label speaks restored text");
    expect([explicitSameLabel.accessibilityLabel isEqualToString:@"Spotify Free"], @"B3: explicit-same label speaks restored text");

    implicitLabel.text = @"Spotify Duo";
    explicitSameLabel.text = @"Spotify Duo";
    expect([implicitLabel.accessibilityLabel isEqualToString:@"Spotify Duo"],
           @"B3 (i): implicit accessibilityLabel still tracks subsequent setText: after Default revert");
    expect([explicitSameLabel.accessibilityLabel isEqualToString:@"Spotify Free"],
           @"B3 (ii): explicit accessibilityLabel equal to originalText stays fixed across subsequent setText: after Default revert");

    // Also confirm Hidden -> Default preserves explicit accessibilityLabel equal to visible text.
    explicitSameLabel.text = @"Spotify Free";
    SGPlanLabelSetMode(SGPlanLabelModeHidden);
    SGPlanLabelSetMode(SGPlanLabelModeDefault);
    explicitSameLabel.text = @"Spotify Family";
    expect([explicitSameLabel.accessibilityLabel isEqualToString:@"Spotify Free"],
           @"B3: explicit accessibilityLabel stays fixed after Hidden -> Default revert");

    [root removeFromSuperview];
    clearPlanLabelDefaults();
}

static void checkPostActivationDefaultShortCircuit(UIWindow *window) {
    // B1: after activating and returning to Default, every hooked UILabel/UIView method
    // short-circuits immediately on !active with zero objc_getAssociatedObject lookups and zero mutations.
    clearPlanLabelDefaults();
    SGPlanLabelSetMode(SGPlanLabelModeHidden);
    SGPlanLabelSetMode(SGPlanLabelModeDefault);
    expect(!SGPlanLabelIsActive(), @"B1: inactive after returning to Default");

    UIView *overview = [[_TtGC13Element_UIKit11ElementViewVV34SubscriptionManagement_SettingsKit19PlanOverviewElement5PropsP_P__ alloc]
        initWithFrame:CGRectMake(0, 0, 300, 44)];
    ProbeLabel *probe = [[ProbeLabel alloc] initWithFrame:CGRectMake(0, 0, 150, 24)];
    SPTEncoreLabel *encore = [[SPTEncoreLabel alloc] initWithInternalLabel:probe];
    [overview addSubview:encore];
    UILabel *ordinary = [[UILabel alloc] initWithFrame:CGRectMake(0, 50, 150, 24)];

    associatedObjectLookups = 0;
    probe.identifierReads = 0;
    checkDefaultPill(window);

    [window.rootViewController.view addSubview:overview];
    [window.rootViewController.view addSubview:ordinary];
    probe.text = @"Spotify Free";
    probe.attributedText = encoreAttributed(@"Spotify Free", 16, UIColor.whiteColor, 0);
    probe.font = [UIFont systemFontOfSize:17];
    probe.textColor = UIColor.whiteColor;
    probe.hidden = NO;
    probe.accessibilityLabel = @"Spotify Free";
    probe.isAccessibilityElement = YES;
    probe.accessibilityElementsHidden = NO;
    probe.accessibilityIdentifier = @"Encore.Label-internal";
    [probe setNeedsLayout];
    [probe layoutIfNeeded];

    ordinary.text = @"Library";
    ordinary.textColor = UIColor.lightGrayColor;
    ordinary.accessibilityIdentifier = @"Ordinary.Label";
    [ordinary setNeedsLayout];
    [ordinary layoutIfNeeded];
    overview.accessibilityIdentifier = @"Components.UI.YourPlanRowSideDrawer";

    [overview removeFromSuperview];
    [ordinary removeFromSuperview];

    expect(associatedObjectLookups == 0,
           @"B1: zero associated-object lookups in Default mode after prior activation");
    expect(probe.identifierReads == 0,
           @"B1: zero accessibilityIdentifier reads in Default mode after prior activation");
    expect([probe.text isEqualToString:@"Spotify Free"] && !probe.hidden,
           @"B1: zero mutations on target label in Default mode after prior activation");
    expect([ordinary.text isEqualToString:@"Library"],
           @"B1: zero mutations on ordinary label in Default mode after prior activation");
}

@interface PlanLabelScene : UIResponder <UIWindowSceneDelegate>
@property (nonatomic, strong) UIWindow *window;
@end

@implementation PlanLabelScene

- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)options {
    UIWindow *window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
    window.frame = CGRectMake(0, 0, 390, 844);
    PresenterController *presenter = [PresenterController new];
    window.rootViewController = presenter;
    self.window = window;
    [window makeKeyAndVisible];
    dispatch_async(dispatch_get_main_queue(), ^{
        @autoreleasepool {
            // Zero-overhead check MUST run before any activation installs the lazy hook.
            checkZeroDefaultOverhead(window);
            checkConfigAndSanitization();
            checkSettingsUI(presenter);
            checkDiscoveryAndRuntimeBehavior(window);
            checkUntrackedViews();
            checkDiscardedBadge(YES);
            checkDiscardedBadge(NO);
            checkPills(window, NO);
            checkPills(window, YES);
            checkSetterSequenceTypographyRestore(window);
            checkAccessibilityRestore(window);
            checkPostActivationDefaultShortCircuit(window);
            printf("plan-label: %lu checks passed\n", (unsigned long)checks);
        }
        exit(0);
    });
}

@end

int main(int argc, char **argv) {
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, nil);
    }
}
