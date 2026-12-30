import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import test from 'node:test'
import { grantDemoReviewer } from '../tools/grant-demo-reviewer.mjs'
import { checkEnvironment, list, signIn, user } from './client.mjs'

test('emulator-only reviewer setup is idempotent and the app requires a fresh sign-in', async () => {
  checkEnvironment()
  const actor = await user()
  assert.equal((await list('moderationReports', actor)).status, 403)
  await grantDemoReviewer(actor.email)
  await grantDemoReviewer(actor.email)
  assert.equal((await list('moderationReports', actor)).status, 403)
  const fresh = await signIn(actor.email, actor.password)
  assert.equal((await list('moderationReports', { token: fresh.body.idToken })).status, 200)
  await assert.rejects(grantDemoReviewer(randomUUID() + '@example.test'), /first|HTTP/)
  await assert.rejects(grantDemoReviewer('invalid'), /existing/)
})
