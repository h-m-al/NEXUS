// Private rehearsal only. This module is loaded by the loopback executable, never
// by the hosted media handler. There is no project, host, path or target override.
import { randomUUID } from 'node:crypto'
import { adminRequest, documentsPath, documentsURL } from './local-authority.mjs'
import { retireParticipation, clearPresence } from './process-account-bans.mjs'

const auth = 'http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1/'
const projectAccounts = auth + 'projects/demo-nexus/accounts:'
const root = 'http://127.0.0.1:9000/'
const namespace = '.json?ns=demo-nexus-default-rtdb'
const job = uid => 'localAccountRemoval/' + uid
const name = path => documentsPath + '/' + path
const uidPattern = /^[a-zA-Z0-9_-]{1,128}$/
const fixture = /^remove-[a-z0-9-]{8,60}@example\.test$/
const clip = /^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/
const fail = status => Object.assign(new Error('Local account removal unavailable'), { status })
const string = stringValue => ({ stringValue })
const id = row => row.name.split('/').at(-1)
const current = row => ({ updateTime:row.updateTime })
const drop = row => ({ delete:row.name, currentDocument:current(row) })
const write = (row,fields) => ({ update:{ name:row.name, fields }, currentDocument:current(row) })
const commit = async writes => {
  if (writes.length) await adminRequest(documentsURL+':commit','POST',{writes})
}

function localOnly() {
  if (process.env.FIREBASE_AUTH_EMULATOR_HOST !== '127.0.0.1:9099' ||
      process.env.FIRESTORE_EMULATOR_HOST !== '127.0.0.1:8080' ||
      process.env.FIREBASE_DATABASE_EMULATOR_HOST !== '127.0.0.1:9000' ||
      process.env.NEXUS_TEST_ISOLATED_MODERATION === '1' ||
      [process.env.GCLOUD_PROJECT,process.env.GOOGLE_CLOUD_PROJECT].some(p => p && p !== 'demo-nexus')) throw fail(403)
}

async function get(path) {
  try { return await adminRequest(documentsURL+'/'+path,'GET') }
  catch (e) { if (e.status !== 404) throw e }
}

// Gather pages without mutating a cursor. All transactions below check updateTime.
// Emulator datasets are small, bounded batches keep even a long inbox resumable.
async function list(path, field, uid, group=false) {
  const split = path.split('/'), collectionId = split.pop()
  const url = documentsURL + (split.length ? '/'+split.join('/') : '') + ':runQuery'
  const rows = []
  let cursor
  for (;;) {
    const q = { from:[{collectionId,allDescendants:group}], limit:100,
      orderBy:[{ field:{fieldPath:'__name__'},direction:'ASCENDING' }] }
    if (field) q.where = { fieldFilter:{field:{fieldPath:field},op:'EQUAL',value:string(uid)} }
    if (cursor) q.startAt = {values:[{referenceValue:cursor}], before:false}
    const page = (await adminRequest(url,'POST',{structuredQuery:q})).flatMap(r => r.document ? [r.document] : [])
    rows.push(...page)
    if (page.length < 100) return rows
    if (cursor === page.at(-1).name) throw fail(503)
    cursor = page.at(-1).name
  }
}
async function clear(rows) {
  for (let i = 0; i < rows.length; i += 80) await commit(rows.slice(i,i+80).map(drop))
}
async function realtime(path, method='GET', body, shallow=false) {
  const url = new URL(root+path+namespace+(shallow ? '&shallow=true' : ''))
  if (url.origin !== 'http://127.0.0.1:9000') throw fail(403)
  const result = await fetch(url, {method,redirect:'error',signal:AbortSignal.timeout(8000),
    headers:{Authorization:'Bearer owner','Content-Type':'application/json'},
    body:body === undefined ? undefined : JSON.stringify(body)})
  if (!result.ok) throw fail(503)
  return result.json()
}
const keys = async path => Object.keys(await realtime(path,'GET',undefined,true) ?? {})

async function detach(uid) {
  await realtime('accountBans/'+uid,'PUT',true)
  await retireParticipation(uid)
  await clearPresence(uid)
  // Remove this account's two directed signalling edges. Other peers keep theirs.
  for (const room of await keys('loungeVoice')) {
    const base = 'loungeVoice/'+encodeURIComponent(room)
    const changes = { [uid]:null }
    for (const peer of await keys(base)) if (peer !== uid) changes[peer+'/'+uid] = null
    await realtime(base,'PATCH',changes)
  }
  for (const room of await keys('squadLounges')) {
    const base = 'squadLounges/'+encodeURIComponent(room)
    await realtime(base+'/members/'+uid,'DELETE')
  }
  const rooms = await realtime('loungePresence/@rooms')
  for (const [code, room] of Object.entries(rooms ?? {})) {
    if (room.ownerUID !== uid || !uidPattern.test(code) || !uidPattern.test(room.id)) continue
    // Codes are unique. A closed room cannot grant access, including on retry.
    await realtime('loungePresence/@rooms/'+code,'PATCH',{ title:'Closed room', state:'closed' })
    await realtime('loungePresence/'+room.id,'DELETE')
    await realtime('loungeVoice/'+room.id,'DELETE')
  }
  for (const listing of await list('squadListings','ownerUID',uid)) {
    // Keep other members' seats. Strip the author's title, free text and public identity.
    await commit([write(listing,{...listing.fields,ownerUID:string('retired'),title:string('Community squad'),
      goal:string('Find teammates for this game.')})])
  }
}

async function retireSessions(uid) {
  for (const role of ['playerUID','coachUID']) {
    for (const row of await list('bookings',role,uid)) {
      const f = row.fields, changes = []
      if (f.accountClosed?.booleanValue && f[role]?.stringValue !== uid) continue
      const active = ['requested','confirmed'].includes(f.status.stringValue)
      const coach = f.coachUID.stringValue
      if (!uidPattern.test(coach) || !uidPattern.test(f.playerUID.stringValue) || !uidPattern.test(id(row))) throw fail(503)
      const plan = await get('bookings/'+id(row)+'/practicePlans/assigned')
      if (plan) changes.push(drop(plan))
      const locks = await list('participantLocks','bookingID',id(row))
      for (const lock of locks) {
        const bucket = lock.fields.bucketEpoch.integerValue
        const peer = [coach,f.playerUID.stringValue].find(person => id(lock) === person+'__'+bucket)
        if (!peer || !/^\d{1,12}$/.test(bucket)) throw fail(503)
        const marker = await get('coachDirectory/'+peer+'/occupied/'+bucket)
        changes.push(drop(lock))
        if (marker) changes.push(drop(marker))
      }
      if (active && coach !== uid) {
        for (const value of [f.startEpoch,f.previousStart]) {
          if (!value || Number(value.integerValue)*1000 <= Date.now()) continue
          if (!/^\d{1,12}$/.test(value.integerValue)) throw fail(503)
          const slot = await get('coachDirectory/'+coach+'/openings/'+value.integerValue)
          if (slot && !slot.fields.available.booleanValue && locks.some(lock => lock.fields.bucketEpoch.integerValue === value.integerValue)) {
            changes.push(write(slot,{...slot.fields,available:{booleanValue:true}}))
          }
        }
      }
      // Preserve a minimal participant receipt with no free text, plan or review.
      const keep = ['requestID','coachUID','playerUID','slotID','startEpoch','minutes','hourlyFils','priceFils','status','createdAt','updatedAt']
      const reduced = Object.fromEntries(keep.filter(k => k in f).map(k => [k,f[k]]))
      if (active) reduced.status = string('cancelled')
      reduced[role] = string('closed-'+id(row))
      reduced.focus = string('Account removed')
      reduced.accountClosed = {booleanValue:true}
      await commit([...changes, write(row,reduced)])
    }
  }
}

async function clean(uid,storage,archive) {
  await detach(uid)
  await retireSessions(uid)
  for (const item of await list('communityHighlights','ownerUID',uid)) {
    if (!clip.test(id(item))) throw fail(503)
    // Delete bytes first. A later retry can repeat the unlink while metadata remains.
    await storage.remove(id(item))
    await clear(await list('highlightDiscussions/'+id(item)+'/comments'))
    await commit([drop(item)])
  }
  await clear(await list('comments','authorUID',uid,true))
  for (const field of ['senderUID','recipientUID']) await clear(await list('playerInvites',field,uid))
  await clear(await list('directMessages','senderUID',uid))
  // Use the durable job alias across retries. Splitting the old conversation
  // by message would resurrect already-cleared copies and flood the inbox.
  const destination = 'closed-'+archive
  const checked = new Set()
  for (const message of await list('directMessages','recipientUID',uid)) {
    const sender = message.fields.senderUID?.stringValue
    if (!uidPattern.test(sender ?? '')) throw fail(503)
    const changes = [write(message,{...message.fields,recipientUID:string(destination)})]
    if (!checked.has(sender)) {
      const base = 'mailboxes/'+sender+'/cleared/'
      const cutoff = (await get(base+uid))?.fields?.clearedAt
      if (cutoff?.timestampValue && !(await get(base+destination))) {
        changes.push({update:{name:name(base+destination),fields:{clearedAt:cutoff}},currentDocument:{exists:false}})
      }
      checked.add(sender)
    }
    await commit(changes)
  }
  for (const path of ['mailboxes/'+uid+'/blocked','mailboxes/'+uid+'/cleared','mailboxes/'+uid+'/privacy',
    'accountWarnings/'+uid+'/notices','privateHighlightReactions/'+uid+'/clips','coachDirectory/'+uid+'/openings',
    'coachDirectory/'+uid+'/achievements','coachDirectory/'+uid+'/occupied']) await clear(await list(path))
  for (const key of ['displaySettings','privatePreferences','mailboxes','gamerProfiles','coachApplications','coachDirectory']) {
    const row = await get(key+'/'+uid)
    if (row) await commit([drop(row)])
  }
  // Deliberately retain only restricted safety records (including reports, sanctions
  // and an opaque revocation marker) and the other participants' redacted history.
}

async function authorize(req) {
  localOnly()
  if (req.method !== 'POST' || req.url !== '/account/removal' || req.headers.origin ||
      req.headers['x-nexus-confirm'] !== 'DELETE' || req.headers['transfer-encoding'] ||
      Number(req.headers['content-length'] ?? 0) !== 0) throw fail(400)
  const bearer = req.headers.authorization ?? ''
  if (!/^Bearer \S+$/.test(bearer)) throw fail(401)
  const idToken = bearer.slice(7)
  // Use Auth's lookup result for identity. The caller does not choose a target.
  const response = await fetch(auth+'accounts:lookup?key=demo-local', {method:'POST',redirect:'error',
    signal:AbortSignal.timeout(8000),headers:{'Content-Type':'application/json'},body:JSON.stringify({idToken})})
  if (!response.ok) throw fail(401)
  const {users} = await response.json()
  const actor = users?.[0], uid = actor?.localId
  if (users?.length !== 1 || !uidPattern.test(uid ?? '') || uid !== req.headers['x-nexus-viewer'] ||
      !fixture.test(actor.email ?? '') || actor.disabled) throw fail(403)
  const age = Date.now() - Number(actor.lastLoginAt)
  let payload
  try { payload = JSON.parse(Buffer.from(idToken.split('.')[1],'base64url')) } catch { throw fail(401) }
  if (!Number.isFinite(age) || age < -5000 || age > 90000 || payload.sub !== uid ||
      payload.aud !== 'demo-nexus' || payload.firebase?.sign_in_provider !== 'password' ||
      !Number.isInteger(payload.auth_time) || Math.abs(Date.now()-payload.auth_time*1000)>90000) throw fail(401)
  return uid
}

export function localRemoval(storage) {
  const running = new Map()
  async function processJob(row) {
    localOnly()
    const uid = id(row)
    if (!uidPattern.test(uid) || row.name !== name(job(uid)) || row.fields?.consent?.booleanValue !== true) throw fail(403)
    const query = () => adminRequest(projectAccounts+'lookup','POST',{localId:[uid]})
    const actor = (await query()).users?.[0]
    if (actor && (actor.localId !== uid || !fixture.test(actor.email ?? '') ||
                  String(actor.createdAt) !== row.fields.created.stringValue)) throw fail(403)
    if (actor) {
      const archive = row.fields.archive?.stringValue
      if (!clip.test(archive ?? '')) throw fail(503)
      await clean(uid,storage,archive)
      await adminRequest(projectAccounts+'delete','POST',{localId:uid})
    }
    if ((await query()).users?.length) throw fail(503)
    await commit([drop(row)])
  }
  function run(row) {
    if (!running.has(row.name)) {
      const work = processJob(row).finally(() => running.delete(row.name))
      running.set(row.name,work)
    }
    return running.get(row.name)
  }
  async function resume() {
    localOnly()
    const pending = await list('localAccountRemoval')
    const failed = []
    for (const row of pending) {
      try { await run(row) } catch (error) { failed.push(error) }
    }
    if (failed.length) throw failed[0]
  }
  async function handle(req,res) {
    res.setHeader('Cache-Control','private, no-store')
    try {
      const uid = await authorize(req)
      let row = await get(job(uid))
      if (!row) {
        const actor = (await adminRequest(projectAccounts+'lookup','POST',{localId:[uid]})).users?.[0]
        if (actor?.localId !== uid || !fixture.test(actor.email) || !actor.createdAt) throw fail(403)
        await commit([{update:{name:name(job(uid)),fields:{consent:{booleanValue:true},archive:string(randomUUID()),created:string(String(actor.createdAt))}},
          currentDocument:{exists:false}}, {update:{name:name('accountBans/'+uid),fields:{banned:{booleanValue:true}}}}])
        row = await get(job(uid))
      }
      if (!row) throw fail(503)
      try { await run(row); res.writeHead(204).end() }
      catch { res.writeHead(202).end() } // Never present pending cleanup as completed.
    } catch (e) { res.writeHead([400,401,403].includes(e.status) ? e.status : 503).end() }
  }
  return {handle,resume}
}
