// The HTTPS proxy and media handler keep performing all original checks.
// Fixed memory and a monotonic clock. Limit attempts before Firebase costs a read.
import { performance } from 'node:perf_hooks'
export function checkedInput(raw,project) {
  const fields=['apiKey','apiSecret','cloudName','firebaseWebApiKey','project']
  const data=JSON.parse(raw)
  if(!data || typeof data!=='object' || Array.isArray(data) ||
     Object.keys(data).sort().join(',')!==fields.join(',') ||
     fields.some(key=>typeof data[key]!=='string') || data.project!==project ||
     !/^AIza[A-Za-z0-9_-]{35}$/.test(data.firebaseWebApiKey) ||
     !/^[a-z0-9][a-z0-9_-]{0,62}$/.test(data.cloudName) ||
     !/^\d{8,32}$/.test(data.apiKey) || !/^[!-~]{16,128}$/.test(data.apiSecret))
    throw Error('MEDIA_INPUT_REQUIRED')
  return data
}
export function limitAdmissions(serve,clock=()=>performance.now()) {
  const uploads=[], downloads=[]
  return (req,res)=>{
    const put=req.method==='PUT'
    if((put || req.method==='GET') && req.headers.authorization) {
      const q=put ? uploads : downloads, cap=put ? 12 : 60
      const now=clock()
      while(q.length && q[0]<=now-60000) q.shift()
      if(q.length>=cap) {
        res.writeHead(429,{'Connection':'close','Cache-Control':'private, no-store',
          'Retry-After':String(Math.max(1,Math.ceil((q[0]+60000-now)/1000)))}).end()
        return
      }
      q.push(now)
    }
    return serve(req,res)
  }
}
