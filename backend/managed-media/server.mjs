// The platform terminates TLS. Bearer-bearing requests are accepted only on the approved hostname.
import {createServer} from 'node:http'
import {pathToFileURL} from 'node:url'
import {environment,loadRestrictedInputs} from './backend/hosted/policy.mjs'
import {limitAdmissions} from './backend/hosted/Admission.mjs'
const nocache={'cache-control':'private, no-store','x-content-type-options':'nosniff','referrer-policy':'no-referrer'}
function end(res,code,text='') {
  if(!res.headersSent)res.writeHead(code,{...nocache,'content-type':'text/plain','connection':'close'})
  res.end(text)
}
export function route(host,handler){
 const media=handler && limitAdmissions(handler)
 return (req,res)=>{
  if (req.url==='/livez' && req.method==='GET' && !req.headers.authorization) return end(res,200,'up')
  if(req.headers.host!==host || req.headers['x-forwarded-proto']!=='https' ||
     ['host','x-forwarded-proto','authorization','content-length'].some(k=>req.headersDistinct[k]?.length>1) ||
     req.headers.cookie || req.headers.origin) return end(res,403)
  if(!media)return end(res,503)
  if(req.url==='/healthz' && req.method==='GET' && !req.headers.authorization) return end(res,200,'nexus-media-ready-v1')
  if(!/^\/[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/.test(req.url) ||
     !['GET','PUT'].includes(req.method))return end(res,404)
  if(!req.headers.authorization)return end(res,401)
  if(req.headers.expect || req.headers['content-encoding'])return end(res,400)
  if(req.method==='PUT' && Number(req.headers['content-length'])>8388608)return end(res,413)
  Promise.resolve(media(req,res)).catch(()=>{if(!res.destroyed)end(res,502)})
 }
}
export function serverFor(config,handler){
 const server=createServer({maxHeaderSize:16384,headersTimeout:12000,requestTimeout:60000,
   keepAliveTimeout:4000,connectionsCheckingInterval:5000},route(config.host,handler))
 server.maxConnections=18
 server.maxRequestsPerSocket=24
 server.on('clientError',(_,socket)=>socket.destroy())
 server.on('checkContinue',(_,res)=>end(res,417))
 server.setTimeout(140000,socket=>socket.destroy())
 return server
}
async function launch(){
 if (Number(process.versions.node.split('.')[0])!==24)throw Error()
 const config=environment(process.env)
 let media
 if(config.active){
  const data=loadRestrictedInputs()
  // Import after the fixed-project guard sets the live project for Firestore paths.
  const {hostedAccess,scopedStorage,mediaHandler}=await import('./backend/hosted/Gateway.mjs')
  media=mediaHandler(hostedAccess(data.firebaseWebApiKey),scopedStorage({
    ...data,keyName:'NEXUS-Backend',preset:'nexus_highlights_signed'
  }),config.host)
 }
 const server=serverFor(config,media)
 server.on('error',()=>{console.error('Listener unavailable');process.exitCode=1})
 server.listen(config.port,'0.0.0.0',()=>console.log(config.active?'Media listener ready':'Reservation only. Media disabled.'))
 function shutdown(){server.close();setTimeout(()=>server.closeAllConnections(),12000).unref()}
 process.once('SIGTERM',shutdown);process.once('SIGINT',shutdown)
}
if(process.argv[1] && pathToFileURL(process.argv[1]).href===import.meta.url)
 launch().catch(()=>{console.error('Startup refused. Verify runtime, approved host and restricted server file.');process.exitCode=1})
