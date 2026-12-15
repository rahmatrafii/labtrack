# LabTrack

`SCAN_MATI_Lab.bat` berjalan di Windows PowerShell 5.1. API Node.js di folder `server/` menerima hasil scan dan menyimpannya di Supabase melalui Vercel.

## Siapkan Supabase

1. Aktifkan Data API. Biarkan pemberian akses otomatis ke tabel baru dalam keadaan mati. Aktifkan RLS untuk tabel baru.
2. Di **SQL Editor → New query**, tempel isi [001_labtrack.sql](./supabase/001_labtrack.sql) lalu klik **Run**. Gunakan proyek LabTrack yang kosong untuk menghindari benturan dengan tabel lain.
3. Di **Settings → API Keys**, buat secret key khusus untuk backend. Jika key pernah dibagikan di chat atau masuk Git, [ganti dan hapus key yang terekspos](https://supabase.com/docs/guides/security/rotate-leaked-api-keys). Simpan key baru hanya di pengaturan server.

Tabel `labs` menyimpan nama lab. Tabel `devices` mengenali PC berdasarkan lab dan nama komputer tanpa membedakan huruf besar atau kecil pada nama komputer. Jika nama PC berubah, scan berikutnya akan membuat entri perangkat baru. Tabel `scans` menyimpan waktu dan data JSONB untuk setiap pemindaian. Fungsi `record_lab_scan` menulis ketiganya dalam satu transaksi.

## Deploy

1. Push proyek ke Git. Pastikan `scan.config.json` dan CSV hasil scan tetap di komputer lokal. Keduanya sudah masuk `.gitignore`.
2. Impor repositori ke Vercel. Pilih **Root Directory** `server` dan **Framework Preset** `Other`. Biarkan perintah build dan output mengikuti pengaturan bawaan. Jika hanya isi folder `server` yang di-push, gunakan root repositori.
3. Tambahkan tiga variabel di **Settings → Environment Variables** untuk Production. Masukkan nilai tanpa tanda kutip dan tanpa garis miring terbalik.
   - `SUPABASE_URL` diisi Project URL dalam bentuk `https://PROJECT_REF.supabase.co`.
   - `SUPABASE_SECRET_KEY` diisi secret key baru untuk backend. Jangan masukkan ke BAT, Git, atau file konfigurasi klien.
   - `SCAN_TOKEN` diisi nilai `token` dari `scan.config.json` di sebelah BAT.
4. Deploy ulang agar variabel aktif. Integrasi ini tidak memerlukan publishable key, JWKS URL, atau Blob. Deployment lama yang sama sekali tidak memiliki kedua variabel Supabase tetap menggunakan Blob privat. Jika konfigurasi Supabase tidak lengkap atau unggahan gagal, API mengembalikan 503 tanpa menyalin data ke Blob.
5. Buka `https://DOMAIN-PROYEK/api/scan`. Respons GET hanya mengecek rute. Untuk mengecek penyimpanan, lakukan satu unggahan dan cocokkan ID dengan tabel `scans`.
6. Isi `server` di `scan.config.json` dengan URL HTTPS produksi milikmu. Contoh bentuk isian adalah `https://nama-proyek.vercel.app`. Akhiran `/api/scan` akan ditambahkan otomatis. Biarkan nilai `token` yang sudah dibuat.

Jika menyiapkan dari clone baru, salin `scan.config.example.json` menjadi `scan.config.json`. Untuk server yang sudah ada, isi token dari pemilik server. Untuk instalasi baru, buat token dengan `node -p "require('node:crypto').randomBytes(32).toString('hex')"` dan gunakan hasilnya untuk langkah 3.

## Menjalankan scan

- Simpan BAT dan `scan.config.json` dalam folder yang sama dan bisa ditulisi. Batasi akses ke token karena siapa pun yang memegangnya bisa menambah laporan.
- Gunakan dengan izin pengelola dan pengguna PC. Laporan mencakup identitas perangkat, nomor seri, alamat MAC, UUID, kesehatan, beban dan riwayat penggunaan aplikasi. Mode biasa tidak meminta elevasi. Jika dijalankan sebagai Administrator, skrip juga mencoba membaca hingga 90 hari data SRUM dan menghentikan sementara layanan DPS untuk menyalin basis data.
- Jalankan BAT dan periksa alamat tujuan. Ketik `KIRIM` untuk mengunggah hasil scan saat ini. Jika berhasil, catat ID dan cari di Supabase **Table Editor → scans**.
- Tekan Enter untuk menyimpan CSV lokal. Jika konfigurasi tidak ada, URL kosong, atau unggahan gagal, skrip juga menyimpan `hasil_scan_NamaPC_tanggal_jam_milidetik.csv` di sebelah BAT. CSV lama tidak dikirim atau dihapus. Simpan CSV di lokasi terbatas.
- Nama file BAT tetap sama. Skrip tidak mematikan komputer dan tidak menghapus dirinya.

## Pemeriksaan

Jalankan `npm ci` lalu `npm test` di folder `server` dengan Node.js 24. Pengujian menggunakan penyimpanan simulasi. API menerima JSON melalui POST dengan header `Authorization: Bearer <SCAN_TOKEN>`. Server mengembalikan HTTP 201 dan ID setelah penyimpanan berhasil.

| Kode | Yang perlu diperiksa |
| --- | --- |
| 401 | Token pada klien dan di Vercel harus sama. Periksa juga apakah URL mengarah ke halaman login Vercel. |
| 413 | Data melampaui batas aplikasi 4.000.000 byte. Gunakan CSV lokal. |
| 422 | Periksa nama komputer, nama lab, waktu scan, dan format kolom. |
| 503 | Periksa tiga variabel Vercel, hasil eksekusi SQL, Data API Supabase, dan deployment terbaru. |

API tidak menyediakan daftar atau unduhan laporan kepada pengunjung. [Dokumentasi Vercel Functions untuk Node.js](https://vercel.com/docs/functions/runtimes/node-js) menjelaskan struktur folder API.
