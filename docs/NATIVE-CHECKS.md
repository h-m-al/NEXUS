# NEXUS · Native review checklist

Use the current editable source. Never use an earlier binary as proof of this revision. Record the source digest, Xcode build, device model, simulator runtime, appearance, operator and outcome for each run. Keep images, test records and login data private.

## Full SDK check before the UI suites

Run `python3 -B mac_full_build.py` in the extracted root on the Mac. This uses the original Xcode project and writes private results in a separate sibling directory. Read both build logs. Resolve warnings and rerun. The isolated UI suites below exclude Analytics, so they cannot substitute for this step. Use the standard project with the required private settings separately for real provider checks.

## First check on a clean Mac

Use a local Apple silicon Mac and Xcode 27 for the automated path. The target minimum is iOS 26. The project uses object version 110. Verify compatibility before relying on Xcode 26. Use a standard iPhone and iPad on the same iOS 26+ runtime. For the full project, resolve the exact Firebase package in Xcode. Build the NEXUS scheme for each device and inspect Debug and Release diagnostics. Save the Issue navigator result. Check the AppIntents metadata warning on the full build before making a build-setting change. Do not hide warnings or disable the issue gate.

Use the classroom setup in README.md on the same Mac. Start with a clean installation and the Local Firebase emulator label. To switch from a persisted demo role, sign out first. Select Log in. Verify the signed-in identity in Profile, including after backgrounding and a cold restart. Silence or hide the keyboard only when needed. Never capture an account password or private test file.

## Independent rehearsal commands

Run the following separately from the source root. Stop the classroom stack before automated connected runs. The scripts do not reuse the four classroom identities. They provision separate ephemeral test users, including a second coach, and remove their private fixture from the disposable tree. They require the local CLI installed from backend/package-lock.json and matching cached JARs. Confirm the selected developer directory, Python 3.10+, Node and Java are on PATH.

```sh
python3 -B review_mac.py verify
python3 -B review_mac.py connected --check-host
python3 -B review_mac.py demo
python3 -B review_mac.py accessibility
python3 -B review_mac.py connected
python3 -B review_mac.py enforcement
```

Each Mac invocation runs in a fresh QA directory alongside the extracted folder. Analytics SDK references are removed only in the disposable rehearsal project. Auth, Firestore, RTDB, media, security rules, Swift implementation and UI tests remain the reviewed source. The normal Xcode project must be checked separately with SDK dependencies. The helpers require each named XCTest to execute and pass and retain original native results locally. Treat build warnings, incomplete steps, identity mismatches and missing attachments as open issues. Keep QA directories, raw results and test runners private. The connected and enforcement checks are separate to preserve both a proposal and an applied restriction.

## Feature checks

| ID | Native journey and acceptance check |
|---|---|
| F01 | Teammate uploads an original bundled clip via Reels. Player must be unable to retrieve pending data. Admin previews and approves. Player reloads and plays the exact clip, comments and saves only once. Remove it and check access again. |
| F02 | Play → Squad finder. Create, search, clear filters, occupy the last seat, queue a second member, free a seat and verify promotion and protected access. |
| F03 | Play → Lounges. Join two accounts in the same room. Try listen-only and permission denial first. Verify two-way speech, mute, deafen, minimise, an interrupted input, leave cancellation, confirmed leave and muted re-entry. Check host lock, removal, retained squad seat and an enforced restriction. |
| F04 | Profile. Change handle, game, self-reported rank and visibility. Open another player’s shared card. Verify only their approved highlights appear. Hide the profile and confirm the other account loses access. Check again after relaunch. |
| F05 | Coaches. Compare quotes, book an available time, retry a competing reservation and respond to a proposed change. Confirm the original reservation stays protected. No payment occurs. |
| F06 | Coach → Studio. Check overlap handling, pending order, reasoned decline, booking confirmation, completion and earned versus locked badges. |
| F07 | Inbox. Send a request, accept, exchange messages, check read timestamps and retry. Clear one side, block and report a specific message. |
| F08 | Report a participant or clip and record its reference. Admin → Reports → matching case. Record the public explanation and separate staff-only context. Player → Profile → Profile section → My reports. Match the full reference, date and decision. Paste the same reference into the lookup field without changing letter case. Confirm it reopens the same receipt. Other accounts must be denied. Also demonstrate original content removal, typed ban confirmation, suspension reason and coach approval or rejection under Verify. |
| F09 | Profile settings. Exercise System, Light and Dark, profile and contact privacy, blocking, failed-save recovery and persistence. |
| F10 | Check incorrect registration, confirmation mismatch, keyboard submission, fresh sign-in, email verification and recovery, Keychain restoration, role grants and sign-out. Confirm another identity never inherits private pages. |
| X1 | Saved clip → Play. Verify the matching game is selected. Clear it and inspect the restored catalogue. |
| X2 | Confirm a booking. Assign an ordered plan as its coach. Verify the player sees the same steps, an outsider is denied, and the participants can reopen after completion. |

## Device and accessibility pass

On both devices repeat the critical paths in light and dark appearance. Check portrait, landscape, iPad split view, software keyboard and the largest accessibility text sizes. Use VoiceOver to navigate tabs, modal focus, confirmation actions, playback controls, microphone state and private receipts. Verify text wraps without clipping and primary controls stay reachable. Confirm relaunch persistence and denied access after sign-out.

For voice use two people with separate audio routes and a network permitting direct ICE. Do not infer speech from indicators alone. Note microphone permission, actual audible speech in each direction, client errors, peer state, route changes and whether the network blocks peer connections. A physical device cannot access a Mac emulator at the device's own loopback address. The classroom configuration is for simulators on the same Mac.

## Outstanding owner checks

Verify the approved hosting arrangement, trusted workers, HTTPS media gateway, real signed Cloudinary storage, delivered Analytics event, public repository access, credits and course disclosures separately. Never package private test credentials, personal screenshots or private server settings. Keep evidence outside the public source.


## Rehearsal data and proof

The class-stack start command gives four reusable logins and a second, comparison-only coach. Use Dune Coach for the interactive booking. To demonstrate a completed session on a device, publish an available time early enough to finish, book it as a player, confirm it as the coach, and attach an ordered plan. Keep that emulator session running. Mark completion after the scheduled end and reopen the plan from each account. Check access as the unrelated player. The project includes a separate emulator test starting with an elapsed sample booking. It does not prove the native experience or prepopulate the classroom with completed bookings.

The private UI runner can save selected screenshots after successful runs. Inspect each image for privacy. These are rehearsal evidence only. Use the live Xcode Simulator during the formal project demonstration.
