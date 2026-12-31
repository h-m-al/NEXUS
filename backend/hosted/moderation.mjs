// Single, explicitly selected moderation decision. Never run a queue scan on real accounts.
// Project only decision metadata. Neither conversations nor confidential notes are logged.
import {createHash} from 'node:crypto'
import {project,reviewerHash,coachIdentities,requireOperatorTarget} from './policy.mjs'
import {eligible,operator,Stop} from './HostedCoach/worker.mjs'
const docs='projects/'+project+'/databases/(default)/documents/'
// Auth UIDs are case-sensitive and may be custom. Restrict to single safe keys
// shared by the app, Firestore and RTDB, including the reserved-name exclusion.
const validUID=id=>typeof id==='string'&&/^[A-Za-z0-9_-]{1,128}$/.test(id)&&!/^__.*__$/.test(id)
const uuid=/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i
const reasons=['Harassment','Disruptive conduct','Hate speech','Spam or scams','Sharing private information','Inappropriate content']
const requireOK=(ok,msg='DENIED_OR_STALE')=>{ if(!ok)throw new Stop(msg) }
const week=7*86400*1000
const uidHash=id=>createHash('sha256').update(id).digest('hex')
const revision=doc=>doc?{updateTime:doc.updateTime}:{exists:false}
const integerTime=t=>Number.isSafeInteger(t)&&t>0
function decision(row,staff,target,approved) {
  const f=row.found?.fields, admin=f?.reviewedBy?.stringValue,reporter=f?.reporterUID?.stringValue
  const at=f?.reviewedAt?.timestampValue, status=f?.status?.stringValue, note=f?.reviewNote?.stringValue
  const now=Date.parse(row.readTime), reason=f?.playerReason?.stringValue
  requireOK([target,admin,reporter].every(validUID) && new Set([target,admin,reporter]).size===3 &&
    uidHash(admin)===approved && f.reportedUID?.stringValue===target,'INDEPENDENT_APPROVAL_REQUIRED')
  requireOK(['banRequested','accountSuspensionRequested'].includes(status) &&
    !f.suspensionRequestedAt && typeof note==='string' && note.trim().length>=8 &&
    Date.parse(f.createdAt?.timestampValue)<=Date.parse(at) &&
    Date.parse(at)<=Date.parse(row.found.updateTime) && Date.parse(row.found.updateTime)<=now &&
    Date.parse(at)<=now && (!f.playerReason||(status==='accountSuspensionRequested'&&reasons.includes(reason))))
  // Pair request timestamps with one another and commit revisions with one another.
  // Never accept an unpaired timestamp gap or a changed staff document.
  if(staff)requireOK(staff.fields?.author?.stringValue===admin &&
    staff.fields?.createdAt?.timestampValue===at && staff.createTime===row.found.updateTime &&
    staff.updateTime===staff.createTime,'UNPAIRED_CONTEXT')
  else requireOK(row.found.updateTime===at,'UNPAIRED_CONTEXT')
  return {admin,reporter,reason,now,ban:status==='banRequested',until:Date.parse(at)+week}
}

// Never shorten or undo an existing restriction. Expired requests are held for
// human review instead of starting a new seven-day clock at worker restart.
export function plan(row,staff,target,approved,old,remote,mode) {
  const d=decision(row,staff,target,approved)
  requireOK(mode==='--check'||mode===(d.ban?'--apply-ban':'--apply-suspension'),'MISMATCHED_DECISION')
  // Only resume a permanent restriction installed for this same pending
  // report and revision. An unrelated disablement requires manual review.
  const permanent=old?.fields?.banned?.booleanValue===true
  const previous=old&&!permanent?Date.parse(old.fields?.suspendedUntil?.timestampValue):0
  requireOK((!old||permanent||integerTime(previous)) &&
    (!old?.fields?.banned||typeof old.fields.banned.booleanValue==='boolean') &&
    (remote===null||integerTime(remote)||remote===true))
  if(d.ban){
    const binding=uidHash(row.found.name+'|'+row.found.updateTime)
    requireOK((!permanent||old.fields.decisionDigest?.stringValue===binding) &&
      (remote!==true||permanent))
    return {...d,marker:true,fields:{banned:{booleanValue:true},decisionDigest:{stringValue:binding}}}
  }
  requireOK(d.now<d.until && !permanent && remote!==true && previous<=d.until && (remote??0)<=d.until)
  const marker=d.until, fields={suspendedUntil:{timestampValue:new Date(marker).toISOString()}}
  if(d.reason)fields.playerReason={stringValue:d.reason}
  return {...d,marker,fields}
}

export function restrictedRealtime(token,transport=fetch) {
  if(transport===fetch)requireOperatorTarget()
  const origin='https://'+project+'-default-rtdb.europe-west1.firebasedatabase.app/'
  async function send(path,method='GET',data,extra={}) {
    const r=await transport(origin+path,{method,redirect:'error',signal:AbortSignal.timeout(10000),
      headers:{authorization:'Bearer '+token,'Content-Type':'application/json',...extra},
      body:data===undefined?undefined:JSON.stringify(data)})
    requireOK(r.status===200)
    return {value:await r.json(),etag:r.headers.get('etag')}
  }
  return {
    async read(uid){
      requireOK(validUID(uid))
      const state=await send('accountBans/'+uid+'.json','GET',undefined,{'X-Firebase-ETag':'true'})
      requireOK(state.etag && state.etag!=='*')
      return state
    },
    async set(uid,value,etag){
      requireOK(validUID(uid)&&etag&&etag!=='*'&&(value===true||integerTime(value)))
      const written=await send('accountBans/'+uid+'.json','PUT',value,{'if-match':etag})
      requireOK(written.value===value)
    },
    async clear(uid){
      requireOK(validUID(uid))
      for(const group of ['loungePresence','squadLounges']){
        const {value}=await send(group+'.json?shallow=true')
        const rooms=Object.keys(value??{}).filter(room=>room!=='@rooms')
        requireOK(rooms.length<=200 && rooms.every(id=>/^[a-zA-Z0-9_-]{1,80}$/.test(id)),'INCOMPLETE_CLEANUP')
        const tail=group==='squadLounges'?'/presence/':'/'
        if(rooms.length)await send(group+'.json','PATCH',Object.fromEntries(rooms.map(id=>[id+tail+uid,null])))
      }
    }
  }
}

export function retireRoster(doc,uid){
  const list=name=>(doc.fields[name]?.arrayValue?.values??[]).map(v=>v.stringValue)
  const old=list('members'),members=old.filter(id=>id!==uid),waiting=list('waiting').filter(id=>id!==uid)
  requireOK(doc.name.startsWith(docs+'squadRosters/') && doc.updateTime && validUID(uid) &&
    [...old,...list('waiting')].every(id=>typeof id==='string'&&id.length>0) &&
    [...old,...list('waiting')].filter(id=>id===uid).length===1)
  if(old.length>members.length && waiting.length)members.push(waiting.shift())
  const array=ids=>({arrayValue:{values:ids.map(stringValue=>({stringValue}))}})
  return {update:{name:doc.name,fields:{members:array(members),waiting:array(waiting)}},
    updateMask:{fieldPaths:['members','waiting']},currentDocument:revision(doc)}
}

async function rosterWrites(request,uid,fieldPath,transaction) {
  const rows=await request('runQuery',{structuredQuery:{from:[{collectionId:'squadRosters'}],
    where:{fieldFilter:{field:{fieldPath},op:'ARRAY_CONTAINS',value:{stringValue:uid}}},limit:51},
    ...(transaction?{transaction}:{})})
  requireOK(Array.isArray(rows) && rows.length>0 && rows.every(row=>
    !row.error && !row.skippedResults && (row.document || (rows.length===1 && row.readTime))),
    'INCOMPLETE_CLEANUP')
  const rosters=rows.filter(row=>row.document).map(row=>row.document)
  requireOK(rosters.length<=50 && rosters.every(doc=>
    doc.fields?.[fieldPath]?.arrayValue?.values?.some(v=>v.stringValue===uid)),'INCOMPLETE_CLEANUP')
  return rosters.map(doc=>retireRoster(doc,uid))
}

// Read queued requests under the same transaction that records the active
// account restriction. Never discard an existing seat on a temporary hold.
export async function pendingSeatWrites(request,uid,transaction) {
  requireOK(validUID(uid) && typeof transaction==='string' && transaction.length>0)
  return rosterWrites(request,uid,'waiting',transaction)
}

async function cleanup(request,uid,listing) {
  for(const fieldPath of ['members','waiting']){
    const writes=await rosterWrites(request,uid,fieldPath)
    if(writes.length)await commit(request,writes)
  }
  if(listing?.fields?.published?.booleanValue===true)await commit(request,[{
    update:{name:listing.name,fields:{published:{booleanValue:false}}},
    updateMask:{fieldPaths:['published']},currentDocument:revision(listing)}])
}
async function commit(request,writes,transaction){
  const r=await request('commit',{writes,transaction})
  requireOK(r.writeResults?.length===writes.length&&r.commitTime)
  return r.writeResults[0]?.updateTime??r.commitTime
}
async function read(request,documents,fields,transaction) {
  const rows=await request('batchGet',{documents,mask:{fieldPaths:fields},transaction})
  requireOK(Array.isArray(rows)&&rows.length===documents.length)
  return documents.map(name=>{
    const row=rows.find(r=>r.found?.name===name||r.missing===name)
    requireOK(row&&!row.error&&!!row.found!==!!row.missing && Number.isFinite(Date.parse(row.readTime)) &&
      (!row.found||Date.parse(row.found.updateTime)<=Date.parse(row.readTime)))
    return row
  })
}

function claims(account){
  let data
  try { data=JSON.parse(account.customAttributes??'{}') } catch { throw new Stop('PROTECTED_ACCOUNT') }
  requireOK(data&&typeof data==='object'&&!Array.isArray(data),'PROTECTED_ACCOUNT')
  return data
}
async function identities(request,admin,target){
  const {users}=await request('lookup',{localId:[admin,target]})
  requireOK(Array.isArray(users)&&users.length===2&&users.every(u=>u&&!u.tenantId&&
    (u.disabled===undefined||typeof u.disabled==='boolean')),'PROTECTED_ACCOUNT')
  const owner=users.find(u=>u.localId===admin),user=users.find(u=>u.localId===target)
  requireOK(owner&&user&&!owner.disabled&&claims(owner).moderator===true,'PROTECTED_ACCOUNT')
  const attributes=claims(user)
  requireOK(['moderator','admin','operator','owner'].every(k=>!Object.hasOwn(attributes,k)||attributes[k]===false)
    && !['admin','moderator','operator','owner'].includes(String(attributes.role).toLowerCase())
    && !coachIdentities.some(([hash])=>hash===uidHash(target)),'PROTECTED_ACCOUNT')
  return user.disabled===true
}

// Use a targeted projected read, then guard every Firestore mutation with the
// exact decision revision. Any interrupted provider operation leaves a pending
// decision; rerun the check and re-confirm the original action, never a timer.
export async function processDecision(mode,id,target,request,approved=reviewerHash) {
  requireOK(typeof id==='string'&&uuid.test(id)&&validUID(target)&&typeof approved==='string'&&
    /^[a-f0-9]{64}$/.test(approved) && (project==='demo-nexus'||approved===reviewerHash))
  const report=docs+'moderationReports/'+id, ban=docs+'accountBans/'+target
  const [row,context,marker,listing]=await read(request,
    [report,report+'/reviewContext/staff',ban,docs+'coachDirectory/'+target],
    ['reporterUID','reportedUID','reviewedBy','reviewedAt','reviewNote','playerReason','createdAt',
      'status','suspensionRequestedAt','author','banned','suspendedUntil','decisionDigest','published'])
  const {admin}=decision(row,context.found,target,approved)
  const [reviewer]=await read(request,[docs+'accountBans/'+admin],['banned','suspendedUntil'])
  eligible(reviewer)
  const disabled=await identities(request,admin,target)
  const rt=await request.realtime.read(target)
  const action=plan(row,context.found,target,approved,marker.found,rt.value,mode)
  requireOK(!disabled || (action.ban && marker.found?.fields?.banned?.booleanValue===true && rt.value===true))
  if(mode==='--check')return action.ban?'BAN_PENDING':'SUSPENSION_PENDING'
  // Re-read the decision and independent reviewer's restrictions under the
  // Firestore transaction before creating the cross-database restriction.
  async function guardedCommit(finalWrite,markerRevision) {
    const {transaction}=await request('beginTransaction',{options:{readWrite:{}}})
    requireOK(transaction)
    try {
      const [fresh,staff,proof,restriction]=await read(request,
        [report,docs+'accountBans/'+admin,report+'/reviewContext/staff',ban],
        ['status','banned','suspendedUntil','decisionDigest'],transaction)
      requireOK(proof.found?.updateTime===context.found?.updateTime &&
        fresh.found?.updateTime===row.found.updateTime &&
        fresh.found.fields?.status?.stringValue===row.found.fields.status.stringValue &&
        restriction.found?.updateTime===markerRevision &&
        (action.ban||Date.parse(fresh.readTime)<action.until))
      eligible(staff)
      if(finalWrite){
        const verified=restriction.found?.fields
        requireOK(action.ban ? verified?.banned?.booleanValue===true &&
          verified.decisionDigest?.stringValue===action.fields.decisionDigest.stringValue
          : !verified?.banned && Date.parse(verified?.suspendedUntil?.timestampValue)===action.until)
        requireOK((await request.realtime.read(target)).value===action.marker)
        requireOK(await identities(request,admin,target)===action.ban,'PROTECTED_ACCOUNT')
        return await commit(request,[finalWrite],transaction)
      }
      const queue=action.ban ? [] : await pendingSeatWrites(request,target,transaction)
      requireOK(await identities(request,admin,target)===disabled,'PROTECTED_ACCOUNT')
      return await commit(request,[{update:{name:ban,fields:action.fields},currentDocument:revision(marker.found)},...queue],transaction)
    } catch(e) {
      await request('rollback',{transaction}).catch(()=>{})
      throw e
    }
  }
  const markerRevision=await guardedCommit(null,marker.found?.updateTime)
  if(rt.value!==action.marker)await request.realtime.set(target,action.marker,rt.etag)
  requireOK((await request.realtime.read(target)).value===action.marker)
  if(action.ban){
    requireOK(await identities(request,admin,target)===disabled,'PROTECTED_ACCOUNT')
    if(!disabled)await request('update',{localId:target,disableUser:true})
    requireOK(await identities(request,admin,target))
    await cleanup(request,target,listing.found)
  }
  await request.realtime.clear(target)
  const fields={status:{stringValue:action.ban?'banned':'accountSuspended'}}
  if(!action.ban)fields.accountSuspensionEndsAt=action.fields.suspendedUntil
  const write={update:{name:report,fields},updateMask:{fieldPaths:Object.keys(fields)},currentDocument:revision(row.found)}
  if(action.ban)write.updateTransforms=[{fieldPath:'banAppliedAt',setToServerValue:'REQUEST_TIME'}]
  await guardedCommit(write,markerRevision)
  return 'DECISION_APPLIED'
}

export async function execute(mode,id,target) {
  requireOK(uuid.test(id)&&validUID(target))
  return processDecision(mode,id,target,await operator('moderation'))
}
