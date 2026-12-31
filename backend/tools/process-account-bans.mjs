import { pendingSeatWrites } from '../hosted/moderation.mjs'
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

async function finish(doc, status, endsAt) {
  const fields = { status: { stringValue: status } }
  if (endsAt !== undefined) fields.accountSuspensionEndsAt = { timestampValue: new Date(endsAt).toISOString() }
  const write = { update: { name: doc.name, fields }, updateMask: { fieldPaths: Object.keys(fields) },
    currentDocument: { updateTime: doc.updateTime } }
  if (status === 'banned') write.updateTransforms = [{ fieldPath: 'banAppliedAt', setToServerValue: 'REQUEST_TIME' }]
  await admin(firestore + ':commit', 'POST', { writes: [write] })
}

const playerReasons = new Set(['Harassment','Disruptive conduct','Hate speech','Spam or scams','Sharing private information','Inappropriate content'])

async function extendFirestore(uid, until, category) {
  const name = documents + 'accountBans/' + uid
  const [row] = await admin(firestore + ':batchGet', 'POST', { documents: [name] })
  const current = row.found
  if (current?.fields.banned?.booleanValue === true) return null
  const previous = Date.parse(current?.fields.suspendedUntil?.timestampValue)
  if (previous >= until) return previous
  // Never copy a report, free-text note or account identifier into this notice.
  const fields = { suspendedUntil: { timestampValue: new Date(until).toISOString() } }
  if (playerReasons.has(category)) fields.playerReason = {stringValue:category}
  // Replay only from a fresh read. A queue change invalidates both writes.
  const {transaction}=await admin(firestore+':beginTransaction','POST',{options:{readWrite:{}}})
  try {
    const query=(op,body)=>{
      if(op!=='runQuery')throw Error('Unexpected queue operation')
      return admin(firestore+':runQuery','POST',body)
    }
    const queue=until>Date.now() ? await pendingSeatWrites(query,uid,transaction) : []
    await admin(firestore + ':commit', 'POST', { transaction,writes: [{ update: { name, fields },
      currentDocument: current ? { updateTime: current.updateTime } : { exists: false } },...queue] })
  } catch(error) {
    await admin(firestore+':rollback','POST',{transaction}).catch(()=>{})
    throw error
  }
  return until
}

async function extendRealtime(uid, until) {
  const url = realtime + '/accountBans/' + encodeURIComponent(uid) + '.json' + namespace
  const reply = await fetch(url, { redirect: 'error', signal: AbortSignal.timeout(10000),
    headers: { Authorization: 'Bearer owner', 'X-Firebase-ETag': 'true' } })
  if (!reply.ok || !reply.headers.get('etag')) throw Error('Unable to read the local account restriction version.')
  const previous = await reply.json()
  if (previous === true) return null
  if (typeof previous === 'number' && previous >= until) return previous
  const update = await fetch(url, { method: 'PUT', redirect: 'error', signal: AbortSignal.timeout(10000),
    headers: { Authorization: 'Bearer owner', 'Content-Type': 'application/json', 'if-match': reply.headers.get('etag') },
    body: String(until) })
  if (!update.ok) throw Error('Concurrent local account restriction change; retrying.')
  return until
}

export async function retireParticipation(uid) {
  // Ban markers already block the owner. Release occupied seats with compare-and-swap
  // so a concurrent join or promotion cannot be overwritten.
  for (const field of ['members','waiting']) {
    const query = { from:[{ collectionId:'squadRosters' }], where:{ fieldFilter:{
      field:{ fieldPath:field }, op:'ARRAY_CONTAINS', value:{ stringValue:uid } } }, limit:50 }
    for (;;) {
      const rows = await admin(firestore + ':runQuery', 'POST', { structuredQuery:query })
      const rosters = rows.flatMap(row => row.document ? [row.document] : [])
      if (!rosters.length) break
      const writes = rosters.map(row => {
        const before = row.fields.members.arrayValue.values ?? []
        const members = before.filter(member => member.stringValue !== uid)
        const waiting = (row.fields.waiting?.arrayValue?.values ?? []).filter(member => member.stringValue !== uid)
        if (members.length < before.length && waiting.length) members.push(waiting.shift())
        return { update:{ name:row.name, fields:{ members:{ arrayValue:{ values:members } },
          waiting:{ arrayValue:{ values:waiting } } } }, updateMask:{ fieldPaths:['members','waiting'] },
          currentDocument:{ updateTime:row.updateTime } }
      })
      await admin(firestore + ':commit', 'POST', { writes })
    }
  }
  const name = documents + 'coachDirectory/' + uid
  const rows = await admin(firestore + ':batchGet', 'POST', { documents:[name] })
  const listing = rows[0]?.found
  if (listing?.fields.published?.booleanValue === true) {
    await admin(firestore + ':commit', 'POST', { writes:[{ update:{ name, fields:{ published:{ booleanValue:false } } },
      updateMask:{ fieldPaths:['published'] }, currentDocument:{ updateTime:listing.updateTime } }] })
  }
}

export async function clearPresence(target) {
  const rooms = await admin(realtime + '/loungePresence.json' + namespace + '&shallow=true')
  const updates = Object.fromEntries(Object.keys(rooms ?? {}).filter(room => room !== '@rooms').map(room => [room + '/' + target, null]))
  if (Object.keys(updates).length) await admin(realtime + '/loungePresence.json' + namespace, 'PATCH', updates)
  const squads = await admin(realtime + '/squadLounges.json' + namespace + '&shallow=true')
  const squadPresence = Object.fromEntries(Object.keys(squads ?? {}).map(room => [room + '/presence/' + target, null]))
  if (Object.keys(squadPresence).length) await admin(realtime + '/squadLounges.json' + namespace, 'PATCH', squadPresence)
}

async function apply(doc) {
  const id = doc.name.slice((documents + 'moderationReports/').length)
  const fields = doc.fields ?? {}
  const target = fields.reportedUID?.stringValue, reporter = fields.reporterUID?.stringValue
  const reviewer = fields.reviewedBy?.stringValue
  const status = fields.status?.stringValue
  if (doc.name !== documents + 'moderationReports/' + id || !uuid.test(id) || !['banRequested', 'accountSuspensionRequested'].includes(status) ||
      ![target, reporter, reviewer].every(validUID) || new Set([target, reporter, reviewer]).size !== 3 ||
      !fields.reviewedAt?.timestampValue || !fields.reviewNote?.stringValue?.trim()) {
    throw Error('Invalid account ban request.')
  }
  const user = await lookup(target)
  if (status === 'accountSuspensionRequested') {
    if (!user || user.disabled) { await finish(doc, 'accountSuspensionUnavailable'); return }
    const until = Date.parse(fields.reviewedAt.timestampValue) + 7 * 24 * 60 * 60 * 1000
    if (!Number.isFinite(until)) throw Error('Invalid server decision time.')
    const firestoreEnd = await extendFirestore(target, until, fields.playerReason?.stringValue)
    const realtimeEnd = firestoreEnd === null ? null : await extendRealtime(target, firestoreEnd)
    if (realtimeEnd === null) { await finish(doc, 'accountSuspensionUnavailable'); return }
    if (realtimeEnd > firestoreEnd && await extendFirestore(target, realtimeEnd) === null) {
      await finish(doc, 'accountSuspensionUnavailable')
      return
    }
    // A delayed worker must not evict a player after an already elapsed restriction.
    if (realtimeEnd > Date.now()) await clearPresence(target)
    await finish(doc, 'accountSuspended', realtimeEnd)
    return
  }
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
  await retireParticipation(target)
  await clearPresence(target)
  await finish(doc, 'banned')
}

export async function syncAccountBans() {
  let after
  do {
    const query = { from: [{ collectionId: 'moderationReports' }], orderBy: [{ field: { fieldPath: '__name__' }, direction: 'ASCENDING' }],
      where: { fieldFilter: { field: { fieldPath: 'status' }, op: 'IN', value: { arrayValue: { values: [
        { stringValue: 'banRequested' }, { stringValue: 'accountSuspensionRequested' }] } } } }, limit: 20 }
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
