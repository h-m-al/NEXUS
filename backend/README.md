# Sprint 2 backend

The shared source supports local Firebase Authentication, Firestore and Realtime Database through the official Emulator Suite. Start here for a team demo. Each emulator account is disposable. A running emulator process retains its data when a client signs out or relaunches. A fresh default process starts empty.

## Run the local stack

1. Install Node.js 22 or newer, npm and JDK 21 or newer. Confirm `node --version`, `npm --version` and `java -version`; select a modern JDK if Windows resolves an older Java installation. This delivery was tested with Node 24.20.0 and JDK 25.0.3.
2. In a terminal open the extracted application source folder and change into `backend`. Run the following commands. The first install downloads the locked CLI dependencies. The first emulator run also downloads the official emulator binaries. A Firebase login, payment or real project is unnecessary.

```sh
npm ci --ignore-scripts --no-audit --no-fund
npm test
npm start
```

On Windows use `npm.cmd` if PowerShell's script policy prevents the npm script from running. `npm test` opens the three loopback servers, runs the tests and shuts them down. `npm start` opens a new local session for the app. Run one stack at a time. If the ports are occupied, finish the first session with Ctrl+C before starting another. Run the emulators on the same Mac as the iOS Simulator when testing the app's loopback configuration.

| Service | Loopback port | Purpose |
| --- | --- | --- |
| Authentication | 9099 | Email/password registration, sign-in and identity tokens |
| Firestore | 8080 | Reports, coach applications, reviewer decisions and private preferences |
| Realtime Database | 9000 | Authorized presence reads, joins and leaves in a named lounge |
| Emulator Hub | 4400 | Local service discovery |

The local project ID is `demo-nexus`. Its RTDB namespace is `demo-nexus-default-rtdb`. Keep the 127.0.0.1 bindings from `firebase.json`. Emulator tokens and the emulator-only owner fixture have no production authority.

## Run the connected demo

From `backend`, use `npm start` with the installed Firebase CLI and emulator binaries. The command starts Auth, Firestore, RTDB, the trusted seat, moderation and coach workers, and a private clip server on loopback port 8787. In another terminal run `npm run demo:seed`. It creates two fictional players, one independently approved coach, a moderator, shared profiles and three openings for tomorrow. Running it again reuses those accounts. The generated sign-ins and player IDs are in the two ignored JSON files under `.runtime`.

With that stack running, set `NEXUS_TEST_EMULATORS=1` and `NEXUS_TEST_MEDIA=1` before running SwiftPM from the project root. The clip test sends a real bundled MP4 through the same service as the app. The standalone `npm test` and `npm run test:restart` each require the standard emulator ports to be free.

The iOS Simulator reaches the emulators on its Mac's loopback interface. The media handler checks the caller's Firebase access before reading a clip and checks draft ownership before accepting an upload. Local video bytes live under `.runtime/media`; Firestore holds clip metadata. A hosted build expects the team's `highlightMedia` HTTPS handler in the selected Firebase project's `us-central1` region, a restricted signed Cloudinary video preset, and server-side credentials. The handler uses authenticated originals and never gives the app an upload secret. Hosted setup, quota and end-to-end delivery require the project owner. The local squad, coaching and moderation workers use emulator-only authority. They need equivalent trusted execution before a hosted rollout.

## Connected squad lounges

`npm start` runs the local emulators and the trusted squad worker together. If the three emulators are already running, set the three loopback host variables listed below and run `node tools/sync-squad-lounges.mjs` under `backend`. The worker accepts only the local demo project and does not listen on a port. Firebase authenticates the app's own account for each seat, waitlist, presence and signaling request.

The worker reads the six catalog rosters and the rosters of player-created squads every half-second. Players can publish a squad with 2–16 seats. Its creator takes the first seat in the same write. The finder supports title, host, game or goal text, game, rank, language, play style and joined-only filters. An older roster's members retain their seats. A full squad's waitlist promotes its first account when a seat opens. The server restricts each squad lounge to its seated players, including when someone types its ID directly. Grants expire after 15 seconds if updates stop. Ordinary rooms continue to work independently. A hosted environment would need its own trusted worker.

## Two-client lounge voice check

Start the local stack. In a second terminal under `backend`, set `FIREBASE_AUTH_EMULATOR_HOST=127.0.0.1:9099`, `FIRESTORE_EMULATOR_HOST=127.0.0.1:8080`, and `FIREBASE_DATABASE_EMULATOR_HOST=127.0.0.1:9000`. Use the project’s Swift compiler and set `NEXUS_TEST_BROWSER` to the executable path of an installed Chromium-based browser. Run `node tools/test-lounge-voice.mjs`.

Two disposable browser profiles load the bundled lounge client. Each receives a different synthetic microphone signal. The test measures the decoded remote audio, checks mute and deafen, cancels and confirms leaving, and rejoins with microphone permission denied. A separate Swift client submits a report and an authorized reviewer suspends the target through the app services. The test compares the private return time in the voice page, the report receipt and the next Join attempt. The iOS app uses WebKit's WebRTC implementation and keeps Firebase tokens in Swift. Realtime Database rules restrict setup to the two selected room members. Each client checks access during the call and stops on failure. Only connection details and a session timestamp pass through Firebase. The media connection needs a direct network route between the devices.

## Individual moderation queue indexes

The reviewer’s pending filter orders the oldest creation time first. Each terminal outcome orders the latest decision time first. The app reads at most 26 documents per default 25-row page, with document name as a deterministic tie-breaker. It never downloads the backlog to compute a total. The individual branch includes four composite indexes in `backend/firestore.indexes.json`, referenced by `backend/firebase.json`. Existing data and the original unfiltered listing remain compatible.

For a later approved live installation, review the existing project indexes first and add these four definitions without deleting unrelated indexes. From `backend` an authorized owner can use `firebase deploy --only firestore:indexes --project <approved-development-project-id>` after merging the proposed definitions with the project’s complete manifest. Wait for all four indexes to show Enabled before testing in that project. The local emulator does not enforce production composite-index readiness. No live indexes were deployed during this exercise.

With an otherwise empty local suite running, execute `python tools/verify_firebase_workspace.py --review-queue` from the repository root. The probe uses ordinary Firebase accounts with a reviewer fixture. It covers equal-time pagination, terminal histories and unauthorized users without needing a production project.

To exercise private squad preferences with the Swift app clients, start the same three local emulators with `npm start`. From the source root run `NEXUS_TEST_EMULATORS=1 swift test --filter PrivatePreferencesJourneyTests`. In PowerShell, set `$env:NEXUS_TEST_EMULATORS='1'` first. The test registers two disposable accounts, restores the first account's preferences after sign-in and joins its suggested room.

With the same Swift emulator flag enabled, run `swift test --filter ConnectedHighlightJourneyTests` for private likes, bookmarks and a catalog clip report resolved by a separate moderator.

With the emulator flag enabled, `swift test --filter ConnectedSquadJourneyTests` races two accounts for the last place in Bahrain doubles and checks the linked lounge after a player leaves the squad. Use a fresh emulator suite or an empty Bahrain doubles roster.

To check a connected practice plan, run `npm run test:practice` from `backend` with the local emulator stack stopped. The fixture signs in two verified coach accounts and uses the Swift app services to book, confirm, attach, replace and remove a plan. The player signs back in to read the saved drills.

## Permanent bans in the local demo

Start from the backend directory with `npm start`. The Auth, Firestore and Realtime Database emulators and the trusted account ban worker use loopback and the `demo-nexus` project. For an already running manual suite, run `npm run worker:bans` in a separate terminal. Only the local worker uses the emulator's administrative credential.

In **Reports**, open a pending report with another player's verified account ID, choose **Permanent account ban**, enter a reason and confirm. The receipt initially shows **Account ban awaiting enforcement**. The worker sets access markers used by Firestore and Realtime Database, disables the Auth user, revokes refresh credentials and removes lounge presence. The receipt shows **Permanent account ban** and its enforcement time once all steps succeed. A failed step is retried. A nonexistent target produces **Account ban unavailable**. The separate **Lounge suspension (7 days)** continues to affect lounge joins only.

On a running suite, set `NEXUS_TEST_EMULATORS=1` and run `swift test --filter ConnectedPermanentBanTests` from the source root. The test uses four disposable accounts, including a reviewer, and verifies both a previously issued token and a fresh login. The local worker must be running for this test.

### Seven-day account suspension

Choose **Account suspension (7 days)** and confirm to restrict all connected NEXUS features. **Lounge suspension (7 days)** remains the narrower option. The trusted worker uses the report's server decision time to calculate the deadline. Firebase Auth can still identify a temporarily suspended player so the app can display their private return time. Both databases reject feature requests made with existing or new tokens while the deadline is active. The signed-in app rechecks on foreground, while visible, and when the player taps **Check account access**.

Both databases compare the deadline with their own server clocks. Access resumes at expiry without an operator or worker re-enabling any Auth account. Newer or permanent restrictions take precedence. For an accelerated disposable test, set `NEXUS_TEST_EMULATORS=1` and run `swift test --filter ConnectedAccountSuspensionTests` with the local suite and worker running. The test verifies the seven-day deadline first, then moves just its fixture's deadlines near the present and waits for real server-clock expiry.

## Cold recovery check

Stop any manual emulator session, then run `npm run test:restart`. The first process creates disposable identities, records a terminal moderation decision and joins a lounge, exports all three service stores, and shuts down. A fresh process imports them and signs in again to verify the original UID, reviewer UID, terminal status, two server timestamps and membership. The driver cleans its uniquely allocated `.runtime` subdirectory. Keep real user data out of this test.

## Rehearse a two-account review

1. Start the emulators and open the app's connected workspace. Register two different fictional email/password accounts. Keep credentials local. Use one as the applicant and one as the reviewer.
2. In a second terminal, opened inside `backend`, run the following with the registered reviewer address. This helper connects only to the local Auth emulator, preserves other existing claims, and can be run twice.

   ```sh
   node tools/grant-demo-reviewer.mjs reviewer@example.test
   ```

3. Sign out of the reviewer account and sign back in to obtain its new ID token. The applicant submits a report with a reason and evidence, or a coach application with a display name, game and statement. The reviewer opens the queue and accepts a final decision. Sign in again as the applicant and check the result by document ID. A reviewer must use another authorized reviewer for their own submission.
4. The local trusted-services runner automatically checks approved coach applications. It rechecks the applicant and independent decision, publishes the approved name and game, preserves existing rates and claims, and records completion after the coach role is issued. The applicant can sign out and back in to enter Studio. Pending or rejected applications stay outside the coach workspace. Run `python tools/verify_firebase_workspace.py --coach-approval` from the repository root to exercise the app’s full apply, approve and fresh sign-in path against a started local emulator suite.
5. Keep the simulator product, device, OS, commit, date and outcome with actual screenshots. The Windows verification exercises services and data contracts. A native build is a separate check.

## Connect the team's real project later

The project owner performs the following after team approval. Use one team-owned Firebase project. Each member signs in to their own account. Keep admin console access separate from player, coach and reviewer identities inside the application.

1. In Firebase Console select the agreed project, check its current plan and usage limits, and retain the zero-cost plan. If the console requires billing or requests an upgrade, pause that live operation and continue locally.
2. Register the iOS app with the bundle identifier from the Xcode target. Enable the Email/Password sign-in provider. Create Firestore in Native mode and a Realtime Database instance in the approved region. Record the exact project ID and the full RTDB URL shown in the console. Region-specific database hostnames can differ. Deliver only public client configuration privately to authorized testers.
3. Review the team's existing rules before replacement. This package grants access only to the documented collections and paths. Use `firestore.rules` for Firestore and `database.rules.json` for RTDB. First run `npm test`, use a team-owned development project to verify legitimate reads/writes and owner/reviewer separation, and obtain owner approval before publishing either ruleset. Publishing is an external operation.
4. A named, authorized administrator provisions a real reviewer custom claim `moderator: true` with the Firebase Admin SDK in a trusted environment. Preserve any other claims, verify the account UID with the owner, then sign out and back in. The local grant script works only with the demo emulator. For coach fulfillment, an authorized maintainer must verify the real project, exact applicant UID and immutable approved application and its independent reviewer, whitelist the public listing fields, and grant only the coach claim through the Admin SDK. Serialize trusted claim changes and verify a refreshed token. Use a managed server identity where available. The provided CLI is confined to the emulator and cannot perform this live operation.
5. The Firebase project owner invites named members using **Project settings → Users and permissions** or the corresponding Google Cloud IAM page. Start with read-only access for members who only inspect settings. Grant product-specific roles only when a task needs them. Limit IAM changes, production rules publication, custom-claim administration and secret handling to designated maintainers. Team members can work with the shared schema locally without project-admin access.
6. Configure the real iOS client with `NEXUS_FIREBASE_PROJECT_ID` and `NEXUS_FIREBASE_WEB_API_KEY` together. Use the registered application’s client API key, never a server key. If required, set `NEXUS_FIREBASE_DATABASE_URL` to the exact HTTPS default-database URL from the console, such as `https://<project>-default-rtdb.<region>.firebasedatabase.app`. For local simulator development omit the live settings and select the emulator workspace. See the app setup guide for selecting the scheme. Sign in with test identities and run the same cross-account rehearsal on a test dataset. Document app version, project, rules revision and observed results. Never copy an admin JSON key into the app, the repository, a team ZIP or chat.
7. If the owner enables Analytics, use the native app's consent and configuration flow. Confirm approved events in a test property with DebugView. Do not send email, UID, report text, chat content or voice-room membership as analytics parameters. Firebase Analytics has no Local Emulator Suite service; local rules tests cannot verify an Analytics event reached Google.

[Firebase Emulator Suite](https://firebase.google.com/docs/emulator-suite/install_and_configure) · [Firebase project access](https://firebase.google.com/docs/projects/iam/roles) · [Custom claims](https://firebase.google.com/docs/auth/admin/custom-claims) · [Publishing rules](https://firebase.google.com/docs/rules/manage-deploy) · [Analytics for Apple platforms](https://firebase.google.com/docs/analytics/get-started?platform=ios)

## Cloudinary storage and delivery

The trusted-operator adapter in `media/upload-clip.mjs` signs and submits an MP4, verifies the returned asset ID, format, version and delivery type, and emits its versioned HTTPS CDN URL. The upload secret stays on the operator's machine. The catalog uploader processes operator-approved media. The signed-in community feed uses the authenticated media gateway described above.

1. The account owner selects a team-owned Cloudinary environment and checks its current free allocation, permissions and plan. Only use media that the team owns or may publish. If team seats are unavailable within the budget, designate one uploader. Never share that person's password.
2. Create a **signed** upload preset for video. Restrict formats to MP4 and enforce the agreed size limit in the provider preset where supported. Avoid incoming transformations that change the format or public ID. Keep inbound unsigned uploads disabled. The local adapter limits inputs to 8 MiB and rejects an unexpected container signature. Provider-side media validation and rights review are still required.
3. On the designated trusted machine, copy `provider.env.example` to a local ignored file such as `.env.local`. Fill only the Cloudinary values. Keep the API secret and API key outside the iOS target. The public cloud name can be configured in the app for optional playback.
4. After approval for an actual upload, run the command below from `backend`. The staged catalog includes `val-retake`, `apex-ring`, `rl-backboard` and `ow-peel`. For new material, coordinate a stable catalog ID with the feed owner. Overwrite is disabled; check the existing asset before changing a published catalog entry.

```sh
node --env-file=.env.local media/upload-clip.mjs val-retake ../NEXUS/Features/Discovery/Media/val-retake.mp4
```

5. Verify that the printed public ID is `nexus/sprint2/val-retake`; compare the provider version and play the delivered file on a simulator or device. Retain the receipt and observed result privately. The standard public delivery path is `https://res.cloudinary.com/<cloud-name>/video/upload/nexus/sprint2/val-retake.mp4`. For reproducible evidence, use the returned versioned URL.

`npm run test:media` exercises multipart signing, expected provider metadata, HTTPS output, validation and upstream failure using a substitute in-memory transport. No hosted account, upload, CDN playback or quota was exercised by those tests.

[Cloudinary upload signatures](https://cloudinary.com/documentation/authentication_signatures) · [Upload presets](https://cloudinary.com/documentation/upload_presets) · [Cloudinary plan information](https://cloudinary.com/pricing)
