import test from 'node:test'
import assert from 'node:assert/strict'
import {readFile, mkdtemp, rm} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {randomUUID, randomInt, createHash} from 'node:crypto'
import {Readable} from 'node:stream'
import {limit, authority, checkClip, scopedStorage, hostedAccess, mediaHandler} from './Gateway.mjs'

const id=randomUUID()
const clip=await readFile(new URL('../../NEXUS/Features/Discovery/Media/val-retake.mp4',import.meta.url))
const cfg={project:'demo-nexus',keyName:'NEXUS-Backend',preset:'nexus_highlights_signed',
  cloudName:'local-fixture',apiKey:String(randomInt(100000000,999999999)),apiSecret:randomUUID()}
const key='AIza'+'q'.repeat(35)
const metadata={uid:'owner',owner:'owner',state:'draft',version:'one'}
async function simulate(handler,method='GET',options={}) {
  const req=Readable.from(options.parts??[clip])
  req.headers={host:authority,authorization:'Bearer test','content-type':'video/mp4',...options.headers}
  req.method=method
  req.url=options.path??'/'+id
  const res={headers:{},setHeader(k,v){this.headers[k]=v},writeHead(n,h){this.status=n;Object.assign(this.headers,h);return this},
    end(b){this.data=b}}
  await handler(req,res)
  assert.match(res.headers['Cache-Control'],/no-store/)
  return res
}

test('MP4 structure and exact eight MiB boundary',()=>{
  const pad=Buffer.alloc(limit-clip.length)
  pad.writeUInt32BE(pad.length);pad.write('free',4)
  checkClip(Buffer.concat([clip,pad]))
  assert.throws(()=>checkClip(Buffer.alloc(limit+1)),{status:413})
  for (const bad of [clip.subarray(0,11),Buffer.from('0000ftypisom0000'),clip.subarray(0,clip.length-11)]) {
    assert.throws(()=>checkClip(bad),{status:422})
  }
})
test('private signing includes folder and immutable public ID exactly once',async()=>{
  let calls=0
  const store=scopedStorage(cfg,async (url,options)=>{
    calls++
    const f=options.body
    assert.equal(new URL(url).host,'api.cloudinary.com')
    assert.equal(options.redirect,'error')
    assert.equal(f.get('file').type,'video/mp4')
    assert.equal(f.has('api_secret'),false)
    const text='allowed_formats=mp4&asset_folder=nexus/community&overwrite=false&public_id=nexus/community/'+id+
      '&timestamp='+f.get('timestamp')+'&type=authenticated&upload_preset=nexus_highlights_signed&use_asset_folder_as_public_id_prefix=false'
    assert.ok(f.get('signature')===createHash('sha256').update(text+cfg.apiSecret).digest('hex'))
    return Response.json({type:'authenticated',resource_type:'video',public_id:f.get('public_id'),asset_folder:f.get('asset_folder'),version:1,format:'mp4',bytes:clip.length})
  })
  await store.put(id,clip)
  assert.equal(calls,1)
  assert.throws(()=>scopedStorage({...cfg,keyName:'other'},async()=>assert.fail("invalid configuration reached transport")))
  assert.throws(()=>scopedStorage({...cfg,preset:'other'},async()=>assert.fail("invalid configuration reached transport")))
  await assert.rejects(store.put('../x',clip),{status:400})
})
test('provider metadata errors or quota cannot count as an acknowledged upload',async()=>{
  for(const extra of [{asset_folder:'outside'},{type:'upload'},{public_id:'different'},{overwritten:true},{bytes:1},{format:'mov'}]){
    const store=scopedStorage(cfg,async()=>Response.json({type:'authenticated',resource_type:'video',
      public_id:'nexus/community/'+id,asset_folder:'nexus/community',version:1,format:'mp4',bytes:clip.length,...extra}))
    await assert.rejects(store.put(id,clip))
  }
  await assert.rejects(scopedStorage(cfg,async()=>new Response(null,{status:429})).put(id,clip),{status:429})
})
test('existing original is compared byte for byte and redirects stay private',async()=>{
  let payload=clip
  const store=scopedStorage(cfg,async (address,options)=>{
    if (options.method==='POST') return Response.json({type:'authenticated',public_id:'nexus/community/'+id,
      asset_folder:'nexus/community',format:'mp4',resource_type:'video',version:1,existing:true})
    const url=new URL(address)
    assert.equal(url.searchParams.get('type'),'authenticated')
    assert.equal(url.searchParams.get('public_id'),'nexus/community/'+id)
    assert.ok(url.searchParams.get('signature'))
    return new Response(payload)
  })
  await store.put(id,clip)
  payload=Buffer.from(clip);payload[payload.length-1]^=1
  await assert.rejects(store.put(id,clip),{status:409})
  for(const to of ['http://res.cloudinary.com/local-fixture/x','https://example.org/x','https://res.cloudinary.com/different/x']){
    let n=0
    await assert.rejects(scopedStorage(cfg,async()=>{n++;return Response.redirect(to)}).get(id))
    assert.equal(n,1)
  }
})
test('identity lookup plus Firestore user authorization and revocation checks',async()=>{
  const now=Math.floor(Date.now()/1000)
  const claims={sub:'owner',aud:cfg.project,iss:'https://securetoken.google.com/'+cfg.project,exp:now+300,auth_time:now}
  function bearer(c){return 'Bearer x.'+Buffer.from(JSON.stringify(c)).toString('base64url')+'.y'}
  let invalid=false, disabled=false, revoked=false, deny=false, reads=0
  const access=hostedAccess(key,async (url,opt)=>{
    if (new URL(url).hostname==='identitytoolkit.googleapis.com'){
      assert.equal(opt.redirect,'error')
      assert.equal(opt.headers['X-Ios-Bundle-Identifier'],'BP.NEXUS.Sprint2')
      if(invalid)return new Response(null,{status:400})
      return Response.json({users:[{localId:'owner',disabled,validSince:revoked?now+1:now}]})
    }
    reads++
    assert.ok(opt.headers.authorization===bearer(claims))
    if(deny)return new Response(null,{status:403})
    return Response.json({name:'projects/'+cfg.project+'/databases/(default)/documents/communityHighlights/'+id,
      fields:{status:{stringValue:'draft'},ownerUID:{stringValue:'owner'}},updateTime:'one'})
  })
  assert.deepEqual(await access(bearer(claims),id),{...metadata,reviewer:false})
  for(const bad of ['Bearer owner',bearer({...claims,exp:now-1}),bearer({...claims,aud:'other'}),bearer({...claims,sub:'other'})]){
    await assert.rejects(access(bad,id),{status:401})
  }
  disabled=true;await assert.rejects(access(bearer(claims),id),{status:401})
  disabled=false;revoked=true;await assert.rejects(access(bearer(claims),id),{status:401})
  revoked=false;invalid=true;await assert.rejects(access(bearer(claims),id),{status:401})
  assert.equal(reads,1)
  invalid=false;deny=true;await assert.rejects(access(bearer(claims),id),{status:403})
})
test('only the owner draft is writable and only approved clips reach another player',async()=>{
  let state={...metadata}
  const gateway=mediaHandler(async()=>state,{put:async()=>{},get:async()=>clip})
  for (const [status,owner,reviewer,write,read] of [
    ['draft',true,false,204,200],['draft',false,false,403,403],['draft',false,true,403,403],
    ['pending',true,false,403,200],['pending',false,true,403,200],['pending',false,false,403,403],
    ['approved',false,false,403,200],['removed',true,true,403,403],['withdrawn',true,false,403,403],['rejected',false,true,403,403]]) {
    state={...metadata,uid:owner?'owner':'another',state:status,reviewer}
    assert.equal((await simulate(gateway,'PUT')).status,write)
    const res=await simulate(gateway)
    assert.equal(res.status,read)
    assert.ok(read===200?res.data.equals(clip):!res.data)
  }
})
test('resource paths, declared and chunked size, content type and missing authorization',async()=>{
  let writes=0
  const handler=mediaHandler(async()=>metadata,{put:async()=>{writes++}})
  for (const [options,status] of [[{path:'/account/removal'},404],[{path:'/'+id+'?url=x'},404],
    [{headers:{authorization:''}},401],[{headers:{host:'invalid'}},400],[{headers:{'content-type':'video/quicktime'}},415],
    [{headers:{'content-length':String(limit+1)}},413],[{parts:[clip,Buffer.alloc(limit)]},413]]) {
    assert.equal((await simulate(handler,'PUT',options)).status,status)
  }
  assert.equal(writes,0)
})
test('mid-transfer change and upstream errors disclose no bytes or provider detail',async()=>{
  let state={...metadata}
  const handler=mediaHandler(async()=>state,{get:async()=>{state={...state,state:'withdrawn'};return clip}})
  const res=await simulate(handler)
  assert.equal(res.status,403);assert.equal(res.data,undefined)
  const broken=mediaHandler(async()=>metadata,{get:async()=>{throw Error('upstream detail')}})
  const bad=await simulate(broken)
  assert.equal(bad.status,502);assert.equal(bad.data,undefined)
})
test('concurrent duplicate PUT blocked and classroom write budget bounded',async()=>{
  let go
  const pending=new Promise(resolve=>{go=resolve})
  let start
  const ready=new Promise(resolve=>{start=resolve})
  const handler=mediaHandler(async()=>metadata,{put:async()=>{start();await pending}})
  const first=simulate(handler,'PUT')
  await ready
  assert.equal((await simulate(handler,'PUT')).status,409)
  go()
  assert.equal((await first).status,204)
  for(let n=1;n<12;n++) assert.equal((await simulate(handler,'PUT')).status,204)
  assert.equal((await simulate(handler,'PUT')).status,429)
})

if (process.env.NEXUS_LOCAL_GATEWAY_TEST==='1') test('real emulator users, rules and local bytes through draft, pending, approval and withdrawal',async()=>{
  const client=await import('../tests/client.mjs')
  client.checkEnvironment()
  const {localMedia,createGateway}=await import('../media/highlight-gateway.mjs')
  const a=await client.user(),b=await client.user(),reviewer=await client.user({reviewer:true})
  const root=await mkdtemp(join(tmpdir(),'nexus-test-'))
  const path='communityHighlights/'+id
  try {
    const access=async auth=>{
      const actor=[a,b,reviewer].find(p=>auth==='Bearer '+p.token)
      assert.ok(actor)
      const doc=await client.read(path,actor)
      if (doc.status!==200) throw Object.assign(Error('denied'),{status:doc.status})
      return {owner:doc.body.fields.ownerUID.stringValue,state:doc.body.fields.status.stringValue,
        version:doc.body.updateTime,uid:actor.uid,reviewer:actor===reviewer}
    }
    const handler=mediaHandler(access,localMedia(root))
    const fallback=createGateway({documents:'http://127.0.0.1:8080/v1/projects/demo-nexus/databases/(default)/documents',
      lookup:'http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1/accounts:lookup?key=demo-key',storage:localMedia(root)})
    const fallbackRequest=(actor,method='GET')=>simulate(fallback,method,{headers:{authorization:'Bearer '+actor.token}})
    const ask=(actor,method='GET')=>simulate(handler,method,{headers:{authorization:'Bearer '+actor.token}})
    assert.equal((await client.submit(path,a,{title:'Local test',ownerUID:a.uid,game:'VALORANT',allowComments:true,status:'draft'})).status,200)
    assert.equal((await ask(b,'PUT')).status,403)
    assert.equal((await ask(a,'PUT')).status,204)
    assert.equal((await fallbackRequest(a,'PUT')).status,204)
    assert.ok((await fallbackRequest(a)).data.equals(clip))
    assert.equal((await fallbackRequest(reviewer)).status,403)
    assert.equal((await fallbackRequest(b)).status,403)
    assert.equal((await client.write(path,a,{status:'pending'},{mask:['status']})).status,200)
    assert.equal((await ask(b)).status,403)
    assert.ok((await ask(reviewer)).data.equals(clip))
    assert.ok((await fallbackRequest(reviewer)).data.equals(clip))
    assert.equal((await fallbackRequest(b)).status,403)
    const approve=actor=>client.write(path,actor,{status:'approved',reviewedBy:actor.uid},{timestamp:'reviewedAt',mask:['status','reviewedBy','reviewedAt']})
    assert.equal((await approve(a)).status,403)
    assert.equal((await approve(reviewer)).status,200)
    assert.ok((await ask(b)).data.equals(clip))
    assert.ok((await fallbackRequest(b)).data.equals(clip))
    assert.equal((await client.write(path,a,{status:'withdrawn'},{timestamp:'withdrawnAt',mask:['status','withdrawnAt']})).status,200)
    assert.equal((await ask(b)).status,403)
    for(const actor of [a,b,reviewer]) {
      for (const send of [ask,fallbackRequest]) {
        const response=await send(actor)
        assert.equal(response.status,403)
        assert.equal(response.data,undefined)
      }
    }
    assert.ok((await localMedia(root).get(id)).equals(clip))
  } finally {await rm(root,{recursive:true,force:true})}
})

import {approvedHost,proxyHandler,startMedia} from './CloudMedia.mjs'
const liveHost='media.nexus-lab.org'
test('unconfigured public distribution cannot run a media listener',async()=>{
  await assert.rejects(startMedia('--serve'),/OPERATOR_CONFIGURATION_REQUIRED/)
  for (const s of ['','localhost','media.test','media.example.org','name.local','one.invalid','evil.foo/path',
                     'user@untrusted.net','10.0.0.1','bad.example','host.space:8999']) assert.throws(()=>approvedHost(s))
  assert.equal(approvedHost(liveHost),liveHost)
})
test('independent media upstream requires a local HTTPS proxy, exact host and a verified account',async()=>{
  let reads=0
  const gated=proxyHandler(liveHost,async()=>{reads++;return {...metadata,state:'approved'}},{get:async()=>clip})
  const route=(ip)=>async (req,res)=>{req.socket={remoteAddress:ip};return gated(req,res)}
  const local=route('127.0.0.1'), headers={host:liveHost,'x-forwarded-proto':'https'}
  const health={path:'/healthz',headers:{...headers,authorization:''}}
  const ready=await simulate(local,'GET',health)
  assert.equal(ready.status,200)
  assert.equal(ready.data,'nexus-media-ready-v1')
  assert.equal((await simulate(local,'GET',{...health,headers:{...health.headers,origin:'https://example.org'}})).status,403)
  assert.equal((await simulate(route('192.0.2.4'),'GET',health)).status,403)
  assert.equal((await simulate(route('192.0.2.4'),'GET',{headers})).status,403)
  assert.equal((await simulate(local,'GET',{headers:{host:liveHost}})).status,403)
  assert.equal((await simulate(local,'GET',{headers:{...headers,host:authority}})).status,403)
  assert.equal((await simulate(local,'GET',{headers:{...headers,authorization:''}})).status,401)
  assert.equal(reads,0)
  const res=await simulate(local,'GET',{headers})
  assert.equal(res.status,200);assert.deepEqual(res.data,clip);assert.equal(reads,2)
})
test('moderation prevents unpublished reads and revokes fresh requests through the independent route',async()=>{
  let state='pending',uid='viewer', bytes
  const serve=proxyHandler(liveHost,async()=>({...metadata,state,uid}),{
    put:async(_,data)=>{bytes=data},get:async()=>bytes})
  const handler=(req,res)=>{req.socket={remoteAddress:'127.0.0.1'};return serve(req,res)}
  const go=(method='GET')=>simulate(handler,method,{headers:{host:liveHost,'x-forwarded-proto':'https'}})
  assert.equal((await go()).status,403)
  state='draft';assert.equal((await go('PUT')).status,403)
  uid='owner';assert.equal((await go('PUT')).status,204)
  uid='viewer';state='pending';assert.equal((await go()).status,403)
  state='approved';assert.deepEqual((await go()).data,clip)
  state='removed';assert.equal((await go()).status,403)
})
