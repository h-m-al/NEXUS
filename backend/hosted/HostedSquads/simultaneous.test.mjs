import {test} from 'node:test'
import assert from 'node:assert/strict'
import {setTimeout as wait} from 'node:timers/promises'
import {makeBroker} from './broker.mjs'

const id='squad-00000000-0000-4000-8000-000000000007'
const base='projects/demo-nexus/databases/(default)/documents/'
function fixture(delay){
 const members=['First','Second']
 const published=[]
 let concurrent=0,peak=0,current=null
 const attempts=[]
 const broker=makeBroker({
  verifyIdToken:async key=>{
   const uid=key.split('.')[1]
   return {uid,sub:uid,iss:'https://securetoken.google.com/demo-nexus',aud:'demo-nexus',exp:Math.floor(Date.now()/1000)+90,auth_time:Math.floor(Date.now()/1000)-10}
  },
  transport:async(url,opts)=>{
   assert.ok(url.startsWith('https://firestore.googleapis.com/'))
   attempts.push(opts.headers.Authorization.split('.')[1])
   peak=Math.max(peak,++concurrent)
   try{
    await wait(delay)
    const readTime=new Date().toISOString()
    return Response.json([{readTime,found:{name:base+'squadRosters/'+id,fields:{members:{arrayValue:{values:members.map(stringValue=>({stringValue}))}}}}},
     {readTime,found:{name:base+'squadListings/'+id,fields:{capacity:{integerValue:'2'}}}}])
   }finally{concurrent--}
  },
  writer:{
   read:async()=>({data:current,etag:'"one"'}),
   put:async(room,data,tag)=>{assert.equal(tag,'"one"');published.push(data);current=data;return {status:200,data}}
  }
 })
 const request=(actor,signal)=>broker({authorization:'Bearer fixture.'+actor+'.test',squad:id},signal)
 const enter=async actor=>{
  let outcome=await request(actor)
  if(!outcome.ok&&['BUSY','RECHECK'].includes(outcome.code)){await wait(450);outcome=await request(actor)}
  return outcome.ok?'GRANTED':outcome.code
 }
 return {enter,attempts,published,members,request,peak:()=>peak}
}
test('two eligible clients with a slow initial Firestore read each get their own checked grant',async()=>{
 const f=fixture(800)
 const outcomes=await Promise.all(['First','Second'].map(f.enter))
 console.log('OUTCOMES',outcomes.join(' '),'checked reads',f.attempts.length)
 assert.deepEqual(outcomes,['GRANTED','GRANTED'])
 assert.equal(f.peak(),1)
 assert.deepEqual(f.attempts.sort(),['First','Second'])
 assert.equal(f.published.length,2)
 for(const p of f.published)assert.equal(p.expiresAt-Date.parse(p.observedAt),15000)
})
test('a waiting caller must prove its own seat after a competing write',async()=>{
 const f=fixture(100)
 const first=f.request('First')
 const other=f.request('Spectator')
 assert.ok((await first).ok)
 assert.equal((await other).code,'DENIED')
 assert.deepEqual(f.attempts,['First','Spectator'])
 assert.equal(f.published.length,1)
 assert.equal(f.peak(),1)
})
test('losing a seat during another request denies the queued member',async()=>{
 const f=fixture(100)
 const first=f.request('First')
 const second=f.request('Second')
 await wait(20)
 f.members.pop()
 assert.ok((await first).ok)
 assert.equal((await second).code,'DENIED')
 assert.equal(f.published.length,1)
 assert.equal(f.peak(),1)
})
test('an interrupted waiter cannot remove the active lock or publish',async()=>{
 const f=fixture(110)
 const controller=new AbortController()
 const first=f.request('First')
 const other=f.request('Second',controller.signal)
 await wait(25)
 controller.abort()
 assert.equal((await other).code,'STOPPED')
 assert.ok((await first).ok)
 assert.deepEqual(f.attempts,['First'])
 assert.equal(f.published.length,1)
 assert.equal(f.peak(),1)
})
