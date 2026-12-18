import assert from 'node:assert/strict'
import test from 'node:test'
import worker from './worker.mjs'

const base = 'https://private.example.invalid'
const now = Math.floor(Date.now() / 1000)
const suffix = '-0123456789abcdef0123456789abcdef.mp4'
const path = '/' + (now + 3600) + suffix
const key = 'stash' + path
const files = {
  async head(k) { return k === key ? { size: 4 } : null },
  async get(k) { return k === key ? { size: 4, body: new Response('demo').body } : null }
}
function fetchLink(pathname, method = 'GET', bucket = files) {
  return worker.fetch(new Request(base + pathname, { method }), { FILES: bucket })
}

test('valid link streams one object without caching', async () => {
  const result = await fetchLink(path)
  assert.equal(result.status, 200)
  assert.equal(result.headers.get('Content-Length'), '4')
  assert.match(result.headers.get('Cache-Control'), /no-store/)
  assert.equal(await result.text(), 'demo')
  const head = await fetchLink(path, 'HEAD')
  assert.equal(head.status, 200)
  assert.equal(head.body, null)
})

test('a changed timestamp cannot extend a grant', async () => {
  const result = await fetchLink('/' + (now + 7200) + suffix)
  assert.equal(result.status, 404)
})

test('rejects expired grants, unrelated paths, parameters and writes before reaching R2', async () => {
  let reads = 0
  const counter = { get() { reads++ } }
  for (const bad of ['/' + (now - 10) + suffix, '/', '/private.txt', path + '?override=true', path + '/other']) {
    assert.equal((await fetchLink(bad, 'GET', counter)).status, 404)
  }
  assert.equal((await fetchLink(path, 'POST', counter)).status, 405)
  assert.equal(reads, 0)
})
