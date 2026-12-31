import test from 'node:test'
import assert from 'node:assert/strict'
import {project, reviewerHash, applicantHash, coachIdentities, requireOperatorTarget} from './policy.mjs'
import {hostedAccess, scopedStorage, httpsGateway} from './Gateway.mjs'
import {run as squad} from './HostedSquads/worker.mjs'
import {operator} from './HostedCoach/worker.mjs'
import {readApprovedPolicy} from './policy.mjs'
import {fileURLToPath} from 'node:url'
import {createHash} from 'node:crypto'
import {processDecision,retireRoster,restrictedRealtime,execute} from './moderation.mjs'

test('public source cannot open hosted connections or create an operator', async () => {
  assert.equal(project, 'demo-nexus')
  assert.equal(Boolean(reviewerHash || applicantHash || coachIdentities.length), false)
  const blocked = /OPERATOR_CONFIGURATION_REQUIRED/
  assert.throws(requireOperatorTarget, blocked)
  assert.throws(() => hostedAccess(''), blocked)
  assert.throws(() => scopedStorage({}), blocked)
  assert.throws(() => httpsGateway({}, '', undefined), blocked)
  await assert.rejects(squad('rl-doubles', 1), blocked)
  await assert.rejects(operator(), blocked)
  assert.throws(()=>readApprovedPolicy(fileURLToPath(new URL('./policy.mjs',import.meta.url))),blocked)
  assert.throws(()=>restrictedRealtime('fixture'),blocked)
  await assert.rejects(execute('--check',report,subject),blocked)
})

const report='67702ead-fdf1-4215-b252-3d870662c2e2',subject='a'.repeat(28)
const admin='b'.repeat(28),other='c'.repeat(28),digest=createHash('sha256').update(admin).digest('hex')
const reviewed='2026-01-01T01:01:00Z'
const str=stringValue=>({stringValue})
const ts=timestampValue=>({timestampValue})
const docs='projects/demo-nexus/databases/(default)/documents/'
function fixture({ban=false,disabled=false,stale=false,privileged=false,prior=null,expired=false,commit=reviewed,staff=null,drop=false}={}) {
  let value=prior, writes=[],cleared=false,rolledBack=false,marker
  const fields={status:str(ban?'banRequested':'accountSuspensionRequested'),reviewedAt:ts(reviewed),
    reviewedBy:str(admin),reporterUID:str(other),reportedUID:str(subject),reviewNote:str('Automated test only'),
    createdAt:ts('2026-01-01T01:00:00Z')}
  if(!ban)fields.playerReason=str('Harassment')
  async function request(op,b) {
    if(op==='batchGet'){
      assert.ok(!b.mask.fieldPaths.some(k=>['context','evidence','body'].includes(k)))
      return b.documents.map(name=>{
        const readTime=expired?'2026-01-10T01:00:00Z':'2026-01-01T02:00:00Z'
        if(name===docs+'moderationReports/'+report)return {readTime,found:{name,fields:structuredClone(fields),updateTime:b.transaction&&stale?'changed':commit}}
        if(marker && name===marker.name)return {readTime,found:structuredClone(marker)}
        if(staff && name===docs+'moderationReports/'+report+'/reviewContext/staff' && !(b.transaction&&drop)){
          return {readTime,found:{name,updateTime:commit,createTime:commit,
            fields:{author:str(admin),createdAt:ts(reviewed)},...staff}}
        }
        return {readTime,missing:name}
      })
    }
    if(op==='lookup')return {users:b.localId.map(localId=>({localId,
      customAttributes:JSON.stringify({moderator:localId===admin||privileged}),disabled:localId===subject&&disabled}))}
    if(op==='beginTransaction')return {transaction:'local-test'}
    if(op==='rollback'){rolledBack=true;return {}}
    if(op==='update'){assert.deepEqual(b,{localId:subject,disableUser:true});disabled=true;return {}}
    if(op==='runQuery')return [{readTime:reviewed}]
    if(op==='commit'){
      for(const {update} of b.writes) {
        if(update.name===docs+'accountBans/'+subject)marker={...structuredClone(update),updateTime:reviewed}
        if(update.name===docs+'moderationReports/'+report)Object.assign(fields,structuredClone(update.fields))
      }
      writes.push(...b.writes)
      return {writeResults:b.writes.map(()=>({})),commitTime:reviewed}
    }
    throw Error('Unexpected request')
  }
  request.realtime={
    async read(uid){assert.equal(uid,subject);return {value,etag:'first'}},
    async set(uid,v,e){assert.equal(uid,subject);assert.equal(e,'first');value=v},
    async clear(uid){assert.equal(uid,subject);cleared=true}
  }
  return {request,state:()=>({writes,disabled,value,cleared,rolledBack})}
}
const run=(f,m='--check')=>processDecision(m,report,subject,f.request,digest)
test('check-only performs no writes and an explicit action must match the independent decision',async()=>{
  const f=fixture()
  assert.equal(await run(f),'SUSPENSION_PENDING')
  await assert.rejects(run(f,'--apply-ban'),/MISMATCHED_DECISION/)
  await assert.rejects(processDecision('--check',report,other,f.request,digest),/INDEPENDENT/)
  await assert.rejects(processDecision('--check',report,subject,f.request,'d'.repeat(64)),/INDEPENDENT/)
  assert.deepEqual(f.state(),{writes:[],disabled:false,value:null,cleared:false,rolledBack:false})
})
test('stale, protected, expired or permanently restricted subjects cannot be suspended',async()=>{
  for(const opts of [{stale:true},{privileged:true},{expired:true},{prior:true},{prior:Date.parse('2027-01-01')}]) {
    const f=fixture(opts)
    await assert.rejects(run(f,'--apply-suspension'))
    assert.equal(f.state().writes.length,0)
    assert.equal(f.state().rolledBack,!!opts.stale)
  }
})
test('server time drives matching markers, bounded presence cleanup and private receipt',async()=>{
  const f=fixture()
  assert.equal(await run(f,'--apply-suspension'),'DECISION_APPLIED')
  const {value,disabled,writes,cleared}=f.state()
  assert.equal(value,Date.parse('2026-01-08T01:01:00Z'))
  assert.ok(cleared&&!disabled)
  assert.deepEqual(writes[0].update.fields,{playerReason:str('Harassment'),suspendedUntil:ts(new Date(value).toISOString())})
  assert.deepEqual(writes[1].currentDocument,{updateTime:reviewed})
  assert.equal(writes[1].update.fields.status.stringValue,'accountSuspended')
})
test('ban verifies disabled account, user isolation and versioned seat promotion',async()=>{
  const f=fixture({ban:true})
  await run(f,'--apply-ban')
  const {value,disabled,cleared,writes}=f.state()
  assert.ok(disabled&&cleared&&value===true)
  assert.equal(writes[1].update.fields.status.stringValue,'banned')
  const array=(...uids)=>({arrayValue:{values:uids.map(str)}})
  const changed=retireRoster({name:docs+'squadRosters/sample',updateTime:reviewed,
    fields:{members:array(admin,subject),waiting:array(other)}},subject)
  assert.deepEqual(changed.currentDocument,{updateTime:reviewed})
  assert.deepEqual(changed.update.fields,{members:array(admin,other),waiting:array()})
})
test('RTDB endpoint is fixed, conditionally written and refuses failed ETags or invalid IDs',async()=>{
  let calls=0
  const rt=restrictedRealtime('fixture',async(url,opts)=>{
    calls++
    assert.equal(url,'https://demo-nexus-default-rtdb.europe-west1.firebasedatabase.app/accountBans/'+subject+'.json')
    assert.equal(opts.redirect,'error')
    if(opts.method==='PUT'){assert.equal(opts.headers['if-match'],'first');return new Response(null,{status:412})}
    return Response.json(null,{headers:{etag:'first'}})
  })
  await assert.rejects(rt.read('../invalid'))
  assert.equal((await rt.read(subject)).etag,'first')
  await assert.rejects(rt.set(subject,true,'first'))
  assert.equal(calls,2)
})

test('matching review times and paired immutable revisions permit later commit without extending suspension',async()=>{
  const commit='2026-01-01T01:01:00.242Z'
  for(const ban of [false,true]){
    const f=fixture({commit,staff:{},ban})
    assert.equal(await run(f),ban?'BAN_PENDING':'SUSPENSION_PENDING')
    assert.equal(await run(f,ban?'--apply-ban':'--apply-suspension'),'DECISION_APPLIED')
    const {writes,value}=f.state()
    assert.equal(value,ban?true:Date.parse(reviewed)+7*86400000)
    assert.equal(writes.at(-1).currentDocument.updateTime,commit)
  }
})
test('missing, replaced, mismatched or changed staff context cannot authorize a delayed revision',async()=>{
  const commit='2026-01-01T01:01:00.242Z'
  for(const diff of [{staff:null},{staff:{createTime:reviewed}},{staff:{updateTime:reviewed}},
    {staff:{fields:{createdAt:ts(commit),author:str(admin)}}},{staff:{},drop:true},
    {staff:{},commit:'2026-01-01T01:00:59Z'},{staff:{},commit:'2026-01-01T03:00:00Z'}]){
    const f=fixture({commit,...diff})
    await assert.rejects(run(f,'--apply-suspension'))
    assert.equal(f.state().writes.length,0)
    assert.equal(f.state().value,null)
    assert.equal(f.state().cleared,false)
  }
})

test('temporary account suspension removes only the queued request, with an exact roster revision',async()=>{
  const f=fixture(), base=f.request
  const name=docs+'squadRosters/rl-doubles'
  const array=(...uids)=>({arrayValue:{values:uids.map(str)}})
  let queries=0
  f.request=Object.assign(async (op,input)=>{
    if(op==='commit' && input.writes.some(w=>w.update?.name===name)) {
      assert.equal(input.transaction,'local-test')
      assert.equal(input.writes.length,2)
      assert.equal(input.writes[0].update.name,docs+'accountBans/'+subject)
    }
    if(op!=='runQuery')return base(op,input)
    assert.equal(input.transaction,'local-test')
    queries++
    const filter=input.structuredQuery.where.fieldFilter
    assert.equal(filter.field.fieldPath,'waiting')
    assert.equal(filter.value.stringValue,subject)
    return [{document:{name,updateTime:reviewed,
      fields:{members:array(admin),waiting:array(subject,other)}}}]
  },{realtime:base.realtime})
  assert.equal(await run(f,'--apply-suspension'),'DECISION_APPLIED')
  const {writes,disabled}=f.state()
  assert.equal(queries,1)
  assert.equal(disabled,false)
  assert.equal(writes.length,3)
  assert.equal(writes[1].update.name,name)
  assert.deepEqual(writes[1].update.fields,{members:array(admin),waiting:array(other)})
  assert.deepEqual(writes[1].currentDocument,{updateTime:reviewed})
})

test('a concurrent promotion cancels the restriction before any cross-service write',async()=>{
  const f=fixture(), base=f.request
  const array=(...uids)=>({arrayValue:{values:uids.map(str)}})
  f.request=Object.assign(async (op,b)=>{
    if(op==='runQuery')return [{document:{name:docs+'squadRosters/rl-doubles',updateTime:reviewed,
      fields:{members:array(other),waiting:array(subject)}}}]
    if(op==='commit' && b.writes.length===2)throw Error('roster changed')
    return base(op,b)
  },{realtime:base.realtime})
  await assert.rejects(run(f,'--apply-suspension'),/roster changed/)
  assert.deepEqual(f.state(),{writes:[],disabled:false,value:null,cleared:false,rolledBack:true})
})

function intercept(f,handler) {
  const base=f.request
  f.request=Object.assign((op,b)=>handler(op,b,base),{realtime:base.realtime})
}
test('safe Auth UIDs supported, malformed and reserved IDs rejected before transport',async()=>{
  let hits=0
  const rt=restrictedRealtime('fixture',async()=>{
    hits++
    return Response.json(null,{headers:{etag:'ok'}})
  })
  for(const uid of ['Ab-12_test','a'.repeat(128)])await rt.read(uid)
  for(const uid of ['',null,'bad/key','bad.key','__reserved__','a'.repeat(129),'a#b','a%2Fb']){
    await assert.rejects(rt.read(uid))
    await assert.rejects(processDecision('--check',report,uid,()=>{hits++},digest))
  }
  await assert.rejects(rt.set(subject,true,'*'))
  assert.equal(hits,2)
})

test('malformed or privileged claims, changed eligibility and independent disablements fail closed',async()=>{
  for(const flag of ['bad','admin','operator','moderator','reviewer','tenant','disabled','duplicate']){
    const f=fixture({ban:true})
    let lookups=0
    intercept(f,async(op,b,base)=>{
      const reply=await base(op,b)
      if(op==='lookup' && ++lookups===2){
        const [owner,user]=reply.users
        if(flag==='bad')user.customAttributes='[]'
        else if(flag==='reviewer')owner.customAttributes='{}'
        else if(flag==='tenant')user.tenantId='unexpected'
        else if(flag==='disabled')user.disabled=true
        else if(flag==='duplicate')reply.users.push(user)
        else user.customAttributes=JSON.stringify({[flag]:true})
      }
      return reply
    })
    await assert.rejects(run(f,'--apply-ban'),/PROTECTED_ACCOUNT/)
    assert.deepEqual(f.state(),{writes:[],disabled:false,value:null,cleared:false,rolledBack:true})
  }
})

test('a privileged target discovered immediately before disablement is never disabled or finalized',async()=>{
  const f=fixture({ban:true})
  intercept(f,async(op,b,base)=>{
    const response=await base(op,b)
    if(op==='lookup'&&f.state().value===true)response.users[1].customAttributes='{"moderator":true}'
    return response
  })
  await assert.rejects(run(f,'--apply-ban'),/PROTECTED_ACCOUNT/)
  assert.equal(f.state().writes.length,1)
  assert.equal(f.state().disabled,false)
  assert.equal(f.state().cleared,false)
})

test('partial RTDB failure preserves the original suspension clock, then rejects replay',async()=>{
  const f=fixture()
  const rt=f.request.realtime, set=rt.set
  rt.set=async()=>{ throw Error('interrupted') }
  await assert.rejects(run(f,'--apply-suspension'),/interrupted/)
  assert.equal(f.state().writes.length,1)
  assert.equal(f.state().value,null)
  rt.set=set
  assert.equal(await run(f),'SUSPENSION_PENDING')
  assert.equal(await run(f,'--apply-suspension'),'DECISION_APPLIED')
  const {writes}=f.state()
  assert.deepEqual(writes[0].update.fields,writes[1].update.fields)
  assert.equal(writes.length,3)
  await assert.rejects(run(f,'--apply-suspension'))
  assert.equal(f.state().writes.length,3)
})

test('changed report or restriction during cleanup cannot produce an inaccurate receipt',async()=>{
  for(const change of ['revision','missing','until','report','realtime']){
    const f=fixture()
    const rt=f.request.realtime, read=rt.read
    rt.read=async uid=>change==='realtime'&&f.state().cleared ? {value:true,etag:'next'} : read(uid)
    intercept(f,async(op,b,base)=>{
      const result=await base(op,b)
      if(op==='batchGet'&&b.transaction&&f.state().cleared){
        const row=result.find(x=>x.found?.name===docs+'accountBans/'+subject)
        if(change==='missing'){row.missing=row.found.name;delete row.found}
        if(change==='revision')row.found.updateTime='2026-01-01T01:59:00Z'
        if(change==='until')row.found.fields.suspendedUntil=ts(reviewed)
        if(change==='report')result[0].found.fields.status=str('dismissed')
      }
      return result
    })
    await assert.rejects(run(f,'--apply-suspension'))
    assert.equal(f.state().rolledBack,true)
    assert.equal(f.state().writes.length,1)
  }
})

test('only the original pending ban may resume after an interruption and disablement happens once',async()=>{
  for(const lostAck of [true,false]){
    const f=fixture({ban:true})
    let fail=true,disables=0,changed=false
    intercept(f,async(op,b,base)=>{
      if(op==='update')disables++
      if(op==='commit' && fail && b.writes[0].update.name===docs+'moderationReports/'+report){
        fail=false
        if(lostAck)await base(op,b)
        throw Error('interrupted')
      }
      const result=await base(op,b)
      if(op==='batchGet'&&changed){
        const marker=result.find(x=>x.found?.name===docs+'accountBans/'+subject)
        if(marker)marker.found.fields.decisionDigest=str('unrelated')
      }
      return result
    })
    await assert.rejects(run(f,'--apply-ban'),/interrupted/)
    assert.equal(disables,1)
    if(!lostAck){
      changed=true
      await assert.rejects(run(f,'--apply-ban'))
      changed=false
      assert.equal(await run(f),'BAN_PENDING')
      assert.equal(await run(f,'--apply-ban'),'DECISION_APPLIED')
    }
    await assert.rejects(run(f,'--apply-ban'))
    assert.equal(disables,1)
    assert.equal(f.state().writes.filter(w=>w.update.name===docs+'moderationReports/'+report).length,1)
  }
})
