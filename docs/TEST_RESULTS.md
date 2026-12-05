# Sprint 1 verification record

**5 December 2026 · Windows 11 · Swift 6.4 (swift-6.4-RELEASE), +assertions, x86_64-unknown-windows-msvc.** After the two storage corrections, the complete Swift Testing run passed **74 tests in 12 suites** with zero failures and exit code 0. This covers the working-tree sources on top of local commit `4567363`.

After the local Git email correction, a fresh Windows build of the working tree on corrected commit `3044eebff083` passed all 74 tests in 12 suites with exit code 0.

## Package execution

From the NEXUS repository root, the baseline and final commands were identical. The extra flags keep package metadata and build outputs project-local and disable automatic dependency resolution.

```powershell
swift test --disable-automatic-resolution --disable-dependency-cache --manifest-cache none --cache-path .build/cache --config-path .build/config --security-path .build/security
```

| Run | Recorded result |
| --- | --- |
| Clean original branch | 41 passed in 4 moderation/verification suites |
| First five-area integration | 41 moderation + 11 community + 9 discovery = 61 passed |
| After review and recovery fixes | 44 moderation + 11 community + 10 discovery = 65 passed |
| Package including player journey, before the storage audit | 44 moderation + 11 community + 10 discovery + 1 journey = **66 passed**, zero failures |
| Eight independent tests against the original storage code on Windows | 6 passed, 2 failed, 4 failed expectations, exit 1 |
| Complete package after both storage fixes on Windows | **74 passed**, zero failed, 12 suites, exit 0 |

SwiftPM on this Windows toolchain printed separate Swift Testing summaries per test target. The final summaries were 48 moderation/verification tests in 6 suites, 14 community tests in 2 suites, 11 discovery tests in 3 suites and 1 journey test in 1 suite. The legacy XCTest runner printed zero XCTest cases because these files use Swift Testing. The installed SDK emitted a WinSDK/SwiftShims `wchar_t` module warning during the initial build. SwiftPM also warned that it could not create the `.build/debug` convenience symlink. The compiled tests ran from the platform-specific build directory.

| Area | Actual checks exercised |
| --- | --- |
| Moderation and verification | Four report decisions, approval/rejection, reasons and dates, search + category + status, duplicate reviews, invalid IDs, failure-before-publish, reset, corruption, schema checks and disk reload. Added three specific regression cases for category intersections, decision chronology and rejection reasons at the storage boundary. |
| Community | Handle/bio/favourite validation, combined search and filters, deterministic points and ties, full/duplicate/unknown joins, leave, two-persona disk round trip, stale-scene writes, failed save and corrupt archive retry. |
| Discovery | Sample credential format/length, confirmation mismatch, role-only session persistence, unknown saved roles, favourite ordering, likes/saves across reopen, role separation, concurrent-window preservation, failed saves and confirmed recovery of damaged reaction data. |
| Integrated Player data flow | Enter demo → set favourite game, rank, language and style → verify both recommendations → join the recommended lobby → bookmark recommended story → reconstruct session and repositories → check restored values → sign out. |

## Storage audit verification on Windows

The two original repository files matched the review pack’s baseline SHA-256 values. The eight new tests were installed before editing either repository. To reproduce the failures, run the following command from the NEXUS root on that pre-fix snapshot.

```powershell
swift test --disable-automatic-resolution --disable-dependency-cache --manifest-cache none --cache-path .build/cache --config-path .build/config --security-path .build/security --filter IndependentAudit
```

| Regression test | Before the fix | In the complete post-fix run |
| --- | --- | --- |
| `repositoryRejectsReviewBeforeReportOnSaveAndLoad` | Both saving and reading a backdated report succeeded. Both expected throws failed. | Passed. Both repository paths reject the record. Pending reports still require a nil review date. |
| `invalidDirectSaveCannotReplaceValidCommunityArchive` | Saving an invalid username succeeded and changed the bytes of a valid archive. | Passed. The save throws and the previous archive remains byte-for-byte intact. |

The other six audit tests passed on both runs. They cover all four report outcomes after reopening storage, invalid coach review chronology, whitespace-only coach rejection, invalid profile edits through the view model, joining/leaving/rejoining a final seat, and the demo’s format-only password check. After applying the reviewed fixes, the unfiltered command above the run table executed all 74 tests. SHA-256 comparison also confirmed both updated repositories and all three new test files match their counterparts in the review ZIP. The final run emitted the Windows `.build/debug` symlink warning and finished with exit 0.

## Compiler and configuration checks

Executed from the same directory. Commands below illustrate the exact source sets used.

```powershell
$groups = @('NEXUS', 'Tests/CommunityCoreTests', 'Tests/DiscoveryCoreTests', 'Tests/ModerationCoreTests', 'Tests/JourneyTests')
foreach ($group in $groups) {
    $files = @(rg --files $group -g '*.swift')
    swiftc -frontend -parse @files
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}
swiftc -frontend -parse Package.swift
$core = @(rg --files NEXUS/Features -g '*.swift' | Where-Object { $_ -match '[\\/]Core[\\/]' })
swiftc -typecheck -swift-version 5 -default-isolation MainActor -enable-upcoming-feature MemberImportVisibility -module-name NEXUS @core
```

- **Syntax:** 32 application/test files and the package manifest parsed, exit 0. Parsing by module keeps the three identically named audit-test files in their own targets.
- **App-mode core:** all 12 Foundation files type-checked together as one module, exit 0. This exposed an actor-isolated default-argument issue in the new Discovery constructors during development. Service defaults now initialize inside their main-actor constructors. SwiftPM also compiled the cores and tests in package mode.
- **Source inspection:** read original Swift sources and tests, reviewed new source files and tracked Git diff. A declaration-name check found no duplicate app type names. Admin detail routes take stable IDs. Review, reset, leave and sign-out paths guard destructive decisions.
- **Xcode and assets:** parsed all 11 asset-catalog JSON manifests and the shared scheme XML. Its three target references match the existing target. Both deployment configurations specify 26.0 and both target configurations include iPhone and iPad. The source folder is synchronized into the app target.
- **Repository checks:** `git --no-optional-locks diff --check` completed. Reviewed tracked and untracked change names. A filename and pattern scan excluding Git/build caches found no private-key headers, recognized token formats, signing files, backend configuration, IPA or ZIP in the review files.

Some sandboxed Swift/Git invocations could not start or reported that the checkout was outside a work tree. The checks above were repeated with narrowly scoped execution for this named repository. No installation or Windows setting change was required.

## Pending native evidence

Windows lacks Xcode, the Apple SwiftUI SDK, Simulator and VoiceOver for iOS. The conditional Apple observation/UI code, type-checking of SwiftUI bodies, Apple asset compilation, native linking, runtime rendering, rotation, touch navigation, accessibility, simulator packaging and Appetize launch are unverified. No CI job ran. Run the [build guide](APPETIZE_BUILD_GUIDE.md) and record actual outcomes using the [demo guide](SPRINT1_DEMO_GUIDE.md).
