# NEXUS backend

The app uses Firebase Authentication, Firestore and Realtime Database. The `demo-nexus` project is disposable. All classroom endpoints bind to loopback. Use the same Mac for the server and both Simulator clients. No Firebase CLI sign-in is needed for this path.

## Start or verify

Follow the [project setup](../README.md) for the four-role classroom. For independent development use Node.js 22+, npm and JDK 21+. Start in this folder. Run one stack at a time.

```sh
npm ci --ignore-scripts --no-audit --no-fund
npm test
npm run test:restart
npm run test:practice
npm run test:operators
```

The first three test commands manage their own emulator processes. The operator tests exercise the hosted modules with controlled inputs. To add the real emulator media cycle, run the operator suite with `NEXUS_LOCAL_GATEWAY_TEST=1` and the local emulator variables below.

### Optional interactive regression pass

Run `npm start` and wait for Auth, Firestore, RTDB, the room, moderation and coach workers and the media gateway. Keep them running. In a second Terminal, start in this folder and run the following. Use a disposable session. The test suite creates fictional accounts and records.

```sh
export FIREBASE_AUTH_EMULATOR_HOST=127.0.0.1:9099
export FIRESTORE_EMULATOR_HOST=127.0.0.1:8080
export FIREBASE_DATABASE_EMULATOR_HOST=127.0.0.1:9000
export GCLOUD_PROJECT=demo-nexus
npm run test:media
NEXUS_LOCAL_GATEWAY_TEST=1 npm run test:operators
node tools/test-practice-session.mjs
cd ..
NEXUS_TEST_EMULATORS=1 NEXUS_TEST_MEDIA=1 swift test --no-parallel
python3 -B tools/verify_firebase_workspace.py --booking
python3 -B tools/verify_firebase_workspace.py --messages
python3 -B tools/verify_lounge_stream.py
```

The private plan test needs a dedicated fixture supplied by the separate practice command. The general Swift run can skip that case. For synthetic two-client audio, return to `backend`, set `NEXUS_TEST_BROWSER` to the installed Chromium-compatible browser executable and run `node tools/test-lounge-voice.mjs --exercise-teardown` and `node tools/test-lounge-voice.mjs --squad`. These tests include moderation in the emulator. Never point them at real accounts. Browser tones cannot measure iPhone microphone permissions, hardware routing or acoustics.

Stop your own server with Control-C. If startup fails, check ports 9099, 8080, 9000, 8787, 4400, 4500 and 9150. The classroom helper verifies an anonymous protected read is denied before seeding. Do not relax rules to get past startup. If data stops refreshing, reconnect the clients and recheck the workers. The classroom's local data and local media are disposable.

## Boundaries

| Component | Contract |
| --- | --- |
| [Firestore](firestore.rules) and [indexes](firestore.indexes.json) | Owner access, private receipts, separate moderator context, approval barriers, versioned decisions, published offers and atomic quarter-hour reservation locks. |
| [Realtime Database](database.rules.json) | Restricts membership, room actions, signalling and presence to eligible identities. A room member can be outside a call. |
| Squad sync | In [the emulator worker](tools/sync-squad-lounges.mjs), only seated players receive a short access grant. The hosted implementation uses server read times and conditional writes. If renewal stops, grants expire after 15 seconds. |
| Moderation and coaches | [Local enforcement](tools/process-account-bans.mjs) and [coach fulfilment](tools/coach-fulfillment-worker.mjs) run within the emulator boundary. An independent moderator decision precedes a coach role. A local demo role never changes a Firebase token. |
| [Media](media/highlight-gateway.mjs) | Local bytes under ignored runtime storage. The owner can upload an MP4 up to 8 MiB for a draft. Each read requires a current Firebase decision. Withdrawal revokes access and does not certify physical provider deletion. |

See [SCHEMA.md](SCHEMA.md) for fields and access patterns. The lockfile pins Firebase CLI 15.39.0. Keep all service credentials, cache files, test account material, signed links and diagnostic logs private.

## Hosted operation

The private operator and the app have separate responsibilities. There is no deployment step in the classroom setup. Keep the team's existing approved project, rules, indexes and worker permissions unchanged. A successful local test cannot demonstrate cloud connectivity.

1. The owner supplies a private `Hosted.xcconfig` outside the project. Use an owner-only directory and file with modes 700 and 600. Generate the base overlay from an approved Apple configuration using `python3 -B scripts/configure_hosted_simulator.py --plist "$HOME/NEXUS-Private/GoogleService-Info.plist" --output "$HOME/NEXUS-Private/Hosted.xcconfig"` from the project root only if a new file is needed. The overlay must match the approved project and bundle. The plist stays outside the source. The original overlay must keep the media and Cloudinary fields blank. The default endpoint is the project’s highlightMedia function. A default URL does not establish that a service is deployed.
2. From the project root run `python3 -B classroom.py check-config "$HOME/NEXUS-Private/Hosted.xcconfig"` to validate inputs locally. Only with the operator ready, use `python3 -B classroom.py hosted "$HOME/NEXUS-Private/Hosted.xcconfig"` on the Mac for the separate hosted build. Keep that build and its logs private. Do not enable Analytics or bundle the client plist during this rehearsal. Email links, real delivery and role changes require separate authorization and testing.
3. The operator keeps the approved policy and existing short-lived sign-in on the trusted machine. [Squad membership](hosted/HostedSquads/worker.mjs), [coach approval](hosted/HostedCoach/worker.mjs) and [achievements](hosted/HostedBooking/progress.mjs) use different checks. This distribution supplies an inert [policy](hosted/policy.mjs) with no hosted target or account allowlist. It cannot start a live worker. Keep privilege-granting tools on the trusted host. The local server must never be exposed on a classroom network.
4. The [private media gateway](hosted/Gateway.mjs) validates Firebase tokens and reads Firestore under the caller's identity. The operator uses a restricted signed Cloudinary preset, authenticated MP4 delivery, a dedicated folder and overwrite protection. Keys, provider signatures and media URLs stay server-side. The Mac must reach the trusted gateway over validated HTTPS. If the classroom blocks peer traffic, use the same-Mac emulator rehearsal and label it accurately. Never disable certificate validation.
5. The operator must check capacity, service readiness, actual approval, playback and denial on a fresh authorized client separately. No live accounts, API secrets, client settings or operator policy values are distributed.

### Separate classroom HTTPS gateway

For a team-authorized private gateway trial, use the supplied companion **instead of** editing the base overlay. Start at the project root. The first command performs local validation only. The second builds a dedicated hosted app using a temporary overlay. It changes only the media origin to the team's fixed `https://nexus-media.test:9443` endpoint. It does not start a server or authorize uploads.

```sh
python3 -B Build-Media.py
python3 -B Build-Media.py --build
```

The operator must start the private listener on an approved network and allow only the testing Mac. Confirm name resolution from each simulator. Obtain the session's public certificate from the operator, compare its complete SHA-256 independently and use only dedicated disposable simulators. With lab permission, set `UDID` to one of their identifiers and repeat for the second. Never change trust on the host Mac.

```sh
xcrun simctl list devices booted
CERT="$HOME/NEXUS-Private/Simulator.cer"
shasum -a 256 "$CERT"
# Stop here until the operator confirms the fingerprint.
xcrun simctl keychain "$UDID" add-root-cert "$CERT"
```

Use the app revealed by the companion on both devices. A new listener certificate or IP address requires fresh verification. Check the hosted label and separate account identities. If name resolution, TLS or peer traffic fails, stop this path and rehearse with local emulators. Retire the temporary simulators after the trial. A prior withdrawn clip cannot be used to prove playback.

Primary references include [Firebase emulators](https://firebase.google.com/docs/emulator-suite/install_and_configure), [custom claims](https://firebase.google.com/docs/auth/admin/custom-claims), [Firestore rules](https://firebase.google.com/docs/firestore/security/rules-fields) and [Cloudinary authentication signatures](https://cloudinary.com/documentation/authentication_signatures).

