// Single-purpose Render gateway. No privileged Firebase SDK, user list or worker policy.
import {createHash} from 'node:crypto'
import {lstatSync,readFileSync,realpathSync} from 'node:fs'
import {checkedInput} from './Admission.mjs'
const digest='c30240eb44ae490e6ae844a6c2d6cccf9915638cc8d440645b36c8a665a89de3'
function check(ok){if(!ok)throw Error('UNVERIFIED_CONFIGURATION')}
export function environment(env) {
  const port=Number(env.PORT)
  const host=env.RENDER_EXTERNAL_HOSTNAME
  check(env.RENDER==='true' && Number.isInteger(port) && port>=1024 && port<=65535)
  check(typeof host==='string' && /^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.onrender\.com$/.test(host))
  check(!Object.keys(env).some(k=>/^(?:FIREBASE.*(?:EMULATOR|HOST|TOKEN|CONFIG)|GOOGLE_APPLICATION_CREDENTIALS|CLOUDINARY_URL|NODE_TLS_REJECT_UNAUTHORIZED|NODE_EXTRA_CA_CERTS|SSLKEYLOGFILE|NODE_DEBUG|NODE_OPTIONS|NODE_USE_ENV_PROXY|FIRESTORE_EMULATOR_HOST|DEBUG)$/i.test(k)))
  const active=env.NEXUS_STAGE==='serve'
  check(active || env.NEXUS_STAGE==='reserve')
  if(active)check(env.NEXUS_APPROVED_HOST===host && env.NEXUS_APPROVED_SERVICE===env.RENDER_SERVICE_ID &&
                  /^srv-[a-z0-9]+$/.test(env.RENDER_SERVICE_ID))
  return {host,port,active}
}
export function validate(raw) {
  const project=JSON.parse(raw)?.project
  check(typeof project==='string' && createHash('sha256').update(project).digest('hex')===digest)
  return Object.freeze(checkedInput(raw,project))
}
function readMounted(){
  const p='/etc/secrets/nexus-media.json'
  const s=lstatSync(p)
  check(realpathSync(p)===p && s.isFile() && s.size>0 && s.size<=8192)
  return validate(readFileSync(p,'utf8'))
}
export let project='demo-nexus'
let authorized=false
export function loadRestrictedInputs() {
  check(!authorized && environment(process.env).active)
  const fields=readMounted()
  project=fields.project
  authorized=true
  return fields
}
export function requireOperatorTarget(){check(authorized && environment(process.env).active)}
