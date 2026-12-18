# NEXUS · Sprint 3

The [Sprint 3 morning report](docs/SPRINT3_MORNING_REPORT.md) lists all 13 connected journeys, local test results and the checks to run on two iPhones. The [local demo setup](backend/README.md#run-the-connected-demo) prepares the player, coach and moderator accounts. The sections below describe the Sprint 2 baseline.

NEXUS is a native iPhone and iPad gaming community app. In the **connected workspace**, a Firebase account can submit a moderation report, apply for coach verification and watch named lounge membership update across signed-in accounts. Authorized reviewers can filter cases by status, inspect evidence and review history, and record a final decision. Known highlight IDs support an optional bundled clip preview. The **local demo** provides working sample personas for discovery, messaging, LFG, lounges, coaching, calendars, achievements and settings.

See the [feature register](docs/SPRINT2_FEATURES.md) for coverage and limitations. Start with the [application setup and walkthrough](docs/SPRINT2_SETUP.md). The [backend setup](backend/README.md) and [schema](backend/SCHEMA.md) describe which data crosses a service boundary. The [simulator guide](docs/APPETIZE_BUILD_GUIDE.md) covers the Apple build and ZIP.

| Area | Implementation |
| --- | --- |
| Authenticated workflows | Firebase Auth, Firestore and Realtime Database adapters under `NEXUS/Features/Discovery/Core/`, with the SwiftUI entry point `NEXUS/Features/Discovery/Views/FirebaseWorkspaceView.swift` |
| Local journeys | Discovery, Community, Coaching and Moderation under `NEXUS/Features/`, shared persistence and preferences in `NEXUS/Platform/` |
| Design and playback | Shared SwiftUI components, adaptive color assets, the original connected N, four bundled clips and optional Cloudinary CDN playback |
| Service configuration | `Configuration/` contains public-setting templates and privacy defaults. `backend/` contains emulator rules, contract tests and the trusted media uploader |
| Verification | `Tests/` covers the portable logic. `tools/` and `scripts/` cover resources, service probes and Apple simulator validation |

This individual branch, `sprint2/almeshari-moderation`, extends the team handover at `d8728ae780e774db3955ea290a6184e75c93f3d9` on `sprint2/integration`. The original Sprint 1 [verification record](docs/TEST_RESULTS.md) remains as historical evidence. The separate Sprint 2 delivery contains its own verified counts, case evidence and private individual report drafts.
