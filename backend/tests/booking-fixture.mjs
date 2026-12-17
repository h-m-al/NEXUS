import assert from 'node:assert/strict'
import { application, decision, signIn, submit, user } from './client.mjs'
import { fulfillDemoCoach } from '../tools/fulfill-demo-coach.mjs'

export async function verifiedCoach(game = 'Chess') {
  const [coach, reviewer] = await Promise.all([user(), user({ reviewer: true })])
  const path = 'coachApplications/' + coach.uid
  assert.equal((await submit(path, coach, { ...application(coach.uid), game })).status, 200)
  assert.equal((await decision(path, reviewer, 'approved')).status, 200)
  await fulfillDemoCoach(coach.uid)
  coach.token = (await signIn(coach.email, coach.password)).body.idToken
  return coach
}
