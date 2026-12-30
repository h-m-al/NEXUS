import { pathToFileURL } from 'node:url'
import { setTimeout as delay } from 'node:timers/promises'
import { adminRequest, documentsPath, documentsURL } from './local-authority.mjs'
import { updateCoachProgress } from './coach-progress.mjs'
import { fulfillDemoCoach } from './fulfill-demo-coach.mjs'

const prefix = documentsPath + '/coachApplications/'

/** Scan approved applications in bounded pages. A durable private marker follows the cross-service grant. */
export async function fulfillApprovedCoaches({ signal, onError = () => {} } = {}) {
  const results = { granted: 0, failed: 0 }
  let cursor
  do {
    const query = { from: [{ collectionId: 'coachApplications' }], limit: 50,
      where: { fieldFilter: { field: { fieldPath: 'status' }, op: 'EQUAL', value: { stringValue: 'approved' } } },
      orderBy: [{ field: { fieldPath: '__name__' }, direction: 'ASCENDING' }] }
    if (cursor) query.startAt = { values: [{ referenceValue: cursor }], before: false }
    const rows = await adminRequest(documentsURL + ':runQuery', 'POST', { structuredQuery: query })
    const docs = rows.flatMap(row => row.document ? [row.document] : [])
    for (const doc of docs) {
      if (signal?.aborted) return results
      if (doc.fields?.coachGrantedAt?.timestampValue || !doc.name.startsWith(prefix)) continue
      try {
        await fulfillDemoCoach(doc.name.slice(prefix.length))
        await adminRequest(documentsURL + ':commit', 'POST', { writes: [{
          transform: { document: doc.name, fieldTransforms: [{ fieldPath: 'coachGrantedAt', setToServerValue: 'REQUEST_TIME' }] },
          currentDocument: { updateTime: doc.updateTime }
        }] })
        results.granted++
      } catch (error) {
        // A malformed fixture or a transient Auth outage must not starve other qualified applicants.
        results.failed++
        onError(error)
      }
    }
    cursor = docs.length === 50 ? docs.at(-1).name : undefined
  } while (cursor && !signal?.aborted)
  return results
}

export function startCoachFulfillmentWorker({ intervalMs = 2000, onError = error => console.error(error.message) } = {}) {
  const stopping = new AbortController()
  const { signal } = stopping
  let nextProgressCheck = 0
  const task = (async () => {
    while (!signal.aborted) {
      try { await fulfillApprovedCoaches({ signal, onError }) } catch (error) { onError(error) }
      if (!signal.aborted && Date.now() >= nextProgressCheck) {
        try { await updateCoachProgress({ signal }) } catch (error) { onError(error) }
        nextProgressCheck = Date.now() + 15000
      }
      try { await delay(intervalMs, undefined, { signal }) } catch (error) { if (!signal.aborted) throw error }
    }
  })()
  return { async stop() { stopping.abort(); await task } }
}

if (process.argv[1] && pathToFileURL(process.argv[1]).href === import.meta.url) {
  const handle = startCoachFulfillmentWorker()
  for (const name of ['SIGINT','SIGTERM']) process.once(name, () => { void handle.stop() })
}
