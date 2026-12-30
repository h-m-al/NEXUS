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
const roles = ['player','teammate','coach','moderator','mentor']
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
// The classroom command runs once in a fresh demo-nexus environment. Add a
// disposable second listing without writing its sign-in to the four-role file.
if (process.env.NEXUS_CLASS_COMPARE_OFFERS === '1' && process.env.NEXUS_DEMO_ACCOUNTS_FILE &&
    !credentials.mentor) {
  credentials.mentor = { email: 'nexus-mentor-' + randomUUID() + '@example.test', password: randomUUID() }
}
const actors = {}
for (const role of roles) {
  if (role === 'mentor' && !credentials[role]) continue
  if (!credentials[role]?.email.endsWith('@example.test') || !credentials[role].password) throw Error('Use disposable emulator accounts only.')
  actors[role] = await enter(credentials[role])
}
await grantDemoReviewer(credentials.moderator.email)
actors.moderator = await enter(credentials.moderator)
// Only disposable local accounts are used. The hourly rates are illustrative.
// Restore a previous four-account rehearsal without overwriting its credentials.
const offers = [
  { role:'coach', name:'Dune Coach', handle:'DuneCoach', game:'VALORANT', minutes:30, hours:[12,14,16],
    headline:'Retake timing, trade spacing and clear team calls', hourlyFils:6000 },
  { role:'mentor', name:'Orbit Coach', handle:'OrbitCoach', game:'Rocket League', minutes:45, hours:[13,15,17],
    headline:'Backboard reads, recovery routes and doubles rotations', hourlyFils:8000 }
].filter(offer => credentials[offer.role])
for (const offer of offers) {
  const {role, name, game, headline, hourlyFils} = offer
  const applicant = actors[role]
  const path = 'coachApplications/' + applicant.uid
  let result = await read(path,applicant)
  if (result.status === 404) {
    ok(await submit(path,applicant,{ ...application(applicant.uid), displayName:name, game, statement:headline }), 'Coach application')
    result = await read(path,applicant)
  }
  ok(result,'Coach application lookup')
  if (result.body.fields.status.stringValue === 'pending') ok(await decision(path,actors.moderator,'approved'),'Independent approval')
  await fulfillDemoCoach(applicant.uid)
  actors[role] = await enter(credentials[role])
  const directoryPath = 'coachDirectory/' + applicant.uid
  const current = await read(directoryPath,actors[role])
  ok(current,'Verified offer')
  if (!current.body.fields.headline && !current.body.fields.hourlyFils) {
    // Price and headline are set by the authenticated coach. Never overwrite an edit.
    ok(await write(directoryPath,actors[role],{headline,hourlyFils},
      {mask:['headline','hourlyFils'],version:current.body.updateTime}),'Example offer')
  }
}

for (const [role, handle, game] of [['player','DunePilot','VALORANT'],['teammate','OrbitLine','Rocket League'],
  ...offers.map(item => [item.role,item.handle,item.game])]) {
  const account = actors[role]
  const profile = 'gamerProfiles/' + account.uid
  if ((await read(profile, account)).status === 404) {
    ok(await write('privatePreferences/' + account.uid, account, { personalized:true, discoverable:true, acceptsMessages:true,
      favouriteGame:game }), 'Demo preferences')
    ok(await write(profile, account, { handle, bio:'Local NEXUS demo account', rank:'Gold', language:'English', style:'Competitive' }), 'Demo profile')
  }
  ok(await write('mailboxes/' + account.uid, account, { active:true }), 'Inbox setup')
}

// Stable UTC times for tomorrow, so another seed run preserves the same openings and any reservations.
const tomorrow = Math.floor(Date.now() / 86400000) * 86400 + 86400
for (const {role,minutes,hours} of offers) {
  for (const offset of hours) {
    const start = tomorrow + offset * 3600
    const slot = 'coachDirectory/' + actors[role].uid + '/openings/' + start
    const existing = await read(slot, actors[role])
    if (existing.status === 404) {
      ok(await write(slot, actors[role], { startEpoch:start, minutes, available:true }, { exists:false }), 'Future coaching time')
    } else if (existing.status === 403) {
      // A missing opening is deliberately unreadable. A create-only write cannot replace a booked time.
      const create = await write(slot, actors[role], { startEpoch:start, minutes, available:true }, { exists:false })
      ok(create, 'Future coaching time')
    } else ok(existing, 'Existing coaching time')
  }
}
// Direct four-role seeds without the comparison option omit the second coach.
// Build the lookup from the identities actually provisioned, after all required sign-ins.
const ids = Object.fromEntries(Object.entries(actors).map(([role, actor]) => [role, actor.uid]))
await writeFile(new URL('demo-player-ids.json', directory), JSON.stringify(ids, null, 2), { mode:0o600 })
console.log('Demo players, moderator and ' + offers.length + ' verified coaching offers with openings are ready.')
console.log('Local sign-ins: ' + fileURLToPath(file))
console.log('Player IDs for profile lookup and messaging: ' + fileURLToPath(new URL('demo-player-ids.json', directory)))
