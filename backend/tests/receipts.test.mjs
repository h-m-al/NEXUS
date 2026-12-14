import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import { before, test } from 'node:test'
import { checkEnvironment, erase, list, read, signIn, user, write } from './client.mjs'

let sender, recipient, outsider
before(async () => {
  checkEnvironment()
  ;[sender, recipient, outsider] = await Promise.all([user(), user(), user()])
})

const messagePath = () => 'directMessages/' + randomUUID()
const denied = async p => assert.equal((await p).status, 403)
const ok = async p => { const result = await p; assert.equal(result.status, 200); return result.body }

const sendMessage = (path, from, to, threadID, body = 'Ready for back-post drills?') =>
  write(path, from, { threadID, senderUID: from.uid, recipientUID: to.uid, body }, { timestamp: 'sentAt', exists: false })

const acknowledge = (path, actor, extras = {}, version) => {
  const fields = { readBy: actor.uid, ...extras }
  return write(path, actor, fields, { timestamp: 'readAt', version, mask: Object.keys(fields) })
}

async function acknowledgeIdempotently(path, actor) {
  const current = await ok(read(path, actor))
  if (current.fields.readAt?.timestampValue) return current
  await ok(acknowledge(path, actor, {}, current.updateTime))
  return ok(read(path, actor))
}

test('sender sees no confirmed read receipt before recipient opens the thread', async () => {
  const path = messagePath()
  const threadID = 'thread-' + randomUUID()
  await ok(sendMessage(path, sender, recipient, threadID))
  const saved = await ok(read(path, sender))
  assert.equal(saved.fields.senderUID.stringValue, sender.uid)
  assert.equal(saved.fields.recipientUID.stringValue, recipient.uid)
  assert.equal(saved.fields.threadID.stringValue, threadID)
  assert.ok(saved.fields.sentAt.timestampValue)
  assert.equal(saved.fields.readAt, undefined)
  assert.equal(saved.fields.readBy, undefined)
})

test('recipient opens and acknowledges; sender sees confirmed receipt after reload', async () => {
  const path = messagePath()
  const threadID = 'thread-' + randomUUID()
  await ok(sendMessage(path, sender, recipient, threadID, 'Meet at 7 PM for Rocket League?'))
  const beforeOpen = await ok(read(path, recipient))
  assert.equal(beforeOpen.fields.readAt, undefined)

  await ok(acknowledge(path, recipient, {}, beforeOpen.updateTime))

  const freshSender = await ok(signIn(sender.email, sender.password))
  const reloaded = await ok(read(path, { token: freshSender.idToken }))
  assert.equal(reloaded.fields.readBy.stringValue, recipient.uid)
  assert.ok(reloaded.fields.readAt.timestampValue)
  assert.equal(reloaded.fields.body.stringValue, 'Meet at 7 PM for Rocket League?')
})

test('sender cannot self-acknowledge and nonmember cannot read, list or write receipts', async () => {
  const path = messagePath()
  const threadID = 'thread-' + randomUUID()
  await ok(sendMessage(path, sender, recipient, threadID))

  await denied(acknowledge(path, sender))
  await denied(acknowledge(path, sender, { readBy: recipient.uid }))
  await denied(read(path, outsider))
  await denied(read(path))
  await denied(list('directMessages', outsider))
  await denied(list('directMessages', sender))
  await denied(acknowledge(path, outsider))
  await denied(acknowledge(path, outsider, { readBy: recipient.uid }))
  await denied(acknowledge(path, recipient, { body: 'Edited body' }))
  await denied(acknowledge(path, recipient, { readBy: sender.uid }))
  await denied(erase(path, sender))
  await denied(erase(path, recipient))

  const untouched = await ok(read(path, sender))
  assert.equal(untouched.fields.readAt, undefined)
  assert.equal(untouched.fields.readBy, undefined)
})

test('repeated acknowledgment preserves single receipt and original readAt timestamp', async () => {
  const path = messagePath()
  const threadID = 'thread-' + randomUUID()
  await ok(sendMessage(path, sender, recipient, threadID))

  const first = await acknowledgeIdempotently(path, recipient)
  const originalReadAt = first.fields.readAt.timestampValue
  assert.ok(originalReadAt)

  await denied(acknowledge(path, recipient))

  const second = await acknowledgeIdempotently(path, recipient)
  assert.equal(second.fields.readAt.timestampValue, originalReadAt)
  assert.equal(second.fields.readBy.stringValue, recipient.uid)

  const senderView = await ok(read(path, sender))
  assert.equal(senderView.fields.readAt.timestampValue, originalReadAt)
})
