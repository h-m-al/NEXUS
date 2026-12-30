import {test} from 'node:test'
import assert from 'node:assert/strict'
import {snapshot,plan,commitSnapshot,validateId} from './worker.mjs'
const id='rl-doubles'
const path='projects/demo-nexus/databases/(default)/documents/squadRosters/'+id
const t=Date.parse('2026-12-28T10:20:30.432Z')
const at=ms=>new Date(t+ms).toISOString()
const list=values=>({arrayValue:{values:values.map(stringValue=>({stringValue}))}})
function row(members=['A','B'],waiting=['C']) {
    return {readTime:at(0),found:{name:path,fields:{members:list(members),waiting:list(waiting)}}}
}
const s=snapshot(row(),id,2,t+400)
const live={observedAt:at(-3000),expiresAt:t+12000,members:{A:true,C:true},presence:{A:true,C:true}}
test('only canonical catalog IDs and custom UUIDs are accepted',()=>{
    assert.equal(validateId(id),id)
    assert.equal(validateId('squad-72668ad2-54c1-4820-a9da-88a9cbc55da5').length,42)
    for(const x of ['../secrets','squad-123','voice-rl-doubles','@rooms','',id+'?x','squad-72668ad2-54c1-4820-a9da-88a9cbc55da5/']) assert.throws(()=>validateId(x))
})
test('grant deadline derived only from Firestore read time, waiter not admitted',()=>{
    const grant=plan(s,live,t+800)
    assert.equal(grant.expiresAt,t+15000)
    assert.deepEqual(grant.members,{A:true,B:true})
    assert.deepEqual(grant.presence,{A:true})
})
test('expired sessions cannot regain presence when the worker restarts',()=>{
    assert.deepEqual(plan(s,{...live,expiresAt:t},t).presence,{})
    assert.throws(()=>plan(s,null,t+15001))
    assert.throws(()=>snapshot(row(),id,2,t+20000))
    assert.throws(()=>snapshot(row(),id,2,t-10000))
})
test('fail closed on ambiguous snapshot, capacity, UID, order or overlap',()=>{
    for(const bad of [undefined,{},row(['A','A']),row(['A','B','C'],[]),row(['A']),row(['A','B'],['B']),row(['non/uid'],[]),row(['A'],['B','B']),row(['.'],[]),row(['__proto__'],[]),{...row(),readTime:'yesterday'}]){
        assert.throws(()=>snapshot(bad,id,2,t))
    }
    assert.throws(()=>snapshot(row(),'val-retakes',2,t))
    assert.throws(()=>plan(s,{...live,unknown:true},t))
})
test('empty or missing roster revokes grants, waiting users cannot reappear',()=>{
    for(const r of [row([],[]),{readTime:at(0),missing:path}]){
        const empty=snapshot(r,id,2,t)
        const write=plan(empty,live,t)
        assert.equal(write.expiresAt,t)
        assert.deepEqual(write.members,{})
        assert.deepEqual(write.presence,{})
        assert.equal(plan(empty,null,t),null)
    }
})
test('backwards and identical snapshot events cannot extend access',()=>{
    for (const delta of [0,1,500]) assert.equal(plan(s,{...live,observedAt:at(delta)},t),null)
})
test('stale ETag conflict re-reads presence, without reviving a departure',async()=>{
    const writes=[]
    const wrote=await commitSnapshot(s,async()=>({data:writes.length?{...live,presence:{}}:live,etag:'tag'+writes.length}),
        async(data,tag)=>{writes.push({data,tag});return writes.length===1?412:200},()=>true,()=>t)
    assert.ok(wrote)
    assert.deepEqual(writes.map(w=>w.tag),['tag0','tag1'])
    assert.deepEqual(writes[1].data.presence,{})
})
test('no unconditional writes, retry after network failure or writes from a stopped generation',async()=>{
    let started=true,hits=0
    const put=async()=>{hits++;return 200}
    const active=()=>started
    await assert.rejects(commitSnapshot(s,async()=>{throw Error('offline')},put,active,()=>t))
    await assert.rejects(commitSnapshot(s,async()=>({data:null}),put,active,()=>t))
    assert.equal(await commitSnapshot(s,async()=>{started=false;return {data:live,etag:'tag'}},put,active,()=>t),false)
    assert.equal(hits,0)
})
