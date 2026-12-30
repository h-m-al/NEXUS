// One local command for the classroom. All endpoints and scripts are fixed.
// "verify" adds synthetic records and exits. "start" leaves a clean seeded backend running.
import { spawn } from 'node:child_process'
import { createServer } from 'node:net'
import { readFile, lstat } from 'node:fs/promises'
import { fileURLToPath } from 'node:url'
import { resolve } from 'node:path'
import { setTimeout as sleep } from 'node:timers/promises'
import { scope, parse } from './classroom.mjs'

const backend=fileURLToPath(new URL('../',import.meta.url))
const host='127.0.0.1'
const ports={auth:9099,firestore:8080,database:9000}
function requireLocal(ok,reason){ if(!ok) throw new LocalError(reason) }
class LocalError extends Error {}
function free(port){
  return new Promise((resolve,reject)=>{
    const s=createServer()
    s.once('error',()=>reject(new LocalError('Local port '+port+' is in use. No service has been stopped.')))
    s.listen({host,port,exclusive:true},()=>s.close(resolve))
  })
}
function launch(args, env=process.env, stdio='inherit'){
  const child=spawn(process.execPath,args,{cwd:backend,env,stdio,windowsHide:true})
  const exit=new Promise(done=>{
    child.once('error',()=>done(1))
    child.once('close',code=>done(code ?? 1))
  })
  return { child, exit }
}
async function outer(action,filename){
  requireLocal(['verify','start'].includes(action) && filename && process.argv.length===4,
    'Use node tools/class-stack.mjs verify|start "path to private README.txt".')
  requireLocal(!/^([a-z]+:\/\/|[\\/]{2})/i.test(filename),'Use a private local file.')
  const absolute=resolve(filename)
  const st=await lstat(absolute)
  requireLocal(st.isFile() && st.size>0 && st.size<=131072,'Provide a small regular file with the classroom account block.')
  parse(await readFile(absolute,'utf8'))
  const config=JSON.parse(await readFile(new URL('../firebase.json',import.meta.url),'utf8'))
  for(const [name,port] of Object.entries(ports)){
    const settings=config.emulators?.[name]
    requireLocal(settings?.host===host && settings?.port===port,'Check local emulator settings for '+name+'.')
  }
  for(const port of [...Object.values(ports),8787]) await free(port)
  const cli='node_modules/firebase-tools/lib/bin/firebase.js'
  requireLocal((await lstat(resolve(backend,cli))).isFile(),'Install the locked backend packages first.')
  const env={...process.env, NEXUS_CLASS_PATH:absolute, NEXUS_CLASS_ACTION:action,
    FIREBASE_CLI_DISABLE_USAGE:'1',FIREBASE_CLI_DISABLE_UPDATE_CHECK:'1',NO_UPDATE_NOTIFIER:'1'}
  // A fixed shell command, independent of every input including paths with spaces.
  const {exit}=launch([cli,'emulators:exec','--only','auth,firestore,database',
    '--project','demo-nexus','node tools/class-stack.mjs inside'],env)
  return exit
}
async function inside(){
  for(const [name,port] of Object.entries(ports)){
    const key=name==='firestore'?'FIRESTORE_EMULATOR_HOST':'FIREBASE_'+name.toUpperCase()+'_EMULATOR_HOST'
    requireLocal(process.env[key]===host+':'+port,'Expected the local emulator runner.')
  }
  const action=process.env.NEXUS_CLASS_ACTION, file=process.env.NEXUS_CLASS_PATH
  requireLocal(file && ['start','verify'].includes(action),'Use start or verify.')
  const env={...process.env}
  delete env.NEXUS_CLASS_ACTION
  delete env.NEXUS_CLASS_PATH
  const jobs=[]
  let closing=false
  function stop(){
    closing=true
    for(const {child} of jobs) if(child.exitCode===null && !child.killed) child.kill('SIGTERM')
  }
  process.once('SIGINT',stop)
  process.once('SIGTERM',stop)
  async function run(args){
    requireLocal(!closing,'Stopped before next check.')
    const job=launch(args,env)
    jobs.push(job)
    requireLocal((await job.exit)===0 && !closing,'Check failed in '+args[0]+'.')
  }
  try {
    // An open Firestore port can precede the first rules compilation. Wait for
    // an actual protected read to be denied before starting concurrent workers.
    const probe = await fetch('http://127.0.0.1:8080/v1/projects/demo-nexus/databases/(default)/documents/moderationReports/readiness',
      {redirect:'error',signal:AbortSignal.timeout(45000)})
    requireLocal(probe.status===403 && (await probe.json()).error?.status==='PERMISSION_DENIED',
      'Firestore did not enforce the expected anonymous read denial.')
    console.log('Local Firestore rules ready. Anonymous report read denied.')
    const services=['tools/sync-squad-lounges.mjs','tools/process-account-bans.mjs',
      'tools/coach-fulfillment-worker.mjs','media/highlight-gateway.mjs'].map(script=>launch([script],env))
    jobs.push(...services)
    const alive=()=>services.every(job=>job.child.pid && job.child.exitCode===null && !job.child.signalCode)
    let ready=false
    for(let i=0;i<60 && alive() && !closing;i++){
      try {
        const result=await fetch('http://127.0.0.1:8787/00000000-0000-4000-8000-000000000000',
          {redirect:'error',signal:AbortSignal.timeout(500)})
        await result.arrayBuffer()
        if(result.status===401){ready=true; break}
      } catch {}
      await sleep(150)
    }
    requireLocal(ready && alive(),'Workers or media gateway failed to start.')
    // One independent, non-interactive comparison offer per fresh emulator session.
    // Keep the existing four private sign-ins and the two-coach QA runner intact.
    env.NEXUS_CLASS_COMPARE_OFFERS='1'
    await run(['tools/classroom.mjs','seed',file])
    await run(['tools/verify-class-offers.mjs'])
    requireLocal(alive(),'A background service exited during setup.')
    if(action==='verify'){
      await run(['tools/verify-class-journey.mjs'])
      await run(['tools/verify-clip-cycle.mjs'])
      await run(['tools/verify-session-cycle.mjs','--quote'])
      requireLocal(alive(),'A background service exited before verification finished.')
      console.log('PASS | All three local journeys completed. No native client or hosted services were tested.')
      return 0
    }
    console.log('NEXUS ready on this computer. Use connected sign-in in the iOS Simulator. Keep this terminal open. Ctrl+C stops the session.')
    await Promise.race(services.map(job=>job.exit))
    requireLocal(closing,'A classroom service stopped unexpectedly.')
    return 0
  } finally {
    stop()
    await Promise.all(jobs.map(job=>job.exit))
  }
}
try {
  scope(process.env)
  requireLocal(process.env.NODE_USE_ENV_PROXY!=='1' && !process.execArgv.includes('--use-env-proxy') &&
    !/(^|\s)--use-env-proxy(\s|$)/.test(process.env.NODE_OPTIONS ?? ''),
    'Use a clean terminal with direct loopback access to local emulators.')
  const [action,path]=process.argv.slice(2)
  process.exitCode=await (action==='inside'?inside():outer(action,path))
} catch(error) {
  console.error(error instanceof LocalError?error.message:'Check Node, project settings, installed packages and the private local classroom file.')
  process.exitCode=1
}
