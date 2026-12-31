# NEXUS · Instructor setup

**IT8108 · Section 4, Group 4 · Release 21 connected candidate · Folder 12**  
Open **NEXUS.xcodeproj**. Select **NEXUS** and press **⌘R**. The assessed app uses the team's existing Firebase project. You will need the separate private client configuration before launching.

## Before you begin

- Use an Apple silicon Mac, Xcode 26.6 or 27, an iPhone and an iPad simulator with iOS or iPadOS 26 or later, and internet access. Select that Xcode under **Xcode → Settings → Locations → Command Line Tools**. Decline optional project conversions.
- Obtain the team's **S4-G4 - NEXUS.zip**, its expected SHA-256, the separately supplied **Hosted.xcconfig** and current approved fictional logins. Keep the client file, account sheet, configured build and any recordings private. The file alone grants no admin role.
- You do not need Firebase Console permissions, Apple signing for Simulator, the developer's Windows laptop, Node, Python, a Cloudinary key or any server credential for the direct run. If the client file or an approved login is missing, contact the team. Do not create a new Firebase project.

## Open the application

1. [Verify the archive](docs/MAC-CLOUD.md#check-the-archive) before adding private files. Extract once into a fresh local folder outside Git and cloud storage. Open the **NEXUS** folder containing this guide. Close any older NEXUS project.
2. In **Finder**, copy **Hosted.xcconfig** into **Configuration**, beside **HostedDefaults.xcconfig**. Check that the name ends in `.xcconfig`, without `.txt`. Leave all six lines unchanged. Do not add the file to a target, import a plist or enter any operator credentials.
3. Open **NEXUS.xcodeproj** in that folder. Select scheme **NEXUS** and the **iPhone 17 Pro** simulator. Allow Xcode to resolve the pinned Firebase Apple SDK. Choose **Product → Clean Build Folder** if reusing a previous build machine, then **Product → Run** (⌘R).
4. Look for **Firebase** and match the project ID with your private handout before entering a login. Stop if you see a different project, a local demo picker or a local emulator. **Account setup unavailable** means the app refused to use the supplied settings. Check step 2, remove custom scheme overrides and rebuild. [More troubleshooting](docs/MAC-CLOUD.md#recover-from-a-failed-launch).
5. Sign in as **Player** and check the identity in **Profile**. Switch the Xcode destination to **iPad Air 11-inch (M4)** and run the same scheme. Sign in as **Teammate**. If the phone process stops, reopen NEXUS from the iPhone simulator Home Screen. Use fresh simulators if an old session restores.
6. With permission, open the two fictional contacts in **Inbox**, send a unique line and reply from the other screen. Check the read receipt, switch one device to Light and the other to Dark, then relaunch and compare both sides. This checks shared records beyond the sign-in label. Reading existing conversations can change unread state.

## Walkthrough

| Sign in as | Check in the live application |
| --- | --- |
| Player and Teammate | **Reels → Saved → Find teammates** carries the game into **Play**. Compare a squad roster on both devices. Try a public room separately from the private squad lounge. Inspect **Profile**, account privacy and settings. |
| Echo Rain and Nova Reed, one at a time | Compare game, listing and quotes from **Player → Coaches**. For an agreed future test slot, request as Player, then check **Studio → Coach dashboard** as the booked coach. Compare **My sessions**. In confirmed session details attach a practice plan and read the same tasks as the correct player. |
| Admin | Compare an authorized report reference in **Reports** with the submitter’s **My Reports** receipt. Inspect **Community analytics**. Inspect **Verify** for coach applications. Do not impose penalties or change privileges for a walkthrough. |

Sign out between roles. Leave any active call first. Confirm the previous account’s private content disappears. Use only approved test activity. Do not alter preserved assessment evidence. Obtain authorization before creating records, uploading media, sending recovery emails or taking moderation actions.

## Scope of the live assessment

Firebase handles accounts, shared data, lounge membership and signalling. The team previously exercised connected journeys on iPhone and iPad. This exact archive still requires a clean native run. Independent signed media, private squad grant renewal, new coach publication, achievement refresh and enforcement need the trusted service. Activation remains unverified. An approved report or a saved seat alone cannot demonstrate that service. A bundled reel cannot establish Cloudinary delivery.

Use [all twelve acceptance checks](docs/READINESS.md), [physical voice instructions](docs/VOICE-DEVICE.md) and [independent service status](docs/HOSTING.md). Two simulators joining a lounge cannot verify real microphone audio. Record failures and service limitations separately.

## Classroom retest

In a clean extraction open **NEXUS.xcodeproj** and select **NEXUS**. Run **Product → Test** (⌘U) on iPhone and then iPad. Inspect the test report and Issue navigator, including runtime warnings. The previous ten local tests yielded seven passes, three failures and six warnings. [Retest navigation, search, Profile and keyboard actions](docs/NATIVE-CHECKS.md#release-21-regressions). Return to **⌘R** in the configured copy for live Firebase checks.

## Optional verification and backup

- With Python 3.10+ the optional **Open NEXUS.command** can prepare a private copy from a **clean, unconfigured extraction**. Choose the supplied file if prompted. If macOS blocks the helper, use the direct Finder route above.
- For Debug, Release and the ten local UI tests, keep a separate clean extraction. Place the private file at `~/NEXUS-Private/Hosted.xcconfig` with folder mode 700 and file mode 600. In Terminal, change into that extraction's **NEXUS** folder and run `python3 -B verify_release.py`. Use `--connected` only with the [local Firebase emulator prerequisites](docs/NATIVE-CHECKS.md#release-21-fast-path) to add seven more methods. No automated check here proves hosted availability. Review all build and runtime warnings.
- **⌘U** runs isolated test scenarios. For the optional offline backup only, open **NEXUS-Class.xcodeproj → NEXUS** on a separate simulator. Never enter real logins there. Use the full project and **⌘R** for the assessment.
- After testing, sign out of every role. Keep private files off shared Macs and out of repositories. Preserve authorized evidence according to course policy.
