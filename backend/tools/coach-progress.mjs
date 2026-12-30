import { adminRequest, documentsPath, documentsURL } from './local-authority.mjs'

// Private completed receipts are the evidence. The projection publishes totals without booking or player IDs.
export async function updateCoachProgress({ signal } = {}) {
  const totals = new Map()
  let cursor, snapshot
  do {
    const query = {
      from: [{ collectionId: 'bookings' }], select: { fields: ['coachUID', 'minutes', 'rating'].map(fieldPath => ({ fieldPath })) },
      where: { fieldFilter: { field: { fieldPath: 'status' }, op: 'EQUAL', value: { stringValue: 'completed' } } },
      orderBy: [{ field: { fieldPath: '__name__' }, direction: 'ASCENDING' }], limit: 100
    }
    if (cursor) query.startAt = { values: [{ referenceValue: cursor }], before: false }
    const rows = await adminRequest(documentsURL + ':runQuery', 'POST',
      { structuredQuery: query, ...(snapshot ? { readTime: snapshot } : {}) })
    snapshot ??= rows.find(row => row.readTime)?.readTime
    const docs = rows.flatMap(row => row.document ? [row.document] : [])
    for (const { fields } of docs) {
      const uid = fields.coachUID?.stringValue, minutes = Number(fields.minutes?.integerValue)
      if (!/^[A-Za-z0-9_-]{1,128}$/.test(uid ?? '') || ![30, 45, 60].includes(minutes)) continue
      const sum = totals.get(uid) ?? { completed: 0, minutes: 0, reviews: 0, stars: 0, recommended: 0 }
      sum.completed++; sum.minutes += minutes
      const rating = Number(fields.rating?.integerValue)
      if (Number.isInteger(rating) && rating >= 1 && rating <= 5) {
        sum.reviews++; sum.stars += rating
        if (rating >= 4) sum.recommended++
      }
      totals.set(uid, sum)
    }
    cursor = docs.length === 100 ? docs.at(-1).name : undefined
  } while (cursor && !signal?.aborted)
  if (signal?.aborted) return
  for (const [uid, sum] of totals) {
    if (signal?.aborted) return
    const name = documentsPath + '/coachDirectory/' + uid + '/achievements/summary'
    const [row] = await adminRequest(documentsURL + ':batchGet', 'POST', { documents: [name] })
    const old = row?.found
    if (Object.entries(sum).every(([key, count]) => old?.fields[key]?.integerValue === String(count))) continue
    // A later pass may finish first. Completed receipts and immutable ratings make these counters monotonic.
    if (old && Object.entries(sum).some(([key, count]) => Number(old.fields[key]?.integerValue ?? 0) > count)) continue
    const fields = Object.fromEntries(Object.entries(sum).map(([k, n]) => [k, { integerValue: String(n) }]))
    await adminRequest(documentsURL + ':commit', 'POST', { writes: [{ update: { name, fields },
      currentDocument: old ? { updateTime: old.updateTime } : { exists: false } }] })
  }
}
