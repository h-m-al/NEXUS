<p align="center">
  <img src="NEXUS/Assets.xcassets/NexusLaunchLogo.imageset/logo-3x.png" width="76" alt="NEXUS logo">
</p>

<h1 align="center">NEXUS</h1>
<p align="center"><strong>Good company. Better games.</strong><br>
A SwiftUI app for finding teammates, talking through a play and practising with a coach.</p>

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

## Quick start

Use an **Apple silicon Mac with Xcode 27** and an iPhone or iPad Simulator running iOS or iPadOS 26 or later. The projects use object version 110. Xcode 26 compatibility is unverified.

| Choose a run | Project and scheme | What it exercises |
| --- | --- | --- |
| Offline tour | `NEXUS-Class.xcodeproj` → **NEXUS** | Bundled video, local roles, saved state and a microphone check. No server or Firebase SDK download required. |
| Connected rehearsal | `NEXUS.xcodeproj` → **NEXUS**, Debug | Independent users, Firebase emulators, local media, security rules and two-person voice on the same Mac. |
| Hosted integration | Full project with a private client configuration | Real providers and trusted workers. The operator supplies access separately. |

### Try the app offline

1. Open `NEXUS-Class.xcodeproj`, select **NEXUS**, choose a simulator and press **⌘R**.
2. Select **Explore the local demo → Player → Fill sample details → Sign in to demo**.
3. In **Reels**, play *The second touch*. Tap **Save**, open **Saved**, then choose **Find Rocket League teammates**. Clear the game filter to return to the full catalogue.
4. Sign out in **Profile**. Repeat the login with **Coach** to open Studio or **Admin** to review fictional reports.

The projects share a bundle identifier. Use separate, fresh simulators for offline and connected runs to avoid restoring a previous role.

## Connected rehearsal

Install Python 3.10+, Swift 6.2+, Node.js 22+ with npm, and JDK 21 or later. Select the full Xcode installation in **Xcode → Settings → Locations → Command Line Tools**. Allow time for the first dependency and emulator downloads. The lockfile pins Firebase CLI 15.39.0.

**Start in the repository root.** Run one line at a time and stop on any error. No Firebase account or billing setup is needed for these local checks.

```sh
umask 077
shasum -a 256 -c SHA256SUMS
python3 -B review_mac.py verify
python3 -B classroom.py check
cd backend
npm ci --ignore-scripts --no-audit --no-fund
```

Choose **one** source of disposable logins. If the team supplied a private handout, keep it outside Git and run `ACCOUNTS="$HOME/NEXUS-Private/README.txt"` with its actual path. Otherwise, generate four emulator logins once. Keep that file off screen during the demonstration.

```sh
ACCOUNTS="$HOME/NEXUS-local-accounts.txt"
node tools/classroom.mjs create "$ACCOUNTS"
```

For an existing file, skip `create`. From `backend`, validate the accounts, then start a fresh session.

```sh
node tools/class-stack.mjs verify "$ACCOUNTS"
node tools/class-stack.mjs start "$ACCOUNTS"
```

Wait for **NEXUS ready on this computer**. Keep Terminal open. Run `NEXUS.xcodeproj` in Debug on two simulators. Confirm **Local Firebase emulator** before entering the private logins. Use **Log in** for each identity.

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
| Media | The [gateway](backend/media/highlight-gateway.mjs) checks identity and approval before serving private media. Hosted uploads use signed, authenticated Cloudinary delivery, MP4 only, up to 8 MiB. |
| Scheduling | Quotes use integer fils. Calendar reservations use versioned writes. A quote never charges a payment method. |

### Hosted configuration

Follow the [backend guide](backend/README.md) and [data contracts](backend/SCHEMA.md) before connecting to a real project. Keep the private client overlay outside the checkout. Only the trusted operator holds Cloudinary credentials and the approved worker policy. The public policy rejects hosted startup by design. A hosted media gateway requires validated HTTPS.

The full project pins Firebase Apple SDK **12.6.0**. Analytics stays off during rehearsal. Hosted event delivery, real email delivery and two-device microphone behaviour require independent checks. The local role selector never grants Firebase privileges.

## Verification

The Windows checks for the reviewed application inputs (`c6fff42164c9`) included 355 Swift tests with emulator fixtures, 67 backend tests and two independent synthetic-audio runs. The iPhone screenshots show the offline app. The full SDK build and connected iPhone and iPad tests require Xcode.

The Windows booking probe intermittently failed on cold emulator starts. One diagnostic recorded a timeout while reading availability. If availability is uncertain, use **Refresh** and check both calendars before submitting another change. Local response-loss tests recovered the confirmed opening without repeating the write.

Stop the interactive stack before running automated checks. Start in the repository root.

```sh
swift test --no-parallel
python3 -B -m unittest test_analytics
python3 -B -m unittest discover -s scripts
cd backend
npm test
npm run test:restart
npm run test:practice
npm run test:operators
cd ..
```

The default Swift run skips tests that need live local fixtures. See the [connected test instructions](backend/README.md#optional-interactive-regression-pass) to exercise those paths. The [native checklist](docs/NATIVE-CHECKS.md) covers device setup, role changes, accessibility and diagnostic evidence. Drag [NEXUS Motion](Samples/NEXUS-Motion.mp4) onto a simulator to import a sample into Photos.

On the Mac, run the following after the connected setup has cached the emulator binaries. Check both build logs for warnings. The four UI suites run in disposable projects that exclude Analytics. The first command below builds the full SDK project in Debug and Release.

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

The [contribution record](docs/CONTRIBUTIONS.md) links responsibilities to examples from the team's original commits and describes asset provenance and AI-assisted development. Git history preserves individual authorship.

## Credits and references

The team supplied the NEXUS identity and sample media. The separate import clip is synthetic. See the [Apple SwiftUI documentation](https://developer.apple.com/documentation/swiftui), [Firebase Apple SDK](https://github.com/firebase/firebase-ios-sdk/tree/12.6.0), [Firebase Emulator Suite](https://firebase.google.com/docs/emulator-suite), [WebRTC](https://webrtc.org/) and [Cloudinary](https://cloudinary.com/documentation/upload_images).
