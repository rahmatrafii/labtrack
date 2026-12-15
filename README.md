# LabTrack

`SCAN_MATI_Lab.bat` berjalan di Windows PowerShell 5.1. API Node.js di folder `server/` menerima hasil scan dan menyimpannya di Supabase melalui Vercel.

## Siapkan Supabase

1. Aktifkan Data API. Biarkan pemberian akses otomatis ke tabel baru dalam keadaan mati. Aktifkan RLS untuk tabel baru.
2. Di **SQL Editor → New query**, jalankan [001_labtrack.sql](./supabase/001_labtrack.sql) lalu [002_inventory.sql](./supabase/002_inventory.sql) secara berurutan. Jika sudah pernah menjalankan 001, cukup jalankan 002. File 002 mempertahankan riwayat lama dan menambahkan kolom `devices.kode_aset`.
3. Di **Settings → API Keys**, buat secret key khusus untuk backend. Jika key pernah dibagikan di chat atau masuk Git, [ganti dan hapus key yang terekspos](https://supabase.com/docs/guides/security/rotate-leaked-api-keys). Simpan key baru hanya di pengaturan server.

Tabel `labs` menyimpan nama lab. Kombinasi lab dan kode aset menentukan satu perangkat di `devices`. Kode aset disimpan dalam huruf kapital di tabel perangkat. Pemindaian ulang di lab yang sama menambah baris riwayat di `scans`. Kode yang sama di lab berbeda menghasilkan dua perangkat. Fungsi `record_lab_scan` menyimpan seluruh perubahan dalam satu transaksi.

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
- Jalankan BAT dengan izin pengelola. Pilih **1** untuk Lab Network, **2** untuk Lab Basis Data, atau **3** untuk Lab Multimedia. Tekan **0** untuk membatalkan. Masukkan kode pada label inventaris. Jika Windows tidak mengenali jenis perangkat, isi secara manual.
- Periksa ringkasan dan alamat tujuan. Ketik `KIRIM` untuk mengunggah hasil scan saat ini. Jika berhasil, catat ID dan cari di Supabase **Table Editor → scans**.
- Tekan Enter untuk menyimpan CSV lokal. Jika konfigurasi tidak ada, URL kosong, atau unggahan gagal, skrip juga menyimpan `hasil_scan_KodeAset_tanggal_jam_milidetik.csv` di sebelah BAT. CSV lama tidak dikirim atau dihapus. Simpan CSV di lokasi terbatas.
- Nama file BAT tetap sama. Skrip tidak mematikan komputer dan tidak menghapus dirinya.

## Format inventaris

API `POST /api/scan` menerima kode aset melalui `nama_komputer` (format unggahan BAT) atau `kode_aset`. BAT mengisi nilai ini dari label yang diketik petugas. Jika kedua kolom dikirim, nilainya harus sama. Token dikirim lewat header otorisasi. Server hanya meneruskan sepuluh kolom inventaris.

| Kelompok | Kolom dalam CSV dan laporan baru di `scans.data` setelah SQL 002 |
| --- | --- |
| Identitas pemeriksaan | `kode_aset`, `lab`, `jenis_perangkat`, `waktu_scan` |
| Spesifikasi | `merek`, `model`, `cpu`, `ram_gb` |
| Penyimpanan dan Windows | `disk` berisi jenis serta kapasitas setiap disk, `os` berisi edisi serta versi Windows |

Jika hanya SQL 001 yang terpasang, API tetap bisa mengirim hasil BAT. Kolom lama `devices.computer_name` dan `scans.data.nama_komputer` saat itu berisi kode aset. SQL 002 mengisi kode aset untuk perangkat lama yang memiliki laporan inventaris dengan `jenis_perangkat`. Isi JSON laporan yang sudah tersimpan tetap sama.

## Pemeriksaan

Jalankan `npm ci` lalu `npm test` di folder `server` dengan Node.js 24. Pengujian menggunakan penyimpanan simulasi. API menerima JSON melalui POST dengan header `Authorization: Bearer <SCAN_TOKEN>`. Server mengembalikan HTTP 201 dan ID setelah penyimpanan berhasil.

| Kode | Yang perlu diperiksa |
| --- | --- |
| 401 | Token pada klien dan di Vercel harus sama. Periksa juga apakah URL mengarah ke halaman login Vercel. |
| 413 | Data melampaui batas aplikasi 4.000.000 byte. Gunakan CSV lokal. |
| 422 | Periksa kode aset, pilihan lab, jenis perangkat, waktu scan dan tipe data tiap kolom. Gunakan BAT inventaris terbaru. |
| 503 | Periksa tiga variabel Vercel, hasil eksekusi SQL, Data API Supabase, dan deployment terbaru. |

API tidak menyediakan daftar atau unduhan laporan kepada pengunjung. [Dokumentasi Vercel Functions untuk Node.js](https://vercel.com/docs/functions/runtimes/node-js) menjelaskan struktur folder API.
