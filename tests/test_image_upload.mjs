import test from 'node:test'
import assert from 'node:assert/strict'
import { prepareImage } from '../demo/virtual-tryon/lib/image-upload.ts'

test('ordinary JPEG stays unchanged and makes no request', async t => {
  t.mock.method(globalThis, 'fetch', () => { throw new Error('unexpected network call') })
  const file = new File(['jpeg'], 'photo.jpg', { type: 'image/jpeg' })
  assert.equal(await prepareImage(file), file)
})

test('HEIC filename without MIME converts before returning a previewable File', async t => {
  const file = new File(['heic'], 'iPhone.HEIC', { lastModified: 123 })
  t.mock.method(globalThis, 'fetch', async (url, init) => {
    assert.equal(url, '/api/v1/images/normalize')
    assert.equal(init.method, 'POST')
    assert.equal(init.body.get('image').name, 'iPhone.HEIC')
    return new Response(new Blob(['jpeg'], { type: 'image/jpeg' }))
  })
  const converted = await prepareImage(file)
  assert.equal(converted.name, 'iPhone.jpg')
  assert.equal(converted.type, 'image/jpeg')
  assert.equal(converted.lastModified, 123)
  assert.equal(await converted.text(), 'jpeg')
})

test('HEIF MIME with no extension also converts', async t => {
  t.mock.method(globalThis, 'fetch', async () => new Response(new Blob(['jpeg'], { type: 'image/jpeg' })))
  const converted = await prepareImage(new File(['heif'], '照片', { type: 'image/heif' }))
  assert.equal(converted.name, '照片.jpg')
})

test('empty and oversized input are rejected before a network request', async t => {
  t.mock.method(globalThis, 'fetch', () => { throw new Error('unexpected network call') })
  await assert.rejects(prepareImage(new File([], 'empty.heic')), /图片为空/)
  await assert.rejects(prepareImage(new File(['1234'], 'large.heic'), 3), /图片不能超过/)
})

test('server rejection remains a Chinese actionable message', async t => {
  t.mock.method(globalThis, 'fetch', async () => new Response(JSON.stringify({ detail: '照片无法读取，请重新选择' }), { status: 400 }))
  await assert.rejects(prepareImage(new File(['bad'], 'broken.heic')), /照片无法读取/)
})

test('invalid response type and oversized output do not return a replacement file', async t => {
  const fetch = t.mock.method(globalThis, 'fetch', async () => new Response('not jpeg', { headers: { 'Content-Type': 'text/html' } }))
  const file = new File(['heic'], 'photo.heic')
  await assert.rejects(prepareImage(file), /转换结果无效/)
  fetch.mock.mockImplementation(async () => new Response(new Blob(['12345'], { type: 'image/jpeg' })))
  await assert.rejects(prepareImage(file, 4), /转换后的图片过大/)
})

test('cancellation preserves AbortError for the caller', async t => {
  const controller = new AbortController()
  const aborted = new DOMException('cancelled', 'AbortError')
  t.mock.method(globalThis, 'fetch', async () => { controller.abort(); throw aborted })
  await assert.rejects(prepareImage(new File(['heic'], 'photo.heic'), undefined, controller.signal), error => error === aborted)
})
