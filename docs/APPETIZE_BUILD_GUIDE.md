# Build the Sprint 1 simulator app

NEXUS targets iPhone and iPad on iOS 26.0 or later. The shared `NEXUS` scheme builds `NEXUS.app` with bundle ID `BP.NEXUS`. The local Windows tests cover portable logic. Native compilation, launch and Appetize compatibility still require a successful Apple build and runtime checks.

## Download from GitHub Actions after an authorized run

The [simulator workflow](../.github/workflows/ios-simulator.yml) uses the `xcode-27` runner. The job needs an available macOS runner with that label, Xcode and the simulator SDK. Confirm runner access, Actions permissions and available minutes before authorizing a run.

1. **Trigger.** Once the workflow is committed on `sprint1/almeshari-moderation`, a push to that branch makes the build job eligible when the latest pushed commit message contains `[ios-build]`. Without the marker the push job is skipped. This push route works independently of merging to the default branch. Manual dispatch requires the workflow on the default branch and selection of `sprint1/almeshari-moderation` for this job. The manual route does not require the marker.
2. **Build.** The job checks out that revision with read-only repository permissions, runs `xcrun swift test --jobs 2`, then builds the Debug scheme for a generic ARM64 iOS Simulator without code signing. It checks the executable, ARM64 slice and simulator platform, packages the complete `NEXUS.app` with `ditto`, tests the archive and records its SHA-256.
3. **Download.** After a successful job, open the run summary and download `NEXUS-Appetize-<run number>`. Extract the outer GitHub artifact once. The inner **`NEXUS-simulator.zip`** contains `NEXUS.app/` at its root and is the file prepared for Appetize. Confirm that the service offers a compatible runtime before any separately authorized upload.
4. **Verify.** Download `NEXUS-Build-Logs-<run number>` for the toolchain, test output and Xcode logs. The workflow attempts to export whatever logs exist on failure. Successful packaging also produces `package-sha256.txt`. Compare its digest with `shasum -a 256 NEXUS-simulator.zip` on macOS or `Get-FileHash -Algorithm SHA256 NEXUS-simulator.zip` in PowerShell. Both artifacts request seven days of retention.

The workflow ends at artifact export. The iPhone/iPad walkthrough, screenshots and Appetize launch are separate runtime checks. The following commands provide a local Mac path to build and test the same product.

## 1. Check the Mac

Open Terminal at the NEXUS repository root. Use the Xcode version recorded by the source project (27.0) or a later compatible version. The deployment target is 26.0 for iPhone and iPad. Check the active developer directory, project, scheme and installed runtimes.

```sh
xcode-select -p
xcodebuild -version
xcrun swift --version
xcodebuild -list -project NEXUS.xcodeproj
xcrun simctl list devices available
```

Expect a project target and shared scheme named `NEXUS`. If multiple Xcode versions are installed, select the intended application for this terminal using its actual developer directory. [Apple tool selection](https://developer.apple.com/documentation/xcode/configuring-command-line-tools-settings)

## 2. Build the simulator product

On an Apple silicon Mac, run the commands below. Building with the simulator destination and an ARM64 slice produces the format Appetize recommends. Its iOS guide accepts a ZIP or tar.gz containing a simulator app. Confirm that the service offers a runtime at or above this app's minimum before evaluating compatibility. [Appetize iOS build requirements](https://docs.appetize.io/platform/app-management/uploading-apps/ios)

```sh
xcrun swift test
xcodebuild -project NEXUS.xcodeproj -scheme NEXUS \
  -configuration Debug -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath build/DerivedData ARCHS=arm64 ONLY_ACTIVE_ARCH=NO \
  CODE_SIGNING_ALLOWED=NO build
APP="build/DerivedData/Build/Products/Debug-iphonesimulator/NEXUS.app"
test -x "$APP/NEXUS"
plutil -p "$APP/Info.plist"
xcrun lipo -archs "$APP/NEXUS"
xcrun vtool -show-build "$APP/NEXUS"
```

Check the app identifier `BP.NEXUS`, minimum OS `26.0`, ARM64 architecture and iOS simulator platform. A build under `Debug-iphoneos` targets physical hardware and cannot run in the simulator.

## 3. Prove it runs

Pick one iPhone simulator UDID from the available-device list, then repeat with an iPad UDID. Use iOS/iPadOS 26 for minimum-version coverage when installed. Replace the quoted placeholder with the actual UDID.

```sh
UDID='replace-with-available-simulator-UDID'
xcrun simctl bootstatus "$UDID" -b
xcrun simctl install "$UDID" "$APP"
xcrun simctl launch "$UDID" BP.NEXUS
```

Run the [role walkthroughs](SPRINT1_DEMO_GUIDE.md). For a genuine screenshot, navigate to the relevant state and capture the running simulator. Use a distinct filename for each image.

```sh
mkdir -p build/evidence
xcrun simctl io "$UDID" screenshot build/evidence/player-profile.png
```

Record device, runtime, Xcode, branch checkpoint and working-tree revision or patch used. [Apple simulator run instructions](https://developer.apple.com/documentation/xcode/running-your-app-on-simulated-or-physical-devices)

## 4. Package locally

Only after the smoke test, compress the .app with its directory at the archive root. These commands create the package under the ignored local build folder.

```sh
ditto -c -k --keepParent "$APP" build/NEXUS-simulator.zip
unzip -Z1 build/NEXUS-simulator.zip | head
```

Look for `NEXUS.app/Info.plist` and `NEXUS.app/NEXUS`. Keep the ZIP and screenshots in the ignored build directory until their owner authorizes distribution.
