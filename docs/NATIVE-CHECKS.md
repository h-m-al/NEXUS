# NEXUS · Native review checklist

Use the exact Release 21 archive and record its digest, Xcode build, device, runtime, appearance, account role and result. Keep logs, media, credentials and raw test records private. Start with the [direct hosted run](MAC-CLOUD.md#run-the-direct-hosted-build) and use **⌘R** there. The automated suites below require a separate, unconfigured extraction.

## Release 21 regressions

**Folder 12, connected submission candidate.** The preceding Xcode 26.6 run passed seven of the ten local cases. Three failed and six runtime diagnostics were reported. No native result is claimed for the corrected source. The five earlier areas remain covered.

Use a clean extraction with **NEXUS.xcodeproj → NEXUS → Product → Test** (⌘U). For a quick check use **⌘6 → DemoInteractionTests** and run the first three methods below. Then run the full suite on iPhone and iPad. Record the simulator, OS, appearance and ZIP hash. Keep the configured live Run action separate.

| Test | Expected outcome |
| --- | --- |
| testAccessibilityAcrossEntryReelsEmptySavedAndAdmin | Around line 275. After the setup, entry and role audits, tap Fill sample details. The form stays on screen and Sign in to demo opens Reels. Retest at larger text sizes, including a change with the form already open. Verify the account setup instructions still scale. |
| testAccessibilityOfDiscoveryOfferAndCoachDashboard | Around line 488. Inspect the coach placeholder in light and dark. Search by game, clear, type again and cancel. Verify results and the game filter. Continue to the offer and Studio audits. Check the console for both unstyled-text diagnostics. |
| testAccessibilityOfProfileInboxSquadAndMutedRoom | Around line 510. Check Edit profile, toolbar, activity and preferences in both appearances and at larger text sizes. Scroll to the last row. Verify it stays readable above the tab bar. Continue to Inbox, squad and voice. |
| testF08CoachReviewCancelAndReject | Check exact replacement of the short input after cancellation, confirmation and save. No trailing Bad. |
| testPlayerSavesHighlightAndJoinsMutedSquad | Confirm that the seat text remains accessible after muted entry, leaving voice and relaunch. |

**Four frame diagnostics.** Inspect the Xcode report, Issue navigator and console for “Invalid frame dimension”. Focus moderation.reason twice, coach.rejectionReason and booking.focus. Use the top-right Done action each time. It should dismiss the keyboard and preserve the draft. Check rotation, larger type and cancellation. If a warning recurs, keep the private result bundle and identify the first application frame in the backtrace where possible. The focus events establish timing only.

The verifier counts frame messages in the command output and separately checks the NEXUS process log before removing each fresh local test simulator. These sources can overlap. Do not add their counts. An unavailable simulator log needs manual inspection and flags the run for review. A count of zero does not exclude transient issues only visible in Xcode. Keep result bundles and any screenshots private.

## Release 21 fast path

Under **Xcode → Settings → Locations** select the full Xcode 26.6 or 27 application. Check the selection with these read-only commands.

~~~sh
xcodebuild -version
xcrun --sdk iphonesimulator --show-sdk-version
xcrun swiftc --version
~~~

Xcode 26.6 includes the 26.5 SDK and Swift 6.3. Xcode 27 uses its bundled 27.x SDK. Both select Swift 5 language mode with iOS 26.0 deployment. [Apple toolchain reference](https://developer.apple.com/xcode/system-requirements/). The package pins [Firebase 12.6.0](https://github.com/firebase/firebase-ios-sdk/blob/12.6.0/Package.swift) in the full project. Internet access or a valid cache is required for resolution. Keep the original project format and do not accept automatic project migrations. The source-level deployment setting and the actual installed runtime are separate.

For classroom runs the helpers request a fresh iPhone 17 Pro and iPad Air 11-inch (M4) if those device types are available on the selected runtime. Check the actual model and runtime printed during startup. If fallback models were used, repeat manually on the required devices. The runner never erases a personal simulator. Retain the private results directory. Record a separate result on each toolchain. Neither a Windows parse nor the course accepting an Xcode version proves a successful native build.

Use an unmodified extraction with the separate client file as described in [Start here](../START-HERE.md). Use Apple silicon, Xcode 26.6 or 27 and installed iPhone and iPad simulators on the same iOS 26+ runtime. Use Python 3.10 or later. From the extracted directory run `python3 -B verify_release.py`. Optionally select `--device phone` or `--device tablet` for a focused rerun. The private results directory includes results.json and per-suite xcresult bundles. Resolve every warning, even if a build succeeded.

The **Test** action in the NEXUS scheme now selects **LocalTests**. The app uses a separate simulator bundle, a clean offline configuration and a fresh UUID namespace per scenario. It does not read Hosted.xcconfig. **Run** remains Debug and **Archive** remains Release. Neither accepts a test UUID as a login. On a simulator, ⌘U on NEXUS exercises all ten offline methods, including accessibility. If the full project is not configured, ⌘R must fail closed. Do not change the Test action back to hosted Debug to run local tests.

Earlier builds declared five ordinary methods, five behind NEXUS_AUDIT_QA and seven behind NEXUS_CONNECTED_QA. A navigator list of 12 is consistent with counting five ordinary and seven indexed connected methods without the audit group. A list alone cannot establish effective compilation flags. The five reported failures all need a local demo entry that the hosted app intentionally lacks. Inspect private result bundles for actual execution counts. No one target is expected to execute 17 scenarios against the same data.

### Seven emulator cases

These require Node 24, JDK 21+, the local Firebase CLI and cached database and Firestore emulator binaries. Keep ports 9099, 8080, 9000, 8787, 4400, 4500 and 9150 free. For a first setup with internet access run from the clean extraction. These commands fetch the pinned development dependencies and local emulators. No Firebase login is needed.

~~~sh
(cd backend && npm ci --ignore-scripts --no-audit --no-fund && ./node_modules/.bin/firebase setup:emulators:firestore && ./node_modules/.bin/firebase setup:emulators:database)
python3 -B review_mac.py connected --check-host
~~~

If setup succeeds, use `python3 -B verify_release.py --connected` for the full run. If you already ran the default command, run just the next two lines. The first suite runs six cases. The second repeats session and report setup with fresh fixtures, then checks enforcement. Do not use a live account. The helper creates a private project, supplies fictional users, checks service ports and removes fixture inputs. Private artifacts may contain test data. Do not forward them.

~~~sh
python3 -B review_mac.py connected --device both
python3 -B review_mac.py enforcement --device both
~~~

For earlier simulator stress tests and the full screenshot inventory, see [independent rehearsal commands](#independent-rehearsal-commands). A failing case, missing method, unexpected skip, configuration refusal or warning needs investigation. A clean **Run** does not override a failed **Test**.

## Full SDK check before the UI suites

Run `python3 -B mac_full_build.py` in the extracted root on the Mac. This compiles the unconfigured full project and writes results in a private sibling folder. Follow [compiled hosted settings](MAC-CLOUD.md#optional-verified-build-route) for the private product checks. Read both build logs. Resolve warnings and rerun. The isolated UI suites below exclude Analytics, so they cannot substitute for this step. Use the standard project with the required private settings separately for real provider checks.

## First check on a clean Mac

Use a local Apple silicon Mac and Xcode 26.6 or 27 for the automated path. The target minimum is iOS 26. Both projects use format 77. Keep that format and the checked-in settings during testing. Use a standard iPhone and iPad on the same iOS 26+ runtime. For the full project, resolve the exact Firebase package in Xcode. Build the NEXUS scheme for each device and inspect Debug and Release diagnostics. Save the Issue navigator result. Check the AppIntents metadata warning on the full build before making a build-setting change. Do not hide warnings or disable the issue gate.

For an optional manual emulator rehearsal, follow the [classroom setup](../README.md#connected-rehearsal) on the same Mac. Open **NEXUS-Class.xcodeproj → NEXUS-Emulator** in Debug. Use isolated simulators. Confirm the **Local Firebase emulator** label. To switch from a persisted demo role, sign out first. Select Log in. Verify the signed-in identity in Profile, including after backgrounding and a cold restart. Silence or hide the keyboard only when needed. Never capture an account password or private test file.

## Native test inventory

**17 distinct XCTest methods** are defined in the two UI test files. The four suites repeat some methods for isolation and each device. Count unique tests separately from executions. This list records intended coverage, with no native result claimed.

| Suite | Unique coverage | XCTest methods |
| --- | --- | --- |
| `demo` | Five offline scenarios | `testDemoRolesAndModerationNavigation`, `testPlayerSavesHighlightAndJoinsMutedSquad`, `testPracticeCommonsBeforeAndAfterRelaunch`, `testSharedCoachingRequestSurvivesRoleChanges`, `testAccessibleDemoEntryAndRoleTargets` |
| `accessibility` | Five accessibility and F08 scenarios | `testAccessibilityAcrossEntryReelsEmptySavedAndAdmin`, `testF08CoachReviewCancelAndReject`, `testOfflineReportReceiptAcrossRolesAndRelaunch`, `testAccessibilityOfDiscoveryOfferAndCoachDashboard`, `testAccessibilityOfProfileInboxSquadAndMutedRoom` |
| `connected` | Six emulator scenarios | `testRestoreSessionAndSignOutOnFreshDevice`, `testParticipantReportAndModeratorProposal`, `testPlayerSubmitsOriginalClip`, `testReviewerApprovesAndSecondPlayerWatches`, `testPlayerChecksQuoteReturnsFromCoachChatAndRequestsSession`, `testCoachConfirmsAndPlayerReopensTheSameSession` |
| `enforcement` | Repeats restoration and report setup, then adds one case | `testSuspensionBlocksReportedPlayerAndAllowsAnother` |

[Offline cases](../NEXUSUITests/DemoInteractionTests.swift) · [Emulator cases](../NEXUSUITests/ConnectedPracticeTests.swift) · [Suite definitions](../scripts/native_proof.py)

## Independent rehearsal commands

Use an untouched extraction. First follow [Connected rehearsal](../README.md#connected-rehearsal) through the first successful startup to install the locked dependencies and cache the Firestore and Database emulator downloads. Stop that stack with Control-C. Return to the source root before running each command. The scripts do not reuse the five classroom identities. They provision separate ephemeral test users, including a second coach, and remove their private fixture from the disposable tree. They require the local CLI installed from backend/package-lock.json and matching cached JARs. Confirm the selected developer directory, Python 3.10+, Node 22+ and Java 21+ are on PATH.

```sh
python3 -B review_mac.py verify
python3 -B review_mac.py connected --check-host
python3 -B review_mac.py demo --device both
python3 -B review_mac.py accessibility --device both
python3 -B review_mac.py connected --device both
python3 -B review_mac.py enforcement --device both
```

Each Mac invocation runs in a fresh QA directory alongside the extracted folder. Analytics SDK references are removed only in the disposable rehearsal project. Auth, Firestore, RTDB, media, security rules, Swift implementation and UI tests remain the reviewed source. The normal Xcode project must be checked separately with SDK dependencies. The helpers require each named XCTest to execute and pass and retain original native results locally. Treat build warnings, incomplete steps, identity mismatches and missing attachments as open issues. Keep QA directories, raw results and test runners private. The connected and enforcement checks are separate to preserve both a proposal and an applied restriction.

## Feature checks

| ID | Native journey and acceptance check |
|---|---|
| F01 | With approval and the gateway active, Teammate imports the synthetic MP4 into Photos and submits it through Reels. Player must be unable to retrieve pending data. Admin previews and approves. Player reloads and plays the exact clip, comments and saves only once. Remove it and check access again. |
| F02 | Play → Squad finder. Create, search, clear filters, occupy the last seat, queue a second member, free a seat and verify promotion and protected access. |
| F03 | Play → Lounges. Join two accounts in the same room. Try listen-only and permission denial first. Verify two-way speech, mute, deafen, minimise, an interrupted input, leave cancellation, confirmed leave and muted re-entry. Check host lock, removal, retained squad seat and an enforced restriction. |
| F04 | Profile. Change handle, game, self-reported rank and visibility. Open another player’s shared card. Verify only their approved highlights appear. Hide the profile and confirm the other account loses access. Check again after relaunch. |
| F05 | Coaches. Compare quotes, book an available time, retry a competing reservation and respond to a proposed change. Confirm the original reservation stays protected. No payment occurs. |
| F06 | Coach → Studio. Check overlap handling, pending order, reasoned decline, booking confirmation, completion and earned versus locked badges. |
| F07 | Inbox. Send a request, accept, exchange messages, check read timestamps and retry. Clear one side, block and report a specific message. |
| F08 | Report a participant or clip and record its reference. Admin → Reports → matching case. Record the public explanation and separate staff-only context. Player → Profile → Profile section → My reports. Match the full reference, date and decision. Paste the same reference into the lookup field without changing letter case. Confirm it reopens the same receipt. Other accounts must be denied. In an authorized isolated trial check removal, typed ban confirmation and suspension reason. Under Verify check a reasoned rejection and a separate coach approval. Coach approval and account-wide restrictions require distinct staff context. Never penalize a demonstration account. |
| F09 | Profile settings. Exercise System, Light and Dark, profile and contact privacy, blocking, failed-save recovery and persistence. |
| F10 | Check incorrect registration, confirmation mismatch, keyboard submission, fresh sign-in, email verification and recovery, Keychain restoration, role grants and sign-out. Confirm another identity never inherits private pages. |
| X1 | Saved clip → Play. Verify the matching game is selected. Clear it and inspect the restored catalogue. |
| X2 | Confirm a booking. Assign an ordered plan as its coach. Verify the player sees the same steps, an outsider is denied, and the participants can reopen after completion. |

## Device and accessibility pass

On both devices repeat the critical paths in light and dark appearance. Check portrait, landscape, iPad split view, software keyboard and the largest accessibility text sizes. Use VoiceOver to navigate tabs, modal focus, confirmation actions, playback controls, microphone state and private receipts. Verify text wraps without clipping and primary controls stay reachable. Confirm relaunch persistence and denied access after sign-out.

For voice use two people with separate audio routes and a network permitting direct ICE. Do not infer speech from indicators alone. Note microphone permission, actual audible speech in each direction, client errors, peer state, route changes and whether the network blocks peer connections. A physical device cannot access a Mac emulator at the device's own loopback address. The classroom configuration is for simulators on the same Mac.

## Outstanding owner checks

Verify the approved hosting arrangement, trusted workers, HTTPS media gateway, real signed Cloudinary storage, timestamped Firestore event totals, confirmed evaluator access, credits and course disclosures separately. Never package private test credentials, personal screenshots or private server settings. Keep evidence outside the public source.


## Rehearsal data and proof

The classroom helper creates four disposable logins and seeds a second, comparison-only coach. Use Dune Coach for the interactive booking. To demonstrate a completed session on a device, publish an available time early enough to finish, book it as a player, confirm it as the coach, and attach an ordered plan. Keep that emulator session running. Mark completion after the scheduled end and reopen the plan from each account. Check access as the unrelated player. The project includes a separate emulator test starting with an elapsed sample booking. It does not prove the native experience or prepopulate the classroom with completed bookings.

The private UI runner can save selected screenshots after successful runs. Inspect each image for privacy. These are rehearsal evidence only. Use the live Xcode Simulator during the formal project demonstration.

## Reproduce the teammate's findings on this ZIP

Use a private test sheet with the ZIP digest, device, runtime, account role, first error and evidence link. Record the classroom and home runs separately. The following checks all require native observation.

1. **Registration.** Stop at a local emulator footer. Verify the project before login. Use a controlled inbox and separate permission for registration, verification and recovery. Relaunch and switch accounts.
2. **Deafen.** Toggle twice with a second speaker present. Check the icon and label in both themes. Verify the microphone stays muted on return.
3. **Keyboard.** Test login, registration, profile editing and the report fields including both IDs. Check one accessible app Done button. Move repeatedly between fields and reach the action above the keyboard.
4. **Lounge seats.** Join on two accounts. Switch rooms, interrupt a join and reconnect. Check the roster on both sides. Saved squad membership is distinct from current voice presence.
5. **Minimized call.** Collapse and reopen the active call. Reach every tab in both orientations. Leave with confirmation and verify the other person sees the departure.
6. **Coach proposal.** Check enabled appearance and VoiceOver on a fresh request. Try conflicting and available alternatives. Keep the original until acceptance. Verify calendars and prices after a fresh login.
7. **iPad layout.** Test portrait, landscape, multitasking width, large type and keyboard navigation. Check sheets, clip previews and tab clearance against the iPhone.
8. **Account and upload.** Verify the live project, sign-in and recovery from denial. Wait for an operational gateway and separate approval before a new upload. Check owner preview, second-user denial before approval, Admin playback, approval, second-user playback and revoked access after withdrawal. Avoid duplicate uploads after an interruption.
