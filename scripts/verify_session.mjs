// Run only from backend on the same local machine as the simulators.
// No privileged reads, report writes, clip uploads or decisions in this verifier.
import { randomBytes, createHash } from 'node:crypto'
import { readFile, writeFile } from 'node:fs/promises'
import { resolve } from 'node:path'
import { pathToFileURL } from 'node:url'
import { setTimeout as pause } from 'node:timers/promises'

const { checkEnvironment, signIn, list, read, presence, loungeSuspension } =
  await import(pathToFileURL(resolve('tests/client.mjs')))
checkEnvironment()
const mode = process.argv[2]
const requireState = (value, message) => { if (!value) throw Error(message) }
const load = async name => JSON.parse(await readFile('.runtime/' + name + '.json','utf8'))
const save = async (name, value) => writeFile('.runtime/' + name + '.json',JSON.stringify(value),{flag:'wx', mode:0o600})
const uuid = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i
const hash = bytes => createHash('sha256').update(bytes).digest('hex')

if (mode === 'ready') {
  const required = new Map([
    ['http://127.0.0.1:9099/emulator/v1/projects/demo-nexus/config',200],
    ['http://127.0.0.1:8080/v1/projects/demo-nexus/databases/(default)/documents/moderationReports?pageSize=1',403],
    ['http://127.0.0.1:9000/loungePresence/startup.json?ns=demo-nexus-default-rtdb',401]
  ])
  const deadline = Date.now() + 90000
  while (required.size && Date.now() < deadline) {
    await Promise.all([...required].map(async ([url,expected]) => {
      try {
        const result = await fetch(url, { signal:AbortSignal.timeout(3000), redirect:'error' })
        await result.arrayBuffer()
        if (result.status === expected) required.delete(url)
      } catch { /* cold startup */ }
    }))
    if (required.size) await pause(650)
  }
  requireState(!required.size, 'Local auth or anonymous denials missing')
  console.log('PASS Local Auth and both anonymous database denials')
  process.exit(0)
}

const accounts = await load('demo-accounts'), ids = await load('demo-player-ids')
const roles = ['player','teammate','moderator']
async function enter(role) {
  const {email,password} = accounts[role]
  requireState(email.endsWith('@example.test') && uuid.test(password), 'Disposable local fixture required')
  const {status,body} = await signIn(email,password)
  requireState(status === 200 && body.idToken && body.localId === ids[role], 'Authenticated account mismatch')
  return {uid:body.localId,token:body.idToken}
}
const [a,b,reviewer] = await Promise.all(roles.map(enter))
requireState(new Set([a.uid,b.uid,reviewer.uid]).size === 3,'Three different authenticated accounts required')
const rows = async collection => {
  const result = await list(collection,reviewer)
  requireState(result.status === 200 && !result.body.nextPageToken,'Expected a small isolated reviewer queue')
  return result.body.documents ?? []
}
const matches = (record, expected) => {
  for (const [field,value] of Object.entries(expected)) {
    requireState(record.fields[field]?.stringValue === value,'Record field mismatch at ' + field)
  }
}

if (mode === 'prepare' || mode === 'prepare-live') {
  requireState(!(await rows('moderationReports')).length && !(await rows('communityHighlights')).length,
    'Expected a clean local scenario')
  // Use two independently verified offers for real search, duration and quote checks.
  const seen = new Set([a.uid,b.uid,reviewer.uid])
  for (const [role,name,game,rate,minutes] of [['coach','Dune Coach','VALORANT',6000,30],
      ['mentor','Orbit Coach','Rocket League',8000,45]]) {
    const coach = await enter(role)
    requireState(!seen.has(coach.uid),'Role identities must be distinct')
    seen.add(coach.uid)
    const path = 'coachDirectory/'+coach.uid
    const listing = await read(path,a)
    // Match the native app's available == true query. The Firestore rule does not
    // authorise an unconstrained list of private/legacy opening documents.
    const response = await fetch('http://127.0.0.1:8080/v1/projects/demo-nexus/databases/(default)/documents/'+path+':runQuery',{
      method:'POST',redirect:'error',signal:AbortSignal.timeout(12000),
      headers:{'Content-Type':'application/json',Authorization:'Bearer '+a.token},
      body:JSON.stringify({structuredQuery:{from:[{collectionId:'openings'}],
        where:{fieldFilter:{field:{fieldPath:'available'},op:'EQUAL',value:{booleanValue:true}}},limit:4}})
    })
    requireState(response.status===200,'Available openings query failed with HTTP '+response.status)
    const openings = await response.json()
    requireState(listing.status === 200 && listing.body.fields.published?.booleanValue === true &&
      Number(listing.body.fields.hourlyFils?.integerValue) === rate && !!listing.body.fields.headline?.stringValue,
      'Verified example offer missing')
    matches(listing.body,{displayName:name,game})
    const slots = openings.map(item=>item.document).filter(Boolean)
    requireState(slots.length === 3 && new Set(slots.map(s=>s.name)).size === 3 &&
      slots.every(s => Number(s.fields.startEpoch?.integerValue) > Date.now()/1000 &&
        Number(s.fields.minutes?.integerValue) === minutes && s.fields.available?.booleanValue === true),
      'Expected three available future times per coach')
  }
  console.log('PASS Five identities, two priced coach profiles and six future openings')
  const room = 'commons'
  if (mode === 'prepare-live') {
    const roster = await presence(room,null,a)
    requireState(roster.status === 200 && roster.body === null, 'Expected an empty commons before live manual joins')
    // Only define the labels to verify. No one joins and no report or clip is created.
    await save('native-scenario', {room,reason:'Voice disruption',details:'Repeated shouting during practice.',
      caption:'Second touch practice'})
    console.log('PASS Live session ready with no automatic participants')
    process.exit(0)
  }
  const seat = await presence(room,b.uid,b,'PUT',true)
  const roster = await presence(room,null,a)
  const profile = await read('gamerProfiles/'+b.uid,a)
  requireState(seat.status === 200 && roster.status === 200 && roster.body?.[b.uid] === true &&
    Object.keys(roster.body).length === 1 && profile.status === 200 && profile.body.fields?.handle?.stringValue === 'OrbitLine',
    'Teammate must join with their own token and be visible')
  const tag = randomBytes(3).toString('hex')
  const input = { room, reason:'Voice disruption ' + tag, details:'Repeated shouting during practice.',
    note:'Review repeated interruptions.', caption:'Second touch practice ' + tag }
  await save('native-scenario', input)
  if (process.argv[3] !== '--services-only') {
    const logins = Object.fromEntries([...roles,'coach'].map(role => [role,{...accounts[role],uid:ids[role]}]))
    const data = Buffer.from(JSON.stringify({...input,...logins})).toString('base64')
    // The synced test target has no resource phase. Do not add fixture data to NEXUS.
    await writeFile('../NEXUSUITests/PrivateRehearsalInput.swift',
      '#if NEXUS_CONNECTED_QA && targetEnvironment(simulator)\nenum PrivateRehearsalInput { static let encoded = "' +
      data + '" }\n#endif\n',{flag:'wx', mode:0o600})
  }
  console.log('PASS Independent teammate presence and clean queues')
} else if (mode === 'report') {
  const scenario = await load('native-scenario'), reports = await rows('moderationReports')
  requireState(reports.length === 1, 'Expected exactly one report')
  const doc = reports[0], id = doc.name.split('/').at(-1)
  requireState(uuid.test(id), 'Invalid receipt identifier')
  matches(doc,{status:'pending',subjectID:'lounge-' + scenario.room,reason:scenario.reason,
    evidence:scenario.details,reporterUID:a.uid,reportedUID:b.uid})
  requireState(!doc.fields.reviewedBy && !doc.fields.reviewNote && !doc.fields.suspensionRequestedAt &&
    !doc.fields.playerReason, 'Proposed outcome must remain uncommitted')
  const receipt = await read('moderationReports/'+id,a)
  const denied = await read('moderationReports/'+id,b)
  const suspended = await loungeSuspension(b.uid,reviewer)
  const roster = await presence(scenario.room,null,a)
  requireState(receipt.status === 200 && receipt.body.name === doc.name && receipt.body.updateTime === doc.updateTime &&
    denied.status === 403 && suspended.status === 200 && suspended.body === null &&
    roster.status === 200 && roster.body?.[a.uid] === true && roster.body?.[b.uid] === true,
    'Report privacy, reviewer identity, retained membership or cancellation failed')
  const extra = await presence('new-practice-space',null,a)
  requireState(extra.status===200 && extra.body===null,'Second practice room must initially be empty')
  await save('native-report',{id, reporter:200, reportedPlayer:403, sameModeratorRecord:true,
    bothMembersPresent:true, status:'pending', suspensionApplied:false})
  console.log('PASS Private receipt, same moderator record, both members present and no penalty')
} else if (mode === 'enforced') {
  const before = await load('native-report')
  const id = before.id
  requireState(uuid.test(id) && before.status==='pending' && before.suspensionApplied===false &&
    before.reportedPlayer===403 && before.bothMembersPresent, 'Missing verified pre-enforcement receipt')
  const sample = await load('native-scenario')
  const path = 'moderationReports/'+id, privatePath = 'accountWarnings/'+b.uid+'/notices/'+id
  const [staff,receipt,deniedRecord,notice,deniedNotice,expiry,ownExpiry,otherExpiry,room,originalRoom] = await Promise.all([
    read(path,reviewer), read(path,a), read(path,b), read(privatePath,b), read(privatePath,a),
    loungeSuspension(b.uid,reviewer), loungeSuspension(b.uid,b), loungeSuspension(a.uid,reviewer),
    presence('new-practice-space',null,a), presence(sample.room,null,a)
  ])
  requireState(staff.status===200 && receipt.status===200 && staff.body.name===receipt.body.name &&
    staff.body.updateTime===receipt.body.updateTime && deniedRecord.status===403 &&
    notice.status===200 && deniedNotice.status===403,'Missing isolated suspension receipts')
  matches(staff.body,{status:'suspended',reporterUID:a.uid,reportedUID:b.uid,subjectID:'lounge-'+sample.room,
    reason:sample.reason,evidence:sample.details,reviewedBy:reviewer.uid,playerReason:'Disruptive conduct',
    reviewNote:'Review repeated interruptions.'})
  matches(notice.body,{message:'Lounge suspension (7 days) · Disruptive conduct'})
  const n = notice.body.fields
  requireState(n.issuedAt?.timestampValue && !n.appealable && !n.reporterUID && !n.reviewNote && !n.evidence,
    'Suspension notice must contain only the player-facing outcome')
  const requested = Date.parse(staff.body.fields.suspensionRequestedAt?.timestampValue)
  const expected = requested+7*86400000
  requireState(staff.body.fields.reviewedAt?.timestampValue && expiry.status===200 && ownExpiry.status===200 &&
    Number.isSafeInteger(expiry.body) && expiry.body===ownExpiry.body && expiry.body>Date.now() &&
    Math.abs(expiry.body-expected)<=1 && otherExpiry.status===200 && otherExpiry.body===null,
    'Seven-day enforcement must match the service timestamp and the right player')
  requireState(room.status===200 && room.body?.[a.uid]===true && Object.keys(room.body).length===1,
    'Only the unrestricted player may enter the second practice lounge')
  requireState(sample.room==='commons' && originalRoom.status===200 &&
    !Object.hasOwn(originalRoom.body??{},a.uid),'The eligible player must leave the original lounge first')
  await save('native-enforced',{id,status:'suspended',sameModeratorRecord:true,days:7,
    privateNotice:true,reportDenied:403,noticeDenied:403,onlyOtherPlayerPresent:true})
  console.log('PASS Same private report, seven-day server deadline, recipient-only notice and single eligible member')
} else if (mode === 'appeal') {
  const before = await load('native-report'), id = before.id
  requireState(uuid.test(id) && before.status==='pending' && before.suspensionApplied===false,
    'The original pending report must be checked first')
  const reportPath = 'moderationReports/'+id
  const noticePath = 'accountWarnings/'+b.uid+'/notices/'+id
  const appealPath = 'warningAppeals/'+id
  const auditPath = appealPath+'/audit/decision'
  const [report, deniedReport, notice, deniedNotice, appeal, staff, deniedAppeal, audit, deniedAudit] = await Promise.all([
    read(reportPath,a),read(reportPath,b),read(noticePath,b),read(noticePath,a),read(appealPath,b),
    read(appealPath,reviewer),read(appealPath,a),read(auditPath,reviewer),read(auditPath,b)
  ])
  requireState([report,notice,appeal,staff].every(row=>row.status===200) &&
    [deniedReport,deniedNotice,deniedAppeal,deniedAudit].every(row=>row.status===403),
    'Expected separate private appeal, report and staff records')
  matches(report.body,{reporterUID:a.uid,reportedUID:b.uid,status:'warned',reviewedBy:reviewer.uid})
  const nf=notice.body.fields, af=appeal.body.fields
  const outcome=af.status?.stringValue
  requireState(nf.appealable?.booleanValue===true && nf.acknowledgedAt?.timestampValue &&
    af.createdAt?.timestampValue && nf.appealedAt?.timestampValue===af.createdAt.timestampValue &&
    af.playerUID?.stringValue===b.uid && nf.message?.stringValue && af.message?.stringValue===nf.message.stringValue &&
    af.statement?.stringValue?.trim().length>=8 && !af.reviewedBy && !af.reporterUID && !af.evidence &&
    staff.body.name===appeal.body.name && staff.body.updateTime===appeal.body.updateTime,
    'The player and moderator must see the same private appeal')
  // Until a different moderator decides, no audit document may exist.
  // A missing, inaccessible or unrelated verdict can never certify success.
  if (outcome==='pending') {
    requireState(audit.status===404 && !af.decidedAt && !af.reply && !nf.withdrawnAt,
      'Unexpected decision data on an unfinished appeal')
    throw Error('An independent, reasoned final decision on this warning is required')
  }
  requireState(audit.status===200, 'Missing private appeal decision audit')
  const vf=audit.body.fields
  requireState(af.reply?.stringValue?.trim().length>=8 &&
    ['upheld','withdrawn'].includes(outcome) && af.decidedAt?.timestampValue &&
    vf.by?.stringValue && ![a.uid,b.uid,reviewer.uid].includes(vf.by.stringValue) &&
    vf.at?.timestampValue===af.decidedAt.timestampValue &&
    (outcome==='withdrawn' ? nf.withdrawnAt?.timestampValue===af.decidedAt.timestampValue : !nf.withdrawnAt),
    'An independent, reasoned final decision on this warning is required')
  await save('native-appeal',{id,outcome,independent:true,reporterDenied:403,playerAuditDenied:403,matchingVersions:true})
  console.log('PASS Independent appeal linked to the private warning and the same verified report')
} else if (mode === 'pending' || mode === 'approved') {
  const scenario = await load('native-scenario')
  const records = await rows('communityHighlights')
  requireState(records.length === 1,'Missing or duplicate upload')
  const doc = records[0], id = doc.name.split('/').at(-1)
  requireState(uuid.test(id) && id === id.toLowerCase(),'Invalid upload identifier')
  matches(doc,{status:mode,ownerUID:a.uid,title:scenario.caption,game:'Rocket League'})
  const original = await readFile('../NEXUS/Features/Discovery/Media/rl-backboard.mp4')
  const metadata = await read('communityHighlights/'+id,b)
  async function getMedia(actor,expected) {
    const response = await fetch('http://127.0.0.1:8787/'+id,{signal:AbortSignal.timeout(15000),redirect:'error',
      headers:{Authorization:'Bearer ' + actor.token}})
    const data = Buffer.from(await response.arrayBuffer())
    requireState(response.status === expected,'Unexpected local media authorization')
    if (expected === 200) {
      requireState(response.headers.get('content-type') === 'video/mp4' && original.equals(data),'Video did not match original bytes')
    } else requireState(!data.length,'Denied response must not include media')
  }
  await getMedia(a,200)
  await getMedia(reviewer,200)
  if (mode === 'pending') {
    requireState(!doc.fields.reviewedBy && !doc.fields.reviewedAt && metadata.status === 403,'Pending clip leaked')
    await getMedia(b,403)
  } else {
    const before = await load('native-pending')
    requireState(before.id === id && before.media === 403 && before.metadata === 403 && before.sha256 === hash(original),
      'Approval must follow the verified denial for the same video')
    matches(doc,{reviewedBy:reviewer.uid})
    requireState(!!doc.fields.reviewedAt?.timestampValue && metadata.status === 200 &&
      metadata.body.updateTime === doc.updateTime, 'Published metadata or reviewer mismatch')
    await getMedia(b,200)
  }
  await save('native-'+mode,{id,status:mode,metadata:metadata.status,media:mode==='pending'?403:200,
    sha256:hash(original),bytes:original.length})
  console.log('PASS Checked original MP4 and independent reader access at stage '+mode)
} else throw Error('Unsupported local operation')
