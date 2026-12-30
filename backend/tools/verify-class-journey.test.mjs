// These tests check the client with an in-memory transport only. Run the companion
// command against a seeded emulator to test the actual backend rules.
import test from 'node:test'
import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import { verify } from './verify-class-journey.mjs'

const roles = ['player', 'coach', 'moderator', 'teammate']
const time = '2026-12-26T12:00:00Z'
const reviewed = '2026-12-26T12:05:00Z'
const root = 'projects/demo-nexus/databases/(default)/documents'
const reply = (body, status = 200) => ({ body, status })
const refused = () => reply({ error: { status: 'PERMISSION_DENIED' } }, 403)
const value = stringValue => ({ stringValue })

function fixture(fault = '') {
  const accounts = {}, ids = {}, tokens = new Map()
  const calls = []
  let saved, staff
  for (const role of roles) {
    accounts[role] = { email: 'test-' + role + '@example.test', password: randomUUID() }
    ids[role] = 'seed-' + role
  }
  async function send({ port, path, token, body }) {
    if (port === 9099) {
      if (fault === 'network') throw Error(accounts.player.password)
      if (fault === 'redirect') return reply({}, 302)
      if (path !== '/identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=demo-local' || token) throw Error()
      const role = roles.find(k => accounts[k].email === body.email && accounts[k].password === body.password)
      if (!role || !body.returnSecureToken || fault === 'auth') return reply({}, 400)
      calls.push('login ' + role)
      const claims = { sub: ids[role], exp: Date.now() / 1000 + 3600, aud: 'demo-nexus',
        iss: 'https://securetoken.google.com/demo-nexus' }
      if (role === 'coach') claims.coach = true
      if (role === 'moderator' || (role === 'teammate' && fault === 'role')) claims.moderator = true
      if (fault === 'project') claims.aud = 'wrong-project'
      const idToken = 'mock.' + Buffer.from(JSON.stringify(claims)).toString('base64url') + '.' + calls.length
      tokens.set(idToken, role)
      return reply({ localId: claims.sub, email: body.email, idToken })
    }
    const role = tokens.get(token)
    if (port !== 8080 || !role || !path.startsWith('/v1/' + root)) throw Error()
    const suffix = path.slice(('/v1/' + root).length)
    if (suffix === '/coachApplications/' + ids.coach && role === 'coach') {
      return reply({ fields: { applicantUID: value(ids.coach), reviewedBy: value(ids.moderator),
        reviewedAt: { timestampValue: time }, status: value('approved'), game: value('VALORANT') } })
    }
    if (suffix === '/coachDirectory/' + ids.coach && role === 'teammate') {
      return reply({ fields: { published: { booleanValue: fault !== 'listing' }, game: value('VALORANT') } })
    }
    if (suffix === ':commit') {
      const [write] = body.writes
      const { name, fields } = write.update
      const stamp = write.updateTransforms[0]
      if (body.writes.length !== (saved?.fields.status.stringValue === 'pending' && role === 'moderator' ? 2 : 1) || stamp.setToServerValue !== 'REQUEST_TIME') throw Error()
      if (!saved) {
        if (role !== 'player' || !name.startsWith(root + '/moderationReports/') || write.currentDocument.exists !== false ||
          fields.reporterUID.stringValue !== ids.player || fields.subjectID.stringValue !== 'rl-backboard' ||
          fields.status.stringValue !== 'pending' || stamp.fieldPath !== 'createdAt') throw Error()
        saved = { name, updateTime: time, fields: { ...fields, createdAt: { timestampValue: time } } }
        calls.push('created')
        return reply({})
      }
      if (write.currentDocument.updateTime !== saved.updateTime || name !== saved.name ||
        stamp.fieldPath !== 'reviewedAt' || fields.reviewedBy.stringValue !== ids[role] ||
        fields.status.stringValue !== 'dismissed' || write.updateMask.fieldPaths.slice().sort().join() !== 'reviewNote,reviewedBy,status') throw Error()
      calls.push('decision ' + role)
      if (role !== 'moderator') return fault === 'self' ? reply({}) : refused()
      if (saved.fields.status.stringValue !== 'pending') return fault === 'replay' ? reply({}) : refused()
      const extra = body.writes[1]
      if (extra.update.name !== name + '/reviewContext/staff' ||
          extra.update.fields.author.stringValue !== ids.moderator ||
          extra.currentDocument.exists !== false || extra.updateTransforms[0].fieldPath !== 'createdAt' ||
          extra.updateTransforms[0].setToServerValue !== 'REQUEST_TIME') throw Error()
      staff = { name: extra.update.name, fields: { ...extra.update.fields, createdAt: { timestampValue: reviewed } } }
      saved = { name, updateTime: reviewed, fields: { ...saved.fields, ...fields, reviewedAt: { timestampValue: reviewed } } }
      return reply({})
    }
    if (!body && staff && root + suffix === staff.name) {
      calls.push('staff ' + role)
      if (role === 'moderator') return fault === 'absentStaff' ? reply({}, 404) : reply(staff)
      return fault === role + 'Staff' ? reply(staff) : refused()
    }
    if (body || !saved || root + suffix !== saved.name) throw Error()
    const pending = saved.fields.status.stringValue === 'pending'
    calls.push('read ' + role)
    if (role === 'teammate' || role === 'coach') {
      if (fault === 'missing') return reply({}, 404)
      if (fault === 'generic') return reply({}, 403)
      if ((role === 'teammate' && fault === (pending ? 'early' : 'leak')) || (role === 'coach' && fault === 'coach')) return reply(saved)
      return refused()
    }
    const result = structuredClone(saved)
    if (!pending && fault === 'embedded') result.fields.extra = staff.fields.context
    if (!pending && fault === 'evidence') result.fields.evidence = value('changed')
    if (!pending && fault === 'time') result.fields.reviewedAt.timestampValue = '2026-12-25T10:00:00Z'
    if (!pending && fault === 'reference') result.name += '-wrong'
    if (!pending && fault === 'reviewer') result.fields.reviewedBy = value(ids.coach)
    return reply(result)
  }
  return { accounts, ids, calls, run: (env = {}) => verify({ env, send, load: async () => ({ accounts, ids }) }) }
}

test('offline transport exercises the expected role sequence and a new reporter sign-in', async () => {
  const f = fixture()
  assert.equal((await f.run()).ok, true)
  assert.deepEqual(f.calls, ['login player', 'login teammate', 'login coach', 'login moderator',
    'created', 'read moderator', 'read teammate', 'decision player', 'decision moderator',
    'login player', 'read player', 'read teammate', 'read coach', 'staff moderator', 'staff player', 'staff teammate', 'staff coach', 'decision moderator'])
})

test('nonlocal settings fail before reading any credentials', async () => {
  for (const env of [{ FIRESTORE_EMULATOR_HOST: 'example.test:8080' }, { GCLOUD_PROJECT: 'other' },
    { FIREBASE_AUTH_EMULATOR_HOST: 'localhost:9099' }, { FIREBASE_DATABASE_EMULATOR_HOST: '10.0.0.5:9000' }]) {
    let loaded = false
    const result = await verify({ env, load: async () => { loaded = true } })
    assert.equal(loaded, false)
    assert.equal(result.ok, false)
  }
})
test('duplicate seed identities and non-fixture emails stop before sign-in', async () => {
  for (const defect of ['email', 'uid', 'domain']) {
    const f = fixture()
    if (defect === 'uid') f.ids.player = f.ids.teammate
    else f.accounts.player.email = defect === 'email' ? f.accounts.teammate.email : 'fictional@example.org'
    assert.equal((await f.run()).ok, false)
    assert.equal(f.calls.length, 0)
  }
})
for (const [fault, stage] of Object.entries({
  embedded: 'excludes private context', absentStaff: 'matching private context',
  playerStaff: 'player denied staff', teammateStaff: 'teammate denied staff', coachStaff: 'coach denied staff',
  auth: 'player sign-in', network: 'player sign-in', redirect: 'player sign-in', role: 'teammate sign-in',
  project: 'player sign-in', listing: 'seeded coach', early: 'denied pending', missing: 'denied pending',
  generic: 'denied pending', self: 'self-review', evidence: 'fresh player', time: 'fresh player',
  reference: 'fresh player', reviewer: 'fresh player', leak: 'denied final', coach: 'coach denied', replay: 'second decision'
})) {
  test('rejects simulated ' + fault + ' failure without leaking fixture data', async () => {
    const f = fixture(fault)
    const result = await f.run()
    assert.equal(result.ok, false)
    assert.ok(result.message.includes(stage))
    for (const role of roles) {
      for (const privateValue of [f.accounts[role].email, f.accounts[role].password, f.ids[role], 'mock.']) {
        assert.equal(JSON.stringify(result).includes(privateValue), false)
      }
    }
  })
}
