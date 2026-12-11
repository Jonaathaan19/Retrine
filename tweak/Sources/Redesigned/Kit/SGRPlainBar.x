#import "Core/SGCore.h"
#import "Redesigned/Pages/Pages.h"
#import "Settings/SGModPage.h"
#import "Shared/WireGuard/SGWGABI.h"
#import <objc/message.h>

static NSArray<Class> *pages;

BOOL SGRProfileVisibilityPage(UIViewController *page) {
    SEL selector = NSSelectorFromString(@"URI");
    Method method = class_getInstanceMethod(object_getClass(page), selector);
    if (!SGWGMethodMatches(method, "@", @[])) return NO;
    id uri = ((id (*)(id, SEL))objc_msgSend)(page, selector);
    return [uri isKindOfClass:NSURL.class] && [[uri absoluteString] isEqual:@"spotify:internal:playlists:edit-profile-visibility"];
}

BOOL SGRPageWantsBar(UIViewController *page) {
    if (!page) return NO;
    if ([page isKindOfClass:SGPage.class])
        return [page.navigationController isKindOfClass:NSClassFromString(@"SPNavigationController")] &&
            ([page isKindOfClass:SGModPage.class] || SGUseLegacyGlass());
    for (Class cls in pages) if ([page isKindOfClass:cls]) return YES;
    if (SGRProfileVisibilityPage(page)) return YES;
    if ([page isKindOfClass:UINavigationController.class]) return SGRPageWantsBar(((UINavigationController *)page).topViewController);
    if ([page isKindOfClass:UITabBarController.class]) return SGRPageWantsBar(((UITabBarController *)page).selectedViewController);
    Class profileList = NSClassFromString(@"Profile_CommonImpl.ProfileListView");
    for (UIView *v in page.viewIfLoaded.subviews) if ([v isKindOfClass:profileList]) return YES;
    for (UIViewController *child in page.childViewControllers)
        if (child.viewIfLoaded.superview && !child.viewIfLoaded.hidden && SGRPageWantsBar(child)) return YES;
    return NO;
}

%ctor {
    if (!SGRedesignedUI()) return;
    if (!SGBelowiOS26()) return;
    NSMutableArray *resolved = [NSMutableArray array];
    Class artist = NSClassFromString(@"SongDNAPages_ArtistsDNAPageImpl.ArtistsDNAViewController");
    if (artist && SGUseLegacyGlass()) [resolved addObject:artist];
    for (NSString *name in @[
        @"Recents_RecentsPageImpl.RecentsViewController", @"YourUpdates_CommonImpl.NotificationCenterViewController",
        @"LiveEvents_ArtistLiveEventsPageImpl.ArtistLiveEventsPageViewController", @"Blend_BlendInvitationImpl.BIViewController",
        @"SPTMadeForYouHubViewController", @"SPTYourLibraryPodcastNewEpisodesViewController",
        @"SPTEqualizerViewController", @"SPTWebViewControllerImplementation", @"SPTArtistAboutViewController",
        @"ShowPage_ShowSearchPageImpl.ShowSearchViewController", @"Settings_PlatformImpl.SettingsListViewController",
        @"TheStage_VtecImpl.VtecContainerController", @"Browse_GenrePageImpl.GenrePageViewController",
        @"Creator_ReleasesPageImpl.ReleasesViewController", @"Campfire_ChatPageImpl.ChatPageViewController",
        @"Campfire_ChatMemberPageImpl.ChatMemberViewController", @"Campfire_ChatDetailsPageImpl.ChatDetailsViewController",
        @"AccountSwitching_AccountPickerImpl.AccountPickerViewController", @"AdsPlatform_AdsInAppBrowserImpl.AdsInAppBrowserViewController",
        @"GenAlphaAccountCreation_KidAccountCreationAgeVerificationPageImpl.KidAccountCreationAgeVerificationViewController",
        @"AssistedCuration_SearchImpl.AssistedCurationSearchContainerViewController",
        @"PlaylistEditing_EditPlaylistImpl.EditItemsViewController", @"Profile_CommonImpl.EditProfileViewController",
        @"LiveEvents_GalleryPageImpl.GalleryPageViewController", @"LiveEvents_LiveEventsPageImpl.LiveEventsPageViewController",
        @"Campfire_SharePageImpl.ChatSharePageViewController", @"SongDNA_ArtistsDNAPageImpl.BlendViewController",
        @"SongDNA_ArtistsDNAPageImpl.ArtistsDNAViewController", @"AllBoarding_AllBoardingPlatformImpl.ContentPickerViewController",
        @"PlaylistMixing_MixingUIImpl.MixingEditViewController", @"PlaylistCuration_CoverArtSnakeImpl.SnakeViewController",
        @"_TtC32HighlightsStats_UserTimelineImpl26UserTimelineViewController", @"_TtC36HighlightsStats_StatsDetailsPageImpl26StatsDetailsViewController",
        @"_TtC37EntitySegments_EntitySegmentsPageImpl28EntitySegmentsViewController", @"_TtC42SubscriptionManagement_YourPremiumPageImpl25YourPremiumViewController",
        @"_TtC43SubscriptionManagement_PlanOverviewPageImpl26PlanOverviewViewController", @"_TtC28SongDNAPages_SongDNAPageImpl21SongDNAViewController",
        @"_TtC28Campfire_RecentChatsPageImpl25RecentChatsViewController", @"_TtC27Profile_FriendsListPageImpl25FriendsListViewController",
        @"_TtC31HighlightsStats_SummaryPageImpl21SummaryViewController", @"_TtC40HighlightsStats_HighlightDetailsPageImpl30HighlightDetailsViewController",
        @"_TtC23Settings_SearchPageImpl24SearchPageViewController", @"_TtC28YourLibrary_YourLibraryXImpl36YourLibraryOfflineSyncViewController",
        @"Lyrics_ReportPageImpl.LyricsReportViewController", @"Profile_CompletionImpl.ProfileCompletionViewController",
        @"AutoDownload_CommonImpl.AutoDownloadSettingsViewController", @"Martini_HistoryPageImpl.HistoryViewController",
        @"Profile_BlockedListImpl.BlockedListViewController", @"Profile_EditBioPageImpl.EditBioViewController",
        @"Fitness_SettingsPageImpl.SettingsViewController", @"Martini_AiDisclosurePageImpl.AiDisclosureViewController",
        @"Language_LanguageSettingsImpl.LanguageSettingsViewController", @"Language_LanguageSettingsImpl.MusicLanguageSettingsViewController",
        @"Endless_DJSubmitFeedbackPageImpl.DJSubmitFeedbackViewController", @"Profile_EditSocialHandlePageImpl.EditSocialHandleViewController",
        @"AIPlaylist_ReportAProblemPageImpl.ReportAProblemViewController", @"Endless_DJSettingsLanguagePageImpl.DJSLLanguageSelectionViewController",
        @"Endless_DJSettingsLanguagePageImpl.DJSCCommentarySelectionViewController", @"Endless_DJSettingsLanguagePageImpl.DJSLV2LanguageSelectionViewController",
        @"RemoteDownloads_RemoteDownloadsUIImpl.RemoteDownloadsDevicesViewController", @"ListeningActivity_GroupDetailsPageImpl.GroupDetailsViewController",
        @"SubscriptionManagement_BillingPageImpl.BillingViewController", @"CollectionEpisodes_EpisodesSettingsImpl.YESPageViewController",
        @"CollectionEpisodes_EpisodesSettingsImpl.YESOptionsPageViewController", @"CollectionEpisodes_EpisodesSettingsImpl.YESAutoDownloadLimitOptionsViewController",
        @"ListeningActivity_AudienceSettingPageImpl.AudienceSettingViewController", @"Notifications_NotificationPreferencesImpl.PreferencesIndexViewController",
        @"Notifications_NotificationPreferencesImpl.PreferencesDetailViewController", @"Notifications_NotificationPreferencesImpl.LanguagePreferenceViewController",
        @"SubscriptionManagement_PlanDetailsPageImpl.PlanDetailsViewController", @"SubscriptionManagement_YourPremiumPageImpl.ShowValueYourPremiumViewController",
        @"SubscriptionManagement_RemoveMemberPageImpl.RemoveMemberViewController", @"LegalInformation_BusinessInformationPageImpl.BusinessInformationViewController",
        @"SubscriptionManagement_MemberDetailsPageImpl.MemberDetailsViewController", @"SubscriptionManagement_VideoSettingsPageImpl.VideoSettingsViewController",
        @"SubscriptionManagement_AvailablePlansPageImpl.AvailablePlansViewController", @"SubscriptionManagement_AddOnManagementPageImpl.AddOnManagementViewController",
        @"Notifications_PodcastNewEpisodeNotificationImpl.NewEpisodeNotificationSettingsViewController",
        @"SubscriptionManagement_PlanMemberInvitationImpl.PlanMemberInvitationViewController",
        @"SubscriptionManagement_PlanMemberInvitationImpl.PlanMemberInvitationV2ViewController",
        @"ListeningActivity_GroupAudienceSelectionPageImpl.GroupAudienceSelectionViewController",
        @"SubscriptionManagement_AddChildPlanMemberPageImpl.AddChildPlanMemberViewController",
        @"SubscriptionManagement_AddOnConsiderationPageImpl.AddOnConsiderationViewController",
        @"ListeningActivity_ListeningActivityDetailsPageImpl.ListeningActivityDetailsViewController",
        @"SubscriptionManagement_DenominationSelectionPageImpl.DenominationSelectionViewController",
        @"SubscriptionManagement_AudiobookConsiderationPageImpl.AudiobookConsiderationViewController",
        @"SubscriptionManagement_MemberDetailsUpdateNamePageImpl.MemberDetailsUpdateNameViewController",
        @"SubscriptionManagement_MemberDetailsUpdateBirthdayPageImpl.MemberDetailsUpdateBirthdayViewController",
        @"SubscriptionManagement_RegularMemberSubAccountDetailsPageImpl.RegularMemberSubAccountDetailsViewController"
    ]) {
        Class cls = NSClassFromString(name);
        if (cls) [resolved addObject:cls];
    }
    pages = resolved.copy;
}
