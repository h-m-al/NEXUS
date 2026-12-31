# Shared service contracts

Field names and collection casing below are the names enforced by `firestore.rules` and `database.rules.json`. Firebase UIDs establish identities. Demo personas and editable profile fields cannot authorize a backend operation.

## Firestore

| Path | Creation fields | Read and review |
| --- | --- | --- |
| `moderationReports/{UUID}` | `reporterUID` equals the signed-in UID. Optional `reportedUID` identifies a different player. `subjectID` 1–180, `reason` 1–300 and `evidence` 1–4096 characters. `status` is `pending`. `createdAt` is server time. | Owner can get a known document. A trusted reviewer can get or list reports and decide `actioned` or `dismissed`. Player reports also support a seven-day lounge suspension as described below. |
| `coachApplications/{applicantUID}` | `applicantUID` equals both the path and signed-in UID. `displayName` and `game` 1–100, `statement` 1–1000 characters. `status` is `pending`. `createdAt` is server time. | Owner can get their document. A trusted reviewer can get or list applications and decide `approved` or `rejected`. There is one application document per UID in this release. |
| `gamerProfiles/{uid}` | The owner saves a handle, bio, rank, language, play style and an optional re-encoded JPEG portrait (up to 96 KiB). The app commits the profile and its visibility setting together. | Only the owner can edit. A signed-in player with the UID can read when the owner enables discovery. |
| `bookings/{bookingID}/practicePlans/assigned` | Snapshot of a title, game, objective, ordered steps and debrief. | Both booking participants can read. The assigned, verified coach can change a confirmed session's plan. The client checks the saved version when replacing or removing it. |
| `squadListings/{squad-UUID}` | Public title, goal, game, rank, language, style, creator UID and capacity from 2 to 16. | Signed-in players can browse. Immutable creation must reserve the creator’s seat in the same transaction. |
| `squadRosters/{squadID}` | `members` contains the seated UIDs. `waiting` is a FIFO list and defaults to empty for earlier records. | Signed-in get for known squads. A listing query can return only rosters containing the requester. An account may join, leave, queue or withdraw itself. When a seated account leaves, the same write must promote the first waiting UID. |
| `accountBans/{uid}` and RTDB `accountBans/{uid}` | Permanent `banned: true` with a decision digest for safe hosted retry / RTDB `true` or a temporary `suspendedUntil` timestamp / epoch milliseconds. Database rules compare expiry with server time. | Worker-only writes. A temporarily suspended owner can get their private deadline from Firestore. |
| `accountWarnings/{uid}/notices/{reportID}` | Private message, server issue time and optional server acknowledgement time. | Moderator creates with the final report decision in one commit. Only its recipient reads and acknowledges it. |
| `communityHighlights/{uuid}` | Creator, caption, game, comment preference, optional public lounge, server creation time and review status. | Creators can resume drafts. An independent moderator can approve or reject a queued clip. Signed-in players see approved clips. Removing a clip requires a matching report decision. |
| `highlightDiscussions/{clip}/comments/{uuid}` | Signed-in author, text and server posting time. | A published clip must allow comments. The author can remove their comment. A moderator can remove a reported comment in the same write as its receipt. |
| `displaySettings/{uid}` | Appearance, reduced animations and initial playback mute. | Only the owner can read or save the settings. Stale updates must reload. |
| `privateHighlightReactions/{uid}/clips/{clipID}` | One or both boolean flags for a bundled clip or a published community highlight. | Owner-only get, list, create and update. |
| `privatePreferences/{uid}` | Three required booleans, `personalized`, `discoverable` and `acceptsMessages`. Optional `favouriteGame` matches one of the four squad catalog games. | Owner-only get, create and update. No list or delete. |
| `mailboxes/{uid}` and its `blocked/{peer}` documents | A user opens their own inbox with `active: true`. An owner can set `blocked: true` or remove their own block. | Only the owner can read these settings. Either participant’s block prevents sending and new read receipts. |
| `directMessages/{UUID}` | The sender writes their own `senderUID`, the other account’s `recipientUID`, a nonblank `body` up to 2,000 characters and server `sentAt`. Both inboxes must exist and the recipient must accept messages. | Only the two participants can read or query their messages. The recipient can set server `readAt` once. Clients cannot edit or delete the message. |
| `coachDirectory/{id}` | The trusted publication worker starts with `displayName`, `game` and `published: true` at the approved applicant UID. Application statements and review notes remain private. | Signed-in readers can access published documents. Queries must constrain `published == true`. |
| `coachDirectory/{uid}/openings/{startEpoch}` | A published verified coach offers 30, 45 or 60 minutes at a future quarter-hour. Public fields are `startEpoch`, `minutes` and the Boolean `available`. | The reservation UUID stays private. The coach may withdraw an unreserved opening. |
| `participantLocks/{uid}__{quarter}` | Atomic private locks for each participant across both coaching and playing. | No client reads. Cancellation releases both users' time together. |
| `coachDirectory/{uid}/occupied/{quarter}` | A busy quarter contains only `busy: true`. | A signed-in player can check quarters covered by a published opening or on their own calendar. No listing or participant disclosure. |
| `bookings/{id}` | A player reserves a matching published opening, creating both participants' locks and occupied quarters in the same commit. | Only the participants may read or query the receipt. Only the verified assigned coach may confirm before the start or complete after the end. Either participant can cancel before the start. |

Creation accepts the listed fields, including the optional reported player ID. All text fields must contain a non-whitespace character. Stronger human moderation, content retention and abuse quotas belong in a trusted service before public release.

**Report privacy.** The reporter can read the whole report document. The reviewer UID, outcome, timestamp and public explanation are visible through the API. Keep any staff-only material solely in the separate `reviewContext/staff` child document attached atomically to the first decision. Only an eligible reviewer can read that document. A private warning message goes to the affected player in a separate notice. Do not copy staff context into `reviewNote` or `playerReason`.

**Review transition.** The `moderator` Boolean custom claim comes from the trusted administrator. The reviewer UID must differ from the reporter, reported player or applicant UID as applicable. Only a pending document can transition, once. Besides the new status, set `reviewedBy` equal to the authenticated reviewer UID, `reviewNote` to the user-facing decision explanation (8–500 characters with sufficient variety) and `reviewedAt` to server time. Sender, evidence, applicant details and creation time are immutable. A client cannot delete a record or award itself a role. The decision fields retain the reviewer and review time in the original document. Emulator fulfillment is separate from the [hosted approval worker](hosted/HostedCoach/worker.mjs). The app requires a distinct confidential staff note for approval and for account-wide suspension or ban proposals. After approval, verify both a published directory entry and the `coach: true` claim on a refreshed token. The reviewer analytics view reads existing timestamps.

**REST clients.** Use a Firebase ID token in the Authorization header. For create, use the Firestore `documents:commit` endpoint with `currentDocument.exists=false` and an `updateTransforms` entry with `setToServerValue=REQUEST_TIME` for `createdAt`. Use an update mask for the reviewer fields, the document's last observed `updateTime` as a precondition, and a server timestamp transform for `reviewedAt`. A stale decision should reload the document before retry. List queues with a bounded page size and page token. The server enforces the reviewer claim. Ordinary users read a known report by its UUID and their own application by UID. Missing/unauthorized documents can be indistinguishable for privacy.

A published, verified coach can set their public coaching offer and hourly BD rate. A new booking stores that rate and the price for the selected duration in whole fils, rounded down. If the price changed, the player must review the updated quote. Earlier bookings with no published rate keep their original unpriced state. Later offer edits do not change an agreed rate. The studio’s completed session value totals actual quoted, completed bookings.

The verified coach can edit the duration or start of an unreserved opening with a version check. Changing the start replaces the opening atomically. Declining a pending request records the coach’s decision and releases both calendars.

A player can request a different eligible opening with the same coach. A coach can propose a different time. The existing reservation remains protected until the player accepts a proposal. Verify conflicts and cancellation on both calendars. Booking ID and private plan remain linked. After a committed move, release only superseded quarters. Check for an interrupted release before retrying. A stale action cannot cancel a newer time.

The player can rate a completed session once and leave optional private written feedback. The trusted progress worker counts unique completed receipts and immutable ratings. Public coach achievement summaries contain completed-session count, total minutes, number of ratings, total stars and number of ratings of four or five stars. Three such ratings earn the Player recommended badge. Private session identifiers, player identities and feedback stay on the participant receipt.

### Retained booking fixtures

Fresh demo emulators use the availability schema above. For a retained emulator export from earlier in this sprint, keep the original export and stop booking clients during conversion. Run `node backend/tools/migrate-demo-bookings.mjs` to check for legacy openings. Re-run with `--apply` to convert them on loopback. Each opening and its private locks change atomically. An interrupted run can resume. Conflicting dual-role bookings require a choice by the fixture owner before conversion. Earlier role-specific locks remain inaccessible and unused. Historical booking receipts keep their original identifiers.

## Realtime Database

Catalog rooms and player-created `voice-squad-<UUID>` rooms use `/squadLounges/{roomID}/presence/{uid}`. Their trusted worker reads the Firestore roster, refreshes a 15-second seat grant and removes departed members from presence using one conditional write. Only seated accounts can read the room or join it. Both voice peers must have current grants and be present. The ordinary suspension checks still apply. Client accounts can read their own grant and cannot write grants. Older reserved-room paths reject reads and joins.

For other rooms, path `/loungePresence/{roomID}/{uid}` stores the Boolean `true` while that user is present. Room IDs consist of up to 80 ASCII letters, digits, hyphens or underscores. A signed-in account may read one known room. Only the matching UID may write or remove its entry. The root and the complete room directory are private. There is no ranking, recording or audio payload in this structure. The connected workspace treats this as explicit membership: select Leave to remove the entry. Signing out or stopping the app does not prove a member went offline. A production live-presence display needs a disconnect/expiry strategy and room-specific membership policy if rooms become private.

### Lounge suspensions

A signed-in reviewer with the `moderator: true` claim can suspend a different Firebase account by writing the expiry time (Unix milliseconds) to `/loungeSuspensions/{uid}` in Realtime Database, or lift it early by deleting that value. Use the player's Firebase UID. Report subject IDs may identify content, and the local Admin demo uses fictional personas.

The connected report form accepts an optional immutable `reportedUID` alongside the item ID. Only a report naming another account offers the seven-day suspension. Confirming it reserves the pending report in Firestore with a server timestamp, writes the resulting expiry to the reported UID in Realtime Database, then closes the report as `suspended`. The review note and initiating reviewer stay on the receipt. A reviewer can reopen a pending reservation and finish it after an interrupted write. Retrying uses the original deadline and preserves longer existing suspensions. If the window has elapsed and delivery cannot be confirmed, the outcome is `elapsed`. Dismissing a report or choosing `actioned` does not apply a lounge suspension.

Moderators may read expiry times by account ID to confirm enforcement. To end a suspension early, remove it. Overlapping decisions may extend the expiry.

While the expiry is in the future, the database rejects joins in every room. It uses server time, so the same signed-in player can retry as soon as the suspension ends. Players can leave rooms they already joined. After a denied join, the app can read only its own active expiry to explain the denial.

## Media

Catalog clips are packaged separately from player uploads. A community clip has a stable Firestore reference, ownership and review state. The [hosted gateway](hosted/Gateway.mjs) authorizes each request and keeps the Cloudinary account and signed provider URLs server-side. The client has no signing credential. Preserve one clip reference across retries. Verify real bytes and denial before and after the approved interval. Application withdrawal does not imply physical asset deletion.

## Team-owned follow-on collections

An approved clip can have comments, a private saved reaction and a reference in a permitted conversation. Opening a shared item still requires access to the underlying clip. The public [achievement summary](hosted/HostedBooking/progress.mjs) derives from completed bookings. The [service checklist](../docs/HOSTING.md) identifies outstanding hosting and verification.

[Firestore field rules](https://firebase.google.com/docs/firestore/security/rules-fields) · [Realtime Database rules](https://firebase.google.com/docs/database/security/core-syntax)
