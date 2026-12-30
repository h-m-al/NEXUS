// Install in backend/tools. Run after npm start and classroom.mjs seed.
// Uses ordinary seeded sessions, not admin bypasses. Each run leaves one
// synthetic removed clip and its receipt in the disposable emulator.
import { randomUUID } from 'node:crypto'
import { readFile } from 'node:fs/promises'
import { checkEnvironment, read, signIn, submit, write } from '../tests/client.mjs'

const root = 'projects/demo-nexus/databases/(default)/documents'
const commitURL = 'http://127.0.0.1:8080/v1/' + root + ':commit'
const clip = randomUUID()
const report = randomUUID()
const clipPath = 'communityHighlights/' + clip
const reportPath = 'moderationReports/' + report
const videoURL = 'http://127.0.0.1:8787/' + clip
const note = 'Removed the duplicate sample highlight after reviewing the report.'
let step = 'loopback configuration'

// Only constant step names and HTTP codes are logged, never SDK errors,
// fixture contents, user identifiers, tokens or document bodies.
class UnexpectedHTTP extends Error {
  constructor(actual, expected) {
    super('Unexpected HTTP status')
    this.actual = actual
    this.expected = expected
  }
}
function requireTrue(value) {
  if (!value) throw Error('Check failed')
}
async function expect(label, operation, status = 200) {
  step = label
  const result = await operation()
  if (result.status !== status) throw new UnexpectedHTTP(result.status, status)
  return result
}
async function session(role, accounts) {
  const result = await expect('sign in ' + role, () =>
    signIn(accounts[role].email, accounts[role].password))
  const { localId: uid, idToken: token } = result.body
  requireTrue(uid && token)
  return { uid, token }
}
async function media(label, actor, status, upload) {
  const headers = { Authorization: 'Bearer ' + actor.token }
  if (upload) headers['Content-Type'] = 'video/mp4'
  const response = await expect(label, () => fetch(videoURL, {
    headers, method: upload ? 'PUT' : 'GET', body: upload,
    redirect: 'error', signal: AbortSignal.timeout(12000)
  }), status)
  const bytes = Buffer.from(await response.arrayBuffer())
  if (status === 200) requireTrue(response.headers.get('content-type') === 'video/mp4')
  else requireTrue(bytes.length === 0)
  return bytes
}
async function document(label, path, actor, expected) {
  const { body } = await expect(label, () => read(path, actor))
  requireTrue(body.name === root + '/' + path && body.updateTime)
  for (const [field, value] of Object.entries(expected)) {
    requireTrue(body.fields[field]?.stringValue === value)
  }
  return body
}
// Match FirebaseCaseService.review: both transitions must commit together,
// conditional on the precise versions read by the reviewer.
function update(doc, fields) {
  return {
    update: { name: doc.name, fields: Object.fromEntries(
      Object.entries(fields).map(([key, stringValue]) => [key, { stringValue }])) },
    updateMask: { fieldPaths: Object.keys(fields) },
    currentDocument: { updateTime: doc.updateTime }
  }
}
async function remove(moderator, pending, published) {
  const receipt = update(pending, { status: 'removed', reviewedBy: moderator.uid, reviewNote: note })
  receipt.updateTransforms = [{ fieldPath: 'reviewedAt', setToServerValue: 'REQUEST_TIME' }]
  const change = update(published, { status: 'removed', removalReport: report })
  const response = await expect('atomic clip removal and decision', () => fetch(commitURL, {
    method: 'POST', redirect: 'error', signal: AbortSignal.timeout(12000),
    headers: { Authorization: 'Bearer ' + moderator.token, 'Content-Type': 'application/json' },
    body: JSON.stringify({ writes: [receipt, change] })
  }))
  requireTrue((await response.json()).writeResults?.length === 2)
}

// Use exactly the connected profile query. The verification runs on an empty
// classroom stack, so the new upload is the only published fixture for its owner.
async function profileShows(label, viewer, owner, expected) {
  const filters = Object.entries({ownerUID:owner.uid,status:'approved'}).map(([fieldPath,stringValue]) =>
    ({ fieldFilter:{ field:{fieldPath}, op:'EQUAL', value:{stringValue} } }))
  const data = await expect(label, () => fetch('http://127.0.0.1:8080/v1/' + root + ':runQuery', {
    method:'POST', redirect:'error', signal:AbortSignal.timeout(12000),
    headers:{ Authorization:'Bearer ' + viewer.token, 'Content-Type':'application/json' },
    body:JSON.stringify({ structuredQuery:{ from:[{collectionId:'communityHighlights'}],
      where:{compositeFilter:{op:'AND',filters}}, limit:3 } })
  }))
  const rows = (await data.json()).map(row=>row.document).filter(Boolean)
  requireTrue(rows.length<=3 && rows.every(row => row.fields.ownerUID.stringValue === owner.uid &&
    row.fields.status.stringValue === 'approved'))
  requireTrue(rows.some(row=>row.name === root + '/' + clipPath) === expected)
}

async function run() {
  for (const [key, port] of Object.entries({
    FIREBASE_AUTH_EMULATOR_HOST: 9099, FIRESTORE_EMULATOR_HOST: 8080,
    FIREBASE_DATABASE_EMULATOR_HOST: 9000
  })) process.env[key] ??= '127.0.0.1:' + port
  checkEnvironment()
  requireTrue(process.env.NODE_USE_ENV_PROXY !== '1' && !process.execArgv.includes('--use-env-proxy'))
  for (const key of ['GCLOUD_PROJECT','GOOGLE_CLOUD_PROJECT','NEXUS_FIREBASE_PROJECT_ID','FIREBASE_PROJECT_ID'])
    requireTrue(!process.env[key] || process.env[key] === 'demo-nexus')
  step = 'read bundled sample MP4'
  const bytes = await readFile(new URL('../../NEXUS/Features/Discovery/Media/val-retake.mp4', import.meta.url))
  requireTrue(bytes.length >= 12 && bytes.length <= 8 * 1024 * 1024 && bytes.toString('ascii', 4, 8) === 'ftyp')
  step = 'read seeded local account file'
  const accounts = JSON.parse(await readFile(new URL('../.runtime/demo-accounts.json', import.meta.url), 'utf8'))
  for (const role of ['teammate','player','moderator']) {
    requireTrue(/^[^@\s]+@example\.test$/i.test(accounts[role]?.email))
    requireTrue(typeof accounts[role]?.password === 'string' && accounts[role].password.length >= 8)
  }
  const uploader = await session('teammate', accounts)
  const player = await session('player', accounts)
  const moderator = await session('moderator', accounts)
  step = 'three distinct local accounts'
  requireTrue(new Set([uploader.uid, player.uid, moderator.uid]).size === 3)

  const metadata = { ownerUID: uploader.uid, title: 'Classroom sample duplicate', game: 'VALORANT' }
  await expect('create private draft', () => submit(clipPath, uploader,
    { ...metadata, allowComments: true, status: 'draft' }))
  await media('upload MP4', uploader, 204, bytes)
  await media('retry identical upload', uploader, 204, bytes)
  await media('viewer denied draft', player, 403)
  await expect('submit for approval', () => write(clipPath, uploader, { status: 'pending' },
    { mask: ['status'], exists: true }))
  await expect('viewer denied pending metadata', () => read(clipPath, player), 403)
  await media('viewer denied pending MP4', player, 403)
  await profileShows('pending clip hidden on profile', player, uploader, false)
  const draft = await document('moderator pending item', clipPath, moderator, { ...metadata, status: 'pending' })
  requireTrue((await media('moderator preview', moderator, 200)).equals(bytes))
  await expect('approve as moderator', () => write(clipPath, moderator,
    { status: 'approved', reviewedBy: moderator.uid },
    { mask: ['status', 'reviewedBy'], timestamp: 'reviewedAt', version: draft.updateTime }))
  const approved = { ...metadata, status: 'approved', reviewedBy: moderator.uid }
  await document('viewer sees approved metadata', clipPath, player, approved)
  await profileShows('approved clip appears for its creator', player, uploader, true)
  await profileShows('another profile excludes the clip', player, player, false)
  requireTrue((await media('viewer downloads identical approved MP4', player, 200)).equals(bytes))

  const subject = { reporterUID: player.uid, reportedUID: uploader.uid,
    subjectID: clip, reason: 'Spam', evidence: 'Duplicate of the bundled sample in this classroom test.' }
  await expect('player reports approved clip', () => submit(reportPath, player, { ...subject, status: 'pending' }))
  await document('reporter sees pending receipt', reportPath, player, { ...subject, status: 'pending' })
  await expect('uploader denied pending receipt', () => read(reportPath, uploader), 403)
  const pending = await document('moderator verifies report', reportPath, moderator, { ...subject, status: 'pending' })
  const published = await document('moderator verifies source', clipPath, moderator, approved)
  await remove(moderator, pending, published)

  const result = await document('reporter sees final receipt', reportPath, player,
    { ...subject, status: 'removed', reviewedBy: moderator.uid, reviewNote: note })
  requireTrue(result.fields.createdAt?.timestampValue && result.fields.reviewedAt?.timestampValue)
  await expect('uploader denied final receipt', () => read(reportPath, uploader), 403)
  await document('reviewer verifies removal link', clipPath, moderator,
    { ...metadata, status: 'removed', removalReport: report })
  await expect('viewer denied removed metadata', () => read(clipPath, player), 403)
  await media('viewer denied removed MP4', player, 403)
  await profileShows('removed clip disappears from profile', player, uploader, false)
  console.log(JSON.stringify({ check: 'clip-cycle', environment: 'demo-nexus-loopback', passed: true,
    bytesVerified: bytes.length, identicalRetry: true, pendingViewerDenied: true,
    approvedViewerMatched: true, sharedProfileFiltering: true, privateReceipt: true, removedViewerDenied: true }))
}

run().catch(error => {
  const failure = { check: 'clip-cycle', passed: false, step }
  if (error instanceof UnexpectedHTTP) Object.assign(failure, { http: error.actual, expected: error.expected })
  console.error(JSON.stringify(failure))
  process.exitCode = 1
})
