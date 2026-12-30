import { pathToFileURL } from 'node:url'
import { addClaim, lookupAccount } from './local-authority.mjs'

export async function grantDemoReviewer(email) {
  if (typeof email !== 'string' || !/^[^\s@]{1,64}@[^\s@.]+(?:\.[^\s@.]+)+$/.test(email) || email.length > 254) {
    throw Error('Enter the email of an existing disposable emulator account.')
  }
  const user = await lookupAccount({ email: [email] })
  if (user.email?.toLowerCase() !== email.toLowerCase()) throw Error('The local email does not match.')
  await addClaim(user, 'moderator')
}
if (process.argv[1] && pathToFileURL(process.argv[1]).href === import.meta.url) {
  grantDemoReviewer(process.argv[2]).then(() => console.log('Local reviewer ready. Sign out and sign in again.'))
    .catch(error => { console.error(error.message); process.exitCode = 1 })
}
