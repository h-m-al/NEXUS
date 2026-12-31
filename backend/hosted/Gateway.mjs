// This Windows operator module has no default credentials, administrative client or emulator fallback.
import {createHash} from 'node:crypto'
import {createServer} from 'node:https'
import {cloudMedia} from '../media/highlight-gateway.mjs'
import {uploadClip} from '../media/upload-clip.mjs'

export const limit = 8 * 1024 * 1024
export const authority = 'nexus-media.test:9443'
import {project, requireOperatorTarget} from './policy.mjs'
const preset = 'nexus_highlights_signed'
const folder = 'nexus/community'
const documents = 'projects/' + project + '/databases/(default)/documents/communityHighlights/'
const clipID = /^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/
function check(condition, status=502) {
  if (!condition) throw Object.assign(new Error('Media request rejected'), {status})
}
async function bounded(stream, max, status) {
  const buffers=[]
  let n=0
  for await (const chunk of stream) {
    n+=chunk.length
    check(n<=max,status)
    buffers.push(Buffer.from(chunk))
  }
  return Buffer.concat(buffers,n)
}
async function responseJSON(response) {
  check(response.ok && response.body)
  return JSON.parse((await bounded(response.body,128*1024,502)).toString('utf8'))
}

// Structural checks, not a video decoder. The provider must also identify an MP4 video.
export function checkClip(bytes) {
  check(Buffer.isBuffer(bytes) && bytes.length<=limit,413)
  let budget=4096
  function boxes(begin, end, depth=0) {
    const list=[]
    for (let p=begin;p<end;) {
      check(p+8<=end && --budget>0 && depth<=3,422)
      let size=bytes.readUInt32BE(p), start=p+8
      const name=bytes.toString('latin1',p+4,p+8)
      if (size===1) {
        check(p+16<=end,422)
        size=Number(bytes.readBigUInt64BE(p+8))
        start+=8
      } else if (size===0) size=end-p
      check(p+size<=end && p+size>=start,422)
      const children=['moov','trak','mdia'].includes(name) ? boxes(start,p+size,depth+1) : []
      list.push({name,start,end:p+size,children})
      p+=size
    }
    return list
  }
  const top=boxes(0,bytes.length), brand=top[0]
  check(brand?.name==='ftyp' && brand.end-brand.start>=8,422)
  const supported=['isom','mp41','mp42','avc1','M4V ','iso2','iso3','iso4','iso5','iso6','iso7','iso8','iso9']
  check(supported.includes(bytes.toString('latin1',brand.start,brand.start+4)),422)
  check(top.some(b=>b.name==='mdat' && b.end>b.start) &&
    top.some(b=>b.name==='moov' && b.children.some(t=>t.name==='trak' &&
      t.children.some(m=>m.name==='mdia' && m.children.some(h=>h.name==='hdlr' &&
        h.end>=h.start+12 && bytes.toString('latin1',h.start+8,h.start+12)==='vide')))),422)
}

export function scopedStorage(config, transport=fetch) {
  if (transport===fetch) requireOperatorTarget()
  check(config.project===project && config.keyName==='NEXUS-Backend' && config.preset===preset &&
    /^[a-z0-9][a-z0-9_-]{0,62}$/.test(config.cloudName) && /^\d{8,32}$/.test(config.apiKey) &&
    /^[!-~]{16,128}$/.test(config.apiSecret))
  const api='https://api.cloudinary.com/v1_1/'+config.cloudName+'/video/'
  const original=cloudMedia(config,async (address,options)=>{
    const u=new URL(address)
    if (u.origin+u.pathname===api+'download') {
      check(options.redirect==='manual' && u.searchParams.get('type')==='authenticated' &&
        u.searchParams.get('format')==='mp4' && u.searchParams.get('public_id')?.startsWith(folder+'/'))
    } else {
      check(options.redirect==='error' && u.origin==='https://res.cloudinary.com' &&
        !u.username && !u.password && u.pathname.startsWith('/'+config.cloudName+'/') &&
        !u.searchParams.has('api_key') && !u.searchParams.has('api_secret'))
    }
    const answer=await transport(address,options)
    if (answer.ok) check(Number(answer.headers.get('content-length')??0)<=limit)
    return answer
  })
  async function get(id) {
    check(clipID.test(id),400)
    const bytes=await original.get(id)
    checkClip(bytes)
    return bytes
  }
  return {get, async put(id,bytes) {
    check(clipID.test(id),400)
    checkClip(bytes)
    const result=await uploadClip(id,bytes,config,{privateClip:true,transport:async (url,options)=>{
      const form=options.body
      check(url===api+'upload' && options.method==='POST' && options.redirect==='error' &&
        form.get('public_id')===folder+'/'+id && form.get('upload_preset')===preset &&
        form.get('type')==='authenticated' && form.get('overwrite')==='false')
      // A public-ID prefix does not choose a Media Library folder in dynamic mode.
      // Re-sign the extended form using Cloudinary's lexicographic SHA-256 convention.
      form.set('asset_folder',folder)
      form.set('use_asset_folder_as_public_id_prefix','false')
      form.set('allowed_formats','mp4')
      const signed=[...form.keys()].filter(k=>!['api_key','file','signature'].includes(k)).sort()
      const text=signed.map(k=>k+'='+form.get(k)).join('&')
      form.set('signature',createHash('sha256').update(text).update(config.apiSecret).digest('hex'))
      const answer=await transport(url,options)
      if (!answer.ok) {
        await answer.body?.cancel()
        check(false,answer.status===429 ? 429 : 502)
      }
      const data=await responseJSON(answer)
      check(data.asset_folder===folder && (data.existing===undefined || typeof data.existing==='boolean'))
      check(data.existing===true || (data.bytes===bytes.length && data.overwritten!==true))
      return Response.json(data)
    }})
    if (result.existing) check((await get(id)).equals(bytes),409)
    // After a lost acknowledgement the Swift client retrieves this exact ID and compares bytes.
  }}
}

// Firebase validates the bearer, then Firestore applies the published rules on every read.
// Do not derive authority merely by decoding the token, or use operator OAuth in place of it.
export function hostedAccess(key,transport=fetch) {
  if (transport===fetch) requireOperatorTarget()
  check(/^AIza[A-Za-z0-9_-]{35}$/.test(key))
  const lookup='https://identitytoolkit.googleapis.com/v1/accounts:lookup?key='+encodeURIComponent(key)
  return async (authorization,id)=>{
    const token=authorization.slice(7)
    check(/^Bearer [A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$/.test(authorization),401)
    const answer=await transport(lookup,{method:'POST',redirect:'error',signal:AbortSignal.timeout(10000),
      headers:{'Content-Type':'application/json','X-Ios-Bundle-Identifier':'BP.NEXUS.Sprint2'},
      body:JSON.stringify({idToken:token})})
    check(answer.ok,[400,401,403].includes(answer.status)?401:502)
    const who=await responseJSON(answer)
    check(who.users?.length===1,401)
    const user=who.users[0]
    let claims
    try { claims=JSON.parse(Buffer.from(token.split('.')[1],'base64url').toString('utf8')) } catch {check(false,401)}
    check(!user.disabled && !!user.localId && user.localId===claims.sub && claims.aud===project &&
        claims.iss==='https://securetoken.google.com/'+project && claims.exp>Date.now()/1000 &&
        Number.isFinite(claims.auth_time) && claims.auth_time>=Number(user.validSince??0),401)
    const path=documents+id
    const document=await transport('https://firestore.googleapis.com/v1/'+path,{
      headers:{authorization},redirect:'error',signal:AbortSignal.timeout(10000)})
    check(document.ok,[401,403,404].includes(document.status)?document.status:502)
    const data=await responseJSON(document)
    check(data.name===path && data.updateTime && data.fields?.ownerUID?.stringValue)
    return {uid:user.localId,reviewer:claims.moderator===true,owner:data.fields.ownerUID.stringValue,
      state:data.fields.status?.stringValue,version:data.updateTime}
  }
}

export function mediaHandler(access,storage,expectedHost=authority) {
  // Keep hard per-session ceilings for the classroom. The independently hosted service
  // uses the same burst limits per minute, so its capacity recovers without a restart.
  let start=Date.now()
  const deployed=expectedHost!==authority
  let active=0, writes=0, reads=0
  const inflight=new Set()
  return async (req,res)=>{
    res.setHeader('Cache-Control','private, no-store, max-age=0')
    res.setHeader('X-Content-Type-Options','nosniff')
    let locked, counted=false
    try {
      const id=req.url.slice(1), put=req.method==='PUT'
      check(req.url[0]==='/' && id.length===36 && clipID.test(id) && (put || req.method==='GET'),404)
      check(req.headers.host===expectedHost && !req.headers.origin && !req.headers['content-encoding'],400)
      if (deployed && Date.now()-start>=60000) {
        start=Date.now()
        reads=0
        writes=0
      }
      check(active<3,429)
      active++;counted=true
      const bearer=req.headers.authorization??''
      check(/^Bearer [^\s]{1,8192}$/.test(bearer),401)
      const length=Number(req.headers['content-length']??0)
      check(length<=limit,413)
      if (put) check(req.headers['content-type']==='video/mp4',415)
      else check(length===0 && !req.headers['transfer-encoding'],400)
      const current=async ()=>{
        const item=await access(bearer,id)
        check(item.uid && item.owner && item.version,403)
        if (put) check(item.uid===item.owner && item.state==='draft',403)
        else check(item.state==='approved' || (item.state==='draft' && item.uid===item.owner) ||
          (item.state==='pending' && (item.uid===item.owner || item.reviewer===true)),403)
        return item
      }
      const before=await current()
      const unchanged=async ()=>{
        const after=await current()
        check(after.version===before.version && after.uid===before.uid && after.state===before.state &&
              after.owner===before.owner && !req.aborted && !res.destroyed,409)
      }
      if (put) {
        check(!inflight.has(id),409)
        inflight.add(id);locked=id
        const bytes=await bounded(req,limit,413)
        checkClip(bytes)
        await unchanged()
        check(++writes<=12,429)
        await storage.put(id,bytes)
        await unchanged()
        res.writeHead(204).end()
      } else {
        check(++reads<=60,429)
        const bytes=await storage.get(id)
        checkClip(bytes)
        await unchanged()
        res.writeHead(200,{'Content-Type':'video/mp4','Content-Length':bytes.length})
        res.end(bytes)
      }
    } catch (error) {
      if (!res.headersSent && !res.destroyed) {
        const code=[400,401,403,404,409,413,415,422,429].includes(error?.status) ? error.status : 502
        res.writeHead(code,{'Connection':'close'}).end()
      } else res.destroy()
    } finally {
      if (locked) inflight.delete(locked)
      if (counted) active--
    }
  }
}

export function httpsGateway(tls,peer,handler) {
  requireOperatorTarget()
  const server=createServer({...tls,minVersion:'TLSv1.2',requestTimeout:60000,headersTimeout:12000,
      keepAliveTimeout:3000,maxHeaderSize:12288},(req,res)=>{
    if (req.socket.remoteAddress!==peer || req.socket.servername!==authority.split(':')[0]) {
      return res.writeHead(403,{Connection:'close'}).end()
    }
    return handler(req,res)
  })
  server.on('connection',socket=>{ if (socket.remoteAddress!==peer) socket.destroy() })
  server.maxConnections=10
  server.maxRequestsPerSocket=20
  server.setTimeout(100000, socket=>socket.destroy())
  return server
}
