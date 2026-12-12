import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import { before, test } from 'node:test'
import { application, checkEnvironment, decision, list, read, signIn, submit, user, write } from './client.mjs'
import { adminRequest, documentsURL } from '../tools/local-authority.mjs'
import { fulfillDemoCoach } from '../tools/fulfill-demo-coach.mjs'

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
