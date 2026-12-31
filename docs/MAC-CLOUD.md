# Release 21 · Connected Mac walkthrough

Test the same archive the evaluator receives, on a clean Apple silicon Mac with the ASUS switched off. Keep the approved test accounts and client file separate from the ZIP. Use synthetic content and preserve existing coursework evidence. [Current service limits](HOSTING.md) apply even after a successful build.

## Check the archive

Use Xcode 26.6 or 27, iPhone and iPad Simulator runtimes 26+, and internet access. Python 3.10+ is required only for the verification helpers. In Xcode select **Settings → Locations → Command Line Tools → Xcode 26.6 or 27**. Give the full Xcode installation time to complete first launch and install components. Clear any custom build overrides and inherited emulator settings. Close older NEXUS windows.

Put the approved ZIP in Downloads. In Terminal, run one line at a time. Compare the first digest against the sender's complete value and stop on any error or mismatch. Use a new folder on every attempt.

~~~sh
umask 077
archive="$HOME/Downloads/S4-G4 - NEXUS.zip"
shasum -a 256 "$archive"
xcodebuild -version
lab="$(mktemp -d "$HOME/NEXUS-21.XXXXXXXX")"
ditto -x -k "$archive" "$lab"
cd "$lab/NEXUS"
shasum -a 256 -c SHA256SUMS
open .
~~~

If using the helpers, run the following **before** adding the private file. They expect a clean source tree and refuse unexpected files.

~~~sh
python3 --version
python3 -B review_mac.py verify
python3 -B classroom.py check
~~~

## Run the direct hosted build

1. Confirm the separate client file's fingerprint with the owner privately. In the Finder window just opened, place the original **Hosted.xcconfig** inside **Configuration** beside **HostedDefaults.xcconfig**. The supplied six-line client file keeps both Cloudinary and gateway values blank. The project sets its own approved HTTPS address. Do not edit the file, add a plist, install a root certificate or put credentials in a build setting.
2. From the same Terminal, run the two lines below. Keep this folder private from now on.

~~~sh
chmod 600 Configuration/Hosted.xcconfig
open NEXUS.xcodeproj
~~~

3. Select scheme **NEXUS** and an iPhone Simulator running iOS 26+. Let Xcode resolve the Firebase Apple SDK pinned at 12.6.0. Choose **Product → Clean Build Folder** for the first run, then **⌘R**. Inspect the Issue navigator and record the first error or warning privately. Verify the **Firebase** label and match the project ID to the private handout. Verify it by signing in as Player and reading a permitted record. The label alone is insufficient evidence.
4. Choose a separate iPad simulator and run as Teammate. If Xcode stops the first process, open the iPhone app again from the simulator Home Screen. Confirm different identities. Compare a shared record through both accounts, opposite themes, a cold relaunch and a network interruption. Acknowledge that opening unread messages may update them. Only use authorized test data.
5. Use the remaining approved accounts individually for two-coach comparison and reviewer checks. Confirm the profile after each sign-out and fresh sign-in. An Admin app role never requires project owner access. To test registration, verification and recovery, obtain approval and a controlled inbox. Verify the received link works and fresh sign-in succeeds. Record missing access as blocked.

### Check the installed simulator app

After a successful Run, use the same Terminal folder with the private client file in Configuration. Leave just one iOS simulator booted, then run the following.

~~~sh
python3 -B classroom.py verify-installed
~~~

With multiple simulators, use `xcrun simctl list devices booted` and append `--device` followed by the exact simulator identifier to the Python command. Repeat for each device. The helper reads the installed bundle and verifies its compiled Firebase values, emulator policy, approved media destination, package contents, architecture and platform without printing client values. It cannot establish which source revision built that binary. Use a clean installation and record the original ZIP digest separately. A successful check still requires the two-account test.

### Physical audio

Use an iPhone or iPad on OS 26+, a cable, two independent audio routes and approved Wi-Fi that allows direct peers. Pair and trust the device in Xcode, enable Developer Mode if prompted, select the authorized team for the **NEXUS** target under **Signing & Capabilities**, then choose the device and run. Confirm the team can sign **BP.NEXUS.Sprint2**. Stop on a mismatch. Avoid changing identifiers or purchasing a membership. Follow the [physical device procedure](VOICE-DEVICE.md) with a second authenticated user. Voice signalling and hardware audio are separate checks.

## Optional verified build route

Use a **second clean extraction** without the private file. In its root, double-click **Open NEXUS.command** and select the approved external client file when prompted. It also recognizes a previously prepared copy at `~/NEXUS-Private/Hosted.xcconfig`. It stages a new owner-only project under the current home folder. Confirm the new project path. Keep Gatekeeper enabled. If blocked, use the direct route above.

For reproducible build checks, keep the original client in an owner-only directory outside the extraction, with directory mode 700 and file mode 600. Set `client` to its actual absolute location. The examples below assume the optional default location exists.

~~~sh
client="$HOME/NEXUS-Private/Hosted.xcconfig"
python3 -B prepare_cloud.py check --config "$client"
python3 -B prepare_cloud.py compile-simulators --config "$client"
python3 -B prepare_cloud.py compile-device --config "$client"
~~~

The first command checks local settings only. The second builds Debug and Release for the iOS Simulator and checks built settings, resources and diagnostics. The last checks unsigned device compilation in Debug. None proves a signed installation or executes a native UI test. For the [four native suites](NATIVE-CHECKS.md), use a separate untouched extraction and disposable simulators. Both projects share a bundle ID.

## Media and workers

The previous hosted clip was withdrawn. For an authorized media test, drag [NEXUS Motion](../Samples/NEXUS-Motion.mp4) onto the iPhone Simulator and confirm it appears in Photos. Local preview is available without a live upload. Wait for owner confirmation of the approved HTTPS gateway before uploading. Never substitute an ASUS address, install a test certificate, or relax transport security.

Once authorized, select the game and any intended public lounge link before submitting a single fresh MP4 up to 8 MiB. Preserve its reference. Check pending owner preview and Teammate denial. In **Admin → Reports → Review submitted clips**, play the real bytes before approval. Verify fresh Teammate playback, sharing, comments and a saved item on iPad. Recheck access after authorized withdrawal or removal. Save the first error and inspect the existing reference before retrying. Withdrawal revokes application access and can retain the provider asset.

Verify private squad access beyond 20 seconds and 31 minutes, then interrupt and recover the worker. Check waiting-user denial, promotion and revocation. Confirm approved coaching reaches a fresh role token and directory listing. Check achievement updates once after genuine completion and restart. Account penalties require a separately authorized disposable subject. A saved review may still need a server action. Reopen the reviewed case and use **Check coach publication** or **Retry enforcement**. On a completed booking open **Session details → Refresh achievements**. Record pending results separately. Each action needs independent server verification before acceptance.

## Recover from a failed launch

| Symptom | What to check |
| --- | --- |
| Account setup unavailable | Verify the exact case and extension of the six-line file. Use the matching original without TextEdit conversion. Check the full project and scheme, remove private overrides, clean the build folder, then rebuild. |
| Demo or emulator screen | Stop before entering credentials. Reopen the private full project. Use a fresh simulator dedicated to this mode. |
| Package resolution or signing fails | Check Xcode 26.6 or 27, runtime availability, internet and team permissions. Keep the bundle ID and pinned package version unchanged. |
| Sign-in or refresh fails | Check internet, automatic date and time and the project label. Reconnect, retry once, then record the first redacted error and affected role. Never share passwords or full logs. |
| Video unavailable or role still pending | Check the [specific service dependency](HOSTING.md). Refresh the original record after recovery. Avoid duplicate uploads or new applications. |
| Silent call | Check permission, the two roster entries, peer connectivity and the selected audio routes independently. Try an approved peer-capable network. |

## Five minutes before class

Finish downloads, signing and rehearsal ahead of time.

1. Confirm the same archive hash, Wi-Fi, device clocks and that the ASUS is off.
2. Confirm Player and Teammate on different devices, opposite themes and private screens hidden from projection.
3. Exchange a permitted test message and check both devices' audio routes. Test a fresh spoken number in each direction.
4. Check an approved provider clip, confirmed squad seats and current worker availability. Keep any blocked items marked.
5. Verify future coaching slots and open the [feature matrix](READINESS.md). Each member should explain their changes, tests and any remaining limits.

Use the existing test sheet for home and classroom runs. Record build, device, OS, role, expected and actual result, first failure and retest. Leave lounges and sign out. Keep original evidence private. Never redistribute the configured build, derived data or raw logs.
