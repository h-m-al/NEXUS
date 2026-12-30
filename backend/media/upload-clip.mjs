// Trusted operator tool; the mobile app needs only the returned HTTPS delivery URL.
import { createHash } from 'node:crypto'
import { open } from 'node:fs/promises'
import { pathToFileURL } from 'node:url'

const maxBytes = 8 * 1024 * 1024
const slug = /^[a-z0-9][a-z0-9_-]{0,62}$/i
export async function uploadClip(catalogID, bytes, config, { transport = fetch, now = Date.now, privateClip = false } = {}) {
  if (typeof catalogID !== 'string' || !/^[a-z0-9][a-z0-9-]{0,63}$/.test(catalogID)) throw Error('Invalid catalog ID.')
  const { cloudName, apiKey, apiSecret, preset } = config
  if (!slug.test(cloudName ?? '') || !slug.test(preset ?? '') || !/^\d+$/.test(apiKey ?? '') ||
      typeof apiSecret !== 'string' || !apiSecret.trim()) throw Error('Incomplete server-side Cloudinary configuration.')
  if (!Buffer.isBuffer(bytes) || bytes.length < 12 || bytes.length > maxBytes ||
      bytes.toString('ascii', 4, 8) !== 'ftyp') throw Error('Choose an MP4 up to 8 MiB.')
  const id = (privateClip ? 'nexus/community/' : 'nexus/sprint2/') + catalogID
  const timestamp = String(Math.floor(now() / 1000))
  const params = { overwrite: 'false', public_id: id, timestamp, upload_preset: preset }
  if (privateClip) params.type = 'authenticated'
  const canonical = Object.entries(params).sort(([a], [b]) => a < b ? -1 : a > b ? 1 : 0)
    .map(([k, v]) => k + '=' + v).join('&')
  const signature = createHash('sha256').update(canonical + apiSecret).digest('hex')
  const form = new FormData()
  for (const [key, value] of Object.entries(params)) form.set(key, value)
  form.set('api_key', apiKey)
  form.set('signature', signature)
  form.set('file', new Blob([bytes], { type: 'video/mp4' }), 'clip.mp4')

  const response = await transport('https://api.cloudinary.com/v1_1/' + cloudName + '/video/upload', {
    method: 'POST', body: form, redirect: 'error', signal: AbortSignal.timeout(45000)
  })
  if (!response.ok) throw Error('Cloudinary upload returned HTTP ' + response.status + '.')
  const result = await response.json()
  if (result.public_id !== id || result.resource_type !== 'video' || result.type !== (privateClip ? 'authenticated' : 'upload') ||
      result.format !== 'mp4' || !Number.isSafeInteger(result.version) || result.version < 1) {
    throw Error('Cloudinary returned unexpected asset metadata.')
  }
  if (privateClip) return { publicID: id, version: result.version, existing: result.existing === true }
  const url = 'https://res.cloudinary.com/' + cloudName + '/video/upload/v' + result.version + '/' + id + '.mp4'
  return { publicID: id, version: result.version, deliveryURL: url }
}

async function main() {
  if (process.argv.length !== 4) throw Error('Usage: node media/upload-clip.mjs catalog-id path/to/approved.mp4')
  const file = await open(process.argv[3], 'r')
  let bytes
  try {
    const stat = await file.stat()
    if (!stat.isFile() || stat.size > maxBytes || stat.size < 12) throw Error('Choose an MP4 file up to 8 MiB.')
    // Bound the read even if another process is still writing the selected path.
    bytes = Buffer.alloc(stat.size)
    let offset = 0
    while (offset < bytes.length) {
      const result = await file.read(bytes, offset, bytes.length - offset, offset)
      if (!result.bytesRead) throw Error('Selected file changed during the read.')
      offset += result.bytesRead
    }
    const after = await file.stat()
    if (after.size !== stat.size || after.mtimeMs !== stat.mtimeMs) throw Error('Selected file changed during the read.')
  } finally { await file.close() }
  const result = await uploadClip(process.argv[2], bytes, { cloudName: process.env.CLOUDINARY_CLOUD_NAME,
    apiKey: process.env.CLOUDINARY_API_KEY, apiSecret: process.env.CLOUDINARY_API_SECRET,
    preset: process.env.CLOUDINARY_SIGNED_PRESET })
  console.log(JSON.stringify(result))
}
if (process.argv[1] && pathToFileURL(process.argv[1]).href === import.meta.url) {
  main().catch(error => { console.error(error.message); process.exitCode = 1 })
}
