// Run with node --test demo-accounts.test.mjs. No Firebase process or network needed.
import test from 'node:test'
import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import { chmod, lstat, mkdir, mkdtemp, readFile, readdir, rm, symlink, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join, sep } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'
import { isDeepStrictEqual } from 'node:util'
import { ensureDemoAccounts } from './demo-accounts.mjs'

const roles = ['player', 'teammate', 'coach', 'moderator']
const input = 'NEXUS_DEMO_ACCOUNTS_FILE'
const hosts = {
  FIREBASE_AUTH_EMULATOR_HOST: '127.0.0.1:9099',
  FIRESTORE_EMULATOR_HOST: '127.0.0.1:8080',
  FIREBASE_DATABASE_EMULATOR_HOST: '127.0.0.1:9000'
}
const posixOnly = { skip: process.platform === 'win32' }
const fixture = () => Object.fromEntries(roles.map(role =>
  [role, { email: role + '.' + randomUUID() + '@example.test', password: randomUUID() }]))
const same = (a, b) => assert.ok(isDeepStrictEqual(a, b), 'Account records differ')
const missing = async path => assert.rejects(lstat(path), { code: 'ENOENT' })

async function setup(t) {
  const before = Object.fromEntries([...Object.keys(hosts), input].map(k => [k, process.env[k]]))
  const root = await mkdtemp(join(tmpdir(), 'nexus seed '))
  t.after(async () => {
    for (const [k, v] of Object.entries(before)) {
      if (v === undefined) delete process.env[k]
      else process.env[k] = v
    }
    await rm(root, { force: true, recursive: true })
  })
  delete process.env[input]
  Object.assign(process.env, hosts)
  const directory = pathToFileURL(join(root, '.runtime') + sep)
  const file = new URL('demo-accounts.json', directory)
  const path = join(root, 'test fixture.json')
  async function use(data) {
    await writeFile(path, typeof data === 'string' ? data : JSON.stringify(data), { mode: 0o600 })
    process.env[input] = path
  }
  const seed = (overrides = {}) => ensureDemoAccounts({ directory, file, roles, ...overrides })
  const stored = async () => JSON.parse(await readFile(file, 'utf8'))
  return { directory, file, path, use, seed, stored }
}

test('default seed creates private random identities and reuses them', async t => {
  const { seed, file, directory, stored } = await setup(t)
  const first = await seed()
  same(first, await seed())
  same(first, await stored())
  same(Object.keys(first), roles)
  for (const role of roles) {
    const { email, password } = first[role]
    assert.ok(email.startsWith('nexus-' + role + '-') && email.endsWith('@example.test'))
    assert.ok(password.length === 36 && /\d/.test(password))
  }
  if (process.platform !== 'win32') {
    assert.equal((await lstat(file)).mode & 0o777, 0o600)
    assert.equal((await lstat(directory)).mode & 0o777, 0o700)
  }
})

test('pre-existing private accounts are preserved byte-for-byte', async t => {
  const { directory, file, seed, use } = await setup(t)
  const accounts = fixture()
  const text = JSON.stringify(accounts, null, 4)
  await mkdir(directory, { mode: 0o755 })
  await writeFile(file, text, { mode: 0o600 })
  same(await seed(), accounts)
  await use(Object.fromEntries(Object.entries(accounts).reverse()))
  same(await seed(), accounts)
  assert.ok((await readFile(file, 'utf8')) === text)
})

test('given fixture persists through a restart without the optional setting', async t => {
  const { seed, use, stored } = await setup(t)
  const accounts = fixture()
  accounts.coach.password += '":'
  await use(accounts)
  same(await seed(), accounts)
  delete process.env[input]
  same(await seed(), accounts)
  same(await stored(), accounts)
})

test('changed credentials fail without altering an existing store', async t => {
  const { seed, use, stored } = await setup(t)
  const first = await seed()
  const changed = structuredClone(first)
  changed.moderator.password = randomUUID()
  await use(changed)
  await assert.rejects(seed(), /differ/)
  same(await stored(), first)
})

test('malformed roles, extra fields and unsuitable email or password are rejected', async t => {
  const { seed, use, file } = await setup(t)
  for (const change of [
    a => { delete a.coach },
    a => { a.admin = a.moderator },
    a => { a.player.uid = randomUUID() },
    a => { a.teammate = [] },
    a => { a.moderator = null },
    a => { a.coach.email = a.player.email.toUpperCase() },
    a => { a.coach.email = randomUUID() + '@example.org' },
    a => { a.coach.email = '.invalid@example.test' },
    a => { a.coach.email = 'a..b@example.test' },
    a => { a.coach.email = 'a'.repeat(65) + '@example.test' },
    a => { a.coach.password = null },
    a => { a.coach.password = randomUUID().slice(0, 7) },
    a => { a.coach.password = randomUUID().repeat(4) },
    a => { a.coach.password = randomUUID().replace(/[0-9]/g, 'a') },
    a => { a.coach.password += '\n' }
  ]) {
    const accounts = fixture()
    change(accounts)
    await use(accounts)
    await assert.rejects(seed(), /demo|distinct/)
    await missing(file)
  }
})

test('malformed JSON and ambiguous duplicate keys fail without exposing credentials', async t => {
  const { seed, use, file } = await setup(t)
  const accounts = fixture()
  const raw = JSON.stringify(accounts)
  const secret = accounts.coach.password
  for (const text of [secret + raw, 'null', '{}', '[]', raw.slice(0, -1), raw.repeat(50),
    raw.replace('{"player":', '{"player":null,"player":'),
    raw.replace('"email":', '"email":null,"email":')]) {
    await use(text)
    await assert.rejects(seed(), e => !e.message.includes(secret) && !e.message.includes('@example.test'))
    await missing(file)
  }
})

test('all three fixed emulator hosts are required before filesystem changes', async t => {
  const { seed, directory } = await setup(t)
  for (const key of Object.keys(hosts)) {
    delete process.env[key]
    await assert.rejects(seed(), /loopback/)
    process.env[key] = 'example.test:9099'
    await assert.rejects(seed(), /loopback/)
    process.env[key] = hosts[key]
  }
  await missing(directory)
})

test('invalid destinations and missing inputs never fall back to random accounts', async t => {
  const { seed, directory, file, path } = await setup(t)
  await assert.rejects(seed({ roles: roles.slice(1) }), /roles/)
  await assert.rejects(seed({ file: new URL('../demo-accounts.json', directory) }), /destination/)
  await assert.rejects(seed({ file: new URL('https://example.test/') }), /file URLs/)
  for (const value of ['', '   ', path, 'https://example.test/fixture.json']) {
    process.env[input] = value
    await assert.rejects(seed())
  }
  await missing(file)
})

test('partial or corrupt stores are never overwritten', async t => {
  const { seed, directory, file } = await setup(t)
  await mkdir(directory, { mode: 0o700 })
  await writeFile(file, '{', { mode: 0o600 })
  await assert.rejects(seed(), /JSON/)
  assert.ok((await readFile(file, 'utf8')) === '{')
})

test('concurrent default callers observe one complete record', async t => {
  const { directory, seed, stored } = await setup(t)
  const records = await Promise.all(Array.from({ length: 16 }, () => seed()))
  const saved = await stored()
  for (const record of records) same(record, saved)
  same(await readdir(directory), ['demo-accounts.json'])
})

test('conflicting simultaneous fixtures cannot replace the winner', async t => {
  const { seed, directory, stored } = await setup(t)
  const accounts = [fixture(), fixture()]
  const files = [new URL('../one.json', directory), new URL('../two.json', directory)]
  await Promise.all(files.map((path, i) => writeFile(path, JSON.stringify(accounts[i]), { mode: 0o600 })))
  const results = await Promise.allSettled(files.map(path => {
    process.env[input] = fileURLToPath(path)
    return seed()
  }))
  assert.equal(results.filter(r => r.status === 'fulfilled').length, 1)
  const winner = results.findIndex(r => r.status === 'fulfilled')
  same(await stored(), accounts[winner])
  assert.ok(results[1 - winner].reason.message.includes('differ'))
})

test('unpublished temp data left by an interrupted process is ignored', async t => {
  const { seed, directory, stored } = await setup(t)
  await mkdir(directory, { mode: 0o700 })
  await writeFile(new URL('.demo-accounts-stale.tmp', directory), '{', { mode: 0o600 })
  same(await seed(), await stored())
})

test('symlinked account stores and input files are refused', posixOnly, async t => {
  const { seed, directory, path, file, use } = await setup(t)
  const data = fixture()
  await use(data)
  await mkdir(directory, { mode: 0o700 })
  await symlink(path, file)
  await assert.rejects(seed(), /Links/)
  process.env[input] = fileURLToPath(file)
  await assert.rejects(seed(), /Links/)
  same(JSON.parse(await readFile(path, 'utf8')), data)
})

test('symlinked runtime directory is refused', posixOnly, async t => {
  const { seed, directory } = await setup(t)
  await symlink(new URL('../', directory), new URL('../.runtime', directory), 'dir')
  await assert.rejects(seed(), /Links/)
})

test('exposed POSIX files fail closed', posixOnly, async t => {
  const { seed, path, use, file } = await setup(t)
  await use(fixture())
  await chmod(path, 0o644)
  await assert.rejects(seed(), /private/)
  await missing(file)
  delete process.env[input]
  await seed()
  await chmod(file, 0o644)
  await assert.rejects(seed(), /private/)
})
