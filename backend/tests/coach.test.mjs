import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import { before, test } from 'node:test'
import { application, checkEnvironment, decision, list, read, signIn, submit, user, write } from './client.mjs'
import { adminRequest, documentsURL } from '../tools/local-authority.mjs'
import { fulfillDemoCoach } from '../tools/fulfill-demo-coach.mjs'
import { syncAccountBans } from '../tools/process-account-bans.mjs'
import { fulfillApprovedCoaches } from '../tools/coach-fulfillment-worker.mjs'
import { verifiedCoach } from './booking-fixture.mjs'
import { updateCoachProgress } from '../tools/coach-progress.mjs'
import { grantDemoReviewer } from '../tools/grant-demo-reviewer.mjs'

let reviewer
before(async () => { checkEnvironment(); reviewer = await user({ reviewer: true }) })
const claims = token => JSON.parse(Buffer.from(token.split('.')[1], 'base64url').toString('utf8'))
const fresh = async actor => {
  const auth = await signIn(actor.email, actor.password)
  assert.equal(auth.status, 200)
  return { uid: actor.uid, token: auth.body.idToken }
}

test('fulfillment rejects unregistered, missing, pending and rejected applications without issuing a coach role', async () => {
  const actor = await user()
  await assert.rejects(fulfillDemoCoach('../invalid'), /exact Firebase UID/)
  await assert.rejects(fulfillDemoCoach(randomUUID()), /Register|HTTP/)
  await assert.rejects(fulfillDemoCoach(actor.uid), /missing/)
  const path = 'coachApplications/' + actor.uid
  assert.equal((await submit(path, actor, application(actor.uid))).status, 200)
  await assert.rejects(fulfillDemoCoach(actor.uid), /approved/)
  assert.equal((await decision(path, reviewer, 'rejected')).status, 200)
  await assert.rejects(fulfillDemoCoach(actor.uid), /approved/)
  assert.notEqual(claims((await fresh(actor)).token).coach, true)
  await assert.rejects(adminRequest(documentsURL + '/coachDirectory/' + actor.uid, 'GET'), /404/)
})
test('a mismatched applicant UID or own-review fixture never authorizes fulfillment', async () => {
  const actor = await user()
  const path = 'coachApplications/' + actor.uid
  const admin = { token: 'owner' }
  for (const [applicant, reviewerID] of [[reviewer.uid, reviewer.uid], [actor.uid, actor.uid]]) {
    const fields = { ...application(applicant), status: 'approved', reviewedBy: reviewerID }
    assert.equal((await write(path, admin, fields, { timestamp: 'reviewedAt' })).status, 200)
    await assert.rejects(fulfillDemoCoach(actor.uid), /approved/)
  }
  assert.notEqual(claims((await fresh(actor)).token).coach, true)
})
test('trusted approval fulfillment publishes only public fields and issues coach without moderator after a fresh sign-in', async () => {
  const actor = await user(), viewer = await user()
  const source = 'coachApplications/' + actor.uid, target = 'coachDirectory/' + actor.uid
  await adminRequest('http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1/projects/demo-nexus/accounts:update',
    'POST', { localId: actor.uid, customAttributes: JSON.stringify({ existingTeamFlag: true }) })
  assert.equal((await write(target, actor, { published: true })).status, 403)
  assert.equal((await submit(source, actor, application(actor.uid))).status, 200)
  assert.equal((await decision(source, reviewer, 'approved')).status, 200)
  await Promise.all([fulfillDemoCoach(actor.uid), fulfillDemoCoach(actor.uid)])
  await fulfillDemoCoach(actor.uid)
  await fulfillDemoCoach(actor.uid)
  assert.notEqual(claims(actor.token).coach, true)
  const coach = await fresh(actor)
  assert.equal(claims(coach.token).coach, true)
  assert.equal(claims(coach.token).existingTeamFlag, true)
  assert.notEqual(claims(coach.token).moderator, true)
  assert.equal((await list('moderationReports', coach)).status, 403)
  assert.equal((await write(target, coach, { published: false })).status, 403)
  const listing = await read(target, viewer)
  assert.equal(listing.status, 200)
  assert.deepEqual(listing.body.fields, { displayName: { stringValue: 'Demo coach' }, game: { stringValue: 'Chess' },
    published: { booleanValue: true } })
  assert.equal((await read(target)).status, 403)
  // Simulate partial state across services: a published listing exists but its claim has not been applied.
  await adminRequest('http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1/projects/demo-nexus/accounts:update',
    'POST', { localId: actor.uid, customAttributes: JSON.stringify({ existingTeamFlag: true }) })
  assert.notEqual(claims((await fresh(actor)).token).coach, true)
  await fulfillDemoCoach(actor.uid)
  assert.equal(claims((await fresh(actor)).token).coach, true)
})

test('automatic worker keeps concurrent reviewer grants, ignores pending applications and records successful delivery once', async () => {
  const approved = await user(), pending = await user()
  const source = 'coachApplications/' + approved.uid
  assert.equal((await submit(source, approved, application(approved.uid))).status, 200)
  assert.equal((await submit('coachApplications/' + pending.uid, pending, application(pending.uid))).status, 200)
  assert.equal((await decision(source, reviewer, 'approved')).status, 200)
  await Promise.all([fulfillApprovedCoaches(), grantDemoReviewer(approved.email)])
  const issued = claims((await fresh(approved)).token)
  assert.equal(issued.coach, true)
  assert.equal(issued.moderator, true)
  assert.notEqual(claims((await fresh(pending)).token).coach, true)
  const after = await read(source, approved)
  assert.ok(after.body.fields.coachGrantedAt.timestampValue)
  const listing = await read('coachDirectory/' + approved.uid, approved)
  await fulfillApprovedCoaches()
  assert.equal((await read('coachDirectory/' + approved.uid, approved)).body.updateTime, listing.body.updateTime)
  assert.equal((await read(source, approved)).body.updateTime, after.body.updateTime)
})

test('completed-session feedback is private while verified coach achievements expose only aggregate evidence', async () => {
  const coach = await verifiedCoach(), player = await user(), observer = await user()
  const summary = 'coachDirectory/' + coach.uid + '/achievements/summary'
  const approve = (actor, id, status) => write('bookings/' + id, actor, { status }, { mask: ['status'], timestamp: 'updatedAt' })
  const rate = (actor, id, rating) => write('bookings/' + id, actor, { rating, feedback: 'Private tactical note.' },
    { mask: ['rating', 'feedback'], timestamp: 'ratedAt' })
  const startEpoch = Math.floor(Date.now() / 900000) * 900 - 40000
  for (const [i, rating] of [5, 4, 5].entries()) {
    const id = randomUUID(), path = 'bookings/' + id
    assert.equal((await write(path, { token: 'owner' }, { requestID: id, playerUID: player.uid, coachUID: coach.uid,
      startEpoch: startEpoch - i * 7200, slotID: String(startEpoch - i * 7200), minutes: 60,
      status: 'confirmed', focus: 'Private replay' }, { timestamp: 'createdAt', exists: false })).status, 200)
    assert.equal((await rate(player, id, rating)).status, 403)
    assert.equal((await approve(coach, id, 'completed')).status, 200)
    assert.equal((await rate(observer, id, rating)).status, 403)
    assert.equal((await rate(coach, id, rating)).status, 403)
    assert.equal((await rate(player, id, 6)).status, 403)
    assert.equal((await rate(player, id, rating)).status, 200)
    assert.equal((await rate(player, id, 1)).status, 403)
    assert.equal((await read(path, observer)).status, 403)
    assert.equal((await read(path, coach)).body.fields.feedback.stringValue, 'Private tactical note.')
  }
  assert.equal((await write(summary, coach, { completed: 100 })).status, 403)
  await updateCoachProgress()
  const result = await read(summary, observer)
  assert.equal(result.status, 200)
  assert.deepEqual(Object.fromEntries(Object.entries(result.body.fields).map(([key, value]) => [key, Number(value.integerValue)])),
    { completed: 3, minutes: 180, reviews: 3, stars: 14, recommended: 3 })
  await updateCoachProgress()
  assert.equal((await read(summary, observer)).body.updateTime, result.body.updateTime)
  assert.equal((await read(summary)).status, 403)
})

test('a permanent decision retires the coach listing and prevents a new grant', async () => {
  const [coach, reporter, moderator] = await Promise.all([verifiedCoach(), user(), user({ reviewer:true })])
  const listing = 'coachDirectory/' + coach.uid
  assert.equal((await read(listing, reporter)).status, 200)
  const path = 'moderationReports/' + randomUUID()
  assert.equal((await submit(path, reporter, { reporterUID:reporter.uid, reportedUID:coach.uid,
    subjectID:'player-profile', reason:'Demo decision', evidence:'Reviewed by a separate account', status:'pending' })).status, 200)
  assert.equal((await decision(path, moderator, 'banRequested')).status, 200)
  await syncAccountBans()
  assert.equal((await read(path, reporter)).body.fields.status.stringValue, 'banned')
  assert.equal((await read(listing, reporter)).status, 403)
  await assert.rejects(fulfillDemoCoach(coach.uid), /disabled|unavailable/)
})

test('the same ordered plan survives completion, stays private and cannot be rewritten', async () => {
  const coach=await verifiedCoach(), player=await user(), outsider=await user()
  const id=randomUUID(), booking='bookings/'+id, path=booking+'/practicePlans/assigned'
  // Seed only the elapsed reservation as test data. All plan reads and writes,
  // and the actual completion transition, use ordinary authenticated clients.
  const startEpoch=(Math.floor(Date.now()/900000)-8)*900
  assert.equal((await write(booking,{token:'owner'},{requestID:id,playerUID:player.uid,
    coachUID:coach.uid,startEpoch,slotID:String(startEpoch),minutes:30,
    status:'confirmed',focus:'Fixture for plan retention'},{timestamp:'createdAt',exists:false})).status,200)
  const plan={title:'Team rotation',game:'VALORANT',objective:'Review positioning',
    steps:['Hold the entry.','Call the rotation.'],debrief:'Discuss the timing.'}
  assert.equal((await write(path,coach,plan,{exists:false})).status,200)
  const snapshot=await read(path,player)
  assert.equal(snapshot.status,200)
  assert.deepEqual(snapshot.body.fields.steps.arrayValue.values.map(v=>v.stringValue),plan.steps)
  assert.equal((await read(path,outsider)).status,403)
  const finish=actor=>write(booking,actor,{status:'completed'},{mask:['status'],timestamp:'updatedAt'})
  assert.equal((await finish(player)).status,403)
  assert.equal((await finish(coach)).status,200)
  assert.equal((await read(booking,player)).body.fields.status.stringValue,'completed')
  assert.equal((await write(path,coach,{...plan,steps:['Changed after completion.']},{exists:true})).status,403)
  for(const actor of [player,coach]){
    const result=await read(path,actor)
    assert.equal(result.status,200)
    assert.deepEqual(result.body.fields,snapshot.body.fields)
    assert.equal(result.body.updateTime,snapshot.body.updateTime)
  }
  assert.equal((await read(path,outsider)).status,403)
})

test('temporary account restriction clears the waitlist without disabling a coach or skipping the next player',async()=>{
  const [target,reporter,member,next,moderator]=await Promise.all([verifiedCoach(),user(),user(),user(),user({reviewer:true})])
  const roster='squadRosters/rl-doubles'
  const members=[reporter.uid,member.uid]
  const expectOK=async op=>assert.equal((await op).status,200)
  await expectOK(write(roster,reporter,{members:[reporter.uid]}))
  await expectOK(write(roster,member,{members}))
  await expectOK(write(roster,target,{members,waiting:[target.uid]}))
  await expectOK(write(roster,next,{members,waiting:[target.uid,next.uid]}))
  const path='moderationReports/'+randomUUID()
  await expectOK(submit(path,reporter,{reporterUID:reporter.uid,reportedUID:target.uid,
    subjectID:'player-profile',reason:'Demo decision',evidence:'Fictional queue test',status:'pending'}))
  await expectOK(decision(path,moderator,'accountSuspensionRequested',{playerReason:'Harassment'}))
  await syncAccountBans()
  assert.equal((await read(path,reporter)).body.fields.status.stringValue,'accountSuspended')
  const result=(await read(roster,reporter)).body.fields
  assert.deepEqual(result.members.arrayValue.values.map(v=>v.stringValue),members)
  assert.deepEqual(result.waiting.arrayValue.values.map(v=>v.stringValue),[next.uid])
  await expectOK(read('coachDirectory/'+target.uid,reporter))
  assert.ok([401,403].includes((await write(roster,target,{members,waiting:[next.uid,target.uid]})).status))
  await expectOK(write(roster,reporter,{members:[member.uid,next.uid],waiting:[]}))
  await expectOK(write(roster,member,{members:[next.uid],waiting:[]}))
  await expectOK(write(roster,next,{members:[],waiting:[]}))
})
