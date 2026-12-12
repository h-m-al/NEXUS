# Build and run the Sprint 2 simulator application

Use the shared NEXUS scheme in `NEXUS.xcodeproj`, bundle ID `BP.NEXUS.Sprint2` and iOS/iPadOS 26 or newer. Use a full Xcode installation compatible with this project’s Xcode 27 format. Native package resolution downloads the pinned Firebase SDK. Windows logic tests do not establish native availability.

## Apple silicon Mac

From the source root run `xcodebuild -version`, `xcodebuild -list -project NEXUS.xcodeproj` and `xcrun simctl list devices available`. Choose a real available iPhone simulator UDID and a separate iPad simulator UDID. Run:

```sh
python3 scripts/verify_simulator.py <IPHONE-UDID> <IPAD-UDID> --package
```

Replace both placeholders with actual UDIDs. The script checks that the devices are available and of the requested type, runs Swift tests, builds the unsigned arm64 simulator application, inspects its identity, minimum OS, resources, privacy manifest and Mach-O platform, installs and launches the same bundle on both devices, and produces a ZIP and SHA-256 under the ignored `build/` directory. A launch command alone proves neither a full walkthrough nor accessibility. Capture evidence only after navigating the actual running build. Use `xcrun simctl io <UDID> screenshot <path.png>` and record device, runtime, SHA and scenario.

## Existing GitHub workflow adapted for Sprint 2

The [simulator workflow](../.github/workflows/ios-simulator.yml) in this integration branch filters for `sprint2/integration` and the marker `[ios-build]` in the most recent pushed commit message. Its manual route also requires the selected integration branch, and GitHub must have the workflow on the default branch for manual dispatch. This delivery has not authorized either route. Confirm access to the specified `xcode-27` runner and quota before authorizing any remote action.

A successful job exports `NEXUS-Appetize-<run number>` and a separate logs artifact, each requesting seven days of retention. Extract the outer download once. The nested `NEXUS-simulator.zip` should contain `NEXUS.app/` at the root. Compare it with the logged SHA-256 before any separately authorized upload. The CI job builds and verifies the bundle; use the Mac procedure above for iPhone and iPad launches. Confirm Appetize offers a compatible runtime before uploading. [Appetize simulator build requirements](https://docs.appetize.io/platform/app-management/uploading-apps/ios)
