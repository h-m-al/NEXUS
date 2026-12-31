// Trusted ASUS operation is opt-in via ../operate.mjs. Direct calls stay inert.
import { createRequire } from 'node:module'
import { pathToFileURL, fileURLToPath } from 'node:url'
import { dirname, resolve } from 'node:path'
import { existsSync } from 'node:fs'
import { createHash } from 'node:crypto'
import { isDeepStrictEqual as same } from 'node:util'
import { setTimeout as wait } from 'node:timers/promises'

import {project, requireOperatorTarget, reviewerHash, coachIdentities} from '../policy.mjs'
const applicants = new Map(coachIdentities)
const db = 'projects/'+project+'/databases/(default)'
const docs = db+'/documents'
const firestore = 'https://firestore.googleapis.com/v1/'+docs+':'
const auth = 'https://identitytoolkit.googleapis.com/v1/projects/'+project+'/accounts:'
const routes = Object.freeze({
    billing: 'https://cloudbilling.googleapis.com/v1/projects/'+project+'/billingInfo',
    beginTransaction: firestore+'beginTransaction', batchGet: firestore+'batchGet',
    commit: firestore+'commit', rollback: firestore+'rollback',
    lookup: auth+'lookup', update: auth+'update', runQuery:firestore+'runQuery',
    database:'https://firestore.googleapis.com/v1/'+db
})

export class Stop extends Error {
    constructor(code, transient=false) { super(code); this.transient=transient }
}
function requireOK(ok, code) { if (!ok) throw new Stop(code) }
// Use the same path-safe alphabet as Firestore validCoachID. Firebase-generated
// identifiers are case sensitive and need not consist of lowercase hex digits.
const validUID=uid=>typeof uid==='string' && /^[A-Za-z0-9_-]{1,128}$/.test(uid) && !/^__.*__$/.test(uid)
const digest=uid=>createHash('sha256').update(uid).digest('hex')
function matches(uid, expected) { return validUID(uid) && digest(uid)===expected }
export function checkApplicant(uid) {
    // No policy, no worker. The two established profiles remain pinned. Any
    // other applicant must pass the same independent, immutable approval gate.
    requireOK(applicants.size===2 && /^[a-f0-9]{64}$/.test(reviewerHash) &&
        validUID(uid) && !matches(uid,reviewerHash),'OUT_OF_SCOPE')
    return applicants.get(digest(uid))
}
function publicLabel(field,uid,reviewer) {
    const value=field?.stringValue
    // Only reviewed public aliases and titles can be copied. Reject links,
    // contact details, long digit strings, hidden formatting and private IDs.
    requireOK(textField(field,100) && value===value.trim() && value.normalize('NFKC')===value &&
        !value.includes('  ') && !/\p{Default_Ignorable_Code_Point}/u.test(value) &&
        /^[\p{L}\p{M}\p{Nd} _'’():&+-]+$/u.test(value) && /\p{L}/u.test(value) &&
        (value.match(/\p{Nd}/gu)??[]).length<=5 &&
        ![uid,reviewer].some(id=>value===id || (id.length>=16 && value.includes(id))) &&
        !/(?:javascript:|\b(?:send|share|give) (?:(?:me|us) )?(?:your|the) (?:password|passcode|login code|verification code)\b|\b(?:kill yourself|i will dox you)\b)/iu.test(value),
        'PUBLIC_PROFILE_MISMATCH')
    return value
}

// Use only the installed pinned CLI's short-lived Google OAuth access token.
// Never accept key files, CLI CI tokens, custom hosts, or redirects.
export async function operator(scope='coach') {
    requireOK(['coach','progress','moderation'].includes(scope),'ROLE_REQUIRED')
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
    return trustedRequest(scope,token)
}

// An external private issuer can authorize an individual job without sharing
// a Firebase CLI login or a long-lived service account key.
export async function trustedRequest(scope,token) {
    requireOperatorTarget()
    requireOK(['coach','progress','moderation'].includes(scope) && typeof token==='string' &&
        token.length>16 && !/\s/.test(token),'ROLE_REQUIRED')
    const request=async (op,body)=>{
        requireOK(Object.hasOwn(routes,op) && !(scope==='progress' && op==='update') &&
            !(scope==='coach' && op==='runQuery'),'UNSUPPORTED_OPERATION')
        let res, data
        try {
            res=await fetch(routes[op],{
                method:['billing','database'].includes(op)?'GET':'POST', redirect:'error', signal:AbortSignal.timeout(10000),
                headers:{Authorization:'Bearer '+token,'Content-Type':'application/json'},
                body:JSON.stringify(body)
            })
            if(res.ok) data=await res.json()
            else await res.body?.cancel()
        } catch { throw new Stop(op+'_TRANSPORT',true) }
        if(!res.ok) throw new Stop(op+'_HTTP_'+res.status,[408,409,500,502,503,504].includes(res.status))
        return data
    }
    const bill=await request('billing')
    requireOK(bill.projectId===project && bill.billingEnabled===false && !bill.billingAccountName,'BILLING_OR_PROJECT')
    const database=await request('database')
    requireOK(database.name===db && database.locationId==='me-central1','DATABASE_REGION_MISMATCH')
    if(scope==='moderation'){
        const {restrictedRealtime}=await import('../moderation.mjs')
        request.realtime=restrictedRealtime(token)
    }
    return request
}

function claims(raw) {
    let data
    try { data=JSON.parse(raw ?? '{}') } catch { throw new Stop('INVALID_CLAIMS') }
    requireOK(data && typeof data==='object' && !Array.isArray(data),'INVALID_CLAIMS')
    return data
}
export function withCoach(existing) {
    const merged={...existing,coach:true}
    requireOK(Buffer.byteLength(JSON.stringify(merged))<=1000,'CLAIMS_TOO_LARGE')
    return merged
}
async function identities(request,uid,reviewer) {
    const {users}=await request('lookup',{localId:[uid,reviewer]})
    requireOK(users?.length===2 && users.every(u=>!u.disabled && !u.tenantId),'DISABLED_OR_MISSING')
    const coach=users.find(u=>u.localId===uid), admin=users.find(u=>u.localId===reviewer)
    requireOK(coach && admin && claims(admin.customAttributes).moderator===true,'INELIGIBLE_REVIEWER')
    const current=claims(coach.customAttributes)
    requireOK(!current.moderator,'INELIGIBLE_APPLICANT')
    return current
}
function textField(field,limit) {
    const v=field?.stringValue
    return typeof v==='string' && v.trim().length>0 && [...v].length<=limit
}
function stamp(field) {
    const n=Date.parse(field?.timestampValue)
    requireOK(Number.isFinite(n),'INVALID_TIME')
    return n
}
export function eligible(row) {
    if(row.missing) return
    const f=row.found?.fields
    requireOK(f && (!f.banned || f.banned.booleanValue===false) &&
        stamp(f.suspendedUntil)<=Date.parse(row.readTime),'RESTRICTED')
}
export function decision(fields,uid,staff) {
    const reviewer=fields?.reviewedBy?.stringValue
    requireOK(fields?.status?.stringValue==='approved' && fields.applicantUID?.stringValue===uid &&
        reviewer!==uid && matches(reviewer,reviewerHash),'INDEPENDENT_APPROVAL_REQUIRED')
    requireOK(stamp(fields.createdAt)<=stamp(fields.reviewedAt) && textField(fields.statement,1000) &&
        textField(fields.reviewNote,500) && fields.reviewNote.stringValue.trim().length>=8,'INVALID_DECISION')
    requireOK(staff?.author?.stringValue===reviewer && textField(staff.context,500) &&
        staff.context.stringValue.trim()!==fields.reviewNote.stringValue.trim() &&
        staff.createdAt?.timestampValue===fields.reviewedAt.timestampValue,'UNPAIRED_CONTEXT')
    const pinned=checkApplicant(uid)
    const name=publicLabel(fields.displayName,uid,reviewer)
    const game=publicLabel(fields.game,uid,reviewer)
    if(pinned) requireOK(name===pinned && game==='Rocket League','PUBLIC_PROFILE_MISMATCH')
    else {
        const folded=s=>s.normalize('NFKD').replace(/[\p{M}\s_’'-]/gu,'').toLowerCase()
        requireOK(![...applicants.values()].some(known=>folded(name)===folded(known)),'PUBLIC_PROFILE_MISMATCH')
    }
    return {reviewer, profile:{displayName:{stringValue:name},game:{stringValue:game},published:{booleanValue:true}}}
}

async function read(request,transaction,documents) {
    const rows=await request('batchGet',{transaction,documents})
    requireOK(Array.isArray(rows) && rows.length===documents.length,'INCOMPLETE_RESULT')
    return documents.map(name=>{
        const row=rows.find(r=>r.found?.name===name || r.missing===name)
        requireOK(row && !row.error && !!row.found!==!!row.missing && Number.isFinite(Date.parse(row.readTime)),'UNEXPECTED_RESULT')
        return row
    })
}
export function checkListing(doc,profile,marker) {
    if(!marker) {
        requireOK(!doc,'EXISTING_LISTING')
        return
    }
    stamp(marker)
    const f=doc?.fields
    requireOK(f && Object.entries(profile).every(([k,v])=>same(v,f[k])) &&
        Object.keys(f).every(k=>Object.hasOwn(profile,k) || ['headline','hourlyFils'].includes(k)),'LISTING_DRIFT')
}

// REQUEST_TIME on both fields is the review time. Firestore may commit
// both documents slightly later. Only the grant may have a later revision.
export function verifyApprovalTimes(record,staff) {
    const app=record?.found, note=staff?.found
    const reviewed=app?.fields?.reviewedAt?.timestampValue
    const grant=app?.fields?.coachGrantedAt
    const commit=Date.parse(note?.createTime)
    requireOK(reviewed===note?.fields?.createdAt?.timestampValue &&
        note?.createTime===note?.updateTime && Date.parse(reviewed)<=commit &&
        commit<=Date.parse(staff?.readTime) && Date.parse(app?.updateTime)<=Date.parse(record?.readTime) &&
        (grant ? stamp(grant)>=commit && stamp(grant)<=Date.parse(app.updateTime)
               : app.updateTime===note.createTime),'DECISION_TIMELINE')
}

// Both publication and achievement updates use the same checked snapshot.
// Merely finding a public profile or seeing a coach claim is insufficient.
export async function reviewedCoach(request,transaction,uid,{publishedOnly=false}={}) {
    checkApplicant(uid)
    const app=docs+'/coachApplications/'+uid, listing=docs+'/coachDirectory/'+uid
    const restriction=id=>docs+'/accountBans/'+id
    const [record,staff,publicRow,ban]=await read(request,transaction,[
        app,app+'/reviewContext/staff',listing,restriction(uid)
    ])
    const source=record.found, f=source?.fields
    const {reviewer,profile}=decision(f,uid,staff.found?.fields)
    verifyApprovalTimes(record,staff)
    eligible(ban)
    eligible((await read(request,transaction,[restriction(reviewer)]))[0])
    checkListing(publicRow.found,profile,f.coachGrantedAt)
    if(publishedOnly) requireOK(f.coachGrantedAt,'NO_PUBLISHED_LISTING')
    // The original listing creation and application grant are in ONE commit.
    // An allowed headline/rate change can advance only the listing revision.
    if(f.coachGrantedAt) requireOK(publicRow.found.createTime===source.updateTime,'DECISION_TIMELINE')
    const prior=await identities(request,uid,reviewer)
    if(f.coachGrantedAt) requireOK(prior.coach===true,'CLAIM_DRIFT')
    return {app,listing,reviewer,profile,revision:source.updateTime,prior,complete:!!f.coachGrantedAt}
}

// Keep the application and access decisions under a Firestore transaction.
// Auth is a separate service. On interruption re-read both sides, never blindly
// repeat a claims update, and never restore a deliberately revoked completed grant.
async function attempt(request,uid,apply) {
    const {transaction}=await request('beginTransaction',{options:{readWrite:{}}})
    requireOK(transaction,'NO_TRANSACTION')
    let committed=false
    try {
        const {app,listing,reviewer,profile,revision,prior,complete}=await reviewedCoach(request,transaction,uid)
        if(complete) return 'COMPLETE'
        if(!apply) return prior.coach===true?'PUBLICATION_PENDING':'READY'
        const merged=withCoach(prior)
        if(prior.coach!==true) {
            // Auth replaces all claims. An operator must serialize claim writers.
            // Stop on observed drift instead of overwriting a more recent map.
            requireOK(same(await identities(request,uid,reviewer),prior),'CLAIM_DRIFT')
            const result=await request('update',{localId:uid,customAttributes:JSON.stringify(merged)})
            requireOK(result.localId===uid,'AUTH_UPDATE_MISMATCH')
            requireOK(same(await identities(request,uid,reviewer),merged),'CLAIMS_MISMATCH')
        }
        const writes=[
            {update:{name:listing,fields:profile},currentDocument:{exists:false}},
            {transform:{document:app,fieldTransforms:[{fieldPath:'coachGrantedAt',setToServerValue:'REQUEST_TIME'}]},
                currentDocument:{updateTime:revision}}
        ]
        const result=await request('commit',{transaction,writes})
        requireOK(result.writeResults?.length===2 && result.commitTime,'UNCONFIRMED_COMMIT')
        committed=true
        return prior.coach===true?'RECOVERED':'GRANTED'
    } finally {
        if(!committed) await request('rollback',{transaction}).catch(()=>{})
    }
}
export async function bounded(task) {
    for(let i=0;;i++) {
        try { return await task() }
        catch(error) {
            if(!(error instanceof Stop) || !error.transient || i>=2) throw error
            await wait(450*2**i+Math.floor(Math.random()*100))
        }
    }
}
export async function run(uid,apply,request) {
    checkApplicant(uid)
    requireOK(typeof apply==='boolean','EXPLICIT_MODE_REQUIRED')
    const b=await bounded(()=>request('billing'))
    requireOK(b.projectId===project && b.billingEnabled===false && !b.billingAccountName,'BILLING_OR_PROJECT')
    return bounded(()=>attempt(request,uid,apply))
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
    console.log(await run(uid,mode==='--apply',await operator()))
}
if(process.argv[1] && pathToFileURL(process.argv[1]).href===import.meta.url) {
    main().catch(error=>{
        console.error(error instanceof Stop?error.message:'OPERATOR_AUTH_OR_RUNTIME_ERROR')
        process.exitCode=1
    })
}
