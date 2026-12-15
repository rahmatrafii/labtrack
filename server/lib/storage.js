import { put } from '@vercel/blob'

export async function storeScan(scan, env = process.env, send = fetch, saveBlob = put) {
  const { SUPABASE_URL: url, SUPABASE_SECRET_KEY: key } = env
  // Pertahankan deployment Blob lama jika kedua variabel Supabase belum diatur.
  if (url === undefined && key === undefined) {
    const path = 'scans/' + scan.receivedAt.slice(0, 10) + '/' + scan.id + '.json'
    return saveBlob(path, JSON.stringify(scan), {
      access: 'private', contentType: 'application/json', addRandomSuffix: false
    })
  }
  if (!/^https:\/\/[a-z0-9-]+\.supabase\.co\/?$/.test(url ?? '') ||
      !/^sb_secret_[A-Za-z0-9_-]+$/.test(key ?? '')) {
    throw new Error('Konfigurasi Supabase belum lengkap')
  }
  const endpoint = new URL('/rest/v1/rpc/record_lab_scan', url)
  // Pertahankan format RPC agar proyek yang masih memakai SQL lama tetap menerima scan.
  const { kode_aset, ...specs } = scan.data
  const result = await send(endpoint, {
    method: 'POST',
    redirect: 'error',
    signal: AbortSignal.timeout(15000),
    headers: { apikey: key, 'Content-Type': 'application/json' },
    body: JSON.stringify({ p_id: scan.id, p_data: { nama_komputer: kode_aset, ...specs } })
  })
  if (!result.ok || (await result.json()) !== scan.id) {
    throw new Error('Penyimpanan di Supabase belum terkonfirmasi')
  }
}
