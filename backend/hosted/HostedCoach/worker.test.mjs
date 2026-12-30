import test from 'node:test'
import assert from 'node:assert/strict'
import {run, decision, eligible, checkListing, withCoach, bounded, Stop} from './worker.mjs'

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
