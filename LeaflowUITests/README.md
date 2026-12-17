# Real iOS 15 UI flow

`LeaflowUIFlow` is a separate shared scheme. Its Test action uses **Release**;
`LeaflowUITests` is an **x86_64 iOS Simulator** UI-testing target with deployment
target **15.0** and an explicit dependency on the application. The existing
`Leaflow` scheme and application build settings are unchanged.

## Fixture contract

Export `TEST_RUNNER_LEAFLOW_UI_FIXTURE_URL=http://127.0.0.1:<port>` for
`xcodebuild`. Xcode removes the `TEST_RUNNER_` prefix when delivering the value
to the test runner; tests require `LEAFLOW_UI_FIXTURE_URL`. Do not copy the
runner environment to `XCUIApplication.launchEnvironment`.

The fixture must serve:

- `/sources.json`: a JSON source or single-source array named `Local UI fixture`,
  with `bookSourceUrl` equal to the loopback base, `enabled: true`, and rules for
  `/search`, `/book`, `/toc`, and `/chapter/1` and `/chapter/2`.
- The result title `Leaflow smoke book` and chapter names `Chapter one` and
  `Chapter two`.
- Chapter content with `SIMULATOR_CHAPTER_ONE` / `SIMULATOR_CHAPTER_TWO` in each
  chapter's **first visible paragraph**, and enough body content for more than
  one rendered page. The production Next Chapter button is not constructed for
  one-page chapters.

The tests never fetch fixture pages, call application services, write app data,
propagate `LEAFLOW_SMOKE_BASE` to the app, or import the application module.
They explicitly clear that key in the UI app launch environment so inherited
simulator service variables cannot trigger the direct-RPC smoke. URL import, text
import, search, adding to the shelf, reading, chapter changes, and reopening all
use real UI actions. Render assertions require a **hittable static text element
inside a WKWebView** containing the sentinel. Hidden preloaded web pages or
native loading/debug labels do not satisfy that assertion.

## Running on an already booted Intel simulator

The real engine's simulator framework must already have been built. Use the
same DerivedData directory and simulator UDID for both invocations:

```sh
export TEST_RUNNER_LEAFLOW_UI_FIXTURE_URL="http://127.0.0.1:$FIXTURE_PORT"
xcodebuild build-for-testing -project Leaflow.xcodeproj -scheme LeaflowUIFlow \
  -configuration Release -sdk iphonesimulator \
  -destination "platform=iOS Simulator,id=$SIMULATOR_UDID" \
  -derivedDataPath "$DERIVED_DATA" ARCHS=x86_64 \
  IPHONEOS_DEPLOYMENT_TARGET=15.0 CODE_SIGNING_ALLOWED=NO
xcodebuild test-without-building -project Leaflow.xcodeproj -scheme LeaflowUIFlow \
  -configuration Release -destination "platform=iOS Simulator,id=$SIMULATOR_UDID" \
  -derivedDataPath "$DERIVED_DATA" -parallel-testing-enabled NO \
  -resultBundlePath "$RESULT_BUNDLE"
```

The app is not uninstalled or reset between tests. Both import paths upsert the
same source URL. Text import changes a visible group to
`UI text import persistence` so the test can check that change after a relaunch.
An already-shelved book is accepted, and a previous chapter-two reading position
is reset through the real chapter directory before testing Next Chapter.

Every test uses `continueAfterFailure = false`, records named stage activities,
and retains screenshots at successful checkpoints. Any XCTest issue also
retains a screen image and the application's accessibility hierarchy.

## Toolchain verification is still required

Windows cannot build or execute XCUITest. Deployment target 15.0 alone does not
prove that the installed Xcode's **generated runner and embedded XCTest
frameworks** can load on iOS 15.2. Before claiming an iOS 15 UI pass, inspect the
built runner executable, test bundle, and symlinked embedded Mach-O binaries with
`xcrun vtool -show-build` / `otool -l` and actually run this scheme on the
15.2 runtime. App startup or the existing direct-engine smoke is not a UI pass.

If the iOS 15.2 UI runner fails before establishing its XCTest session, CI may
run the same UI scheme on iOS 18.5 as a diagnostic to separate an old-runtime
runner problem from an app-flow issue. Its result and fixture routes are kept
separately; **an iOS 18.5 pass never counts as iOS 15 UI validation**.
