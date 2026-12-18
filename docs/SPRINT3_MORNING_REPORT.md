# Sprint 3 morning report

The branch `sprint3/almeshari-work` continues from `98b3d08`. This session used local Firebase emulators and spent BD 0.

## What works

- **Lounge voice** (`7ac9e6b`). Two signed-in members join the same room, select each other and tap **Join voice muted**. Each can unmute, hear the other, deafen, leave and rejoin. A live suspension stops the call. The controls follow the submitted Figma lounge screen. Audio travels directly between the two devices and needs a reachable network such as the same Wi-Fi.
- **Direct messages** (`b28ad05`). Refreshing after a disconnect fills in missing pages and preserves previously loaded history. A failed refresh can be retried.

## Local evidence

| Check | Result |
| --- | --- |
| Two isolated browser clients running the app’s bundled voice page | 12 checks passed. Each decoded the other’s 480 Hz or 960 Hz microphone signal. Mute stopped outgoing sound, deafen silenced playback and the microphone, leave removed membership, rejoin started muted, and a mid-call suspension cut both streams. |
| Swift and Firebase | 199 distinct Swift tests and 34 backend tests passed across the main run and the separate coach fixture. Two Swift accounts recovered 43 missed messages in an 85-message conversation in server order. The separate Swift messaging probe passed all four checkpoints. |
| Source and build checks | 82 Swift files parsed, 41 core files typechecked with MainActor isolation, and project/resource checks passed. Local workflow checks covered eight branch, event, marker and cost cases, Bash syntax, the simulator build step and the ZIP upload path. |

## iPhone and build handoff

On two iPhones, use different test accounts on the same Wi-Fi and a reachable authorized Firebase test project with the updated Realtime Database rules. Check actual speech in both directions, the microphone and local-network prompts, speaker or headset routing, interruption recovery and the suspended **Join** message. This Windows PC has no iOS SDK or paired iPhones.

The final local commit carries `[ios-build]`. A qualifying push to this branch requests an arm64 simulator build and an artifact containing `NEXUS-simulator.zip`. A private repository also needs the existing `NEXUS_FREE_IOS_BUILD=true` confirmation after the owner checks the included allowance. The hosted build disables loopback and needs the team's Firebase client settings for connected journeys. The workflow has not run on this revision.
