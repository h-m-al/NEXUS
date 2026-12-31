// One caller-owned reference, never a caller-supplied decision, grant or claim.
// Firestore rules authorize the read. The existing workers re-read the records
// inside their own transactions before applying any privileged changes.
import {createHash} from 'node:crypto'
import {project,reviewerHash} from './policy.mjs'
import {run as publish} from './HostedCoach/worker.mjs'
import {run as summarize} from './HostedBooking/progress.mjs'
import {processDecision} from './moderation.mjs'
const uid=/^[a-zA-Z0-9_-]{1,128}$/
const guid=/^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i
const digest=x=>createHash('sha256').update(x).digest('hex')
const docs='projects/'+project+'/databases/(default)/documents/'
const paths={booking:'bookings',report:'moderationReports',coach:'coachApplications'}
const fields={
 booking:['playerUID','coachUID','status'],
 report:['reviewedBy','reportedUID','status'],
 coach:['reviewedBy','applicantUID','status']
}
function permitted(ok){if(!ok)throw Error('NOT_ALLOWED')}
export function reference(raw) {
  const match=/^\{"event":"(booking|coach|report)","reference":"([A-Za-z0-9_-]{1,128})"\}$/.exec(raw)
  permitted(match && match[0]===raw && (match[1]==='coach' ? !/^__.*__$/.test(match[2]) : guid.test(match[2])))
  return {event:match[1],id:match[2]}
}
export async function userRead(token,event,id,signal,transport=fetch){
  const path=docs+paths[event]+'/'+id
  const url=new URL('https://firestore.googleapis.com/v1/'+path)
  for(const field of fields[event])url.searchParams.append('mask.fieldPaths',field)
  const r=await transport(url.href,{method:'GET',redirect:'error',cache:'no-store',credentials:'omit',signal,
    headers:{Authorization:'Bearer '+token}})
  if(r.status!==200||r.redirected||r.url!==url.href){await r.body?.cancel();throw Error('NOT_ALLOWED')}
  const doc=await r.json()
  permitted(doc?.name===path && doc.fields && Number.isFinite(Date.parse(doc.updateTime)) &&
    Object.keys(doc.fields).every(k=>fields[event].includes(k)))
  return doc
}

export function destination(actor,event,id,doc,reviewer=reviewerHash){
  permitted(actor && uid.test(actor) && Object.hasOwn(paths,event) && doc?.name===docs+paths[event]+'/'+id)
  const f=doc.fields, status=f?.status?.stringValue
  if(event==='booking'){
    const coach=f.coachUID?.stringValue, player=f.playerUID?.stringValue
    permitted(status==='completed' && coach && player && coach!==player && uid.test(coach) && uid.test(player) &&
      (actor===coach||actor===player))
    return {scope:'progress',target:coach}
  }
  permitted((project==='demo-nexus'||reviewer===reviewerHash) && digest(actor)===reviewer && f.reviewedBy?.stringValue===actor)
  if(event==='coach'){
    permitted(status==='approved' && id!==actor && f.applicantUID?.stringValue===id)
    return {scope:'coach',target:id}
  }
  const target=f.reportedUID?.stringValue
  permitted(target && uid.test(target) && target!==actor &&
    ['banRequested','accountSuspensionRequested','banned','accountSuspended'].includes(status))
  return {scope:'moderation',target,final:['banned','accountSuspended'].includes(status),
    mode:status==='banRequested'?'--apply-ban':'--apply-suspension'}
}

// A single instance serializes work per affected account. A restart always
// checks the server's durable markers first. Never automatically retry a write
// whose result is unknown. The user can reconcile from the reviewed item.
export function processor({verify,read=userRead,requestFor,reviewer=reviewerHash,
                          coach=publish,progress=summarize,moderate=processDecision}){
  const active=new Set()
  return async function processOne(authorization,raw,signal){
    let locked
    try{
      const {event,id}=reference(raw)
      if(typeof authorization!=='string'||authorization.length>8200||
        !/^Bearer [A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$/.test(authorization))return 401
      const token=authorization.slice(7)
      const actor=(await verify(token,true,signal)).uid
      if(event!=='booking' && digest(actor)!==reviewer)return 403
      const doc=await read(token,event,id,signal)
      const action=destination(actor,event,id,doc,reviewer)
      const {target,scope}=action
      if(active.has(target))return 409
      active.add(target);locked=target
      signal.throwIfAborted()
      if(action.final)return 200
      const privileged=await requestFor(scope)
      signal.throwIfAborted()
      // Refuse to process a replacement record or another reviewer’s revision.
      const guarded=async(op,input)=>{
        const result=await privileged(op,input)
        if(op==='batchGet'&&input.documents?.includes(doc.name)){
          const rows=result.filter(r=>r.found?.name===doc.name)
          if(rows.length!==1||rows[0].found.updateTime!==doc.updateTime)throw Error('STALE')
        }
        return result
      }
      if(privileged.realtime)guarded.realtime=privileged.realtime
      if(scope==='moderation'){
        const result=await moderate(action.mode,id,target,guarded)
        if(result!=='DECISION_APPLIED')return 503
        const updated=await read(token,event,id,signal)
        const confirmed=destination(actor,event,id,updated,reviewer)
        const expected=action.mode==='--apply-ban'?'banned':'accountSuspended'
        return confirmed.final&&confirmed.target===target&&updated.fields.status.stringValue===expected?200:503
      }
      if(scope==='coach'){
        const result=await coach(target,true,guarded)
        if(!['GRANTED','COMPLETE','RECOVERED'].includes(result))return 503
        return await coach(target,false,privileged)==='COMPLETE'?200:503
      }
      const outcome=await progress(target,true,guarded)
      if(!['CURRENT','UPDATED'].includes(outcome.state))return 503
      const check=await progress(target,false,privileged)
      return check.state==='CURRENT'&&check.completed>0?200:503
    }catch(e){return e.message==='NOT_ALLOWED'?403:e.message==='STALE'?409:503}
    finally{if(locked)active.delete(locked)}
  }
}

export function actionEndpoint(handle,now=Date.now){
  let inFlight=0,attempts=[]
  return async function serve(req,res){
    const finish=(code,body='')=>{
      if(!res.destroyed)res.writeHead(code,{'Content-Type':'text/plain','Cache-Control':'private, no-store',
        'Connection':'close','X-Content-Type-Options':'nosniff'}).end(body)
    }
    const h=req.headersDistinct, single=k=>h[k]?.length===1?h[k][0]:undefined
    if(req.url!=='/v1/resolve')return finish(404)
    if(h.expect||h['transfer-encoding']||h['content-encoding'])return finish(400)
    if(req.method==='GET'&&!h.authorization&&(!h['content-length']||single('content-length')==='0'))return finish(200,'nexus-actions-v1')
    if(req.method!=='POST')return finish(405)
    const auth=single('authorization')
    if(!auth)return finish(401)
    const n=single('content-length')
    if(single('content-type')!=='application/json'||!/^[1-9]\d{0,2}$/.test(n??'')||Number(n)>192)return finish(400)
    const time=now()
    attempts=attempts.filter(x=>time-x<60000)
    if(inFlight>=3||attempts.length>=18)return finish(429)
    attempts.push(time);inFlight++
    const stop=new AbortController()
    const timer=setTimeout(()=>{stop.abort();res.destroy()},30000)
    res.once('close',()=>stop.abort())
    try{
      let raw=''
      for await(const chunk of req){
        if(raw.length+chunk.length>192)return finish(413)
        raw+=chunk.toString('latin1')
      }
      if(raw.length!==Number(n))return finish(400)
      try{reference(raw)}catch{return finish(400)}
      const status=await handle(auth,raw,stop.signal)
      finish(status,status===200?'nexus-confirmed-v1':'')
    }catch{finish(503)}finally{clearTimeout(timer);inFlight--}
  }
}
