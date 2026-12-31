// One optional service at the existing pinned HTTPS origin. No listeners on import.
// Neither the media-only deployment nor an app bundle can enable this entry point.
import {readFileSync,lstatSync,realpathSync} from 'node:fs'
import {createPrivateKey,X509Certificate} from 'node:crypto'
import {createServer} from 'node:http'
import {JWT} from 'google-auth-library'
import {environment,validate} from '../managed-media/backend/hosted/policy.mjs'
import {route} from '../managed-media/server.mjs'
import {project,requireOperatorTarget} from './policy.mjs'
import {hostedAccess,scopedStorage,mediaHandler} from './Gateway.mjs'
import {verifiedFirebaseLookup} from './HostedSquads/broker.mjs'
import {attachedGrants} from './HostedSquads/service.mjs'
import {trustedRequest} from './HostedCoach/worker.mjs'
import {actionEndpoint,processor} from './actions.mjs'

const approved=JSON.parse(readFileSync(new URL('./media-origin.json',import.meta.url),'utf8')).host
const day=86400000
function need(ok){if(!ok)throw Error('SERVICE_UNAVAILABLE')}
function privateFile(name,limit){
  const file='/etc/secrets/'+name
  const st=lstatSync(file)
  need(st.isFile()&&realpathSync(file)===file&&st.size>0&&st.size<=limit)
  return readFileSync(file,'utf8')
}

// This deliberately accepts neither a console-exported permanent key nor
// a developer refresh token. Google must have registered the public certificate.
// The operator must independently confirm the same expiry and bound IAM grants.
export function lifetime(start,end,now){
  need([start,end,now].every(Number.isFinite)&&start<=now&&end>now+120000&&
    end>start&&end-start<=31*day)
}
export function rotating(credential,end,clock=Date.now){
  let current,pending
  return async function shortLived(){
    const now=clock()
    need(Number.isFinite(end)&&now+120000<end)
    if(current&&current.expiresAt>now+90000)return current
    if(!pending){
      pending=Promise.resolve().then(()=>credential.authorize()).then(t=>{
        need(typeof t.access_token==='string'&&/^ya29\.[\w.~-]{20,4096}$/.test(t.access_token)&&
          Number.isSafeInteger(t.expiry_date)&&t.expiry_date>clock()+90000&&t.expiry_date<=now+3600000+10000)
        current=Object.freeze({accessToken:t.access_token,issuedAt:now,
          expiresAt:Math.min(end,t.expiry_date,now+3600000)})
        return current
      }).finally(()=>{pending=undefined})
    }
    return pending
  }
}
function workload(){
  const pem=privateFile('assessment.pem',8192)
  const cert=new X509Certificate(privateFile('assessment.crt',8192))
  const key=createPrivateKey(pem)
  need(key.asymmetricKeyType==='rsa'&&key.asymmetricKeyDetails?.modulusLength>=2048&&cert.checkPrivateKey(key))
  const end=Date.parse(cert.validTo)
  lifetime(Date.parse(cert.validFrom),end,Date.now())
  const issuer=new JWT({email:'nexus-assessment@'+project+'.iam.gserviceaccount.com',key:pem,
    scopes:['https://www.googleapis.com/auth/cloud-platform','https://www.googleapis.com/auth/firebase.database',
      'https://www.googleapis.com/auth/userinfo.email']})
  // Bound token exchange time. Failure stops worker requests, never authorization checks.
  const bounded={authorize:async()=>{
    let timer
    try{return await Promise.race([issuer.authorize(),new Promise((_,reject)=>{
      timer=setTimeout(()=>reject(Error('WORKER_OFFLINE')),12000)
    })])}finally{clearTimeout(timer)}
  }}
  return rotating(bounded,end)
}

export function dispatch(host,media,grants,actions){
  const base=route(host,media)
  return (req,res)=>{
    const target=req.url==='/v1/squad-grants'?grants:req.url==='/v1/resolve'?actions:null
    if(!target)return base(req,res)
    const h=req.headersDistinct
    const close=code=>{if(!res.headersSent&&!res.destroyed)
      res.writeHead(code,{'Cache-Control':'private, no-store','Connection':'close'}).end()}
    if(h.host?.length!==1||h.host[0]!==host||h['x-forwarded-proto']?.length!==1||
       h['x-forwarded-proto'][0]!=='https'||h.cookie||h.origin||h.expect||
       h.authorization?.length>1||h['content-length']?.length>1)return close(403)
    Promise.resolve().then(()=>target(req,res)).catch(()=>close(503))
  }
}

const unavailable=(_req,res)=>{
  if(!res.destroyed && !res.headersSent)res.writeHead(503,{'Cache-Control':'no-store','Connection':'close'}).end()
}

// Keep a valid, separately authorized media service usable if the worker
// identity expires. No pending action or squad entry may claim success.
export function gatedWorkers(start,clock=Date.now){
  let work,checking,retryAt=0
  async function prepare(){
    if(clock()<retryAt)throw Error('WORKER_OFFLINE')
    if(!checking)checking=Promise.resolve().then(async()=>{
      try{
        work??=start()
        await work.ready()
        return work
      }catch{
        retryAt=clock()+30000
        throw Error('WORKER_OFFLINE')
      }finally{checking=undefined}
    })
    return checking
  }
  const bind=which=>async(req,res)=>{
    if(!['GET','POST'].includes(req.method))return res.writeHead(405,{'Cache-Control':'no-store'}).end()
    if(req.method==='POST'&&!req.headers.authorization)return res.writeHead(401,{'Cache-Control':'no-store'}).end()
    try{
      const ready=await prepare()
      if(!res.destroyed && !req.aborted)await ready[which](req,res)
    }catch{return unavailable(req,res)}
  }
  return {grants:bind('grants'),actions:bind('actions')}
}

export function gateRenewal(mint,authorize){
  let last
  return async()=>{
    const token=await mint()
    if(last!==token){
      // Check cloud billing, project and default DB region before every new
      // credential can reach the grant writer, including after OAuth renewal.
      await authorize(token)
      last=token
    }
    return token
  }
}

export async function serve(){
  requireOperatorTarget()
  const config=environment(process.env)
  need(config.active&&config.host===approved&&Number(process.versions.node.split('.')[0])===24)
  const data=validate(privateFile('nexus-media.json',8192))
  need(data.project===project)
  const key=data.firebaseWebApiKey
  const media=mediaHandler(hostedAccess(key),scopedStorage({...data,
    keyName:'NEXUS-Backend',preset:'nexus_highlights_signed'}),approved)
  const {grants,actions}=gatedWorkers(()=>{
    const renew=gateRenewal(workload(),token=>trustedRequest('progress',token.accessToken))
    const requestFor=async scope=>trustedRequest(scope,(await renew()).accessToken)
    const grants=attachedGrants({host:approved,key,renew})
    const verify=verifiedFirebaseLookup(async(token,signal)=>{
      const response=await fetch('https://identitytoolkit.googleapis.com/v1/accounts:lookup',{
        method:'POST',redirect:'error',signal,headers:{'Content-Type':'application/json',
          'X-Goog-Api-Key':key,'X-Ios-Bundle-Identifier':'BP.NEXUS.Sprint2'},
        body:JSON.stringify({idToken:token})})
      if(!response.ok){await response.body?.cancel();return {status:response.status}}
      return {status:response.status,redirected:response.redirected,users:(await response.json()).users}
    })
    const actions=actionEndpoint(processor({verify,requestFor}))
    return {ready:renew,grants,actions}
  })
  const server=createServer({maxHeaderSize:16384,headersTimeout:12000,requestTimeout:60000,
    keepAliveTimeout:4000,connectionsCheckingInterval:5000},dispatch(approved,media,grants,actions))
  server.maxConnections=18
  server.maxRequestsPerSocket=24
  server.setTimeout(140000,socket=>socket.destroy())
  server.on('clientError',(_,socket)=>socket.destroy())
  server.on('checkContinue',(_,res)=>res.writeHead(417).end())
  server.on('error',()=>{process.exitCode=1})
  const close=()=>{server.close();setTimeout(()=>server.closeAllConnections(),12000).unref()}
  process.once('SIGTERM',close);process.once('SIGINT',close)
  server.listen(config.port,'0.0.0.0',()=>console.log('Assessment endpoint ready.'))
  return server
}
