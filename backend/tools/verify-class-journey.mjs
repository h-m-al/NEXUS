// NEXUS | Node 22+ | place in backend/tools next to seed-demo-journeys.mjs.
// On a disposable local stack: npm start, then classroom.mjs seed in another shell,
// then node tools/verify-class-journey.mjs from backend. Leaves one fictitious
// catalogue report per run, so a moderator can inspect it in the local app.
// Contract checked against fa64d1de641d. Compare the seed file names, claims,
// moderationReports fields and receipt permissions with the chosen source.
// Do not loosen production rules or weaken a denial check to fit a new schema.
import { readFile } from 'node:fs/promises'
import { randomUUID } from 'node:crypto'
import { request } from 'node:http'
import { pathToFileURL } from 'node:url'

const roles = ['player', 'teammate', 'coach', 'moderator']
const project = 'demo-nexus'
const root = 'projects/' + project + '/databases/(default)/documents'
const prefix = '/v1/' + root
const authPath = '/identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=demo-local'
const hosts = {
  FIREBASE_AUTH_EMULATOR_HOST: '127.0.0.1:9099',
  FIRESTORE_EMULATOR_HOST: '127.0.0.1:8080',
  FIREBASE_DATABASE_EMULATOR_HOST: '127.0.0.1:9000'
}
const validUid = uid => typeof uid === 'string' && /^[a-zA-Z0-9_-]{1,128}$/.test(uid)
const validTime = value => typeof value === 'string' && Number.isFinite(Date.parse(value))
const strings = obj => Object.fromEntries(Object.entries(obj).map(([k, v]) => [k, { stringValue: v }]))
const timestamp = fieldPath => [{ fieldPath, setToServerValue: 'REQUEST_TIME' }]
function requireThat(ok) { if (!ok) throw Error('check failed') }

// Literal IP and no proxy, redirect, external endpoint, privileged credential or SDK fallback.
function localRequest({ port, path, token, body }) {
  requireThat((port === 9099 && path === authPath && !token) ||
    (port === 8080 && (path.startsWith(prefix + '/') || path === prefix + ':commit') && token))
  const data = body === undefined ? undefined : JSON.stringify(body)
  const headers = { 'Content-Type': 'application/json' }
  if (token) headers.Authorization = 'Bearer ' + token
  return new Promise((resolve, reject) => {
    const req = request({ host: '127.0.0.1', port, path, method: data ? 'POST' : 'GET', headers,
      agent: false, signal: AbortSignal.timeout(10000) }, res => {
      let text = ''
      res.setEncoding('utf8')
      res.on('error', reject)
      res.on('data', chunk => {
        text += chunk
        if (text.length > 256 * 1024) res.destroy(Error('oversize'))
      })
      res.on('end', () => {
        try { resolve({ status: res.statusCode, body: JSON.parse(text) }) }
        catch { reject(Error('invalid response')) }
      })
    })
    req.on('error', reject)
    req.end(data)
  })
}

async function readSeeds() {
  const load = async name => JSON.parse(await readFile(new URL('../.runtime/' + name, import.meta.url), 'utf8'))
  return { accounts: await load('demo-accounts.json'), ids: await load('demo-player-ids.json') }
}

// Test seams are programmatic only. The command line never accepts a destination or credentials.
export async function verify({ env = process.env, load = readSeeds, send = localRequest } = {}) {
  let stage = 'loopback configuration'
  try {
    for (const [key, value] of Object.entries(hosts)) requireThat(env[key] === undefined || env[key] === value)
    for (const key of ['GCLOUD_PROJECT', 'GOOGLE_CLOUD_PROJECT', 'FIREBASE_PROJECT_ID', 'NEXUS_FIREBASE_PROJECT_ID']) {
      requireThat(!env[key] || env[key] === project)
    }
    stage = 'demo seed files and four distinct local accounts'
    const { accounts, ids } = await load()
    const emails = new Set(), uids = new Set()
    for (const role of roles) {
      const { email, password } = accounts[role]
      requireThat(typeof email === 'string' && /^[^\s@]+@example\.test$/i.test(email))
      requireThat(typeof password === 'string' && password.length >= 6 && validUid(ids[role]))
      emails.add(email.toLowerCase())
      uids.add(ids[role])
    }
    requireThat(emails.size === roles.length && uids.size === roles.length)

    async function login(role) {
      stage = role + ' sign-in, identity and privileges'
      const { email, password } = accounts[role]
      const { status, body } = await send({ port: 9099, path: authPath, body: { email, password, returnSecureToken: true } })
      requireThat(status === 200 && body.localId === ids[role] && body.email.toLowerCase() === email.toLowerCase())
      // Inspect emulator-issued claims for expected fixture roles. Firestore enforces actual access.
      const parts = body.idToken.split('.')
      requireThat(parts.length === 3)
      const claims = JSON.parse(Buffer.from(parts[1], 'base64url').toString('utf8'))
      requireThat(claims.aud === project && claims.iss === 'https://securetoken.google.com/' + project)
      requireThat(claims.sub === ids[role] && claims.exp > Date.now() / 1000)
      requireThat((claims.moderator ?? false) === (role === 'moderator') && (claims.coach ?? false) === (role === 'coach'))
      return body.idToken
    }
    const actor = {}
    for (const role of roles) actor[role] = await login(role)
    const db = async (role, path, body, expected = 200) => {
      const reply = await send({ port: 8080, path: prefix + path, token: actor[role], body })
      requireThat(reply.status === expected)
      if (expected === 403) requireThat(reply.body?.error?.status === 'PERMISSION_DENIED')
      return reply.body
    }
    stage = 'seeded coach approval and public listing'
    const application = await db('coach', '/coachApplications/' + ids.coach)
    const approval = application.fields
    requireThat(approval.applicantUID.stringValue === ids.coach && approval.status.stringValue === 'approved')
    requireThat(approval.reviewedBy.stringValue === ids.moderator && validTime(approval.reviewedAt.timestampValue))
    const listing = await db('teammate', '/coachDirectory/' + ids.coach)
    requireThat(listing.fields.published.booleanValue === true && listing.fields.game.stringValue === approval.game.stringValue)

    const path = '/moderationReports/' + randomUUID()
    const name = root + path
    const original = { reporterUID: ids.player, subjectID: 'rl-backboard', reason: 'Privacy concern',
      evidence: 'Class exercise using The second touch. Two teammates practise a backboard play.' }
    const note = 'This fictional training clip shows a game tactic and no personal information.'
    const commit = (role, write, expected) => db(role, ':commit', { writes: [write] }, expected)
    const staffPath = path + '/reviewContext/staff'
    const internal = 'Classroom staff marker ' + randomUUID()
    const close = (role, version, expected, includeContext = false) => {
      const changes = { status: 'dismissed', reviewedBy: ids[role], reviewNote: note }
      const writes = [{ update: { name, fields: strings(changes) },
        updateMask: { fieldPaths: Object.keys(changes) }, currentDocument: { updateTime: version },
        updateTransforms: timestamp('reviewedAt') }]
      if (includeContext) writes.push({
        update: { name: root + staffPath, fields: strings({ context: internal, author: ids[role] }) },
        currentDocument: { exists: false }, updateTransforms: timestamp('createdAt')
      })
      return db(role, ':commit', { writes }, expected)
    }
    const checkReport = (doc, status) => {
      requireThat(doc.name === name && validTime(doc.updateTime) && validTime(doc.fields.createdAt.timestampValue))
      for (const [key, value] of Object.entries({ ...original, status })) requireThat(doc.fields[key].stringValue === value)
    }
    stage = 'player creates one new catalogue report'
    await commit('player', { update: { name, fields: strings({ ...original, status: 'pending' }) },
      currentDocument: { exists: false }, updateTransforms: timestamp('createdAt') })
    stage = 'reviewer sees the matching pending report'
    const before = await db('moderator', path)
    checkReport(before, 'pending')
    requireThat(!before.fields.reviewedAt && !before.fields.reviewedBy && !before.fields.reviewNote)
    stage = 'unrelated player denied pending receipt'
    await db('teammate', path, undefined, 403)
    stage = 'reporter denied self-review'
    await close('player', before.updateTime, 403)
    stage = 'moderator dismisses original report once'
    await close('moderator', before.updateTime, 200, true)
    actor.player = await login('player')
    stage = 'fresh player session sees original evidence and dismissal'
    const after = await db('player', path)
    checkReport(after, 'dismissed')
    requireThat(after.fields.createdAt.timestampValue === before.fields.createdAt.timestampValue)
    requireThat(after.fields.reviewedBy.stringValue === ids.moderator && after.fields.reviewNote.stringValue === note)
    requireThat(validTime(after.fields.reviewedAt.timestampValue) &&
      Date.parse(after.fields.reviewedAt.timestampValue) >= Date.parse(after.fields.createdAt.timestampValue))
    stage = 'unrelated player denied final receipt'
    await db('teammate', path, undefined, 403)
    stage = 'coach denied unrelated receipt'
    await db('coach', path, undefined, 403)
    stage = 'reviewer reads the matching private context'
    const staff = await db('moderator', staffPath)
    requireThat(staff.name === root + staffPath && staff.fields.context.stringValue === internal &&
      staff.fields.author.stringValue === ids.moderator && validTime(staff.fields.createdAt.timestampValue))
    stage = 'reporter document excludes private context'
    requireThat(!JSON.stringify(after).includes(internal) && Object.keys(after.fields).sort().join() ===
      [...Object.keys(original), 'createdAt', 'status', 'reviewedAt', 'reviewedBy', 'reviewNote'].sort().join())
    for (const role of ['player', 'teammate', 'coach']) {
      stage = role + ' denied staff context'
      await db(role, staffPath, undefined, 403)
    }
    stage = 'second decision denied'
    await close('moderator', after.updateTime, 403)
    return { ok: true, message: 'PASS | Local Auth and Firestore only. Four roles, approved coach, clip report, dismissal, fresh login, isolated reviewer context, access denials and finality checked.' }
  } catch {
    // Never forward credentials, tokens, endpoint responses, document IDs or stack traces.
    return { ok: false, message: 'FAIL | ' + stage + '. Check the local stack, seed files and selected schema.' }
  }
}

if (process.argv[1] && pathToFileURL(process.argv[1]).href === import.meta.url) {
  if (process.argv.length !== 2) {
    console.error('No arguments accepted. Run after the local demo seed.')
    process.exitCode = 1
  } else {
    const result = await verify()
    console.log(result.message)
    if (!result.ok) process.exitCode = 1
  }
}
