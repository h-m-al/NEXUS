import { setTimeout as delay } from 'node:timers/promises'
import { pathToFileURL } from 'node:url'
import { adminRequest, documentsPath, documentsURL } from './local-authority.mjs'

const squads = new Map(Object.entries({
  'rl-rotations': 3, 'val-retakes': 5, 'ow-dive': 5, 'apex-route': 3, 'rl-doubles': 2, 'val-scrim': 5
}))
const leaseMilliseconds = 15000
const renewalWindow = 7000
const roomBase = 'http://127.0.0.1:9000/squadLounges/'
const projectNamespace = '?ns=demo-nexus-default-rtdb'
const fields = ['FIREBASE_AUTH_EMULATOR_HOST', 'FIRESTORE_EMULATOR_HOST', 'FIREBASE_DATABASE_EMULATOR_HOST']
const localPorts = ['127.0.0.1:9099', '127.0.0.1:8080', '127.0.0.1:9000']

function ensureLocal() {
  for (const [index, name] of fields.entries()) {
    if (process.env[name] !== localPorts[index]) throw Error('Set ' + name + ' to ' + localPorts[index] + ' for this local worker.')
  }
}

function snapshotTime(value) {
  const match = /^(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)(?:\.(\d{1,9}))?Z$/.exec(value)
  if (!match || !Number.isFinite(Date.parse(value))) throw Error('Missing Firestore snapshot time.')
  return match[1] + '.' + (match[2] ?? '').padEnd(9, '0') + 'Z'
}

async function syncRoom(id, row) {
  const seen = snapshotTime(row.readTime)
  const expiration = Date.parse(seen) + leaseMilliseconds
  if (expiration <= Date.now()) return
  const members = row.found ? row.found.fields?.members?.arrayValue : { values: [] }
  if (!members || !Array.isArray(members.values ?? [])) throw Error('Malformed roster for ' + id)
  const seated = (members.values ?? []).map(entry => entry.stringValue)
  if (seated.length > squads.get(id) || new Set(seated).size !== seated.length ||
      seated.some(uid => typeof uid !== 'string' || !uid || Buffer.byteLength(uid) > 128 || /[.$#\[\]/\u0000-\u001f\u007f]/.test(uid))) {
    throw Error('Malformed roster members for ' + id)
  }
  const roomURL = roomBase + 'voice-' + id + '.json' + projectNamespace
  const headers = { Authorization: 'Bearer owner', 'X-Firebase-ETag': 'true' }
  const response = await fetch(roomURL, { headers, redirect: 'error', signal: AbortSignal.timeout(4000) })
  if (!response.ok) throw Error('Local lounge read failed with HTTP ' + response.status)
  const current = await response.json() ?? {}
  const etag = response.headers.get('etag')
  if (!etag) throw Error('Missing local lounge revision.')
  if (current.observedAt && current.observedAt >= seen) return
  const sameMembers = Object.keys(current.members ?? {}).length === seated.length &&
    seated.every(uid => Object.hasOwn(current.members ?? {}, uid))
  const presence = Object.entries(current.presence ?? {}).filter(([uid, present]) => present === true && seated.includes(uid))
  if (sameMembers && presence.length === Object.keys(current.presence ?? {}).length &&
      current.expiresAt > Date.now() + renewalWindow) return
  // The ETag includes live presence changes. Retry on the next poll if a member joined or another worker won.
  const next = { observedAt: seen, expiresAt: expiration, members: Object.fromEntries(seated.map(uid => [uid, true])),
    presence: Object.fromEntries(presence) }
  const write = await fetch(roomURL, { method: 'PUT', redirect: 'error', signal: AbortSignal.timeout(4000),
    headers: { Authorization: 'Bearer owner', 'Content-Type': 'application/json', 'if-match': etag },
    body: JSON.stringify(next) })
  if (!write.ok && write.status !== 412) throw Error('Local lounge sync failed with HTTP ' + write.status)
}

export async function syncSquadLounges() {
  ensureLocal()
  const names = [...squads.keys()].map(id => documentsPath + '/squadRosters/' + id)
  const rows = await adminRequest(documentsURL + ':batchGet', 'POST', { documents: names })
  if (!Array.isArray(rows) || rows.length !== names.length) throw Error('Incomplete local Firestore roster snapshot.')
  const byName = new Map(rows.map(row => [row.found?.name ?? row.missing, row]))
  await Promise.all([...squads.keys()].map((id, index) => {
    const row = byName.get(names[index])
    if (!row) throw Error('Missing roster result for ' + id)
    return syncRoom(id, row)
  }))
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  ensureLocal()
  let running = true
  for (const signal of ['SIGINT', 'SIGTERM']) process.once(signal, () => { running = false })
  let lastError
  while (running) {
    try {
      await syncSquadLounges()
      lastError = undefined
    } catch (error) {
      if (lastError !== error.message) console.error('Squad lounge sync:', error.message)
      lastError = error.message
    }
    if (running) await delay(500)
  }
}
