<p align="center">
  <img src="NEXUS/Assets.xcassets/NexusLaunchLogo.imageset/logo-3x.png" width="76" alt="NEXUS logo">
</p>

<h1 align="center">NEXUS</h1>
<p align="center"><strong>Good company. Better games.</strong><br>
A SwiftUI app for finding teammates, talking through a play and practising with a coach.</p>

**[Instructor setup · Firebase-connected app](START-HERE.md)** · [Twelve feature checks](docs/READINESS.md#final-feature-list) · [Service status](docs/HOSTING.md)

## Run the assessed application

**Section 4 · Group 4 · Release 21 connected candidate · Folder 12** for IT8108 Mobile Programming. Use the same source for both devices. Only the team-supplied client overlay and approved fictional logins are separate.

1. Verify the ZIP and extract it locally. In Finder put the private `Hosted.xcconfig` beside `Configuration/HostedDefaults.xcconfig`. Keep the configured folder outside Git.
2. Open **NEXUS.xcodeproj → NEXUS** in Xcode 26.6 or 27, let Swift packages resolve, select an iOS 26+ simulator and press **⌘R**. Check the Firebase project against the private sheet. Missing settings block entry.
3. Sign in as Player on iPhone and Teammate on iPad. Confirm both identities in Profile and verify an approved two-way Inbox exchange. See the [instructor walkthrough](START-HERE.md#walkthrough) for both coaches and Admin.

**Assessment boundary.** Run uses Firebase Authentication, Firestore and Realtime Database. The local test action (⌘U) and the separate offline project are rehearsal paths. Protected Cloudinary delivery and privileged worker actions still require an independently verified service. See [what requires a live retest](docs/READINESS.md#release-21-retest).

<p align="center">
  <a href="#quick-start">Quick start</a> ·
  <a href="#connected-rehearsal">Connected rehearsal</a> ·
  <a href="#feature-guide">Feature guide</a> ·
  <a href="#architecture">Architecture</a> ·
  <a href="#verification">Verification</a> ·
  <a href="#team">Team</a>
</p>

<p align="center">
  <img src="docs/screenshots/welcome.png" width="204" alt="Welcome screen with the option to explore the local demo">
  &nbsp;
  <img src="docs/screenshots/reels.png" width="204" alt="The second touch playing in Reels with a shortcut to Rocket League teammates">
  &nbsp;
  <img src="docs/screenshots/voice.png" width="204" alt="Practice commons with the local microphone muted">
</p>

<p align="center"><sub>Welcome · Highlight Reels · Practice commons</sub></p>

Save a Rocket League clip and open **Play** to find squads for that game. Claim a seat, join the lounge muted, then leave voice without giving up the seat. For a longer practice session, compare coaches and agree on a time. The coach can attach a private checklist that stays with the booking.

All six screenshots come from the native iPhone Simulator running the offline build `remote-f841e0c1`. They show fictional data. The connected checks below use separate authenticated accounts.

## Hosted test status

[Retest the three classroom failures and six runtime warnings](docs/NATIVE-CHECKS.md#release-21-regressions) on both devices before acceptance. The prior Xcode 26.6 run passed seven of ten local methods. This corrected archive has no native result yet. It keeps all 17 native methods and the same Xcode 26.6 and 27 project files. Windows checks do not establish a native pass.

**Run and Test use different configurations.** ⌘R opens the hosted app in a configured project. ⌘U uses an isolated simulator app with ten local tests and no client overlay. The seven remaining methods use disposable Firebase emulators. From the unmodified extraction, use [the Mac verification procedure](docs/NATIVE-CHECKS.md#release-21-fast-path). Existing screenshots illustrate an earlier offline build. They cannot establish live access.

Private lounge entry requires a current seat **and** a current trusted grant. A failed service check preserves the seat and offers a retry. No public room replaces a private lounge. The server waits briefly for a simultaneous renewal and independently checks the next caller.

A missing squad write response now triggers one authenticated comparison with the saved membership and waitlist. A failed check, a changed sign-in or an explicit denial cannot confirm a new seat. The server checks trusted operations separately from protected media access. [Run the two-device retest](docs/READINESS.md#release-21-retest) and record the actual result before assessment.

**This archive awaits native validation.** The full app uses live Firebase for accounts, shared records, lounge membership and signalling. Render media was last recorded as disabled and its capacity through semester end remains unverified. Independent workers for private squad access, coach publication, achievement summaries and account enforcement are pending. Record each blocked flow separately. Earlier test clips are unavailable. The [combined service](docs/HOSTING.md#one-service-for-the-remaining-trusted-operations) is prepared locally. Activation is paused.

**[Mac walkthrough](docs/MAC-CLOUD.md)** · [Feature checks](docs/READINESS.md) · [Service operators](docs/ASUS-HOSTED.md) · [Physical voice](docs/VOICE-DEVICE.md)

## Quick start

Use an **Apple silicon Mac with Xcode 26.6 or 27** and an iPhone or iPad Simulator running iOS or iPadOS 26 or later. Both projects use the synchronized-folder format (77), Swift 5 language mode and iOS 26.0 deployment. Keep this format when Xcode offers to upgrade it. Run the native checks on each Xcode version before claiming a pass.

| Choose a run | Project and scheme | What it exercises |
| --- | --- | --- |
| **Hosted assessment** | `NEXUS.xcodeproj` → **NEXUS** | Same live Firebase configuration in Debug and Release. The separate client file is required. |
| Offline tour | `NEXUS-Class.xcodeproj` → **NEXUS** | Bundled video, local roles, saved state and a microphone check. No server or Firebase SDK download required. |
| Connected rehearsal | `NEXUS-Class.xcodeproj` → **NEXUS-Emulator**, Debug | Separate users, local Firebase emulators, simulated media storage, security rules and pairwise voice on the same Mac. |

### Test the hosted build

1. Verify [the clean archive](docs/MAC-CLOUD.md#check-the-archive) and use a fresh private extraction. Place the approved six-line client file at `Configuration/Hosted.xcconfig`, next to `HostedDefaults.xcconfig`. Keep it out of Git, the source ZIP and every Xcode target.
2. Open `NEXUS.xcodeproj`, choose **NEXUS** and an iPhone simulator. Allow the Firebase SDK download and press **⌘R**. Verify the **Firebase** label followed by the exact project ID in the private handout on the sign-in screen. If the setup message appears, [check the client file and rebuild](docs/MAC-CLOUD.md#recover-from-a-failed-launch).
3. Use the privately supplied fictional **Player** login. Repeat as **Teammate** on an iPad simulator with the developer laptop off. Compare the same authorized record on both. **Echo Rain** and **Nova Reed** are coach roles for comparison. **Admin** reviews reports and applications. Check account access privately before class.
4. Use an approved controlled inbox for new-account and password recovery checks. A fresh registration starts with ordinary privileges. Follow the [hosted walkthrough](docs/MAC-CLOUD.md) to test audio with a signed physical device. The evaluator needs no CLI login, server key, separate certificate or developer laptop to sign in.

### Try the app offline

1. Open `NEXUS-Class.xcodeproj`, select **NEXUS**, choose a simulator and press **⌘R**.
2. Select **Explore the local demo → Player → Fill sample details → Sign in to demo**.
3. In **Reels**, play *The second touch*. Tap **Save**, open **Saved**, then choose **Find Rocket League teammates**. Clear the game filter to return to the full catalogue.
4. Sign out in **Profile**. Repeat the login with **Coach** to open Studio or **Admin** to review fictional reports.

The projects share a bundle identifier. Use separate, fresh simulators for offline and connected runs to avoid restoring a previous role.

## Connected rehearsal

Install Python 3.10+, Swift 6.2+, Node.js 24 with npm, and JDK 21 or later. Select the full Xcode installation in **Xcode → Settings → Locations → Command Line Tools**. Allow time for the first dependency and emulator downloads. The lockfile pins Firebase CLI 15.39.0.

**Start in the repository root.** Run one line at a time and stop on any error. No Firebase account or billing setup is needed for these local checks.

```sh
umask 077
shasum -a 256 -c SHA256SUMS
python3 -B review_mac.py verify
python3 -B classroom.py check
cd backend
npm ci --ignore-scripts --no-audit --no-fund
```

Generate four disposable emulator logins once. Keep the output file outside the project and off screen. Never pass the hosted account handout to these scripts.

```sh
ACCOUNTS="$HOME/NEXUS-local-accounts.txt"
node tools/classroom.mjs create "$ACCOUNTS"
```

For a previously generated emulator file, skip `create`. From `backend`, validate the accounts, then start a fresh session.

```sh
node tools/class-stack.mjs verify "$ACCOUNTS"
node tools/class-stack.mjs start "$ACCOUNTS"
```

Wait for **NEXUS ready on this computer**. Keep Terminal open. Run the **NEXUS-Emulator** scheme in `NEXUS-Class.xcodeproj` in Debug from Xcode on both simulators. Use Xcode Run again after termination so the opt-in stays explicit. Confirm **Local Firebase emulator** before entering the disposable emulator logins. Use **Log in** for each identity.

| Try this with two clients | What to check |
| --- | --- |
| **Player + Teammate** · Play → Lounges | Join the same room, select each other and start voice on both clients. Test listen-only first. Check audible speech in both directions with separate audio routes. Use **Leave lounge** to remove membership. |
| **Player + Admin** · Reels → More → Report highlight | Report someone else's clip. Match the reference in **Admin → Reports**. Record a decision and check **Player → Profile → My reports** for the explanation. Staff notes must remain private. |
| **Player + Coach** · Coaches → My sessions | Compare Dune and Orbit. Request a Dune Coach opening and confirm it in Studio. Attach a practice plan. Orbit is for comparison. Complete a booking only after its scheduled end. |

**Stop** with Control-C in the server terminal. Relaunching the app preserves server records while the stack runs. Restarting the default stack resets the classroom session. If a port is busy, stop your earlier stack before retrying. Both simulators must use the same Mac because the servers bind to loopback.

## Feature guide

<p align="center">
  <img src="docs/screenshots/coaches.png" width="204" alt="The coaching marketplace with games and hourly rates">
  &nbsp;
  <img src="docs/screenshots/studio.png" width="204" alt="Coach Studio with a practice session">
  &nbsp;
  <img src="docs/screenshots/reports.png" width="204" alt="Admin workspace with reports and queue filters">
</p>

<p align="center"><sub>Browse coaches · Coach Studio · Moderation</sub></p>

| Feature | Where to start | What to try |
| --- | --- | --- |
| F01 · Highlight Reels | Reels | Preview and tag a clip, submit it for review, then comment and save. Other viewers only see approved uploads. |
| F02 · Squad matchmaking | Play → Squad finder | Filter by game, language and region. Fill the last seat, join the waitlist and free a seat to see promotion. |
| F03 · Live voice | Play → Lounges | Create a room, lock it or remove a member. Join muted, listen without capture, deafen and reconnect. |
| F04 · Gamer profile | Profile | Edit a handle, game, language and self-reported rank. View another player's permitted activity. |
| F05 · Marketplace | Coaches | Compare quotes, request a slot and review an alternative. The original reservation stays in place until acceptance. |
| F06 · Coach dashboard | Studio | Publish openings, review requests, propose times and inspect achievements earned from completed sessions. |
| F07 · Direct messages | Inbox | Manage invitations, check read receipts, clear your own history, block a contact or report one message. |
| F08 · Moderation | Reports · Verify | Review evidence, explain a decision and check the reporter's receipt. Approve or reject written coaching applications. |
| F09 · Settings | Profile | Choose System, Light or Dark, adjust motion and clip sound, manage privacy and retry failed saves. |
| F10 · Authentication | Log in · Account security | Register, request email verification or recovery, restore a session and sign out. |
| X1 · Find teammates | Reels → Saved | Carry the selected game's filter into Play and clear it to browse all squads. |
| X2 · Practice plan | Confirmed booking | Assign ordered drills as the coach. Only the two participants can open the plan, including after completion. |

## Architecture

The [app entry](NEXUS/NEXUSApp.swift) and [workspace](NEXUS/ContentView.swift) route each session to the appropriate SwiftUI screens. Feature models own navigation and pending edits. Services handle authentication, version checks and persistence. [Shared components](NEXUS/Shared) provide styling, motion and media controls.

| Responsibility | Implementation |
| --- | --- |
| Interface | SwiftUI navigation, lists, grids and forms adapt to iPhone and iPad. AVFoundation handles local media. |
| Accounts and data | [Swift services](NEXUS/Features/Discovery/Core) call Firebase REST APIs. Authentication identifies the user. Firestore stores profiles, clips, messages, reports and bookings. |
| Voice | Realtime Database controls lounge membership and signalling. The [WebKit client](NEXUS/Features/Discovery/Views/lounge-voice.html) connects two participants using WebRTC. Audio requires a network that allows direct peer connections. |
| Safety | [Firestore](backend/firestore.rules) and [Realtime Database](backend/database.rules.json) enforce access. Trusted workers handle privileged operations. A coach claim does not grant moderation access. |
| Media | The [gateway](backend/hosted/Gateway.mjs) checks identity and approval. The Cloudinary adapter supports signed, authenticated MP4 delivery up to 8 MiB. The [local gateway](backend/media/highlight-gateway.mjs) uses disposable storage. |
| Scheduling | Quotes use integer fils. Calendar reservations use versioned writes. A quote never charges a payment method. |

### Hosted configuration

The [backend guide](backend/README.md) and [data contracts](backend/SCHEMA.md) describe authorization and storage. Firebase Authentication, Firestore and Realtime Database use direct HTTPS requests. The app sends media requests only to the gateway selected in [hosted defaults](Configuration/HostedDefaults.xcconfig), which the setup checks compare with the [server destination](backend/hosted/media-origin.json). Keep provider signing credentials and trusted operator access server-side. No evaluator should run an operator command.

The full project pins Firebase Apple SDK **12.6.0**. Google Analytics collection stays off. **Admin → Reports → Community analytics** uses existing timestamped Firestore records for 24-hour and seven-day totals. Clip drafts can include failed uploads. A report decision can still be awaiting enforcement. Check counters, access and refresh behaviour on the hosted build.

## Verification

Use a separate clean extraction for automated tests. The [native inventory](docs/NATIVE-CHECKS.md#native-test-inventory) lists 17 distinct UI methods. These tests use offline or emulator fixtures. Verify genuine hosted sign-in, email delivery, two-client changes, Cloudinary video and physical audio separately. Historical measurements are in the [evidence matrix](docs/READINESS.md).

The earlier Windows booking probe intermittently failed on cold emulator starts. One diagnostic recorded a timeout while reading availability. If availability is uncertain, use **Refresh** and check both calendars before submitting another change. Local response-loss tests recovered the confirmed opening without repeating the write.

Install the locked backend dependencies as described under [Connected rehearsal](#connected-rehearsal). Stop the interactive stack before running automated checks. Start in the project root.

```sh
swift test --no-parallel
python3 -B -m unittest test_analytics test_cloud_preparation
node --test backend/tests/voice-recovery.test.mjs
python3 -B -m unittest discover -s scripts
cd backend
npm test
npm run test:restart
npm run test:practice
npm run test:operators
cd ..
```

The default Swift run skips tests that need live local fixtures. See the [connected test instructions](backend/README.md#optional-interactive-regression-pass) to exercise those paths. The [native checklist](docs/NATIVE-CHECKS.md) covers device setup, role changes, accessibility and diagnostic evidence. Drag [NEXUS Motion](Samples/NEXUS-Motion.mp4) onto a simulator to import a sample into Photos.

On the Mac, run the following after the connected setup has cached the emulator binaries. Check both build logs for warnings. The four UI suites run in disposable projects that exclude Analytics. The first command below builds the unconfigured full SDK project in Debug and Release. For compiled private settings, follow [the hosted build checks](docs/MAC-CLOUD.md#optional-verified-build-route).

```sh
python3 -B mac_full_build.py
python3 -B review_mac.py demo --device both
python3 -B review_mac.py accessibility --device both
python3 -B review_mac.py connected --device both
python3 -B review_mac.py enforcement --device both
```

## Team

**Bahrain Polytechnic · IT8108 Mobile Programming · Section 4 · Group 4**

| Contributor | Feature responsibility | Independent testing |
| --- | --- | --- |
| Hussain | Reels, coach dashboard, saved-clip search and practice plans | Voice and moderation |
| Hasan | Gamer profiles and messaging | Reels and settings |
| Raed | Matchmaking and settings | Profiles and coach dashboard |
| Sayed | Marketplace and authentication | Matchmaking and messaging |
| Mohammed Almeshari | Voice lounges and moderation | Marketplace and authentication |

The [contribution record](docs/CONTRIBUTIONS.md) links responsibilities to examples from the team's original commits and describes asset provenance and AI-assisted development. The original Git repository preserves individual authorship. This archive contains source only. Compare the tested source against the repository before sharing a revision.

## Credits and references

The team supplied the NEXUS identity and sample media. The separate import clip is synthetic. See the [Apple SwiftUI documentation](https://developer.apple.com/documentation/swiftui), [Firebase Apple SDK](https://github.com/firebase/firebase-ios-sdk/tree/12.6.0), [Firebase Emulator Suite](https://firebase.google.com/docs/emulator-suite), [WebRTC](https://webrtc.org/) and [Cloudinary](https://cloudinary.com/documentation/upload_images).
