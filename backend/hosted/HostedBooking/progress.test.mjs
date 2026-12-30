import {test} from 'node:test'
import assert from 'node:assert/strict'
import {randomUUID} from 'node:crypto'
import {aggregate,completedQuery,summaryWrite} from './progress.mjs'

// In-memory unit tests only. No CLI credentials, network, emulator or live records.
const uid='unit-test-coach'
const readTime='2001-01-02T00:00:00Z'
const int=value=>({integerValue:String(value)})
const time=timestampValue=>({timestampValue})
const empty={completed:0,minutes:0,reviews:0,stars:0,recommended:0}
const name='sample/achievements/summary'
function row(minutes,rating) {
    const id=randomUUID().toUpperCase()
    const fields={requestID:{stringValue:id},coachUID:{stringValue:uid},status:{stringValue:'completed'},
        startEpoch:int(Date.parse('2001-01-01T12:00:00Z')/1000),minutes:int(minutes),
        createdAt:time('2001-01-01T11:50:00Z'),updatedAt:time('2001-01-01T13:00:00Z')}
    if(rating!==undefined) {
        fields.rating=int(rating)
        fields.ratedAt=time('2001-01-01T13:10:00Z')
    }
    return {readTime,document:{name:'projects/demo-nexus/databases/(default)/documents/bookings/'+id,fields}}
}
test('query filters one coach and completed status without requesting feedback or player details',()=>{
    const q=completedQuery(uid)
    assert.deepEqual(q.where.compositeFilter.filters.map(f=>[f.fieldFilter.field.fieldPath,f.fieldFilter.value.stringValue]),
        [['coachUID',uid],['status','completed']])
    assert.equal(q.where.compositeFilter.op,'AND')
    assert.ok(q.select.fields.every(f=>!['playerUID','focus','feedback','steps','debrief'].includes(f.fieldPath)))
    assert.equal(q.limit,101)
})
test('zero completions write nothing, including on the first run',()=>{
    assert.deepEqual(aggregate(uid,[{readTime}]),empty)
    assert.equal(summaryWrite(name,undefined,empty),null)
})
test('unrated, lower and recommended ratings use separate denominators',()=>{
    assert.deepEqual(aggregate(uid,[row(30),row(45,2),row(60,4),row(30,5)]),
        {completed:4,minutes:165,reviews:3,stars:11,recommended:2})
})
test('reject incomplete, duplicate, out-of-scope and invalid results',()=>{
    const r=row(30)
    for(const rows of [[],[r,r],[{readTime,skippedResults:1}],[row(15)],[row(30,0)],[row(30,6)],
        Array.from({length:101},()=>row(30))]) assert.throws(()=>aggregate(uid,rows))
    for(const patch of [{coachUID:{stringValue:'other'}},{status:{stringValue:'confirmed'}},
        {updatedAt:time('2001-01-01T12:29:59Z')},{ratedAt:time('2001-01-01T12:45:00Z')},
        {updatedAt:time('2001-01-03T00:00:00Z')},{rating:undefined}]) {
        const r=row(30,5)
        Object.assign(r.document.fields,patch)
        assert.throws(()=>aggregate(uid,[r]))
    }
})
test('only five integer fields are published with create-only and revision conditions',()=>{
    const t=aggregate(uid,[row(30)])
    const first=summaryWrite(name,undefined,{...t,feedback:'ignored'})
    assert.deepEqual(first.currentDocument,{exists:false})
    assert.deepEqual(Object.keys(first.update.fields),Object.keys(empty))
    const old={...first.update,updateTime:'revision'}
    assert.equal(summaryWrite(name,old,t),null)
    const update=summaryWrite(name,old,aggregate(uid,[row(30,5)]))
    assert.deepEqual(update.currentDocument,{updateTime:'revision'})
    assert.throws(()=>summaryWrite(name,old,empty),/SUMMARY_REGRESSION/)
    assert.throws(()=>summaryWrite(name,{...old,fields:{...old.fields,private:{}}},t),/UNEXPECTED_SUMMARY/)
})
