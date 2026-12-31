// Authenticated media for the signed-in feed. The standalone process is loopback-only.
import { createHash, randomUUID } from 'node:crypto'
import { createServer } from 'node:http'
import { mkdir, readFile, writeFile, link, unlink } from 'node:fs/promises'
import { join } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'
import { uploadClip } from './upload-clip.mjs'

const limit = 8 * 1024 * 1024
const idPattern = /^\/([a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12})$/
const fail = status => Object.assign(new Error('Media request failed'), { status })
function valid(bytes) {
  if (bytes.length < 12 || bytes.length > limit || bytes.toString('ascii', 4, 8) !== 'ftyp') throw fail(422)
}
async function readBounded(stream) {
  const parts = []
  let size = 0
  for await (const part of stream) {
    size += part.length
    if (size > limit) throw fail(413)
    parts.push(Buffer.from(part))
  }
  return Buffer.concat(parts, size)
}

export function localMedia(directory) {
  // Share a queue only while a mutation is running for this particular file.
  // Deletion cannot interleave between the final authorization and disk commit.
  const mutations = new Map()
  async function mutate(id, operation) {
    if (!idPattern.test('/'+id)) throw fail(400)
    const previous = mutations.get(id) ?? Promise.resolve()
    const work = previous.then(operation, operation)
    mutations.set(id,work)
    try { return await work }
    finally { if (mutations.get(id) === work) mutations.delete(id) }
  }
  return {
    async remove(id) {
      await mutate(id, async () => {
        try { await unlink(join(directory,id)) }
        catch (error) { if (error.code !== 'ENOENT') throw error }
      })
    },
    async get(id) {
      if (!idPattern.test('/'+id)) throw fail(400)
      try { return await readFile(join(directory, id)) }
      catch (error) { if (error.code === 'ENOENT') throw fail(404); throw error }
    },
    async put(id, bytes, beforeCommit) {
      await mutate(id, async () => {
        if (beforeCommit) await beforeCommit()
        await mkdir(directory, { recursive: true })
        const temp = join(directory, randomUUID() + '.part')
        try {
          await writeFile(temp, bytes, { flag:'wx' })
          try { await link(temp, join(directory, id)) }
          catch (error) {
            if (error.code !== 'EEXIST') throw error
            if (!(await this.get(id)).equals(bytes)) throw fail(409)
          }
        } finally { await unlink(temp).catch(error => { if (error.code !== 'ENOENT') throw error }) }
      })
    }
  }
}

export function cloudMedia(config, transport = fetch) {
  return {
    async get(id) {
      const fields = { format:'mp4', public_id:'nexus/community/' + id,
        timestamp:String(Math.floor(Date.now() / 1000)), type:'authenticated' }
      const canonical = Object.entries(fields).map(([k,v]) => k + '=' + v).join('&')
      const signature = createHash('sha256').update(canonical + config.apiSecret).digest('hex')
      const query = new URLSearchParams({ ...fields, signature, api_key:config.apiKey })
      const url = 'https://api.cloudinary.com/v1_1/' + config.cloudName + '/video/download?' + query
      let response = await transport(url, { redirect:'manual', signal:AbortSignal.timeout(45000) })
      if ([301,302,303,307,308].includes(response.status)) {
        const destination = new URL(response.headers.get('location'))
        if (destination.protocol !== 'https:' || destination.hostname !== 'res.cloudinary.com' ||
            destination.username || destination.password || destination.port) throw fail(502)
        response = await transport(destination, { redirect:'error', signal:AbortSignal.timeout(45000) })
      }
      if (!response.ok || !response.body) throw fail(response.status === 404 ? 404 : 502)
      const bytes = await readBounded(response.body)
      valid(bytes)
      return bytes
    },
    async put(id, bytes) {
      // The signed preset forbids overwrite. Recover a lost upload receipt by comparing the original.
      try {
        const receipt = await uploadClip(id, bytes, config, { transport, privateClip:true })
        if (receipt.existing && !(await this.get(id)).equals(bytes)) throw fail(409)
      }
      catch (original) {
        if (original.status === 409) throw original
        let existing
        try { existing = await this.get(id) } catch { throw original }
        if (!existing.equals(bytes)) throw fail(409)
      }
    }
  }
}

export function createGateway({ documents, lookup, storage }) {
  return async function handle(req, res) {
    res.setHeader('Cache-Control', 'private, no-store')
    try {
      const id = idPattern.exec(req.url)?.[1]
      if (!id || !['GET','PUT'].includes(req.method)) throw fail(404)
      const authorization = req.headers.authorization ?? ''
      if (!/^Bearer [^\s]+$/.test(authorization)) throw fail(401)
      const metadata = async () => {
        const doc = await fetch(documents + '/communityHighlights/' + id, {
          headers:{ authorization }, redirect:'error', signal:AbortSignal.timeout(10000) })
        if (!doc.ok) throw fail([401,403,404].includes(doc.status) ? doc.status : 502)
        return doc.json()
      }
      const {fields,updateTime} = await metadata()
      async function stillCurrent() {
        const latest = await metadata()
        if (!updateTime || latest.updateTime !== updateTime ||
            latest.fields?.ownerUID?.stringValue !== fields.ownerUID?.stringValue ||
            latest.fields?.status?.stringValue !== fields.status?.stringValue) throw fail(409)
      }
      // Private metadata can remain readable after the video is withdrawn.
      // Firestore limits a pending item to the creator and moderators.
      const state = fields?.status?.stringValue
      if (!['draft','pending','approved'].includes(state)) throw fail(403)
      if (req.method === 'PUT' || state === 'draft') {
        if (state !== 'draft') throw fail(403)
        const who = await fetch(lookup, { method:'POST', redirect:'error', headers:{ 'Content-Type':'application/json' },
          body:JSON.stringify({ idToken:authorization.slice(7) }), signal:AbortSignal.timeout(10000) })
        if (!who.ok) throw fail(401)
        const actor = (await who.json()).users?.[0]?.localId
        if (!actor || fields.ownerUID?.stringValue !== actor) throw fail(403)
      }
      if (req.method === 'GET') {
        const bytes = await storage.get(id)
        valid(bytes)
        await stillCurrent()
        res.writeHead(200, { 'Content-Type':'video/mp4', 'Content-Length':bytes.length })
        return res.end(bytes)
      }
      if (req.headers['content-type'] !== 'video/mp4') throw fail(415)
      if (Number(req.headers['content-length']) > limit) throw fail(413)
      const bytes = req.rawBody ?? await readBounded(req)
      valid(bytes)
      if (storage.remove) await storage.put(id, bytes, stillCurrent)
      else { await stillCurrent(); await storage.put(id, bytes) }
      res.writeHead(204).end()
    } catch (error) { res.writeHead(error.status ?? 502).end() }
  }
}

// Firebase HTTPS handler for a separately provisioned team project.
export async function highlightMedia(req, res) {
  const project = process.env.GCLOUD_PROJECT
  const config = { cloudName:process.env.CLOUDINARY_CLOUD_NAME, apiKey:process.env.CLOUDINARY_API_KEY,
    apiSecret:process.env.CLOUDINARY_API_SECRET, preset:process.env.CLOUDINARY_SIGNED_PRESET }
  if (!/^[a-z][a-z0-9-]{4,29}$/.test(project ?? '') || !process.env.FIREBASE_WEB_API_KEY ||
      !/^[a-z0-9_-]{1,63}$/.test(config.cloudName ?? '') || !config.apiKey || !config.apiSecret || !config.preset) {
    return res.writeHead(503).end()
  }
  return createGateway({ documents:'https://firestore.googleapis.com/v1/projects/' + project + '/databases/(default)/documents',
    lookup:'https://identitytoolkit.googleapis.com/v1/accounts:lookup?key=' + encodeURIComponent(process.env.FIREBASE_WEB_API_KEY),
    storage:cloudMedia(config) })(req, res)
}

if (process.argv[1] && pathToFileURL(process.argv[1]).href === import.meta.url) {
  const directory = process.argv[2] ?? new URL('../.runtime/media/', import.meta.url)
  const mediaDirectory = directory instanceof URL ? fileURLToPath(directory) : directory
  const storage = localMedia(mediaDirectory)
  const { localRemoval } = await import('../tools/remove-local-account.mjs')
  const removal = localRemoval(storage)
  const handler = createGateway({
    documents:'http://127.0.0.1:8080/v1/projects/demo-nexus/databases/(default)/documents',
    lookup:'http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1/accounts:lookup?key=demo-key',
    storage })
  // Only the local demo listener exposes this route. Re-run interrupted jobs after restart.
  const resume = () => removal.resume().catch(() => {})
  setInterval(resume,15000).unref()
  resume()
  createServer((req,res) => req.url === '/account/removal' ? removal.handle(req,res) : handler(req,res)).listen(8787, '127.0.0.1', () => console.log('Demo media listening on 127.0.0.1:8787'))
}
