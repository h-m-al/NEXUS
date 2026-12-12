# NEXUS • Four-sprint roadmap

IT8108 Mobile Programming · Semester A 2026–2027 · Section 04 · Group 04 · Brief 5

This is the team's delivery plan. [Sprint 1 feature status](SPRINT1_FEATURE_STATUS.md) and [test results](TEST_RESULTS.md) record which outcomes have evidence. The owner coordinates the feature, its interfaces and its demonstration. Each student's submission must identify the work they personally performed.

## Feature responsibilities across four sprints

| Area | Assigned features |
| --- | --- |
| Community safety and voice | Content Moderation · Live Voice Lounges (Advanced) |
| Highlights and coach tools | Highlight Reels Feed · Coach Dashboard · Calendar Schedule Management · Coach Achievement System |
| Profiles and messaging | Gamer Profile · Direct Messaging |
| Matchmaking and settings | LFG Matchmaking · System Settings |
| Access and coaching marketplace | Login & Authentication · Coaching Marketplace · Session Booking System |

## Sprint 1 • A local application the team can demonstrate

**Delivery target** — December 5, 2026, 11:59 PM Bahrain time. Integrate Player, Coach and Admin demo journeys using SwiftUI, shared design tokens, role-scoped local state and fictional records. Verify business rules with Swift Package Manager and verify the app separately on iOS.

| Deliverable | Dependencies | Acceptance criteria | Verification |
| --- | --- | --- | --- |
| Moderation and coach verification | Demo admin entry, existing JSON repositories and test harness | A reviewer can find a report, confirm one of four decisions and see it after relaunch. A coach application supports approval or rejection with a reason. Demo copy makes the local effects clear. Preserve the LFG-to-voice integration point. | Exercise each report decision on a different pending record, cancel a confirmation, reject a blank reason, reload both queues and check corrupt-archive tests. |
| Highlight feed and reusable cards | Local fictional catalogue, shared design tokens and favourite games from Profile | Browse distinct highlights and change a local reaction. Returning as the same persona restores it. Media presentation identifies the supplied content accurately. | Check two items and two personas, relaunch, and change a favourite game. Verify labels, accessibility and any preference ordering. |
| Profile and preference editing | Demo persona identity and local storage | Display handle, biography, stats, rank, games, play style and language. A valid edit persists. Invalid edits preserve the last saved profile. | Try a blank handle, save valid changes, cancel another edit and relaunch. Check the same data reaches LFG and feed recommendations. |
| LFG discovery | Fictional lobbies, profile preferences and a stable lobby identifier | Find a lobby by game, rank or language. A no-match search explains recovery. Join and leave update membership locally and respect capacity. The ranking has an explainable result for a fixed profile. | Combine filters, clear a no-match search, compare recommendations after a preference edit and exercise full and joined lobbies. |
| Demonstration access | Local session service and shared navigation | Registration and sign-in validate demo inputs. Each persona reaches its intended route. Sign-out returns to access. Passwords and email stay out of local storage. | Try invalid inputs, enter each demo journey and sign out. Relaunch and inspect which fields the service persists. |

**Team integration gate** — Trace one demo sign-in → profile edit → LFG ranking → feed reaction → sign-out. Separately run the admin decisions. Record the package command, test counts, failure details and native build status. Capture genuine simulator evidence after a successful build.

## Sprint 2 • Connect persistent identity and content

Deliver a shared backend contract before replacing local repositories. Agree on opaque account IDs, role assignment, public and private fields, timestamps, document ownership and the development environment. Keep local fixtures available for reproducible tests. Provision hosted services only after the team approves access and handling of configuration.

| Deliverable | Dependencies | Acceptance criteria | Verification |
| --- | --- | --- | --- |
| Moderation repository and verified-coach records | Authenticated identity from the access service, shared Firestore rules and review schema | Authorized reviewers can retrieve and decide pending records. Every result records the review identity and time. Duplicate decisions cannot overwrite the first one. | Run development or emulator tests for valid reviewer, ordinary player, unauthenticated access, two simultaneous decisions and failed writes. |
| Media feed, coach dashboard and calendar foundation | Cloudinary media IDs, Firestore metadata, coach approval status and schedule model | A playable approved clip displays loading, playback and failure states. A verified coach sees their own summary and can publish an available slot with its time zone. Define achievement criteria and source events. | Test unavailable media, duplicate reactions, a coach with no slots, an unauthorized dashboard read and a slot viewed in two time zones. |
| Persistent profiles and messaging model | Real account UID, private/public field policy and index requirements | Valid profile edits load on a second session. Shared game IDs, rank, language and play-style values match the LFG/feed contracts. Define thread participants and message identity. | Exercise new user, existing profile, offline failure and denied cross-account writes. Check which fields a different player can read. |
| Persistent lobbies and settings | Profile IDs, Firestore transactions, language/game vocabulary | A lobby loads from the shared store. Joining the last seat is atomic. Settings save supported preferences and make their effect visible on relaunch. Agree a stable lobby-to-lounge reference. | Have two accounts request the final seat, test duplicate join/leave, empty results, settings restore and a failed save. |
| Firebase Auth, marketplace and booking contracts | Team Firebase project, sign-in method, coach verification and calendar availability | Registration, login, sign-out and session restore work in the approved environment. Only privileged code assigns roles. The marketplace reads verified listings. Agree on slot and booking states with the calendar owner. | Test invalid credentials, existing account, expired session, unverified coach exclusion and allowed/denied reads. Inspect client storage and logs for credentials. |

**Team integration gate** — Sign in as two test accounts and confirm state separation, then edit a profile, load its recommendations and react to media across sessions. Record the schema version, access-rule tests and failures under network interruption.

## Sprint 3 • Real-time play and coaching

Build on authenticated identity, stable data contracts and tested access rules. Prioritize an end-to-end journey across features when scheduling the individual work.

| Deliverable | Dependencies | Acceptance criteria | Verification |
| --- | --- | --- | --- |
| Advanced Live Voice Lounges and moderation integration | Membership events from matchmaking, microphone permission, approved voice transport and server-issued room access | Eligible lobby members can enter the linked lounge, see participants, mute and leave. Permission denial and interrupted audio have recoverable states. Moderation outcomes integrate with room access under agreed rules. | Use two devices or supported clients to verify both audio directions, mute, leave/rejoin, microphone denial, interruption and revoked access. |
| Coach Dashboard, Calendar Schedule Management and Coach Achievement System | Verified coaches, booking events, time-zone handling and reliable completion events | Coach sees the correct upcoming sessions, manages availability around existing bookings and earns an achievement once when a documented criterion is met. | Exercise empty and populated dashboards, overlaps, booked slots, rescheduling and replay of the same achievement event. |
| Direct Messaging and recommendation inputs | Authenticated recipients, privacy rules, message schema and profile preferences | Two permitted users can exchange messages with stable ordering and recover from a lost connection. Profile edits update eligible recommendation inputs. | Test send/receive between accounts, denied third-party reads, empty messages, repeated delivery and reconnect ordering. |
| Personalized teammates, LFG-to-voice navigation and System Settings | Authenticated profiles, available lobbies, the squad’s lounge reference and agreed privacy settings | Eligible teammates or lobbies are ordered by documented preference matches. A reason appears for a match. Membership and settings determine which voice and discovery actions are available. | Use fixed profiles for match, tie and no-preference cases. Test full rooms, language settings and loss of membership while a lounge is open. |
| Coaching Marketplace and Session Booking System | Verified coach profiles, published calendar availability, authenticated player and booking transaction | Find a suitable coach, see why a listing matches and book an available slot. Player and coach see the same outcome. Cancellation updates availability under the agreed policy. | Test unverified listings, competing requests, stale availability, time zones, cancellations and authorization on both accounts. |

**Team integration gate** — Run player → LFG → lounge → messaging and player → recommended coach → booking → coach calendar/dashboard. Check the effect of profile preferences on teammate, content and coach rankings with reproducible fixtures. Record how data gaps and ties are handled.

## Sprint 4 • Release and assessment evidence

Freeze the agreed feature scope, verify the integrated build and rehearse the assessed demonstration. Confirm the lecturer's required usability method before collecting evaluation evidence.

| Deliverable | Dependencies | Acceptance criteria | Verification |
| --- | --- | --- | --- |
| Moderation, voice and release coordination | Integrated roles, report data, voice service and reproducible simulator build | Role checks, moderation lifecycle and room access agree. Release notes identify residual risks and voice hardware requirements. | Re-run authorization and review tests. Capture representative moderation and two-device voice scenarios. Review slow or dropped connections. |
| Feed and coach workflows | Final media delivery, calendar, achievement and booking contracts | Media loads and recovers acceptably on the team's supported devices. Dashboard, calendar and achievement totals agree for the same coach. | Measure media start and scrolling on a defined dataset. Test Dynamic Type, accessibility labels, repeated events and calendar times. Record measured conditions. |
| Profile, privacy and messaging | Final storage rules and message events | Profile and thread data remain correctly scoped on account switching. Navigation and editing work on iPhone and iPad. | Run the access matrix, relaunch and offline cases. Check keyboard use, VoiceOver order, larger text and both appearance modes. |
| LFG, settings and recommendations | Release profile vocabulary, membership rules and voice routing | Final filters and preferences produce explainable outcomes, including empty results. Settings retain the documented scope after relaunch. | Profile a larger lobby fixture, test ties and capacity contention, and verify fallback states when access changes. |
| Identity, marketplace and booking | Final role assignment, coach availability and cancellation policy | Session expiry/sign-out protect private data and return the correct screen. Confirmed booking, cancellation and availability remain consistent for both parties. | Re-run role/ownership checks, simultaneous booking, account switching, denied requests and interrupted sessions. |

**Team release gate**

- Run the automated suites and a recorded iPhone/iPad smoke matrix on iOS 26 or later. Identify Xcode, SDK, device and OS for every native build result.
- Review the service rules, credential handling, configuration and logs. Resolve or document remaining issues and name the responsible owner.
- If the lecturer confirms the System Usability Scale (SUS), agree participant consent, tasks, questionnaire and scoring before the sessions. Use only the responses actually collected. Otherwise use the confirmed evaluation method.
- Review the final UI against the prototype and usability findings. Re-test changed flows, update the README and prepare the final presentation, simulator build and demonstration.
- Each member demonstrates their own contribution and links their own evidence. Rehearse the shared flows using the same revision as the evidence.
