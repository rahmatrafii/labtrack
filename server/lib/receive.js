import { createHash, randomBytes, randomUUID, timingSafeEqual } from 'node:crypto'

const maxBytes = 4_000_000
const labs = new Set(['Lab Network', 'Lab Basis Data', 'Lab Multimedia'])

function reply(status, body, headers = {}) {
  return Response.json(body, { status, headers: { 'Cache-Control': 'no-store', ...headers } })
}

function inventory(input) {
  if (!input || typeof input !== 'object' || Array.isArray(input) || 'token' in input) return null
  const { kode_aset, lab, jenis_perangkat, waktu_scan, merek, model, cpu, ram_gb, disk, os } = input
  if (typeof kode_aset !== 'string' || !labs.has(lab)) return null
  const asset = kode_aset.trim()
  if (!/^[A-Za-z0-9_-]{2,32}$/.test(asset)) return null
  if (typeof jenis_perangkat !== 'string' || !jenis_perangkat.trim()) return null
  if (typeof waktu_scan !== 'string' || !/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,7})?(?:Z|[+-]\d{2}:\d{2})$/.test(waktu_scan) ||
      !Number.isFinite(Date.parse(waktu_scan))) return null
  if (ram_gb !== null && (!Number.isSafeInteger(ram_gb) || ram_gb < 0)) return null
  if (![asset, jenis_perangkat, merek, model, cpu, disk, os].every(
    value => typeof value === 'string' && !value.includes('\0')
  )) return null

  // Pilih kolom secara eksplisit agar data tambahan tidak masuk penyimpanan.
  return {
    kode_aset: asset.toUpperCase(), lab, jenis_perangkat: jenis_perangkat.trim(), waktu_scan,
    merek, model, cpu, ram_gb, disk, os
  }
}

export async function receiveScan(request, token, store) {
  if (request.method === 'GET') {
    return reply(200, { service: 'Lab Scan API', endpoint: 'POST /api/scan', assetGuard: true })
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
    data = inventory(JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(bytes)))
  } catch {
    return reply(400, { ok: false, error: 'invalid_json' })
  }
  if (!data) return reply(422, { ok: false, error: 'invalid_scan' })

  const id = randomUUID()
  // Bukti acak dari server untuk scan ulang, terpisah dari data inventaris.
  const receipt = request.headers.get('x-asset-receipt') ?? randomBytes(32).toString('hex')
  if (!/^[a-f0-9]{64}$/.test(receipt)) return reply(422, { ok: false, error: 'invalid_receipt' })
  const receiptHash = createHash('sha256').update(receipt).digest('hex')
  try {
    const saved = await store({ id, data, receiptHash })
    if (saved === 'asset_conflict') return reply(409, { ok: false, error: 'asset_conflict' })
    if (saved !== id) throw new Error('Penyimpanan belum terkonfirmasi')
  } catch {
    return reply(503, { ok: false, error: 'storage' })
  }
  return reply(201, { ok: true, id, receipt })
}
