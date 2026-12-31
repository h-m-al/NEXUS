// Operator-only. One projected query over this coach's completed receipts.
// Repeat with --apply after a session is completed or a player submits a rating.
import { pathToFileURL } from 'node:url'
import { isDeepStrictEqual as same } from 'node:util'
import { bounded, Stop, operator, checkApplicant, reviewedCoach } from '../HostedCoach/worker.mjs'
import {project} from '../policy.mjs'
const db = 'projects/'+project+'/databases/(default)'
const docs = db+'/documents'
function requireOK(ok, code) { if (!ok) throw new Stop(code) }
const publicKeys=['completed','minutes','reviews','stars','recommended']
const projected=['requestID','coachUID','startEpoch','minutes','createdAt','status','updatedAt','rating','ratedAt']
const limit=100
const int=field=>{
    const raw=field?.integerValue
    requireOK(typeof raw==='string' && /^(0|[1-9][0-9]*)$/.test(raw) && Number.isSafeInteger(Number(raw)),'INVALID_COUNT')
    return Number(raw)
}
const stamp=field=>{
    const value=Date.parse(field?.timestampValue)
    requireOK(Number.isFinite(value),'INVALID_TIMESTAMP')
    return value
}

export function completedQuery(uid) {
    const equal=(fieldPath,stringValue)=>({fieldFilter:{field:{fieldPath},op:'EQUAL',value:{stringValue}}})
    return {
        select:{fields:projected.map(fieldPath=>({fieldPath}))},
        from:[{collectionId:'bookings'}],
        where:{compositeFilter:{op:'AND',filters:[equal('coachUID',uid),equal('status','completed')]}},
        limit:limit+1
    }
}

// Use only authenticated Firestore completion timestamps. Neither scheduled
// openings nor device clocks can create credit. Reject partial snapshots.
export function aggregate(uid,rows) {
    requireOK(Array.isArray(rows) && rows.length>0,'MISSING_RESULT')
    const totals={completed:0,minutes:0,reviews:0,stars:0,recommended:0}
    const seen=new Set()
    for(const row of rows) {
        const readTime=Date.parse(row.readTime)
        requireOK(Number.isFinite(readTime) && !row.skippedResults && !row.error,'INVALID_RESULT')
        if(!row.document) {
            requireOK(rows.length===1 && !row.missing,'INCOMPLETE_RESULT')
            continue
        }
        const f=row.document.fields
        const id=f?.requestID?.stringValue
        requireOK(typeof id==='string' && /^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/i.test(id) &&
            row.document.name===docs+'/bookings/'+id && !seen.has(id) &&
            f.coachUID?.stringValue===uid && f.status?.stringValue==='completed','UNEXPECTED_RECEIPT')
        seen.add(id)
        requireOK(seen.size<=limit,'ASSESSMENT_LIMIT_EXCEEDED')
        const start=int(f.startEpoch), minutes=int(f.minutes), complete=stamp(f.updatedAt)
        requireOK(start>0 && start%900===0 && [30,45,60].includes(minutes) &&
            stamp(f.createdAt)<=(start*1000) && complete>=(start+minutes*60)*1000 &&
            complete<=readTime,'INVALID_COMPLETION')
        totals.completed++
        totals.minutes+=minutes
        if(!f.rating && !f.ratedAt) continue
        const rating=int(f.rating), rated=stamp(f.ratedAt)
        requireOK(rating>=1 && rating<=5 && rated>=complete && rated<=readTime,'INVALID_REVIEW')
        totals.reviews++
        totals.stars+=rating
        if(rating>=4) totals.recommended++
    }
    return totals
}

// Never include an identity, feedback text, plan or booking reference in the public record.
export function summaryWrite(name,old,totals) {
    const fields=Object.fromEntries(publicKeys.map(k=>[k,{integerValue:String(totals[k])}]))
    if(!old && !totals.completed) return null
    if(old) {
        requireOK(old.name===name && old.updateTime && old.fields &&
            same(Object.keys(old.fields).sort(),[...publicKeys].sort()),'UNEXPECTED_SUMMARY')
        requireOK(publicKeys.every(k=>int(old.fields[k])<=totals[k]),'SUMMARY_REGRESSION')
        if(same(old.fields,fields)) return null
    }
    return {update:{name,fields},currentDocument:old?{updateTime:old.updateTime}:{exists:false}}
}

async function refresh(request,uid,apply) {
    const listing=docs+'/coachDirectory/'+uid, target=listing+'/achievements/summary'
    const {transaction}=await request('beginTransaction',{options:{readWrite:{}}})
    requireOK(transaction,'NO_TRANSACTION')
    let committed=false
    try {
        // Revalidate the same approved application, reviewer, public listing,
        // claimant and restrictions on every attempt, before reading bookings.
        await reviewedCoach(request,transaction,uid,{publishedOnly:true})
        const rows=await request('batchGet',{transaction,documents:[target]})
        requireOK(Array.isArray(rows) && rows.length===1,'INVALID_SNAPSHOT')
        const previous=rows[0]
        requireOK(previous && !previous.error && (previous.found?.name===target || previous.missing===target) &&
            !!previous.found!==!!previous.missing && Number.isFinite(Date.parse(previous.readTime)),'MISSING_DOCUMENT')
        const data=await request('runQuery',{transaction,structuredQuery:completedQuery(uid)})
        const totals=aggregate(uid,data)
        const write=summaryWrite(target,previous.found,totals)
        if(!write || !apply) return {state:write?'PENDING':previous.found?'CURRENT':'EMPTY',...totals}
        const result=await request('commit',{transaction,writes:[write]})
        requireOK(result.writeResults?.length===1 && result.commitTime,'UNCONFIRMED_COMMIT')
        committed=true
        return {state:'UPDATED',...totals}
    } finally {
        if(!committed) await request('rollback',{transaction}).catch(()=>{})
    }
}

export async function run(uid,apply,request) {
    checkApplicant(uid)
    requireOK(typeof apply==='boolean','EXPLICIT_MODE_REQUIRED')
    const b=await bounded(()=>request('billing'))
    requireOK(b.projectId===project && b.billingEnabled===false && !b.billingAccountName,'BILLING_OR_PROJECT')
    return bounded(()=>refresh(request,uid,apply))
}

export async function main(mode=process.argv.length===3?process.argv[2]:null) {
    requireOK(['--check','--apply'].includes(mode),'USE_CHECK_OR_APPLY_WITH_UID_ON_STDIN')
    let input=''
    for await (const part of process.stdin) {
        input+=part
        requireOK(input.length<=130,'INVALID_INPUT')
    }
    const uid=input.trim()
    checkApplicant(uid)
    console.log(JSON.stringify(await run(uid,mode==='--apply',await operator('progress'))))
}
if(process.argv[1] && pathToFileURL(process.argv[1]).href===import.meta.url) {
    main().catch(error=>{
        console.error(error instanceof Stop?error.message:'OPERATOR_AUTH_OR_RUNTIME_ERROR')
        process.exitCode=1
    })
}
