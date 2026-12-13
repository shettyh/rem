# Integrated Android review · 13 Dec 2026, 16:42–16:49 IST

**No new visual regression identified in the paired states. Not a full accessibility sign-off.** The most consequential outstanding finding is a [clipped Done label after study](file:///Users/shetty/Documents/RemUX-f67cab9/review/completion-compact-light/compare.png) at 320dp and 1.5×. It reproduces on the old APK, even though the host visibility check passes. See limitations below.

I compared all 12 [baseline](baseline.md) phone pairs, the [pilot](pilot.md) empty dark pair and both Android viewport pairs with new frames from `f67cab964b14f39c7716dd084e034e4d315a0c01`. [Evidence directory](file:///Users/shetty/Documents/RemUX-f67cab9/) on the capture Mac: each phone comparison is **iOS → Android before → integrated Android**, scaled to equal height; `ios.png`, `android-before.png`, `android-after.png` alongside are originals. Adaptive comparisons are Android only. The after system inset is often taller; not all vertical displacement is app padding.

## Phone comparisons · 1× text, light unless marked

| State | Observed result |
|---|---|
| [First run](file:///Users/shetty/Documents/RemUX-f67cab9/first-run/empty-phone-light/compare.png) | The larger rounded Create label stands apart from Import, Skip and Sign in. Android keeps four choices, not iOS's two. Skip opened empty Today. |
| Today, empty [light](file:///Users/shetty/Documents/RemUX-f67cab9/today/empty-phone-light/compare.png) · [dark](file:///Users/shetty/Documents/RemUX-f67cab9/today/empty-phone-dark/compare.png) | Heading and explanation are easier to distinguish. Filled Create leads; outlined .apkg import remains legible. No calendar badge. |
| Today, seven due [light](file:///Users/shetty/Documents/RemUX-f67cab9/today/due-phone-light/compare.png) · [dark](file:///Users/shetty/Documents/RemUX-f67cab9/today/due-phone-dark/compare.png) | The title outweighs the date, the 7 clears the calendar, and the count and single Start review action lead the flat summary. Four rows still fit with more space between names. The dark bar keeps the selected label distinct. |
| [Decks](file:///Users/shetty/Documents/RemUX-f67cab9/decks/tree-phone-light/compare.png) | Roomier rows separate count, menu and chevron. Both library actions remain above the fold. [Collapse Systems, reopen, Rust overflow, Back, tap Rust](file:///Users/shetty/Documents/RemUX-f67cab9/drill.png) produced distinct results. |
| [Rust detail](file:///Users/shetty/Documents/RemUX-f67cab9/detail/rust-phone-light/compare.png) | Smaller gaps and flatter summary bring the third card's tags above the bar. Bolder questions separate them from previews. Custom Study and both filter rows remain; card order differs from iOS. |
| [Blank Rust card](file:///Users/shetty/Documents/RemUX-f67cab9/capture/rust-phone-light/compare.png) | Less shadow without merging front and back. [Card overflow, new card, focus](file:///Users/shetty/Documents/RemUX-f67cab9/tools.png): the focus outline and tool strip remain visible above the keyboard. No save in this run. |
| [Pin search](file:///Users/shetty/Documents/RemUX-f67cab9/search/pin-phone-light/compare.png) | One highlighted hit, filters and count still clear above the IME. [Edge Back](file:///Users/shetty/Documents/RemUX-f67cab9/back.png) dismissed capture IME, then blank editor to Rust; in Search it retained Pin and restored selected navigation. |
| [30D Stats](file:///Users/shetty/Documents/RemUX-f67cab9/stats/history-phone-light/compare.png) | Empty message still fits without taller panel. [7D selection](file:///Users/shetty/Documents/RemUX-f67cab9/insets.png) also worked. No evidence here about populated charts. |
| Review [question](file:///Users/shetty/Documents/RemUX-f67cab9/review/question-phone-light/compare.png) → [answer](file:///Users/shetty/Documents/RemUX-f67cab9/review/answer-phone-light/compare.png) | Same Rust lifetime prompt, 1/7. Stronger QUESTION then ANSWER and a taller reveal button. The question body remains darker than iOS after reveal. Intervals still 1m, 6m, 10m, 2mo in order. |
| [Local Settings](file:///Users/shetty/Documents/RemUX-f67cab9/settings/local-phone-light/compare.png) | Full theme and card-size labels still fit. [Provider failure](file:///Users/shetty/Documents/RemUX-f67cab9/settled.png) after checking is unchanged on Android, unlike iOS; no account equivalence claimed. Edge Back returned to Today. |

## Adaptive and live checks

- **320×640dp, 1.5×:** [First run during scroll](file:///Users/shetty/Documents/RemUX-f67cab9/first.png) keeps all four actions visible; Import wraps. [Today](file:///Users/shetty/Documents/RemUX-f67cab9/today/due-compact-light/compare.png) keeps Start review visible but parent metadata still ellipsizes. [Decks and Rust detail](file:///Users/shetty/Documents/RemUX-f67cab9/compact-library.png): counts wrap, study moves below, Cardiology and both library actions are reachable by scrolling. Detail stacks its actions; filters continue below the fold and snippets truncate. [UI Automator dump](file:///Users/shetty/Documents/RemUX-f67cab9/decks.xml) shows separate Collapse Systems, Study 3 due in Systems and Deck options for Systems descriptions with 126px or larger bounds on both axes (48dp at 420dpi). This samples semantics, not every hit area or TalkBack traversal.
- [Compact review, light and dark](file:///Users/shetty/Documents/RemUX-f67cab9/scaled.png): 2×2 grades and intervals fit, at the cost of scrolling for the answer end. [Scroll, Good, Undo](file:///Users/shetty/Documents/RemUX-f67cab9/compact-review.png) reached the tags, advanced to 2/8, then restored the lifetime question at 1/7 with feedback above Show Answer. Edge Back returned to Today.
- **800dp, 1×:** [Today](file:///Users/shetty/Documents/RemUX-f67cab9/today/due-wide-light/compare.png) keeps review beside the total. [Rail Decks → Today](file:///Users/shetty/Documents/RemUX-f67cab9/wider.png) changed selection, Settings stayed at the foot. [Wide review → compact](file:///Users/shetty/Documents/RemUX-f67cab9/start.png) retained the same 1/7 card. [Caught up and separate 14-card stress run](file:///Users/shetty/Documents/RemUX-f67cab9/badges.png): zero hides the count; two digits clear the glyph on bar and rail, selected and unselected.

## Still open

- **Study owner:** seven Easy grades at compact 1.5× → [completion before / after](file:///Users/shetty/Documents/RemUX-f67cab9/review/completion-compact-light/compare.png). Reviewed breaks mid-word, 100% splits and Done loses its lower half. Two swipes did not reveal more. Tapping the visible portion returned to caught-up Today. Same fixture and pass rate on both; elapsed time 25s vs 26s. Flagged for separate approval and matching iOS evidence, not changed here.
- The [pilot's warm Create issue](file:///Users/shetty/Documents/RemUX-a5ca-redesign/today/warm-phone-light/compare.png) remains outside presentation scope; not retested here. As in the pilot, one early Start review tap just after switching tabs stayed on Today; retry after settling worked. No transition-timing diagnosis or motion sign-off.
- No signed-in flows, destructive import, unmatched sheets, saved edit, media, occlusion, populated chart comparison, RTL, TalkBack or exhaustive font/viewport sweep. No exclusions from the original paired inventory. No approval inferred for changes to unpaired states.

## Provenance and reproduction

Before: `c9e4a24ae0f13bdfc6c594966b4bc2ff3511c760` both platforms, except empty dark Android `a5ca0819d3e7`. Reused original iPhone 17 iOS 27.0 1206×2622 @3× references and Android frames, not new iOS renders. New disposable Pixel 7 Android 17 API 37 arm64, 1080×2400 420dpi, system theme, gesture mode 2, medium card text. Same synthetic iOS snapshot (SHA-256 `640130b75fb3a6f03ccf693931f1b78bf295303724a7d5d8b4045ac7eb83fb01`), Systems/Rust 3 and Medicine/Cardiology 4 new, no history. First run and skipped empty captured before loading it. No personal account. Integrated APK SHA-256 `4961b2a113fc759713c9d5b405b1ab07b046aec3a0b0320e961c59a3f46dbfed`.

[Build log](file:///Users/shetty/Documents/RemUX-f67cab9/build.log) · [JVM results](file:///Users/shetty/Documents/RemUX-f67cab9/testDebugUnitTest/index.html) 193 tests, zero failures/errors/skips · [lint](file:///Users/shetty/Documents/RemUX-f67cab9/lint-results-debug.html) 0 errors, 83 warnings, 7 informational · [compile](file:///Users/shetty/Documents/RemUX-f67cab9/compile.log) passed. `git diff --stat c9e4a24 HEAD` showed Android presentation, tests and reports only; reused matching generated bindings and ignored debug JNI. From `android/`, [device helpers](file:///Users/shetty/Documents/RemUX-f67cab9/device.sh) wrap `adb -s emulator-5586`, `run-as`, taps, left-edge swipe, `exec-out screencap -p` and [strip assembly](file:///Users/shetty/Documents/RemUX-f67cab9/strip.swift). Key commands, allowing boot and UI settling between steps:

```sh
source ~/Documents/RemUX-f67cab9/device.sh
diff -qr core-ffi/src/main/generated ~/work/rem/android/core-ffi/src/main/generated
cp -R ~/work/rem/android/core-ffi/src/main/jniLibs core-ffi/src/main/
./gradlew :app:compileDebugKotlin :app:assembleDebug :app:testDebugUnitTest :app:lintDebug --continue
./gradlew :app:compileDebugKotlin
echo no | "$ANDROID_HOME/cmdline-tools/latest/bin/avdmanager" create avd -n RemFinal_f67cab9 -k 'system-images;android-37.0;google_apis_playstore;arm64-v8a' -d pixel_7
"$ANDROID_HOME/emulator/emulator" -avd RemFinal_f67cab9 -no-window -no-audio -no-snapshot -port 5586 &
s settings put secure show_ime_with_hard_keyboard 1
a install app/build/outputs/apk/debug/app-debug.apk
start; cap first-run empty-phone-light; compact; s input swipe 442 800 442 130 420
phone; tap 430 2155; cap today empty-phone-light
s cmd uimode night yes; sleep 1.4; cap today empty-phone-dark; s cmd uimode night no
fixture original $B/fixture.sqlite; start; cap today due-phone-light
s cmd uimode night yes; sleep 1.4; cap today due-phone-dark; s cmd uimode night no
# Settings, Decks and editor
tap 980 212; cap settings local-phone-light; sleep 2; cap settings settled-phone-light; gesture
tap 404 2200; cap decks tree-phone-light; tap 110 420; tap 110 420; tap 865 609; back
tap 350 610; cap detail rust-phone-light; tap 930 1340; back; tap 870 222; cap capture rust-phone-light
tap 340 640; gesture; gesture; gesture; tap 677 2190; cap stats history-phone-light
tap 950 2200; tap 210 423; for k in P i n; do s input text $k; sleep .23; done
sleep 1; cap search pin-phone-light; gesture; tap 670 2200; tap 220 372; tap 130 2200
# From any other ungraded 1/7, lifetime retries until matching question, then reveals.
tap 510 830; lifetime; compact; cap review answer-compact-light
s cmd uimode night yes; sleep 1.4; cap review answer-compact-dark; s cmd uimode night no
s input swipe 450 1010 450 300 430; tap 211 1420; tap 770 179; back; tap 648 177
gesture; cap today due-compact-light; tap 315 1480; cap decks tree-compact-light
s uiautomator dump /sdcard/rem.xml; a exec-out cat /sdcard/rem.xml >$D/decks.xml
# After scrolling Decks, opening Rust and returning to Today:
wide; cap today due-wide-light; tap 104 490; tap 104 240; sleep 1; tap 1820 640; compact
for i in {1..7}; do tap 422 1450; sleep .3; tap 603 1440; sleep .4; done
cap review completion-compact-light; tap 406 1420
fixture graded ~/Documents/RemUX-e8a100979bca/14.sqlite; start; T=$D/today
pair fourteen compact; phone; pair fourteen phone; wide; pair fourteen wide; phone
# Supplemental comparison only: original debug APK from baseline checkout.
fixture fourteen $B/fixture.sqlite; a install -r ~/work/rem/android/app/build/outputs/apk/debug/app-debug.apk
compact; start; tap 430 786 # repeat Show Answer → Easy at 679 1450 seven times
T=$D/review; shot completion-compact-light android-before; phone; a emu kill
```
