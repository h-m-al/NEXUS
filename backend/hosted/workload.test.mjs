import test from 'node:test'
import assert from 'node:assert/strict'
import {randomUUID} from 'node:crypto'
import {inspectJob,serialize,pinnedRequest,consume} from './workload.mjs'
import {trustedRequest} from './HostedCoach/worker.mjs'
import {project} from './policy.mjs'
assert.equal(project,'demo-nexus')
const now=1800000000000
const revision=new Date(now-1000).toISOString()
const job={project,uid:'fixture',action:'progress',nonce:randomUUID(),revision,
  id:null,accessToken:'ya29.'+'x'.repeat(24),issuedAt:now,expiresAt:now+60000}
test('direct workload imports cannot load an identity or perform a cloud operation',async()=>{
  await assert.rejects(consume('unused'),/OPERATOR_CONFIGURATION_REQUIRED/)
  await assert.rejects(trustedRequest('coach',job.accessToken),/OPERATOR_CONFIGURATION_REQUIRED/)
})
test('only specific, short, complete, project-matched approvals pass the shape check',()=>{
  for(const action of ['coach','progress','ban','suspension']){
    const moderation=['ban','suspension'].includes(action)
    const j={...job,action,id:moderation?randomUUID():null}
    assert.equal(inspectJob(j,now).scope,moderation?'moderation':action)
  }
  for(const changes of [{action:'ban'},{action:'suspension'},{id:randomUUID()},{uid:'../unsafe'},
    {action:'update'},{expiresAt:now+121000},{issuedAt:now+1},{issuedAt:now-100000},
    {revision:'latest'},{project:'wrong'},{expiresAt:now},{extra:true},{accessToken:'owner'}])
    assert.throws(()=>inspectJob({...job,...changes},now))
})
test('the reviewed revision must still match at every transaction boundary',async()=>{
  const {source}=inspectJob(job,now)
  let time=now, rev=revision
  const run=pinnedRequest(async()=>[{found:{name:source,updateTime:rev}}],job,()=>time)
  await run('batchGet',{documents:[source]})
  rev='newer'
  await assert.rejects(run('batchGet',{documents:[source]}))
  time=job.expiresAt
  await assert.rejects(run('commit',{}))
})
test('RTDB moderation helper is restricted to the approved subject and lifetime',()=>{
  const j={...job,id:randomUUID(),action:'suspension'}
  let time=now
  const run=pinnedRequest({realtime:{read:id=>id}},j,()=>time)
  assert.equal(run.realtime.read(j.uid),j.uid)
  assert.throws(()=>run.realtime.read('other'))
  time=j.expiresAt
  assert.throws(()=>run.realtime.read(j.uid))
})
test('per-account exclusion, nonce consumption, restart and ambiguous failure hold',async()=>{
  const records=new Map()
  async function request(op,{writes}) {
    assert.equal(op,'commit')
    if(writes.length===2){
      for(const w of writes){
        assert.equal(w.currentDocument.exists,false)
        assert.equal(records.has(w.update.name),false)
        assert.ok(!w.update.name.includes(job.uid))
      }
      for(const w of writes)records.set(w.update.name,revision)
    }else{
      assert.equal(records.get(writes[0].delete),writes[0].currentDocument.updateTime)
      records.delete(writes[0].delete)
    }
    return {writeResults:writes.map(()=>({updateTime:revision})),commitTime:revision}
  }
  let calls=0
  await serialize(request,job.uid,job.nonce,async()=>{
    calls++
    await assert.rejects(serialize(request,job.uid,randomUUID(),()=>calls++))
  })
  await assert.rejects(serialize(request,job.uid,job.nonce,()=>calls++))
  await assert.rejects(serialize(request,job.uid,randomUUID(),()=>{throw Error('lost reply')}))
  await assert.rejects(serialize(request,job.uid,randomUUID(),()=>calls++))
  assert.equal(calls,1)
})
