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
  if (!response.ok) throw Error('Local emulator operation returned HTTP ' + response.status + '.')
  return response.json()
}

export async function lookupAccount(query) {
  const result = await adminRequest(accounts + 'lookup', 'POST', query)
  const users = result.users ?? []
  if (users.length !== 1 || !users[0].localId) throw Error('Register that account in the local demo project first.')
  if (users[0].disabled) throw Error('The local account is disabled.')
  return users[0]
}
export async function addClaim(user, claim) {
  if (claim !== 'moderator' && claim !== 'coach') throw Error('Unknown local claim.')
  const claims = JSON.parse(user.customAttributes || '{}')
  if (!claims || typeof claims !== 'object' || Array.isArray(claims)) throw Error('Unexpected account claim record.')
  if (claims[claim] === true) return
  await adminRequest(accounts + 'update', 'POST',
    { localId: user.localId, customAttributes: JSON.stringify({ ...claims, [claim]: true }) })
}
