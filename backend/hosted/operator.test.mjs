import test from 'node:test'
import assert from 'node:assert/strict'
import {project, reviewerHash, applicantHash, coachIdentities, requireOperatorTarget} from './policy.mjs'
import {hostedAccess, scopedStorage, httpsGateway} from './Gateway.mjs'
import {run as squad} from './HostedSquads/worker.mjs'
import {operator} from './HostedCoach/worker.mjs'

test('public source cannot open hosted connections or create an operator', async () => {
  assert.equal(project, 'demo-nexus')
  assert.equal(Boolean(reviewerHash || applicantHash || coachIdentities.length), false)
  const blocked = /OPERATOR_CONFIGURATION_REQUIRED/
  assert.throws(requireOperatorTarget, blocked)
  assert.throws(() => hostedAccess(''), blocked)
  assert.throws(() => scopedStorage({}), blocked)
  assert.throws(() => httpsGateway({}, '', undefined), blocked)
  await assert.rejects(squad('rl-doubles', 1), blocked)
  await assert.rejects(operator(), blocked)
})
