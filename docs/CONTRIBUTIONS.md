# Team contributions

The IT8108 final feature list assigns the following responsibilities. The assignments identify who should explain and test each feature. Individual authorship is recorded in the original Git history.

| Team member | Implementation | Independent testing |
| --- | --- | --- |
| Hussain | F01, F06 | F03, F08 |
| Hasan | F04, F07 | F01, F09 |
| Raed | F02, F09 | F04, F06 |
| Sayed | F05, F10 | F02, F07 |
| Almeshari | F03, F08 | F05, F10 |

## Examples retained from the team branches

These identifiers refer to the original local history, including work adapted to the current interfaces. No commit was recreated or reassigned. A source archive does not include the team's Git database.

| Original commit | Recorded contributor | Retained or adapted work |
|---|---|---|
| 1124cd8 | hasanmohd1 | Profile validation and storage failure tests |
| 2d8617a | malmenow | Squad filter and membership restoration test |
| d491e50 | h-m-al | Bookmark removal preserves likes after reload |
| 55bbfcb | salimahf | Clear a corrupt persisted demo role and verify the next launch |
| 4450867 | Hasan Ahmed | Sender receipt timing, third-person denial, legacy records and timestamp stability. The current API uses receiptLabel and participant-scoped readAt |
| 6e22392 | malmenow | Existing per-persona waitlist, promotion and regressions retained |
| 429ffb3 | h-m-al | Existing practice-plan snapshot and isolation regressions retained |
| 1893d18 | salimahf | Existing authenticated booking reservation and bucket tests retained |
| 4e3989a | Hasan Ahmed | Message length counter and over-limit feedback |
| 117f79e | h-m-al | Pending coaching request count and nearest start. Proposed changes stay in their separate section |
| d3cf8ba | malmenow | Matching squad count and clear-active-filters action |
| 6d92569 | salimahf | Explain the disabled review action for a new booking |

## Assets and assisted development

The team supplied the NEXUS identity, design references and existing sample media. The additional motion study in Samples is synthetic test material. Apple frameworks supply the native interface and playback. WebKit hosts the WebRTC client. See the [project references](../README.md#credits-and-references) and [backend lockfile](../backend/package-lock.json).

The integration uses AI assistance for code, design, test development, documentation and review. Examples include Firebase configuration and emulator tooling, media and trusted workers, profile and session isolation, moderation receipts and appeals, booking recovery, private plans, voice controls, accessibility adjustments, test automation and packaging. Team members must review and be able to explain assisted changes. The assignment table does not assign generated changes to individual students. Preserve original credits, asset rights and the course disclosure when sharing this project.
