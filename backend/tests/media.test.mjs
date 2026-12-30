import assert from 'node:assert/strict'
import { createHash, randomUUID } from 'node:crypto'
import test from 'node:test'
import { cloudMedia } from '../media/highlight-gateway.mjs'
import { uploadClip } from '../media/upload-clip.mjs'

const clip = Buffer.from('0000ftypisom0000')
const cfg = { cloudName: 'nexus-demo', apiKey: '1234', apiSecret: randomUUID(), preset: 'approved-clips' }
function receipt(form) {
  return { public_id: form.get('public_id'), version: 17, resource_type: 'video', type: 'upload', format: 'mp4' }
}
test('operator media adapter signs an MP4 multipart upload and derives a scoped CDN URL', async () => {
  const result = await uploadClip('val-retake', clip, cfg, { now: () => 1500000000000, transport: async (url, req) => {
    assert.equal(url, 'https://api.cloudinary.com/v1_1/nexus-demo/video/upload')
    assert.equal(req.method, 'POST')
    assert.equal(req.redirect, 'error')
    const form = req.body, id = 'nexus/sprint2/val-retake'
    const canonical = 'overwrite=false&public_id=' + id + '&timestamp=1500000000&upload_preset=approved-clips'
    assert.equal(form.get('signature'), createHash('sha256').update(canonical + cfg.apiSecret).digest('hex'))
    assert.equal(form.get('api_secret'), null)
    assert.equal(form.get('file').type, 'video/mp4')
    assert.deepEqual(Buffer.from(await form.get('file').arrayBuffer()), clip)
    return Response.json({ ...receipt(form), secure_url: 'https://unexpected.example.test/ignore' })
  } })
  assert.equal(result.deliveryURL, 'https://res.cloudinary.com/nexus-demo/video/upload/v17/' + result.publicID + '.mp4')
  assert.ok(!JSON.stringify(result).includes(cfg.apiSecret))
})
test('missing configuration, impersonated destinations and unaccepted input fail before transport', async () => {
  const never = async () => { assert.fail('transport must not be reached') }
  for (const patch of [{ cloudName: 'another/host' }, { apiSecret: '' }, { preset: '&unsigned=true' }]) {
    await assert.rejects(uploadClip('val-retake', clip, { ...cfg, ...patch }, { transport: never }), /configuration/)
  }
  await assert.rejects(uploadClip('../other', clip, cfg, { transport: never }), /catalog ID/)
  for (const bytes of [Buffer.from('not media'), Buffer.alloc(9 * 1024 * 1024)]) {
    await assert.rejects(uploadClip('val-retake', bytes, cfg, { transport: never }), /MP4/)
  }
})
test('upstream failure or unexpected response never publishes a delivery URL', async () => {
  await assert.rejects(uploadClip('val-retake', clip, cfg, { transport: async () => new Response(null, { status: 429 }) }), /429/)
  await assert.rejects(uploadClip('val-retake', clip, cfg, { transport: async (_, req) =>
    Response.json({ ...receipt(req.body), public_id: 'someone-else' }) }), /metadata/)
})

test('private media signs authenticated uploads and never hands the client a provider token', async () => {
  const id = randomUUID()
  const storage = cloudMedia(cfg, async (url, request) => {
    if (request.method === 'POST') {
      const form = request.body
      assert.equal(form.get('type'), 'authenticated')
      assert.equal(form.get('overwrite'), 'false')
      assert.equal(form.get('public_id'), 'nexus/community/' + id)
      return Response.json({ ...receipt(form), type:'authenticated', existing:true })
    }
    const query = new URL(url).searchParams
    assert.equal(query.get('type'), 'authenticated')
    assert.equal(query.get('public_id'), 'nexus/community/' + id)
    assert.equal(query.has('signature'), true)
    return new Response(clip)
  })
  await storage.put(id, clip)
  await assert.rejects(storage.put(id, Buffer.concat([clip, Buffer.from('different')])), error => error.status === 409)
  assert.deepEqual(await storage.get(id), clip)
})
