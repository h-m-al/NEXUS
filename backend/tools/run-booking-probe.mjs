import { randomUUID } from 'node:crypto'
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { checkEnvironment, user, write } from '../tests/client.mjs'
import { verifiedCoach } from '../tests/booking-fixture.mjs'

checkEnvironment()
const [coach, player, other] = await Promise.all([verifiedCoach(), user(), verifiedCoach()])
// Seed one historical confirmed session because the local server clock is real.
const historical = randomUUID()
const startEpoch = Math.floor(Date.now() / 900000) * 900 - 7200
const past = await write('bookings/' + historical, { token: 'owner' }, {
  requestID: historical, coachUID: coach.uid, playerUID: player.uid, slotID: String(startEpoch),
  startEpoch, minutes: 45, focus: 'Past training', status: 'confirmed'
}, { exists: false, timestamp: 'createdAt' })
assert.equal(past.status, 200)
const env = { ...process.env, NEXUS_HISTORICAL_BOOKING: historical, NEXUS_OTHER_UID: other.uid }
for (const [role, actor] of Object.entries({ coach, player, other })) {
  env['NEXUS_' + role.toUpperCase() + '_EMAIL'] = actor.email
  env['NEXUS_' + role.toUpperCase() + '_PASSWORD'] = actor.password
}
const result = spawnSync(process.argv[2], { env, stdio: 'inherit', timeout: 90000 })
if (result.error) throw result.error
process.exitCode = result.status ?? 1
