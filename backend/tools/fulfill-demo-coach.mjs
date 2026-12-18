import { pathToFileURL } from 'node:url'
import { addClaim, adminRequest, documentsPath, documentsURL, lookupAccount } from './local-authority.mjs'

const validUID = uid => typeof uid === 'string' && /^[A-Za-z0-9_-]{1,128}$/.test(uid)
function cleanPublicText(value) {
  return typeof value === 'string' && value.trim().length > 0 && [...value].length <= 100
}

export async function fulfillDemoCoach(uid) {
  if (!validUID(uid)) throw Error('Enter the exact Firebase UID of a registered emulator applicant.')
  const user = await lookupAccount({ localId: [uid] })
  if (user.localId !== uid) throw Error('The local account UID does not match the applicant.')
  const { transaction } = await adminRequest(documentsURL + ':beginTransaction', 'POST', { options: { readWrite: {} } })
  if (!transaction) throw Error('Local transaction did not start.')
  try {
    const source = 'coachApplications/' + uid
    const records = await adminRequest(documentsURL + ':batchGet', 'POST', {
      documents: [documentsPath + '/' + source], transaction
    })
    const doc = records[0]?.found
    if (!doc) throw Error('The local coach application is missing.')
    const values = doc.fields ?? {}
    const reviewer = values.reviewedBy?.stringValue
    const displayName = values.displayName?.stringValue
    const game = values.game?.stringValue
    if (doc.name !== documentsPath + '/' + source || values.applicantUID?.stringValue !== uid ||
        values.status?.stringValue !== 'approved' || !validUID(reviewer) || reviewer === uid ||
        !values.reviewedAt?.timestampValue || !cleanPublicText(displayName) || !cleanPublicText(game)) {
      throw Error('The local application must be an approved, independently reviewed application for this UID.')
    }
    const update = { name: documentsPath + '/coachDirectory/' + uid,
      fields: { displayName: { stringValue: displayName.trim() }, game: { stringValue: game.trim() },
        published: { booleanValue: true } } }
    await adminRequest(documentsURL + ':commit', 'POST', { transaction, writes: [{ update, updateMask: { fieldPaths: ['displayName', 'game', 'published'] } }] })
  } catch (error) {
    // A rejected or failed transaction cannot publish the listing. Preserve the original reason for the operator.
    await adminRequest(documentsURL + ':rollback', 'POST', { transaction }).catch(() => {})
    throw error
  }
  // An Auth outage may leave a reviewed listing without a claim. A retry completes the grant.
  // Resolve the current claims just before changing them. The provisioning operator serializes role changes.
  await addClaim(await lookupAccount({ localId: [uid] }), 'coach')
}
if (process.argv[1] && pathToFileURL(process.argv[1]).href === import.meta.url) {
  fulfillDemoCoach(process.argv[2]).then(() => console.log('Local coach claim and directory listing ready. Sign in again.'))
    .catch(error => { console.error(error.message); process.exitCode = 1 })
}
