#import "Core/SGCore.h"
#import "Settings/SGModPage.h"
#import "Home.h"

static SGModRow *choiceRow(NSString *title, NSString *subtitle, SGHomeChoice choice) {
    return SGChoiceRow(title, subtitle, SGHomeChoiceKey(choice), SGHomeChoiceNames(choice),
                       SGHomeChoiceDefault(choice));
}

UIViewController *SGHomeGradientPage(void) {
    return [[SGModPage alloc] initWithTitle:SGL(@"settings.home.gradient.title", @"Gradient")
                                      intro:SGL(@"settings.home.gradient.intro", @"Turning it on or off applies after you restart Spotify.")
                                   sections:@[
        SGSection(SGL(@"settings.home.gradient.header", @"Gradient"), @[
            SGOptionRow(SGL(@"settings.home.gradient.show.title", @"Show"), nil, SGKeyHomeGradient),
            choiceRow(SGL(@"settings.home.gradient.color.title", @"Color"), nil, SGHomeChoiceTint),
            choiceRow(SGL(@"settings.home.gradient.strength.title", @"Strength"), nil, SGHomeChoiceStrength),
            choiceRow(SGL(@"settings.home.gradient.height.title", @"Height"), nil, SGHomeChoiceHeight),
        ]),
    ] footer:nil];
}

SGModSection *SGNativeLibrarySection(void) {
    return SGSection(SGL(@"settings.home.library.header", @"Library"), @[
            SGFlagRow(SGL(@"settings.home.library.denser_rows.title", @"Denser rows"), @"ios-feature-yourlibaryx.denser_rows_enabled"),
            SGFlagRow(SGL(@"settings.home.library.sort_playlists_recent.title", @"Sort playlists by recently updated"), @"ios-feature-yourlibaryx.recently_updated_playlists_sort_enabled"),
            SGFlagRow(SGL(@"settings.home.library.sort_artists_recent.title", @"Sort artists by recently updated"), @"ios-feature-yourlibaryx.recently_updated_artists_sort_enabled"),
            SGFlagRow(SGL(@"settings.home.library.recents.title", @"Recents"), @"ios-feature-yourlibaryx.recents_enabled"),
            SGFlagRow(SGL(@"settings.home.library.recents_sort_order.title", @"Recents sort order"), @"ios-feature-yourlibaryx.recents_sort_order_enabled"),
            SGFlagRow(SGL(@"settings.home.library.library_settings.title", @"Library settings"), @"ios-feature-yourlibaryx.library_settings_enabled"),
            SGFlagRow(SGL(@"settings.home.library.library_pro.title", @"Library Pro"), @"ios-feature-yourlibaryx.your_library_pro_enabled"),
    ]);
}

UIViewController *SGHomeSettingsPage(void) {
    // The row reads its own state out, so the section says which color is set without being opened.
    SGModRow *gradient = SGPageRow(SGL(@"settings.home.gradient.row.title", @"Gradient"), ^UIViewController *{ return SGHomeGradientPage(); });
    gradient.value = ^NSString *{
        if (!SGFlag(SGKeyHomeGradient, NO)) return SGL(@"common.off", @"Off");
        return SGHomeChoiceNames(SGHomeChoiceTint)[(NSUInteger)SGHomeChoiceValue(SGHomeChoiceTint)];
    };

    NSArray<SGModSection *> *sections = @[
        SGSection(SGL(@"settings.home.header", @"Home"), @[
            SGWithSymbol(gradient, @"rectangle.tophalf.inset.filled"),
            SGFlagRow(SGL(@"settings.home.pull_to_refresh.title", @"Pull to refresh"), @"ios-home-evopage-impl.pull_to_refresh_enabled"),
        ]),
        SGSection(SGL(@"settings.home.hide.header", @"Hide on Home"), @[
            SGHideRow(SGL(@"settings.home.hide.pills.title", @"Filter pills"), nil, SGHideHomePills),
            SGHideRow(SGL(@"settings.home.hide.shortcuts.title", @"Shortcuts grid"), nil, SGHideHomeShortcuts),
            SGHideRow(SGL(@"settings.home.hide.promo.title", @"Promo cards"), nil, SGHideHomePromo),
            SGHideRow(SGL(@"settings.home.hide.previews.title", @"Preview cards"), nil, SGHideHomePreviews),
        ]),
    ];
    return [[SGModPage alloc] initWithTitle:SGL(@"settings.main.home.title", @"Home") intro:SGRestartNote sections:sections footer:nil];
}
