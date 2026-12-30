// Disposable local emulator identities only. Never log input, file paths or raw parser errors.
import { randomUUID } from 'node:crypto'
import { constants } from 'node:fs'
import { link, lstat, mkdir, open, unlink } from 'node:fs/promises'
import { basename, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const rolesRequired = ['player', 'teammate', 'coach', 'moderator']
const emulatorHosts = {
  FIREBASE_AUTH_EMULATOR_HOST: '127.0.0.1:9099',
  FIRESTORE_EMULATOR_HOST: '127.0.0.1:8080',
  FIREBASE_DATABASE_EMULATOR_HOST: '127.0.0.1:9000'
}
const maxBytes = 16 * 1024
const posix = process.platform !== 'win32'

class DemoError extends Error {}
function requireDemo(ok, message = 'Invalid demo account data. Check every role, example.test email and password.') {
  if (!ok) throw new DemoError(message)
}

function exactKeys(obj, keys) {
  return obj !== null && typeof obj === 'object' && !Array.isArray(obj) &&
    Object.keys(obj).length === keys.length && keys.every(key => Object.hasOwn(obj, key))
}

function parseAccounts(bytes) {
  let accounts, text
  try {
    text = new TextDecoder('utf-8', { fatal: true }).decode(bytes)
    accounts = JSON.parse(text)
  } catch {
    throw new DemoError('Invalid demo account JSON. Use a UTF-8 JSON object.')
  }
  requireDemo(exactKeys(accounts, rolesRequired))
  const emails = new Set()
  for (const role of rolesRequired) {
    const entry = accounts[role]
    requireDemo(exactKeys(entry, ['email', 'password']))
    const { email, password } = entry
    requireDemo(typeof email === 'string' && email.indexOf('@') <= 64 &&
      /^[a-z0-9_+-]+(?:\.[a-z0-9_+-]+)*@example\.test$/i.test(email))
    requireDemo(typeof password === 'string' && /^[!-~]{8,128}$/.test(password) && /[0-9]/.test(password))
    emails.add(email.toLowerCase())
  }
  requireDemo(emails.size === rolesRequired.length, 'Use a distinct example.test email for each demo role.')
  // JSON.parse silently collapses duplicate names. After schema validation, count all
  // member names in the original, skipping quoted strings, including escaped quotes.
  const names = [...text.matchAll(/"(?:[^"\\]|\\.)*"\s*(:)?/g)].filter(m => m[1])
  requireDemo(names.length === rolesRequired.length * 3, 'Duplicate keys in demo account JSON.')
  return accounts
}

function verifyPrivate(stat, folder = false) {
  requireDemo(folder ? stat.isDirectory() : stat.isFile(), 'Use a regular demo account file and a real runtime directory. Links are refused.')
  if (posix) {
    requireDemo(stat.uid === process.getuid() && (stat.mode & (folder ? 0o022 : 0o077)) === 0,
      'Use a private account file owned by the current user (mode 0600) and a runtime directory only that user can write.')
  }
}

async function readAccounts(path, optional = false) {
  let before
  try { before = await lstat(path) }
  catch (error) {
    if (optional && error.code === 'ENOENT') return null
    throw new DemoError('Cannot access the demo account file. Check the path and permissions.')
  }
  verifyPrivate(before)
  const file = await open(path, constants.O_RDONLY | (constants.O_NOFOLLOW || 0) | (constants.O_NONBLOCK || 0))
  try {
    const current = await file.stat()
    verifyPrivate(current)
    requireDemo(current.dev === before.dev && current.ino === before.ino, 'Demo account file changed. Try again.')
    requireDemo(current.size > 0 && current.size <= maxBytes)
    const buffer = Buffer.alloc(maxBytes + 1)
    let used = 0
    while (used < buffer.length) {
      const { bytesRead } = await file.read(buffer, used, buffer.length - used, null)
      if (!bytesRead) break
      used += bytesRead
    }
    requireDemo(used === current.size)
    return parseAccounts(buffer.subarray(0, used))
  } finally {
    await file.close()
  }
}

function randomAccounts() {
  return Object.fromEntries(rolesRequired.map(role => [
    role, { email: 'nexus-' + role + '-' + randomUUID() + '@example.test', password: randomUUID() }
  ]))
}

// Write and flush privately first. A same-directory hard link publishes an entire
// record atomically without replacing a simultaneous winner or an existing file.
async function publish(directory, path, accounts) {
  const pending = join(directory, '.demo-accounts-' + randomUUID() + '.tmp')
  const out = await open(pending, 'wx', 0o600)
  try {
    try {
      await out.writeFile(JSON.stringify(accounts, null, 2), 'utf8')
      await out.sync()
    } finally {
      await out.close()
    }
    try { await link(pending, path) }
    catch (error) { if (error.code !== 'EEXIST') throw error }
  } finally {
    await unlink(pending)
  }
  if (posix) {
    const dir = await open(directory, 'r')
    try { await dir.sync() }
    catch (error) {
      // Some macOS volumes do not support fsync on directories. File sync
      // above is still mandatory, and the stored record is read back below.
      if (!['EINVAL', 'ENOTSUP', 'EOPNOTSUPP'].includes(error.code)) throw error
    }
    finally { await dir.close() }
  }
}

// The seed sets all three loopback hosts before calling. If a fixture is supplied,
// a mismatch requires a separate clean demo workspace, never an account reset.
export async function ensureDemoAccounts(options) {
  try {
    requireDemo(Object.entries(emulatorHosts).every(([key, host]) => process.env[key] === host),
      'Demo accounts require the three standard NEXUS loopback emulators.')
    const { directory, file, roles } = options
    requireDemo(Array.isArray(roles) && roles.length === rolesRequired.length &&
      rolesRequired.every(role => roles.includes(role)), 'Unexpected NEXUS demo roles.')
    for (const url of [directory, file]) {
      requireDemo(url instanceof URL && url.protocol === 'file:' && !url.host && !url.search && !url.hash,
        'Use local file URLs for demo account storage.')
    }
    const dir = resolve(fileURLToPath(directory)), path = fileURLToPath(file)
    requireDemo(basename(dir) === '.runtime' && path === join(dir, 'demo-accounts.json'),
      'Use the seed’s .runtime/demo-accounts.json destination.')
    const input = process.env.NEXUS_DEMO_ACCOUNTS_FILE
    requireDemo(input === undefined || (input.trim() && !/^[a-z]+:\/\//i.test(input) && !/^[\\/]{2}/.test(input)),
      'Set NEXUS_DEMO_ACCOUNTS_FILE to a local file path or unset it.')
    const fixture = input === undefined ? null : await readAccounts(resolve(input))
    try { await mkdir(dir, { mode: 0o700 }) }
    catch (error) { if (error.code !== 'EEXIST') throw error }
    verifyPrivate(await lstat(dir), true)
    let stored = await readAccounts(path, true)
    if (!stored) {
      await publish(dir, path, fixture ?? randomAccounts())
      stored = await readAccounts(path)
    }
    if (fixture) {
      requireDemo(rolesRequired.every(role => stored[role].email === fixture[role].email &&
        stored[role].password === fixture[role].password),
        'Demo accounts differ from the private fixture. Use the matching file or a fresh demo workspace. Nothing was overwritten.')
    }
    return stored
  } catch (error) {
    if (error instanceof DemoError) throw error
    throw new DemoError('Cannot prepare private demo accounts. Check permissions and use local storage supporting hard links.')
  }
}
