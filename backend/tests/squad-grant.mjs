// Test-only adapters for the Firebase emulator suite. No host overrides or live destinations.
import assert from 'node:assert/strict'
import {randomUUID} from 'node:crypto'
import {setTimeout as sleep} from 'node:timers/promises'
import {makeBroker} from '../hosted/HostedSquads/broker.mjs'
import {checkEnvironment,squadPresence,write,user} from './client.mjs'

async function run(){
 checkEnvironment()
 const id='rl-doubles', room='voice-'+id, path='squadRosters/'+id
 const target='http://127.0.0.1:9000/squadLounges/'+room+'.json?ns=demo-nexus-default-rtdb'
 const ok=async p=>{assert.equal((await p).status,200)}
 const denied=async p=>{assert.ok([401,403].includes((await p).status))}
 const [a,b,c,d]=await Promise.all([user(),user(),user(),user()])
 // Auth emulator issues unsigned credentials. Map random, process-private transport handles
 // to actual emulator tokens. Never change the production verifier to accept unsigned JWTs.
 const handles=new Map([a,b,c,d].map(actor=>[actor,randomUUID()+'.'+randomUUID()+'.'+randomUUID()]))
 const real=t=>{for(const [actor,handle]of handles)if(handle===t)return actor.token;throw Error()}
 const verifyIdToken=async(handle,revoked,signal)=>{
  assert.equal(revoked,true)
  const token=real(handle)
  const r=await fetch('http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1/accounts:lookup?key=demo-local',{method:'POST',redirect:'error',signal,headers:{'Content-Type':'application/json'},body:JSON.stringify({idToken:token})})
  assert.equal(r.status,200)
  const {users}=await r.json()
  const body=JSON.parse(Buffer.from(token.split('.')[1],'base64url'))
  assert.equal(users.length,1)
  assert.ok(!users[0].disabled && users[0].localId===body.sub)
  return {...body,uid:users[0].localId}
 }
 const transport=(url,opts)=>{
  assert.equal(url,'https://firestore.googleapis.com/v1/projects/demo-nexus/databases/(default)/documents:batchGet')
  const token=real(opts.headers.Authorization.slice(7))
  return fetch('http://127.0.0.1:8080/v1/projects/demo-nexus/databases/(default)/documents:batchGet',
   {...opts,headers:{...opts.headers,Authorization:'Bearer '+token}})
 }
 // Only the emulator writer uses the emulator-only owner credential. All app reads and
 // roster writes go through the same end-user rules as the rest of the test suite.
 let writes=0
 const writer={
  async read(name,signal){
   assert.equal(name,room)
   const r=await fetch(target,{signal,redirect:'error',headers:{Authorization:'Bearer owner','X-Firebase-ETag':'true'}})
   assert.equal(r.status,200)
   return {data:await r.json(),etag:r.headers.get('etag')}
  },
  async put(name,data,etag,signal){
   assert.equal(name,room);assert.ok(etag)
   const r=await fetch(target,{method:'PUT',redirect:'error',signal,
    headers:{Authorization:'Bearer owner','if-match':etag,'Content-Type':'application/json'},body:JSON.stringify(data)})
   writes++
   return {status:r.status,data:await r.json()}
  }
 }
 let broker=makeBroker({writer,transport,verifyIdToken})
 const grant=actor=>broker({authorization:'Bearer '+handles.get(actor),squad:id})
 const presence=actor=>squadPresence(room,actor.uid,actor,'PUT',true)
 await ok(write(path,a,{members:[a.uid]}))
 await ok(write(path,b,{members:[a.uid,b.uid]}))
 await ok(write(path,c,{members:[a.uid,b.uid],waiting:[c.uid]}))
 console.log('PASS emulator roster and waitlist')
 await denied(presence(c));await denied(presence(a))
 assert.equal((await grant(c)).ok,false);assert.equal((await grant(d)).ok,false);assert.equal(writes,0)
 const result=await grant(a);assert.ok(result.ok)
 await ok(presence(a));await ok(presence(b));await denied(presence(c))
 console.log('PASS members admitted, unrelated player and waiter denied')
 await ok(write(path,a,{members:[b.uid,c.uid],waiting:[]}))
 assert.equal((await grant(a)).ok,false)
 assert.equal((await grant(c)).ok,true)
 await denied(presence(a));await ok(presence(c))
 console.log('PASS promotion and access removal after fresh roster read')
 if(process.argv.includes('--duration')){
  const start=performance.now()
  let passed20=false,round=0
  while(performance.now()-start<1861000){
   await sleep(8000)
   const remaining=(await writer.read(room)).data.expiresAt-Date.now()
   assert.ok(remaining>0,'continuous membership expired')
   await ok(presence(c))
   const renewed=await grant(c)
   assert.equal(renewed.ok,true,'renewal denied')
   await denied(presence(a))
   if(!passed20 && performance.now()-start>=20000){
    passed20=true
    console.log('PASS beyond twenty real seconds')
   }
   if(++round%15===0)console.log('accepted rounds',round)
  }
  assert.ok(passed20 && performance.now()-start>1860000)
  console.log('PASS grant after 31 minutes, elapsed seconds',Math.floor((performance.now()-start)/1000))
 }
 const row=await writer.read(room)
 await sleep(Math.max(0,row.data.expiresAt-Date.now())+800)
 await denied(presence(c))
 broker=makeBroker({writer,transport,verifyIdToken})
 assert.ok((await grant(c)).ok)
 await ok(presence(c));await denied(presence(a))
 console.log('PASS actual 15-second grant expiry and restart recovery')
}
run().catch(e=>{console.error('FAIL emulator grant integration',e.code==='ERR_ASSERTION'?'assertion':'adapter',e.stack?.split('\n').find(x=>x.includes('squad-grant.mjs:'))?.match(/mjs:(\d+)/)?.[1]??'unknown');process.exitCode=1})
