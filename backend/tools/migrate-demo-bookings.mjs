import { pathToFileURL } from 'node:url'
import { adminRequest, documentsPath, documentsURL } from './local-authority.mjs'

const uuid = /^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/i
const past = (start, minutes, now) => (start + minutes * 60) * 1000 <= now

async function rows(collectionId) {
  const result = await adminRequest(documentsURL + ':runQuery', 'POST',
    { structuredQuery: { from: [{ collectionId, allDescendants: true }] } })
  return result.flatMap(row => row.document ? [row.document] : [])
}

// Validate the complete retained export before changing it. Never silently choose between two bookings.
export function planBookingMigration(openings, bookings, now = Date.now()) {
  const byID = new Map(bookings.map(doc => [doc.name.split('/').at(-1), doc]))
  const busy = new Map()
  const destinations = new Set()
  const plans = []
  for (const doc of bookings) {
    const f = doc.fields
    const start = Number(f.startEpoch?.integerValue), minutes = Number(f.minutes?.integerValue)
    if (!['requested', 'confirmed'].includes(f.status?.stringValue) || past(start, minutes, now)) continue
    for (const uid of [f.coachUID?.stringValue, f.playerUID?.stringValue]) {
      if (!uid || !Number.isSafeInteger(start) || ![30, 45, 60].includes(minutes)) throw Error('Malformed active booking: ' + doc.name)
      for (let offset = 0; offset < minutes; offset += 15) {
        const key = uid + '__' + (start + offset * 60)
        if (busy.has(key)) throw Error('Resolve overlapping retained bookings before migration: ' + busy.get(key) + ' and ' + doc.name)
        busy.set(key, doc.name)
      }
    }
  }
  for (const doc of openings) {
    const f = doc.fields
    const path = doc.name.slice(documentsPath.length + 1).split('/')
    if (path.length !== 4 || path[0] !== 'coachDirectory' || path[2] !== 'openings') continue
    const [, coach, , slot] = path
    const start = Number(f.startEpoch?.integerValue), minutes = Number(f.minutes?.integerValue)
    if (!Number.isSafeInteger(start) || start <= 0 || start % 900 || ![30, 45, 60].includes(minutes)) throw Error('Invalid opening: ' + doc.name)
    const base = documentsPath + '/coachDirectory/' + coach
    const name = base + '/openings/' + start
    if (destinations.has(name)) throw Error('Multiple retained openings have the same coach and start: ' + name)
    destinations.add(name)
    if (f.available?.booleanValue !== undefined && !f.bookingID) continue
    const id = f.bookingID?.stringValue
    if (typeof id !== 'string' || (id && !uuid.test(id))) throw Error('Invalid legacy reservation: ' + doc.name)
    const writes = []
    const version = { updateTime: doc.updateTime }
    const fields = { startEpoch: f.startEpoch, minutes: f.minutes, available: { booleanValue: id === '' } }
    writes.push({ update: { name, fields }, currentDocument: name === doc.name ? version : { exists: false } })
    if (name !== doc.name) writes.push({ delete: doc.name, currentDocument: version })
    if (id) {
      const booking = byID.get(id), b = booking?.fields
      if (!b || b.coachUID?.stringValue !== coach || b.slotID?.stringValue !== slot ||
          b.startEpoch?.integerValue !== f.startEpoch.integerValue || b.minutes?.integerValue !== f.minutes.integerValue ||
          !b.playerUID?.stringValue || !b.createdAt?.timestampValue || !['requested', 'confirmed', 'completed'].includes(b.status?.stringValue)) {
        throw Error('Legacy opening does not match its private booking: ' + doc.name)
      }
      if (slot !== String(start)) writes.push({ update: { name: booking.name, fields: { slotID: { stringValue: String(start) } } },
        updateMask: { fieldPaths: ['slotID'] }, currentDocument: { updateTime: booking.updateTime } })
      if (!past(start, minutes, now)) {
        for (let offset = 0; offset < minutes; offset += 15) {
          const epoch = start + offset * 60
          for (const uid of [coach, b.playerUID.stringValue]) {
            const lock = { bookingID: { stringValue: id }, coachUID: b.coachUID, playerUID: b.playerUID,
              startEpoch: b.startEpoch, bucketEpoch: { integerValue: String(epoch) }, createdAt: b.createdAt }
            writes.push({ update: { name: documentsPath + '/participantLocks/' + uid + '__' + epoch, fields: lock },
              currentDocument: { exists: false } })
            writes.push({ update: { name: documentsPath + '/coachDirectory/' + uid + '/occupied/' + epoch,
              fields: { busy: { booleanValue: true } } }, currentDocument: { exists: false } })
          }
        }
      }
    }
    plans.push(writes)
  }
  return plans
}

export async function migrateDemoBookings(apply) {
  const [openings, bookings] = await Promise.all([rows('openings'), rows('bookings')])
  const plans = planBookingMigration(openings, bookings)
  if (apply) {
    for (const writes of plans) await adminRequest(documentsURL + ':commit', 'POST', { writes })
  }
  return plans.length
}

if (process.argv[1] && pathToFileURL(process.argv[1]).href === import.meta.url) {
  const apply = process.argv.includes('--apply')
  migrateDemoBookings(apply).then(count => console.log(count + ' local openings ' + (apply ? 'migrated' : 'ready to migrate')))
    .catch(error => { console.error(error.message); process.exitCode = 1 })
}
