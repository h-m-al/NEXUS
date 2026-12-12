# Sprint 2 feature register

The local persona and connected account are separate workspaces. Local Player, Coach and Admin personas share sample content on a device. Firebase users authenticate using provider-issued tokens and database rules enforce access independently of the interface. A successful portable or emulator test does not verify a SwiftUI screen on an iPhone.

| Assigned feature | What a user can exercise | Storage and verification boundary |
| --- | --- | --- |
| Content moderation | Submit evidence from a local comment or DM, or submit a connected report for a stable content ID. Save a submission receipt and check its status. Reviewers filter by outcome, inspect the bundled preview for known catalog IDs, and confirm a final decision. | Local evidence queue and a separate Firebase Auth/Firestore workflow. Case decisions do not by themselves ban a real account or remove a CDN asset. |
| Live voice lounges | Search and join local lounges and check a device microphone level. Two signed-in accounts can watch the same room while joins and leaves stream to both screens. The connection retries transient failures and closes on sign-out. | Local seats, persistent authenticated RTDB presence and an Apple hardware-input path. No network audio transport, remote speaker playback or verified two-device audio. |
| Admin coach verification | Apply with a signed-in account; authorized reviewers approve or reject once. The applicant can read the outcome, note and server timestamps. Reviewers can page through a selected status. The local demo has its own verification queue and directory. | Firestore protects applicant identity, decision timestamps and terminal state. Ordinary clients cannot set roles. The emulator operator's fulfillment command validates the approved record, publishes minimal directory data and grants only the coach claim. An ordinary client cannot perform this step. |
| Highlight reels | Play four brief tactical clips, react, bookmark, comment, save drafts and report local content. The player can request a catalog clip from the configured public Cloudinary account. | Bundled media and local interaction archives, optional CDN and trusted operator upload. No user-facing hosted clip publishing has been verified. |
| Coach dashboard | Review incoming local requests, change status and manage reusable practice plans. | Device-local coaching studio. A distributed coach dashboard still needs its service contract. |
| Calendar schedule management | Publish availability, check free starts, request and reschedule sessions. | Local scheduling enforces participant conflicts and stale actions. Each user's calendar on a second device requires backend synchronization. |
| Coach achievements | Inspect progress and milestones derived from completed local coaching activity. | Local coaching data and progress presentation. Hardware haptics require native verification. |
| Gamer profile | Edit and persist profile, preferences and avatar; use the same interests for discovery and matchmaking. | Local persona storage and on-device avatar. Hosted profile media and access-controlled profile sharing remain future work. |
| Direct messaging | Send, search, block and report messages in a two-persona local mailbox. | Device-local archive. Firebase moderation does not grant access to a direct-message inbox. Cross-account receipts are an individual task. |
| LFG matchmaking | Create, search and rank squads, enforce capacity, join, leave and reload membership. | Device-local repository and cross-feature preferences. The waitlist task is reserved for a teammate. |
| System settings | Adjust appearance, motion, recommendation preferences, discovery, message and media settings for a local role. | Role-local settings, plus a separate explicit installation-level Analytics consent. Authenticated private-preference rules are supplied; the local settings UI uses local values. |
| Coaching marketplace | Browse and filter coach listings. Review practice offerings and begin a local booking. | Local directory; cloud directory reads need a trusted published record. Cross-device marketplace UI remains open. |
| Session booking | Request a slot, inspect confirmation, change session status or reschedule. | Local scheduling with persistence and conflict checks. Distributed reservation and replay protection are reserved for a teammate. |
| Login and authentication | Use email registration, sign-in, password reset and sign-out in the connected workspace. Explore offline sample personas separately. | Firebase Auth local emulators and owner-configurable HTTPS endpoints. Tokens stay in memory; a new app process requires sign-in. Third-party sign-in and MFA are outside the verified implementation. |

The course roadmap has 13 assigned features. Admin coach verification is listed separately here because it spans moderation and the coaching marketplace.

## A useful demo sequence

1. Start a local Firebase stack, create two disposable accounts and provision one emulator reviewer. Sign in as the other user, submit a report and keep the receipt.
2. In a separate session sign in as the reviewer. Read the record, apply one decision, then attempt a second decision. Return to the original account and inspect the persisted outcome.
3. Submit a coach application, have a different authorized reviewer decide it, and read its status again. Separate a recorded approval from a trusted coach authorization.
4. With two emulator users, join the same named RTDB room, refresh the member count, then leave. This demonstrates database presence only.
5. In the local demo, edit a Player profile, join a squad, send a message and request a session; switch to Coach and handle the request. On a Mac test layouts and accessibility at each step.

## Next individual implementations

| Owner | Reserved contribution |
| --- | --- |
| Coach tools | Assign a reusable practice plan to a confirmed coaching session and show its drills in the calendar detail. |
| Profile and messaging | Deliver participant-scoped sender-visible message read receipts. |
| Matchmaking and settings | Add an ordered per-profile waitlist and automatic promotion for a full squad. |
| Marketplace and authentication | Add an idempotent shared slot reservation and prove concurrent callers cannot double-book it. |
