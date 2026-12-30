import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'

// Private to the test process. All destinations are literal loopback addresses; redirects are rejected.
const project = 'demo-nexus'
const auth = 'http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1/'
const database = 'projects/' + project + '/databases/(default)'
const firestore = 'http://127.0.0.1:8080/v1/' + database + '/documents'
const realtime = 'http://127.0.0.1:9000/'

export function checkEnvironment() {
  assert.equal(process.env.FIREBASE_AUTH_EMULATOR_HOST, '127.0.0.1:9099')
  assert.equal(process.env.FIRESTORE_EMULATOR_HOST, '127.0.0.1:8080')
  assert.equal(process.env.FIREBASE_DATABASE_EMULATOR_HOST, '127.0.0.1:9000')
}

async function http(url, method, token, data) {
  const headers = { 'Content-Type': 'application/json' }
  if (token) headers.Authorization = 'Bearer ' + token
  const response = await fetch(url, {
    method, headers, redirect: 'error', signal: AbortSignal.timeout(12000),
    body: data === undefined ? undefined : JSON.stringify(data)
  })
  return { status: response.status, body: await response.json() }
}

export function signIn(email, password) {
  return http(auth + 'accounts:signInWithPassword?key=demo-local', 'POST', null,
    { email, password, returnSecureToken: true })
}
export async function user({ reviewer = false } = {}) {
  const email = randomUUID() + '@example.test'
  const password = randomUUID()
  const signup = await http(auth + 'accounts:signUp?key=demo-local', 'POST', null,
    { email, password, returnSecureToken: true })
  assert.equal(signup.status, 200, 'Local Auth registration failed')
  const uid = signup.body.localId
  if (reviewer) {
    // Fixture setup uses the emulator's reserved owner identity. The client never receives this authority.
    const setup = await http(auth + 'projects/' + project + '/accounts:update', 'POST', 'owner',
      { localId: uid, customAttributes: JSON.stringify({ moderator: true }) })
    assert.equal(setup.status, 200, 'Local trusted fixture provisioning failed')
  }
  const signin = await signIn(email, password)
  assert.equal(signin.status, 200, 'Local Auth sign-in failed')
  assert.equal(signin.body.localId, uid)
  return { email, password, uid, token: signin.body.idToken }
}

function firestoreValue(value) {
  if (Array.isArray(value)) return { arrayValue: { values: value.map(firestoreValue) } }
  if (typeof value === 'boolean') return { booleanValue: value }
  if (typeof value === 'number') return { integerValue: String(value) }
  return { stringValue: value }
}
export function write(path, actor, fields, { timestamp, exists, version, mask } = {}) {
  const update = { name: database + '/documents/' + path,
    fields: Object.fromEntries(Object.entries(fields).map(([key, value]) => [key, firestoreValue(value)])) }
  const operation = { update }
  if (mask) operation.updateMask = { fieldPaths: mask }
  if (exists !== undefined) operation.currentDocument = { exists }
  if (version) operation.currentDocument = { updateTime: version }
  if (timestamp) operation.updateTransforms = [{ fieldPath: timestamp, setToServerValue: 'REQUEST_TIME' }]
  return http(firestore + ':commit', 'POST', actor?.token, { writes: [operation] })
}
export function commentRemoval(actor, { clip, id, reportID, markerID = reportID, includeMarker = true }) {
  checkEnvironment()
  const root = database + '/documents/'
  const prefix = root + 'highlightDiscussions/' + clip + '/'
  const at = fieldPath => [{ fieldPath, setToServerValue: 'REQUEST_TIME' }]
  const fields = {
    status: { stringValue: 'removed' }, reviewedBy: { stringValue: actor.uid },
    reviewNote: { stringValue: 'Removed after checking the original comment.' }
  }
  const writes = [
    { update: { name: root + 'moderationReports/' + reportID, fields },
      updateMask: { fieldPaths: Object.keys(fields) }, updateTransforms: at('reviewedAt') },
    { delete: prefix + 'comments/' + id }
  ]
  if (includeMarker) writes.push({
    update: { name: prefix + 'removals/' + id, fields: { reportID: { stringValue: markerID } } },
    currentDocument: { exists: false }, updateTransforms: at('removedAt')
  })
  return http(firestore + ':commit', 'POST', actor.token, { writes })
}

export const read = (path, actor) => http(firestore + '/' + path, 'GET', actor?.token)
export const list = (collection, actor) => http(firestore + '/' + collection + '?pageSize=5', 'GET', actor?.token)
export const erase = (path, actor) => http(firestore + '/' + path, 'DELETE', actor?.token)
export const report = (uid) => ({ reporterUID: uid, subjectID: 'clip-42', reason: 'Spam', evidence: 'A repeated commercial message.', status: 'pending' })
export const application = (uid) => ({ applicantUID: uid, displayName: 'Demo coach', game: 'Chess', statement: 'I teach endgames.', status: 'pending' })
export const submit = (path, actor, fields) => write(path, actor, fields, { timestamp: 'createdAt', exists: false })
export const decision = (path, actor, status, extras = {}, version) => {
  const fields = { status, reviewedBy: actor.uid, reviewNote: 'Reviewed the submitted evidence.', ...extras }
  return write(path, actor, fields, { timestamp: 'reviewedAt', version, mask: Object.keys(fields) })
}
export function presence(room, uid, actor, method = 'GET', value) {
  return realtimeRequest(['loungePresence', room, uid].filter(Boolean), actor, method, value)
}
export function squadPresence(room, uid, actor, method = 'GET', value) {
  return realtimeRequest(['squadLounges', room, 'presence', uid].filter(Boolean), actor, method, value)
}
export function loungeSuspension(uid, actor, method = 'GET', expiresAt) {
  return realtimeRequest(['loungeSuspensions', uid], actor, method, expiresAt)
}
export function voiceSignal(room, sender, peer, actor, packet) {
  return realtimeRequest(['loungeVoice', room, sender.uid, peer.uid], actor,
    packet ? 'PUT' : 'GET', packet ? { ...packet, stamp: { '.sv': 'timestamp' } } : undefined)
}
function realtimeRequest(path, actor, method, value) {
  const url = new URL(realtime + path.map(encodeURIComponent).join('/') + '.json')
  url.searchParams.set('ns', 'demo-nexus-default-rtdb')
  if (actor) url.searchParams.set('auth', actor.token)
  return http(url, method, null, value)
}
