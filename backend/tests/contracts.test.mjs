import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import { before, test } from 'node:test'
import { application, checkEnvironment, decision, erase, list, loungeSuspension, presence, read, report, signIn, submit, user, voiceSignal, write } from './client.mjs'

let player, peer, reviewer
before(async () => {
  checkEnvironment()
  ;[player, peer, reviewer] = await Promise.all([user(), user(), user({ reviewer: true })])
})
const reportPath = () => 'moderationReports/' + randomUUID()
const denied = async p => assert.equal((await p).status, 403)
const ok = async p => { const result = await p; assert.equal(result.status, 200); return result.body }

test('Firebase Auth signs the same account in and rejects an incorrect password', async () => {
  const good = await ok(signIn(player.email, player.password))
  assert.equal(good.localId, player.uid)
  assert.equal((await signIn(player.email, randomUUID())).status, 400)
})
test('reports persist with a server timestamp and a fresh same-user session can read them', async () => {
  const path = reportPath()
  await ok(submit(path, player, report(player.uid)))
  const fresh = await ok(signIn(player.email, player.password))
  const saved = await ok(read(path, { token: fresh.idToken }))
  assert.equal(saved.fields.reason.stringValue, 'Spam')
  assert.ok(saved.fields.createdAt.timestampValue)
  await denied(read(path, peer))
  await denied(read(path))
})
test('report creation rejects impersonation, extra privilege fields and invalid inputs', async () => {
  for (const overrides of [{ reporterUID: peer.uid }, { moderator: true }, { status: 'actioned' },
    { reason: ' \n\t ' }, { evidence: 'x'.repeat(4097) }, { subjectID: '' }, { reason: true }]) {
    await denied(submit(reportPath(), player, { ...report(player.uid), ...overrides }))
  }
  await denied(submit(reportPath(), undefined, report(player.uid)))
  await denied(submit('moderationReports/invalid', player, report(player.uid)))
  await denied(write(reportPath(), player, report(player.uid), { exists: false }))
})
test('only trusted reviewers can list either queue; ordinary users cannot grant roles', async () => {
  for (const collection of ['moderationReports', 'coachApplications']) {
    await ok(list(collection, reviewer))
    await denied(list(collection, peer))
    await denied(list(collection))
  }
  for (const c of ['roles', 'users', 'auditEvents', 'coachDirectory', 'bookings']) {
    await denied(write(c + '/' + player.uid, player, { moderator: true, coach: true }))
  }
})
test('reviewer decisions preserve evidence, reviewer identity and terminal status', async () => {
  for (const status of ['actioned', 'dismissed']) {
    const path = reportPath()
    await ok(submit(path, player, report(player.uid)))
    const original = await ok(read(path, reviewer))
    await denied(decision(path, player, status))
    await denied(decision(path, reviewer, status, { reviewedBy: player.uid }))
    await denied(decision(path, reviewer, status, { evidence: 'altered' }))
    await denied(decision(path, reviewer, status, { reviewNote: ' ' }))
    await ok(decision(path, reviewer, status, {}, original.updateTime))
    const result = await ok(read(path, player))
    assert.equal(result.fields.evidence.stringValue, original.fields.evidence.stringValue)
    assert.equal(result.fields.reviewedBy.stringValue, reviewer.uid)
    assert.equal(result.fields.status.stringValue, status)
    assert.ok(result.fields.reviewedAt.timestampValue)
    await denied(decision(path, reviewer, 'dismissed'))
    await denied(erase(path, reviewer))
  }
})
test('a reviewer cannot adjudicate their own report or their own coach application', async () => {
  const path = reportPath(), coach = 'coachApplications/' + reviewer.uid
  await ok(submit(path, reviewer, report(reviewer.uid)))
  await denied(decision(path, reviewer, 'actioned'))
  await ok(submit(coach, reviewer, application(reviewer.uid)))
  await denied(decision(coach, reviewer, 'approved'))
})
test('a lounge decision binds the moderator, reported UID, timestamps and reserved outcome', async () => {
  const path = reportPath()
  await ok(submit(path, player, { ...report(player.uid), reportedUID: peer.uid }))
  const reserve = (actor, extra = {}) => {
    const fields = { reviewedBy: actor.uid, reviewNote: 'Lounge abuse', ...extra }
    return write(path, actor, fields, { timestamp: 'suspensionRequestedAt', mask: Object.keys(fields) })
  }
  const finish = (status) => write(path, reviewer, { status }, { timestamp: 'reviewedAt', mask: ['status'] })
  await denied(finish('suspended'))
  await denied(reserve(player))
  await denied(reserve(reviewer, { reportedUID: player.uid }))
  await ok(reserve(reviewer))
  await denied(decision(path, reviewer, 'dismissed'))
  await denied(finish('elapsed'))
  const reserved = await ok(read(path, reviewer))
  assert.ok(reserved.fields.suspensionRequestedAt.timestampValue)
  await ok(finish('suspended'))
  await denied(reserve(reviewer))
  const aboutReviewer = reportPath()
  await ok(submit(aboutReviewer, player, { ...report(player.uid), reportedUID: reviewer.uid }))
  await denied(decision(aboutReviewer, reviewer, 'dismissed'))
  const plain = reportPath()
  await ok(submit(plain, player, report(player.uid)))
  await denied(decision(plain, reviewer, 'suspended'))
})
test('concurrent reviewer decisions result in a single stable terminal decision', async () => {
  const path = reportPath()
  await ok(submit(path, player, report(player.uid)))
  const original = await ok(read(path, reviewer))
  const responses = await Promise.all(['actioned', 'dismissed'].map(status =>
    decision(path, reviewer, status, {}, original.updateTime)))
  assert.equal(responses.filter(r => r.status === 200).length, 1)
  assert.ok(responses.every(r => [200, 400, 403, 409, 412].includes(r.status)))
  const current = await ok(read(path, player))
  assert.ok(['actioned', 'dismissed'].includes(current.fields.status.stringValue))
})
test('a warning cannot be finalized without its matching private delivery', async () => {
  const target = await user()
  const path = reportPath()
  await ok(submit(path, player, { ...report(player.uid), reportedUID: target.uid }))
  await denied(decision(path, reviewer, 'warned', { reviewNote: 'Warning issued to the reported player.' }))
  const warning = 'accountWarnings/' + target.uid + '/notices/' + path.split('/')[1]
  await denied(write(warning, reviewer, { message: 'Unlinked notice' }, { timestamp: 'issuedAt' }))
  await denied(write(warning, target, { message: 'Forged notice' }, { timestamp: 'issuedAt' }))
  assert.equal((await ok(read(path, player))).fields.status.stringValue, 'pending')
})
test('permanent enforcement is reserved for trusted execution on an independently reported account', async () => {
  const target = await user()
  const path = reportPath()
  await ok(submit(path, player, { ...report(player.uid), reportedUID: target.uid }))
  await denied(decision(path, peer, 'banRequested'))
  await denied(decision(path, reviewer, 'banned'))
  await denied(write('accountBans/' + target.uid, reviewer, { banned: true }))
  const selfTarget = reportPath()
  await ok(submit(selfTarget, player, { ...report(player.uid), reportedUID: reviewer.uid }))
  await denied(decision(selfTarget, reviewer, 'banRequested'))
  const noTarget = reportPath()
  await ok(submit(noTarget, player, report(player.uid)))
  await denied(decision(noTarget, reviewer, 'banRequested'))
})
test('coach applications use the applicant UID; decisions never mint coach privileges', async () => {
  for (const status of ['approved', 'rejected']) {
    const applicant = await user()
    const path = 'coachApplications/' + applicant.uid
    await denied(submit(path, peer, application(peer.uid)))
    await denied(submit(path, applicant, { ...application(applicant.uid), game: '' }))
    await ok(submit(path, applicant, application(applicant.uid)))
    await denied(read(path, peer))
    await denied(decision(path, applicant, status))
    await denied(decision(path, reviewer, 'actioned'))
    await ok(decision(path, reviewer, status))
    const saved = await ok(read(path, applicant))
    assert.equal(saved.fields.status.stringValue, status)
    await denied(write('coachDirectory/' + applicant.uid, applicant, { published: true }))
  }
})
test('squad rosters allow only self-membership and reject invalid IDs or owner impersonation', async () => {
  const path = 'squadRosters/ow-dive'
  await denied(read(path))
  await denied(list('squadRosters', player))
  await denied(write('squadRosters/unknown', player, { members: [player.uid] }))
  await denied(write(path, player, { members: [peer.uid] }))
  await ok(write(path, player, { members: [player.uid] }))
  await denied(write(path, player, { members: [player.uid, peer.uid] }))
  await denied(write(path, player, { members: [player.uid, player.uid] }))
  await ok(write(path, peer, { members: [player.uid, peer.uid] }))
  await denied(write(path, reviewer, { members: [peer.uid] }))
  await denied(write(path, peer, { members: [peer.uid] }))
  await denied(erase(path, player))
  await ok(write(path, peer, { members: [player.uid] }))
  await ok(write(path, player, { members: [] }))
})
test('highlight reactions belong to the viewer and refer only to playable catalog clips', async () => {
  const collection = 'privateHighlightReactions/' + player.uid + '/clips'
  const path = collection + '/ow-peel'
  await ok(write(path, player, { saved: true }))
  await ok(write(path, player, { liked: false, saved: true }))
  await ok(list(collection, player))
  await denied(list(collection, peer))
  await denied(read(path, reviewer))
  await denied(write(path, peer, { liked: true }))
  await denied(write(path, player, { saved: 'true' }))
  await denied(write(path, player, { saved: true, author: player.uid }))
  await denied(write(collection + '/unknown', player, { saved: true }))
})
test('private preferences accept legacy flags and an optional favourite game for the owner', async () => {
  const path = 'privatePreferences/' + player.uid
  const flags = { personalized: true, discoverable: false, acceptsMessages: true }
  await ok(write(path, player, flags))
  await ok(read(path, player))
  await denied(read(path, peer))
  await denied(write(path, peer, flags))
  await denied(write(path, player, { ...flags, moderator: true }))
  await denied(write(path, player, { ...flags, personalized: 'true' }))
  await ok(write(path, player, { ...flags, favouriteGame: 'Overwatch 2' }))
  assert.equal((await ok(read(path, player))).fields.favouriteGame.stringValue, 'Overwatch 2')
  await denied(write(path, player, { ...flags, favouriteGame: 'Other game' }))
  await denied(write(path, player, { personalized: true, favouriteGame: 'VALORANT' }))
  await ok(write(path, player, flags))
  await denied(erase(path, player))
})
test('Realtime Database authorizes presence in one named lounge and separates it from audio', async () => {
  const room = 'room-' + randomUUID()
  await ok(presence(room, player.uid, player, 'PUT', true))
  assert.deepEqual(await ok(presence(room, null, peer)), { [player.uid]: true })
  assert.equal((await presence(room, null)).status, 401)
  assert.equal((await presence(null, null, player)).status, 401)
  assert.equal((await presence(room, player.uid, peer, 'PUT', true)).status, 401)
  assert.equal((await presence(room, player.uid, player, 'PUT', false)).status, 401)
  assert.equal((await presence('bad room', player.uid, player, 'PUT', true)).status, 401)
  await ok(presence(room, player.uid, player, 'DELETE'))
  assert.equal(await ok(presence(room, null, player)), null)
})

test('an active suspension blocks joins across rooms while another player can join', async () => {
  const suspended = await user()
  const room = 'suspension-' + randomUUID()
  const expiresAt = Date.now() + 60000
  await ok(loungeSuspension(suspended.uid, reviewer, 'PUT', expiresAt))
  assert.equal(await ok(loungeSuspension(suspended.uid, suspended)), expiresAt)
  for (const id of [room, room + '-other']) {
    assert.equal((await presence(id, suspended.uid, suspended, 'PUT', true)).status, 401)
  }
  await ok(presence(room, peer.uid, peer, 'PUT', true))
  assert.deepEqual(await ok(presence(room, null, peer)), { [peer.uid]: true })
})

test('a suspended player can leave and rejoin with the same credentials after expiry', async () => {
  const member = await user()
  const room = 'expiry-' + randomUUID()
  await ok(presence(room, member.uid, member, 'PUT', true))
  const expiresAt = Date.now() + 3000
  await ok(loungeSuspension(member.uid, reviewer, 'PUT', expiresAt))
  await ok(presence(room, member.uid, member, 'DELETE'))
  assert.equal((await presence(room, member.uid, member, 'PUT', true)).status, 401)
  await new Promise(resolve => setTimeout(resolve, Math.max(0, expiresAt - Date.now()) + 100))
  await ok(presence(room, member.uid, member, 'PUT', true))
  assert.deepEqual(await ok(presence(room, null, peer)), { [member.uid]: true })
  assert.equal((await loungeSuspension(member.uid, member)).status, 401)
})

test('only a moderator can set or lift a lounge suspension on another account', async () => {
  const member = await user()
  const room = 'lift-' + randomUUID()
  const expiresAt = Date.now() + 60000
  assert.equal((await loungeSuspension(member.uid, peer, 'PUT', expiresAt)).status, 401)
  assert.equal((await loungeSuspension(reviewer.uid, reviewer, 'PUT', expiresAt)).status, 401)
  await ok(loungeSuspension(member.uid, reviewer, 'PUT', expiresAt))
  assert.equal((await loungeSuspension(member.uid, reviewer, 'PUT', expiresAt - 10000)).status, 401)
  assert.equal(await ok(loungeSuspension(member.uid, reviewer)), expiresAt)
  assert.equal((await loungeSuspension(member.uid, member, 'DELETE')).status, 401)
  assert.equal((await loungeSuspension(member.uid, peer)).status, 401)
  assert.equal((await presence(room, member.uid, member, 'PUT', true)).status, 401)
  await ok(loungeSuspension(member.uid, reviewer, 'DELETE'))
  await ok(presence(room, member.uid, member, 'PUT', true))
})

test('voice setup is private to the joined pair and stops when access changes', async () => {
  const room = 'voice-' + randomUUID()
  const member = await user()
  const friend = await user()
  const packet = { session: randomUUID(), state: 'ready' }
  const send = (actor, data) => voiceSignal(room, member, friend, actor, data)
  const okSignal = async (actor, data) => ok(send(actor, data))
  const deniedSignal = async (actor, data) => assert.equal((await send(actor, data)).status, 401)
  await deniedSignal(member, packet)
  for (const account of [member, friend, peer]) await ok(presence(room, account.uid, account, 'PUT', true))
  await okSignal(member, packet)
  assert.equal((await okSignal(friend)).session, packet.session)
  await deniedSignal(peer)
  await deniedSignal(friend, packet)
  await deniedSignal(member, { ...packet, extra: true })
  await deniedSignal(member, { ...packet, session: randomUUID(), state: 'answer', target: randomUUID(), sdp: 'v=0' })
  await ok(loungeSuspension(member.uid, reviewer, 'PUT', Date.now() + 60000))
  await deniedSignal(friend)
  await deniedSignal(member, packet)
  await okSignal(member, { ...packet, state: 'ended' })
  await ok(loungeSuspension(member.uid, reviewer, 'DELETE'))
  await ok(presence(room, friend.uid, friend, 'DELETE'))
  await deniedSignal(member)
  await deniedSignal(member, packet)
})

test('a public clip can link an ordinary lounge but cannot expose either kind of squad room ID', async () => {
  const draft = { ownerUID:player.uid, title:'Squad highlight', game:'VALORANT', allowComments:true, status:'draft' }
  for (const [room,expected] of [['practice-group',200],['voice-val-retakes',403],['voice-squad-' + randomUUID(),403]]) {
    const response = await submit('communityHighlights/' + randomUUID(), player, { ...draft, lounge:room })
    assert.equal(response.status, expected)
  }
})
