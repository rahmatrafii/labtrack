import { randomUUID, timingSafeEqual } from 'node:crypto'

const maxBytes = 4_000_000

function reply(status, body, headers = {}) {
  return Response.json(body, { status, headers: { 'Cache-Control': 'no-store', ...headers } })
}

function validScan(data) {
  if (!data || typeof data !== 'object' || Array.isArray(data)) return false
  if (typeof data.nama_komputer !== 'string' || !data.nama_komputer.trim() ||
      data.nama_komputer.length > 255) return false
  if (typeof data.lab !== 'string' || data.lab.length > 255) return false
  if (typeof data.waktu_scan !== 'string' || !Number.isFinite(Date.parse(data.waktu_scan))) return false
  return Object.entries(data).every(([key, value]) =>
    /^[a-z][a-z0-9_]{0,63}$/.test(key) && key !== 'token' &&
    (value === null || typeof value === 'string' || typeof value === 'boolean' || Number.isFinite(value))
  )
}

export async function receiveScan(request, token, store) {
  if (request.method === 'GET') {
    return reply(200, { service: 'Lab Scan API', endpoint: 'POST /api/scan' })
  }
  if (request.method !== 'POST') return reply(405, { ok: false }, { Allow: 'GET, POST' })
  if (!/^[a-f0-9]{64}$/.test(token ?? '')) return reply(503, { ok: false, error: 'config' })
  const expected = Buffer.from('Bearer ' + token)
  const actual = Buffer.from(request.headers.get('authorization') ?? '')
  if (actual.length !== expected.length || !timingSafeEqual(actual, expected)) {
    return reply(401, { ok: false, error: 'unauthorized' })
  }
  if (request.headers.get('content-type')?.split(';')[0].trim().toLowerCase() !== 'application/json') {
    return reply(415, { ok: false, error: 'content_type' })
  }
  if (Number(request.headers.get('content-length')) > maxBytes) return reply(413, { ok: false })
  let data
  try {
    const bytes = await request.arrayBuffer()
    if (bytes.byteLength > maxBytes) return reply(413, { ok: false })
    data = JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(bytes))
  } catch {
    return reply(400, { ok: false, error: 'invalid_json' })
  }
  if (!validScan(data)) return reply(422, { ok: false, error: 'invalid_scan' })

  const id = randomUUID()
  const receivedAt = new Date().toISOString()
  try {
    await store({ id, receivedAt, data })
  } catch {
    return reply(503, { ok: false, error: 'storage' })
  }
  return reply(201, { ok: true, id })
}
