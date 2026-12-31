# Live voice on an iPhone or iPad

Use two different hosted accounts and two independent audio routes. At least one endpoint must be a physical iPhone or iPad. A second physical device is preferable. A Mac simulator with a working microphone and its own headphones is another endpoint to try. Browser tones, room counts and the local demo do not establish that someone can hear real speech.

## Before class

1. Follow [direct hosted setup](MAC-CLOUD.md#run-the-direct-hosted-build). Open **NEXUS.xcodeproj** and select **NEXUS** in Xcode 26.6 or 27. Keep emulator fallback disabled. Do not install server secrets or administrative credentials on either device.
2. Connect a device running iOS or iPadOS 26 or newer. If prompted, complete Apple pairing, Developer Mode and signing through the approved development team. Confirm that signing supports the configured bundle ID. If it does not, resolve the team and Firebase client registration with the project owner before proceeding. Do not buy a membership or change the shared project to work around signing.
3. Join both endpoints to the same approved Wi-Fi with Internet access and direct peer connectivity. Bring separate headsets. Avoid echo and false positives by keeping speakers out of earshot.
4. Choose each destination in Xcode and press **⌘R**. Check that the login screen identifies the intended Firebase project, then sign in separately as Player and Teammate. Stop if you see **Local Firebase emulator** or a local persona selection. A physical device's loopback address points to itself.

## Two-person check

1. On both devices open **Play → Lounges → Practice commons**. Join the lounge if needed. Verify each account can see the other. Membership persists independently of audio. A private squad lounge also needs two confirmed seats and active, independently renewed grants. Check at 20 seconds and beyond 31 minutes. A waitlisted user must remain excluded.
2. Tap **Voice with** the other member on each device, then **Join voice muted** on both. Allow Microphone and Local Network when prompted. Wait for **Live · 2 in voice** and confirm both start muted.
3. Have A unmute and say a fresh two-digit number. B repeats it after unmuting and replies with a different number. A repeats B's number. Repeat with the roles reversed. Tap **Enable playback** if offered. Check each mute by listening at the opposite endpoint.
4. Test **Deafen** and **Undeafen**. Playback should return with input still muted. Minimise the surface and use the microphone bar to mute. Return to voice and check that the mic stayed off.
5. Choose **Leave lounge → Stay**, then **Leave lounge → Leave lounge**. Check the other participant's roster. Rejoin, choose each other again and use **Listen only** on one device. Verify playback without capture, then explicitly enable the microphone. **Close voice** stops audio but preserves membership.
6. For host controls, use **Change lounge → Leave lounge** if still joined, then **Create a room**. Enter a fictional name, choose **Create room** and share only the displayed room code. On the other device enter **Room ID → Preview lounge**. Test locking before entry, unlock, join, then test removal. The three-dot menu beside a member also opens reporting. Only submit test records when authorized.
7. Close voice and leave the test lounge on both devices. Sign out. Record device models, OS versions, build, network type, permissions and observed audio in each direction. Keep tokens, logins, network addresses, signalling data and conversations out of evidence.

## Recovery and network limits

- Missing input or silence on one side can indicate permission denial or an unexpected headset route. Inspect **Settings → Apps → NEXUS** and the audio output on both devices. Reopen the call after a route change or background interruption.
- A brief WebRTC disconnect pauses both directions for up to 5.5 seconds of recovery. Listening can resume only after the route reconnects and a new authorized read matches the same peer and session. Explicit unmute is required. A failed access check, session change or permanent route failure ends the call. Select each other again to reconnect.
- Firebase authenticates participants and exchanges signalling data. The bundled client uses direct WebRTC candidates with no relay. Working chat or presence does not guarantee a usable audio path. If the classroom blocks peer traffic, try an approved non-isolated Wi-Fi network with Internet access and verify it before the demonstration. Do not disable firewalls or TLS checks.
- Reliable calling across isolated networks would require a reachable TURN relay, permission to operate it, short-lived credentials issued by a trusted service after checking both memberships and a real relay-path test. STUN alone cannot relay speech. No relay or paid service is configured. If a direct path is unavailable, record the voice test as blocked.

For isolated transition checks in the repository root, run `node --test backend/tests/voice-recovery.test.mjs`. The [backend guide](../backend/README.md) covers loopback synthetic audio tests. Never run the emulator moderation fixture against hosted accounts.
