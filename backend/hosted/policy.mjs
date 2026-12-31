// Default imports and direct worker entry points stay inert. Only operate.mjs may
// read the approved private manifest. Never evaluate code from the manifest.
import {createHash} from 'node:crypto'
import {lstatSync,readFileSync,realpathSync} from 'node:fs'
import {isAbsolute,relative,dirname,resolve} from 'node:path'
import {fileURLToPath,pathToFileURL} from 'node:url'

const fingerprint='cf2cecf9d83dab1f8589743a470d583821b7d33277865bfd6822afbeaec13743'
function requirePolicy(ok) { if (!ok) throw Error('OPERATOR_CONFIGURATION_REQUIRED') }
export function readApprovedPolicy(path) {
  requirePolicy(typeof path==='string' && isAbsolute(path) && !path.startsWith('\\\\') && !path.startsWith('//'))
  const stat=lstatSync(path)
  const root=resolve(dirname(fileURLToPath(import.meta.url)),'../..')
  const delta=relative(realpathSync(root),realpathSync(path))
  requirePolicy((delta.startsWith('../')||delta.startsWith('..\\')||isAbsolute(delta)) &&
    stat.isFile() && stat.size>0 && stat.size<32768)
  const data=readFileSync(path)
  const actual=createHash('sha256').update(data).digest('hex')
  // The managed server receives only the canonical non-executable projection.
  if(actual==='98635d0a5df16c5e7586b65932e2c055de167c6165112e7d3138c4e6eaac6cbf'){
    requirePolicy(path==='/etc/secrets/nexus-policy.json' && process.argv[3]==='assessment')
    return JSON.parse(data.toString('utf8'))
  }
  requirePolicy(actual===fingerprint)
  const text=data.toString('utf8')
  const target=text.match(/^const project = '([a-z0-9-]+)'/m)?.[1]
  const reviewer=text.match(/^const reviewerHash = '([a-f0-9]{64})'/m)?.[1]
  const coaches=[...text.matchAll(/\['([a-f0-9]{64})','([a-zA-Z ]+)'\]/g)]
    .map(([,digest,name])=>Object.freeze([digest,name]))
  requirePolicy(target && reviewer && coaches.length===2 && new Set([reviewer,...coaches.map(([k])=>k)]).size===3)
  return {project:target,reviewerHash:reviewer,coachIdentities:Object.freeze(coaches)}
}
const approved=process.argv[1] && pathToFileURL(process.argv[1]).href===new URL('./operate.mjs',import.meta.url).href
  ? readApprovedPolicy(process.argv[2]) : null
export const project = approved?.project ?? 'demo-nexus'
export const reviewerHash = approved?.reviewerHash ?? ''
export const coachIdentities = approved?.coachIdentities ?? Object.freeze([])
export const applicantHash = coachIdentities[0]?.[0] ?? ''
export function requireOperatorTarget() {
  if (!approved || !/^[a-z][a-z0-9-]{4,28}[a-z0-9]$/.test(project) || project.startsWith('demo-')) {
    throw Error('OPERATOR_CONFIGURATION_REQUIRED')
  }
  if (Object.keys(process.env).some(k=>/^(?:FIREBASE.*(?:EMULATOR|ORIGIN|HOST|TOKEN|CLIENT_ID|CLIENT_SECRET|DEBUG|CONFIG)|FIRESTORE_EMULATOR|GOOGLE_APPLICATION_CREDENTIALS|GOOGLE_CLOUD_PROJECT|GCLOUD_PROJECT|NODE_DEBUG|NODE_TLS_REJECT_UNAUTHORIZED|NODE_EXTRA_CA_CERTS|NODE_OPTIONS|GRPC_TRACE|GRPC_VERBOSITY|DEBUG$)/i.test(k))) throw Error('UNSAFE_ENVIRONMENT')
}
