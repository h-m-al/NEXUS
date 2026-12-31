import test from 'node:test'
import assert from 'node:assert/strict'
import {createServer,request} from 'node:http'
import {once} from 'node:events'
import {resolve,dirname} from 'node:path'
import {tmpdir} from 'node:os'
import {fileURLToPath} from 'node:url'
import {isolatedHandler,readPrivateFile,startService} from './service.mjs'
import {PROJECT} from './worker.mjs'

assert.equal(PROJECT,'demo-nexus')
globalThis.fetch=()=>{throw Error('External transport forbidden')}
const host='squad.fixture.school'
const route='/v1/squad-grants'
const time=1800000000000
const epoch=time/1000
const player='Player'
const squad='rl-doubles'
const lookup='https://identitytoolkit.googleapis.com/v1/accounts:lookup'
const source='https://firestore.googleapis.com/v1/projects/demo-nexus/databases/(default)/documents:batchGet'
const room='https://demo-nexus-default-rtdb.europe-west1.firebasedatabase.app/squadLounges/voice-rl-doubles.json'
const claims={sub:player,aud:PROJECT,iss:'https://securetoken.google.com/'+PROJECT,exp:epoch+120,auth_time:epoch-30}
function bearer(fields=claims) {
  return 'fixture.'+Buffer.from(JSON.stringify(fields)).toString('base64url')+'.fixture'
}
const input={squad}
function workload() {
  return {project:PROJECT,host,issuedAt:time-60000,expiresAt:time+120000,
    firebaseWebApiKey:'AIza'+'x'.repeat(35),accessToken:'ya29.'+'fixture'.repeat(6)}
}

async function fixture(t) {
  const state={now:time,c:workload(),account:{localId:player,validSince:String(epoch-150)},calls:[],member:player}
  async function transport(url,options) {
    state.calls.push({url,...options})
    if (state.trap) {
      const replacement=await state.trap(url,options)
      if (replacement) return replacement
    }
    if (url===lookup) return Response.json({users:[state.account]})
    if (url===source) return Response.json([{
      readTime:new Date(state.now).toISOString(),
      found:{name:'projects/demo-nexus/databases/(default)/documents/squadRosters/'+squad,
        fields:{members:{arrayValue:{values:[{stringValue:state.member}]}}}}
    }])
    if (url===room && options.method==='GET') return Response.json(null,{headers:{ETag:'"null_etag"'}})
    if (url===room && options.method==='PUT') return Response.json(JSON.parse(options.body))
    throw Error('Unexpected provider')
  }
  const handler=isolatedHandler({transport,host,read:()=>state.c,clock:()=>state.now})
  const server=createServer(handler)
  server.listen(0,'127.0.0.1')
  await once(server,'listening')
  t.after(()=>{server.closeAllConnections();server.close()})
  state.send=(opts={})=>new Promise((ok,fail)=>{
    const method=opts.method??'POST'
    const body=opts.raw??(method==='POST'?JSON.stringify(input):'')
    const headers={host,'X-Forwarded-Proto':'https',
      ...(method==='POST'?{Authorization:'Bearer '+bearer(),'Content-Type':'application/json',
        'Content-Length':Buffer.byteLength(body)}:{}),...opts.headers}
    const req=request({host:'127.0.0.1',port:server.address().port,method,path:opts.path??route,
      agent:false,headers,signal:opts.signal,timeout:2500},async res=>{
      let text=''
      for await (const chunk of res) text+=chunk
      ok({code:res.statusCode,body:text,cache:res.headers['cache-control']})
    })
    req.once('error',fail)
    req.once('timeout',()=>req.destroy(Error('Test timeout')))
    req.end(body)
  })
  return state
}

test('no operator policy, no live service. Probe requires a current matching workload on every call',async t=>{
  assert.throws(()=>startService(),/OPERATOR_CONFIGURATION_REQUIRED/)
  assert.throws(()=>isolatedHandler({host,transport:globalThis.fetch}))
  const state=await fixture(t)
  const probe=()=>state.send({method:'GET'})
  assert.deepEqual(await probe(),{code:200,body:'nexus-squad-grants-v1',cache:'no-store'})
  for (const bad of [{project:'wrong'},{host:'wrong'},{private_key:'never'},{issuedAt:time+1},
    {expiresAt:time+10000},{expiresAt:time+3600000},{accessToken:'owner'},{firebaseWebApiKey:''}]) {
    state.c={...workload(),...bad}
    assert.equal((await probe()).code,503)
    assert.equal((await state.send()).code,503)
  }
  state.c=undefined
  assert.equal((await probe()).code,503)
  assert.equal(state.calls.length,0)
})

test('strict TLS proxy, method, route, JSON schema and bearer rejection before any cloud operation',async t=>{
  const s=await fixture(t)
  for (const [opts,code] of [
    [{headers:{host:'wrong.example'}},403],[{headers:{'X-Forwarded-Proto':'http'}},403],
    [{headers:{'X-Forwarded-Proto':['https','http']}},403],
    [{path:route+'?user=A'},404],[{path:route+'/'},404],[{method:'DELETE'},405],
    [{method:'GET',headers:{Authorization:'Bearer invalid'}},400],
    [{headers:{Authorization:['Bearer '+bearer(),'Bearer '+bearer()]}},401],
    [{headers:{Authorization:'Bearer invalid'}},403],
    [{headers:{'Content-Type':'application/xml'}},400],[{headers:{'Content-Encoding':'gzip'}},400],
    [{raw:'{"squad":"rl-doubles","squad":"val-scrim"}'},400],[{raw:'{"squad":"../cross"}'},400],
    [{raw:'{"squad":"rl-doubles","members":["Player"]}'},400],
    [{raw:'{"squad":"unknown"}'},400],[{raw:' '.repeat(193)},400]
  ]) {
    const r=await s.send(opts)
    assert.equal(r.code,code)
    assert.equal(r.body,'')
  }
  assert.equal(s.calls.length,0)
})

test('fresh lookup then caller Firestore read then ETag-protected workload write, no credential mixing',async t=>{
  const s=await fixture(t)
  const first=s.c.accessToken
  s.trap=(url,o)=>{
    if (url===room && o.method==='GET') s.c={...workload(),accessToken:first+'rotated'}
  }
  const answer=await s.send()
  assert.equal(answer.code,200)
  assert.equal(answer.cache,'no-store')
  assert.deepEqual(JSON.parse(answer.body),{ok:true,expiresAt:time+15000})
  const [auth,user,read,write]=s.calls
  assert.deepEqual(s.calls.map(c=>[c.url,c.method]),[[lookup,'POST'],[source,'POST'],[room,'GET'],[room,'PUT']])
  assert.ok(s.calls.every(c=>c.redirect==='error' && c.credentials==='omit' && c.signal instanceof AbortSignal))
  assert.equal(auth.headers.Authorization,undefined)
  assert.equal(auth.headers['X-Goog-Api-Key'],s.c.firebaseWebApiKey)
  assert.equal(auth.headers['X-Ios-Bundle-Identifier'],'BP.NEXUS.Sprint2')
  assert.deepEqual(JSON.parse(auth.body),{idToken:bearer()})
  assert.equal(user.headers.Authorization,'Bearer '+bearer())
  assert.equal(read.headers.Authorization,'Bearer '+first)
  assert.equal(read.headers['X-Firebase-ETag'],'true')
  assert.equal(write.headers.Authorization,'Bearer '+s.c.accessToken)
  assert.equal(write.headers['If-Match'],'"null_etag"')
  assert.deepEqual(JSON.parse(write.body),{observedAt:'2027-01-15T08:00:00.000000000Z',
    expiresAt:time+15000,members:{Player:true},presence:{}})
})

test('revoked, disabled, wrong issuer or nonmember never obtains a writer call',async t=>{
  const s=await fixture(t)
  for (const patch of [{disabled:true},{localId:'SomeoneElse'},{validSince:String(epoch+1)}]) {
    s.account={localId:player,validSince:String(epoch-150),...patch}
    assert.equal((await s.send()).code,403)
  }
  s.account={localId:player,validSince:String(epoch-150)}
  assert.equal((await s.send({headers:{Authorization:'Bearer '+bearer({...claims,iss:'wrong'})}})).code,403)
  assert.ok(s.calls.every(c=>c.url===lookup))
  s.member='Other'
  assert.equal((await s.send()).code,403)
  assert.equal(s.calls.at(-1).url,source)
  assert.ok(!s.calls.some(c=>c.url===room))
})

test('invalidated issuer, redirects, provider failure and ETag faults never write or disclose details',async t=>{
  const s=await fixture(t)
  for (const trap of [
    url=>url===lookup && Response.redirect('https://wrong.invalid'),
    url=>url===source && new Response('PRIVATE upstream message',{status:403}),
    url=>url===room && new Response('x'.repeat(65537)),
    url=>url===room && Response.json(null),
    url=>url===room && Response.json(null,{headers:{ETag:'*'}}),
    url=>url===room && Response.redirect('https://wrong.invalid'),
    url=>{ if(url===room) throw Error('PRIVATE upstream message') },
    url=>{ if(url===room) s.c.expiresAt=s.now }
  ]) {
    s.trap=trap
    const result=await s.send()
    assert.ok(result.code>=400)
    assert.equal(result.body,'')
    assert.equal(result.cache,'no-store')
  }
  assert.ok(!s.calls.some(c=>c.method==='PUT'))
})

test('contention re-reads after 412 and missing write acknowledgement fails closed',async t=>{
  const s=await fixture(t)
  let writes=0
  s.trap=(url,o)=>{
    if (o.method==='PUT') return ++writes===1 ? new Response(null,{status:412}) : Response.json({})
  }
  assert.equal((await s.send()).code,503)
  assert.deepEqual(s.calls.filter(c=>c.url===room).map(c=>c.method),['GET','PUT','GET','PUT'])
})

test('client cancellation interrupts provider work before publication',async t=>{
  const s=await fixture(t)
  const controller=new AbortController()
  let cancelled=false
  s.trap=(url,o)=>{
    if (url===source) return new Promise((_,reject)=>{
      o.signal.addEventListener('abort',()=>{cancelled=true;reject(Error('stopped'))},{once:true})
      controller.abort()
    })
  }
  await assert.rejects(s.send({signal:controller.signal}),{name:'AbortError'})
  for (let i=0;i<50 && !cancelled;i++) await new Promise(done=>setTimeout(done,10))
  assert.equal(cancelled,true)
  assert.ok(!s.calls.some(c=>c.url===room))
})

// Filesystem doubles let Windows exercise POSIX ownership and link checks.
test('the rotating file must be outside source, owner-only, non-root and opened without following links',()=>{
  const path=resolve(tmpdir(),'private-workload','current')
  const sample=Buffer.from('{"ok":true}')
  let closed=0
  const info={uid:42,mode:0o600,nlink:1,size:sample.length,isFile:()=>true}
  const io={
    constants:{O_RDONLY:0,O_NOFOLLOW:4,O_NONBLOCK:8},
    realpathSync:p=>p,
    lstatSync:p=>({uid:p===dirname(path)?42:0,mode:0o700,isDirectory:()=>true}),
    openSync:(p,flags)=>{assert.equal(p,path);assert.equal(flags,12);return 1},
    fstatSync:()=>info,
    readSync:(_,bytes)=>sample.copy(bytes),
    closeSync:()=>{closed++}
  }
  assert.deepEqual(readPrivateFile(path,io,42),{ok:true})
  assert.equal(closed,1)
  for (const change of [{mode:0o640},{mode:0o644},{nlink:2},{uid:0},{size:8193},{isFile:()=>false}]) {
    assert.throws(()=>readPrivateFile(path,{...io,fstatSync:()=>({...info,...change})},42),/SQUAD_WORKLOAD_REQUIRED/)
  }
  assert.equal(closed,7)
  assert.throws(()=>readPrivateFile(path,io,0))
  assert.throws(()=>readPrivateFile(path,{...io,realpathSync:p=>p+'.symlink'},42))
  assert.throws(()=>readPrivateFile(path,{...io,lstatSync:()=>({uid:42,mode:0o774,isDirectory:()=>true})},42))
  assert.throws(()=>readPrivateFile(fileURLToPath(import.meta.url),io,42))
})

// Two simultaneous clients through the handler with a private loopback
// listener. The transport here cannot reach a provider.
test('HTTP pair with a delayed roster requires two independent identity and seat checks',async t=>{
  const f=await fixture(t)
  const users=['Player','Teammate']
  const sessions=new Map(users.map(uid=>[bearer({...claims,sub:uid}),uid]))
  let current=null, version=0
  const verified=[],rosters=[]
  f.trap=async(url,o)=>{
    if(url===lookup){
      const actor=sessions.get(JSON.parse(o.body).idToken)
      assert.ok(actor)
      verified.push(actor)
      return Response.json({users:[{localId:actor,validSince:String(epoch-150)}]})
    }
    if(url===source){
      const actor=sessions.get(o.headers.Authorization.slice(7))
      assert.ok(actor)
      rosters.push(actor)
      if(rosters.length===1)await new Promise(resolve=>setTimeout(resolve,800))
      return Response.json([{
        readTime:new Date(++f.now).toISOString(),
        found:{name:'projects/demo-nexus/databases/(default)/documents/squadRosters/'+squad,
          fields:{members:{arrayValue:{values:users.map(stringValue=>({stringValue}))}}}}
      }])
    }
    if(url===room&&o.method==='GET')return Response.json(current,{headers:{ETag:'"v'+version+'"'}})
    if(url===room&&o.method==='PUT'){
      assert.equal(o.headers['If-Match'],'"v'+version+'"')
      current=JSON.parse(o.body)
      version++
      return Response.json(current)
    }
    throw Error('Unexpected request')
  }
  const responses=await Promise.all([...sessions.keys()].map(token=>f.send({headers:{Authorization:'Bearer '+token}})))
  assert.deepEqual(responses.map(r=>r.code),[200,200])
  assert.deepEqual(verified.sort(),users)
  assert.deepEqual(rosters.sort(),users)
  assert.equal(version,2)
  assert.deepEqual(Object.keys(current.members).sort(),users)
  assert.equal(current.expiresAt,f.now+15000)
  assert.deepEqual(responses.map(r=>JSON.parse(r.body).expiresAt).sort(),[time+15001,time+15002])
})

test('HTTP contention stays bounded for a stalled publisher and grants nothing to the waiter',async t=>{
  const f=await fixture(t)
  let unlock,started
  const blocked=new Promise(resolve=>{unlock=resolve})
  const reading=new Promise(resolve=>{started=resolve})
  f.trap=async(url,o)=>{
    if(url===source){started();await blocked}
  }
  const first=f.send()
  try{
    await reading
    const other=await f.send()
    assert.equal(other.code,429)
    assert.equal(other.body,'')
    assert.equal(f.calls.filter(c=>c.url===source).length,1)
    assert.equal(f.calls.filter(c=>c.url===room).length,0)
  }finally{unlock()}
  assert.equal((await first).code,200)
  assert.equal(f.calls.filter(c=>c.method==='PUT').length,1)
})

test('virtual clock over an hour of two-seat renewals, workload rotation and expiry',async t=>{
  // Simulated provider time, not an uptime or network test. Every request goes
  // through the real HTTP adapter and production broker on loopback.
  const f=await fixture(t)
  const pair=['Player','Teammate']
  let turn=0, current=null, count=0, checks=0
  let sessions=new Map()
  const rotate=()=>{
    f.c={...workload(),issuedAt:f.now,expiresAt:f.now+3600000,
      accessToken:workload().accessToken+'version'+(++turn)}
    sessions=new Map(pair.map(uid=>[bearer({...claims,sub:uid,exp:Math.floor(f.now/1000)+3600}),uid]))
  }
  f.trap=async(url,o)=>{
    if(url===lookup){
      const actor=sessions.get(JSON.parse(o.body).idToken)
      assert.ok(actor)
      checks++
      return Response.json({users:[{localId:actor,validSince:String(epoch-150)}]})
    }
    if(url===source){
      assert.ok(sessions.has(o.headers.Authorization.slice(7)))
      return Response.json([{
        readTime:new Date(++f.now).toISOString(),
        found:{name:'projects/demo-nexus/databases/(default)/documents/squadRosters/'+squad,
          fields:{members:{arrayValue:{values:pair.map(stringValue=>({stringValue}))}}}}
      }])
    }
    assert.equal(url,room)
    assert.equal(o.headers.Authorization,'Bearer '+f.c.accessToken)
    if(o.method==='GET')return Response.json(current,{headers:{ETag:'"lease'+count+'"'}})
    assert.equal(o.method,'PUT')
    assert.equal(o.headers['If-Match'],'"lease'+count+'"')
    current=JSON.parse(o.body)
    count++
    return Response.json(current)
  }
  for(let tick=0;tick<560;tick++){
    f.now=time+tick*7000
    if(!tick||tick===500)rotate()
    if(current)assert.ok(current.expiresAt>f.now)
    const answers=await Promise.all([...sessions.keys()].map(token=>f.send({headers:{Authorization:'Bearer '+token}})))
    assert.deepEqual(answers.map(r=>r.code),[200,200])
    assert.equal(current.expiresAt,f.now+15000)
    assert.deepEqual(Object.keys(current.members).sort(),pair)
    f.calls.length=0
  }
  assert.equal(count,1120)
  assert.equal(checks,count)
  assert.equal(turn,2)
  const deadline=current.expiresAt
  f.c.expiresAt=f.now
  assert.equal((await f.send({method:'GET'})).code,503)
  const token=[...sessions.keys()][0]
  assert.equal((await f.send({headers:{Authorization:'Bearer '+token}})).code,503)
  f.now+=15001
  assert.equal(current.expiresAt,deadline)
  assert.ok(current.expiresAt<f.now)
  assert.equal(checks,1120)
  assert.equal(count,1120)
})
