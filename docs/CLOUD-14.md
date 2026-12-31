# Cloud-14 change and test record

**Historical reference only.** These instructions and results apply to Cloud-14. Follow the [current setup](../START-HERE.md) for Release 21.

**Scope** — Test candidate prepared on 30 December 2026 from the supplied Cloud-13 Mac archive. Input SHA-256 was 359ed25a99ec919d08e746cc0ca122f3ed0424aa0d6c1f888c12b2ce2a684a49. This is a separate copy. No changes were pushed or deployed.

## What to check on the Mac

| Area | Change | Evidence still needed |
| --- | --- | --- |
| Firebase entry | The normal scheme needs a bundled client. Missing settings show instructions. Only the dedicated Debug simulator scheme and disposable builds can opt into the emulator. The launcher removes the emulator scheme from its private working copy. | Run both Apple destinations and confirm a real new login, verification, reset and relaunch. |
| Deafen | The native state now uses speaker.slash.fill. The WebKit control toggles an inline SVG and label. | Check the rendered icon, real playback and mic on two devices. |
| Voice navigation | The minimised bar uses the tab accessory on supported systems and a top inset on older systems or at accessibility sizes. The connected screen requests confirmation before leaving an active or remembered room and joining another. | Confirm all tabs remain tappable and a failed leave prevents a second join. A local reminder per project and account is not a server lock. Test old seats, interrupted joins and simultaneous sessions on separate devices. Squad membership is separate. |
| Keyboard | Sign-in and report toolbars belong to the active form. Booking and application dismissal actions attach to a single control. | Check Done at normal and large text sizes with the software keyboard onscreen. |
| Coaching and iPad | Updated proposal affordances in both routes and increased the reading width and minimum list row height on regular-width layouts. | Test an available slot and a conflict. Check portrait, landscape and split view. Capture the exact screen if a sizing issue remains. |
| Video | Added a gated HTTPS proxy option and a separate host packaging utility. The classroom limit and path are preserved. | Provision a reviewed independent service. Verify a real new upload, denial, approval, playback and removal on separate devices. |

## Local verification on Linux

The following checks exercised that earlier archive. No real credentials or hosted records were used.

| Test command | Passed |
| --- | ---: |
| python3 -B -m unittest test_analytics test_cloud_preparation | 13 |
| python3 -B -m unittest discover -s scripts | 30 |
| node --test hosted/*.test.mjs hosted/*/*.test.mjs | 37 |
| node --test tests/media.test.mjs | 4 |
| node --test tests/voice-recovery.test.mjs | 9 |
| node --test tools/*.test.mjs | 47 |

Run Node commands from backend. Run Python commands from the project root. Additional checks include both project layouts, schemes, input hashes, local staging with fictional client settings, shell syntax, JavaScript syntax, all four bundled clips and posters, asset references, privacy declarations and 32 colour pairs. The tests include mock data and simulated failures. The Swift launch and native UI assertions are prepared for the Mac.

**Still open** — Run the Windows checker on the ASUS, the Mac launcher, native builds and UI tests, Swift and Firebase emulator suites, live Firebase and Cloudinary workflows, hardware voice and an independent installation. The earlier Cloud-13 Windows results are historical. No hosted credentials, deployed independent endpoint, account provisioning or signing identities are included. Record each result against the exact ZIP and test environment. Keep these internal test notes separate from the course README.
