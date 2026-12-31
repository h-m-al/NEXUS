import test from 'node:test'
import assert from 'node:assert/strict'
import {makeBroker, verifiedFirebaseLookup} from './broker.mjs'
import {PROJECT} from './worker.mjs'

assert.equal(PROJECT,'demo-nexus')
globalThis.fetch=()=>{throw Error('Network forbidden')}
const endpoint='https://firestore.googleapis.com/v1/projects/demo-nexus/databases/(default)/documents:batchGet'
const token='fixture.signed.local'
const squad='rl-doubles'
const custom='squad-aaaabbbb-cccc-dddd-eeee-000000000000'
const form=(name=squad)=>({authorization:'Bearer '+token,squad:name})
const list=a=>({arrayValue:{values:a.map(stringValue=>({stringValue}))}})
function fake() {
  const state={now:1800000000000,actor:'A',seats:['A','B'],waiting:['C'],data:null,
    calls:0,checks:0,gets:0,puts:0,version:1,claims:{},expiry:120,capacity:'3'}
  const deps={
    clock:()=>state.now,
    verifyIdToken:async (bearer,checkRevoked,signal)=>{
      state.checks++
      assert.equal(checkRevoked,true)
      assert.equal(signal.aborted,false)
      if (token!==bearer || state.revoked) throw Error('PRIVATE upstream detail')
      return {iss:'https://securetoken.google.com/demo-nexus',aud:'demo-nexus',
        sub:state.actor,uid:state.actor,exp:Math.floor(state.now/1000)+state.expiry,
        auth_time:Math.floor(state.now/1000)-120,...state.claims}
    },
    transport:async (url,req)=>{
      state.calls++
      assert.equal(url,endpoint)
      assert.equal(req.method,'POST')
      assert.equal(req.redirect,'error')
      assert.equal(req.headers.Authorization,'Bearer '+(state.expectedToken??token))
      const q=JSON.parse(req.body)
      assert.deepEqual(q.mask.fieldPaths,['members','waiting','capacity'])
      const expected='projects/demo-nexus/databases/(default)/documents/'
      assert.equal(q.documents[0],expected+'squadRosters/'+(state.requested??squad))
      const readTime=new Date(state.now+(state.offset??0)).toISOString()
      const rows=[{readTime,found:{name:q.documents[0],fields:{
        members:list(state.seats), waiting:list(state.waiting)}}}]
      if (state.requested===custom) {
        assert.equal(q.documents[1],expected+'squadListings/'+custom)
        rows.unshift({readTime,found:{name:q.documents[1],fields:{capacity:{integerValue:state.capacity}}}})
      } else assert.equal(q.documents.length,1)
      if(state.error) throw Error('PRIVATE upstream detail')
      return Response.json(state.rewrite ? state.rewrite(rows) : rows,{status:state.status??200})
    },
    writer:{
      async read(room,signal) {
        state.gets++
        assert.equal(room,'voice-'+(state.requested??squad))
        assert.equal(signal.aborted,false)
        state.onRead?.()
        return {data:state.data,etag:state.noTag ? '' : '"v'+state.version+'"'}
      },
      async put(room,value,etag,signal) {
        state.puts++
        assert.equal(room,'voice-'+(state.requested??squad))
        assert.equal(signal.aborted,false)
        assert.equal(etag,'"v'+state.version+'"')
        state.version++
        if (state.conflicts>0) {
          state.conflicts--
          state.data.presence={B:true}
          return {status:412}
        }
        if (state.unavailable) throw Error('PRIVATE upstream detail')
        state.data=value
        return {status:200,data:state.badEcho ? {} : value}
      }
    }
  }
  return {state,deps,handle:makeBroker(deps)}
}
test('absent writer and absent verifier shut off the service before data access',async()=>{
  const {deps,state}=fake()
  for(const missing of ['writer','verifyIdToken','transport']) {
    const answer=await makeBroker({...deps,[missing]:undefined})(form())
    assert.deepEqual(answer,{ok:false,code:'NOT_CONFIGURED'})
  }
  assert.equal(state.calls+state.checks,0)
})
test('client cannot choose UID, expiry, or unrecognized roster',async()=>{
  const {handle,state}=fake()
  for(const input of [{...form(),uid:'B'},{...form(),expiresAt:1},form('../bad'),form('voice-'+squad),form('rl-nonentity'),form('squad-xyz')])
    assert.equal((await handle(input)).code,'BAD_REQUEST')
  assert.equal(state.checks,0)
})
test('reject absent or revoked proofs and mismatched verified claims before Firestore',async()=>{
  const {state,handle}=fake()
  for(const authorization of ['', 'sample','Bearer other.false.actor'])
    assert.equal((await handle({...form(),authorization})).code,'DENIED')
  for(const claims of [{iss:'wrong'},{aud:'wrong'},{sub:'B'},{exp:1},{auth_time:0},{firebase:{tenant:'test'}}]) {
    state.claims=claims
    assert.equal((await handle(form())).code,'DENIED')
  }
  state.claims={}
  state.revoked=true
  assert.deepEqual(await handle(form()),{ok:false,code:'DENIED'})
  assert.equal(state.calls,0)
})
test('seated member grants roster for exactly 15 seconds after observed time; no room data returned',async()=>{
  const {state,handle}=fake()
  state.offset=-500
  assert.deepEqual(await handle(form()),{ok:true,expiresAt:state.now+14500})
  assert.deepEqual(state.data.members,{A:true,B:true})
  assert.deepEqual(state.data.presence,{})
  assert.equal(state.data.expiresAt-Date.parse(state.data.observedAt),15000)
})
test('waiting and unrelated accounts cannot cause publication',async()=>{
  const {state,handle}=fake()
  for(const actor of ['C','Other']) {
    state.actor=actor
    assert.deepEqual(await handle(form()),{ok:false,code:'DENIED'})
  }
  assert.equal(state.gets+state.puts,0)
})
test('departure never renews access; next verified seat prunes presence and admits promoted waiter',async()=>{
  const {state,handle}=fake()
  assert.ok((await handle(form())).ok)
  state.data.presence={A:true,B:true}
  const deadline=state.data.expiresAt
  state.seats=['B','C']
  state.waiting=[]
  state.now+=8000
  assert.equal((await handle(form())).code,'DENIED')
  assert.equal(state.data.expiresAt,deadline)
  state.actor='C'
  assert.ok((await handle(form())).ok)
  assert.deepEqual(state.data.members,{B:true,C:true})
  assert.deepEqual(state.data.presence,{B:true})
})
test('after restart, expired access cannot restore presence; a fresh authenticated read is mandatory',async()=>{
  const {deps,state,handle}=fake()
  assert.ok((await handle(form())).ok)
  state.data.presence={B:true}
  state.now+=15001
  const fresh=makeBroker(deps)
  assert.ok((await fresh(form())).ok)
  assert.equal(state.data.expiresAt,state.now+15000)
  assert.deepEqual(state.data.presence,{})
  assert.equal(state.calls,2)
})
test('custom squad capacity and listing come from same batch under player access',async()=>{
  const {state,handle}=fake()
  state.requested=custom
  state.seats=['A','B','D']
  assert.ok((await handle(form(custom))).ok)
  state.capacity='2'
  assert.equal((await handle(form(custom))).code,'UNAVAILABLE')
  state.capacity='19'
  assert.equal((await handle(form(custom))).code,'UNAVAILABLE')
  assert.equal(state.puts,1)
})
test('reject stale or future clocks, oversized data, missing and duplicate records',async()=>{
  const {state,handle}=fake()
  for(const offset of [-10000,1]) {
    state.offset=offset
    assert.equal((await handle(form())).ok,false)
  }
  state.offset=0
  for(const change of [()=>[],rows=>[...rows,...rows],()=>['x'.repeat(65537)],
    rows=>[{...rows[0],error:{status:'denied'}}],rows=>[{...rows[0],found:{...rows[0].found,name:'other'}}]]) {
    state.rewrite=change
    assert.equal((await handle(form())).ok,false)
  }
  state.rewrite=null
  state.waiting=['A']
  assert.equal((await handle(form())).ok,false)
  assert.equal(state.gets+state.puts,0)
})
test('server denial, interrupted writer and transport errors disclose nothing and do not extend grant',async()=>{
  const {state,handle}=fake()
  assert.ok((await handle(form())).ok)
  const deadline=state.data.expiresAt
  state.now+=9000
  state.status=403
  assert.equal((await handle(form())).code,'DENIED')
  state.status=200
  state.error=true
  assert.deepEqual(await handle(form()),{ok:false,code:'UNAVAILABLE'})
  state.error=false
  state.unavailable=true
  assert.deepEqual(await handle(form()),{ok:false,code:'UNAVAILABLE'})
  assert.equal(state.data.expiresAt,deadline)
})
test('ETag conflict retries after reread, preserving intervening presence; duplicate snapshot cannot extend',async()=>{
  const {state,handle}=fake()
  assert.ok((await handle(form())).ok)
  assert.equal((await handle(form())).code,'RECHECK')
  assert.equal(state.puts,1)
  state.now+=9000
  state.conflicts=1
  assert.ok((await handle(form())).ok)
  assert.equal(state.puts,3)
  assert.deepEqual(state.data.presence,{B:true})
  state.now+=1000
  state.noTag=true
  assert.equal((await handle(form())).ok,false)
  assert.equal(state.puts,3)
})
test('never acknowledge an inconsistent write response',async()=>{
  const {state,handle}=fake()
  state.badEcho=true
  assert.equal((await handle(form())).ok,false)
})
test('cancellation, timeout and token expiry stop publication before CAS',async()=>{
  for (const op of ['abort','timeout','expiry']) {
    const {state,handle}=fake()
    const stop=new AbortController()
    state.expiry=2
    state.onRead=()=>{
      if(op==='abort')stop.abort()
      if(op==='timeout')state.now+=6000
      if(op==='expiry')state.now+=2100
    }
    assert.equal((await handle(form(),stop.signal)).ok,false)
    assert.equal(state.puts,0)
  }
})
test('one active publication per squad, no acknowledgement for busy request',async()=>{
  const {deps}=fake()
  let release,begin
  const entered=new Promise(resolve=>{begin=resolve})
  const ready=new Promise(resolve=>{release=resolve})
  const handle=makeBroker({...deps,transport:async(...args)=>{begin();await ready;return deps.transport(...args)}})
  const first=handle(form())
  await entered
  assert.equal((await handle(form())).code,'BUSY')
  release()
  assert.ok((await first).ok)
})
test('rolling budget applied before any provider call, reset at one minute',async()=>{
  const {state,handle}=fake()
  state.revoked=true
  for(let i=0;i<60;i++) assert.equal((await handle(form())).code,'DENIED')
  assert.equal((await handle(form())).code,'BUSY')
  assert.equal(state.checks,60)
  state.now+=60000
  assert.equal((await handle(form())).code,'DENIED')
})

test('Firebase lookup denies revoked, disabled, cross-account and unsuccessful results prior to Firestore',async()=>{
  const {state,deps}=fake()
  const now=state.now/1000
  const claims={sub:'A',iss:'https://securetoken.google.com/demo-nexus',aud:'demo-nexus',
    exp:now+120,auth_time:now-200}
  const encoded='fixture.'+Buffer.from(JSON.stringify(claims)).toString('base64url')+'.fixture'
  const input={...form(),authorization:'Bearer '+encoded}
  const good={localId:'A',validSince:String(now-300)}
  const success={status:200,redirected:false,users:[good]}
  let result
  const verifier=verifiedFirebaseLookup(async (idToken,signal)=>{
    assert.equal(signal.aborted,false)
    assert.equal(idToken,encoded)
    return result
  },deps.clock)
  state.expectedToken=encoded
  const handle=makeBroker({...deps,verifyIdToken:verifier})
  for(result of [{...success,status:401},{...success,redirected:true},{...success,users:[good,good]},
    ...[{localId:'B'},{tenantId:'other'},{disabled:true},{validSince:String(now-5)},{validSince:null}]
      .map(fields=>({...success,users:[{...good,...fields}]}))])
    assert.deepEqual(await handle(input),{ok:false,code:'DENIED'})
  assert.equal(state.calls,0)
  result=success
  assert.deepEqual(await handle(input),{ok:true,expiresAt:state.now+15000})
})
test('abort an unresponsive provider without waiting indefinitely or publishing stale grants',async()=>{
  const {deps,state}=fake()
  const cancel=new AbortController()
  const handle=makeBroker({...deps,transport:()=>{
    queueMicrotask(()=>cancel.abort())
    return new Promise(()=>{})
  }})
  assert.deepEqual(await handle(form(),cancel.signal),{ok:false,code:'STOPPED'})
  assert.equal(state.puts,0)
})
test('repeated compare-and-set conflicts are bounded, with no unguarded write',async()=>{
  const {state,handle}=fake()
  assert.ok((await handle(form())).ok)
  const deadline=state.data.expiresAt
  state.now+=8000
  state.conflicts=5
  assert.deepEqual(await handle(form()),{ok:false,code:'UNAVAILABLE'})
  assert.equal(state.puts,4)
  assert.equal(state.data.expiresAt,deadline)
})
