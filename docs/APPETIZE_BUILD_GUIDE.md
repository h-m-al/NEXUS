# Build and run the Sprint 2 simulator application

Use the shared NEXUS scheme in `NEXUS.xcodeproj`, bundle ID `BP.NEXUS.Sprint2` and iOS/iPadOS 26 or newer. Use a full Xcode installation compatible with this project’s Xcode 27 format. Native package resolution downloads the pinned Firebase SDK. Windows logic tests do not establish native availability.

## Apple silicon Mac

From the source root run `xcodebuild -version`, `xcodebuild -list -project NEXUS.xcodeproj` and `xcrun simctl list devices available`. Choose a real available iPhone simulator UDID and a separate iPad simulator UDID. Run:

```sh
python3 scripts/verify_simulator.py <IPHONE-UDID> <IPAD-UDID> --package
```

Replace both placeholders with actual UDIDs. The script checks that the devices are available and of the requested type, runs Swift tests, builds the unsigned arm64 simulator application, inspects its identity, minimum OS, resources, privacy manifest and Mach-O platform, installs and launches the same bundle on both devices, and produces a ZIP and SHA-256 under the ignored `build/` directory. A launch command alone proves neither a full walkthrough nor accessibility. Capture evidence only after navigating the actual running build. Use `xcrun simctl io <UDID> screenshot <path.png>` and record device, runtime, SHA and scenario.

## Existing GitHub workflow adapted for Sprint 2

On the individual branch the simulator workflow accepts a push to `sprint2/almeshari-moderation` or `sprint2/integration` with `[ios-build]` in the tip commit message. The delivered integration snapshot keeps its original filter. Manual dispatch requires the workflow to exist on the default branch. Select the personal revision for the individual submission.

The standard `xcode-27` runner is used. For a private repository, the owner verifies sufficient included Actions minutes and artifact storage, keeps additional spending disabled, then sets the Actions repository variable `NEXUS_FREE_IOS_BUILD=true` before the marked push. A missing confirmation skips the job. Remove the variable when the build is finished. [GitHub-hosted runner reference](https://docs.github.com/en/actions/reference/runners/github-hosted-runners)

For an authorized hosted Firebase demo, set repository variables `NEXUS_FIREBASE_PROJECT_ID` and `NEXUS_FIREBASE_DATABASE_URL` and repository secret `NEXUS_FIREBASE_WEB_API_KEY` to the project's public client values. Set `NEXUS_CLOUDINARY_CLOUD` only when the four delivery assets exist in the approved cloud. The Firebase client key is present in the built app. Server authorization depends on the deployed rules and verified accounts. Keep administrator credentials outside the application. Leave provider fields empty for the bundled offline demo. CI and the local `--package` route disable simulator loopback. For a Mac-local emulator walkthrough, omit `--package`.

A successful job exports `NEXUS-Appetize-<run number>` and a separate logs artifact, each requesting seven days of retention. Extract the outer download once. The nested `NEXUS-simulator.zip` should contain `NEXUS.app/` at the root. Compare it with the logged SHA-256 before any separately authorized upload. After the ZIP is published, the same job runs an iPhone simulator interaction test. Check its result separately from the package step. Test the ZIP in Revyl to confirm remote tap delivery. The Mac procedure above also covers iPad launch. Confirm Appetize offers a compatible runtime before uploading. [Appetize simulator build requirements](https://docs.appetize.io/platform/app-management/uploading-apps/ios)
