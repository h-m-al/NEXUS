# NEXUS backend

The assessed app uses hosted Firebase Authentication, Firestore and Realtime Database. Start with the [Mac guide](../START-HERE.md). The commands in this first section are for isolated development. The `demo-nexus` project is disposable. The local rehearsal endpoints bind to loopback. Use the same Mac for the server and both Simulator clients. No Firebase CLI sign-in is needed for this path.

## Start or verify

Follow the [project setup](../README.md) for the four-role classroom. For independent development use Node.js 24, npm and JDK 21+. Start in this folder. Run one stack at a time.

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

The [combined service](hosted/assessment.mjs) reuses the existing handlers on one origin. It is prepared locally and requires independent authorization and testing. See the [operator preflight](../docs/HOSTING.md#one-service-for-the-remaining-trusted-operations).

The private operator and the app have separate responsibilities. There is no deployment step in the classroom setup. Keep the team's existing approved project, rules, indexes and worker permissions unchanged. A successful local test cannot demonstrate cloud connectivity.

1. Use the [direct Mac route](../docs/MAC-CLOUD.md#run-the-direct-hosted-build) in a private copy. The app target reads `Configuration/Hosted.xcconfig`. The owner provides this six-line Firebase client file separately. Keep the original outside source control. Both Cloudinary and media fields remain blank in that file. The project supplies its approved HTTPS destination. No operator, certificate, Cloudinary key or client plist is needed to sign in.
2. Keep the launcher source pristine. [Optional build helpers](../docs/MAC-CLOUD.md#optional-verified-build-route) accept an external overlay and make a separate configured project. The main Xcode scheme has no emulator fallback. Use the [classroom project](../README.md#connected-rehearsal) on disposable simulators for emulator-only checks.
3. [Private squad grants](hosted/HostedSquads/service.mjs), [coach publication](hosted/HostedCoach/worker.mjs), [achievements](hosted/HostedBooking/progress.mjs) and [account enforcement](hosted/moderation.mjs) require trusted execution. The [default policy](hosted/policy.mjs) starts without a hosted target. [Operator checks](../docs/ASUS-HOSTED.md) require independent approval. Keep operator identities, workload files and secrets separate from clients.
4. The [hosted media adapter](hosted/Gateway.mjs) verifies Firebase identity and Firestore authorization. Keep the signed preset, authenticated MP4 delivery, dedicated folder, maximum size and overwrite protection. Credentials, signatures and signed delivery URLs remain on the server. The Render reservation was last recorded with media disabled. See [independent service checks](../docs/HOSTING.md).

### Separate classroom HTTPS gateway

The old one-Mac certificate setup belongs to earlier lab releases. Release 18 selects its reviewed HTTPS address in both the direct project and the optional helper. The local emulator gateway uses disposable data and cannot establish hosted playback. Never install private trust for this candidate, bypass TLS or expose emulator ports.

Primary references include [Firebase emulators](https://firebase.google.com/docs/emulator-suite/install_and_configure), [custom claims](https://firebase.google.com/docs/auth/admin/custom-claims), [Firestore rules](https://firebase.google.com/docs/firestore/security/rules-fields) and [Cloudinary authentication signatures](https://cloudinary.com/documentation/authentication_signatures).

