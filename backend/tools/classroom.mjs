// External classroom setup, for demo-nexus and loopback emulators only.
// No project dependency beyond the existing seed tools and Node 22+.
import { randomBytes } from 'node:crypto'
import { spawn } from 'node:child_process'
import { dirname, join, relative, isAbsolute, sep, resolve, basename } from 'node:path'
import { tmpdir } from 'node:os'
import { fileURLToPath, pathToFileURL } from 'node:url'
import { lstat, open, realpath, readFile, mkdtemp, rm, writeFile } from 'node:fs/promises'
import { ensureDemoAccounts } from './demo-accounts.mjs'

const project = fileURLToPath(new URL('../../', import.meta.url))
const backend = fileURLToPath(new URL('../', import.meta.url))
const roles = {player:'Player',teammate:'Teammate',coach:'Coach',moderator:'Admin'}
const hosts = { FIREBASE_AUTH_EMULATOR_HOST:'127.0.0.1:9099', FIRESTORE_EMULATOR_HOST:'127.0.0.1:8080',
  FIREBASE_DATABASE_EMULATOR_HOST:'127.0.0.1:9000' }
class UsageError extends Error {}
function must(ok, msg) { if (!ok) throw new UsageError(msg) }
export function scope(env) {
  for (const [key,val] of Object.entries(hosts)) {
    must(env[key] === undefined || env[key] === val, 'Use the standard loopback emulator addresses.')
  }
  for (const key of ['GCLOUD_PROJECT','GOOGLE_CLOUD_PROJECT','NEXUS_FIREBASE_PROJECT_ID','FIREBASE_PROJECT_ID']) {
    must(!env[key] || env[key]==='demo-nexus', 'Use a shell dedicated to the demo-nexus emulators.')
  }
  must(!env.GOOGLE_APPLICATION_CREDENTIALS && !env.NEXUS_DEMO_ACCOUNTS_FILE,
    'Use a clean terminal without cloud credentials or a preset account fixture.')
}
function unique() { return randomBytes(10).toString('hex') }
export function generate() {
  const tag=unique().slice(0,12)
  const lines=Object.entries(roles).map(([key,name]) =>
    [name, 'nx-'+tag+'-'+key+'@example.test', 'N7'+randomBytes(15).toString('base64url')].join(' | '))
  return ['NEXUS classroom accounts (local emulators only)',...lines,''].join('\n')
}
export function parse(section) {
  const lines=section.split(/\r?\n/).map(s=>s.trim())
  const marker='NEXUS classroom accounts (local emulators only)'
  const i=lines.indexOf(marker)
  const msg='Check the one original classroom account block in the private text file.'
  must(i>=0 && lines.lastIndexOf(marker)===i,msg)
  let tag
  const accounts={}
  for (const [j,[key,label]] of Object.entries(roles).entries()) {
    const parts=lines[i+1+j]?.split('|').map(s=>s.trim()) ?? []
    const [name, email, password]=parts
    must(parts.length===3 && label===name && /^nx-[a-f0-9]{12}-(player|teammate|coach|moderator)@example\.test$/.test(email)
      && /^N7[-_A-Za-z0-9]{20}$/.test(password),msg)
    tag ??= email.slice(3,15)
    must(email==='nx-'+tag+'-'+key+'@example.test',msg)
    accounts[key]={email,password}
  }
  must(new Set(Object.values(accounts).map(r=>r.password)).size===4,msg)
  return accounts
}
async function outside(filename) {
  must(typeof filename==='string' && filename.trim() && !/^[\\/]{2}|^[a-z]+:\/\//i.test(filename),
    'Provide a local private text file outside the source directory.')
  const path=resolve(filename)
  const parent=await realpath(dirname(path))
  const actual=join(parent,basename(path))
  const rel=relative(await realpath(project),actual)
  must(rel.startsWith('..'+sep)||isAbsolute(rel),'Keep the file outside the project.')
  for(let at=parent; ; at=dirname(at)){
    try { await lstat(join(at,'.git')); throw new UsageError('Keep the text file outside any Git working tree.') }
    catch(e){ if(e.code!=='ENOENT') throw e }
    if(dirname(at)===at) break
  }
  return actual
}
async function writePrivate(filename) {
  const out=await open(await outside(filename),'wx',0o600)
  try { await out.writeFile(generate(),'utf8'); await out.sync() } finally { await out.close() }
  console.log('Created one new private account block. Keep it unchanged in item 7 of the private README.txt.')
}
async function seed(filename) {
  scope(process.env)
  must(process.env.NODE_USE_ENV_PROXY !== '1' && !process.execArgv.includes('--use-env-proxy') &&
    !/(^|\s)--use-env-proxy(\s|$)/.test(process.env.NODE_OPTIONS ?? ''),
    'Use a clean terminal with direct loopback access to all local emulators.')
  const name=await outside(filename)
  const st=await lstat(name)
  must(st.isFile() && st.size<=128*1024 && st.size>0,'Use a small regular private text file.')
  const accounts=parse(await readFile(name,'utf8'))
  const source=await readFile(new URL('./seed-demo-journeys.mjs',import.meta.url),'utf8')
  must(source.includes('demo-accounts.json') && source.includes('127.0.0.1:9099') &&
    source.includes('checkEnvironment()') && /flag\s*:\s*['"]wx['"]/.test(source),
    'Check compatibility with the seed script before importing accounts.')
  const tmp=await mkdtemp(join(tmpdir(),'nexus-class-'))
  const fixture=join(tmp,'accounts.json')
  const directory=new URL('../.runtime/',import.meta.url)
  const file=new URL('demo-accounts.json',directory)
  try {
    await writeFile(fixture,JSON.stringify(accounts),{flag:'wx',mode:0o600})
    Object.assign(process.env,hosts,{NEXUS_DEMO_ACCOUNTS_FILE:fixture})
    try { await ensureDemoAccounts({directory,file,roles:Object.keys(roles)}) }
    catch { throw new UsageError('Check permissions and existing demo identities. Use the matching private README or a fresh project folder. No reset was performed.') }
    // The original seed detects its existing file, signs in and uses the established local grant logic.
    const result=await new Promise((done,reject)=>{
      const child=spawn(process.execPath,['tools/seed-demo-journeys.mjs'],
        {cwd:backend,env:process.env,windowsHide:true,stdio:'ignore',timeout:120000})
      child.once('error',reject)
      child.once('close',done)
    })
    must(result===0,'Local seed failed. Check npm start, the selected rules and worker output. Retry using the same private file.')
    await ensureDemoAccounts({directory,file,roles:Object.keys(roles)})
    console.log('Local demo accounts provisioned. Verify sign-in and role isolation with node tools/verify-class-journey.mjs.')
  } finally { delete process.env.NEXUS_DEMO_ACCOUNTS_FILE; await rm(tmp,{force:true,recursive:true}) }
}
if (process.argv[1] && pathToFileURL(process.argv[1]).href===import.meta.url) {
  try {
    const [action,path,...more]=process.argv.slice(2)
    must(['create','seed'].includes(action) && path && !more.length,
      'Use node tools/classroom.mjs create <private-file> or node tools/classroom.mjs seed <private-README>.')
    if (action==='create') await writePrivate(path)
    else await seed(path)
  } catch(e) {
    process.exitCode=1
    console.error(e instanceof UsageError ? e.message : e.code==='EEXIST' ?
      'An account file already exists. It has not been replaced.' :
      'Setup did not finish. Check the private file, available storage, local permissions and emulator configuration.')
  }
}
