import { spawn } from 'node:child_process'
import { fileURLToPath } from 'node:url'

const scripts = process.argv.slice(2)
const allowed = new Set(['sync-squad-lounges.mjs', 'process-account-bans.mjs', 'coach-fulfillment-worker.mjs', '../media/highlight-gateway.mjs'])
if (!scripts.length || scripts.some(script => !allowed.has(script))) throw Error('Select a supported local NEXUS worker.')

let stopping = false
const children = scripts.map(script => spawn(process.execPath, [fileURLToPath(new URL(script, import.meta.url))], {
  stdio: 'inherit', windowsHide: true
}))
function stop(code) {
  if (stopping) return
  stopping = true
  process.exitCode = code
  for (const child of children) if (child.exitCode === null) child.kill()
}
for (const child of children) {
  child.once('error', () => stop(1))
  child.once('exit', code => { if (!stopping) stop(code ?? 1) })
}
process.once('SIGINT', () => stop(0))
process.once('SIGTERM', () => stop(0))
