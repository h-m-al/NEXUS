// Trusted operator process. Never bundle with the app or start from an untrusted working tree.
// From Connected-26-R1: node HostedSquads/worker.mjs --squad <id> --minutes 15
import { createRequire } from 'node:module'
import { pathToFileURL, fileURLToPath } from 'node:url'
import { dirname, resolve } from 'node:path'
import { existsSync } from 'node:fs'
import { setTimeout as sleep } from 'node:timers/promises'

import {project as PROJECT, requireOperatorTarget} from '../policy.mjs'
export {PROJECT}
const instance = PROJECT+'-default-rtdb'
const origin = 'https://'+instance+'.europe-west1.firebasedatabase.app'
const base = 'projects/'+PROJECT+'/databases/(default)'
const documents = base+'/documents/'
const firestore = 'https://firestore.googleapis.com/v1/'
const billing = 'https://cloudbilling.googleapis.com/v1/projects/'+PROJECT+'/billingInfo'
const catalog = new Map(Object.entries({'rl-rotations':3,'val-retakes':5,'ow-dive':5,'apex-route':3,'rl-doubles':2,'val-scrim':5}))
const custom = /^squad-[0-9a-fA-F]{8}-(?:[0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$/
export const lifetime = 15000
const renew = 9000
const local = dirname(fileURLToPath(import.meta.url))
function requireSafe(ok, code) { if (!ok) throw new Fault(code) }
class Fault extends Error {}
export function validateId(id) {
    requireSafe(typeof id==='string' && (catalog.has(id)||custom.test(id)), 'INVALID_SQUAD')
    return id
}
function stamp(raw) {
    const m = /^(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)(?:\.(\d{1,9}))?Z$/.exec(raw)
    requireSafe(m && Number.isFinite(Date.parse(raw)), 'INVALID_TIME')
    return m[1]+'.'+(m[2]??'').padEnd(9,'0')+'Z'
}
function readList(field) {
    const a=field?.arrayValue
    requireSafe(a && typeof a==='object' && !Array.isArray(a) && (a.values===undefined || Array.isArray(a.values)), 'INVALID_ARRAY')
    return (a.values??[]).map(value=>{
        const id=value?.stringValue
        requireSafe(typeof id==='string' && id.length>0 && Buffer.byteLength(id)<=128 && id===id.trim() &&
            !/[.#$[\]/\u0000-\u001f\u007f]/.test(id) && id!=='__proto__', 'INVALID_UID')
        return id
    })
}
// Only a fresh, strongly consistent Firestore response can authorize a grant.
// The listener below never contributes membership data or extends a lease.
export function snapshot(row,id,capacity,now=Date.now()) {
    const path=documents+'squadRosters/'+validateId(id)
    requireSafe(Number.isInteger(capacity) && capacity>=2 && capacity<=16,'INVALID_CAPACITY')
    const observedAt=stamp(row?.readTime), time=Date.parse(observedAt)
    requireSafe(time>now-10000 && time<=now+3000, 'STALE_OR_SKEWED')
    if(row.missing===path && !row.found) return {observedAt,seats:[],expiresAt:time}
    requireSafe(row.found?.name===path && !row.missing,'WRONG_SNAPSHOT')
    const fields=row.found.fields
    requireSafe(fields && Object.keys(fields).every(k=>k==='members'||k==='waiting'),'INVALID_FIELDS')
    const seats=readList(fields.members)
    const line=fields.waiting===undefined?[]:readList(fields.waiting)
    requireSafe(seats.length<=capacity && (!line.length||seats.length===capacity) &&
        new Set([...line,...seats]).size===seats.length+line.length,'INVALID_ROSTER')
    return {observedAt,seats,expiresAt:time+(seats.length?lifetime:0)}
}
export function plan(s,current,now=Date.now()) {
    if (current===null && !s.seats.length) return null
    if (current!==null) {
        requireSafe(typeof current==='object' && !Array.isArray(current) && Object.keys(current).every(
            k=>['observedAt','expiresAt','members','presence'].includes(k)) && Number.isSafeInteger(current.expiresAt),'UNEXPECTED_ROOM')
        if (stamp(current.observedAt)>=s.observedAt) return null
    }
    requireSafe(!s.seats.length || s.expiresAt>now+1000,'EXPIRED_SNAPSHOT')
    const members=Object.fromEntries(s.seats.map(uid=>[uid,true]))
    const presence=Object.fromEntries(s.seats.filter(uid=>current?.expiresAt>now && current?.members?.[uid]===true &&
        current?.presence?.[uid]===true).map(uid=>[uid,true]))
    if(current && !s.seats.length && !current.members && !current.presence && current.expiresAt<=now) return null
    return {observedAt:s.observedAt,expiresAt:s.expiresAt,members,presence}
}
export async function commitSnapshot(s,read,put,active,clock=Date.now) {
    for(let attempt=0;attempt<3;attempt++){
        if(!active())return false
        const {data,etag}=await read()
        requireSafe(typeof etag==='string' && etag.length>0,'NO_ETAG')
        const next=plan(s,data,clock())
        if(!next||!active())return false
        const status=await put(next,etag)
        if(status===200)return true
        requireSafe(status===412,'WRITE_REJECTED')
        await sleep(60*(attempt+1))
    }
    throw new Fault('PRESENCE_CONTENTION')
}
function dependencies() {
    requireOperatorTarget()
    const folder=['../..'].map(f=>resolve(local,f))
        .find(f=>existsSync(resolve(f,'node_modules/firebase-tools/package.json')))
    requireSafe(folder,'RUN_LOCKED_NPM_CI')
    const req=createRequire(resolve(folder,'package.json'))
    const location=req.resolve('firebase-tools/package.json')
    requireSafe(req(location).version==='15.39.0','UNEXPECTED_CLI_VERSION')
    const baseDir=dirname(location)
    const auth=req(resolve(baseDir,'lib/auth.js')), api=req(resolve(baseDir,'lib/apiv2.js'))
    const account=auth.getGlobalDefaultAccount()
    requireSafe(account?.tokens?.refresh_token && account?.user,'FIREBASE_LOGIN_REQUIRED')
    auth.setActiveAccount({},account)
    return {token:async()=>{
        const t=await api.getAccessToken()
        requireSafe(t && t!=='owner','OAUTH_UNAVAILABLE')
        return t
    }, grpc:req('@grpc/grpc-js'), protobuf:req('protobufjs')}
}
// Minimal Firestore v1 Listen envelope for the single document target. Decode only
// invalidations. Document values and resume tokens are never used as credentials.
function subscribe(deps,oauth,path,onReady,onChange,onFailure) {
    const {grpc,protobuf}=deps
    const schema=protobuf.parse(
        'syntax="proto3"; message Documents { repeated string names=2; } '+
        'message Target { Documents documents=3; int32 id=5; } '+
        'message Request { string database=1; Target add=2; } '+
        'message Change { int32 type=1; bytes cause=3; } '+
        'message Reply { Change target=2; bytes changed=3; bytes deleted=4; bytes filter=5; bytes removed=6; }'
    ).root
    const request=schema.lookupType('Request'),reply=schema.lookupType('Reply')
    const client=new grpc.Client('firestore.googleapis.com:443',grpc.credentials.createSsl(),
        {'grpc.enable_http_proxy':0,'grpc.enable_retries':0})
    const headers=new grpc.Metadata()
    headers.set('authorization','Bearer '+oauth)
    headers.set('google-cloud-resource-prefix',base)
    headers.set('x-goog-request-params','database='+encodeURIComponent(base))
    const stream=client.makeBidiStreamRequest('/google.firestore.v1.Firestore/Listen',
        v=>Buffer.from(request.encode(v).finish()),buf=>reply.decode(buf),headers)
    let stopped=false,current=false
    const timer=setTimeout(()=>fail('WATCH_TIMEOUT'),15000)
    function finish() {
        if(stopped)return
        stopped=true
        clearTimeout(timer)
        stream.cancel()
        client.close()
    }
    function fail(code) { if(!stopped){ finish();onFailure(code) } }
    stream.on('data',v=>{
        if(stopped)return
        if(v.target?.type===2 || v.target?.type===4 || v.target?.cause?.length) return fail('WATCH_RESET')
        if(v.target?.type===3 && !current){clearTimeout(timer);current=true;onReady();return}
        if(current && (v.changed?.length || v.deleted?.length || v.removed?.length))onChange()
    })
    stream.on('error',e=>fail('GRPC_'+(Number.isInteger(e.code)?e.code:'ERROR')))
    stream.on('end',()=>fail('WATCH_END'))
    stream.write({database:base,add:{documents:{names:[path]},id:1}})
    return finish
}

export async function run(id,minutes,{checkOnly=false,announce=console.log}={}) {
    requireOperatorTarget()
    validateId(id)
    requireSafe(Number.isInteger(minutes)&&minutes>=1&&minutes<=30,'INVALID_DURATION')
    requireSafe(!Object.keys(process.env).some(k=>/^(?:FIREBASE.*EMULATOR|FIRESTORE_EMULATOR|GOOGLE_APPLICATION_CREDENTIALS|FIREBASE_TOKEN|GRPC_TRACE|GRPC_VERBOSITY|NODE_DEBUG|NODE_TLS_REJECT_UNAUTHORIZED)/i.test(k)),'UNSAFE_ENVIRONMENT')
    const deps=dependencies()
    const count={rosterSnapshots:0,listingSnapshots:0,watchStarts:0,watchChanges:0,grantGets:0,grantWrites:0,conflicts:0,rtdbBodyBytes:0}
    let ending=false,cancel=()=>{},resolveEnd
    const done=new Promise(ok=>{resolveEnd=ok})
    let pending=Promise.resolve(),refreshTimer,reconnectTimer,watching=false,epoch=0,attempts=0,failures=0
    function stop(code='STOPPED'){
        if(ending)return
        ending=true
        watching=false
        clearTimeout(refreshTimer);clearTimeout(reconnectTimer)
        cancel()
        resolveEnd(code)
    }
    async function http(url,method='GET',payload,extra={}) {
        const token=await deps.token()
        requireSafe(!ending,'STOPPED')
        const r=await fetch(url,{method,headers:{Authorization:'Bearer '+token,'Content-Type':'application/json',...extra},
            body:payload===undefined?undefined:JSON.stringify(payload),redirect:'error',signal:AbortSignal.timeout(5500)})
        const raw=await r.text()
        if(url.startsWith(origin+'/')) count.rtdbBodyBytes+=Buffer.byteLength(raw)
        if(r.status===412 && method==='PUT'){count.conflicts++;return {status:412}}
        requireSafe(r.status===200,'HTTP_'+r.status)
        return {data:JSON.parse(raw),etag:r.headers.get('etag'),status:r.status}
    }
    const project=(await http('https://firebase.googleapis.com/v1beta1/projects/'+PROJECT)).data
    const bill=(await http(billing)).data
    const db=(await http(firestore+base)).data
    const rt=(await http('https://firebasedatabase.googleapis.com/v1beta/projects/'+project.projectNumber+'/locations/europe-west1/instances/'+instance)).data
    requireSafe(project.projectId===PROJECT && project.state==='ACTIVE' && project.resources?.realtimeDatabaseInstance===instance &&
        db.name===base && db.locationId==='me-central1' && rt.databaseUrl===origin && rt.state==='ACTIVE' &&
        bill.billingEnabled===false && !bill.billingAccountName,'TARGET_OR_BILLING_MISMATCH')
    const roster=documents+'squadRosters/'+id,listing=documents+'squadListings/'+id
    const url=origin+'/squadLounges/voice-'+id+'.json'
    let capacity=catalog.get(id)
    const read=()=>{count.grantGets++;return http(url,'GET',undefined,{'X-Firebase-ETag':'true'})}
    const put=async (next,tag)=>{
        const result=await http(url,'PUT',next,{'if-match':tag})
        if(result.status===200){
            count.grantWrites++
            requireSafe(result.data?.expiresAt===next.expiresAt && result.data?.observedAt===next.observedAt,'WRITE_READBACK')
        }
        return result.status
    }
    let dirty=false,busy=false,last=0,nextRenew=0
    const live=()=>watching&&!ending
    function schedule(wait=0){
        if(!live())return
        dirty=true
        clearTimeout(refreshTimer)
        if(busy)return
        refreshTimer=setTimeout(tick,Math.max(wait,350-(Date.now()-last)))
    }
    async function refresh(generation){
        const requested=capacity?[roster]:[listing,roster]
        count.rosterSnapshots++
        if(!capacity)count.listingSnapshots++
        const rows=(await http(firestore+documents.slice(0,-1)+':batchGet','POST',
            {documents:requested,mask:{fieldPaths:['capacity','members','waiting']}})).data
        requireSafe(Array.isArray(rows) && rows.length===requested.length,'INCOMPLETE_SNAPSHOT')
        const doc=name=>rows.find(v=>(v.found?.name??v.missing)===name)
        if(!capacity){
            const entry=doc(listing)
            if(entry?.missing===listing && !doc(roster)?.found) {
                if(checkOnly){await read();return stop('CHECK_OK')}
                throw new Fault('CREATE_LISTING_FIRST')
            }
            // Owners may create listings once. Deployed rules forbid capacity edits.
            const value=Number(entry?.found?.fields?.capacity?.integerValue)
            requireSafe(Number.isInteger(value) && value>=2 && value<=16,'BAD_LISTING')
            capacity=value
        }
        const s=snapshot(doc(roster),id,capacity)
        if(checkOnly){await read();return stop('CHECK_OK')}
        const active=()=>live() && epoch===generation && !dirty
        const wrote=await commitSnapshot(s,read,put,active)
        if(!active())return
        attempts=0
        nextRenew=s.seats.length?Date.parse(s.observedAt)+renew:0
        announce('SYNC seats='+s.seats.length+' wrote='+Number(wrote)+' expires='+s.expiresAt)
    }
    async function tick(){
        if(busy||!live())return
        busy=true;dirty=false;last=Date.now()
        const generation=epoch
        pending=refresh(generation).then(()=>{failures=0}).catch(error=>{
            if(ending)return
            const msg=error instanceof Fault?error.message:'TRANSPORT_FAILURE'
            announce('SYNC_ERROR '+msg)
            if(/HTTP_40[13]|CREATE_LISTING_FIRST|INVALID_|BAD_LISTING|WRONG_SNAPSHOT|UNEXPECTED_ROOM/.test(msg)||++failures>=4)stop(msg)
            else nextRenew=Date.now()+Math.min(12000,1000*(2**failures))
        }).finally(()=>{
            busy=false
            if(live()){
                if(dirty) schedule()
                else if(nextRenew)refreshTimer=setTimeout(()=>schedule(),Math.max(0,nextRenew-Date.now()))
                // An empty room stays on the change stream with no renewal reads.
            }
        })
        await pending
    }
    async function connect() {
        try{
            const token=await deps.token()
            if(ending)return
            count.watchStarts++
            cancel=subscribe(deps,token,roster,()=>{
                epoch++;watching=true;schedule()
            },()=>{count.watchChanges++;schedule(75)},why=>{
                epoch++;watching=false;clearTimeout(refreshTimer)
                announce('WATCH_ERROR '+why)
                if(why==='GRPC_7'||++attempts>=4)stop(why)
                else reconnectTimer=setTimeout(connect,Math.min(15000,1000*2**attempts))
            })
        }catch{stop('WATCH_SETUP_FAILED')}
    }
    const limit=setTimeout(()=>stop('LIMIT'),minutes*60000)
    const shutdown=()=>stop()
    process.once('SIGINT',shutdown)
    process.once('SIGTERM',shutdown)
    if(process.send){
        process.once('disconnect',shutdown)
        process.on('message',m=>{if(m==='stop')shutdown()})
    }
    announce('WATCH '+id+' durationMinutes='+minutes+' billing=off')
    await connect()
    const reason=await done
    clearTimeout(limit)
    await pending
    announce('STOP '+reason+' '+JSON.stringify(count))
    requireSafe(['STOPPED','LIMIT','CHECK_OK'].includes(reason),'WORKER_HALTED')
    return count
}
if(process.argv[1] && pathToFileURL(process.argv[1]).href===import.meta.url){
    try {
        const args=process.argv.slice(2)
        requireSafe(args[0]==='--squad' && args[2]==='--minutes' &&
            (args.length===4||args.length===5&&args[4]==='--check'),'USE_--squad_ID_--minutes_1-30')
        await run(args[1],Number(args[3]),{checkOnly:args.includes('--check'),announce:text=>{
            console.log(text)
            if(process.connected)process.send(text)
        }})
    } catch(error) {
        console.error('STOP',error instanceof Fault?error.message:'OPERATOR_AUTH_OR_NETWORK_ERROR')
        process.exitCode=1
    } finally {if(process.connected)process.disconnect()}
}
