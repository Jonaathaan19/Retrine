#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRSurface.h"

%ctor {
    if (!SGRedesignedUI()) return;
    if (!SGBelowiOS26()) return;
    SEL layout = @selector(viewDidLayoutSubviews);
    for (NSString *name in @[@"_TtC30PlaybackControl_SleepTimerImpl21OptionsViewController",
            @"_TtC20Connect_VolumeUXImpl25BottomSheetViewController", @"_TtC32Artist_ArtistAttributionPageImpl42ArtistAttributionBottomSheetViewController",
            @"_TtC46MusicPlaybackSpeed_SpeedControlBottomSheetImpl37SpeedControlBottomSheetViewController",
            @"_TtC34NowPlaying_ContextMenuSettingsImpl27AudioSettingsViewController", @"_TtC34NowPlaying_ContextMenuSettingsImpl27VideoSettingsViewController",
            @"_TtC32EpisodeChapters_ChaptersListImpl30ChaptersListViewControllerImpl", @"_TtC37Audiobook_ChaptersBottomSheetPageImpl33ChaptersBottomSheetViewController",
            @"_TtC20Lyrics_SelectionImpl26LyricsPickerViewController", @"_TtC29Lyrics_LanguagePickerPageImpl39TranslationLanguagePickerViewController",
            @"_TtC41Reporting_ReportActionContextMenuItemImpl29ReportSheetPageViewController", @"_TtC26NavigationUI_InfoSheetImpl23InfoSheetViewController",
            @"_TtC33AlignedCuration_FirstSavePageImpl28FirstSaveSheetViewController", @"_TtC39Collection_SnoozeRecommendationPageImpl34SnoozeRecommendationViewController",
            @"_TtC29MarkAsPlayed_MarkAsPlayedImpl26MarkAsPlayedViewController", @"_TtC46PlaylistCollaboration_PlaylistInviteDialogImpl34PlaylistInviteDialogViewController",
            @"_TtC33Betamax_AudioLanguageSelectorImpl35AudioLanguageSelectorViewController", @"_TtC21Betamax_SubtitlesImpl32SubtitlesSelectionViewController",
            @"_TtC24ContextMenu_InternalImpl25ContextMenuViewController", @"Connect_ContextMenuPageImpl.ContextMenuViewController",
            @"SPTSortingFilteringPickerViewController",
            @"PodcastPlaybackSpeed_UIImpl.PlaybackSpeedViewController", @"Transcript_ReadAlongImpl.ReportReadAlongViewController",
            @"Ratings_CommonImpl.RatingsAndReviewsRatePodcastViewController"]) {
        Class cls = NSClassFromString(name);
        if (![cls isSubclassOfClass:UIViewController.class]) continue;
        Method method = class_getInstanceMethod(cls, layout);
        IMP original = method_getImplementation(method);
        IMP dressed = imp_implementationWithBlock(^(UIViewController *controller) {
            ((void (*)(id, SEL))original)(controller, layout);
            SGRSheetSurface(controller);
        });
        class_replaceMethod(cls, layout, dressed, method_getTypeEncoding(method));
    }
}
