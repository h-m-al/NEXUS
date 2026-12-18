# Sprint 3 development session

This record describes the baseline at `98b3d08`. The [Sprint 3 morning report](SPRINT3_MORNING_REPORT.md) covers the subsequent voice implementation, messaging changes and simulator build handoff.

Branch `sprint3/almeshari-work` continued from `4f2d094`. The feature implementation and integrated tests below ran at `e81dc2f`. The [team roadmap](FOUR_SPRINT_ROADMAP.md) identifies 13 features. The course assessment brief, the final team handover, the submitted Section 04 Group 04 Figma prototype and its design PDF informed the work. The connected workspace uses the team's SwiftUI tabs, colors, catalog and matching rules.

## What works in the local Firebase environment

| Agreed feature | User journey and evidence |
| --- | --- |
| Live Voice Lounges | Two accounts see the same room roster, join and leave. The local demo also has a microphone level check and local mute controls. Two-way speech remains blocked as described below. |
| Content Moderation | Report a highlight, message or player. A separate moderator decides the case. The reporter gets a receipt. A seven-day player suspension still prevents the reported account from joining a lounge. |
| Highlight Reels Feed | Browse four bundled clips, see favourite-game matches, like or bookmark, then sign back in to find the same bookmarks. Reporting carries the selected clip ID into the moderation form. Public clip upload was outside this tested path. |
| Coach Dashboard | A verified coach can publish an opening, review and accept a player's request, then attach an ordered practice plan. Both accounts can reopen the same session and read its drills. Templates stay on the coach's device. |
| Calendar Schedule Management | Both participants can view sessions by day or week in their local time zone. Cancelling a future session releases the time. A coach who is also a player cannot teach and attend overlapping sessions. |
| Coach Achievement System | Completing an elapsed session contributes once to first-session, five-session and 180-minute milestones. The local test seeded an elapsed, confirmed session and used the real coach action to complete it. |
| Gamer Profile | Save a handle, bio, rank, language and play style. Sharing lets another signed-in player look up the card by account ID and open the inbox. Turning off sharing prevents further lookups. |
| Direct Messaging | Sign-in prepares the inbox. Open a shared player profile to start a conversation, exchange private messages and replies, see read receipts and report a message. Blocks and the incoming-message preference control delivery. |
| LFG Matchmaking | Take a seat in one of six shared catalog squads. The last seat is awarded atomically. Squad members can open its lounge. Leaving through squad detail releases lounge membership before the seat. The local persona demo also supports the team's waitlist and automatic promotion. The generic lounge-by-ID route remains independently accessible under its lounge rules. |
| System Settings | Favourite-game and personalization settings affect squad, highlight and coach rankings. Profile visibility and incoming-message settings survive a fresh sign-in. |
| Login & Authentication | Register, sign in, sign out, and request a password reset through Firebase Auth. A fresh sign-in for the same account restores saved server data. Players, verified coaches and moderators land on their respective tabs. |
| Coaching Marketplace | Search approved coaches by name or game, see the reason for a favourite-game match, and choose an upcoming opening that fits both calendars. |
| Session Booking System | Choose a time and training focus, review the request and send it. The coach confirms it. Both accounts can refresh to see the same status, time, focus and practice plan. A third account cannot read the booking. |

The session reused the team's local reservation implementation (`1893d18`), practice-plan snapshot work (`429ffb3`) and squad waitlist (`6e22392`). Coach verification still uses the existing trusted approval and fulfillment path. Account sessions, bookings, reports, receipts, squad membership and messages in the tests all used local emulators. The first practice-plan run downloaded a Firestore emulator executable to a tool cache. Subsequent runs used the repository's existing emulator cache. No user data was deployed, GitHub stayed closed, and the session cost **BD 0**.

## Voice blocker and two-iPhone proof

`RoomInputMonitor.swift` configures an AVAudioSession in record/measurement mode and measures microphone level. `FirebaseLoungeService.swift` exchanges membership. The Xcode microphone purpose string says that audio stays on the device. The project has no room audio sender, receiver, remote playback or configured voice service. The debug emulator configuration is limited to a simulator and uses 127.0.0.1. This Windows PC has neither Xcode's iOS SDK nor two authenticated iPhones available for an audio call. The course requires tutor approval before adding another backend service.

The smallest device experiment is a Debug build on a Mac with two iPhones, a reachable test identity/room setup and an agreed audio transport. A same-Wi-Fi peer transport can be evaluated without buying a service. Update the microphone explanation before transmitting audio. Join muted, speak a different phrase from each phone, mute one direction, then leave and rejoin. Test microphone denial, an interruption and suspended access. Record which phone heard each phrase and whether audio stopped on mute and leave.

## Verification

The final integrated run passed **196 distinct Swift tests**, **33 backend tests**, and **36 Swift client checkpoints** against the Firebase emulators. The dedicated practice fixture exercised the test that the general Swift run skips. It also repeated one validation test. The figures above count each Swift test once.

| Swift client probe | Passed checkpoints |
| --- | ---: |
| Booking, confirmation, calendar conflicts, privacy and cancellation | 12 |
| Direct messaging | 4 |
| Auth, reports, suspensions and lounge membership | 10 |
| Moderation and coach verification queues | 4 |
| Live lounge membership subscriptions | 6 |

All 80 app Swift source files parsed. All 41 core source files typechecked with the app's MainActor default. The asset check decoded all four clip/poster pairs and checked the Xcode scheme, microphone text, privacy manifest and theme contrast. A native app build, taps, playback, VoiceOver, Dynamic Type, iPad layout and actual speech still need Apple hardware or an iOS simulator as appropriate.

### Reproduce locally

Use the [emulator setup](../backend/README.md) with the installed CLI and cached binaries. Run `npm test` under `backend` for the rules suite. To run the Swift journeys on one local stack, start `npm start` there and set `NEXUS_TEST_EMULATORS=1` for the Swift test process. On Windows this session used `swift test --build-system native -j 4 --disable-automatic-resolution`. With the stack running, run these commands from the repository root:

```text
python tools/verify_firebase_workspace.py --booking
python tools/verify_firebase_workspace.py --messages
python tools/verify_firebase_workspace.py
python tools/verify_firebase_workspace.py --review-queue
python tools/verify_lounge_stream.py
python tools/verify_resources.py
```

Run `npm run test:practice` under `backend` with the manual stack stopped. The helper starts its own disposable emulator and provisions verified coach fixtures. For an iPhone demo, open **Studio** as the coach to publish a time, then **Coaches** as the player to request it. Accept it in Studio, attach a plan and refresh **My sessions → Session details** on the player's phone.
