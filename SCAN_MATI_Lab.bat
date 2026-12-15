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

# Kode pada label inventaris dimasukkan oleh petugas.
$aset = (Read-Host 'Kode aset (Enter untuk batal)').Trim()
if (!$aset) { exit 0 }
if ($aset.Length -gt 255) { Write-Host 'Kode aset maksimal 255 karakter.' -ForegroundColor Red; exit 1 }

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

Write-Host "Aset $aset | $lab | $jenis | $($d.waktu_scan)"
Write-Host "$($d.merek) $($d.model) | $($d.cpu) | RAM $($d.ram_gb) GB"
Write-Host "$($d.disk) | $($d.os)"
if (!$pc -or !$cpu -or !$windows -or !$disk.Count) {
  Write-Host 'Sebagian spesifikasi tidak terbaca. Periksa ringkasan di atas.' -ForegroundColor Yellow
}


function Kirim-Hasil($tujuan, $token, $data) {
  [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
  # API lama mewajibkan nama_komputer. Hanya kode aset yang mengisi kolom ini.
  $laporan = [ordered]@{ nama_komputer = $data.kode_aset }
  foreach ($kolom in $data.Keys) {
    if ($kolom -ne 'kode_aset') { $laporan[$kolom] = $data[$kolom] }
  }
  $json = ConvertTo-Json -InputObject $laporan -Depth 4 -Compress -ErrorAction Stop
  $body = [Text.Encoding]::UTF8.GetBytes($json)
  if ($body.Length -gt 4000000) { throw 'Data melebihi batas API 4 MB.' }
  $opsi = @{
    Uri = $tujuan
    Method = 'Post'
    Headers = @{ Authorization = "Bearer $token" }
    ContentType = 'application/json; charset=utf-8'
    Body = $body
    TimeoutSec = 30
    MaximumRedirection = 0
    ErrorAction = 'Stop'
  }
  $jawaban = Invoke-RestMethod @opsi
  if ($jawaban.ok -isnot [bool] -or !$jawaban.ok -or $jawaban.id -notmatch '^[0-9a-f-]{36}$') {
    throw 'Server tidak mengonfirmasi penyimpanan.'
  }
  return $jawaban.id
}

if ($server) {
  Write-Host "Tujuan unggah $server" -ForegroundColor Cyan
  $pilihan = Read-Host 'Ketik KIRIM untuk mengunggah atau tekan Enter untuk CSV lokal'
  if ($pilihan -eq 'KIRIM') {
    try {
      $id = Kirim-Hasil $server $config.token $d
      Write-Host "Tersimpan di server. ID $id" -ForegroundColor Green
      exit 0
    } catch {
      Write-Host "Unggah belum terkonfirmasi. $($_.Exception.Message)" -ForegroundColor Yellow
    }
  }
}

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
