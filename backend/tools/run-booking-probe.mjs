import { spawnSync } from 'node:child_process'
import { checkEnvironment, user } from '../tests/client.mjs'
import { verifiedCoach } from '../tests/booking-fixture.mjs'

checkEnvironment()
const [coach, player, other] = await Promise.all([verifiedCoach(), user(), user()])
const env = { ...process.env }
for (const [role, actor] of Object.entries({ coach, player, other })) {
  env['NEXUS_' + role.toUpperCase() + '_EMAIL'] = actor.email
  env['NEXUS_' + role.toUpperCase() + '_PASSWORD'] = actor.password
}
const result = spawnSync(process.argv[2], { env, stdio: 'inherit', timeout: 90000 })
if (result.error) throw result.error
process.exitCode = result.status ?? 1
