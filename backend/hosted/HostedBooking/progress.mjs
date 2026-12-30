// Operator-only. One projected query over this coach's completed receipts.
// Repeat with --apply after a session is completed or a player submits a rating.
import { createRequire } from 'node:module'
import { pathToFileURL, fileURLToPath } from 'node:url'
import { dirname, resolve } from 'node:path'
import { existsSync } from 'node:fs'
import { createHash } from 'node:crypto'
import { isDeepStrictEqual as same } from 'node:util'
import { bounded, Stop } from '../HostedCoach/worker.mjs'

import {project, requireOperatorTarget, applicantHash} from '../policy.mjs'
const db = 'projects/'+project+'/databases/(default)'
const docs = db+'/documents'
const firestore = 'https://firestore.googleapis.com/v1/'+docs+':'
const auth = 'https://identitytoolkit.googleapis.com/v1/projects/'+project+'/accounts:'
const routes = Object.freeze({
    billing: 'https://cloudbilling.googleapis.com/v1/projects/'+project+'/billingInfo',
    beginTransaction: firestore+'beginTransaction', batchGet: firestore+'batchGet',
    commit: firestore+'commit', rollback: firestore+'rollback',
    lookup: auth+'lookup', runQuery: firestore+'runQuery'
})

function requireOK(ok, code) { if (!ok) throw new Stop(code) }
function matches(uid, digest) {
    return typeof uid==='string' && /^[a-f0-9]{28}$/.test(uid) &&
        createHash('sha256').update(uid).digest('hex')===digest
}
function checkApplicant(uid) { requireOK(matches(uid,applicantHash),'OUT_OF_SCOPE') }

// Use only the installed pinned CLI's short-lived Google OAuth access token.
// Never accept key files, CLI CI tokens, custom hosts, or redirects.
async function operator() {
    requireOperatorTarget()
    requireOK(!Object.keys(process.env).some(k=>/^(?:FIREBASE.*(?:EMULATOR|ORIGIN|HOST|TOKEN|CLIENT_ID|CLIENT_SECRET|DEBUG)|FIRESTORE_EMULATOR|GOOGLE_APPLICATION_CREDENTIALS|NODE_DEBUG|NODE_TLS_REJECT_UNAUTHORIZED|DEBUG$)/i.test(k)),'UNSAFE_ENVIRONMENT')
    process.env.FIREBASE_CLI_DISABLE_USAGE='true'
    process.env.FIREBASE_CLI_DISABLE_UPDATE_CHECK='1'
    const here=dirname(fileURLToPath(import.meta.url))
    const folder=['../..'].map(f=>resolve(here,f))
        .find(f=>existsSync(resolve(f,'node_modules/firebase-tools/package.json')))
    requireOK(folder,'LOCKED_INSTALL_REQUIRED')
    const req=createRequire(resolve(folder,'package.json'))
    const location=req.resolve('firebase-tools/package.json')
    requireOK(req(location).version==='15.39.0','UNEXPECTED_CLI_VERSION')
    const cli=req(resolve(dirname(location),'lib/auth.js'))
    const account=cli.getGlobalDefaultAccount()
    requireOK(account?.user && account.tokens?.refresh_token,'FIREBASE_LOGIN_REQUIRED')
    cli.setActiveAccount({},account)
    const token=await req(resolve(dirname(location),'lib/apiv2.js')).getAccessToken()
    requireOK(token && token!=='owner','OAUTH_REQUIRED')
    return async (op,body)=>{
        requireOK(Object.hasOwn(routes,op),'UNSUPPORTED_OPERATION')
        let res, data
        try {
            res=await fetch(routes[op],{
                method:op==='billing'?'GET':'POST', redirect:'error', signal:AbortSignal.timeout(10000),
                headers:{Authorization:'Bearer '+token,'Content-Type':'application/json'},
                body:JSON.stringify(body)
            })
            if(res.ok) data=await res.json()
            else await res.body?.cancel()
        } catch { throw new Stop(op+'_TRANSPORT',true) }
        if(!res.ok) throw new Stop(op+'_HTTP_'+res.status,[408,409,500,502,503,504].includes(res.status))
        return data
    }
}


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
    const restriction=docs+'/accountBans/'+uid
    const {transaction}=await request('beginTransaction',{options:{readWrite:{}}})
    requireOK(transaction,'NO_TRANSACTION')
    let committed=false
    try {
        const documents=[listing,target,restriction]
        const rows=await request('batchGet',{transaction,documents})
        requireOK(Array.isArray(rows) && rows.length===3,'INVALID_SNAPSHOT')
        const [profile,previous,ban]=documents.map(name=>{
            const row=rows.find(x=>x.found?.name===name || x.missing===name)
            requireOK(row && !!row.found!==!!row.missing && Number.isFinite(Date.parse(row.readTime)),'MISSING_DOCUMENT')
            return row
        })
        requireOK(profile.found?.fields?.published?.booleanValue===true,'NO_PUBLISHED_LISTING')
        if(ban.found) {
            const status=ban.found.fields
            requireOK((!status.banned || status.banned.booleanValue===false) &&
                stamp(status.suspendedUntil)<=Date.parse(ban.readTime),'RESTRICTED')
        }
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

async function main() {
    const mode=process.argv[2]
    requireOK(process.argv.length===3 && ['--check','--apply'].includes(mode),'USE_CHECK_OR_APPLY_WITH_UID_ON_STDIN')
    let input=''
    for await (const part of process.stdin) {
        input+=part
        requireOK(input.length<=128,'INVALID_INPUT')
    }
    const uid=input.trim()
    checkApplicant(uid)
    const request=await operator()
    const b=await bounded(()=>request('billing'))
    requireOK(b.projectId===project && b.billingEnabled===false && !b.billingAccountName,'BILLING_OR_PROJECT')
    const {users}=await bounded(()=>request('lookup',{localId:[uid]}))
    const coach=users?.[0]
    requireOK(users?.length===1 && coach?.localId===uid && !coach.disabled && !coach.tenantId &&
        JSON.parse(coach.customAttributes || '{}').coach===true,'NO_ACTIVE_COACH')
    console.log(JSON.stringify(await bounded(()=>refresh(request,uid,mode==='--apply'))))
}
if(process.argv[1] && pathToFileURL(process.argv[1]).href===import.meta.url) {
    main().catch(error=>{
        console.error(error instanceof Stop?error.message:'OPERATOR_AUTH_OR_RUNTIME_ERROR')
        process.exitCode=1
    })
}
