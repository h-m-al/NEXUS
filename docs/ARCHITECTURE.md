# How NEXUS holds a local session together

## App lifetime and navigation

`NEXUSApp` owns the session and the two admin review models. Sharing the admin models across windows keeps report and coach decisions in one in-process state. `ContentView` observes the role. A missing role opens `DemoAccessView`. A valid role creates a tab workspace identified by its raw value, which resets navigation and per-role UI state on a role change. Each community destination receives the workspace's same `CommunityViewModel` instance. Both existing admin queue screens retain their own navigation stacks and ID-based detail routes.

| Local role | Tabs, in order |
| --- | --- |
| Player | Reels, LFG, Profile |
| Coach | Coach, Reels, LFG, Profile |
| Admin | Reports, Verify, Profile |

## State and storage contracts

| Owner | Contract and persistence | Failure and lifecycle behavior |
| --- | --- | --- |
| DemoSessionViewModel | Validates ephemeral form values. DemoSessionService restores, begins or ends a role. LocalDemoSessionService stores a single role string in UserDefaults. | Unknown stored values return to the access screen. Sign-out removes that key. Re-entering a role uses its existing demo persona. |
| HighlightFeedViewModel | HighlightRepository supplies four fictional stories. HighlightInteractionStore saves sets of liked and saved IDs as encoded data in role-scoped UserDefaults. | State updates follow a successful storage operation. A reread before toggle preserves unrelated changes. Corrupt preferences can be retried or explicitly reset for the affected role. |
| CommunityViewModel | A versioned CommunitySnapshot contains GamerProfile and joined lobby IDs. LocalCommunityRepository uses one JSON archive per persona under Application Support/NEXUS-Sprint1-Demo. | First access uses a sample profile. Edits validate before saving. The model reloads the latest snapshot before changing it. Writes use atomic replacement. An unreadable archive produces a retry screen and is preserved. |
| ModerationViewModel | ModerationRepository persists report statuses and review dates in moderation-reports-v1.json. The original archive name and schema stay compatible with valid saved decisions. | Local save precedes visible success. Unknown, reviewed or backdated decisions are rejected. Queue reset requests confirmation. |
| CoachVerificationViewModel | CoachVerificationRepository persists applications, review dates and notes in coach-verification-v1.json. | A rejection requires a nonblank reason. The repository validates dates and records before writing. Failed loads and saves expose a recoverable error. |

SwiftUI views observe main-actor view models. Models and services hold validation, ranking and persistence rules. Views own transient state such as form drafts, confirmations and search controls. The small Coach practice-plan view reads an immutable catalogue and needs no separate stateful service.

## Following one preference across screens

1. The profile editor works on a copy. Save validates the handle, optional biography and favourite games, persists the snapshot, then publishes it.
2. Reels receives favourite game names from the profile. It displays matching games first and preserves editorial order inside both groups. Saved filters by bookmarked IDs.
3. LFG applies every selected filter, including free text and joined-only, before ranking the eligible squads. A favourite game contributes **4**, language **2**, matching self-reported gaming rank **1**, and play style **1**. Reasons are presented with the cards. Equal totals sort by stable lobby ID.
4. The default Player matches **Back-post rotations** on all four criteria. Set the sole favourite to Apex Legends, language to French, rank to Bronze and play style to Casual. **Edge of the ring** then scores 8 and **The quiet rotation** moves to the front of Reels. The cross-feature package test reopens the session, profile and feed to verify this flow.

The lobby's seat count combines fictional starting occupancy with this persona's membership. Another local role is an independent walkthrough. A future shared lobby needs a transaction around seat reservation. Its stable lobby ID can map to a server-issued voice room after membership is confirmed.

## Design and deployment

The official prototype was inspected through Figma's read-only design context, including login, register, feed, LFG, profile/edit, moderation and coach home. Its near-black background, blue-grey surfaces, teal actions and gold metrics are implemented as named asset colors with light/dark variants. Native text styles follow Dynamic Type. SwiftUI provides lists, menus, segmented pickers, sheets, confirmation dialogs and accessible empty states. Native typography substitutes for the Inter reference because the repository contains no bundled Inter font. Native icons and editorial text keep every visible Sprint 1 action usable without a network service.

The Xcode target discovers sources in the synchronized NEXUS folder. The project’s minimum was lowered from iOS 27.0 to 26.0 in both project configurations to admit the specified devices. The project format, target identity, Swift settings and phone/tablet families remain as supplied. SwiftPM explicitly lists the three portable core targets and their tests. The app compiles those same source files as one module.

## Next service boundaries

- Attach a genuine identity provider to access handling. Replace demo persona keys with authenticated user IDs and enforce roles in trusted server-side rules. Keep moderation actions auditable and conditional on a pending record.
- Replace the local highlight catalogue with published metadata. Store media IDs in that contract, resolve playable Cloudinary assets, and handle unavailable clips in the feed. Keep media delivery separate from private reaction storage.
- Map the profile's game vocabulary to stable IDs for teammates, content and coach listings. Apply eligibility first (membership/privacy, approved coach, available slot), then rank candidates by documented matches and show the reasons. Define ties and missing preferences in tests.
- Extend the coaching workspace using verified coach IDs, booking and calendar records. Keep the current practice library independent of confirmed appointments and achievements.
