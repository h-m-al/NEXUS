import assert from 'node:assert/strict'
import { createHash, randomUUID } from 'node:crypto'
import test from 'node:test'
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
