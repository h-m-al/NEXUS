// Ensure that a normal player can compare published rates on a clean classroom stack.
// This uses no privileged credentials, remote URLs or document writes.
import { readFile } from 'node:fs/promises'
import { scope } from './classroom.mjs'
import { checkEnvironment, read, signIn } from '../tests/client.mjs'
function check(ok) { if (!ok) throw Error('Missing classroom offers') }
const sample = [
  ['coach','VALORANT',6000,30,3000],
  ['mentor','Rocket League',8000,45,6000]
]
try {
  scope(process.env)
  checkEnvironment()
  check(process.env.NODE_USE_ENV_PROXY !== '1' && !process.execArgv.includes('--use-env-proxy'))
  const load = async name => JSON.parse(await readFile(new URL('../.runtime/' + name, import.meta.url),'utf8'))
  const ids=await load('demo-player-ids.json')
  const accounts=await load('demo-accounts.json')
  check(Object.keys(accounts).length === 4 && !accounts.mentor && /@example\.test$/.test(accounts.player.email))
  const identities=['player','teammate','moderator','coach','mentor'].map(name=>ids[name])
  check(identities.every(uid=>typeof uid==='string' && /^[a-zA-Z0-9_-]{1,128}$/.test(uid)) &&
    new Set(identities).size===5)
  const auth=await signIn(accounts.player.email,accounts.player.password)
  check(auth.status===200 && auth.body.localId===ids.player && auth.body.idToken)
  const actor={uid:ids.player,token:auth.body.idToken}
  for(const [role,game,rate,duration,total] of sample){
    const directory='coachDirectory/'+ids[role]
    const result=await read(directory,actor)
    check(result.status===200)
    const fields=result.body.fields
    check(fields.game.stringValue===game && fields.published.booleanValue &&
      Number(fields.hourlyFils.integerValue)===rate)
    const endpoint='http://127.0.0.1:8080/v1/projects/demo-nexus/databases/(default)/documents/'+directory+':runQuery'
    const reply=await fetch(endpoint,{
      method:'POST',redirect:'error',signal:AbortSignal.timeout(12000),
      headers:{'Content-Type':'application/json',Authorization:'Bearer '+actor.token},
      body:JSON.stringify({structuredQuery:{from:[{collectionId:'openings'}],
        where:{fieldFilter:{field:{fieldPath:'available'},op:'EQUAL',value:{booleanValue:true}}},limit:4}})
    })
    check(reply.status===200)
    const slots=(await reply.json()).filter(entry=>entry.document).map(entry=>entry.document)
    check(slots.length===3 && new Set(slots.map(doc=>doc.name)).size===3)
    for (const {fields:slot} of slots) {
      const minutes=Number(slot.minutes.integerValue)
      check(slot.available.booleanValue===true && Number(slot.startEpoch.integerValue)>Date.now()/1000 &&
        minutes===duration && Math.floor(Number(fields.hourlyFils.integerValue)*minutes/60)===total)
    }
  }
  console.log('PASS | Player can compare two approved coaches and six future slots using the four-login classroom file.')
} catch {
  console.error('Check the two classroom offers, distinct identities and available times in a fresh local session.')
  process.exitCode=1
}
