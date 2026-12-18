# NEXUS · IT8108 demonstration

All 13 features passed local checks of app logic, data access or both. The SwiftUI screens and device hardware still need an Apple build. Use the signed-in workspace for the connected journeys. The on-device demo uses separate local data.

## What to try

Run `npm start` under `backend` on the machine hosting the simulator. In a second terminal, `npm run demo:seed` prepares two players, a coach, a moderator and three future coaching times. The local sign-ins and player IDs are saved in the ignored `backend/.runtime` directory. [Local setup](../backend/README.md#run-the-connected-demo)

**Open Reels first.** On the local simulator use Upload clip and choose a sample video. Leave comments on. Sign in as the moderator, open Reports and select Review submitted clips. Play the preview before approving it. As the second player, refresh Reels, comment, bookmark and share to the creator. Open the conversation and play the clip from Inbox. Sign back in to check the bookmark.

**Next, try Play and Studio.** Have both players take seats in one squad. Open its lounge, join and select each other. Report one member from their options menu. After a separate moderator suspends lounge access, compare the return time on Join with the receipt under My reports. For coaching, request a time with Dune Coach. Accept in Studio, open Details and practice plan, and attach drills. In My sessions, move the session, accept the revised time as coach, then cancel. Check the same booking in All on both calendars.

| Feature | Try it |
| --- | --- |
| Highlight Reels Feed | Submit a clip from Reels. A different moderator previews and approves it under Reports. Another player can find it, comment, bookmark and send it to Inbox. Turning comments off closes the discussion. An optional LIVE link checks that the creator is still in their public lounge. |
| Gamer Profile | Save a portrait, bio, rank, language and play style. Open a shared creator card from a reel. Turning sharing off hides the card and portrait from other players. |
| Direct Messaging | Message a new player before they visit Inbox. Open a shared reel in a conversation. Blocks and incoming-message settings still control delivery. |
| LFG Matchmaking | Create or find a squad, filter by game and playing preferences, or reset an empty search. Fill the squad, join its waitlist and leave a seat to promote the first waiting player. |
| Live Voice Lounges | Join a room, choose a member, unmute, mute, leave and rejoin muted. A listen-only player can hear a peer. A protected squad lounge requires a current seat, including when opened by ID. |
| Content Moderation | Report a participant, message, clip or comment. Reports link clips, comments and messages to their original authors. A different moderator can issue a private warning, remove reported material, suspend lounge access, suspend the whole account for seven days or confirm a permanent ban. The reporter keeps a receipt. Account-wide decisions show as pending until the trusted worker enforces them. |
| Login & Authentication | Register, sign in, reset a password or sign out. Returning users can recover a saved session. A suspended account sees the server's return date. |
| System Settings | Save appearance, reduced animations, default clip mute and matching preferences. Sign back in to restore them. |
| Coaching Marketplace | Find approved coaches by game or name, inspect their offers, rates and earned achievements, then choose an available time. The price is displayed in BD. The app takes no payment. |
| Session Booking System | Request a session with a training focus, accept the price and see the coach's decision. Leave My sessions open to see a confirmation arrive. Reschedule on the same receipt while retaining the agreed rate and drills. Contested times leave the original booking intact. |
| Coach Dashboard | Apply as a player and get independent moderator approval. Refresh access or sign back in to open Studio. Manage requests, attach drills and read private feedback. |
| Calendar Schedule Management | Compare the same confirmed session on both calendars. Edit a free opening, move a booking, decline a request or cancel a session. Conflicting slots are protected. |
| Coach Achievement System | Complete an elapsed session and submit one player rating. The coach's public achievements show earned progress and rating totals. Written feedback stays private. |

## Verification on Windows

- **224 distinct Swift tests passed.** The general run executed 223 across 46 suites. A dedicated verified-coach fixture exercised the remaining practice-plan test and repeated one validation test.
- **47 backend tests passed.** These covered roles, protected media, roster capacity, waitlist promotion, private messages, booking conflicts and coach fulfillment. A separate cold export/import restored an account, a final moderation decision and lounge membership.
- **23 public-lounge checks and 24 squad-lounge checks passed.** The two runs overlap. The squad run created a listing, filled both seats and checked that an outsider could not join. Two independent local browser clients decoded different microphone tones in both directions. The test exercised mute, deafen, listen-only, leave, rejoin and moderator interruption. A fresh Join reported the same deadline as the original decision.
- The Swift app probes passed **30 booking**, **4 coach approval**, **4 messaging**, **4 review queue**, **10 moderation and membership**, and **6 live roster** checks. The authenticated media test sent a real MP4, kept it private while awaiting review, and compared the bytes received after approval. The expiry tests advanced a local fixture deadline and checked the actual server access rules.
- All **92 app and UI-test Swift files** parsed and **47 core files** typechecked with the app's MainActor default. The resource check decoded the four bundled clip/poster pairs and checked contrast, scheme and privacy resources. SwiftPM warned about its Windows build-system option and debug symlink.
- Eight offline workflow checks covered the branch, commit marker, cost guard, packaging and artifact name. The marked tip on `sprint3/almeshari-work` is ready for a manual push. A successful hosted build produces `NEXUS-simulator.zip`. The unchanged workflow checks `NEXUS_FREE_IOS_BUILD=true` for private repositories. No hosted build ran here.

## Repeating the local checks

For the Node probes against an already running stack, set `FIREBASE_AUTH_EMULATOR_HOST=127.0.0.1:9099`, `FIRESTORE_EMULATOR_HOST=127.0.0.1:8080` and `FIREBASE_DATABASE_EMULATOR_HOST=127.0.0.1:9000` in the test terminal.

- With the stack running, set `NEXUS_TEST_EMULATORS=1` and `NEXUS_TEST_MEDIA=1` and run `swift test --build-system native -j 4 --disable-automatic-resolution` at the project root on Windows. The separate coach setup uses `node tools/test-practice-session.mjs` under `backend` with the same stack.
- At the project root, use `python tools/verify_firebase_workspace.py` with no arguments and again with each of `--booking`, `--coach-approval`, `--messages` and `--review-queue`. Run `python tools/verify_lounge_stream.py`. Under `backend`, set `NEXUS_TEST_BROWSER` to an installed Chromium browser and run `node tools/test-lounge-voice.mjs` and `node tools/test-lounge-voice.mjs --squad` separately.
- Stop the stack. Run `python tools/verify_auth_transport.py` and `python tools/verify_resources.py` at the project root. Under `backend`, run `npm test` and then `npm run test:restart`. Each starts its own emulators.

## iPhone and reachable-backend checks

1. On two iPhones on the same Wi-Fi, speak a different phrase in each direction. Test microphone denial, mute, deafen, headset or Bluetooth routing, an interruption, leaving and rejoining. Suspend one user during the call and compare the deadline on that device with the next Join.
2. Choose an iPhone video in Photos, check MP4 conversion and play it in the moderator preview. Replace a chosen file with an unreadable MP4 and verify the old video cannot be submitted. Check that Approve stays disabled when the moderator preview fails. Approve a playable clip, play it on the second phone and open it from a shared message. Pick a portrait and check that a private one stays hidden.
3. Lock and unlock the phone, relaunch it, and check Keychain recovery, sign-out, warning acknowledgement and the suspension screen. Check that opening Inbox after dismissing a profile conversation returns to the conversation list.
4. On iPhone and iPad, check light and dark appearance, VoiceOver, large text, keyboard entry, calendar time zones and moderation confirmation. Check bookmark and confirmation feedback with Reduce Motion on and off. Check that reading older messages keeps your place when a new message arrives. A native Xcode build and these UI checks require Apple's SDK.
5. The signed-in hosted demonstration needs the approved Firebase configuration, updated Firestore rules for report authorship, Realtime Database rules, indexes, trusted workers and authenticated Cloudinary gateway. The simulator workflow packages the app only. It does not deploy those rules or services. Hosted video transfer, quota and consented Analytics receipt require that environment. The local simulator configuration uses its host Mac's loopback address. The Windows emulator cannot be reached at that address from a separate phone or remote simulator.

GitHub and Revyl stayed closed. Spending was **BD 0**.
