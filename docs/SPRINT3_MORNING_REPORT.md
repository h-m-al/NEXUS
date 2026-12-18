# Sprint 3 morning report

## What changed

| Journey | Result |
| --- | --- |
| Lounge voice | Two members can speak on the same Wi-Fi. A player who denies microphone access can listen, then enable the mic. **Stay in lounge** keeps the call connected. **Leave lounge** stops voice and removes room membership. Rejoining starts muted. |
| Content moderation | Report a numbered member from the room roster. The form carries the selected account and room to the moderator. Reporters can reopen decisions in **Profile → My reports** after signing back in. A suspended player sees the same return time during an interrupted call and on the next Join. The other participant sees no suspension details. |
| Squad finder | The saved favourite game, language, rank and play style influence the order and explain the match. Private profiles work. Turning personalization off restores catalog order. |
| Session booking | When another player takes a selected time, the app refreshes the coach’s openings and preserves the training focus for a replacement request. |

## Local verification

- **21 two-client voice and moderation checks passed.** Independent browser clients decoded distinct microphone tones. The run covered mute, deafen, listen-only, Stay, Leave, rejoin and a real report decision through the Swift app services.
- **201 distinct Swift tests and 34 backend tests passed**, including the separate verified-coach fixture. The Swift client probes also passed 10 moderation and membership checks and 14 booking checks.
- **Build preparation passed.** All 82 app and UI-test Swift files parsed, 41 core files typechecked, and project resources passed validation. Eight local workflow cases covered branch selection, the commit marker and the private-repository cost guard. The workflow packages `NEXUS-simulator.zip` on a successful build.
- All changes are local. Spending was **BD 0**.

## Two-iPhone check

1. Sign in as different players on the same Wi-Fi. Join the same room and select each other. Deny one microphone, listen to a spoken phrase, allow access in Settings, then speak in both directions. Check mute, deafen, headset routing and an incoming-call interruption.
2. Tap **Leave**, choose **Stay in lounge**, and confirm audio continues. Leave again, confirm, and check the other phone’s roster. Rejoin and verify the microphone starts muted.
3. Report one member from the roster. Start a call, then suspend that account from a separate moderator session. Check the target’s local return time on the phone and on Join after leaving. Check that the other phone reveals no deadline. Sign back in as the reporter and reopen the receipt.
4. Check the squad match reasons after a profile edit and the replacement-time message after another player takes a coaching opening.

This PC has no iOS SDK or paired iPhones. A connected device test needs the approved test project with the current Firebase rules and report index. Build and device services stayed closed. The branch is `sprint3/almeshari-work`; the tip carries `[ios-build]`.
