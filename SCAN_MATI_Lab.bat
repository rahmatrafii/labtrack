<# :
@echo off
setlocal
set "SELF=%~f0"
powershell.exe -NoProfile -Command "iex ((Get-Content -LiteralPath $env:SELF) -join [Environment]::NewLine)"
set "HASIL=%errorlevel%"
if not "%HASIL%"=="0" pause
if "%HASIL%"=="0" timeout /t 3 >nul 2>&1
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

function Read-InternalCode([string]$ditolak) {
  while ($true) {
    $nilai = Read-Host 'Masukkan kode internal tetap, misalnya R-JR-01 (Enter untuk batal)'
    if ([string]::IsNullOrWhiteSpace($nilai)) { exit 0 }
    $kode = ConvertTo-AssetCode $nilai
    if ($kode -and $kode -ne $ditolak -and !(Test-Placeholder $kode)) { return $kode }
    Write-Host 'Gunakan kode unik 2-32 karakter (A-Z, 0-9, - atau _). Hindari kode bawaan dan kode yang sudah ditolak.' -ForegroundColor Yellow
  }
}

function Get-InventoryValue([string]$query, [string]$field) {
  try {
    $info = Get-CimInstance -Query $query -ErrorAction Stop | Select-Object -First 1
    return ([string]$info.$field).Trim()
  } catch { return '' }
}

# Simpan identitas per profil di PC, bukan di flashdisk yang dipakai bersama.
$lokal = Join-Path $env:LOCALAPPDATA 'LabTrack'
$fileAset = Join-Path $lokal 'aset.json'
$fileResmi = Join-Path $lokal 'kode_resmi.txt'
try {
  [void][IO.Directory]::CreateDirectory($lokal)
  $lama = $null
  if ([IO.File]::Exists($fileAset)) {
    $lama = [IO.File]::ReadAllText($fileAset) | ConvertFrom-Json -ErrorAction Stop
    if (!(ConvertTo-AssetCode $lama.kode_aset)) { throw 'Kode tersimpan tidak valid.' }
  }
  if ([IO.File]::Exists($fileResmi)) {
    $resmi = [IO.File]::ReadAllText($fileResmi).Trim().ToUpperInvariant()
  } else {
    $resmi = Get-InventoryValue 'SELECT SMBIOSAssetTag FROM Win32_SystemEnclosure' 'SMBIOSAssetTag'
    if (Test-Placeholder $resmi) { $resmi = '' }
    $resmi = ([string]$resmi).ToUpperInvariant()
  }
} catch {
  Write-Host "Periksa file konfigurasi aset di $lokal. Scan dibatalkan agar kode lama tidak berubah." -ForegroundColor Red
  exit 1
}

$aset = $null
if ($lama -and (!$resmi -or $resmi -eq $lama.resmi)) {
  $aset = ConvertTo-AssetCode $lama.kode_aset
} elseif ($resmi) {
  if (!(Test-Placeholder $resmi)) { $aset = ConvertTo-AssetCode $resmi }
  if (!$aset) { Write-Host 'Kode resmi tidak valid. Periksa label perangkat.' -ForegroundColor Yellow }
} else {
  # IdentifyingNumber adalah nomor seri produk sistem SMBIOS, bukan seri disk atau motherboard.
  $seri = Get-InventoryValue 'SELECT IdentifyingNumber FROM Win32_ComputerSystemProduct' 'IdentifyingNumber'
  if (!(Test-Placeholder $seri)) { $aset = ConvertTo-AssetCode $seri }
  if (!$aset) { Write-Host 'Nomor seri sistem kosong, generik, atau tidak valid.' -ForegroundColor Yellow }
}
if (!$aset) { $aset = Read-InternalCode '' }
$bukti = $null
if ($lama.kode_aset -eq $aset -and $lama.server -eq $server -and $lama.bukti -cmatch '^[0-9a-f]{64}$') {
  $bukti = $lama.bukti
}

function Save-Asset([string]$kode, [string]$receipt) {
  $temp = [IO.Path]::Combine($lokal, [IO.Path]::GetRandomFileName())
  try {
    $state = @{ kode_aset = $kode; resmi = $resmi; server = $server; bukti = $receipt }
    [IO.File]::WriteAllText($temp, ($state | ConvertTo-Json -Compress -ErrorAction Stop))
    if ([IO.File]::Exists($fileAset)) { [IO.File]::Replace($temp, $fileAset, "$temp.bak") }
    else { [IO.File]::Move($temp, $fileAset) }
  } catch {
    Write-Host "Tidak dapat menyimpan kode aset di $fileAset. $($_.Exception.Message)" -ForegroundColor Red
    exit 1
  } finally {
    if ([IO.File]::Exists("$temp.bak")) { [IO.File]::Delete("$temp.bak") }
    if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) }
  }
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

while ($true) {
  $d.kode_aset = $aset
  Show-Inventory $d
  if (!$pc -or !$cpu -or !$windows -or !$disk.Count) {
    Write-Host 'Sebagian spesifikasi tidak terbaca.' -ForegroundColor Yellow
  }
  if (!$server) {
    if (!$lama -or $lama.kode_aset -ne $aset) { Save-Asset $aset '' }
    break
  }
  Write-Host "Mengirim otomatis ke $server ..." -ForegroundColor Cyan
  try {
    # Server versi lama belum membedakan dua unit dengan nomor seri yang sama.
    $status = Invoke-RestMethod -Uri $server -Method Get -TimeoutSec 10 -MaximumRedirection 0 -ErrorAction Stop
    if ($status.assetGuard -ne $true) { throw 'Server belum mendukung pemeriksaan kode ganda.' }
    $hasil = Send-Inventory $d $bukti
  } catch {
    Write-Host "Unggah belum terkonfirmasi. $($_.Exception.Message)" -ForegroundColor Yellow
    if (!$lama -or $lama.kode_aset -ne $aset) { Save-Asset $aset '' }
    break
  }
  if ($hasil) {
    Save-Asset $aset $hasil.receipt
    Write-Host "Tersimpan di server. ID $($hasil.id)" -ForegroundColor Green
    exit 0
  }

  Write-Host "Kode $aset sudah terdaftar pada unit lain atau bukti pendaftaran tidak cocok." -ForegroundColor Yellow
  Write-Host 'Periksa label aset. Jika ini PC yang sama, batalkan dan pulihkan bukti pendaftarannya.'
  $aset = Read-InternalCode $aset
  $bukti = $null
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
