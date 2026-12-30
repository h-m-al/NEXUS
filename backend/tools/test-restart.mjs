import { mkdtemp, mkdir, realpath, rm } from 'node:fs/promises'
import { basename, dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import { spawnSync } from 'node:child_process'
import process from 'node:process'

const backend = resolve(dirname(fileURLToPath(import.meta.url)), '..')
const runtime = resolve(backend, '.runtime')
await mkdir(runtime, { recursive: true })
const realRuntime = await realpath(runtime)
if (realRuntime.toLowerCase() !== runtime.toLowerCase()) throw Error('Unexpected runtime directory')
const scratch = await mkdtemp(join(realRuntime, 'restart-'))
const exportDir = join(scratch, 'snapshot')
const cli = join(backend, 'node_modules', 'firebase-tools', 'lib', 'bin', 'firebase.js')
try {
  for (const phase of ['seed', 'verify']) {
    const saveOrLoad = phase === 'seed' ? '--export-on-exit=' : '--import='
    const args = [cli, 'emulators:exec', '--only', 'auth,firestore,database', '--project', 'demo-nexus',
      // The hub can be up before the database rules are loaded after a cold start.
      saveOrLoad + exportDir, 'node ../scripts/verify_session.mjs ready && node tests/restart-fixture.mjs ' + phase]
    const child = spawnSync(process.execPath, args, { cwd: backend, stdio: 'inherit',
      env: { ...process.env, NEXUS_RESTART_FIXTURE: join(scratch, 'fixture.json'), CI: 'true' } })
    if (child.error) throw child.error
    if (child.status !== 0) throw Error('Emulator ' + phase + ' run failed.')
  }
} finally {
  // Remove only the newly allocated per-run directory below this backend's own ignored runtime root.
  if (dirname(scratch) === realRuntime && basename(scratch).startsWith('restart-')) {
    await rm(scratch, { recursive: true, force: true })
  }
}
