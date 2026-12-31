// Explicit, trusted ASUS entry point only. Default is a local check. There is
// no global scan and no implicit application of a moderation or coach decision.
async function main() {
  const [path,job='verify',mode='--check',squad,minutes]=process.argv.slice(2)
  if (!path || process.argv.length>7 || (job!=='squad' && squad!==undefined) ||
      Number(process.versions.node.split('.')[0])<22) throw Error()
  const policy=await import('./policy.mjs')
  policy.requireOperatorTarget()
  if (job==='verify' && mode==='--check') {
    if (policy.coachIdentities.length!==2) throw Error()
    console.log('Approved private policy matched. No authentication or cloud access attempted.')
    return
  }
  process.env.FIREBASE_CLI_DISABLE_USAGE='true'
  process.env.FIREBASE_CLI_DISABLE_UPDATE_CHECK='1'
  process.env.NO_UPDATE_NOTIFIER='1'
  if (job==='assessment') {
    if (path!=='/etc/secrets/nexus-policy.json'||mode!=='--serve'||process.argv.length!==5||process.env.NEXUS_WORKERS!=='approved') throw Error()
    const {serve}=await import('./assessment.mjs')
    return serve()
  }
  if (job==='workload') {
    if (mode!=='--consume') throw Error()
    const {consume}=await import('./workload.mjs')
    return consume(process.env.NEXUS_APPROVED_JOB_FILE)
  }
  if (job==='squad-service') {
    if (mode!=='--serve') throw Error()
    const {startService}=await import('./HostedSquads/service.mjs')
    return startService({credentialsPath:process.env.NEXUS_SQUAD_WORKLOAD_FILE})
  }
  if (job==='media') {
    const {startMedia}=await import('./CloudMedia.mjs')
    return startMedia(mode)
  }
  if (job==='moderation') {
    const {execute}=await import('./moderation.mjs')
    if (!['--check','--apply-suspension','--apply-ban'].includes(mode)) throw Error()
    let input=''
    for await (const chunk of process.stdin) {
      input+=chunk
      if (input.length>168) throw Error()
    }
    const [id,uid,...tail]=input.trim().split(/\s+/)
    if (tail.length) throw Error()
    console.log(await execute(mode,id,uid))
    return
  }
  if (!['--check','--apply'].includes(mode)) throw Error()
  if (job==='squad') {
    if (!/^(?:[1-9]|[12]\d|30)$/.test(minutes)) throw Error()
    const worker=await import('./HostedSquads/worker.mjs')
    await worker.run(squad,Number(minutes),{checkOnly:mode==='--check'})
    return
  }
  if (job==='coach' || job==='progress') {
    const worker=job==='coach'?await import('./HostedCoach/worker.mjs'):await import('./HostedBooking/progress.mjs')
    return worker.main(mode)
  }
  throw Error()
}
main().catch(e=>{
  const known=['MEDIA_HOST_REQUIRED','MEDIA_INPUT_REQUIRED','OPERATOR_CONFIGURATION_REQUIRED','UNSAFE_ENVIRONMENT','FIREBASE_LOGIN_REQUIRED',
    'LOCKED_INSTALL_REQUIRED','UNEXPECTED_CLI_VERSION','BILLING_OR_PROJECT','DATABASE_REGION_MISMATCH',
    'OUT_OF_SCOPE','INDEPENDENT_APPROVAL_REQUIRED','NO_ACTIVE_COACH','UNPAIRED_CONTEXT','DENIED_OR_STALE',
    'MISMATCHED_DECISION','PROTECTED_ACCOUNT','INCOMPLETE_CLEANUP','RESTRICTED','CLAIM_DRIFT']
  console.error('STOP',known.includes(e.message)?e.message:'OPERATOR_CHECK_FAILED')
  process.exitCode=1
})
