# Android visual baseline — 13 Dec 2026, before UI edits

**Decision requested:** start with Today and navigation only, leaving unmatched surfaces untouched, or expand paired coverage first? In particular, Android’s signed-out provider check failed while iOS displayed its normal sign-in choices. Do not tune sync UI against that mismatch. No UI changes made.

`git rev-parse HEAD origin/android` agreed at `c9e4a24ae0f13bdfc6c594966b4bc2ff3511c760` (both apps). `main`, `origin/main` and `git merge-base HEAD main` agreed at `832d98bae1a38ef2ddbd8f3c44c2171917184856`. `git diff --shortstat main...HEAD`: 222 files, +64,042/−233; under `android/`: 173 files, +57,066. Reviewed the added `RemNavHost.kt` routes and feature inventory, not the historical audit as a baseline. The iOS diff adds Google Play billing copy/display name only, irrelevant to local study.

## Paired observations

[Local artifact root](file:///Users/shetty/Documents/RemUX-c9e4a24/) outside Git. Each pair links to a reduced side-by-side of the **actual** screenshots (iOS left, Android right); adjacent `ios.png` and `android-before.png` are the originals. All phone/light unless specified. P1 = test in pilot, P2 = later targeted comparison, keep = no independent redesign justified. Verification below is proposed, not a claim of after results.

| Journey and state | Observed difference | Android direction and verification |
|---|---|---|
| [First run](file:///Users/shetty/Documents/RemUX-c9e4a24/first-run/empty-phone-light/pair.png) | Android presents four paths versus two, but creation is already the only filled action. Feature descriptions sit closer together. | Keep all paths and native icons. Check wrapping and scrolling at large text before adjusting spacing. |
| Today [seven due](file:///Users/shetty/Documents/RemUX-c9e4a24/today/due-phone-light/pair.png) · [dark](file:///Users/shetty/Documents/RemUX-c9e4a24/today/due-phone-dark/pair.png) | Both lead with a clear count and Start review. Android’s title barely outweighs the date, and its section label, deck names and counts read closer in size. Four rows end around 60% down the screen versus 82% on iOS. The 7 badge overlaps the calendar more tightly on Android. | **P1** Strengthen title and deck-name hierarchy, give rows a little more breathing room, offset the badge from the glyph. Keep the short Material toolbar, warm paper, filled CTA and native bar rather than copying a floating tab strip. Compare again at both themes; count, CTA and expanded branches must remain easy to scan. |
| [Today, zero decks](file:///Users/shetty/Documents/RemUX-c9e4a24/today/empty-phone-light/pair.png) | Android’s secondary outline distinguishes import from creation without the second colored fill. Body text is notably smaller. | **P1** Check slightly larger explanatory copy with the title pilot. Preserve outlined import and actual supported formats. Verify both actions and Back. |
| [Decks, expanded](file:///Users/shetty/Documents/RemUX-c9e4a24/decks/tree-phone-light/pair.png) | Android fits badge, overflow and chevron into the trailing cluster. Parent and leaf text are tighter than iOS; hierarchy is still apparent. | **P2** Reuse only proven row rhythm; separate overflow from disclosure visually without shrinking targets. Test expand, row tap, menu and selection independently. |
| [Rust detail](file:///Users/shetty/Documents/RemUX-c9e4a24/detail/rust-phone-light/pair.png) | Android repeats Rust in toolbar and summary, has two filter rows and answer previews. Last row metadata falls below the fold; iOS shows all three. Same cards, different order. | **P2** Reduce redundant vertical gaps around breadcrumb and filters; distinguish question from preview. Keep Custom Study secondary, all filters and previews. Verify scroll to last tags, IME and menu. |
| [Search, Pin + keyboard](file:///Users/shetty/Documents/RemUX-c9e4a24/search/pin-phone-light/pair.png) | Android retains filters, a clear focus ring and result count above the hit. Both highlight Pin and fit the single result. | Keep. Check a long result list and keyboard dismissal before changing density. |
| [Stats, 30D no reviews](file:///Users/shetty/Documents/RemUX-c9e4a24/stats/history-phone-light/pair.png) | Same period and empty message. Android uses a shorter panel and darker supporting copy; no clipping. | Keep. Verify period switching; no chart changes based on an empty panel. |
| Review [question](file:///Users/shetty/Documents/RemUX-c9e4a24/review/question-phone-light/pair.png) → [answer](file:///Users/shetty/Documents/RemUX-c9e4a24/review/answer-phone-light/pair.png) | Same lifetime question, 1/7. Android’s question is lighter before reveal; afterward it competes with the answer. Both show identical four grade intervals. | **P2** Explore a stronger prompt and quieter, still legible recalled question through surrounding hierarchy only. Preserve renderer, text-size setting and grade controls. Check reveal, grade and undo on device. |
| [Capture/editor, blank Rust card](file:///Users/shetty/Documents/RemUX-c9e4a24/capture/rust-phone-light/pair.png) | Android uses separate outlined fields, a deck selector row and always-visible formatting tools. iOS groups the fields and puts deck selection in the sheet header. | **P2** Test lighter separation between front and back, not removal of tools. Verify focus, IME, preview, Save and discard before extending to edit mode. |
| [Settings, local](file:///Users/shetty/Documents/RemUX-c9e4a24/settings/local-phone-light/pair.png) · [Android settled error](file:///Users/shetty/Documents/RemUX-c9e4a24/settings/local-phone-light/android-error.png) | Android leads with two full-width appearance selectors; iOS uses compact inline controls after Cloud Sync. Android was checking providers, then showed an error; not equivalent sync states. | Keep full labels and touch space. Defer account comparison until equivalent provider responses; no error suppression. |

### Pilot boundaries

[320dp, 1.5× text](file:///Users/shetty/Documents/RemUX-c9e4a24/today/due-compact-light/android-before.png) already truncates parent metadata and wraps the day summary. Prioritize wrapping over a blanket increase in padding. [800dp rail](file:///Users/shetty/Documents/RemUX-c9e4a24/today/due-wide-light/android-before.png) already separates Settings and keeps review beside the total. Keep 600dp switch, 760/380dp caps, 48dp targets and scroll. Verify zero/one/multiple digit badges, tab restoration, back, insets and TalkBack. Static pairs do not establish animation quality: iOS UI tests disable animations. No motion change proposed without live transition review.

First run → skip/create/import/sign-in; Today → study, capture, detail or Settings; Decks → nested detail → study/add/edit; Search → deck or edit; Stats → filters; Review → reveal/grade/undo/edit. Not paired: deck creation/options/custom study sheets, provenance and lightbox, import/export pickers and confirmations, image occlusion, saved-card editing, populated Stats, search no hits, empty library tabs, caught-up/completed study, retry and account dialogs. Keep these unchanged pending separate approval and matching captures; no destructive imports or personal accounts. Dark and adaptive checks here cover the pilot, not every flow.

## Capture and reproduction

Apple silicon Darwin 25.6, Xcode 27.2. Disposable iPhone 17 iOS 27.0 (24A434), 1206×2622 @3×; Pixel 7 AVD Android 17 API 37.0 arm64, 1080×2400 420dpi (2.625×), font scale 1.0. Default app typography, system light except named dark pair. Locale date order, system keyboards and platform-specific sign-in options differ. Devices shut down after capture. Commands from `android/` (use fresh device IDs and free port for a new run):

```sh
export ANDROID_HOME=$HOME/Library/Android/sdk JAVA_HOME=/opt/homebrew/opt/openjdk@21
bash ../tools/build-android-jni.sh --debug --abis arm64-v8a
./gradlew :app:compileDebugKotlin :app:assembleDebug
bash ../tools/build-ios-xcframework.sh --debug --sim-only
i=$(xcrun simctl create RemCompare_c9e4a24 'iPhone 17' com.apple.CoreSimulator.SimRuntime.iOS-27-0)
xcrun simctl boot "$i"
xcodebuild -project ../ios/Rem.xcodeproj -scheme RemApp -destination "id=$i" -derivedDataPath "$PWD/build/ios" build-for-testing
xcrun simctl install "$i" build/ios/Build/Products/Debug-iphonesimulator/rem.app
xcrun simctl launch "$i" com.shettyh.rem
echo no | "$ANDROID_HOME/cmdline-tools/latest/bin/avdmanager" create avd -n RemCompare_c9e4a24 -k 'system-images;android-37.0;google_apis_playstore;arm64-v8a' -d pixel_7
"$ANDROID_HOME/emulator/emulator" -avd RemCompare_c9e4a24 -no-window -no-audio -no-snapshot -port 5594 &
a(){ "$ANDROID_HOME/platform-tools/adb" -s emulator-5594 "$@"; }
# Once booted:
a install app/build/outputs/apk/debug/app-debug.apk
a shell am start -n com.shettyh.rem.debug/com.shettyh.rem.MainActivity
```

Capture first run before interaction. Android Skip to Today, iOS `--uitesting --empty-db` for empty. For populated Today terminate the simulator app then `xcrun simctl launch "$i" com.shettyh.rem --uitesting --seed-fixture`. `RemApp.swift` creates Systems → Rust (3), Medicine → Cardiology (4), all new and due, no review history. Used `sqlite3 "$db" ".backup '$HOME/Documents/RemUX-c9e4a24/fixture.sqlite'"` on that fresh simulator’s `tmp/rem-uitest-*/collection.sqlite3` under `xcrun simctl get_app_container "$i" com.shettyh.rem data`. On **fresh disposable debug install only**, after Skip, retained the empty database directory and loaded this exact snapshot:

```sh
a shell am force-stop com.shettyh.rem.debug
a shell 'run-as com.shettyh.rem.debug sh -c "mv files/rem files/original && mkdir files/rem && cat > files/rem/rem.sqlite"' < "$HOME/Documents/RemUX-c9e4a24/fixture.sqlite"
a shell am start -n com.shettyh.rem.debug/com.shettyh.rem.MainActivity
xcodebuild test-without-building -xctestrun build/ios/Build/Products/*.xctestrun -destination "id=$i" -parallel-testing-enabled NO \
  -only-testing:RemAppUITests/RemAppUITests/testSearchFocusAndResults \
  -only-testing:RemAppUITests/RemAppUITests/testIPadSplitViewAndDeckDetailNoClipping \
  -only-testing:RemAppUITests/RemAppUITests/testSettingsAuthButtonWidthAndStatsRender \
  -only-testing:RemAppUITests/RemAppUITests/testStudyGradeAndUndoSucceeds \
  -only-testing:RemAppUITests/UXSweepUITests/testQuickCaptureCreateAndEditCardFlow -resultBundlePath build/compare.xcresult
```

During these tests sampled `xcrun simctl io "$i" screenshot "$frame.png"` repeatedly, selecting stable frames; repeated Search and Review individually. Each iOS launch regenerates IDs and timestamps. Android used `a shell input tap X Y`, `a shell input text Pin`, Back and `a exec-out screencap -p > "$state/android-before.png"`. Re-enter ungraded all-deck review until the same randomized first card appears. For dark Today use `xcrun simctl ui "$i" appearance dark` and `a shell cmd uimode night yes`; restore light/no. Compact `a shell wm size 840x1680` and `a shell settings put system font_scale 1.5`; wide 2100x2400 at 1.0; `a shell wm size reset` afterward. Inspect the actual counts on later dates; recreate the same-day fixture if necessary.

Debug JNI, APK, Xcode build-for-testing, selected iOS tests and final `./gradlew :app:compileDebugKotlin` passed. These are capture prerequisites, not visual sign-off. JVM suite, lint and integrated after captures remain for final verification.
