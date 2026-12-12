# NEXUS · Sprint 2

NEXUS is a native iPhone and iPad gaming community app. In the **connected workspace**, a Firebase account can submit a moderation report, apply for coach verification and use named lounge presence. An authorized reviewer can read evidence and record a decision. The **local demo** provides working sample personas for discovery, messaging, LFG, lounges, coaching, calendars, achievements and settings.

See the [feature register](docs/SPRINT2_FEATURES.md) for coverage and limitations. Start with the [application setup and walkthrough](docs/SPRINT2_SETUP.md). The [backend setup](backend/README.md) and [schema](backend/SCHEMA.md) describe which data crosses a service boundary. The [simulator guide](docs/APPETIZE_BUILD_GUIDE.md) covers the Apple build and ZIP.

| Area | Implementation |
| --- | --- |
| Authenticated workflows | Firebase Auth, Firestore and Realtime Database adapters under `NEXUS/Features/Discovery/Core/`, with the SwiftUI entry point `NEXUS/Features/Discovery/Views/FirebaseWorkspaceView.swift` |
| Local journeys | Discovery, Community, Coaching and Moderation under `NEXUS/Features/`, shared persistence and preferences in `NEXUS/Platform/` |
| Design and playback | Shared SwiftUI components, adaptive color assets, the original connected N, four bundled clips and optional Cloudinary CDN playback |
| Service configuration | `Configuration/` contains public-setting templates and privacy defaults. `backend/` contains emulator rules, contract tests and the trusted media uploader |
| Verification | `Tests/` covers the portable logic. `tools/` and `scripts/` cover resources, service probes and Apple simulator validation |

The branch is `sprint2/integration`, based on Sprint 1 commit `51011f1eb11f85236fbc9a8576ca6ab4aebbee33`. The original Sprint 1 [verification record](docs/TEST_RESULTS.md) remains as historical evidence. The separate Sprint 2 delivery contains its own verified counts, case evidence and private individual report drafts.
