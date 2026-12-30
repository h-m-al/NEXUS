// Run from backend after classroom.mjs seed on a disposable demo-nexus stack.
// Uses the same reservation and cancellation writes as FirebaseBookingService.
// Optional --quote publishes a sample offer ONLY if this disposable coach has no rate.
// It never replaces an existing price. No payment occurs.
// A successful run frees the slot and leaves a synthetic cancelled booking and plan.
import { randomUUID } from 'node:crypto'
import { readFile } from 'node:fs/promises'
import { checkEnvironment, read, signIn, write } from '../tests/client.mjs'

const root = 'projects/demo-nexus/databases/(default)/documents/'
const commitURL = 'http://127.0.0.1:8080/v1/projects/demo-nexus/databases/(default)/documents:commit'
let step = 'require local emulators'
let status
function check(value) { if (!value) throw Error('Session check failed') }
async function expect(label, operation, allowed = [200]) {
  step = label
  status = undefined
  const result = await operation()
  status = result.status
  check(allowed.includes(status))
  return result.body
}
async function batch(actor, writes) {
  const response = await fetch(commitURL, {
    method: 'POST', redirect: 'error', signal: AbortSignal.timeout(12000),
    headers: { Authorization: 'Bearer ' + actor.token, 'Content-Type': 'application/json' },
    body: JSON.stringify({ writes })
  })
  return { status: response.status, body: await response.json() }
}
const timestamp = fieldPath => [{ fieldPath, setToServerValue: 'REQUEST_TIME' }]
function operation(path, fields, currentDocument, stamp) {
  const values = Object.entries(fields).map(([key, value]) => [key,
    typeof value === 'number' ? { integerValue: String(value) } :
    typeof value === 'boolean' ? { booleanValue: value } : { stringValue: value }])
  const op = { update: { name: root + path, fields: Object.fromEntries(values) }, currentDocument }
  if (currentDocument.exists !== false) op.updateMask = { fieldPaths: Object.keys(fields) }
  if (stamp) op.updateTransforms = timestamp(stamp)
  return op
}

async function run() {
  const withQuote = process.argv.length === 3 && process.argv[2] === '--quote'
  check((process.argv.length === 2 || withQuote) && process.env.NODE_USE_ENV_PROXY !== '1' && !process.execArgv.includes('--use-env-proxy'))
  for (const [key, port] of Object.entries({
    FIREBASE_AUTH_EMULATOR_HOST: 9099, FIRESTORE_EMULATOR_HOST: 8080,
    FIREBASE_DATABASE_EMULATOR_HOST: 9000
  })) process.env[key] ??= '127.0.0.1:' + port
  checkEnvironment()
  for (const key of ['GCLOUD_PROJECT', 'GOOGLE_CLOUD_PROJECT', 'FIREBASE_PROJECT_ID', 'NEXUS_FIREBASE_PROJECT_ID'])
    check(!process.env[key] || process.env[key] === 'demo-nexus')
  step = 'load local classroom fixtures'
  const load = async name => JSON.parse(await readFile(new URL('../.runtime/' + name, import.meta.url), 'utf8'))
  const accounts = await load('demo-accounts.json')
  const ids = await load('demo-player-ids.json')
  const roles = ['player', 'teammate', 'coach']
  check(new Set(roles.map(role => ids[role])).size === 3)
  const actors = {}
  for (const role of roles) {
    const { email, password } = accounts[role]
    check(/^[^@\s]+@example\.test$/i.test(email) && /^[a-zA-Z0-9_-]{1,128}$/.test(ids[role]))
    const auth = await expect('sign in ' + role, () => signIn(email, password))
    check(auth.localId === ids[role] && auth.idToken)
    actors[role] = { uid: auth.localId, token: auth.idToken }
  }
  const { player, teammate, coach } = actors
  const directory = 'coachDirectory/' + coach.uid
  let listing = await expect('player finds published coach', () => read(directory, player))
  check(listing.fields.published.booleanValue === true)
  if (withQuote && !listing.fields.hourlyFils) {
    check(listing.updateTime)
    const offer = { hourlyFils: 6000 }
    if (!listing.fields.headline) offer.headline = 'Retake timing and team positioning'
    const options = { version: listing.updateTime, mask: Object.keys(offer) }
    await expect('player cannot publish a coaching rate', () => write(directory, player, offer, options), [403])
    await expect('verified coach publishes sample rate', () => write(directory, coach, offer, options))
    listing = await expect('player sees published rate', () => read(directory, player))
    check(Number(listing.fields.hourlyFils?.integerValue) === offer.hourlyFils)
  }
  const minutes = 30
  const quote = {}
  if (listing.fields.hourlyFils) {
    quote.hourlyFils = Number(listing.fields.hourlyFils.integerValue)
    check(Number.isSafeInteger(quote.hourlyFils) && quote.hourlyFils >= 0)
    quote.priceFils = Math.floor(quote.hourlyFils * minutes / 60)
  }
  // Seeded at noon, 14:00 and 16:00 UTC tomorrow. Skip reserved openings.
  const tomorrow = (Math.floor(Date.now() / 86400000) + 1) * 86400
  let startEpoch, opening
  for (const hour of [12, 14, 16]) {
    const slot = tomorrow + hour * 3600
    const path = directory + '/openings/' + slot
    const { fields } = await expect('find free seeded opening', () => read(path, player), [200, 403, 404])
    if (fields?.available?.booleanValue && Number(fields.minutes.integerValue) === minutes &&
        Number(fields.startEpoch.integerValue) === slot) {
      startEpoch = slot
      opening = path
      break
    }
  }
  check(opening)
  const id = randomUUID(), competing = randomUUID()
  const booking = 'bookings/' + id
  const focus = 'Coordinated VALORANT retakes'
  const mark = available => operation(opening, { available }, { exists: true })
  // Reserve both participants in each quarter-hour and publish only busy flags.
  function quarters(actor, requestID, release = false) {
    const ops = []
    for (const bucketEpoch of [startEpoch, startEpoch + 900]) {
      for (const uid of [coach.uid, actor.uid]) {
        const lock = 'participantLocks/' + uid + '__' + bucketEpoch
        const marker = 'coachDirectory/' + uid + '/occupied/' + bucketEpoch
        if (release) ops.push({ delete: root + lock }, { delete: root + marker })
        else ops.push(operation(lock, { bookingID: requestID, coachUID: coach.uid, playerUID: actor.uid,
          startEpoch, bucketEpoch }, { exists: false }, 'createdAt'),
          operation(marker, { busy: true }, { exists: false }))
      }
    }
    return ops
  }
  function reserve(actor, requestID, pricing = quote) {
    const fields = { requestID, coachUID: coach.uid, playerUID: actor.uid, slotID: String(startEpoch),
      startEpoch, minutes, focus, status: 'requested', ...pricing }
    return batch(actor, [operation('bookings/' + requestID, fields, { exists: false }, 'createdAt'),
      mark(false), ...quarters(actor, requestID)])
  }
  async function receipt(label, actor, state) {
    const doc = await expect(label, () => read(booking, actor))
    const f = doc.fields
    check(doc.updateTime && f.requestID.stringValue === id && f.status.stringValue === state &&
      f.coachUID.stringValue === coach.uid && f.playerUID.stringValue === player.uid &&
      f.slotID.stringValue === String(startEpoch) && f.focus.stringValue === focus &&
      Number(f.startEpoch.integerValue) === startEpoch && Number(f.minutes.integerValue) === minutes &&
      f.createdAt.timestampValue && (state === 'requested' || f.updatedAt.timestampValue))
    for (const [key, value] of Object.entries(quote)) check(Number(f[key].integerValue) === value)
    return doc
  }
  if (withQuote) {
    check(Number.isSafeInteger(quote.priceFils))
    await expect('invalid booking price rejected', () => reserve(player, id,
      { ...quote, priceFils: quote.priceFils + 1 }), [403])
    const after = await expect('invalid price did not take slot', () => read(opening, player))
    check(after.fields.available.booleanValue === true)
  }
  await expect('player requests session', () => reserve(player, id))
  const request = await receipt('coach sees request', coach, 'requested')
  await expect('teammate denied private booking', () => read(booking, teammate), [403])
  const unavailable = await expect('third party sees unavailable slot', () => read(opening, teammate))
  check(unavailable.fields.available.booleanValue === false && !unavailable.fields.bookingID && !unavailable.fields.playerUID)
  const conflict = await expect('reject competing reservation', () => reserve(teammate, competing), [400, 403, 409, 412])
  if (status === 400) check(['ALREADY_EXISTS', 'FAILED_PRECONDITION', 'ABORTED'].includes(conflict.error?.status))
  await expect('no second receipt', () => read('bookings/' + competing, teammate), [403, 404])
  const confirm = () => write(booking, coach, { status: 'confirmed' },
    { version: request.updateTime, mask: ['status'], timestamp: 'updatedAt' })
  await expect('coach confirms original request', confirm)
  const confirmed = await receipt('player sees confirmation', player, 'confirmed')
  const planPath = booking + '/practicePlans/assigned'
  const steps = ['Call the entry angle.', 'Wait for the teammate before moving.']
  const plan = { title: 'Pair retake', game: 'VALORANT', objective: focus, steps, debrief: 'Compare entry timing.' }
  await expect('coach assigns ordered plan', () => write(planPath, coach, plan, { exists: false }))
  const saved = await expect('player reads ordered plan', () => read(planPath, player))
  const tasks = saved.fields.steps.arrayValue.values
  check(tasks.length === steps.length && tasks.every((item, i) => item.stringValue === steps[i]))
  await expect('teammate denied private plan', () => read(planPath, teammate), [403])
  await expect('player cancels and releases both calendars', () => batch(player, [
    operation(booking, { status: 'cancelled' }, { updateTime: confirmed.updateTime }, 'updatedAt'),
    mark(true), ...quarters(player, id, true)
  ]))
  await receipt('coach sees cancellation', coach, 'cancelled')
  const reopened = await expect('slot reopens', () => read(opening, teammate))
  check(reopened.fields.available.booleanValue === true)
  console.log(JSON.stringify({ check: 'session-cycle', environment: 'demo-nexus-loopback', passed: true,
    minutes, incorrectQuoteDenied: withQuote, quoted: Object.hasOwn(quote, 'priceFils'), privateBooking: true, conflictRejected: true,
    confirmed: true, orderedPrivatePlan: true, cancelled: true, slotReopened: true }))
}
run().catch(() => {
  console.error(JSON.stringify({ check: 'session-cycle', passed: false, step, http: status }))
  process.exitCode = 1
})
