// Separate hosted entry point. Never bind the private classroom server to the Internet.
// A same-machine HTTPS proxy must overwrite Host and X-Forwarded-Proto.
import {createServer} from 'node:http'
import {readFileSync} from 'node:fs'
import {project,requireOperatorTarget} from './policy.mjs'
import {hostedAccess,scopedStorage,mediaHandler} from './Gateway.mjs'

export function approvedHost(host) {
  if (typeof host !== 'string' || host.length > 253 ||
      !/^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$/.test(host) ||
      /\.(test|example|invalid|internal|localhost|local)$/.test(host) ||
      /(^|\.)example\.(com|net|org)$/.test(host)) throw Error('MEDIA_HOST_REQUIRED')
  return host
}

export function proxyHandler(host,access,storage) {
  const name=approvedHost(host)
  const serve=mediaHandler(access,storage,name)
  return (req,res)=>{
    if (req.socket.remoteAddress!=='127.0.0.1' || req.headers['x-forwarded-proto']!=='https' ||
        req.headers.host!==name || req.headers.cookie || req.headers.origin ||
        ['host','x-forwarded-proto','authorization','content-length'].some(k=>req.headersDistinct?.[k]?.length>1)) {
      res.writeHead(403,{'Cache-Control':'no-store','Connection':'close'}).end()
      return
    }
    if (req.url==='/healthz' && req.method==='GET' && !req.headers.authorization) {
      res.writeHead(200,{'Cache-Control':'no-store','Content-Type':'text/plain','Connection':'close'}).end('nexus-media-ready-v1')
      return
    }
    return serve(req,res)
  }
}

export async function startMedia(mode) {
  requireOperatorTarget()
  if (!['--check','--serve'].includes(mode)) throw Error('UNSAFE_ENVIRONMENT')
  const host=approvedHost(JSON.parse(readFileSync(new URL('./media-origin.json',import.meta.url),'utf8')).host)
  if (process.stdin.isTTY) throw Error('MEDIA_INPUT_REQUIRED')
  let text=''
  for await (const bytes of process.stdin) {
    text+=bytes
    if (text.length>8192) throw Error('MEDIA_INPUT_REQUIRED')
  }
  const secrets=JSON.parse(text)
  if (secrets?.project!==project || typeof secrets.firebaseWebApiKey!=='string' ||
      !['cloudName','apiKey','apiSecret'].every(k=>typeof secrets[k]==='string')) throw Error('MEDIA_INPUT_REQUIRED')
  const serve=proxyHandler(host,hostedAccess(secrets.firebaseWebApiKey),scopedStorage({
    project, keyName:'NEXUS-Backend', preset:'nexus_highlights_signed',
    cloudName:secrets.cloudName,apiKey:secrets.apiKey,apiSecret:secrets.apiSecret
  }))
  if (mode==='--check') {
    console.log('Pinned host and private input format checked. No cloud call or listener.')
    return
  }
  const server=createServer({requestTimeout:60000,headersTimeout:12000,
    keepAliveTimeout:3000,maxHeaderSize:12288},serve)
  server.maxConnections=10
  server.maxRequestsPerSocket=20
  server.setTimeout(100000,s=>s.destroy())
  server.on('error',()=>{console.error('STOP MEDIA_LISTENER_ERROR');process.exitCode=1})
  server.listen(8791,'127.0.0.1',()=>console.log('Local upstream ready. Verify the separate HTTPS proxy and test accounts.'))
}
