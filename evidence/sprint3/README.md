# Sprint 3 native assessment evidence

The dedicated [workflow](../../.github/workflows/sprint3-evidence.yml) builds the published NEXUS app and backend at `2f7a8cfe2104cc9a0924bfcbf491f1ef4f154e56` from a temporary Git archive. The workflow and test harness come from the pushed revision. The two hashes are recorded separately. The archive excludes the working tree, local Firebase settings, the gateway edits and the original demo UI test. Only the temporary synchronized UI-test target receives the new test and disposable logins.

## Before your manual push

1. Confirm the existing `xcode-27` runner has an iOS 26+ simulator, sufficient included macOS minutes and artifact storage. Keep paid usage disabled. The 25-minute timeout limits runtime. It does not guarantee free usage. Private repositories also require the existing `NEXUS_FREE_IOS_BUILD=true` approval variable. Skip the push if the allowance is uncertain.
2. Check the local evidence commit on `sprint3/almeshari-work`. Its parent should be `2f7a8cf`. Expect only the new workflow and the four files in `evidence/sprint3`. Keep the gateway edits uncommitted.

```powershell
git status --short --branch
git log -1 --format="%H %P %s"
git diff --name-status 2f7a8cf HEAD
```

3. Only the owner should push, using a credential permitted to add a workflow. Pushing this commit starts the hosted evidence job if the guard passes.

```powershell
git push origin sprint3/almeshari-work
```

The evidence job accepts only a push to this branch with `[s3-evidence]` in the tip message. Do not include the existing `[ios-build]` marker. The packaging workflow also listens to this branch and can appear as skipped on a push. Its simulator job requires the separate marker or manual dispatch. The workflows use separate concurrency groups. No merge to main, production credentials, cloud project, app package or Revyl session is needed.

## What a passing run demonstrates

The pinned Firebase CLI starts Auth, Firestore and Realtime Database on the Mac's loopback interface under `demo-nexus`. Before seeding, the harness waits up to one minute for Auth and for both databases to reject anonymous reads. The published seed creates disposable accounts. The teammate authenticates and joins a new room using the Realtime Database API. The app itself signs in the reporting player and later the independent moderator. The test starts with an empty report queue.

| Original screenshot | Required native UI state |
| --- | --- |
| `01-leave-confirmation.png` | The player has joined the teammate. The native leave prompt is open. The test stays in the room. |
| `02-report-participant.png` | The member menu opened the targeted report form. The participant, reason and room-specific details are visible before submission. |
| `03-private-receipt.png` | The player submitted through the UI and opened the pending report in My reports. |
| `04-proposed-suspension.png` | The moderator opened the same report, selected the seven-day lounge suspension and entered a reason. The test opens the confirmation prompt and cancels. |

These images demonstrate native UI with local Firebase services. They do not demonstrate live audio, a second iPhone, production services or an applied suspension. Use the room identifier and receipt ID to correlate the case. The example incident is fictional.

## Download and inspect

Open the successful **NEXUS Sprint 3 native evidence** run and download **NEXUS-Sprint3-Evidence-2f7a8cf-…** within seven days. Extract the four PNGs and `manifest.json`. Check that the text is legible and the same room is visible across the report and review before submitting. The manifest identifies the test, device, runtime, report, source commit, harness commit and PNG hashes.

The job requires one passed test, four distinct named PNG attachments of the same resolution with valid chunk checksums, and the app's actual receipt ID matching the only Firestore report. It checks that the reporter and moderator read the same version, the reported player gets HTTP 403 and no suspension took effect. The screenshots and manifest may show disposable account IDs, the room ID and the report ID. The raw result bundle, compiler log, generated logins, tokens and incidental screenshots are excluded from the download.

Failure prevents evidence publication. Check the failed step for the service name, last available `NEXUS_STAGE_` marker, Swift source location or error category. An empty stage list can mean the build failed before the test started. If attachment validation fails, inspect the exporter and naming rules before retrying. Never substitute a screenshot from another run.
