# Today and navigation — option 2

After reviewing `e8a100979bca`, the user superseded verification-only with approval to redesign Today and navigation, not to accept the collision or expand rollout. `git diff 4896acb87b7b 8e70a91d3309 -- app/src ux` showed superseded notes only; nothing reapplied. Starting tree `a5ca0819d3e7` has the same app sources as `e8a100979bca`: 24sp Today, 14sp empty copy, 4dp badge offset and a zero-deck callback test relative to [baseline](baseline.md).

## Pre-edit comparison and plan · P1

Inspected [light](file:///Users/shetty/Documents/RemUX-e8a100979bca/today/due-phone-light/compare.png), [dark](file:///Users/shetty/Documents/RemUX-e8a100979bca/today/due-phone-dark/compare.png), [badge](file:///Users/shetty/Documents/RemUX-e8a100979bca/badge.png), [empty light](file:///Users/shetty/Documents/RemUX-e8a100979bca/today/empty-phone-light/compare.png) and the new empty dark pair ([iOS](file:///Users/shetty/Documents/RemUX-a5ca-redesign/today/empty-phone-dark/ios.png), [Android](file:///Users/shetty/Documents/RemUX-a5ca-redesign/today/empty-phone-dark/android-before.png)). In both themes the 7 obscures the calendar corner; four rows end much earlier than iOS and the title barely separates from the date. Empty Android already distinguishes Import well but its heading and primary action are small. Plan: keep Material toolbar and navigation, strengthen title, soften status, flatten the review surface, increase emphasis on count and rounded primary actions, space existing deck rows, and lay out badge beside rather than over the calendar. Keep compact spacing where large text already wraps. Verify live before any expansion.

## Device results · 13 Dec 2026, 13:20–13:26 IST

**Approved.** The user reviewed these redesigned populated, empty, light, dark and adaptive captures and replied “looks good”. This approves `06a8d71d90d5`, not the earlier badge-offset trial. Phone strips are **iOS / Android before / redesigned**. The original pairs are `c9e4a24ae0f1`; empty dark was missing, so I captured iOS from the baseline simulator and Android from the integrated `a5ca0819d3e7` build before editing. Adaptive strips are Android before / redesigned. Each strip has unscaled originals beside it in the [new capture directory](file:///Users/shetty/Documents/RemUX-a5ca-redesign/today/). The images are real frames scaled to equal height, not renders.

| Screen | Observation and change |
|---|---|
| [Seven due · light](file:///Users/shetty/Documents/RemUX-a5ca-redesign/today/due-phone-light/compare.png) | 32sp Today and a muted date now read as title and context, not two similar headings. The 48sp count leads a flat card with its existing hairline, no elevation, and a rounded 54dp-minimum Start review. At normal size the existing rows now have a 72dp minimum and groups have 24dp gaps. Four rows end near 77% of the screen vs about 60% before and 82% on iOS. Some light-mode vertical movement is system inset variation. |
| [Seven due · dark](file:///Users/shetty/Documents/RemUX-a5ca-redesign/today/due-phone-dark/compare.png) | Same spacing gain without a bright outline. The selected label is bolder and the lighter lavender calendar remains distinct from the indigo 7 [in detail](file:///Users/shetty/Documents/RemUX-a5ca-redesign/badge-dark.png). The short native toolbar and docked tabs remain unlike iOS. |
| [Empty · light](file:///Users/shetty/Documents/RemUX-a5ca-redesign/today/empty-phone-light/compare.png) · [dark](file:///Users/shetty/Documents/RemUX-a5ca-redesign/today/empty-phone-dark/compare.png) | Stronger empty heading and wider, rounded Create make the primary path clearer. Outline Import stays quieter than iOS’s second tinted action. The Android explanation names .apkg, not iOS’s JSON option. No badge in either theme. |
| [320dp · 1.5×](file:///Users/shetty/Documents/RemUX-a5ca-redesign/today/due-compact-light/compare.png) | Smaller group gaps, 24sp title and 38sp count keep Start review fully visible. Parent metadata still ellipsizes and [Cardiology still wraps mid-word](file:///Users/shetty/Documents/RemUX-a5ca-redesign/today/last-compact-light/android-after.png) when scrolled. [Both empty actions fit](file:///Users/shetty/Documents/RemUX-a5ca-redesign/today/empty-compact-light/android-after.png); [14](file:///Users/shetty/Documents/RemUX-a5ca-redesign/today/fourteen-compact-light/android-after.png) wraps the breakdown, not the button. No new clipping observed. |
| [800dp · rail](file:///Users/shetty/Documents/RemUX-a5ca-redesign/today/due-wide-light/compare.png) | Review stays beside the count; the rail retains Settings at its foot. Deck rows remain distinct without extra panels. [Empty](file:///Users/shetty/Documents/RemUX-a5ca-redesign/today/empty-wide-light/android-after.png) keeps the actions centered and capped. |

**Badge detail:** [phone](file:///Users/shetty/Documents/RemUX-a5ca-redesign/badges-phone.png) · [compact](file:///Users/shetty/Documents/RemUX-a5ca-redesign/badges-compact.png) · [rail](file:///Users/shetty/Documents/RemUX-a5ca-redesign/badges-wide.png). Each strip pairs selected / unselected at 0, 7, 14. Zero has only the icon. Both digit widths have uninterrupted background between the calendar and count, no label contact. Replaced overlay with a centered row and 3dp spacing. The [first trial](file:///Users/shetty/Documents/RemUX-a5ca-redesign/test14.png) widened the Material selection pill past the left edge. A 32dp measured slot now keeps the indicator inside the tab while the contents grow about its center. Inspected new crops after rebuilding. Selection uses the theme’s on-primary-container color and bold label. No changes to native feedback, callbacks, routes, 600dp switch, 760/380dp caps or other screens. Sync target now has a 48dp minimum height.

### Live checks, separate from automation

- [Phone sequence](file:///Users/shetty/Documents/RemUX-a5ca-redesign/action1.png): collapsed Systems hid Rust only. Decks → Today restored collapse. Re-expanded, opened review 1/7 and used Back to return without grading. [Rail Decks](file:///Users/shetty/Documents/RemUX-a5ca-redesign/today/due-away-wide-light/android-after.png) switched back to Today. First wide review tap after switching did not enter review and Back exited. Retried from settled cold starts: [compact review → Back, wide return](file:///Users/shetty/Documents/RemUX-a5ca-redesign/retry.png), [wide review](file:///Users/shetty/Documents/RemUX-a5ca-redesign/today/study-wide-light/android-after.png), both 1/7. First compact swipe did not move the list; repeated from within the first row to reach Cardiology.
- [Cold Create → New Deck → Back to Decks](file:///Users/shetty/Documents/RemUX-a5ca-redesign/create.png). **Existing warm-entry issue:** visit Decks first, return to Today, tap Create first deck: Decks appears without the sheet. Repeated on the existing `~/work/rem` baseline debug APK and on the new build ([before / after](file:///Users/shetty/Documents/RemUX-a5ca-redesign/today/warm-phone-light/compare.png)). Not corrected in this presentation pilot. [Warm Create, Back, then fresh Import → Import & Backup → Back to Today](file:///Users/shetty/Documents/RemUX-a5ca-redesign/actions.png). No file picked or deck saved.
- TalkBack, actual hit rectangles, RTL, 99+, motion quality, exact breakpoint, signed-in/error and caught-up appearance were not device-verified. The shared row still uses a 32dp disclosure icon button; its expanded touch bounds were not measured. No wider accessibility or visual sign-off.

### Reproduction and checks

Same disposable devices as [baseline](baseline.md): iPhone 17 iOS 27.0 @3× 1206×2622 and Pixel 7 Android 17 API 37 arm64 420dpi 1080×2400, system theme, default text 1.0 except compact. Android after = `a5ca0819d3e7` plus this task’s source changes (`git diff -- app/src | git hash-object --stdin` = `63a0fc0ce08878e8d69586357c7c0141e14c57a2`). Reused matching generated bindings (`diff -qr` against `~/work/rem/android/core-ffi/src/main/generated`), copied its arm64-v8a debug `librem_ffi.so` into the local ignored JNI directory. [Final debug APK build](file:///Users/shetty/Documents/RemUX-a5ca-redesign/finalbuild.log) and [both required commands](file:///Users/shetty/Documents/RemUX-a5ca-redesign/verify.log) passed; focused XML 5 tests, 0 skipped, failures or errors. These verify host behavior and compilation, not appearance. Full JVM suite and lint remain for integrated review.

```sh
# android/; functions and exact fixture, tap, viewport and capture commands in device.sh below
source ~/Documents/RemUX-a5ca-redesign/device.sh
i=75DA0698-74DE-464A-B037-DCED73FF079C
xcrun simctl boot $i
xcrun simctl ui $i appearance dark
xcrun simctl launch $i com.shettyh.rem --uitesting --empty-db
xcrun simctl io $i screenshot $T/empty-phone-dark/ios.png
xcrun simctl ui $i appearance light
xcrun simctl shutdown $i
"$ANDROID_HOME/emulator/emulator" -avd RemCompare_c9e4a24 -no-window -no-audio -no-snapshot -port 5594 &
./gradlew :app:assembleDebug
a install -r app/build/outputs/apk/debug/app-debug.apk
./gradlew :app:compileDebugKotlin :app:testDebugUnitTest --tests 'com.shettyh.rem.features.today.TodayScreenUiTest'
./gradlew :app:compileDebugKotlin
```

[Capture functions](file:///Users/shetty/Documents/RemUX-a5ca-redesign/device.sh) use `adb -s emulator-5594`, `run-as`, `am start -W` and `exec-out screencap -p`. Before and after builds installed separately. Saved prior database as `files/preA5`; `fixture preA5 empty` copied skipped-onboarding `files/original`; `fixture emptyA5 ~/Documents/RemUX-c9e4a24/fixture.sqlite` loaded the iOS seven-card snapshot (Rust 3, Cardiology 4, all new). `fixture sevenA5 ~/Documents/RemUX-e8a100979bca/14.sqlite` loaded duplicated synthetic cards (6+8, badge stress only). Repeated with distinct backup names. Used `start; shot due-phone-light`, `s cmd uimode night yes` / `no`, `compact; pair due compact` (840×1680, 1.5×), `wide; pair due wide` (2100×2400, 1.0), `phone`, likewise empty and fourteen. `tap 105 1195` disclosure, `tap 490 840` / `420 790` / `1790 642` review, `s input swipe 400 1040 400 300 450`, `tap 540 878` Create, `tap 540 1020` Import, `back`. Crops via `sips -c ... --cropOffset ...`, strips via [AppKit](file:///Users/shetty/Documents/RemUX-a5ca-redesign/strip.swift). Restored prior database, phone size, light and 1.0, then `a emu kill`.

## Integrated check · 13 Dec 2026, 16:18 IST

Re-read the baseline and inspected all six Today comparison strips above. `git diff e8a1009 HEAD -- app/src | git hash-object --stdin` at `06a8d71d90d5` matches the recorded redesign patch hash. Relative to `c9e4a24`, only Today, its UI test and navigation changed under `app/src`. No theme, typography or component override was needed. This pass kept the approved UI unchanged.

Rebuilt and installed the integrated APK on the same disposable Pixel 7, light, 420dpi, 1.0× text, seven-card baseline snapshot, no reviews. New phone comparisons below use the baseline iOS and Android originals followed by the integrated Android frame. The status bar occupies more space above the toolbar in this run; the content below moves together. No new overlap or missing controls observed.

| Live check | Result |
|---|---|
| [Today](file:///Users/shetty/Documents/RemUX-06a8d71/today/due-phone-light/compare.png) → [Decks](file:///Users/shetty/Documents/RemUX-06a8d71/decks/tree-phone-light/compare.png) | The 7 sits clear of the calendar both selected and unselected. Selection moves to Decks. Four rows, 3/4 due counts, overflow, chevrons and both library actions remain visible. |
| [Stats](file:///Users/shetty/Documents/RemUX-06a8d71/stats/history-phone-light/compare.png) → [Search](file:///Users/shetty/Documents/RemUX-06a8d71/search/pin-phone-light/compare.png) | 30D remains selected with the complete empty message. Tapping Search’s field and entering Pin shows one highlighted Rust result and filters above the keyboard. [Back](file:///Users/shetty/Documents/RemUX-06a8d71/search/dismiss-phone-light/android-after.png) dismisses the IME, retaining the query and restoring the bar with Search selected and Today’s 7 intact. |
| [800dp Today](file:///Users/shetty/Documents/RemUX-06a8d71/today/due-wide-light/compare.png) → [Decks](file:///Users/shetty/Documents/RemUX-06a8d71/today/due-away-wide-light/android-after.png) → [Today](file:///Users/shetty/Documents/RemUX-06a8d71/today/return-wide-light/android-after.png) | Android before/after at 2100×2400. Rail selection follows taps; badge stays beside the calendar, Settings at the foot, review beside the count on return. |

From `android/`, reused the matching generated sources and copied the same ignored JNI build (`cp -R ~/work/rem/android/core-ffi/src/main/jniLibs core-ffi/src/main/`). [Debug build](file:///Users/shetty/Documents/RemUX-06a8d71/build.log), [Today + UX](file:///Users/shetty/Documents/RemUX-06a8d71/tests.log) and [compile](file:///Users/shetty/Documents/RemUX-06a8d71/compile.log) passed. XML: 5 Today UI, 4 Today model, 11 native UX, 5 UX flow; 25 total, none skipped or failed. These are separate from device evidence.

```sh
source ~/Documents/RemUX-a5ca-redesign/device.sh
D=~/Documents/RemUX-06a8d71
"$ANDROID_HOME/emulator/emulator" -avd RemCompare_c9e4a24 -no-window -no-audio -no-snapshot -port 5594 &
./gradlew :app:assembleDebug
./gradlew :app:compileDebugKotlin :app:testDebugUnitTest --tests 'com.shettyh.rem.features.today.*' --tests 'com.shettyh.rem.ux.*'
./gradlew :app:compileDebugKotlin
a install -r app/build/outputs/apk/debug/app-debug.apk
# Disposable AVD only; use fresh backup names on repeat.
fixture pre06a8 ~/Documents/RemUX-c9e4a24/fixture.sqlite
start; T=$D/today; shot due-phone-light
tap 405 2200; T=$D/decks; shot tree-phone-light
tap 675 2200; T=$D/stats; shot history-phone-light
tap 945 2200; T=$D/search; tap 205 389; s input text Pin; sleep 1; shot pin-phone-light
back; sleep 1; shot dismiss-phone-light; tap 130 2200
wide; T=$D/today; pair due wide; shot return-wide-light
phone; s am force-stop $p; s run-as $p mv files/rem files/seven06a8 && s run-as $p mv files/pre06a8 files/rem
a emu kill
```

### Handoff

Proceed screen by screen, not with a global restyle. Inspect the matching pair and record the proposed change before editing. Reuse the distinction between strong title, quiet context and one filled action; keep secondary actions outlined or text where already clear. Use existing tokens and flat grouped surfaces. Today’s 72dp rows and 24dp gaps are examples for roomy lists, not defaults for filters, forms or study. Test Decks disclosure and overflow independently with 48dp targets; check wrapping at 320dp/1.5× before adding space. Keep native feedback, scrolling, insets and the 600dp rail switch.

Leave the paired Pin result and empty Stats alone: both remain clear. No inference about populated charts, provider errors, saved edits, motion or other unmatched states. Obtain matching captures and resolve uncertainty first. Dark, empty, compact and multidigit evidence comes from the approved source-identical redesign run, not a second capture here. The warm Create issue remains separate and unfixed. Full JVM, lint and final integrated comparisons remain for final review.
