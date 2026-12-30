import { spawnSync } from 'node:child_process'
import { fileURLToPath } from 'node:url'
import { checkEnvironment } from '../tests/client.mjs'
import { verifiedCoach } from '../tests/booking-fixture.mjs'

// Run against an already-started local emulator. Credentials live only in the child process.
checkEnvironment()
const [coach, otherCoach] = await Promise.all([verifiedCoach('VALORANT'), verifiedCoach('Rocket League')])
const credentials = ({ email, password }) => ({ email, password })
const env = {
  ...process.env, GIT_ALLOW_PROTOCOL: 'file',
  NEXUS_PRACTICE_FIXTURE: JSON.stringify({ coach: credentials(coach), otherCoach: credentials(otherCoach) })
}
const args = ['test', '--disable-automatic-resolution', '--disable-dependency-cache', '--manifest-cache', 'none',
  '--cache-path', '.build/cache', '--config-path', '.build/config', '--security-path', '.build/security',
  '--filter', 'ConnectedPracticeSessionTests']
if (process.platform === 'win32') args.push('--build-system', 'native', '-j', '4')
const result = spawnSync('swift', args, { cwd: fileURLToPath(new URL('../../', import.meta.url)), env, stdio: 'inherit' })
if (result.error) throw result.error
process.exitCode = result.status ?? 1
