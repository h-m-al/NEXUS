# Backend verification record

On 12 December 2026, the isolated Sprint 2 worktree ran the following commands on Windows after a clean pinned install. All app-facing Firebase requests used ordinary test account ID tokens. Trusted fixture setup and coach fulfillment used the loopback-only demo administrator.

| Check | Actual result | Scope |
| --- | --- | --- |
| `npm ci --ignore-scripts --no-audit --no-fund` | Exit 0 | Node 24.20.0, npm 11.19.0, Firebase CLI 15.39.0 and JDK 25.0.3. All lockfile download URLs use HTTPS on registry.npmjs.org. |
| `npm test` | **17 passed, 0 failed, 0 skipped**, exit 0 | 14 tests used local Firebase emulators. Three tests exercised the Cloudinary provider request/reply contract with a substitute transport. |
| `npm run test:restart` | Seed/export process exit 0; cold import and verification process exit 0 | Auth UID, signed-in access, terminal moderation decision, timestamps, reviewer and RTDB lounge membership survived a full service restart. The per-run export was deleted. |
| Dependency audit | Development tree: 14 moderate, 0 high, 0 critical. Production dependencies: zero findings. | A patched `tar@8.1.7` override removed the high advisory in the emulator toolchain. The moderate advisories remain in transitive Firebase CLI tooling. Recheck before updating or using the tooling on untrusted data. No npm packages are shipped in the iOS binary. |

**Firebase coverage.** The Auth emulator registered and authenticated users and rejected an incorrect password. Firestore 1.22.0 rejected impersonation, bad field types, whitespace, extra claims, unauthorized reads, self-review, invalid transitions, evidence mutation and unauthorized deletion. Two concurrent reviews produced one final result. Self-service client writes to the coach directory were rejected. The trusted fulfillment command accepted only an independently approved application for the exact UID, exposed three public fields, preserved a pre-existing unrelated claim, handled a repeated run, and restored a missing claim after partial state. Coach-only credentials could not read the moderation queue. RTDB 4.11.2 permitted only self-membership writes in a named lounge and denied unauthenticated reads and cross-user updates.

**Media coverage.** Tests verified the HTTPS upload host, SHA-256 signing order, MP4 multipart content, input bounds, delivery URL scope, invalid response and failure handling. No provider credential was used. No Cloudinary asset, live Firebase project, real Analytics event, deployed function, native simulator run or audio stream was verified by the Node suite.

The final suite uses the documented Firestore transactional batchGet JSON request. The first implementation sent a transaction through a document GET query. The emulator could not decode that request and three new coach tests failed. After the correction all 17 passed, including a second run after reinstalling from the patched lockfile.
