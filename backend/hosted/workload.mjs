// Private one-shot operator entry. Never mount this directory in the media
// process or expose this command over HTTP. No invocation scans for decisions.
// An approved team issuer must verify the human operator and create one
// short-lived owner-only envelope outside the checkout for one chosen job.
import {createHash} from 'node:crypto'
import {project,requireOperatorTarget} from './policy.mjs'
import {readPrivateFile} from './HostedSquads/service.mjs'
import {trustedRequest,run as publish} from './HostedCoach/worker.mjs'
import {run as refresh} from './HostedBooking/progress.mjs'
import {processDecision} from './moderation.mjs'

const uuid=/^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/
const docs='projects/'+project+'/databases/(default)/documents/'
const hash=(kind,key)=>createHash('sha256').update(kind+'|'+key).digest('hex')
const need=ok=>{if(!ok)throw Error('JOB_REFUSED')}
const create=name=>({update:{name,fields:{version:{integerValue:'1'}}},currentDocument:{exists:false},
  updateTransforms:[{fieldPath:'createdAt',setToServerValue:'REQUEST_TIME'}]})

// Shape, scope and freshness are secondary controls. The authority is the
// protected local issuer, its IAM grants and the independent Firebase records.
export function inspectJob(job,now) {
  need(job && Object.getPrototypeOf(job)===Object.prototype &&
    Object.keys(job).sort().join(',')==='accessToken,action,expiresAt,id,issuedAt,nonce,project,revision,uid' &&
    job.project===project && ['coach','progress','suspension','ban'].includes(job.action) &&
    typeof job.nonce==='string' && uuid.test(job.nonce) &&
    typeof job.uid==='string' && /^[A-Za-z0-9_-]{1,128}$/.test(job.uid) && !/^__.*__$/.test(job.uid) &&
    typeof job.accessToken==='string' && /^ya29\.[A-Za-z0-9._~-]{20,4096}$/.test(job.accessToken) &&
    Number.isSafeInteger(job.issuedAt) && Number.isSafeInteger(job.expiresAt) &&
    job.issuedAt<=now && job.expiresAt>now+15000 && job.expiresAt-job.issuedAt<=120000 &&
    typeof job.revision==='string' && /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d{1,9})?Z$/.test(job.revision) &&
    Date.parse(job.revision)<=job.issuedAt)
  const moderation=['suspension','ban'].includes(job.action)
  need(moderation ? typeof job.id==='string' && uuid.test(job.id) : job.id===null)
  return {scope:moderation?'moderation':job.action,
    source:docs+(moderation?'moderationReports/'+job.id:'coachApplications/'+job.uid)}
}

// A successful claim consumes the nonce durably. A crash or lost acknowledgement
// retains the account hold for manual reconciliation. Never retry around a hold.
export async function serialize(request,uid,nonce,task) {
  need(typeof uid==='string' && /^[A-Za-z0-9_-]{1,128}$/.test(uid) &&
    typeof nonce==='string' && uuid.test(nonce) && typeof task==='function')
  const lock=docs+'workerLocks/'+hash('actor',uid)
  const used=docs+'workerApprovals/'+hash('approval',nonce)
  const result=await request('commit',{writes:[create(lock),create(used)]})
  const updateTime=result?.writeResults?.[0]?.updateTime
  need(result?.writeResults?.length===2 && Number.isFinite(Date.parse(updateTime)) && result.commitTime)
  const value=await task()
  const ack=await request('commit',{writes:[{delete:lock,currentDocument:{updateTime}}]})
  need(ack?.writeResults?.length===1 && ack.commitTime)
  return value
}

export function pinnedRequest(request,job,clock=Date.now) {
  const {source}=inspectJob(job,clock())
  const run=async (op,body)=>{
    need(clock()>=job.issuedAt && clock()<job.expiresAt)
    const result=await request(op,body)
    if (op==='batchGet' && body?.documents?.includes(source)) {
      const matches=result.filter(row=>row.found?.name===source)
      need(matches.length===1 && matches[0].found.updateTime===job.revision)
    }
    return result
  }
  if(request.realtime) {
    run.realtime={}
    for (const op of ['read','set','clear']) run.realtime[op]=(...args)=>{
      need(clock()>=job.issuedAt && clock()<job.expiresAt && args[0]===job.uid)
      return request.realtime[op](...args)
    }
  }
  return run
}

export async function consume(path) {
  requireOperatorTarget()
  const job=readPrivateFile(path)
  const {scope}=inspectJob(job,Date.now())
  const request=pinnedRequest(await trustedRequest(scope,job.accessToken),job)
  const run=apply=>{
    if(scope==='coach')return publish(job.uid,apply,request)
    if(scope==='progress')return refresh(job.uid,apply,request)
    return processDecision(apply?'--apply-'+job.action:'--check',job.id,job.uid,request)
  }
  const state=await run(false)
  if(scope==='moderation')need(state===job.action.toUpperCase()+'_PENDING')
  inspectJob(job,Date.now())
  await serialize(request,job.uid,job.nonce,()=>run(true))
  console.log('JOB_FINISHED. Verify downstream effects independently.')
}
