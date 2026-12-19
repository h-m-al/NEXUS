// Run from the archived backend. All HTTP goes through its loopback-only test client.
import { readFile, writeFile } from 'node:fs/promises'
import { resolve } from 'node:path'
import { pathToFileURL } from 'node:url'
import { randomBytes } from 'node:crypto'
import { setTimeout as delay } from 'node:timers/promises'

const { checkEnvironment, signIn, presence, list, read, loungeSuspension } =
  await import(pathToFileURL(resolve('tests/client.mjs')))
checkEnvironment()

// emulators:exec starts the processes. Wait for the APIs and deny-by-default
// rules to respond before allowing the non-idempotent account seed to run.
if (process.argv[2] === 'ready') {
  const pending = new Map([
    ['Auth', ['http://127.0.0.1:9099/emulator/v1/projects/demo-nexus/config', 200]],
    ['Firestore', ['http://127.0.0.1:8080/v1/projects/demo-nexus/databases/(default)/documents/moderationReports?pageSize=1', 403]],
    ['RTDB', ['http://127.0.0.1:9000/loungePresence/startup.json?ns=demo-nexus-default-rtdb', 401]]
  ])
  const deadline = Date.now() + 60000
  while (pending.size && Date.now() < deadline) {
    await Promise.all([...pending].map(async ([service, [url, expected]]) => {
      try {
        const response = await fetch(url, { redirect:'error', signal:AbortSignal.timeout(3000) })
        await response.arrayBuffer()
        if (response.status === expected) pending.delete(service)
      } catch { /* A cold emulator may still be starting. */ }
    }))
    if (pending.size) await delay(1000)
  }
  requireState(!pending.size, 'Emulator readiness failed for ' + [...pending.keys()].join(', '))
  console.log('Local Auth is ready. Firestore and RTDB rejected anonymous reads.')
  process.exit(0)
}

const accounts = JSON.parse(await readFile('.runtime/demo-accounts.json', 'utf8'))
const ids = JSON.parse(await readFile('.runtime/demo-player-ids.json', 'utf8'))

function requireState(ok, description) {
  if (!ok) throw Error(description)
}

async function login(role) {
  const { email, password } = accounts[role]
  requireState(email.endsWith('@example.test'), 'Expected disposable accounts')
  const { status, body } = await signIn(email, password)
  requireState(status === 200 && body.localId === ids[role] && body.idToken, 'Emulator identity mismatch')
  return { uid: body.localId, token: body.idToken }
}

const [player, peer, reviewer] = await Promise.all(['player','teammate','moderator'].map(login))
requireState(new Set([player.uid, peer.uid, reviewer.uid]).size === 3, 'Expected three independent accounts')
const reports = await list('moderationReports', reviewer)
requireState(reports.status === 200, 'Moderator cannot read the review queue')
const rows = reports.body.documents ?? []

if (process.argv[2] === 'prepare') {
  requireState(!rows.length, 'Expected an empty emulator queue')
  const room = 's3-' + randomBytes(3).toString('hex')
  // The peer uses its own user token and the actual database rules. No admin write or seeded report.
  const joined = await presence(room, peer.uid, peer, 'PUT', true)
  const roster = await presence(room, null, player)
  requireState(joined.status === 200 && roster.status === 200 && roster.body?.[peer.uid] === true &&
    Object.keys(roster.body).length === 1,
    'Could not verify second member in the player roster')
  const card = await read('gamerProfiles/' + peer.uid, player)
  requireState(card.status === 200 && card.body.fields?.handle?.stringValue === 'OrbitLine',
    'The player cannot see the seeded participant handle')
  const scenario = {
    room, peerID: peer.uid, reason: 'Disruptive chat ' + room,
    detail: 'Repeated spam during practice in ' + room,
    note: 'Repeated interruptions in ' + room
  }
  await writeFile('.runtime/evidence.json', JSON.stringify(scenario), { flag: 'wx', mode: 0o600 })
  // This target has a synced Sources phase but no Resources phase. Only the temporary
  // UI-test runner gets the two disposable logins, never the NEXUS application.
  const fixture = { ...scenario, player: accounts.player, moderator: accounts.moderator }
  const encoded = Buffer.from(JSON.stringify(fixture)).toString('base64')
  await writeFile('../NEXUSUITests/Session.swift',
    'enum EvidenceSession { static let encoded = "' + encoded + '" }\n', { flag: 'wx', mode: 0o600 })
  console.log('Authenticated teammate joined. The report must now come from the native UI.')
} else if (process.argv[2] === 'verify') {
  const { room, reason, detail } = JSON.parse(await readFile('.runtime/evidence.json', 'utf8'))
  requireState(rows.length === 1 && !reports.body.nextPageToken, 'Expected exactly one report')
  const report = rows[0]
  const id = report.name.split('/').at(-1)
  requireState(/^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(id), 'Unexpected report ID')
  const expected = { reporterUID: player.uid, reportedUID: peer.uid, subjectID: 'lounge-' + room,
    reason, evidence: detail, status: 'pending' }
  for (const [key, value] of Object.entries(expected)) {
    requireState(report.fields[key]?.stringValue === value, 'Report mismatch in ' + key)
  }
  requireState(!report.fields.reviewedBy && !report.fields.reviewNote && !report.fields.suspensionRequestedAt,
    'The decision must remain a proposal')
  const receipt = await read('moderationReports/' + id, player)
  const forbidden = await read('moderationReports/' + id, peer)
  requireState(receipt.status === 200 && receipt.body.name === report.name &&
    receipt.body.updateTime === report.updateTime && forbidden.status === 403,
    'Receipt privacy or reviewer correlation check failed')
  // An unrestricted player cannot read an empty suspension node. The independent reviewer can.
  const suspension = await loungeSuspension(peer.uid, reviewer)
  requireState(suspension.status === 200 && suspension.body === null, 'Unexpected suspension')
  await writeFile('.runtime/verified.json', JSON.stringify({
    room, reportID: id, status: 'pending', reporterRead: 200, reportedMemberRead: 403,
    moderatorSawSameRecord: true, suspensionApplied: false
  }), { flag: 'wx' })
  console.log('One pending report, same private receipt, reported member denied, no suspension applied.')
} else {
  throw Error('Use ready, prepare or verify')
}
