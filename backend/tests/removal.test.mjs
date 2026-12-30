import assert from 'node:assert/strict'
import { test } from 'node:test'
import { randomUUID } from 'node:crypto'
import { createServer } from 'node:http'
import { mkdtemp, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { once } from 'node:events'
import { checkEnvironment, read, write, signIn, user, presence } from './client.mjs'
import { localRemoval } from '../tools/remove-local-account.mjs'
import { localMedia, createGateway } from '../media/highlight-gateway.mjs'

checkEnvironment()
const trusted = {token:'owner'}
const post = (url,actor,viewer=actor.uid,confirmation='DELETE') => fetch(url,{
  method:'POST',redirect:'error',signal:AbortSignal.timeout(20000),
  headers:{Authorization:'Bearer '+actor.token,'X-Nexus-Viewer':viewer,'X-Nexus-Confirm':confirmation}
})
async function disposable() {
  const email = 'remove-'+randomUUID()+'@example.test', password = randomUUID()
  const signed = await fetch('http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1/accounts:signUp?key=demo-local',{
    method:'POST',redirect:'error',signal:AbortSignal.timeout(8000),
    headers:{'Content-Type':'application/json'},body:JSON.stringify({email,password,returnSecureToken:true})})
  assert.equal(signed.status,200)
  const {body,status} = await signIn(email,password)
  assert.equal(status,200)
  return {uid:body.localId,token:body.idToken,email,password}
}
async function startListener(context) {
  const directory = await mkdtemp(join(tmpdir(),'nexus-disposable-'))
  const storage = localMedia(directory)
  const controller = localRemoval(storage)
  const server = createServer(controller.handle)
  server.listen(0,'127.0.0.1')
  await once(server,'listening')
  context.after(async () => {
    server.closeAllConnections()
    await new Promise(resolve=>server.close(resolve))
    await rm(directory,{recursive:true})
  })
  return {storage,url:'http://127.0.0.1:'+server.address().port+'/account/removal'}
}
const put = async (path,fields,options) => assert.equal((await write(path,trusted,fields,options)).status,200)
const status = async path => (await read(path,trusted)).status

test('removal requires the correct fresh identity, express consent, disposable fixture and exact emulator hosts',async context=>{
  const {url} = await startListener(context)
  const [a,b] = await Promise.all([disposable(),user()])
  assert.equal((await post(url,b)).status,403)
  assert.equal((await post(url,a,b.uid)).status,403)
  assert.equal((await post(url,a,a.uid,'Cancel')).status,400)
  assert.equal((await post(url,{...a,token:'invalid'})).status,401)
  assert.equal((await post(url+'?target='+b.uid,a)).status,400)
  const host = process.env.FIRESTORE_EMULATOR_HOST
  try {
    process.env.FIRESTORE_EMULATOR_HOST = '127.0.0.1:8089'
    assert.equal((await post(url,a)).status,403)
  } finally { process.env.FIRESTORE_EMULATOR_HOST = host }
  assert.equal((await write('localAccountRemoval/'+b.uid,a,{consent:true})).status,403)
  assert.equal((await signIn(a.email,a.password)).status,200)
  assert.equal((await signIn(b.email,b.password)).status,200)
})

test('interrupted emulator account cleanup resumes from a durable, private job without deleting a peer',async context=>{
  const {url,storage} = await startListener(context)
  const [a,b] = await Promise.all([disposable(),user()])
  const own = randomUUID(), peer = randomUUID(), notice = randomUUID()
  const sent = randomUUID(), received = randomUUID(), comment = randomUUID()
  const profiles = ['gamerProfiles/','mailboxes/','displaySettings/','privatePreferences/']
  for (const person of [a,b]) {
    for (const key of profiles) await put(key+person.uid,{handle:'Synthetic'})
    await put('privateHighlightReactions/'+person.uid+'/clips/'+peer,{saved:true})
  }
  await put('mailboxes/'+a.uid+'/blocked/'+b.uid,{blocked:true})
  await put('mailboxes/'+b.uid+'/cleared/'+a.uid,{}, {timestamp:'clearedAt'})
  await put('moderationReports/'+notice,{reporterUID:b.uid,reportedUID:a.uid,status:'warned'})
  await put('communityHighlights/'+own,{ownerUID:a.uid,status:'approved'})
  await put('communityHighlights/'+peer,{ownerUID:b.uid,status:'approved'})
  await put('highlightDiscussions/'+peer+'/comments/'+comment,{authorUID:a.uid,body:'Test'})
  await put('directMessages/'+sent,{senderUID:a.uid,recipientUID:b.uid,body:'Sender copy'})
  await put('directMessages/'+received,{senderUID:b.uid,recipientUID:a.uid,body:'Keep peer copy'})
  const nextReceived = randomUUID()
  await put('directMessages/'+nextReceived,{senderUID:b.uid,recipientUID:a.uid,body:'Same conversation'})
  const room = 'squad-'+randomUUID()
  await put('squadListings/'+room,{ownerUID:a.uid,title:'Original name',goal:'Original goal',capacity:2})
  await put('squadRosters/'+room,{members:[a.uid,b.uid],waiting:[]})
  const session=randomUUID(), start=Math.ceil(Date.now()/900000)*900+3600
  await put('bookings/'+session,{requestID:session,playerUID:a.uid,coachUID:b.uid,slotID:String(start),
    startEpoch:start,minutes:30,focus:'Private notes',status:'confirmed'},{timestamp:'createdAt'})
  await put('bookings/'+session+'/practicePlans/assigned',{title:'Private plan'})
  await put('coachDirectory/'+b.uid+'/openings/'+start,{available:false,startEpoch:start,minutes:30})
  for(const actor of [a,b]) {
    await put('participantLocks/'+actor.uid+'__'+start,{bookingID:session,bucketEpoch:start})
    await put('coachDirectory/'+actor.uid+'/occupied/'+start,{busy:true})
  }
  assert.equal((await presence('commons',a.uid,a,'PUT',true)).status,200)
  await storage.put(own,Buffer.from('unrelated disposable data'))
  await storage.put(peer,Buffer.from('peer copy'))
  const remove=storage.remove.bind(storage)
  let interrupted = false
  storage.remove = async key => {
    await remove(key)
    interrupted = true
    throw Error('Lost disk acknowledgement')
  }
  const response = await post(url,a)
  assert.equal(response.status,202)
  assert.equal(interrupted,true,'Storage interruption must have happened after earlier cleanup')
  assert.equal(await status('localAccountRemoval/'+a.uid),200)
  assert.equal((await read('localAccountRemoval/'+a.uid,b)).status,403)
  assert.equal((await read('gamerProfiles/'+a.uid,a)).status,403)
  assert.equal((await presence('commons',a.uid,a,'PUT',true)).status,401)
  storage.remove=remove
  const restarted = localRemoval(storage)
  await restarted.resume()
  await restarted.resume()
  assert.equal(await status('localAccountRemoval/'+a.uid),404)
  assert.notEqual((await signIn(a.email,a.password)).status,200)
  assert.equal((await signIn(b.email,b.password)).status,200)
  assert.equal((await read('gamerProfiles/'+a.uid,a)).status,403)
  for (const key of profiles) {
    assert.equal(await status(key+a.uid),404)
    assert.equal(await status(key+b.uid),200)
  }
  assert.equal(await status('mailboxes/'+a.uid+'/blocked/'+b.uid),404)
  assert.equal(await status('mailboxes/'+b.uid+'/cleared/'+a.uid),200)
  assert.equal(await status('communityHighlights/'+own),404)
  assert.equal(await status('communityHighlights/'+peer),200)
  await assert.rejects(storage.get(own),e=>e.status===404)
  assert.equal((await storage.get(peer)).toString(),'peer copy')
  assert.equal(await status('highlightDiscussions/'+peer+'/comments/'+comment),404)
  assert.equal(await status('directMessages/'+sent),404)
  const otherCopy=(await read('directMessages/'+received,b)).body.fields
  assert.equal(otherCopy.body.stringValue,'Keep peer copy')
  assert.notEqual(otherCopy.recipientUID.stringValue,a.uid)
  const alias = otherCopy.recipientUID.stringValue
  assert.match(alias,/^closed-[a-f0-9-]{36}$/)
  assert.equal((await read('directMessages/'+nextReceived,b)).body.fields.recipientUID.stringValue,alias)
  const previous = (await read('mailboxes/'+b.uid+'/cleared/'+a.uid,b)).body.fields.clearedAt
  assert.ok(previous.timestampValue)
  assert.deepEqual((await read('mailboxes/'+b.uid+'/cleared/'+alias,b)).body.fields.clearedAt,previous)
  assert.equal(await status('privateHighlightReactions/'+a.uid+'/clips/'+peer),404)
  assert.equal(await status('privateHighlightReactions/'+b.uid+'/clips/'+peer),200)
  assert.equal(await status('moderationReports/'+notice),200)
  assert.equal((await read('moderationReports/'+notice,b)).status,200)
  assert.deepEqual((await read('squadRosters/'+room,trusted)).body.fields.members.arrayValue.values.map(x=>x.stringValue),[b.uid])
  const reduced=(await read('bookings/'+session,b)).body.fields
  assert.equal(reduced.status.stringValue,'cancelled')
  assert.equal(reduced.focus.stringValue,'Account removed')
  assert.equal(await status('bookings/'+session+'/practicePlans/assigned'),404)
  assert.equal((await read('coachDirectory/'+b.uid+'/openings/'+start,trusted)).body.fields.available.booleanValue,true)
  for(const actor of [a,b]) {
    assert.equal(await status('participantLocks/'+actor.uid+'__'+start),404)
    assert.equal(await status('coachDirectory/'+actor.uid+'/occupied/'+start),404)
  }
})

test('a delayed upload cannot recreate media after the local deletion receipt',async context=>{
  const {url,storage}=await startListener(context)
  const actor=await disposable(), id=randomUUID()
  await put('communityHighlights/'+id,{ownerUID:actor.uid,status:'draft'})
  const started=Promise.withResolvers(), resume=Promise.withResolvers()
  const gateway=createGateway({
    documents:'http://127.0.0.1:8080/v1/projects/demo-nexus/databases/(default)/documents',
    lookup:'http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1/accounts:lookup?key=demo-key',
    storage
  })
  const original=storage.put.bind(storage)
  storage.put=async (...args)=>{ started.resolve(); await resume.promise; return original(...args) }
  const server=createServer(gateway)
  server.listen(0,'127.0.0.1')
  await once(server,'listening')
  context.after(async()=>{
    resume.resolve()
    server.closeAllConnections()
    await new Promise(resolve=>server.close(resolve))
  })
  const upload=fetch('http://127.0.0.1:'+server.address().port+'/'+id,{
    method:'PUT',redirect:'error',signal:AbortSignal.timeout(30000),
    headers:{Authorization:'Bearer '+actor.token,'Content-Type':'video/mp4'},
    body:Buffer.from('0000ftypisom0000')
  })
  await Promise.race([started.promise,upload.then(result=>assert.fail('Interrupted too early: '+result.status))])
  try { assert.equal((await post(url,actor)).status,204) }
  finally { resume.resolve() }
  assert.ok([401,403,404,409].includes((await upload).status))
  await assert.rejects(storage.get(id),e=>e.status===404)
  assert.equal(await status('communityHighlights/'+id),404)
})
