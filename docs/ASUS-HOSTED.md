# Trusted operator checks

**For the authorized operator only.** The [Mac guide](MAC-CLOUD.md) covers normal sign-in. No teacher or student needs an operator login to use an ordinary account. The commands below describe controlled testing. No deployment, key transfer or live mutation is authorized by this guide.

## Local validation

Use Node 24, PowerShell 7.4+, Python 3.10+ and a clean, unconfigured source extraction. No inherited emulator, cloud credential, debug or Node runtime overrides should be present. Keep personal paths, operator inputs, CLI sessions and test accounts off screen.

~~~powershell
$client = Read-Host 'Absolute path to the original external Hosted.xcconfig'
$policy = Read-Host 'Absolute path to the approved external operator policy'
python -B prepare_cloud.py check --config "$client"
if ($LASTEXITCODE -ne 0) { throw 'Stop and verify the client input' }
node backend/hosted/operate.mjs $policy verify
if ($LASTEXITCODE -ne 0) { throw 'Stop and verify the operator policy' }
~~~

The preparation helper checks client settings and the reviewed origin locally. The launcher verifies the policy fingerprint before parsing the approved data. These checks do not verify cloud access or billing. Only the original six-line client file goes to the authorized Mac user by a separate private channel. Never forward the operator policy, CLI profile or server credentials.

Install the locked dependencies once in the trusted operator copy if absent. The offline command requires a populated npm cache.

~~~powershell
npm.cmd --prefix backend ci --offline --ignore-scripts --no-audit --no-fund
~~~

## Authorized service checks

Before live access, confirm the approved project, billing disabled, available quotas, matching deployed rules and indexes, and a valid authorized CLI session. The default Firestore database must be in me-central1 and the Realtime Database in europe-west1. Stop on any mismatch. Run only the specifically approved operation and review failures privately.

### Squad access

The [manual operator](../backend/hosted/HostedSquads/worker.mjs) watches one squad for 1–30 minutes. Use its exact ID. This example checks the existing catalogue squad without requesting a write.

~~~powershell
$squad = 'rl-doubles'
node backend/hosted/operate.mjs $policy squad --check $squad 1
~~~

The separate `--apply` mode writes short-lived grants. On an authorized manual trial, stop it with Control-C. If renewal ceases, access expires within 15 seconds of the last authorized snapshot. Reconnect muted. Check both loss of access and recovery using the same squad. The [request-driven service](../backend/hosted/HostedSquads/service.mjs) is a separate option for independent renewal. It requires a trusted HTTPS proxy and a dedicated short-lived workload credential with automatic rotation. Test recovery after a credential refresh. A successful availability check alone cannot prove a grant. A timed operator trial does not establish independent operation.

### Media

The [release client](../Configuration/HostedDefaults.xcconfig) and [gateway configuration](../backend/hosted/media-origin.json) select a reserved HTTPS origin. Media was last recorded as disabled. The earlier one-Mac listener, DNS override and temporary certificate belong only to earlier lab builds and cannot test this release. See [service readiness](HOSTING.md). Do not change trust, send credentials to the reservation or upload media during preparation.

### Coaches

Use the selected applicant’s exact Auth UID privately. A valid approval requires an eligible applicant, an independent authorized moderator, a public explanation and distinct immutable staff context. The two existing identities retain their pinned public profiles. A new eligible applicant must pass the additional public-field checks. A decision alone does not establish a claim or published listing.

~~~powershell
$coach = Read-Host 'Approved fictional coach UID'
$coach | node backend/hosted/operate.mjs $policy coach --check
~~~

For a coach already published, check the separate achievement refresh.

~~~powershell
$coach | node backend/hosted/operate.mjs $policy progress --check
Remove-Variable coach
~~~

Each `--apply` requires specific approval. Refresh the role token through a fresh sign-in. Check the listing from another account. Refresh achievements only after a genuine completion or rating. Repeat the refresh after restart and verify no duplicated credit.

### Account enforcement

Ordinary dismissals and lounge-only decisions use the app. A pending account-wide suspension or permanent ban requires a separate trusted action. Use a separately authorized disposable subject. Never sanction the demonstration accounts. The check reads only the explicitly selected case and related authorization state.

~~~powershell
$ref = Read-Host 'Full report UUID'
$subject = Read-Host 'Independently verified subject UID'
"$ref $subject" | node backend/hosted/operate.mjs $policy moderation --check
Remove-Variable ref,subject
~~~

The separate `--apply-suspension` and `--apply-ban` modes require approval for the exact report, subject and action. The worker checks the independent reviewer and protected accounts. A permanent ban also requires verified Auth disablement. Firestore, RTDB and Auth cannot commit as one transaction. On interruption, check every provider and the pending receipt before explicit retry. Reject changed revisions, unrelated disabled accounts and unpaired legacy markers. The temporary deadline remains tied to the original review. Verify expiry or authorized restoration and fresh access separately.

## Independent worker boundary

The release includes a source snapshot of the [isolated media service](../backend/managed-media/server.mjs). Its default is reservation only. Compare its exact revision, ownership, approved service identity, access settings and free capacity before considering activation. It never runs the trusted workers. A cold start or successful liveness check does not establish media readiness.

A separately approved team host would need the following capabilities. The deployed infrastructure and authorization are still missing. Never place a general Firebase operator session or an administrator identity in the media process. Do not expose any loopback service directly on the internet.

- Route only the exact path `/v1/squad-grants` on the app's approved HTTPS origin to `127.0.0.1:8792`. Keep the media upstream on `127.0.0.1:8791` isolated. Replace Host and X-Forwarded-Proto at the trusted proxy. Preserve a single Authorization header and Content-Length. Disable request logging of private data. A second service on an unrelated hostname will not work with this build.
- The trusted POSIX launcher uses `node backend/hosted/operate.mjs "$policy" squad-service --serve`. The policy is supplied privately. The issuer must rotate the file named by `NEXUS_SQUAD_WORKLOAD_FILE` atomically. Exact fields are project, host, firebaseWebApiKey, accessToken, issuedAt and expiresAt. Use epoch milliseconds, at most one hour, with a dedicated short-lived RTDB writer. A privileged issuer must enforce scope independently. With no issuer the service refuses to operate. A readiness response only checks configuration. Join and renewal require fresh caller-authorized membership and a conditional grant followed by client-side RTDB confirmation.
- For one independently approved coach publication, achievement refresh or account action, a trusted operator can use `node backend/hosted/operate.mjs "$policy" workload --consume`. This is a local-only command on the approved worker host. It needs an authenticated, separately authorized job issuer. There is no public job API. The issuer verifies the human decision, current application or report revision, action and subject. It provides a single short-lived, least-privilege OAuth authorization using an owner-only file named by `NEXUS_APPROVED_JOB_FILE` outside the application. See [the exact job contract](../backend/hosted/workload.mjs). Job lifetime is at most two minutes. A coach job uses the application revision, including for a progress refresh. A moderation job uses the exact reviewed report revision. No automatic sanction or blanket grant is implied.
- Both file-backed routes require a dedicated non-root POSIX process, a private directory with mode 0700 and a regular file with mode 0400 or 0600. Never store issuer material in this project. No permanent service account key is needed. File checks do not certify provider permissions. Limit network and IAM access to each worker's specific role. Operator reads check project, billing and database region before the one-shot job. Verify time synchronization.
- The one-shot path consumes a nonce in `workerApprovals` and acquires an account lock in `workerLocks` atomically. No mobile client is allowed to manage these records. A crash can leave a deliberate hold. Inspect the source decision, Auth, listing or receipt, RTDB state and any partial Firestore writes before an authorized reconciliation. Do not retry around a hold or mix manual and workload operations. An unrelated external claims writer cannot be serialized by this worker.
- Run `npm run test:operators` in the backend directory after installing locked dependencies with Node 24. Run `npm run test:grants` separately with the local Firebase emulator prerequisites. It takes over 31 minutes and checks renewal, promotion, expiry and recovery against a disposable project. It does not use real cloud credentials.
