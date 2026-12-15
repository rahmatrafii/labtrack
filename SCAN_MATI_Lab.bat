<# :
@echo off
setlocal
set "SELF=%~f0"
powershell.exe -NoProfile -Command "iex ((Get-Content -LiteralPath $env:SELF) -join [Environment]::NewLine)"
set "HASIL=%errorlevel%"
echo.
echo Klik X untuk menutup jendela ini.
timeout /t -1 /nobreak >nul
exit /b %HASIL%
#>
# Inventaris lab. Gunakan dengan izin pengelola lab.
$ErrorActionPreference = 'SilentlyContinue'
$folder = [IO.Path]::GetDirectoryName($env:SELF)
$konfigurasi = [IO.Path]::Combine($folder, 'scan.config.json')
$server = $null
if (Test-Path -LiteralPath $konfigurasi -PathType Leaf) {
  try {
    $config = Get-Content -LiteralPath $konfigurasi -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    if ($config.server) {
      $url = ([string]$config.server).Trim().TrimEnd('/')
      if ($url -cnotmatch '^https://[A-Za-z0-9.-]+(/api/scan)?$' -or
          [uri]::CheckHostName(([uri]$url).Host) -ne [UriHostNameType]::Dns -or
          $config.token -isnot [string] -or $config.token -cnotmatch '^[a-f0-9]{64}$') {
        throw 'Konfigurasi tidak valid'
      }
      $server = ($url -replace '/api/scan$', '') + '/api/scan'
    }
  } catch {
    Write-Host 'Periksa alamat HTTPS dan token di scan.config.json. Beralih ke CSV lokal.' -ForegroundColor Yellow
  }
}
Write-Host 'LabTrack - inventaris perangkat' -ForegroundColor Cyan
$daftarLab = @('Lab Network', 'Lab Basis Data', 'Lab Multimedia')
if ($server) {
  Write-Host "Setelah lab dipilih, 10 kolom inventaris akan dikirim otomatis ke $server." -ForegroundColor Yellow
} else { Write-Host 'Mode CSV lokal. Server belum aktif.' -ForegroundColor Yellow }
Write-Host 'Pilih laboratorium'
for ($i = 0; $i -lt $daftarLab.Count; $i++) {
  Write-Host ('  {0}. {1}' -f ($i + 1), $daftarLab[$i])
}
while ($true) {
  $nomorLab = Read-Host 'Nomor lab (1-3, 0 untuk batal)'
  if ($null -eq $nomorLab) { exit 0 }
  $nomorLab = $nomorLab.Trim()
  if ($nomorLab -eq '0') { exit 0 }
  if ($nomorLab -match '^[1-3]$') {
    $lab = $daftarLab[[int]$nomorLab - 1]
    break
  }
  Write-Host 'Pilihan tidak valid. Masukkan 1, 2, atau 3.' -ForegroundColor Yellow
}
Write-Host "Lab terpilih: $lab" -ForegroundColor Green

function ConvertTo-AssetCode([string]$nilai) {
  $kode = $nilai.Trim().ToUpperInvariant()
  if ($kode -cmatch '\A[A-Z0-9_-]{2,32}\z') { return $kode }
}

function Test-Placeholder([string]$nilai) {
  $cek = $nilai -replace '[^a-zA-Z0-9]', ''
  return (!$cek -or $cek -match '^(0+|F+|1234567890?|0123456789|ToBeFilledByOEM|DefaultString|SystemSerialNumber|SerialNumber|OEM|Unknown|None|NA|NotApplicable|NotAvailable|NotSpecified|NotSet|Invalid|AssetTag|NoAssetTag|SystemAssetTag|ChassisAssetTag|NoAssetInformation|NotProvided|Unspecified|NotPresent|Default|Empty)$')
}

function New-InternalCode {
  $bytes = New-Object byte[] 6
  $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
  try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
  return (ConvertTo-AssetCode ('R-' + [BitConverter]::ToString($bytes).Replace('-', '')))
}

function Get-InventoryValue([string]$query, [string]$field) {
  try {
    $info = Get-CimInstance -Query $query -ErrorAction Stop | Select-Object -First 1
    return ([string]$info.$field).Trim()
  } catch { return '' }
}

function Get-NewAsset {
  # Prioritas untuk unit baru: kode resmi lokal, tag SMBIOS, lalu nomor seri sistem.
  if ([IO.File]::Exists($fileResmi)) {
    $nilai = [IO.File]::ReadAllText($fileResmi)
    if (![string]::IsNullOrWhiteSpace($nilai)) {
      $kode = ConvertTo-AssetCode $nilai
      if (!$kode) { throw "Kode resmi tidak valid. Periksa $fileResmi." }
      return @{ kode_aset = $kode; asal = 'resmi' }
    }
  }
  $tag = Get-InventoryValue 'SELECT SMBIOSAssetTag FROM Win32_SystemEnclosure' 'SMBIOSAssetTag'
  $kode = ConvertTo-AssetCode $tag
  if ($kode -and !(Test-Placeholder $tag)) { return @{ kode_aset = $kode; asal = 'resmi' } }

  $seri = Get-InventoryValue 'SELECT IdentifyingNumber FROM Win32_ComputerSystemProduct' 'IdentifyingNumber'
  $kode = ConvertTo-AssetCode $seri
  if ($kode -and !(Test-Placeholder $seri)) { return @{ kode_aset = $kode; asal = 'seri' } }
  return @{ kode_aset = (New-InternalCode); asal = 'acak' }
}

# Tulis ke file sementara pada volume yang sama, lalu ganti secara atomik.
function Save-AssetFile($path, $state, [bool]$replace) {
  $tmp = [IO.Path]::Combine($lokal, [IO.Path]::GetRandomFileName())
  try {
    $json = ConvertTo-Json -InputObject $state -Compress -ErrorAction Stop
    [IO.File]::WriteAllText($tmp, $json)
    if ($replace) { [IO.File]::Replace($tmp, $path, "$tmp.bak") }
    else { [IO.File]::Move($tmp, $path) }
    if ([IO.File]::ReadAllText($path) -cne $json) { throw 'Isi file tidak sesuai.' }
  } catch {
    throw "Gagal menyimpan kode aset di $path. $($_.Exception.Message)"
  } finally {
    foreach ($sisa in @($tmp, "$tmp.bak")) {
      if ([IO.File]::Exists($sisa)) { [IO.File]::Delete($sisa) }
    }
  }
}

# Tanpa bukti, server tidak dapat membedakan pemulihan dari unit lain.
# DPAPI mengikat cadangan ke pengguna Windows, alamat server dan kode label.
function Save-RecoveryProof([string]$kode, [string]$receipt) {
  Add-Type -AssemblyName System.Security -ErrorAction Stop
  $entropy = [Text.Encoding]::UTF8.GetBytes("$server|$kode")
  $bytes = [Text.Encoding]::ASCII.GetBytes($receipt)
  $cipher = [Security.Cryptography.ProtectedData]::Protect($bytes, $entropy, 'CurrentUser')
  Save-AssetFile $fileBukti @{ bukti = [Convert]::ToBase64String($cipher) } ([IO.File]::Exists($fileBukti))
}

function Read-RecoveryProof([string]$kode) {
  Add-Type -AssemblyName System.Security -ErrorAction Stop
  $backup = [IO.File]::ReadAllText($fileBukti) | ConvertFrom-Json -ErrorAction Stop
  $entropy = [Text.Encoding]::UTF8.GetBytes("$server|$kode")
  $cipher = [Convert]::FromBase64String($backup.bukti)
  $bytes = [Security.Cryptography.ProtectedData]::Unprotect($cipher, $entropy, 'CurrentUser')
  $receipt = [Text.Encoding]::ASCII.GetString($bytes)
  if ($receipt -cnotmatch '\A[0-9a-f]{64}\z') { throw 'Bukti tidak valid.' }
  return $receipt
}

# Lokasi tetap di profil Windows pada PC ini, terpisah dari media pembawa BAT.
$lokal = Join-Path $env:LOCALAPPDATA 'LabTrack'
$fileAset = Join-Path $lokal 'aset.json'
$fileCalon = Join-Path $lokal 'aset.pending.json'
$fileBukti = Join-Path $lokal 'bukti.pemulihan.json'
$fileResmi = Join-Path $lokal 'kode_resmi.txt'
$bukti = $null
$baru = $false
$perluSimpan = $false
$asal = 'tersimpan'
try {
  [void][IO.Directory]::CreateDirectory($lokal)
  if ([IO.Directory]::Exists($fileAset) -or [IO.Directory]::Exists($fileCalon)) {
    throw 'Lokasi file kode aset tidak dapat ditulisi.'
  }
  if ([IO.File]::Exists($fileAset) -or [IO.File]::Exists($fileCalon)) {
    $baru = ![IO.File]::Exists($fileAset)
    $path = if ($baru) { $fileCalon } else { $fileAset }
    $lama = [IO.File]::ReadAllText($path) | ConvertFrom-Json -ErrorAction Stop
    if ($lama.kode_aset -isnot [string]) { throw "Format kode tidak valid di $path." }
    $aset = ConvertTo-AssetCode $lama.kode_aset
    if (!$aset) { throw "Kode tersimpan tidak valid. Periksa $path." }
    if ($lama.asal) { $asal = $lama.asal }
    if ($lama.server -eq $server -and $lama.bukti -cmatch '^[0-9a-f]{64}$') { $bukti = $lama.bukti }
  } else {
    Write-Host 'Kode lokal belum ditemukan. Untuk PC lama, gunakan kode pada label atau daftar inventaris.'
    while ($true) {
      $pilih = Read-Host '1 = masukkan kode lama, 2 = unit baru, 0 = batal'
      if ($null -eq $pilih -or $pilih.Trim() -eq '0') { exit 0 }
      if ($pilih.Trim() -eq '2') {
        $calon = Get-NewAsset
        $aset = $calon.kode_aset
        $asal = $calon.asal
        break
      }
      if ($pilih.Trim() -eq '1') {
        do {
          $nilai = Read-Host 'Kode dari label atau inventaris (Enter untuk batal)'
          if ([string]::IsNullOrWhiteSpace($nilai)) { exit 0 }
          $aset = ConvertTo-AssetCode $nilai
          if (!$aset) { Write-Host 'Gunakan 2-32 karakter A-Z, angka, tanda hubung atau garis bawah.' -ForegroundColor Yellow }
        } until ($aset)
        $asal = 'pemulihan'
        break
      }
      Write-Host 'Pilih 1, 2, atau 0.' -ForegroundColor Yellow
    }
    $baru = $true
    $perluSimpan = $true
  }
  if (!$aset) { throw 'Kode aset tidak tersedia.' }
  if (($asal -eq 'pemulihan' -or !$baru) -and !$bukti -and $server -and [IO.File]::Exists($fileBukti)) {
    try { $bukti = Read-RecoveryProof $aset }
    catch { throw 'Kode lama tidak cocok dengan cadangan bukti. Periksa label, profil Windows dan server.' }
  }
} catch {
  Write-Host "Scan dihentikan sebelum pengiriman. $($_.Exception.Message)" -ForegroundColor Red
  exit 1
}

Write-Host 'Membaca spesifikasi perangkat...'
$pc = Get-CimInstance -Query 'SELECT Manufacturer, Model, PCSystemType, TotalPhysicalMemory FROM Win32_ComputerSystem'
$cpu = Get-CimInstance -Query 'SELECT Name FROM Win32_Processor' | Select-Object -First 1
$windows = Get-CimInstance -Query 'SELECT Caption, Version FROM Win32_OperatingSystem'
$jenis = switch ($pc.PCSystemType) {
  1 { 'Desktop' }
  2 { 'Laptop' }
  3 { 'Workstation' }
  4 { 'Server' }
  5 { 'Server' }
  7 { 'Server' }
  default { 'Tidak terdeteksi' }
}
if (!$jenis -or $jenis -eq 'Tidak terdeteksi') {
  $jenis = (Read-Host 'Jenis perangkat (misalnya Desktop atau Laptop)').Trim()
  if (!$jenis) { $jenis = 'Tidak terdeteksi' }
}

# Hanya jenis dan kapasitas setiap disk internal. Hindari pemindaian SMART.
$disk = @(Get-CimInstance -Namespace 'root\Microsoft\Windows\Storage' -Query 'SELECT MediaType, BusType, Size FROM MSFT_PhysicalDisk WHERE BusType <> 7' |
  Where-Object { $_.Size -gt 0 } | ForEach-Object {
    $tipe = if ($_.BusType -eq 17) { 'SSD NVMe' }
            elseif ($_.MediaType -eq 4) { 'SSD' }
            elseif ($_.MediaType -eq 3) { 'HDD' }
            elseif ($_.MediaType -eq 5) { 'SCM' }
            else { 'Jenis tidak diketahui' }
    '{0} {1} GB' -f $tipe, [math]::Round($_.Size / 1e9, 1)
  })
if (!$disk.Count) {
  $disk = @(Get-CimInstance -Query "SELECT Size FROM Win32_DiskDrive WHERE InterfaceType <> 'USB'" |
    Where-Object { $_.Size -gt 0 } | ForEach-Object { 'Jenis tidak diketahui {0} GB' -f [math]::Round($_.Size / 1e9, 1) })
}
$waktu = Get-Date
$d = [ordered]@{
  kode_aset = $aset
  lab = $lab
  jenis_perangkat = $jenis
  waktu_scan = $waktu.ToString('o')
  merek = ([string]$pc.Manufacturer).Trim()
  model = ([string]$pc.Model).Trim()
  cpu = ([string]$cpu.Name).Trim()
  ram_gb = $(if ($pc.TotalPhysicalMemory) { [math]::Round($pc.TotalPhysicalMemory / 1GB) })
  disk = $(if ($disk.Count) { $disk -join '; ' } else { 'Tidak terdeteksi' })
  os = ("$($windows.Caption) $($windows.Version)").Trim()
}

function Show-Inventory($data) {
  Write-Host 'Ringkasan inventaris' -ForegroundColor Cyan
  foreach ($kolom in $data.Keys) { Write-Host ('  {0,-16} {1}' -f $kolom, $data[$kolom]) }
}

function Send-Inventory($data, $receipt) {
  [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
  $headers = @{ Authorization = "Bearer $($config.token)" }
  # Bukti pendaftaran dari server hanya dipakai sebagai kredensial untuk scan ulang.
  if ($receipt) { $headers['X-Asset-Receipt'] = $receipt }
  $json = ConvertTo-Json -InputObject $data -Compress -ErrorAction Stop
  $opsi = @{
    Uri = $server
    Method = 'Post'
    Headers = $headers
    ContentType = 'application/json; charset=utf-8'
    Body = [Text.Encoding]::UTF8.GetBytes($json)
    TimeoutSec = 30
    MaximumRedirection = 0
    ErrorAction = 'Stop'
  }
  try { $jawaban = Invoke-RestMethod @opsi }
  catch {
    if ([int]$_.Exception.Response.StatusCode -eq 409) { return $null }
    throw
  }
  if ($jawaban.ok -isnot [bool] -or !$jawaban.ok -or $jawaban.id -notmatch '^[0-9a-f-]{36}$' -or
      $jawaban.receipt -cnotmatch '^[0-9a-f]{64}$') { throw 'Server tidak mengonfirmasi penyimpanan.' }
  return $jawaban
}

$percobaanAcak = 0
while ($true) {
  # POST adalah satu-satunya pemeriksaan kode pada API ini. Simpan calon kode
  # sebelum POST agar kegagalan koneksi tidak mengubah kode pada scan berikutnya.
  if ($perluSimpan) {
    try {
      $state = @{ kode_aset = $aset; asal = $asal; server = $server; bukti = $bukti }
      Save-AssetFile $fileCalon $state ($percobaanAcak -gt 0)
    } catch {
      Write-Host "Pengiriman dihentikan. $($_.Exception.Message)" -ForegroundColor Red
      exit 1
    }
  }
  $d.kode_aset = $aset
  Show-Inventory $d
  if (!$pc -or !$cpu -or !$windows -or !$disk.Count) {
    Write-Host 'Sebagian spesifikasi tidak terbaca.' -ForegroundColor Yellow
  }
  if (!$server) { break }
  Write-Host "Mengirim otomatis ke $server ..." -ForegroundColor Cyan
  try {
    # Server versi lama belum membedakan dua unit dengan nomor seri yang sama.
    $status = Invoke-RestMethod -Uri $server -Method Get -TimeoutSec 10 -MaximumRedirection 0 -ErrorAction Stop
    if ($status.assetGuard -ne $true) { throw 'Server belum mendukung pemeriksaan kode ganda.' }
    $hasil = Send-Inventory $d $bukti
  } catch {
    Write-Host "Unggah belum terkonfirmasi. $($_.Exception.Message)" -ForegroundColor Yellow
    break
  }
  if ($hasil) {
    try {
      $state = @{ kode_aset = $aset; asal = $asal; server = $server; bukti = $hasil.receipt }
      if ($baru) {
        Save-AssetFile $fileCalon $state $true
        [IO.File]::Move($fileCalon, $fileAset)
      } elseif ($bukti -cne $hasil.receipt -or $lama.kode_aset -cne $aset) {
        Save-AssetFile $fileAset $state $true
      }
    } catch {
      Write-Host "Laporan $($hasil.id) diterima, tetapi bukti lokal gagal disimpan. Jangan daftar ulang. $($_.Exception.Message)" -ForegroundColor Red
      exit 1
    }
    if ($baru -or ![IO.File]::Exists($fileBukti)) {
      try { Save-RecoveryProof $aset $hasil.receipt }
      catch { Write-Host "Cadangan pemulihan gagal dibuat. Jaga file $fileAset." -ForegroundColor Yellow }
    }
    Write-Host "Tersimpan di server. ID $($hasil.id)" -ForegroundColor Green
    exit 0
  }

  # Hanya kandidat seri/acak unit baru yang boleh diganti otomatis saat HTTP 409.
  if (!$baru -or $bukti -or $asal -notin 'seri','acak') {
    # Kode label yang ditolak belum menjadi identitas tetap. Izinkan koreksi saat dibuka lagi.
    if ($baru -and !$bukti -and $asal -in 'resmi','pemulihan') {
      try { [IO.File]::Delete($fileCalon) }
      catch { Write-Host "Periksa kode sementara di $fileCalon." -ForegroundColor Yellow }
    }
    Write-Host "Kode $aset sudah terdaftar. Pulihkan aset.json beserta bukti asli atau hubungi pengelola. Kode tidak diganti." -ForegroundColor Red
    exit 1
  }
  if ($percobaanAcak -ge 5) {
    Write-Host 'Kode internal belum diterima. Periksa inventaris sebelum melanjutkan.' -ForegroundColor Red
    exit 1
  }
  $percobaanAcak++
  Write-Host "Kode $aset bentrok. Membuat kode internal untuk unit baru." -ForegroundColor Yellow
  $aset = New-InternalCode
  $asal = 'acak'
  $perluSimpan = $true
}

Write-Host 'Mode CSV lokal. Tidak ada konfirmasi penyimpanan dari server.' -ForegroundColor Yellow

$nmFile = $aset -replace '[^A-Za-z0-9_-]', '_'
try {
  $nama = 'hasil_scan_{0}_{1}.csv' -f $nmFile.Substring(0, [math]::Min(64, $nmFile.Length)), $waktu.ToString('yyyyMMdd_HHmmss_fff')
  $tujuan = [IO.Path]::Combine($folder, $nama)
  [pscustomobject]$d | Export-Csv -LiteralPath $tujuan -NoTypeInformation -Encoding UTF8 -NoClobber -ErrorAction Stop
  Write-Host "Hasil scan tersimpan di $tujuan" -ForegroundColor Green
} catch {
  Write-Host "Gagal menyimpan hasil scan. $($_.Exception.Message)" -ForegroundColor Red
  exit 1
}
exit 0
