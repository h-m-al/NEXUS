import assert from 'node:assert/strict'
import { spawn } from 'node:child_process'
import { once } from 'node:events'
import { checkEnvironment, user, signIn } from '../tests/client.mjs'
import { adminRequest, lookupAccount } from './local-authority.mjs'
import { startCoachFulfillmentWorker } from './coach-fulfillment-worker.mjs'

checkEnvironment()
const [applicant, reviewer] = await Promise.all([user(), user({ reviewer: true })])
await adminRequest('http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1/projects/demo-nexus/accounts:update',
  'POST', { localId: applicant.uid, customAttributes: JSON.stringify({ existingTeamFlag: true }) })
const env = { ...process.env, NEXUS_APPLICANT_EMAIL: applicant.email, NEXUS_APPLICANT_PASSWORD: applicant.password,
  NEXUS_REVIEWER_EMAIL: reviewer.email, NEXUS_REVIEWER_PASSWORD: reviewer.password }
const worker = startCoachFulfillmentWorker({ intervalMs: 200 })
try {
  const child = spawn(process.argv[2], { env, stdio: 'inherit', timeout: 60000 })
  const [code] = await once(child, 'exit')
  assert.equal(code, 0, 'Swift coach-approval journey failed')
  const fresh = await signIn(applicant.email, applicant.password)
  const issued = JSON.parse(Buffer.from(fresh.body.idToken.split('.')[1], 'base64url'))
  assert.equal(issued.coach, true)
  assert.equal(issued.existingTeamFlag, true)
  assert.notEqual(issued.moderator, true)
  const previous = JSON.parse((await lookupAccount({ localId: [reviewer.uid] })).customAttributes)
  assert.equal(previous.moderator, true)
  console.log('PASS Fulfillment preserves unrelated claims and reviewer privileges')
} finally { await worker.stop() }
