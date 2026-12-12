# Run NEXUS Sprint 2

Use the directory containing `Package.swift` and `NEXUS.xcodeproj`. The independent Xcode bundle ID is `BP.NEXUS.Sprint2`. The submitted Sprint 1 revision is `51011f1eb11f85236fbc9a8576ca6ab4aebbee33`. This individual checkout is `sprint2/almeshari-moderation`. Its shared baseline is `d8728ae780e774db3955ea290a6184e75c93f3d9` on `sprint2/integration`.

## Run on a Mac

1. Use full Xcode compatible with the project's Xcode 27 format, an installed iOS 26+ runtime and the shared **NEXUS** scheme. Open `NEXUS.xcodeproj`. Allow Swift Package Manager to resolve the pinned Firebase iOS SDK 12.6.0 and its dependencies. First-time native setup needs Internet for those public dependencies.
2. Select an iPhone simulator and press Run. Repeat on an iPad. The dark-square N icon also appears on the system launch screen. **Explore the local demo** provides separate Player, Coach and Admin examples that work with bundled sample content. On first entry, select a role, tap **Fill sample details**, then **Sign in to demo**. If the app opens an existing Player session, tap **Profile → Switch role → Admin** to open Reports. **Verify** opens coach applications. The last selected local role persists across launches.
3. To test real account and database protocols on your Mac, start the three Firebase emulators in the source `backend` directory. See its README for prerequisites and `npm ci`, `npm test` and `npm start`. Leave the stack running while the iOS Simulator is open. The signed-out landing displays the email sign-in and registration controls. Use a fictional address and a new test password. Local Debug on the simulator defaults to `demo-nexus` loopback ports 9099, 8080 and 9000. A physical iPhone's loopback is the iPhone itself. Packaged simulator builds disable loopback and open the local demo landing if hosted settings are absent.
4. Submit a report or apply for coaching. Sign out, sign in with a different authorized reviewer, open the queues, read the evidence and record a decision. Promote a **disposable emulator account only** using the backend README. Sign in again to receive its new claim. Record an owner’s view and a denied ordinary-user action without exposing tokens. For an approved applicant the emulator operator can run `node tools/fulfill-demo-coach.mjs <applicant-UID>` from `backend/`. Sign out and sign in to receive a new token showing Verified coach. This role does not grant moderator access. Open the same lounge on two accounts to observe join and leave events. A stream reconnects after a transient disconnect. The membership record persists until an explicit leave. Voice audio transport remains pending.
5. Exercise bundled tactical clips, inbox, LFG, coach availability, booking and practice through the local personas. These demonstrations have local storage. They do not silently acquire the privileges or records of a Firebase account.

## Configure an approved shared environment

Keep the offline demo usable when provider configuration is absent. Only the team owner should authorize a live connection. Register the iOS bundle ID above in the approved Firebase project. Enable email/password authentication, Firestore and the team's RTDB, review the supplied rules with a second person, and follow the least-privilege team setup in `backend/README.md`. Deployment, billing and invitations are owner actions.

Copy `Configuration/Local.xcconfig.example` to the ignored `Configuration/Local.xcconfig`. Set the public Firebase project ID and the project's iOS-compatible Firebase Web API key together. Xcode inserts these into `Configuration/Info.plist` at build time. The key identifies the Firebase project; database authorization comes from verified tokens and server rules. In the scheme environment you can set `NEXUS_FIREBASE_PROJECT_ID`, `NEXUS_FIREBASE_WEB_API_KEY` and optional `NEXUS_FIREBASE_DATABASE_URL` instead. Use the HTTPS RTDB URL shown in the Firebase console. For a URL written in an xcconfig, spell the scheme as `https:/$()/` to preserve the two slashes through Xcode's comment syntax. Never place an admin key, sign-in token or a password in the app.

**Cloudinary.** The normal playback path uses the four bundled MP4s. To exercise the public CDN on demand, fill only `NEXUS_CLOUDINARY_CLOUD` with the cloud name. A trusted operator prepares catalog media under `nexus/sprint2/<catalog-id>` using the signed ingest instructions in `backend/README.md`. The app sends no Cloudinary secret. A failed remote clip offers retry or the bundled copy. Verify on a real configured account before claiming a provider upload or playback.

**Analytics.** The Apple application target links the official `FirebaseAnalyticsCore` and `FirebaseCore` products. To enable the option, place the approved bundle-matched Apple `GoogleService-Info.plist` under the synchronized `NEXUS/` group locally. It is ignored by Git and excluded from the archive. On the landing or in Settings → Usage data, explicitly enable collection. IDFV, automatic screen reporting, and ad-personalization signals are disabled by default. NEXUS sends an unparameterized `clip_play_requested` event. It does not attach player identifiers, messages or report evidence to that event. To check receipt after authorization, use an iOS simulator and the Firebase Analytics DebugView launch flag `-FIRDebugEnabled`. Disable collection afterward. The Firebase emulator suite does not provide Analytics DebugView. [Firebase Analytics collection controls](https://firebase.google.com/docs/analytics/ios/configure-data-collection)

## Portable verification

```sh
swift test --disable-automatic-resolution --disable-dependency-cache --manifest-cache none --cache-path .build/cache --config-path .build/config --security-path .build/security
python tools/verify_resources.py
```

Swift 6.2+ is required. The portable package exercises Foundation logic without downloading the Apple SDK. Resource checks inspect the Xcode configuration, asset formats, semantic color contrast and media. They do not launch the app. For native compilation, packaging, two-device launch and manual accessibility checks, use the [simulator guide](APPETIZE_BUILD_GUIDE.md).

## Start a personal contribution

Use the four role guides in the separate delivery package. Preserve the shared service boundary and use the assigned Figma feature frames. Keep assessment reports, provider credentials, emulator exports, `.git` internals and local build artifacts out of Git.
