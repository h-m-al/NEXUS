import {test} from 'node:test'
import assert from 'node:assert/strict'
import {createHash} from 'node:crypto'
import {createServer,request} from 'node:http'
import {once} from 'node:events'
import {reference,destination,processor,actionEndpoint,userRead} from './actions.mjs'
import {dispatch,lifetime,rotating,serve,gatedWorkers,gateRenewal} from './assessment.mjs'
import {project} from './policy.mjs'
import {attachedGrants} from './HostedSquads/service.mjs'
assert.equal(project,'demo-nexus')
const host='assess.fixture.test', id='aBCDef01-0000-4000-8000-123456789012'
const reviewer=createHash('sha256').update('staff').digest('hex')
const auth='Bearer one.two.three', version='2026-12-30T12:01:03.001Z'
const raw=(event='booking')=>JSON.stringify({event,reference:id})
const base='projects/demo-nexus/databases/(default)/documents/'
function doc(path,fields,updateTime=version){
  return {name:base+path+'/'+id,updateTime,fields:Object.fromEntries(Object.entries(fields).map(([k,stringValue])=>[k,{stringValue}]))}
}
const booking=doc('bookings',{status:'completed',playerUID:'player',coachUID:'coach'})
const coach=doc('coachApplications',{status:'approved',applicantUID:id,reviewedBy:'staff'})
const report=status=>doc('moderationReports',{status,reportedUID:'target',reviewedBy:'staff'})
function setup(extra={}){
  return processor({reviewer,verify:async()=>({uid:'player'}),read:async()=>booking,
    requestFor:async()=>async()=>{},...extra})
}
const call=(f,event='booking')=>f(auth,raw(event),new AbortController().signal)
test('keyless source tree refuses any production listener or attached credential',async()=>{
  await assert.rejects(serve())
  assert.throws(()=>attachedGrants({host}))
})
test('expiry, overlapping refresh and expired issuer fail closed',async()=>{
  let time=1700000000000,calls=0
  const end=time+7200000
  lifetime(time,end,time)
  for(const x of [0,3200000000,-1,5000])assert.throws(()=>lifetime(time,time+x,time))
  assert.throws(()=>lifetime(time+1,end,time))
  const renew=rotating({authorize:async()=>({access_token:'ya29.'+'f'.repeat(30)+ ++calls,expiry_date:time+3600000})},end,()=>time)
  await Promise.all([renew(),renew(),renew()])
  assert.equal(calls,1)
  time+=3560000;await renew();assert.equal(calls,2)
  time=end-30000;await assert.rejects(renew())
})
test('rejects arbitrary operations, injected targets, traversal and duplicate JSON keys',()=>{
  assert.deepEqual(reference(raw()),{event:'booking',id})
  for(const input of ['{}',raw('delete'),raw().replace(id,'room'),raw('coach').replace(id,'../admin'),
    raw().replace('}',',"target":"other"}'),raw().replace('}',',"event":"coach"}'),raw()+'\n'])assert.throws(()=>reference(input))
})
test('only a participant in a completed booking may request a summary',()=>{
  assert.deepEqual(destination('player','booking',id,booking),{target:'coach',scope:'progress'})
  assert.throws(()=>destination('other','booking',id,booking))
  assert.throws(()=>destination('coach','booking',id,doc('bookings',{status:'confirmed',playerUID:'p',coachUID:'coach'})))
})
test('only the pinned independent reviewer can reconcile the saved decision',()=>{
  assert.throws(()=>destination('other','coach',id,coach,reviewer))
  assert.throws(()=>destination('staff','report',id,report('dismissed'),reviewer))
  assert.throws(()=>destination('staff','report',id,coach,reviewer))
  assert.throws(()=>destination('staff','coach',id,doc('coachApplications',{applicantUID:id,status:'approved',reviewedBy:'other'}),reviewer))
  assert.equal(destination('staff','report',id,report('banRequested'),reviewer).mode,'--apply-ban')
})
test('Firestore read carries only user authorization and minimum projected fields',async()=>{
  const result=await userRead('user','booking',id,new AbortController().signal,async(url,r)=>{
    assert.equal(new URL(url).host,'firestore.googleapis.com')
    assert.deepEqual(new URL(url).searchParams.getAll('mask.fieldPaths'),['playerUID','coachUID','status'])
    assert.equal(r.headers.Authorization,'Bearer user')
    assert.equal(r.redirect,'error')
    return {url,status:200,redirected:false,json:async()=>booking}
  })
  assert.deepEqual(result,booking)
})
test('ordinary or missing authorization never opens a privileged session',async()=>{
  let calls=0
  const f=setup({requestFor:async()=>calls++})
  assert.equal(await call(f,'report'),403)
  assert.equal(await f('',raw(),new AbortController().signal),401)
  assert.equal(calls,0)
})
test('coaching and progress verify downstream records before success',async()=>{
  let count=0
  const f=setup({progress:async(target,apply)=>{assert.equal(target,'coach');count++
    return {state:apply?'UPDATED':'CURRENT',completed:1}}})
  assert.equal(await call(f),200);assert.equal(count,2)
  const approved=setup({verify:async()=>({uid:'staff'}),read:async()=>coach,coach:async(_,apply)=>apply?'GRANTED':'COMPLETE'})
  assert.equal(await call(approved,'coach'),200)
  assert.equal(await call(setup({progress:async()=>({state:'PENDING'})})),503)
})
test('stale source and unresolved enforcement cannot produce a successful receipt',async()=>{
  const f=setup({verify:async()=>({uid:'staff'}),read:async()=>coach,
    requestFor:async()=>async()=>[{found:{...coach,updateTime:'new'}}],
    coach:async(_,apply,db)=>{await db('batchGet',{documents:[coach.name]});return apply?'GRANTED':'COMPLETE'}})
  assert.equal(await call(f,'coach'),409)
  const pending=setup({verify:async()=>({uid:'staff'}),read:async()=>report('accountSuspensionRequested'),moderate:async()=> 'DECISION_APPLIED'})
  assert.equal(await call(pending,'report'),503)
})
test('repeated moderation has no second application and no client-specified penalty',async()=>{
  let applied=0
  const f=setup({verify:async()=>({uid:'staff'}),read:async()=>report(applied?'accountSuspended':'accountSuspensionRequested'),
    moderate:async(mode,key,target)=>{assert.equal(mode,'--apply-suspension');assert.equal(key,id);assert.equal(target,'target');applied++;return 'DECISION_APPLIED'}})
  assert.equal(await call(f,'report'),200);assert.equal(await call(f,'report'),200);assert.equal(applied,1)
})
test('same account overlapping requests do not overlap mutations',{timeout:4500},async()=>{
  let release,entered
  const start=new Promise(ok=>{entered=ok})
  const gate=new Promise(ok=>{release=ok})
  const f=setup({progress:async()=>{entered();await gate;return {state:'CURRENT',completed:1}}})
  const a=call(f);await start
  assert.equal(await call(f),409);release();assert.equal(await a,200)
})
test('one HTTPS origin separates media, private access and follow-up routes',async t=>{
  const f=setup({progress:async()=>({state:'CURRENT',completed:1})})
  const s=createServer(dispatch(host,(_,res)=>res.writeHead(204).end(),(_,res)=>res.end('grant'),actionEndpoint(f)))
  s.listen(0,'127.0.0.1');await once(s,'listening')
  t.after(()=>{s.closeAllConnections();s.close()})
  function probe(path,body='',headers={}){
    return new Promise((ok,fail)=>{
      const r=request({host:'127.0.0.1',port:s.address().port,method:body?'POST':'GET',path,agent:false,
        headers:{host,'x-forwarded-proto':'https',...(body?{'content-length':Buffer.byteLength(body),'content-type':'application/json'}:{}),...headers}},async res=>{
        let result='';for await(const b of res)result+=b
        ok([res.statusCode,result])
      });r.on('error',fail);r.end(body)
    })
  }
  assert.deepEqual(await probe('/healthz'),[200,'nexus-media-ready-v1'])
  assert.deepEqual(await probe('/v1/resolve'),[200,'nexus-actions-v1'])
  assert.deepEqual(await probe('/v1/resolve','',{'content-length':'0'}),[200,'nexus-actions-v1'])
  assert.equal((await probe('/v1/resolve','',{authorization:auth}))[0],405)
  assert.deepEqual(await probe('/v1/squad-grants'),[200,'grant'])
  assert.equal((await probe('/'+id.toLowerCase()))[0],401)
  assert.equal((await probe('/v1/resolve',raw()))[0],401)
  assert.equal((await probe('/v1/resolve','{}',{authorization:auth}))[0],400)
  for(const h of [{host:'bad.test'},{'x-forwarded-proto':'http'},{cookie:'x=y'},{origin:'https://other.test'}]){
    assert.equal((await probe('/v1/resolve',raw(),{authorization:auth,...h}))[0],403)
  }
  assert.deepEqual(await probe('/v1/resolve',raw(),{authorization:auth}),[200,'nexus-confirmed-v1'])
})

test('grant and action paths recover independently of media access and never serve on failed credentials',async t=>{
 let now=0, offline=true, opened=0,checks=0,invocations=0
 const workers=gatedWorkers(()=>{
    opened++
    if(opened===1)throw Error('no identity')
    const finish=(req,res)=>{invocations++;res.end('control')}
    return {ready:async()=>{checks++;if(offline)throw Error('expired')},grants:finish,actions:finish}
 },()=>now)
 const host='reserved-fixture.onrender.com'
 const server=createServer(dispatch(host,()=>{throw Error('unexpected media call')},workers.grants,workers.actions))
 server.listen(0,'127.0.0.1')
 await once(server,'listening')
 t.after(()=>{server.closeAllConnections();server.close()})
 const probe=(path,method='GET',override={})=>new Promise((ok,fail)=>{
   const r=request({host:'127.0.0.1',port:server.address().port,path,method,agent:false,
    headers:{host,'x-forwarded-proto':'https',...override}},async res=>{
      let value='';for await(const part of res)value+=part
      ok([res.statusCode,value])
   });r.on('error',fail);r.end()
 })
 const a='/v1/resolve',b='/v1/squad-grants'
 assert.equal((await probe(a,'POST'))[0],401)
 assert.equal((await probe(b,'GET',{'x-forwarded-proto':'http'}))[0],403)
 assert.equal(opened,0)
 assert.deepEqual(await probe(a),[503,''])
 assert.deepEqual(await probe(b),[503,''])
 assert.equal(opened,1)
 assert.deepEqual(await probe('/healthz'),[200,'nexus-media-ready-v1'])
 assert.deepEqual(await probe('/00000000-0000-0000-0000-000000000000'),[401,''])
 now+=30001
 assert.deepEqual(await probe(a),[503,''])
 assert.equal(checks,1)
 assert.equal(invocations,0)
 offline=false
 now+=30001
 assert.deepEqual(await probe(b),[200,'control'])
 offline=true
 assert.deepEqual(await probe(a),[503,''])
 assert.deepEqual(await probe('/healthz'),[200,'nexus-media-ready-v1'])
 assert.equal(invocations,1)
})
test('a rejected identity cannot be cached, rotated material is rechecked and cannot authorize a previous lease',async()=>{
 let checked=0, value={},allowed=false
 const renew=gateRenewal(async()=>value,async()=>{checked++;if(!allowed)throw Error()})
 await assert.rejects(renew())
 allowed=true
 assert.equal(await renew(),value)
 assert.equal(await renew(),value)
 assert.equal(checked,2)
 value={};allowed=false
 await assert.rejects(renew())
 assert.equal(checked,3)
})
test('concurrent starts use a single verification and cache failures briefly',async()=>{
 let starts=0,verify=0,used=0
 const api=gatedWorkers(()=>{starts++;return {ready:async()=>{verify++;await new Promise(ok=>setTimeout(ok,20))},grants:()=>{used++},actions:()=>{used++}}})
 const req={method:'GET',headers:{}}
 await Promise.all([api.grants(req,{}),api.actions(req,{}),api.actions({...req,aborted:true},{})])
 assert.deepEqual([starts,verify,used],[1,1,2])
})
