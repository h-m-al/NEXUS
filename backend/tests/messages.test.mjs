import assert from 'node:assert/strict'
import test from 'node:test'
import { randomUUID } from 'node:crypto'
import { checkEnvironment, user, write, read, erase, list, submit, report } from './client.mjs'

const inbox = actor => write('mailboxes/' + actor.uid, actor, { active: true })
const send = (path, actor, to, extra = {}) => write(path, actor,
  { senderUID: actor.uid, recipientUID: to.uid, body: 'Practice at six?', ...extra }, { timestamp: 'sentAt', exists: false })
const receipt = (path, actor) => write(path, actor, {}, { mask: [], timestamp: 'readAt' })

test('Only enrolled private participants can send, read and acknowledge message contents', async () => {
  checkEnvironment()
  const [a, b, outsider] = await Promise.all([user(), user(), user()])
  const path = 'directMessages/' + randomUUID()
  const fresh = () => 'directMessages/' + randomUUID()
  assert.equal((await inbox(a)).status, 200)
  assert.equal((await send(path, a, b)).status, 403)
  assert.equal((await inbox(b)).status, 200)
  assert.equal((await write('mailboxes/' + b.uid, outsider, { active: true })).status, 403)
  assert.equal((await send(fresh(), a, b, { senderUID: outsider.uid })).status, 403)
  assert.equal((await send(fresh(), outsider, b)).status, 403)
  assert.equal((await send(fresh(), a, a)).status, 403)
  assert.equal((await send(fresh(), a, b, { readAt: 'forged receipt' })).status, 403)
  assert.equal((await send(path, a, b)).status, 200)
  for (const actor of [a, b]) assert.equal((await read(path, actor)).body.fields.readAt, undefined)
  for (const actor of [undefined, outsider]) assert.equal((await read(path, actor)).status, 403)
  assert.equal((await list('directMessages', outsider)).status, 403)
  for (const actor of [a, outsider, undefined]) assert.equal((await receipt(path, actor)).status, 403)
  for (const actor of [a, b]) {
    assert.equal((await write(path, actor, { body: 'Changed' }, { mask: ['body'] })).status, 403)
    assert.equal((await erase(path, actor)).status, 403)
  }
  assert.equal((await receipt(path, b)).status, 200)
  const originalStamp = (await read(path, a)).body.fields.readAt.timestampValue
  assert.ok(originalStamp)
  assert.equal((await receipt(path, b)).status, 403)
  for (const participant of [a, b]) {
    assert.equal((await read(path, participant)).body.fields.readAt.timestampValue, originalStamp)
  }
  assert.equal((await read(path, outsider)).status, 403)
})

test('Either participant can block delivery and receipts, and recipient preferences govern new messages', async () => {
  checkEnvironment()
  const [a, b] = await Promise.all([user(), user()])
  await Promise.all([inbox(a), inbox(b)])
  const first = 'directMessages/' + randomUUID()
  const newPath = () => 'directMessages/' + randomUUID()
  assert.equal((await send(first, a, b)).status, 200)
  for (const [owner, peer] of [[a, b], [b, a]]) {
    const block = 'mailboxes/' + owner.uid + '/blocked/' + peer.uid
    assert.equal((await write(block, peer, { blocked: true })).status, 403)
    assert.equal((await write(block, owner, { blocked: true })).status, 200)
    assert.equal((await read(block, peer)).status, 403)
    assert.equal((await send(newPath(), a, b)).status, 403)
    assert.equal((await send(newPath(), b, a)).status, 403)
    assert.equal((await receipt(first, b)).status, 403)
    assert.equal((await erase(block, owner)).status, 200)
  }
  const prefs = acceptsMessages => write('privatePreferences/' + b.uid, b,
    { acceptsMessages, discoverable: false, personalized: false })
  assert.equal((await prefs(false)).status, 200)
  assert.equal((await send(newPath(), a, b)).status, 403)
  assert.equal((await prefs(true)).status, 200)
  assert.equal((await send(newPath(), a, b)).status, 200)
  assert.equal((await receipt(first, b)).status, 200)
})

test('Message reports verify the recipient, the sender and the original text', async () => {
  checkEnvironment()
  const [sender, recipient, bystander] = await Promise.all([user(), user(), user()])
  await Promise.all([inbox(sender), inbox(recipient)])
  const id = randomUUID()
  const evidence = 'Practice at six?'
  assert.equal((await send('directMessages/' + id, sender, recipient)).status, 200)
  const flag = (actor, extra = {}) => submit('moderationReports/' + randomUUID(), actor, {
    ...report(actor.uid), subjectID: 'dm-' + id, reportedUID: sender.uid, evidence, ...extra
  })
  assert.equal((await flag(recipient, { reportedUID: bystander.uid })).status, 403)
  assert.equal((await flag(recipient, { evidence: 'Different text' })).status, 403)
  assert.equal((await flag(bystander)).status, 403)
  assert.equal((await flag(recipient)).status, 200)
})
