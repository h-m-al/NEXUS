import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import { before, test } from 'node:test'
import { checkEnvironment, erase, list, read, user, write } from './client.mjs'

import { verifiedCoach } from './booking-fixture.mjs'
import { planBookingMigration } from '../tools/migrate-demo-bookings.mjs'
import { fulfillDemoCoach } from '../tools/fulfill-demo-coach.mjs'

const project = 'demo-nexus'
const database = 'projects/' + project + '/databases/(default)'
const commitURL = 'http://127.0.0.1:8080/v1/' + database + '/documents:commit'

let playerA, playerB, outsider, coach
before(async () => {
  checkEnvironment()
  ;[playerA, playerB, outsider, coach] = await Promise.all([user(), user(), user(), verifiedCoach()])
})

function futureQuarterHour(hoursAhead = 24) {
  const nowSec = Math.floor(Date.now() / 1000)
  return Math.ceil((nowSec + hoursAhead * 3600) / 900) * 900
}

function nextUtcMidnightBeforeQuarterHour() {
  const day = 86400
  const nextMidnight = (Math.floor(Date.now() / 1000 / day) + 10) * day
  return nextMidnight - 900 // 23:45 UTC
}

function firestoreValue(value) {
  if (typeof value === 'boolean') return { booleanValue: value }
  if (typeof value === 'number') return { integerValue: String(value) }
  return { stringValue: value }
}

function createOp(path, fields) {
  return {
    update: {
      name: database + '/documents/' + path,
      fields: Object.fromEntries(Object.entries(fields).map(([k, v]) => [k, firestoreValue(v)]))
    },
    currentDocument: { exists: false },
    updateTransforms: [{ fieldPath: 'createdAt', setToServerValue: 'REQUEST_TIME' }]
  }
}

async function commitBatch(actor, writes) {
  const headers = { 'Content-Type': 'application/json' }
  if (actor?.token) headers.Authorization = 'Bearer ' + actor.token
  const response = await fetch(commitURL, {
    method: 'POST',
    headers,
    redirect: 'error',
    signal: AbortSignal.timeout(12000),
    body: JSON.stringify({ writes })
  })
  return { status: response.status, body: await response.json() }
}

function reservationWrites({ requestID, coachUID, playerUID, slotID, startEpoch, minutes, focus, status = 'requested' }) {
  const bookingOp = createOp('bookings/' + requestID, {
    requestID, coachUID, playerUID, slotID, startEpoch, minutes, focus, status
  })
  const bucketCount = Math.max(2, Math.floor(minutes / 15))
  const locks = []
  for (let i = 0; i < bucketCount; i++) {
    const bucketEpoch = startEpoch + i * 900
    for (const uid of new Set([coachUID, playerUID])) {
      locks.push(createOp(`participantLocks/${uid}__${bucketEpoch}`, {
        bookingID: requestID, coachUID, playerUID, startEpoch, bucketEpoch
      }))
      locks.push({ update: { name: database + `/documents/coachDirectory/${uid}/occupied/${bucketEpoch}`,
        fields: { busy: { booleanValue: true } } }, currentDocument: { exists: false } })
    }
  }
  const opening = {
    update: { name: database + '/documents/coachDirectory/' + coachUID + '/openings/' + slotID,
      fields: { available: { booleanValue: false } } },
    updateMask: { fieldPaths: ['available'] }, currentDocument: { exists: true }
  }
  return [bookingOp, ...locks, opening]
}

async function reserveIdempotent(actor, params) {
  params = { ...params, slotID: String(params.startEpoch) }
  const path = 'coachDirectory/' + coach.uid + '/openings/' + params.slotID
  await write(path, coach, { startEpoch: params.startEpoch, minutes: params.minutes, available: true }, { exists: false })
  const res = await commitBatch(actor, reservationWrites(params))
  if (res.status === 200) {
    const saved = await read('bookings/' + params.requestID, actor)
    assert.equal(saved.status, 200)
    return { status: 200, replayed: false, booking: saved.body }
  }
  // Idempotent retry recovery: if the same requestID was already committed by this player with identical fields, return it.
  if ([400, 403, 409, 412].includes(res.status)) {
    const existing = await read('bookings/' + params.requestID, actor)
    if (existing.status === 200) {
      const f = existing.body.fields
      const same = f.requestID?.stringValue === params.requestID
        && f.playerUID?.stringValue === actor.uid
        && f.coachUID?.stringValue === params.coachUID
        && f.slotID?.stringValue === params.slotID
        && Number(f.startEpoch?.integerValue) === params.startEpoch
        && Number(f.minutes?.integerValue) === params.minutes
        && f.focus?.stringValue === params.focus
      if (same) return { status: 200, replayed: true, booking: existing.body }
      return { status: 409, replayed: false, error: 'REQUEST_ID_MISMATCH' }
    }
  }
  return { status: res.status, replayed: false, body: res.body }
}

test('first request persists an authenticated booking readable only by player and coach', async () => {
  const requestID = randomUUID()
  const startEpoch = futureQuarterHour(24)
  const result = await reserveIdempotent(playerA, {
    requestID, coachUID: coach.uid, playerUID: playerA.uid,
    slotID: 'studio-initial-1', startEpoch, minutes: 45, focus: 'Post-plant retake timing'
  })
  assert.equal(result.status, 200, JSON.stringify(result.body))
  assert.equal(result.replayed, false)
  assert.equal(result.booking.fields.playerUID.stringValue, playerA.uid)
  assert.equal(result.booking.fields.coachUID.stringValue, coach.uid)
  assert.equal(Number(result.booking.fields.minutes.integerValue), 45)
  assert.equal(result.booking.fields.status.stringValue, 'requested')
  assert.ok(result.booking.fields.createdAt.timestampValue)

  // Coach can read; third account and anonymous cannot read, list, modify or delete.
  assert.equal((await read('bookings/' + requestID, coach)).status, 200)
  assert.equal((await read('bookings/' + requestID, outsider)).status, 403)
  assert.equal((await read('bookings/' + requestID)).status, 403)
  assert.equal((await list('bookings', playerA)).status, 403)
  assert.equal((await list('participantLocks', playerA)).status, 403)
  assert.equal((await erase('bookings/' + requestID, outsider)).status, 403)
  assert.equal((await erase('bookings/' + requestID, playerA)).status, 403)
  assert.equal((await write('bookings/' + requestID, outsider, { status: 'cancelled' }, { mask: ['status'] })).status, 403)
})

test('client retry with the same request ID returns the original booking with no duplicate', async () => {
  const requestID = randomUUID()
  const params = {
    requestID, coachUID: coach.uid, playerUID: playerA.uid,
    slotID: 'studio-initial-2', startEpoch: futureQuarterHour(30), minutes: 30, focus: 'Crosshair placement'
  }
  const first = await reserveIdempotent(playerA, params)
  const retry = await reserveIdempotent(playerA, params)
  assert.equal(first.status, 200)
  assert.equal(first.replayed, false)
  assert.equal(retry.status, 200)
  assert.equal(retry.replayed, true)
  assert.equal(retry.booking.name, first.booking.name)
  assert.equal(retry.booking.fields.createdAt.timestampValue, first.booking.fields.createdAt.timestampValue)

  // Reusing the same requestID with altered parameters or by another player is rejected.
  const altered = await reserveIdempotent(playerA, { ...params, focus: 'Different focus' })
  assert.equal(altered.status, 409)
  const hijacked = await reserveIdempotent(playerB, { ...params, playerUID: playerB.uid })
  assert.notEqual(hijacked.status, 200)
})

test('concurrent requests for the same or overlapping slot leave strictly one winner and allow recovery', async () => {
  const contestedStart = futureQuarterHour(40)
  const reqA = randomUUID(), reqB = randomUUID()
  const [resA, resB] = await Promise.all([
    reserveIdempotent(playerA, {
      requestID: reqA, coachUID: coach.uid, playerUID: playerA.uid,
      slotID: 'studio-race', startEpoch: contestedStart, minutes: 60, focus: 'Player A race'
    }),
    reserveIdempotent(playerB, {
      requestID: reqB, coachUID: coach.uid, playerUID: playerB.uid,
      slotID: 'studio-race', startEpoch: contestedStart, minutes: 60, focus: 'Player B race'
    })
  ])
  const winners = [resA, resB].filter(r => r.status === 200)
  const losers = [resA, resB].filter(r => r.status !== 200)
  assert.equal(winners.length, 1, JSON.stringify(losers.map(r => r.body)))
  assert.equal(losers.length, 1)
  assert.ok([400, 403, 409, 412].includes(losers[0].status))

  // Verify loser's booking document was rolled back and never created.
  const loserID = resA.status === 200 ? reqB : reqA
  const loserActor = resA.status === 200 ? playerB : playerA
  const loserCheck = await read('bookings/' + loserID, loserActor)
  assert.ok([403, 404].includes(loserCheck.status))

  // Recoverable conflict: loser selects the next free hour and succeeds.
  const recovery = await reserveIdempotent(loserActor, {
    requestID: randomUUID(), coachUID: coach.uid, playerUID: loserActor.uid,
    slotID: 'studio-race', startEpoch: contestedStart + 3600, minutes: 30, focus: 'Recovered next opening'
  })
  assert.equal(recovery.status, 200)

  // Overlapping concurrent race: 60m at T vs 30m at T+30m share buckets T+1800 and T+2700.
  const overlapStart = futureQuarterHour(50)
  const [ovA, ovB] = await Promise.all([
    reserveIdempotent(playerA, {
      requestID: randomUUID(), coachUID: coach.uid, playerUID: playerA.uid,
      slotID: 'studio-overlap', startEpoch: overlapStart, minutes: 60, focus: '60m slot'
    }),
    reserveIdempotent(playerB, {
      requestID: randomUUID(), coachUID: coach.uid, playerUID: playerB.uid,
      slotID: 'studio-overlap', startEpoch: overlapStart + 1800, minutes: 30, focus: '30m overlapping slot'
    })
  ])
  assert.equal([ovA, ovB].filter(r => r.status === 200).length, 1)
})

test('wrong owner, orphan writes, invalid/expired slots and midnight date-boundary overlaps are refused', async () => {
  const validStart = futureQuarterHour(60)

  assert.equal((await write('coachDirectory/' + coach.uid + '/openings/' + validStart, coach,
    { startEpoch: validStart, minutes: 30, available: true }, { exists: false })).status, 200)

  // Wrong owner impersonation and self-booking.
  assert.equal((await commitBatch(playerB, reservationWrites({
    requestID: randomUUID(), coachUID: coach.uid, playerUID: playerA.uid,
    slotID: String(validStart), startEpoch: validStart, minutes: 30, focus: 'Impersonated'
  }))).status, 403)
  assert.equal((await commitBatch(coach, reservationWrites({
    requestID: randomUUID(), coachUID: coach.uid, playerUID: coach.uid,
    slotID: String(validStart), startEpoch: validStart, minutes: 30, focus: 'Self book'
  }))).status, 403)
  assert.equal((await commitBatch(undefined, reservationWrites({
    requestID: randomUUID(), coachUID: coach.uid, playerUID: playerA.uid,
    slotID: String(validStart), startEpoch: validStart, minutes: 30, focus: 'Anonymous'
  }))).status, 403)

  // Orphan booking without both participant locks, or orphan lock without booking.
  const orphanOps = reservationWrites({
    requestID: randomUUID(), coachUID: coach.uid, playerUID: playerA.uid,
    slotID: String(validStart), startEpoch: validStart, minutes: 30, focus: 'Orphan test'
  })
  assert.equal((await commitBatch(playerA, [orphanOps[0]])).status, 403)
  assert.equal((await commitBatch(playerA, [orphanOps[1]])).status, 403)

  // Expired/past slot, off-quarter-hour start, unsupported duration, blank focus.
  const pastStart = Math.floor((Date.now() / 1000 - 3600) / 900) * 900
  assert.equal((await commitBatch(playerA, reservationWrites({
    requestID: randomUUID(), coachUID: coach.uid, playerUID: playerA.uid,
    slotID: String(validStart), startEpoch: pastStart, minutes: 30, focus: 'Expired'
  }))).status, 403)
  assert.equal((await commitBatch(playerA, reservationWrites({
    requestID: randomUUID(), coachUID: coach.uid, playerUID: playerA.uid,
    slotID: String(validStart), startEpoch: validStart + 60, minutes: 30, focus: 'Off quarter hour'
  }))).status, 403)
  assert.equal((await commitBatch(playerA, reservationWrites({
    requestID: randomUUID(), coachUID: coach.uid, playerUID: playerA.uid,
    slotID: String(validStart), startEpoch: validStart, minutes: 15, focus: 'Bad duration'
  }))).status, 403)
  assert.equal((await commitBatch(playerA, reservationWrites({
    requestID: randomUUID(), coachUID: coach.uid, playerUID: playerA.uid,
    slotID: String(validStart), startEpoch: validStart, minutes: 30, focus: '   '
  }))).status, 403)

  // Midnight UTC boundary overlap: 23:45 (30m -> ends 00:15 next day) blocks 00:00 next day.
  const midnightMinus15 = nextUtcMidnightBeforeQuarterHour()
  const beforeMidnight = await reserveIdempotent(playerA, {
    requestID: randomUUID(), coachUID: coach.uid, playerUID: playerA.uid,
    slotID: 'midnight-slot', startEpoch: midnightMinus15, minutes: 30, focus: 'Cross-midnight session'
  })
  assert.equal(beforeMidnight.status, 200)
  const afterMidnight = await reserveIdempotent(playerB, {
    requestID: randomUUID(), coachUID: coach.uid, playerUID: playerB.uid,
    slotID: 'midnight-slot', startEpoch: midnightMinus15 + 900, minutes: 30, focus: 'Conflicting 00:00 session'
  })
  assert.notEqual(afterMidnight.status, 200)
})

test('only the verified assigned coach can confirm; the receipt is private and cannot finish early', async () => {
  const startEpoch = futureQuarterHour(77)
  const requestID = randomUUID()
  const result = await reserveIdempotent(playerA, {
    requestID, coachUID: coach.uid, playerUID: playerA.uid, slotID: 'decision', startEpoch, minutes: 30, focus: 'Recovery'
  })
  assert.equal(result.status, 200)
  const path = 'bookings/' + requestID
  const decide = (actor, status, extra = {}) => write(path, actor, { status, ...extra },
    { mask: ['status', ...Object.keys(extra)], timestamp: 'updatedAt' })
  assert.equal((await decide(playerA, 'confirmed')).status, 403)
  assert.equal((await decide(outsider, 'confirmed')).status, 403)
  assert.equal((await decide(coach, 'confirmed', { focus: 'Replaced' })).status, 403)
  assert.equal((await decide(coach, 'confirmed')).status, 200)
  assert.equal((await read(path, playerA)).body.fields.status.stringValue, 'confirmed')
  assert.equal((await decide(coach, 'completed')).status, 403)
  assert.equal((await decide(playerA, 'cancelled')).status, 403)
})

test('a player cannot reserve overlapping times with different coaches or book unpublished availability', async () => {
  const second = await verifiedCoach(), startEpoch = futureQuarterHour(100)
  const slot = String(startEpoch)
  const opening = 'coachDirectory/' + second.uid + '/openings/' + slot
  const fields = { startEpoch, minutes: 45, available: true }
  const params = { coachUID: second.uid, slotID: slot, startEpoch, minutes: 45, focus: 'Positioning' }
  assert.equal((await write(opening, playerA, fields, { exists: false })).status, 403)
  assert.notEqual((await commitBatch(playerA, reservationWrites({ ...params, playerUID: playerA.uid, requestID: randomUUID() }))).status, 200)
  assert.equal((await write(opening, second, fields, { exists: false })).status, 200)
  assert.equal((await reserveIdempotent(playerA, { ...params, coachUID: coach.uid, slotID: 'first-coach',
    playerUID: playerA.uid, requestID: randomUUID() })).status, 200)
  assert.notEqual((await commitBatch(playerA, reservationWrites({ ...params, playerUID: playerA.uid, requestID: randomUUID() }))).status, 200)
  assert.equal((await commitBatch(playerB, reservationWrites({ ...params, playerUID: playerB.uid, requestID: randomUUID() }))).status, 200)
})

test('a verified coach can occupy each quarter in only one role, and a public opening never discloses a reservation ID', async () => {
  const teacher = await verifiedCoach()
  const startEpoch = futureQuarterHour(125)
  const slotID = String(startEpoch)
  const fields = { startEpoch, minutes: 60, available: true }
  for (const owner of [teacher, coach]) {
    assert.equal((await write('coachDirectory/' + owner.uid + '/openings/' + slotID, owner, fields, { exists: false })).status, 200)
  }
  const study = { requestID: randomUUID(), playerUID: coach.uid, coachUID: teacher.uid, slotID, startEpoch, minutes: 60, focus: 'Learn' }
  const teach = { ...study, requestID: randomUUID(), playerUID: playerA.uid, coachUID: coach.uid, focus: 'Teach' }
  const results = await Promise.all([commitBatch(coach, reservationWrites(study)), commitBatch(playerA, reservationWrites(teach))])
  assert.equal(results.filter(item => item.status === 200).length, 1, JSON.stringify(results))
  const winning = results[0].status === 200 ? study : teach
  const prefix = 'coachDirectory/' + winning.coachUID + '/'
  const publicFields = (await read(prefix + 'openings/' + slotID, outsider)).body.fields
  assert.deepEqual(Object.keys(publicFields).sort(), ['available', 'minutes', 'startEpoch'])
  assert.equal(publicFields.available.booleanValue, false)
  const occupied = await read(prefix + 'occupied/' + startEpoch, outsider)
  assert.deepEqual(occupied.body.fields, { busy: { booleanValue: true } })
  assert.equal((await read(prefix + 'occupied/' + (startEpoch + 3600), outsider)).status, 403)
  assert.equal((await list(prefix + 'occupied', outsider)).status, 403)
  assert.equal((await read('participantLocks/' + coach.uid + '__' + startEpoch, outsider)).status, 403)
  assert.equal((await erase(prefix + 'occupied/' + startEpoch, outsider)).status, 403)
  assert.equal((await read('bookings/' + winning.requestID, outsider)).status, 403)
})

test('retained emulator openings migrate once while keeping the booking receipt private', async () => {
  const oldCoach = await verifiedCoach()
  const startEpoch = futureQuarterHour(300)
  const oldSlot = 'legacy-fixture'
  const requestID = randomUUID()
  const admin = { token: 'owner' }
  const base = 'coachDirectory/' + oldCoach.uid
  const old = base + '/openings/' + oldSlot
  const receipt = 'bookings/' + requestID
  const bookingFields = { requestID, coachUID: oldCoach.uid, playerUID: outsider.uid, slotID: oldSlot,
    startEpoch, minutes: 30, focus: 'Retained', status: 'requested' }
  assert.equal((await write(receipt, admin, bookingFields, { timestamp: 'createdAt', exists: false })).status, 200)
  assert.equal((await write(old, admin, { startEpoch, minutes: 30, bookingID: requestID }, { exists: false })).status, 200)
  assert.equal((await read(old, playerA)).status, 403)
  const [legacy, receiptDoc] = await Promise.all([read(old, admin), read(receipt, admin)])
  const plans = planBookingMigration([legacy.body], [receiptDoc.body])
  assert.equal(plans.length, 1)
  const conflict = { ...receiptDoc.body, name: database + '/documents/bookings/' + randomUUID(),
    fields: { ...receiptDoc.body.fields, playerUID: { stringValue: oldCoach.uid }, coachUID: { stringValue: playerB.uid } } }
  assert.throws(() => planBookingMigration([legacy.body], [receiptDoc.body, conflict]), /overlapping retained bookings/)
  assert.equal((await commitBatch(admin, plans[0])).status, 200)
  const now = await read(base + '/openings/' + startEpoch, playerA)
  assert.equal(now.body.fields.bookingID, undefined)
  assert.equal(now.body.fields.available.booleanValue, false)
  assert.equal((await read(base + '/occupied/' + startEpoch, playerA)).body.fields.busy.booleanValue, true)
  const updated = await read(receipt, outsider)
  assert.equal(updated.body.fields.slotID.stringValue, String(startEpoch))
  assert.equal(updated.body.fields.requestID.stringValue, requestID)
  assert.equal(updated.body.fields.createdAt.timestampValue, receiptDoc.body.fields.createdAt.timestampValue)
  assert.deepEqual(planBookingMigration([now.body], [updated.body]), [])
})

test('a participant cannot change session times, free locks or assign a move without the replacement opening and both calendars', async () => {
  const startEpoch = futureQuarterHour(340)
  const choice = startEpoch + 7200
  const id = randomUUID()
  const reservation = await reserveIdempotent(playerA, { requestID: id, coachUID: coach.uid, playerUID: playerA.uid,
    slotID: String(startEpoch), startEpoch, minutes: 60, focus: 'Shared drills' })
  assert.equal(reservation.status, 200)
  const fields = { slotID: String(choice), startEpoch: choice, minutes: 30, previousStart: startEpoch,
    previousMinutes: 60, status: 'confirmed' }
  for (const actor of [outsider, playerA, coach]) {
    assert.equal((await write('bookings/' + id, actor, fields,
      { mask: Object.keys(fields), timestamp: 'movedAt' })).status, 403)
  }
  const lock = 'participantLocks/' + coach.uid + '__' + startEpoch
  assert.equal((await erase(lock, playerA)).status, 403)
  assert.equal((await read('bookings/' + id, playerA)).body.fields.startEpoch.integerValue, String(startEpoch))
})

test('verified coaches control only their own offer and booking prices match the published rate', async () => {
  const provider = await verifiedCoach()
  const directory = 'coachDirectory/' + provider.uid
  const fields = { headline: 'Positioning review', hourlyFils: 8250 }
  const save = (actor, values) => write(directory, actor, values, { mask: Object.keys(values) })
  for (const actor of [outsider, coach]) assert.equal((await save(actor, fields)).status, 403)
  assert.equal((await save(provider, { ...fields, published: false })).status, 403)
  assert.equal((await save(provider, { ...fields, hourlyFils: -1 })).status, 403)
  assert.equal((await save(provider, fields)).status, 200)
  await fulfillDemoCoach(provider.uid)
  assert.equal((await read(directory, playerA)).body.fields.hourlyFils.integerValue, '8250')
  const startEpoch = futureQuarterHour(400), slotID = String(startEpoch)
  assert.equal((await write(directory + '/openings/' + slotID, provider, { startEpoch, minutes: 45, available: true })).status, 200)
  const params = { requestID: randomUUID(), coachUID: provider.uid, playerUID: playerA.uid, slotID,
    startEpoch, minutes: 45, focus: 'Rotations' }
  const batch = reservationWrites(params)
  assert.equal((await commitBatch(playerA, batch)).status, 403)
  const snapshot = batch[0].update.fields
  snapshot.hourlyFils = { integerValue: '8250' }
  snapshot.priceFils = { integerValue: '0' }
  assert.equal((await commitBatch(playerA, batch)).status, 403)
  snapshot.priceFils = { integerValue: '6187' }
  assert.equal((await commitBatch(playerA, batch)).status, 200)
  assert.equal((await write('bookings/' + params.requestID, provider, { priceFils: 5000 }, { mask: ['priceFils'] })).status, 403)
})

test('only the owning verified coach edits open availability and a booked window preserves its duration', async () => {
  const startEpoch = futureQuarterHour(430), slotID = String(startEpoch)
  const path = 'coachDirectory/' + coach.uid + '/openings/' + slotID
  assert.equal((await write(path, coach, { startEpoch, minutes: 45, available: true }, { exists: false })).status, 200)
  const edit = (actor, minutes) => write(path, actor, { minutes }, { mask: ['minutes'] })
  assert.equal((await edit(playerA, 30)).status, 403)
  assert.equal((await edit(coach, 90)).status, 403)
  assert.equal((await edit(coach, 60)).status, 200)
  const id = randomUUID()
  const params = { requestID: id, coachUID: coach.uid, playerUID: playerA.uid, slotID, startEpoch, minutes: 60, focus: 'Review' }
  assert.equal((await commitBatch(playerA, reservationWrites(params))).status, 200)
  assert.equal((await edit(coach, 30)).status, 403)
  assert.equal((await erase(path, coach)).status, 403)
  assert.equal((await write('bookings/' + id, playerA, { status: 'declined' },
    { mask: ['status'], timestamp: 'updatedAt' })).status, 403)
})
