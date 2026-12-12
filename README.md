# NEXUS
**IT8108 Mobile Programming · Bahrain Polytechnic · Section 04, Group 04 · Sprint 1**

NEXUS is an iPhone and iPad demo for discovering gaming highlights, finding squads and reviewing community reports. It runs from local fixtures. Try changing a player's favourite game and then opening both Reels and LFG. The same preference changes two screens for different reasons.

## Run on a Mac

1. Open **NEXUS.xcodeproj** in Xcode. The original project records Xcode 27.0. Select the shared **NEXUS** scheme and an installed iPhone or iPad simulator with iOS/iPadOS 26 or later.
2. Choose **Product → Run**. At the access screen choose a demo role, tap **Fill sample details**, then **Sign in to demo**. Choose **Register** to try the confirmation and validation flow. Use fictional values.
3. To switch roles, open **Profile**, select the sign-out control and confirm. Each role has one device-local persona. Returning to the same role restores that persona's edits. The Admin role opens the fictional review queues.
4. Follow the [demo guide](docs/SPRINT1_DEMO_GUIDE.md) to exercise the features, or the [simulator build guide](docs/APPETIZE_BUILD_GUIDE.md) for the local Mac build and the downloadable GitHub Actions artifact.

| Role | Starting screen | Things to try |
| --- | --- | --- |
| Player | Reels / Highlights | Read a match breakdown, save a highlight, edit a profile, compare recommendations and join a squad. |
| Coach | Coach dashboard | Open a practice plan and use its prompts. Browse the feed and squads using the Coach persona's own preferences. |
| Admin | Reports | Combine report filters, review evidence, confirm a decision, then open Verify to approve or reject a fictional application. |

The four highlights are text-based match stories. Editing a profile, saving a highlight, joining a squad and recording a review all operate locally. Real accounts, privileges, playable media, bookings, messaging and voice are later-sprint work.

## Run the logic tests

From the directory containing `Package.swift`, use Swift 6.2 or newer. The repository has no remote Swift package dependencies.

```sh
swift test
swift test --filter PlayerJourneyTests
```

The package builds the Foundation logic and its tests on Windows or macOS. The Xcode scheme builds the SwiftUI application. See the [verification record](docs/TEST_RESULTS.md) for commands used on this checkout and the iOS checks still awaiting a Mac.

## Project map

| Path | Responsibility |
| --- | --- |
| `NEXUS/NEXUSApp.swift`, `NEXUS/ContentView.swift` | App lifetime, session gate, role tabs and sign-out |
| `NEXUS/Shared/`, `NEXUS/Assets.xcassets/` | Adaptive palette, cards, badges and interface assets |
| `NEXUS/Features/Discovery/` | Demo access, session storage, editorial highlights and reactions |
| `NEXUS/Features/Community/` | Profile editing, local squads, membership and ranking |
| `NEXUS/Features/Moderation/` | Report decisions, coach verification and existing versioned archives |
| `NEXUS/Features/Coaching/` | Coach demo practice plans and drill detail |
| `Tests/` | Unit, storage and cross-feature journey tests |

The [architecture](docs/ARCHITECTURE.md) explains data flow. The [feature status](docs/SPRINT1_FEATURE_STATUS.md) lists the Sprint 1 scope, and the [four-sprint roadmap](docs/FOUR_SPRINT_ROADMAP.md) covers the planned features.

The shared implementation in this working tree includes AI-assisted changes. The course assignments identify feature owners. Each student supplies evidence of their own work.
