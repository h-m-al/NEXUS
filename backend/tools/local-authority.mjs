import { randomUUID } from 'node:crypto'
import { setTimeout as delay } from 'node:timers/promises'

// All administrative calls in this module are hard-pinned to the loopback demo project.
const accounts = 'http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1/projects/demo-nexus/accounts:'
export const documentsPath = 'projects/demo-nexus/databases/(default)/documents'
export const documentsURL = 'http://127.0.0.1:8080/v1/' + documentsPath

export async function adminRequest(url, method, payload) {
  const destination = new URL(url)
  if (destination.origin !== 'http://127.0.0.1:9099' && destination.origin !== 'http://127.0.0.1:8080') {
    throw Error('Administrative calls are restricted to the local demo emulators.')
  }
  const response = await fetch(url, { method, redirect: 'error', signal: AbortSignal.timeout(8000),
    headers: { 'Content-Type': 'application/json', Authorization: 'Bearer owner' },
    body: payload === undefined ? undefined : JSON.stringify(payload) })
  if (!response.ok) throw Object.assign(Error('Local emulator operation returned HTTP ' + response.status + '.'), { status: response.status })
  return response.json()
}

export async function lookupAccount(query) {
  const result = await adminRequest(accounts + 'lookup', 'POST', query)
  const users = result.users ?? []
  if (users.length !== 1 || !users[0].localId) throw Error('Register that account in the local demo project first.')
  if (users[0].disabled) throw Error('The local account is disabled.')
  return users[0]
}
// Firebase Auth replaces the whole custom-claim map. Serialize the local grant tools per UID
// and merge the latest map while holding the lease. An interrupted helper's lease expires.
async function claimLease(uid) {
  const name = documentsPath + '/localClaimLeases/' + uid
  const deadline = Date.now() + 12000
  do {
    const records = await adminRequest(documentsURL + ':batchGet', 'POST', { documents: [name] })
    const existing = records[0]?.found
    if (!existing || Date.parse(existing.updateTime) + 60000 < Date.now()) {
      try {
        const result = await adminRequest(documentsURL + ':commit', 'POST', { writes: [{
          update: { name, fields: { owner: { stringValue: randomUUID() } } },
          currentDocument: existing ? { updateTime: existing.updateTime } : { exists: false }
        }] })
        const version = result.writeResults[0].updateTime
        return async () => adminRequest(documentsURL + ':commit', 'POST',
          { writes: [{ delete: name, currentDocument: { updateTime: version } }] })
      } catch (error) {
        if (![400, 409, 412].includes(error.status)) throw error
      }
    }
    await delay(75)
  } while (Date.now() < deadline)
  throw Error('A local account grant is still in progress. Retry shortly.')
}

export async function addClaim(user, claim) {
  if (claim !== 'moderator' && claim !== 'coach') throw Error('Unknown local claim.')
  if (!/^[A-Za-z0-9_-]{1,128}$/.test(user.localId)) throw Error('Invalid emulator account ID.')
  const release = await claimLease(user.localId)
  try {
    const latest = await lookupAccount({ localId: [user.localId] })
    const claims = JSON.parse(latest.customAttributes || '{}')
    if (!claims || typeof claims !== 'object' || Array.isArray(claims)) throw Error('Unexpected account claim record.')
    if (claims[claim] !== true) {
      await adminRequest(accounts + 'update', 'POST',
        { localId: latest.localId, customAttributes: JSON.stringify({ ...claims, [claim]: true }) })
    }
  } finally {
    await release()
  }
}
