// Prepare fictional accounts for a hands-on demonstration against the local emulators.
import { randomUUID } from 'node:crypto'
import { mkdir, readFile, writeFile } from 'node:fs/promises'
import { fileURLToPath } from 'node:url'
import { application, checkEnvironment, decision, read, signIn, submit, write } from '../tests/client.mjs'
import { grantDemoReviewer } from './grant-demo-reviewer.mjs'
import { fulfillDemoCoach } from './fulfill-demo-coach.mjs'

const hosts = { FIREBASE_AUTH_EMULATOR_HOST:'127.0.0.1:9099', FIRESTORE_EMULATOR_HOST:'127.0.0.1:8080',
  FIREBASE_DATABASE_EMULATOR_HOST:'127.0.0.1:9000' }
for (const [key, host] of Object.entries(hosts)) process.env[key] ??= host
checkEnvironment()
const directory = new URL('../.runtime/', import.meta.url)
const file = new URL('demo-accounts.json', directory)
const roles = ['player','teammate','coach','moderator']
await mkdir(directory, { recursive:true })
try {
  const accounts = Object.fromEntries(roles.map(role =>
    [role, { email:'nexus-' + role + '-' + randomUUID() + '@example.test', password:randomUUID() }]))
  await writeFile(file, JSON.stringify(accounts, null, 2), { flag:'wx', mode:0o600 })
} catch (error) { if (error.code !== 'EEXIST') throw error }

async function enter(credentials) {
  let auth = await signIn(credentials.email, credentials.password)
  if (auth.status !== 200) {
    const response = await fetch('http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1/accounts:signUp?key=demo-local',
      { method:'POST', headers:{ 'Content-Type':'application/json' }, redirect:'error',
        body:JSON.stringify({ ...credentials, returnSecureToken:true }) })
    if (!response.ok) throw Error('Local demo registration failed. Existing accounts are never reset.')
    auth = await signIn(credentials.email, credentials.password)
  }
  if (auth.status !== 200) throw Error('Could not sign in to a local demo account.')
  return { uid:auth.body.localId, token:auth.body.idToken }
}

function ok(result, operation) { if (result.status !== 200) throw Error(operation + ' failed with HTTP ' + result.status) }
const credentials = JSON.parse(await readFile(file, 'utf8'))
const actors = {}
for (const role of roles) actors[role] = await enter(credentials[role])
await grantDemoReviewer(credentials.moderator.email)
actors.moderator = await enter(credentials.moderator)
const path = 'coachApplications/' + actors.coach.uid
let result = await read(path, actors.coach)
if (result.status === 404) {
  ok(await submit(path, actors.coach, { ...application(actors.coach.uid), displayName:'Dune Coach', game:'VALORANT' }), 'Coach application')
  result = await read(path, actors.coach)
}
ok(result, 'Coach application lookup')
if (result.body.fields.status.stringValue === 'pending') ok(await decision(path, actors.moderator, 'approved'), 'Independent approval')
await fulfillDemoCoach(actors.coach.uid)
actors.coach = await enter(credentials.coach)

for (const [role, handle] of [['player','DunePilot'],['teammate','OrbitLine'],['coach','DuneCoach']]) {
  const account = actors[role]
  const profile = 'gamerProfiles/' + account.uid
  if ((await read(profile, account)).status === 404) {
    ok(await write('privatePreferences/' + account.uid, account, { personalized:true, discoverable:true, acceptsMessages:true,
      favouriteGame:'VALORANT' }), 'Demo preferences')
    ok(await write(profile, account, { handle, bio:'Local NEXUS demo account', rank:'Gold', language:'English', style:'Competitive' }), 'Demo profile')
  }
  ok(await write('mailboxes/' + account.uid, account, { active:true }), 'Inbox setup')
}

// Stable UTC times for tomorrow, so another seed run preserves the same openings and any reservations.
const tomorrow = Math.floor(Date.now() / 86400000) * 86400 + 86400
for (const offset of [12,14,16]) {
  const start = tomorrow + offset * 3600
  const slot = 'coachDirectory/' + actors.coach.uid + '/openings/' + start
  const existing = await read(slot, actors.coach)
  if (existing.status === 404) {
    ok(await write(slot, actors.coach, { startEpoch:start, minutes:30, available:true }, { exists:false }), 'Future coaching time')
  } else if (existing.status === 403) {
    // A missing opening is deliberately unreadable. A create-only write cannot replace a booked time.
    const create = await write(slot, actors.coach, { startEpoch:start, minutes:30, available:true }, { exists:false })
    ok(create, 'Future coaching time')
  } else ok(existing, 'Existing coaching time')
}
const ids = Object.fromEntries(roles.map(role => [role, actors[role].uid]))
await writeFile(new URL('demo-player-ids.json', directory), JSON.stringify(ids, null, 2), { mode:0o600 })
console.log('Demo players, moderator, verified coach and three future openings are ready.')
console.log('Local sign-ins: ' + fileURLToPath(file))
console.log('Player IDs for profile lookup and messaging: ' + fileURLToPath(new URL('demo-player-ids.json', directory)))
