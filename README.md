# NEXUS

**Find a squad, practise together and learn from a replay.** NEXUS is a SwiftUI app for iPhone and iPad. A player can save a clip, find teammates for that game and join voice without losing a squad seat. Coaching, private messages and moderation share the same account boundaries.

IT8108 Mobile Programming · Section 4 · Group 4

## Choose a first run

| Goal | Open in Xcode | What to expect |
| --- | --- | --- |
| Explore offline | `NEXUS-Class.xcodeproj` | Local sample content, three demo roles and an on-device microphone check. No SDK download, cloud login or two-way call. |
| Rehearse together | `NEXUS.xcodeproj` | Debug Simulator plus the local stack below. Independent sign-ins, real emulator rules, shared records, local media and two-client WebRTC. |
| Check hosting | Full project with the team's external client configuration | Requires owner-operated services. No live credentials or operator access ship here. |

Use **one project at a time**. Both share the same app sources, bundle ID and **NEXUS** scheme. Give offline and connected runs separate, fresh simulators so a saved role or Keychain session cannot confuse the demonstration. For the offline route, choose **Explore the local demo → Player → Fill sample details → Sign in to demo**.

### Mac prerequisites

- Apple silicon Mac, full Xcode 27, command-line tools selected and a standard iPhone and iPad simulator on iOS/iPadOS 26 or later. The project format is 110. The native runner checks Xcode 27 or later. Xcode 26 compatibility is unverified.
- Python 3.10+, Swift 6.2+, Node.js 22+ (24 used for Windows testing), npm and JDK 21+. Allow first-run downloads for Swift packages, npm and the official emulator binaries. Use the supplied lockfile. The emulator tooling is pinned to Firebase CLI 15.39.0. Java 21 works with this version. The CLI warns about a future Java 25 requirement.
- The full project pins Firebase Apple SDK **12.6.0** with FirebaseCore and FirebaseAnalyticsCore. The app's shared services use Firebase REST APIs. Firebase CLI **15.39.0** is local to the backend. Analytics registration and event delivery remain pending. Collection must remain disabled for rehearsal.

### Connected classroom setup

Extract the entire folder to local storage. For the assessed rehearsal, keep the separately supplied private `README.txt` **beside** this folder. Do not open it in a shared window. Start Terminal in the folder containing this file and the Xcode projects.

```sh
umask 077
shasum -a 256 -c SHA256SUMS
python3 -B review_mac.py verify
python3 -B classroom.py check
cd backend
npm ci --ignore-scripts --no-audit --no-fund
node tools/class-stack.mjs verify "../../README.txt"
node tools/class-stack.mjs start "../../README.txt"
```

Run one line at a time. The checksum list applies to the untouched ZIP extraction. Stop if a check fails. **verify** uses disposable test data and exits. **start** seeds a fresh session. Wait for **NEXUS ready on this computer** and keep Terminal open. If you have no private handout, create your own local emulator-only file with `node tools/classroom.mjs create "$HOME/NEXUS-local-accounts.txt"` from `backend`. Use that absolute path in place of `../../README.txt` in both commands. The tool refuses to overwrite an existing file.

1. In Xcode open **NEXUS.xcodeproj**, select **NEXUS**, choose a fresh iPhone and press **⌘R** using Debug. Check for **Local Firebase emulator** on the sign-in screen. Use the Player login from the private file.
2. Select a fresh iPad on the same Mac and run again. Sign in as Teammate, Coach or Admin as needed. For voice, each participant opens **Play → Lounges** and joins the same room muted. Select the other participant to start voice on both clients. Test listen-only before giving microphone permission.
3. For moderation, use **Reels → ••• More → Report highlight** on a clip you did not publish. Note its reference. Admin opens **Reports** and records a decision. The reporter checks **Profile → Profile section → My reports**. Private staff context must stay hidden.
4. For bookings, compare Dune Coach with Orbit Coach. Use **Dune Coach** for interactive acceptance. Orbit is a comparison listing. A session can only be completed after its real end. Keep the stack running throughout the booking and review.

**Stop** with Control-C in the server terminal. Signing out or restarting an app preserves server records during that session. Restarting the default stack creates fresh records. If a port is busy, stop your own earlier stack before retrying. Keep the emulators on the simulator's Mac. A phone cannot reach another machine through its own loopback address.

## Feature map

| Area | Where to begin | Important behaviour |
| --- | --- | --- |
| F01 · Highlight Reels | Reels | Watch, open a creator, discuss, save, tag and preview. Retry failed submissions. Only approved user uploads reach other players. |
| F02 · Squad matchmaking | Play → Squad finder | Filter by game, region and language, create a squad, fill seats, queue and promote the next eligible member. |
| F03 · Live voice | Play → Lounges | Join muted, listen, deafen or leave. Hosts manage access. A call connects two members. Leaving voice preserves the squad seat. |
| F04 · Gamer profile | Profile | Edit the handle, bio, game, language and self-reported rank. Public activity follows the viewer's permissions. |
| F05 · Coaching | Coaches → Browse coaches | Compare game, price and openings. Manage the booking in My sessions. Quotes use integer fils. No payments are processed. |
| F06 · Coach dashboard | Studio | Publish openings, decide requests, propose alternatives and record completed sessions. Achievements use completed activity. |
| F07 · Messaging | Inbox | Manage invitations, chat, view receipts, clear only your copy, block and report selected evidence. |
| F08 · Moderation | Reports and Verify | Review reports, choose reasons, handle content and account restrictions and decide written coach applications. Approval grants coaching access. Ranks remain self-reported. |
| F09 · Settings | Profile | Choose appearance, motion, clip sound, profile visibility, contact permissions and blocked accounts. |
| F10 · Authentication | Account entry and Account security | Register, verify email, reset a password, restore a session and sign out. Local role choices never assign Firebase claims. |
| X1 · Find teammates | Saved highlight | Open squad search with the clip's game selected and clear the filter. |
| X2 · Practice plan | Confirmed session | The assigned coach edits ordered drills. Only the two participants can read them, including after completion. |

## Architecture and privacy

- [App entry](NEXUS/ContentView.swift) chooses the workspace. SwiftUI navigation, observable state and feature-specific services separate screens from business rules. [Shared components](NEXUS/Shared) implement colours, text styles, layout, motion and playback behaviour.
- [Discovery services](NEXUS/Features/Discovery/Core) handle authenticated requests, session restoration, pagination and versioned writes. Firestore stores structured records. Realtime Database carries room membership, presence and signalling. WebRTC handles the audio. Server claims and rules enforce access.
- [Backend guide](backend/README.md) and [data contracts](backend/SCHEMA.md) cover emulator ports, service workers, gateway controls and hosted prerequisites. Hosted playback requires a trusted HTTPS gateway and authenticated Cloudinary delivery. A local MP4 exchange provides no evidence of a hosted transfer.
- Do not add client overlays, account files, Apple client plists, API secrets, signing material or real test evidence to Git. Verified configuration is supplied outside the project. Use only fictional identities in classroom tests.

## Verify before demonstrating

Stop the interactive stack. From the project root, run each check separately. The full SDK check builds Debug and Release and reports warnings. The four native suites run in disposable copies without the Analytics SDK. Neither source verification nor a successful build proves that a UI scenario ran.

```sh
python3 -B mac_full_build.py
python3 -B review_mac.py demo --device both
python3 -B review_mac.py accessibility --device both
python3 -B review_mac.py connected --device both
python3 -B review_mac.py enforcement --device both
```

For portable logic and security tests use `swift test --no-parallel`, `python3 -B -m unittest test_analytics` and `python3 -B -m unittest discover -s scripts`. In `backend`, use `npm test`, `npm run test:restart`, `npm run test:practice` and `npm run test:operators`. Follow the [native checklist](docs/NATIVE-CHECKS.md) for test isolation, the twelve live checks and accessibility. The import sample is [NEXUS Motion](Samples/NEXUS-Motion.mp4). Drag it onto the simulator to import it into Photos. Use it only in a permitted test environment.

## Credits and references

See [contributions and assisted development](docs/CONTRIBUTIONS.md) for team responsibilities, retained contributions and attribution. Primary dependencies and interfaces include [Apple SwiftUI](https://developer.apple.com/documentation/swiftui), [AVFoundation](https://developer.apple.com/av-foundation/), [Firebase Apple SDK](https://github.com/firebase/firebase-ios-sdk/tree/12.6.0), [Firebase Emulator Suite](https://firebase.google.com/docs/emulator-suite), [Cloudinary](https://cloudinary.com/documentation/upload_images), and [WebRTC](https://webrtc.org/).

