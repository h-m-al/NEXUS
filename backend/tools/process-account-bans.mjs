import { setTimeout as delay } from 'node:timers/promises'
import { pathToFileURL } from 'node:url'

const isolated = process.env.NEXUS_TEST_ISOLATED_MODERATION === '1'
const firestore = 'http://127.0.0.1:' + (isolated ? 8188 : 8080) + '/v1/projects/demo-nexus/databases/(default)/documents'
const auth = 'http://127.0.0.1:' + (isolated ? 9198 : 9099) + '/identitytoolkit.googleapis.com/v1/projects/demo-nexus/accounts:'
const realtime = 'http://127.0.0.1:' + (isolated ? 9190 : 9000)
const namespace = '?ns=demo-nexus-default-rtdb'
const documents = 'projects/demo-nexus/databases/(default)/documents/'
const uuid = /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i
const validUID = uid => typeof uid === 'string' && uid.length > 0 && Buffer.byteLength(uid) <= 128 && !/[\u0000-\u001f\u007f./#$[\]]/.test(uid)
const origins = new Set([firestore, auth, realtime].map(value => new URL(value).origin))

async function admin(url, method = 'GET', body) {
  if (!origins.has(new URL(url).origin)) throw Error('Administrative requests require a local demo emulator.')
  const reply = await fetch(url, { method, redirect: 'error', signal: AbortSignal.timeout(10000),
    headers: { Authorization: 'Bearer owner', 'Content-Type': 'application/json' },
    body: body === undefined ? undefined : JSON.stringify(body) })
  if (!reply.ok) throw Error('Local enforcement returned HTTP ' + reply.status)
  return reply.json()
}

async function lookup(uid) {
  const reply = await admin(auth + 'lookup', 'POST', { localId: [uid] })
  return (reply.users ?? []).find(user => user.localId === uid)
}

async function finish(doc, status) {
  const write = { update: { name: doc.name, fields: { status: { stringValue: status } } },
    updateMask: { fieldPaths: ['status'] }, currentDocument: { updateTime: doc.updateTime } }
  if (status === 'banned') write.updateTransforms = [{ fieldPath: 'banAppliedAt', setToServerValue: 'REQUEST_TIME' }]
  await admin(firestore + ':commit', 'POST', { writes: [write] })
}

async function apply(doc) {
  const id = doc.name.slice((documents + 'moderationReports/').length)
  const fields = doc.fields ?? {}
  const target = fields.reportedUID?.stringValue, reporter = fields.reporterUID?.stringValue
  const reviewer = fields.reviewedBy?.stringValue
  if (doc.name !== documents + 'moderationReports/' + id || !uuid.test(id) || fields.status?.stringValue !== 'banRequested' ||
      ![target, reporter, reviewer].every(validUID) || new Set([target, reporter, reviewer]).size !== 3 ||
      !fields.reviewedAt?.timestampValue || !fields.reviewNote?.stringValue?.trim()) {
    throw Error('Invalid account ban request.')
  }
  const user = await lookup(target)
  if (!user) { await finish(doc, 'banUnavailable'); return }

  // Set both rule markers before disabling Auth. Existing ID tokens are denied even before they expire.
  await admin(firestore + ':commit', 'POST', { writes: [{ update: { name: documents + 'accountBans/' + target,
    fields: { banned: { booleanValue: true } } } }] })
  await admin(realtime + '/accountBans/' + encodeURIComponent(target) + '.json' + namespace, 'PUT', true)
  if (!user.disabled) {
    await admin(auth + 'update', 'POST', { localId: target, disableUser: true, validSince: String(Math.floor(Date.now() / 1000)) })
  }
  if (!(await lookup(target))?.disabled) throw Error('Firebase Auth has not confirmed the account is disabled.')

  // Existing peers receive a roster removal and their voice sessions can disconnect.
  const rooms = await admin(realtime + '/loungePresence.json' + namespace + '&shallow=true')
  const updates = Object.fromEntries(Object.keys(rooms ?? {}).map(room => [room + '/' + target, null]))
  if (Object.keys(updates).length) await admin(realtime + '/loungePresence.json' + namespace, 'PATCH', updates)
  const squads = await admin(realtime + '/squadLounges.json' + namespace + '&shallow=true')
  const squadPresence = Object.fromEntries(Object.keys(squads ?? {}).map(room => [room + '/presence/' + target, null]))
  if (Object.keys(squadPresence).length) await admin(realtime + '/squadLounges.json' + namespace, 'PATCH', squadPresence)
  await finish(doc, 'banned')
}

export async function syncAccountBans() {
  let after
  do {
    const query = { from: [{ collectionId: 'moderationReports' }], orderBy: [{ field: { fieldPath: '__name__' }, direction: 'ASCENDING' }],
      where: { fieldFilter: { field: { fieldPath: 'status' }, op: 'EQUAL', value: { stringValue: 'banRequested' } } }, limit: 20 }
    if (after) query.startAt = { before: false, values: [{ referenceValue: after }] }
    const rows = (await admin(firestore + ':runQuery', 'POST', { structuredQuery: query })).flatMap(row => row.document ? [row.document] : [])
    for (const row of rows) {
      try { await apply(row) } catch (error) { console.error('Account ban pending retry:', error.message) }
    }
    after = rows.length === 20 ? rows.at(-1).name : undefined
  } while (after)
}

if (process.argv[1] && pathToFileURL(process.argv[1]).href === import.meta.url) {
  let running = true
  process.once('SIGINT', () => { running = false })
  process.once('SIGTERM', () => { running = false })
  do {
    try { await syncAccountBans() } catch (error) { console.error('Local account ban worker:', error.message) }
    if (process.argv.includes('--once') || !running) break
    await delay(1500)
  } while (running)
}
