import test from 'node:test'
import assert from 'node:assert/strict'
import api from '../api/scan.js'
import { receiveScan } from '../lib/receive.js'
import { storeScan } from '../lib/storage.js'

const token = 'a'.repeat(64)
const url = 'https://example.invalid/api/scan'
const sample = {
  nama_komputer: 'PC-01', lab: 'Lab A', waktu_scan: '2026-12-15T08:30:00.1234567+07:00',
  ram_gb: 8, srum_harian_app: 'baris 1\nbaris 2', disk_suhu_c: null
}
function post(data, key = token, type = 'application/json; charset=utf-8') {
  return new Request(url, {
    method: 'POST',
    headers: { authorization: 'Bearer ' + key, 'content-type': type },
    body: typeof data === 'string' ? data : JSON.stringify(data)
  })
}

test('GET hanya menampilkan informasi layanan', async () => {
  const response = await api.fetch(new Request(url))
  assert.equal(response.status, 200)
  assert.deepEqual(await response.json(), { service: 'Lab Scan API', endpoint: 'POST /api/scan' })
})

test('deployment lama tanpa variabel Supabase tetap menyimpan Blob privat', async () => {
  const calls = []
  const response = await receiveScan(post(sample), token, scan =>
    storeScan(scan, {}, undefined, async (...args) => calls.push(args)))
  assert.equal(response.status, 201)
  const result = await response.json()
  assert.equal(result.ok, true)
  assert.equal(calls.length, 1)
  const [path, body, options] = calls[0]
  const stored = JSON.parse(body)
  assert.equal(path, 'scans/' + stored.receivedAt.slice(0, 10) + '/' + result.id + '.json')
  assert.equal(stored.id, result.id)
  assert.equal(options.access, 'private')
  assert.deepEqual(stored.data, sample)
  assert.equal(body.includes(token), false)
})

const env = { SUPABASE_URL: 'https://demo.supabase.co/', SUPABASE_SECRET_KEY: 'sb_secret_test' }

test('Supabase menerima hasil dan mengonfirmasi ID yang sama', async () => {
  let call
  const send = async (endpoint, options) => {
    call = { endpoint, options, body: JSON.parse(options.body) }
    return Response.json(call.body.p_id)
  }
  const res = await receiveScan(post(sample), token, scan => storeScan(scan, env, send))
  assert.equal(res.status, 201)
  assert.equal(call.endpoint.href, 'https://demo.supabase.co/rest/v1/rpc/record_lab_scan')
  assert.equal(call.options.method, 'POST')
  assert.equal(call.options.redirect, 'error')
  assert.equal(call.options.headers.apikey, env.SUPABASE_SECRET_KEY)
  assert.deepEqual(call.body, { p_id: (await res.json()).id, p_data: sample })
})

test('konfigurasi salah atau respons Supabase gagal tidak dialihkan ke Blob', async () => {
  let calls = 0
  let blobs = 0
  for (const [settings, result] of [
    [{ SUPABASE_URL: env.SUPABASE_URL }],
    [{ SUPABASE_SECRET_KEY: env.SUPABASE_SECRET_KEY }],
    [{ ...env, SUPABASE_URL: 'http://demo.supabase.co' }],
    [env, new Response('internal', { status: 500 })],
    [env, Response.json('wrong-id')]
  ]) {
    const res = await receiveScan(post(sample), token, scan =>
      storeScan(scan, settings, async () => { calls++; return result }, async () => { blobs++ }))
    assert.equal(res.status, 503)
    assert.deepEqual(await res.json(), { ok: false, error: 'storage' })
  }
  assert.equal(calls, 2)
  assert.equal(blobs, 0)
})

test('permintaan tidak sah atau rusak tidak disimpan', async () => {
  let writes = 0
  const store = async () => { writes++ }
  for (const [req, key, status] of [
    [new Request(url, { method: 'DELETE' }), token, 405],
    [post(sample), undefined, 503],
    [post(sample, 'b'.repeat(64)), token, 401],
    [post(sample, ''), token, 401],
    [post(sample, token, 'text/plain'), token, 415],
    [post('{'), token, 400],
    [post({}), token, 422],
    [post({ ...sample, token }), token, 422],
    [post('x'.repeat(4_000_001)), token, 413]
  ]) {
    assert.equal((await receiveScan(req, key, store)).status, status)
  }
  assert.equal(writes, 0)
})

test('kegagalan penyimpanan tidak membocorkan detail internal', async () => {
  const response = await receiveScan(post(sample), token, async () => { throw Error('internal') })
  assert.equal(response.status, 503)
  assert.deepEqual(await response.json(), { ok: false, error: 'storage' })
})
