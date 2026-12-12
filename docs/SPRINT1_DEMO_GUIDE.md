# Walk through the Sprint 1 app

Use fictional values throughout. These are expected outcomes for a native walkthrough. Record actual outcomes, device, OS and captures when running the app. The first-launch examples assume fresh demo data. If a persona was used earlier, inspect its saved preferences first.

## Player · demonstrate one change across three screens

1. Choose **Player → Fill sample details → Sign in to demo**. Reels opens **Highlights**. With the default player, Rocket League's **The second touch** appears first. Expand **Match breakdown**, tap the heart, tap **Save**, then select **Saved**. The same card should appear with its selected controls.
2. Open **LFG**. Clear any existing filters. **Back-post rotations** matches Rocket League, English, Gold and Competitive. Join it. Occupancy changes from 2/3 to 3/3. The **Joined squads only** filter retains it. **Profile → Local activity** gains one joined squad.
3. Open **Edit profile**. Enter a two-character username and tap **Save** to show validation. Correct the username. Choose **Apex Legends** as the only favourite game, **Bronze**, **French** and **Casual**. Save.
4. In Reels choose **For you**. **The quiet rotation** now appears first. In LFG turn off **Joined squads only** and clear search, game, rank and language filters. **Edge of the ring** moves to the top. The visible reasons explain all eight possible match points.
5. Filter by **VALORANT**, **Platinum**, **Arabic**. Find **Squad Alpha**. Enter an unmatched search term and use **Clear search and filters** to recover. **Five-stack scrim** displays full capacity. Find your joined squad, choose **Leave squad**, cancel once, then confirm and check the count.
6. Relaunch the app. Confirm the role, edited profile and saved highlight survive. Open **Profile → Sign out** and confirm. Use another role to demonstrate its independent local profile and reactions.

## Coach · rehearse a lesson

1. Select **Register**, choose **Coach** and fill sample details. Deliberately change confirmation and submit. Correct the mismatch and tap **Register for demo**.
2. The **Coach dashboard** opens with fictional practice material. Open **Retake timing**, review the objective, follow its three drill steps and read the debrief question. Return and inspect **Back-post rotation**.
3. Open **Profile** and check the coach's own preferences. On fresh data the handle is **OrbitCoach**. Open Reels and LFG to see how the profile influences their results. Sign out through Profile.

## Admin · review and reload decisions

1. Enter the **Admin** demo. On fresh samples the queue starts with four pending reports, including two high priority. Combine **Clips**, **Pending** and search `NXR-1043`. Open the result, read the fictional evidence, select a decision and cancel the confirmation. The report should remain pending.
2. Confirm a decision. Return, switch to **Reviewed**, and keep or clear the category/search as needed. Reopen the same report and inspect its recorded status and review time. To exercise all outcomes, use separate pending IDs `NXR-1042` through `NXR-1045` for warning, suspension, ban and dismissal.
3. Open **Verify**. With fresh records, approve **Phantom**. Open a different pending application such as **Vortex**. Check that rejection requires a nonblank reason. Enter a fictional reason, confirm and find the application under **Rejected**. Sign out, return as Admin and verify both types of decision survived.
4. The options menus offer separate resets for reports and coach applications. Each replaces just its own local sample data after confirmation. Capture evidence before resetting a reviewed record.

## Native evidence sheet

| Check | Record during the actual run |
| --- | --- |
| Device, OS, Xcode, revision | [iPhone] · [iPad] · [SDK/runtime] · [exact reviewed snapshot] |
| iPhone/iPad navigation | [Role start, tab labels, back, sign-out, keyboard and sheet behavior] |
| Accessibility and appearance | [Large text clipping, light/dark contrast, VoiceOver labels, selection and reading order] |
| Recovery and persistence | [Cancel, invalid input, empty list, relaunch, actual vs expected result] |
| Individual evidence | [Student's own screenshot, caption, contribution and genuine commit URL when available] |

For each result, record the action that produced it. A visually correct screen alone cannot establish a saved decision or an individual's contribution.
