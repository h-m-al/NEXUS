// Separate same-host HTTP upstream. Only operate.mjs may activate a real target.
// The TLS proxy must replace Host and X-Forwarded-Proto, with access logs off.
import {createServer} from 'node:http'
import * as fs from 'node:fs'
import {dirname,isAbsolute,relative,resolve,sep} from 'node:path'
import {fileURLToPath} from 'node:url'
import {requireOperatorTarget} from '../policy.mjs'
import {approvedHost} from '../CloudMedia.mjs'
import {PROJECT,validateId} from './worker.mjs'
import {makeBroker,verifiedFirebaseLookup} from './broker.mjs'

const route='/v1/squad-grants'
const originFile=new URL('../media-origin.json',import.meta.url)
const application=fileURLToPath(new URL('../../../',import.meta.url))
const lookupURL='https://identitytoolkit.googleapis.com/v1/accounts:lookup'
const source='https://firestore.googleapis.com/v1/projects/'+PROJECT+'/databases/(default)/documents:batchGet'
const database='https://'+PROJECT+'-default-rtdb.europe-west1.firebasedatabase.app/squadLounges/'
const etagPattern=/^(?:null_etag|"[A-Za-z0-9+/_.=-]{1,256}")$/
const decode=bytes=>JSON.parse(new TextDecoder('utf-8',{fatal:true}).decode(bytes))
function requireOK(ok) { if (!ok) throw Error('SQUAD_SERVICE_UNAVAILABLE') }

// Run as a dedicated non-root POSIX user. Only a trusted external issuer may
// write this directory. Refresh with atomic rename, never truncate in place.
export function readPrivateFile(path,io=fs,uid=process.getuid?.()) {
  const bytes=Buffer.alloc(8193)
  let fd
  try {
    requireOK(Number.isSafeInteger(uid) && uid>0 && typeof path==='string' && isAbsolute(path) &&
      path===resolve(path) && path===io.realpathSync(path) && io.constants.O_NOFOLLOW)
    const delta=relative(io.realpathSync(application),path)
    requireOK(delta.startsWith('..'+sep) || isAbsolute(delta))
    const parent=dirname(path)
    for (let dir=parent;;dir=dirname(dir)) {
      const info=io.lstatSync(dir)
      requireOK(info.isDirectory() && (info.uid===0 || info.uid===uid) && !(info.mode & 0o022))
      if (dir===parent) requireOK(info.uid===uid && (info.mode & 0o7777)===0o700)
      if (dirname(dir)===dir) break
    }
    fd=io.openSync(path,io.constants.O_RDONLY | io.constants.O_NOFOLLOW | io.constants.O_NONBLOCK)
    const info=io.fstatSync(fd)
    requireOK(info.isFile() && info.uid===uid && info.nlink===1 &&
      [0o400,0o600].includes(info.mode & 0o7777) && info.size>0 && info.size<bytes.length)
    requireOK(io.readSync(fd,bytes,0,bytes.length,0)===info.size)
    return decode(bytes.subarray(0,info.size))
  } catch { throw Error('SQUAD_WORKLOAD_REQUIRED') }
  finally {
    bytes.fill(0)
    if (fd!==undefined) io.closeSync(fd)
  }
}

// The issuer must supply a dedicated, least-privilege RTDB workload token.
// Metadata is a local safety check, not proof of IAM scope or token lifetime.
function credentials(read,host,now) {
  const c=read()
  requireOK(c && Object.keys(c).sort().join(',')==='accessToken,expiresAt,firebaseWebApiKey,host,issuedAt,project' &&
    c.project===PROJECT && c.host===host && typeof c.firebaseWebApiKey==='string' &&
    /^AIza[A-Za-z0-9_-]{35}$/.test(c.firebaseWebApiKey) &&
    typeof c.accessToken==='string' && /^ya29\.[A-Za-z0-9._~-]{20,4096}$/.test(c.accessToken) &&
    Number.isSafeInteger(c.issuedAt) && Number.isSafeInteger(c.expiresAt) &&
    c.issuedAt<=now && c.expiresAt>now+10000 && c.expiresAt-c.issuedAt<=3600000)
  return c
}

async function bounded(stream,max) {
  const bytes=[]
  let size=0
  for await (const chunk of stream) {
    size+=chunk.length
    requireOK(size<=max)
    bytes.push(Buffer.from(chunk))
  }
  return Buffer.concat(bytes,size)
}
async function upstream(transport,url,options) {
  options.signal.throwIfAborted()
  const r=await transport(url,{...options,redirect:'error',credentials:'omit',cache:'no-store'})
  if (r.redirected!==false || (r.url && r.url!==url) || r.status!==200) {
    await r.body?.cancel()
    requireOK(r.redirected===false && (!r.url || r.url===url) && r.status===412 && options.method==='PUT')
    return {status:412}
  }
  return {status:200,data:decode(await bounded(r.body,65536)),etag:r.headers.get('etag')}
}

function adapter({read,host,transport,clock,embedded=false}) {
  const workload=()=>credentials(read,host,clock())
  const verifyIdToken=verifiedFirebaseLookup(async (token,signal)=>{
    const {data}=await upstream(transport,lookupURL,{method:'POST',signal,
      headers:{'Content-Type':'application/json','X-Goog-Api-Key':workload().firebaseWebApiKey,
        'X-Ios-Bundle-Identifier':'BP.NEXUS.Sprint2'},
      body:JSON.stringify({idToken:token})})
    return {status:200,redirected:false,users:data.users}
  },clock)
  // Never forward the operator credential to Identity Toolkit or Firestore.
  // Never take a target, arbitrary key, roster, duration or ETag from the caller.
  function publish(room,signal,value,etag) {
    requireOK(room.startsWith('voice-') && validateId(room.slice(6)))
    const url=database+room+'.json'
    const headers={Authorization:'Bearer '+workload().accessToken}
    if (value===undefined) return upstream(transport,url,{method:'GET',signal,
      headers:{...headers,'X-Firebase-ETag':'true'}})
    requireOK(typeof etag==='string' && etagPattern.test(etag))
    return upstream(transport,url,{method:'PUT',signal,
      headers:{...headers,'If-Match':etag,'Content-Type':'application/json'},body:JSON.stringify(value)})
  }
  const grant=makeBroker({clock,verifyIdToken,
    transport:(url,options)=>{
      requireOK(url===source && options.method==='POST' && options.redirect==='error')
      return transport(source,{...options,credentials:'omit',cache:'no-store'})
    },
    writer:{read:(room,signal)=>publish(room,signal),
      put:(room,value,etag,signal)=>publish(room,signal,value,etag)}
  })
  return async function handle(req,res) {
    const controller=new AbortController()
    const timer=setTimeout(()=>{controller.abort();res.destroy()},4700)
    function stop() { clearTimeout(timer);controller.abort() }
    res.once('close',stop)
    res.once('finish',stop)
    function reply(code,text='',type='text/plain') {
      if (!res.destroyed && !controller.signal.aborted) {
        res.writeHead(code,{'Cache-Control':'no-store','Connection':'close',
          'X-Content-Type-Options':'nosniff','Content-Type':type+'; charset=utf-8'})
        res.end(text)
      }
    }
    try {
      const h=req.headersDistinct
      const single=key=>h[key]?.length===1 ? h[key][0] : undefined
      if ((!embedded && req.socket.remoteAddress!=='127.0.0.1') || single('host')!==host ||
          single('x-forwarded-proto')!=='https') return reply(403)
      if (req.url!==route) return reply(404)
      if (h['transfer-encoding'] || h['content-encoding'] || h.expect) return reply(400)
      if (req.method==='GET') {
        if (h.authorization || (h['content-length'] && single('content-length')!=='0')) return reply(400)
        workload()
        return reply(200,'nexus-squad-grants-v1')
      }
      if (req.method!=='POST') return reply(405)
      const authorization=single('authorization')
      if (!authorization) return reply(401)
      const length=single('content-length')
      if (!/^application\/json(?:;\s*charset=utf-8)?$/i.test(single('content-type')??'') ||
          !/^[1-9]\d{0,2}$/.test(length??'') || Number(length)>192) return reply(400)
      const raw=await bounded(req,192)
      // Strict single-field grammar rejects duplicate keys and invalid UTF-8.
      const match=/^\s*\{\s*"squad"\s*:\s*"([a-zA-Z0-9-]{1,64})"\s*\}\s*$/.exec(raw.toString('latin1'))
      if (!match || raw.length!==Number(length) || /[^\x20-\x7e\t\r\n]/.test(raw.toString('latin1'))) return reply(400)
      workload()
      const result=await grant({authorization,squad:match[1]},controller.signal)
      if (!result.ok) return reply(({BAD_REQUEST:400,DENIED:403,RECHECK:409,BUSY:429})[result.code]??503)
      return reply(200,JSON.stringify({ok:true,expiresAt:result.expiresAt}),'application/json')
    } catch { return reply(503) }
  }
}

// The test adapter only ever resolves demo-nexus, with explicit doubles.
export function isolatedHandler({read,host,transport,clock=Date.now}) {
  requireOK(PROJECT==='demo-nexus' && typeof transport==='function' && transport!==globalThis.fetch)
  return adapter({read,host:approvedHost(host),transport,clock})
}

export function startService({credentialsPath}={}) {
  requireOperatorTarget()
  const host=approvedHost(decode(fs.readFileSync(originFile)).host)
  const read=()=>readPrivateFile(credentialsPath)
  credentials(read,host,Date.now())
  const serve=adapter({read,host,transport:fetch,clock:Date.now})
  const server=createServer({requestTimeout:5000,headersTimeout:3000,connectionsCheckingInterval:1000,
    maxHeaderSize:12288,keepAliveTimeout:1000},serve)
  server.maxConnections=12
  server.maxRequestsPerSocket=1
  server.setTimeout(6000,socket=>socket.destroy())
  server.on('clientError',(_,socket)=>socket.destroy())
  server.on('error',()=>{process.exitCode=1})
  server.listen(8792,'127.0.0.1')
  return server
}

// Only the pinned managed listener can attach this route. It reuses the
// original authentication, roster verification, caps and conditional writes.
export function attachedGrants({host,key,renew}){
  requireOperatorTarget()
  requireOK(approvedHost(host)===decode(fs.readFileSync(originFile)).host &&
    process.env.RENDER==='true' && process.env.RENDER_EXTERNAL_HOSTNAME===host &&
    process.env.NEXUS_APPROVED_HOST===host && process.env.NEXUS_STAGE==='serve' &&
    process.env.RENDER_SERVICE_ID===process.env.NEXUS_APPROVED_SERVICE &&
    /^srv-[a-z0-9]+$/.test(process.env.RENDER_SERVICE_ID||''))
  let credential
  const handle=adapter({read:()=>credential,host,clock:Date.now,transport:fetch,embedded:true})
  return async function respond(req,res){
    const fresh=await renew()
    credential={...fresh,project:PROJECT,host,firebaseWebApiKey:key}
    return handle(req,res)
  }
}
