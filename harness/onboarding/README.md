# Onboarding harness

The welcome tour (`App/Onboarding/Tour.m`) and the What's new sheet (`WhatsNew.m`) on the simulator, over a
plain screen standing in for Home. `build.sh` writes CHANGELOG.md's section for the version it builds
(0.20.0 by default, upstream's sections allowed) into the generated notes header, so the sheet has lines;
the tweak's next make writes its own version's back.

    ./build.sh [version]
    xcrun simctl install <udid> build/OnboardingHarness.app
    xcrun simctl launch <udid> com.retrine.onboardingharness [tour | old | whatsnew | environment] [pick]

`tour` is a first launch on iOS 26 and up: the logo lands, then the page comes in with Redesigned picked.
`old` fakes an OS below 26: Legacy picked, the redesign card untested. `pick` taps the other card three
seconds in, which shows the note under the cards: what Legacy goes without, or below 26 what the redesign
risks. `whatsnew` puts the sheet up instead. `environment` loads a stand-in `EeveeSpotify.dylib` from the
app and runs the install check, which finds it and the harness's own version (1.0, not Spotify's) and says
both in one alert about five seconds in.

`sh harness/onboarding/sponsorblock-check.sh` builds into a temporary directory and runs
the environment check and the English/Korean SponsorBlock screens on its own simulator.
With the normal IPA plist, the check expects no rows for the supported versions (9.1.90, 9.2.0, 9.2.2, 9.2.4)
or the likely-working 9.2.6. For 9.1.78, 9.1.88 and 1.0, the only warning lists the four supported versions.
It renders the settings and category rows, checks the welcome switch layout and default,
and finishes the tour to verify the opt-in is persisted separately from Premium.
