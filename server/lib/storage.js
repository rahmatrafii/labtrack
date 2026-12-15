export async function storeScan(scan, env = process.env, send = fetch) {
  const { SUPABASE_URL: url, SUPABASE_SECRET_KEY: key } = env
  if (!/^https:\/\/[a-z0-9-]+\.supabase\.co\/?$/.test(url ?? '') ||
      !/^sb_secret_[A-Za-z0-9_-]+$/.test(key ?? '')) {
    throw new Error('Konfigurasi Supabase belum lengkap')
  }
  const endpoint = new URL('/rest/v1/rpc/record_inventory_scan', url)
  const result = await send(endpoint, {
    method: 'POST',
    redirect: 'error',
    signal: AbortSignal.timeout(15000),
    headers: { apikey: key, 'Content-Type': 'application/json' },
    body: JSON.stringify({ p_id: scan.id, p_data: scan.data, p_receipt_hash: scan.receiptHash })
  })
  if (result.status === 409 && (await result.json()).message === 'asset_conflict') return 'asset_conflict'
  if (!result.ok || (await result.json()) !== scan.id) {
    throw new Error('Penyimpanan di Supabase belum terkonfirmasi')
  }
  return scan.id
}
