import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import { readFile, writeFile } from 'node:fs/promises'
import { checkEnvironment, user, signIn, report, submit, decision, read, presence } from './client.mjs'

checkEnvironment()
const file = process.env.NEXUS_RESTART_FIXTURE
assert.ok(file, 'Run through npm run test:restart')
if (process.argv[2] === 'seed') {
  const owner = await user(), reviewer = await user({ reviewer: true })
  const path = 'moderationReports/' + randomUUID(), room = 'persistence-' + randomUUID()
  assert.equal((await submit(path, owner, report(owner.uid))).status, 200)
  assert.equal((await decision(path, reviewer, 'actioned')).status, 200)
  assert.equal((await presence(room, owner.uid, owner, 'PUT', true)).status, 200)
  const fixture = { email: owner.email, password: owner.password, uid: owner.uid, reviewer: reviewer.uid, path, room }
  await writeFile(file, JSON.stringify(fixture), { flag: 'wx', mode: 0o600 })
  console.log('Created disposable Auth, Firestore and Realtime Database test data.')
} else if (process.argv[2] === 'verify') {
  const fixture = JSON.parse(await readFile(file, 'utf8'))
  const auth = await signIn(fixture.email, fixture.password)
  assert.equal(auth.status, 200)
  assert.equal(auth.body.localId, fixture.uid)
  const actor = { uid: fixture.uid, token: auth.body.idToken }
  const result = await read(fixture.path, actor)
  assert.equal(result.status, 200)
  assert.equal(result.body.fields.status.stringValue, 'actioned')
  assert.equal(result.body.fields.reviewedBy.stringValue, fixture.reviewer)
  assert.ok(result.body.fields.createdAt.timestampValue)
  assert.ok(result.body.fields.reviewedAt.timestampValue)
  const room = await presence(fixture.room, null, actor)
  assert.equal(room.status, 200)
  assert.deepEqual(room.body, { [fixture.uid]: true })
  console.log('Cold restoration passed for a fresh sign-in, a terminal review and lounge presence.')
} else throw Error('Expected seed or verify.')
