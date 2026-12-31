// Request-scoped lease checks. No network or credentials until a trusted adapter supplies them.
// Membership must always come from a fresh caller-authorized Firestore read.
import {PROJECT, lifetime, validateId, snapshot, commitSnapshot}
  from './worker.mjs'

const catalog = new Map(Object.entries({
  'rl-rotations':3, 'val-retakes':5, 'ow-dive':5, 'apex-route':3, 'rl-doubles':2, 'val-scrim':5
}))
const documents = 'projects/' + PROJECT + '/databases/(default)/documents'
const endpoint = 'https://firestore.googleapis.com/v1/' + documents + ':batchGet'
const deadline = 5500
const validUID = value => typeof value === 'string' && /^[A-Za-z0-9_-]{1,128}$/.test(value)
  && !Object.hasOwn(Object.prototype, value)

class Failure extends Error {}
function requireThat(value, code='UNAVAILABLE') {
  if (!value) throw new Failure(code)
}
function actorID(claims, now) {
  requireThat(validUID(claims?.uid) && claims.uid === claims.sub &&
    claims.iss === 'https://securetoken.google.com/' + PROJECT && claims.aud === PROJECT &&
    Number.isSafeInteger(claims.exp) && claims.exp * 1000 > now &&
    Number.isSafeInteger(claims.auth_time) && claims.auth_time > 0 &&
    claims.auth_time * 1000 <= now && !claims.firebase?.tenant, 'DENIED')
  return claims.uid
}

// mirror hostedAccess()'s Firebase account lookup. The injected adapter must ONLY
// call Identity Toolkit accounts:lookup with the user's ID token, pinned project,
// HTTPS, redirect refusal and no operator OAuth. A decoded JWT is never authority.
export function verifiedFirebaseLookup(lookup,clock=Date.now) {
  return async function verifyIdToken(token,checkRevoked,signal) {
    requireThat(checkRevoked===true && typeof lookup==='function' &&
      typeof token==='string' && token.length<=8192 &&
      /^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$/.test(token),'DENIED')
    const result=await lookup(token,signal)
    requireThat(result?.status===200 && result.redirected===false &&
      Array.isArray(result.users) && result.users.length===1,'DENIED')
    const account=result.users[0]
    requireThat(validUID(account?.localId) && !account.disabled && !account.tenantId &&
      typeof account.validSince==='string' && /^\d{1,12}$/.test(account.validSince),'DENIED')
    let payload
    try { payload=JSON.parse(Buffer.from(token.split('.')[1],'base64url').toString('utf8')) }
    catch { throw new Failure('DENIED') }
    requireThat(payload && payload.auth_time>=Number(account.validSince),'DENIED')
    const claims={uid:account.localId,sub:payload.sub,iss:payload.iss,aud:payload.aud,
      exp:payload.exp, auth_time:payload.auth_time,firebase:payload.firebase}
    actorID(claims,clock())
    return claims
  }
}

function bounded(promise,signal) {
  return new Promise((resolve,reject)=>{
    function stop(){ reject(new Failure('STOPPED')) }
    if (signal.aborted) stop()
    else signal.addEventListener('abort',stop,{once:true})
    Promise.resolve(promise).then(resolve,reject).finally(()=>signal.removeEventListener('abort',stop))
  })
}

async function readSource(squad, token, transport, signal, clock) {
  const roster = documents + '/squadRosters/' + squad
  const listing = documents + '/squadListings/' + squad
  const ids = catalog.has(squad) ? [roster] : [roster, listing]
  const response = await transport(endpoint, {
    method:'POST', redirect:'error', signal,
    headers:{Authorization:'Bearer ' + token,'Content-Type':'application/json'},
    body:JSON.stringify({documents:ids, mask:{fieldPaths:['members','waiting','capacity']}})
  })
  requireThat(![401,403,404].includes(response?.status), 'DENIED')
  requireThat(response?.status === 200 && !response.redirected && response.body)
  let size=0
  const parts=[]
  for await (const part of response.body) {
    size+=part.length
    requireThat(size<=65536)
    parts.push(Buffer.from(part))
  }
  const rows=JSON.parse(Buffer.concat(parts).toString('utf8'))
  requireThat(Array.isArray(rows) && rows.length===ids.length &&
    ids.every(id=>rows.filter(r=>r?.found?.name===id && !r.missing && !r.error).length===1))
  const row=rows.find(r=>r.found.name===roster)
  let capacity=catalog.get(squad)
  if (!capacity) {
    const listingRow=rows.find(r=>r.found.name===listing)
    const raw=listingRow.found.fields?.capacity?.integerValue
    requireThat(typeof raw==='string' && /^(?:[2-9]|1[0-6])$/.test(raw))
    capacity=Number(raw)
  }
  const s=snapshot(row,squad,capacity,clock())
  requireThat(s.seats.every(validUID) && Date.parse(s.observedAt)<=clock() &&
    s.expiresAt===Date.parse(s.observedAt)+lifetime, 'DENIED')
  return s
}

// A verified token adapter must check signature, expiry, revocation and disabled status.
// writer is a dedicated conditional squad-lease publisher. It gets no user tokens.
// Passing nothing disables the broker. Never provide an unrestricted operator credential.
export function makeBroker({verifyIdToken, transport, writer, clock=Date.now}={}) {
  let running=0
  let admitted=[]
  const locks=new Map()
  return async function handle(input, cancellation) {
    let locked, release
    let counted=false
    try {
      requireThat(typeof verifyIdToken==='function' && typeof transport==='function' &&
        typeof writer?.read==='function' && typeof writer.put==='function','NOT_CONFIGURED')
      requireThat(input && Object.getPrototypeOf(input)===Object.prototype &&
        Object.keys(input).sort().join(',')==='authorization,squad','BAD_REQUEST')
      const {authorization,squad}=input
      try { validateId(squad) } catch { throw new Failure('BAD_REQUEST') }
      requireThat(typeof authorization==='string' && authorization.length<=8200 &&
        /^Bearer [A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$/.test(authorization),'DENIED')
      const token=authorization.slice(7)
      const start=clock()
      const timeout=AbortSignal.timeout(deadline)
      const signal=cancellation ? AbortSignal.any([timeout,cancellation]) : timeout
      function active() {
        return !signal.aborted && clock()>=start && clock()-start<deadline
      }
      requireThat(active(),'STOPPED')
      admitted=admitted.filter(t=>start-t<60000)
      requireThat(running<3 && admitted.length<60,'BUSY')
      admitted.push(start)
      running++
      counted=true
      let claims
      try { claims=await bounded(verifyIdToken(token,true,signal),signal) } catch { throw new Failure(signal.aborted?'STOPPED':'DENIED') }
      const uid=actorID(claims,clock())
      requireThat(active(),'STOPPED')
      // Two members often open or renew together. Wait briefly for the
      // current publisher, never share its access decision or snapshot.
      const prior=locks.get(squad)
      if(prior){
        let timer
        try {
          const limit=new Promise(resolve=>{timer=setTimeout(resolve,1100)})
          await bounded(Promise.race([prior,limit]),signal)
        } finally { clearTimeout(timer) }
        requireThat(active(),'STOPPED')
        actorID(claims,clock())
      }
      requireThat(!locks.has(squad),'BUSY')
      locks.set(squad,new Promise(resolve=>{release=resolve}))
      locked=squad
      const s=await bounded(readSource(squad,token,transport,signal,clock),signal)
      requireThat(s.seats.includes(uid),'DENIED')
      const room='voice-'+squad
      const current=()=>active() && clock()<s.expiresAt-1000 && actorID(claims,clock())===uid
      const written=await commitSnapshot(s,
        ()=>bounded(writer.read(room,signal),signal),
        async (value,etag)=>{
          requireThat(current(),'STOPPED')
          // The writer must use If-Match and return the actual RTDB response.
          const result=await bounded(writer.put(room,value,etag,signal),signal)
          if (result?.status===412) return 412
          requireThat(result?.status===200 && result.data?.expiresAt===s.expiresAt &&
            result.data.observedAt===s.observedAt && result.data.members?.[uid]===true &&
            Object.keys(result.data.members).length===s.seats.length &&
            s.seats.every(id=>result.data.members[id]===true))
          return 200
        },current,clock)
      requireThat(current(),'STOPPED')
      requireThat(written,'RECHECK')
      return {ok:true,expiresAt:s.expiresAt}
    } catch(error) {
      return {ok:false,code:error instanceof Failure?error.message:'UNAVAILABLE'}
    } finally {
      if (locked) { locks.delete(locked); release() }
      if (counted) running--
    }
  }
}
