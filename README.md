# LabTrack

`SCAN_MATI_Lab.bat` berjalan di Windows PowerShell 5.1. API Node.js di folder `server/` menerima hasil scan dan menyimpannya di Supabase melalui Vercel.

## Siapkan Supabase

1. Aktifkan Data API. Biarkan pemberian akses otomatis ke tabel baru dalam keadaan mati. Aktifkan RLS untuk tabel baru.
2. Di **SQL Editor → New query**, jalankan [001_labtrack.sql](./supabase/001_labtrack.sql), [002_inventory.sql](./supabase/002_inventory.sql), lalu [003_asset_guard.sql](./supabase/003_asset_guard.sql). Jika 001 dan 002 sudah terpasang, jalankan 003 saja. Periksa dahulu apakah kode yang sama sudah digunakan oleh beberapa perangkat. Indeks unik akan menghentikan migrasi jika ada duplikat.
3. Di **Settings → API Keys**, buat secret key khusus untuk backend. Jika key pernah dibagikan di chat atau masuk Git, [ganti dan hapus key yang terekspos](https://supabase.com/docs/guides/security/rotate-leaked-api-keys). Simpan key baru hanya di pengaturan server.

Kode aset harus unik di seluruh lab. Fungsi `record_inventory_scan` mengunci kode selama transaksi pendaftaran. Scan ulang yang sah menambah baris pada `scans` dan memperbarui lokasi lab bila perlu. Riwayat sebelumnya mempertahankan nama lab saat pemeriksaan itu dilakukan.

## Deploy

1. Push proyek ke Git. Pastikan `scan.config.json` dan CSV hasil scan tetap di komputer lokal. Keduanya sudah masuk `.gitignore`.
2. Impor repositori ke Vercel. Pilih **Root Directory** `server` dan **Framework Preset** `Other`. Biarkan perintah build dan output mengikuti pengaturan bawaan. Jika hanya isi folder `server` yang di-push, gunakan root repositori.
3. Tambahkan tiga variabel di **Settings → Environment Variables** untuk Production. Masukkan nilai tanpa tanda kutip dan tanpa garis miring terbalik.
   - `SUPABASE_URL` diisi Project URL dalam bentuk `https://PROJECT_REF.supabase.co`.
   - `SUPABASE_SECRET_KEY` diisi secret key baru untuk backend. Jangan masukkan ke BAT, Git, atau file konfigurasi klien.
   - `SCAN_TOKEN` diisi nilai `token` dari `scan.config.json` di sebelah BAT.
4. Deploy ulang setelah migrasi 003. Penyimpanan mensyaratkan Supabase agar setiap kode bisa diperiksa secara atomik.
5. Buka `https://DOMAIN-PROYEK/api/scan`. Pastikan respons GET memuat `"assetGuard":true`. Ini memeriksa versi rute tanpa menulis laporan.
6. Isi `server` di `scan.config.json` dengan URL HTTPS produksi milikmu. Contoh bentuk isian adalah `https://nama-proyek.vercel.app`. Akhiran `/api/scan` akan ditambahkan otomatis. Biarkan nilai `token` yang sudah dibuat.

Jika menyiapkan dari clone baru, salin `scan.config.example.json` menjadi `scan.config.json`. Untuk server yang sudah ada, isi token dari pemilik server. Untuk instalasi baru, buat token dengan `node -p "require('node:crypto').randomBytes(32).toString('hex')"` dan gunakan hasilnya untuk langkah 3.

## Menjalankan scan

1. Simpan BAT terbaru dan `scan.config.json` berdampingan dalam folder yang bisa ditulisi. Jaga kerahasiaan token. Jalankan dengan akun Windows petugas yang sama pada setiap kunjungan ke PC tersebut. Tidak memerlukan Administrator.
2. Periksa alamat tujuan yang tampil. Pilih **1** untuk Lab Network, **2** untuk Lab Basis Data, atau **3** untuk Lab Multimedia. Masukkan **0** untuk batal. Memilih lab memulai pemindaian dan pengiriman otomatis.
3. BAT membaca kode aset, meminta koreksi hanya bila perlu, lalu menampilkan sepuluh kolom dan langsung mengunggahnya. Jika jenis perangkat tidak dikenali, petugas bisa mengisinya. PC tetap menyala dan BAT tidak terhapus.
4. Jika berhasil, cari ID laporan di **Table Editor → scans**. Jika server belum dikonfigurasi, belum mendukung pemeriksaan duplikat, atau unggahan gagal, skrip menyimpan CSV di sebelah BAT. CSV lama tidak diunggah secara otomatis. Saat offline, keunikan kode belum terverifikasi oleh server.

## Kode aset dan pemeriksaan ulang

- Pengelola dapat menaruh kode resmi satu baris dalam `%LOCALAPPDATA%\LabTrack\kode_resmi.txt` di PC terkait. Jika file tidak ada, BAT memeriksa tag aset SMBIOS yang diisi pengelola.
- Jika belum ada kode resmi atau kode tersimpan, BAT membaca nomor seri sistem SMBIOS melalui `Win32_ComputerSystemProduct.IdentifyingNumber`. Spasi di awal dan akhir dibuang, lalu kode diubah ke huruf kapital. Panjangnya 2–32 karakter dan hanya boleh berisi huruf A–Z, angka, tanda hubung, atau garis bawah.
- Nomor seri kosong, generik, tidak valid, atau bentrok dengan unit lain memicu permintaan kode internal tetap, misalnya `R-JR-01`. Gunakan kode resmi pada label jika tersedia. Tekan Enter untuk membatalkan bila ragu.
- Kode dan bukti pendaftaran disimpan dalam `%LOCALAPPDATA%\LabTrack\aset.json` pada profil Windows setempat. Jangan salin file ini ke PC lain atau ke flashdisk bersama. Cadangkan secara aman jika akan menginstal ulang Windows.
- Jika kode ditolak saat memeriksa PC yang sama, batalkan dan periksa profil Windows serta file bukti. Kode dari sebelum migrasi 003 tetap dilindungi tanpa bukti. Pengelola perlu mencocokkan perangkat lama dengan catatan inventaris sebelum menetapkan kode baru. Jangan memakai ulang kode milik unit lain.

## Format laporan

JSON `POST /api/scan` hanya berisi kolom berikut.

| Kelompok | Kolom |
| --- | --- |
| Identitas pemeriksaan | `kode_aset`, `lab`, `jenis_perangkat`, `waktu_scan` |
| Spesifikasi | `merek`, `model`, `cpu`, `ram_gb` |
| Penyimpanan dan Windows | `disk` berisi jenis serta kapasitas setiap disk, `os` berisi edisi serta versi Windows |

Token scan masuk ke header `Authorization`. Server mengeluarkan bukti acak saat pendaftaran. Untuk scan ulang, BAT mengirim bukti melalui header `X-Asset-Receipt`. Database menyimpan hash SHA-256 di `devices.receipt_hash`. Bukti ini tidak berasal dari identitas hardware dan tidak masuk laporan.

## Pengujian lokal

Dari root proyek di Windows, jalankan `powershell.exe -NoProfile -File .\tests\scan.ps1`. Uji ini memakai profil sementara, perangkat simulasi dan HTTP tiruan. Di folder `server`, jalankan `npm test` dengan Node.js 24. Pengujian memakai penyimpanan simulasi dan tidak mengirim data ke produksi.

| Kode | Arti |
| --- | --- |
| 201 | Laporan tersimpan dan server mengembalikan ID. |
| 401 | Periksa kesesuaian token BAT dan Vercel. |
| 409 | Kode sudah dipakai dan bukti pendaftaran tidak cocok. [PostgREST](https://docs.postgrest.org/en/stable/references/errors.html) memetakan PT409 ke HTTP 409. |
| 413 | Data melebihi batas 4.000.000 byte. |
| 422 | Periksa kode aset, pilihan lab, format laporan, bukti, dan versi BAT. |
| 503 | Periksa konfigurasi Vercel, migrasi 003, dan koneksi Supabase. |
