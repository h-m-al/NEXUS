import test from 'node:test'
import assert from 'node:assert/strict'
import {run, verifyApprovalTimes, decision, eligible, checkListing, withCoach, bounded, Stop} from './worker.mjs'

test('an unrelated identity cannot even start the billing check',async()=>{
    let calls=0
    await assert.rejects(run('0'.repeat(28),true,()=>calls++),/OUT_OF_SCOPE/)
    assert.equal(calls,0)
})
test('pending, rejected, self-reviewed or untrusted approvals never qualify',()=>{
    const uid='abc'
    for(const [status,reviewer] of [['pending','xyz'],['rejected','xyz'],['approved',uid],['approved','xyz']]) {
        assert.throws(()=>decision({status:{stringValue:status},applicantUID:{stringValue:uid},
            reviewedBy:{stringValue:reviewer}},uid),/INDEPENDENT_APPROVAL_REQUIRED/)
    }
})
test('restriction decisions use server time, including malformed records',()=>{
    const readTime='2026-12-27T08:00:00Z'
    const row=(banned,until)=>({found:{fields:{banned:{booleanValue:banned},suspendedUntil:{timestampValue:until}}},readTime})
    assert.throws(()=>eligible(row(true,readTime)),/RESTRICTED/)
    assert.throws(()=>eligible(row(false,'2026-12-27T08:00:01Z')),/RESTRICTED/)
    assert.throws(()=>eligible(row(false,'bad')),/INVALID_TIME/)
    assert.throws(()=>eligible({found:{fields:{}},readTime}))
    eligible(row(false,readTime))
    eligible({missing:'accountBans/example',readTime})
})
test('claim merge retains unrelated values and is idempotent',()=>{
    const initial={group:'example',preferences:{flags:[1,2]},pilot:false}
    const merged=withCoach(initial)
    assert.deepEqual(merged,{...initial,coach:true})
    assert.deepEqual(withCoach(merged),merged)
    assert.equal(initial.coach,undefined)
    assert.throws(()=>withCoach({text:'a'.repeat(1001)}),/CLAIMS_TOO_LARGE/)
})
test('no overwrite or recreation of an unrecognized or withdrawn listing',()=>{
    const marker={timestampValue:'2026-12-27T08:00:00Z'}
    const profile={published:{booleanValue:true}}
    checkListing(undefined,profile,undefined)
    checkListing({fields:{...profile,hourlyFils:{integerValue:'2500'},headline:{stringValue:'example'}}},profile,marker)
    assert.throws(()=>checkListing({fields:profile},profile,undefined),/EXISTING_LISTING/)
    assert.throws(()=>checkListing(undefined,profile,marker),/LISTING_DRIFT/)
    assert.throws(()=>checkListing({fields:{...profile,statement:{stringValue:'private'}}},profile,marker),/LISTING_DRIFT/)
    assert.throws(()=>checkListing({fields:{published:{booleanValue:false}}},profile,marker),/LISTING_DRIFT/)
})
test('only transient failures are retried with a fixed ceiling',async()=>{
    let attempts=0
    const failed=async()=>{attempts++; throw new Stop('NETWORK',true)}
    await assert.rejects(bounded(failed),/NETWORK/)
    assert.equal(attempts,3)
    attempts=0
    assert.equal(await bounded(async()=>attempts===0?failed():'recovered'),'recovered')
    assert.equal(attempts,1)
    attempts=0
    await assert.rejects(bounded(async()=>{attempts++; throw new Stop('DENIED')}),/DENIED/)
    assert.equal(attempts,1)
})

test('paired coach review can precede commit, never a different note, edited review or premature grant',()=>{
    const reviewed='2026-01-15T12:00:00.000Z', commit='2026-01-15T12:00:00.167Z'
    const readTime='2026-01-15T12:00:05.000Z'
    function pair({edit=commit,revision=commit,grant,created=reviewed,read=readTime}={}) {
        const fields={reviewedAt:{timestampValue:reviewed}}
        if(grant) fields.coachGrantedAt={timestampValue:grant}
        return verifyApprovalTimes({readTime:read,found:{fields,updateTime:revision}},
            {readTime:read,found:{fields:{createdAt:{timestampValue:created}},createTime:commit,updateTime:edit}})
    }
    pair()
    pair({grant:'2026-01-15T12:00:01.000Z',revision:readTime})
    for(const bad of [{edit:readTime},{revision:readTime},{grant:reviewed},{read:reviewed},
                      {grant:readTime},{created:commit},{revision:'bad'}])
        assert.throws(()=>pair(bad),/DECISION_TIMELINE/)
})

// Isolated fake policy imports for this test process. The production policy,
// launcher and module cache entries remain untouched. No CLI or network calls.
import { registerHooks } from 'node:module'
import { createHash } from 'node:crypto'
const fixtureUID='Player_K7BqWd-2fzHmNJpoRA900'
const moderator='C'.repeat(28)
const first='d'.repeat(28),second='e'.repeat(28)
const hash=s=>createHash('sha256').update(s).digest('hex')
const policySource=[
    "export const project='demo-nexus'",
    "export function requireOperatorTarget() { throw Error('TEST_POLICY_ONLY') }",
    'export const reviewerHash='+JSON.stringify(hash(moderator)),
    'export const coachIdentities='+JSON.stringify([[hash(first),'Practice Blue'],[hash(second),'Practice Gold']])
].join('\n')
const coachModule=new URL('./worker.mjs?approved-lab',import.meta.url).href
const progressModule=new URL('../HostedBooking/progress.mjs?approved-lab',import.meta.url).href
const hooks=registerHooks({resolve(id,ctx,next){
    if(ctx.parentURL===coachModule || ctx.parentURL===progressModule) {
        if(id==='../policy.mjs')return {url:'data:text/javascript,'+encodeURIComponent(policySource),shortCircuit:true}
        if(id==='../HostedCoach/worker.mjs')return {url:coachModule,shortCircuit:true}
    }
    return next(id,ctx)
}})
let publication,progress
try {
    publication=await import(coachModule)
    progress=await import(progressModule)
} finally { hooks.deregister() }

const docRoot='projects/demo-nexus/databases/(default)/documents/'
const txt=stringValue=>({stringValue}), time=timestampValue=>({timestampValue}), num=n=>({integerValue:String(n)})
const reviewed='2026-02-01T10:00:00.000Z', revision='2026-02-01T10:00:00.110Z'
const grant='2026-02-01T11:00:00.000Z', publicationTime='2026-02-01T11:00:00.008Z'
const readTime='2026-02-03T11:00:00.000Z'
function fixture(uid=fixtureUID) {
    const app=docRoot+'coachApplications/'+uid, staff=app+'/reviewContext/staff'
    const listing=docRoot+'coachDirectory/'+uid, summary=listing+'/achievements/summary'
    const fields={applicantUID:txt(uid),game:txt('VALORANT'),displayName:txt('Sky Vale'),
        statement:txt('Private training experience'),reviewNote:txt('Public review explanation'),
        reviewedAt:time(reviewed),createdAt:time('2026-01-01T00:00:00Z'),status:txt('approved'),reviewedBy:txt(moderator)}
    const context={author:txt(moderator),context:txt('Private staff decision'),createdAt:time(reviewed)}
    const data=new Map([
        [app,{name:app,fields,createTime:fields.createdAt.timestampValue,updateTime:revision}],
        [staff,{name:staff,fields:context,createTime:revision,updateTime:revision}]
    ])
    const state={data,app,staff,fields,context,listing,summary,calls:[],claims:{region:'fixture',nested:{level:2}},
        reviewer:{moderator:true},writes:[],uid}
    async function request(op,payload) {
        state.calls.push(op)
        if(op==='billing')return {projectId:'demo-nexus',billingEnabled:!!state.billing}
        if(op==='beginTransaction')return {transaction:'isolated'}
        if(op==='rollback')return {}
        if(op==='batchGet') {
            assert.equal(payload.transaction,'isolated')
            return payload.documents.map(name=>data.has(name)?{found:structuredClone(data.get(name)),readTime}:{missing:name,readTime}).reverse()
        }
        if(op==='lookup') {
            assert.deepEqual(payload.localId,[uid,moderator])
            if(state.competing && state.calls.filter(c=>c==='lookup').length===2)state.claims.changed=true
            return {users:[{localId:moderator,customAttributes:JSON.stringify(state.reviewer),disabled:!!state.revoked},
                {localId:uid,customAttributes:JSON.stringify(state.claims),disabled:!!state.disabled}]}
        }
        if(op==='update') {
            assert.equal(payload.localId,uid)
            state.claims=JSON.parse(payload.customAttributes)
            return {localId:uid}
        }
        if(op==='runQuery') {
            const id='0c93d528-cc61-4cd7-91ad-91c6ba6e7ced'
            assert.equal(payload.transaction,'isolated')
            assert.equal(payload.structuredQuery.where.compositeFilter.filters[0].fieldFilter.value.stringValue,uid)
            assert.ok(!payload.structuredQuery.select.fields.some(k=>['feedback','playerUID','focus'].includes(k.fieldPath)))
            return [{readTime,document:{name:docRoot+'bookings/'+id,fields:{
                requestID:txt(id),coachUID:txt(uid),status:txt('completed'),minutes:num(30),
                startEpoch:num(Date.parse('2026-02-02T09:00:00Z')/1000),createdAt:time(grant),
                updatedAt:time('2026-02-02T09:31:00Z')}}}]
        }
        assert.equal(op,'commit')
        assert.equal(payload.transaction,'isolated')
        const [create,mark]=payload.writes
        state.writes.push(payload.writes)
        if(mark){
            assert.equal(create.update.name,listing)
            assert.deepEqual(create.currentDocument,{exists:false})
            assert.equal(mark.transform.document,app)
            assert.equal(mark.currentDocument.updateTime,revision)
            assert.equal(mark.transform.fieldTransforms[0].setToServerValue,'REQUEST_TIME')
            if(state.interrupted){state.interrupted=false; throw Error('INTERRUPTION')}
            fields.coachGrantedAt=time(grant)
            data.get(app).updateTime=publicationTime
        } else assert.equal(create.update.name,summary)
        data.set(create.update.name,{...structuredClone(create.update),createTime:publicationTime,updateTime:publicationTime})
        return {writeResults:payload.writes.map(()=>({})),commitTime:publicationTime}
    }
    return Object.assign(state,{request,run:(apply=true)=>publication.run(uid,apply,request),
        refresh:(apply=true)=>progress.run(uid,apply,request)})
}
test('mixed-case Firebase UID, immutable approval, private evidence exclusion and restart',async()=>{
    const x=fixture()
    assert.equal(x.uid.length,28)
    assert.equal(await x.run(false),'READY')
    assert.ok(!x.calls.includes('update')&&!x.calls.includes('commit'))
    assert.equal(await x.run(),'GRANTED')
    assert.deepEqual(x.claims,{region:'fixture',nested:{level:2},coach:true})
    assert.deepEqual(x.data.get(x.listing).fields,{displayName:txt('Sky Vale'),game:txt('VALORANT'),published:{booleanValue:true}})
    assert.equal(await x.run(),'COMPLETE')
    assert.equal(x.writes.length,1)
    assert.equal(x.calls.filter(c=>c==='update').length,1)
})
test('non-seeded UID is still refused in default policy, unsafe paths and trusted reviewer refused before I/O',async()=>{
    await assert.rejects(run(fixtureUID,true,()=>assert.fail()),/OUT_OF_SCOPE/)
    for(const uid of [moderator,'','.','..','ab/c','__reserved__','x'.repeat(129),'bad\nid','a@b']){
        const x=fixture(uid)
        await assert.rejects(x.run(),/OUT_OF_SCOPE/)
        await assert.rejects(x.refresh(),/OUT_OF_SCOPE/)
        assert.equal(x.calls.length,0)
    }
})
test('both previous coaches retain exact identity and game pins',async()=>{
    for(const [uid,name] of [[first,'Practice Blue'],[second,'Practice Gold']]){
        const x=fixture(uid)
        await assert.rejects(x.run(),/PUBLIC_PROFILE/)
        x.fields.displayName=txt(name)
        await assert.rejects(x.run(),/PUBLIC_PROFILE/)
        x.fields.game=txt('Rocket League')
        assert.equal(await x.run(),'GRANTED')
        assert.equal((await x.refresh(false)).state,'PENDING')
    }
})
test('public labels deny contacts, IDs, invisible controls and seeded impersonation',async()=>{
    for(const value of ['person@example.invalid','https://example.invalid','555 555 55','ab\ncd','ab\u200bcd','a  b',
        'x'.repeat(101),fixtureUID,moderator,'12345','A\u034fB','ｗｗｗ']){
        for(const field of ['displayName','game']){
            const x=fixture()
            x.fields[field]=txt(value)
            await assert.rejects(x.run(),{message:'PUBLIC_PROFILE_MISMATCH'})
            assert.ok(!x.calls.includes('update')&&!x.calls.includes('commit'))
        }
    }
    for(const name of ['practice-blue','PRACTICE GOLD']){
        const x=fixture()
        x.fields.displayName=txt(name)
        await assert.rejects(x.run(),/PUBLIC_PROFILE/)
    }
})
const restrict=(x,id)=>{const name=docRoot+'accountBans/'+id;x.data.set(name,{name,fields:{banned:{booleanValue:true}}})}
const unsafe=[
    x=>x.fields.status=txt('pending'),x=>x.fields.status=txt('rejected'),x=>x.fields.reviewedBy=txt(x.uid),
    x=>x.fields.reviewedBy=txt(first),x=>x.fields.applicantUID=txt(first),x=>x.fields.reviewNote=txt('short'),
    x=>x.data.delete(x.staff),x=>x.context.author=txt(first),x=>x.context.context=x.fields.reviewNote,
    x=>x.context.createdAt=time(grant),x=>x.data.get(x.staff).updateTime=readTime,x=>x.data.get(x.app).updateTime=readTime,
    x=>x.reviewer={},x=>x.revoked=true,x=>x.disabled=true,x=>x.claims.moderator=true,x=>x.billing=true,
    x=>restrict(x,x.uid),x=>restrict(x,moderator)
]
test('unreviewed, self-reviewed, altered, restricted, inactive or otherwise unsafe applications never grant claims',async()=>{
    for(const modify of [...unsafe,x=>x.competing=true]){
        const x=fixture()
        modify(x)
        await assert.rejects(x.run())
        assert.ok(!x.calls.includes('commit')&&!x.calls.includes('update'))
    }
})
test('partial assignment resumes only after repeating all checks, never restores revoked claims',async()=>{
    const x=fixture()
    x.interrupted=true
    await assert.rejects(x.run(),/INTERRUPTION/)
    assert.equal(await x.run(false),'PUBLICATION_PENDING')
    await assert.rejects(x.refresh(),/NO_PUBLISHED_LISTING/)
    assert.equal(await x.run(),'RECOVERED')
    delete x.claims.coach
    await assert.rejects(x.run(),/CLAIM_DRIFT/)
    assert.equal(x.calls.filter(c=>c==='update').length,1)
})
test('progress needs a current eligible pair, verified grant and matching listing before accessing any receipt',async()=>{
    for(const modify of [...unsafe,x=>delete x.claims.coach,x=>x.data.delete(x.app),x=>x.data.delete(x.listing),
        x=>delete x.fields.coachGrantedAt,x=>x.data.get(x.listing).fields.published.booleanValue=false,
        x=>x.data.get(x.listing).createTime=revision,x=>x.data.get(x.listing).fields.game=txt('Other')]){
        const x=fixture()
        await x.run()
        x.calls.length=0
        modify(x)
        await assert.rejects(x.refresh())
        assert.ok(!x.calls.some(c=>['update','commit','runQuery'].includes(c)))
    }
})
test('new approved coaches receive only five projected counts and cannot double-credit',async()=>{
    const x=fixture()
    await x.run()
    x.calls.length=0
    x.data.get(x.listing).fields.hourlyFils=num(7000)
    x.data.get(x.listing).updateTime=readTime
    assert.equal((await x.refresh(false)).state,'PENDING')
    assert.equal((await x.refresh()).state,'UPDATED')
    assert.equal((await x.refresh()).state,'CURRENT')
    assert.equal(x.calls.filter(c=>c==='commit').length,1)
    assert.equal(x.calls.filter(c=>c==='update').length,0)
    assert.deepEqual(x.data.get(x.summary).fields,{completed:num(1),minutes:num(30),reviews:num(0),stars:num(0),recommended:num(0)})
})
