<# :
@echo off
setlocal
set "SELF=%~f0"
powershell.exe -NoProfile -Command "iex ((Get-Content -LiteralPath $env:SELF) -join [Environment]::NewLine)"
set "HASIL=%errorlevel%"
timeout /t 15 >nul 2>&1 || pause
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
Write-Host 'Data mencakup identitas perangkat (nomor seri, MAC, UUID), kesehatan, beban, dan riwayat aplikasi.'
if ($server) {
  Write-Host "Tujuan unggah dengan persetujuan Anda $server" -ForegroundColor Cyan
} else {
  Write-Host 'Mode offline. Hasil scan disimpan sebagai CSV di folder file BAT.' -ForegroundColor Cyan
}
$admin = $false
try { $admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) } catch {}
if ($admin) {
  Write-Host 'Mode Administrator membaca riwayat aplikasi hingga 90 hari dan menghentikan sementara layanan DPS.' -ForegroundColor Yellow
} else {
  Write-Host 'Mode biasa. Riwayat SRUM dan beberapa indikator kesehatan disk tidak dibaca.'
}

function wmi($c) { Get-WmiObject -Class $c }

# Nama lab diambil dari nama berkas: SCAN_LabJaringan.bat -> LabJaringan
$lab = [IO.Path]::GetFileNameWithoutExtension($env:SELF) -replace '^SCAN[_ -]*((TETAP|MATI)[_ -]*)*', ''
$cs = wmi Win32_ComputerSystem; $bios = wmi Win32_BIOS; $os = wmi Win32_OperatingSystem
$cpu = @(wmi Win32_Processor)[0]
$c = Get-WmiObject Win32_LogicalDisk -Filter "DeviceID='C:'"
$disk = @()
try { $disk = @(Get-PhysicalDisk -ErrorAction Stop | Where-Object { $_.BusType -ne 'USB' } | ForEach-Object { '{0} {1}GB {2}' -f $_.MediaType, [math]::Round($_.Size/1GB), $_.HealthStatus }) } catch {}
if (-not $disk) { $disk = @(wmi Win32_DiskDrive | Where-Object { $_.InterfaceType -ne 'USB' } | ForEach-Object { '{0}GB {1}' -f [math]::Round($_.Size/1GB), $_.Status }) }
$bad = @(wmi Win32_PnPEntity | Where-Object { $_.ConfigManagerErrorCode -ne 0 } | ForEach-Object { $_.Name })
$net = @(wmi Win32_NetworkAdapterConfiguration | Where-Object { $_.IPEnabled })
$boot = $os.ConvertToDateTime($os.LastBootUpTime)
$crash = @(Get-WinEvent -FilterHashtable @{LogName='System'; Id=41,6008; StartTime=(Get-Date).AddDays(-30)} -MaxEvents 100).Count

# Perkiraan jam menyala per minggu: jumlahkan jarak antar catatan sistem yang <= 60 menit.
$jam = ''
$ev = @(Get-WinEvent -FilterHashtable @{LogName='System'; StartTime=(Get-Date).AddDays(-28)} -MaxEvents 6000 | ForEach-Object { $_.TimeCreated } | Sort-Object)
if ($ev.Count -gt 1) {
  $hari = ($ev[-1] - $ev[0]).TotalDays; $menit = 0
  for ($i = 1; $i -lt $ev.Count; $i++) { $g = ($ev[$i] - $ev[$i-1]).TotalMinutes; if ($g -le 60) { $menit += $g } }
  if ($hari -ge 7) { $jam = [math]::Round($menit / 60 / ($hari / 7)) }
}

# ---- Kesehatan lanjutan. Sebagian hanya terbaca bila dijalankan sebagai Administrator. ----
$kodeSrum = @'
using System; using System.Collections.Generic; using System.Runtime.InteropServices; using System.Text;
public class Srum {
  const string D = "esent.dll";
  [DllImport(D, CharSet=CharSet.Unicode)] static extern int JetCreateInstanceW(out IntPtr i, string n);
  [DllImport(D, CharSet=CharSet.Unicode)] static extern int JetSetSystemParameterW(ref IntPtr i, IntPtr s, uint id, IntPtr l, string sz);
  [DllImport(D)] static extern int JetInit(ref IntPtr i);
  [DllImport(D)] static extern int JetTerm(IntPtr i);
  [DllImport(D, CharSet=CharSet.Unicode)] static extern int JetBeginSessionW(IntPtr i, out IntPtr s, string u, string p);
  [DllImport(D, CharSet=CharSet.Unicode)] static extern int JetAttachDatabaseW(IntPtr s, string f, uint g);
  [DllImport(D, CharSet=CharSet.Unicode)] static extern int JetOpenDatabaseW(IntPtr s, string f, string c, out uint d, uint g);
  [DllImport(D, CharSet=CharSet.Unicode)] static extern int JetOpenTableW(IntPtr s, uint d, string t, IntPtr p, uint pl, uint g, out IntPtr tid);
  [DllImport(D, CharSet=CharSet.Unicode)] static extern int JetGetTableColumnInfoW(IntPtr s, IntPtr t, string c, ref ColDef d, uint cb, uint lvl);
  [DllImport(D)] static extern int JetMove(IntPtr s, IntPtr t, int n, uint g);
  [DllImport(D)] static extern int JetRetrieveColumn(IntPtr s, IntPtr t, uint c, byte[] b, uint cb, out uint a, uint g, IntPtr r);
  [StructLayout(LayoutKind.Sequential)] public struct ColDef { public uint cb, id, typ; public ushort country, lang, cp, collate; public uint max, grbit; }
  IntPtr inst, ses; uint dbid; byte[] buf = new byte[8192];
  public Dictionary<int, double[]> App = new Dictionary<int, double[]>();   // 0 siklus CPU, 1 ms fokus, 2 byte baca, 3 byte tulis
  public Dictionary<int, string> Nama = new Dictionary<int, string>();
  public Dictionary<int, double[]> Harian = new Dictionary<int, double[]>(); public Dictionary<int, double[]> Garis = new Dictionary<int, double[]>();
  public Dictionary<long, double[]> HA = new Dictionary<long, double[]>();
  double[] HD(double ts, int id) { long k = ((long)(int)ts << 32) | (uint)id; double[] a; if (!HA.TryGetValue(k, out a)) { a = new double[4]; HA[k] = a; } return a; }
  static readonly double Batas = DateTime.Now.ToOADate() + 1;
  public static double Off;
  public Dictionary<long, double[]> HJ = new Dictionary<long, double[]>(); public Dictionary<long, double[]> HJA = new Dictionary<long, double[]>();
  double[] HJd(double ts) { long k = (long)Math.Floor(ts * 24 + 1e-6); double[] a; if (!HJ.TryGetValue(k, out a)) { a = new double[5]; HJ[k] = a; } return a; }
  double[] HJad(double ts, int id) { long k = ((long)Math.Floor(ts * 24 + 1e-6) << 32) | (uint)id; double[] a; if (!HJA.TryGetValue(k, out a)) { a = new double[2]; HJA[k] = a; } return a; }
  public double Awal, MinDalam, Maks, NetKirim, NetTerima, Hari; public int Baris;
  static void Chk(int r, string w) { if (r < 0) throw new Exception(w + " -> " + r); }
  public static Srum Baca(string path, double potong) {
    Srum s = null; Exception last = null;
    foreach (int page in new int[] { 8192, 4096, 32768 }) {
      try { s = new Srum(); s.Buka(path, page); break; } catch (Exception e) { last = e; if (s != null) s.Tutup(); s = null; }
    }
    if (s == null) throw last;
    try { s.Isi(potong); } finally { s.Tutup(); }
    return s;
  }
  void Buka(string path, int page) {
    Chk(JetCreateInstanceW(out inst, "sipeka" + page), "create");
    JetSetSystemParameterW(ref inst, IntPtr.Zero, 64, (IntPtr)page, null);
    JetSetSystemParameterW(ref inst, IntPtr.Zero, 34, IntPtr.Zero, "off");
    string tmp = System.IO.Path.GetTempPath();
    JetSetSystemParameterW(ref inst, IntPtr.Zero, 0, IntPtr.Zero, tmp); JetSetSystemParameterW(ref inst, IntPtr.Zero, 1, IntPtr.Zero, tmp);
    Chk(JetInit(ref inst), "init"); Chk(JetBeginSessionW(inst, out ses, null, null), "session");
    Chk(JetAttachDatabaseW(ses, path, 1), "attach"); Chk(JetOpenDatabaseW(ses, path, null, out dbid, 1), "open");
  }
  public void Tutup() { try { if (inst != IntPtr.Zero) JetTerm(inst); } catch {} inst = IntPtr.Zero; }
  IntPtr Tabel(string n) { IntPtr t; Chk(JetOpenTableW(ses, dbid, n, IntPtr.Zero, 0, 4, out t), "tabel " + n); return t; }
  uint Kol(IntPtr t, string n) { var d = new ColDef(); d.cb = (uint)Marshal.SizeOf(typeof(ColDef)); Chk(JetGetTableColumnInfoW(ses, t, n, ref d, d.cb, 0), "kolom " + n); return d.id; }
  double Angka(IntPtr t, uint c) {
    uint a; int r = JetRetrieveColumn(ses, t, c, buf, 16, out a, 0, IntPtr.Zero);
    if (r < 0 || a == 0) return 0;
    if (a == 1) return buf[0]; if (a == 2) return BitConverter.ToUInt16(buf, 0); if (a == 4) return BitConverter.ToUInt32(buf, 0);
    return (double)BitConverter.ToUInt64(buf, 0);
  }
  double Waktu(IntPtr t, uint c) { uint a; int r = JetRetrieveColumn(ses, t, c, buf, 16, out a, 0, IntPtr.Zero); return (r < 0 || a < 8) ? 0 : BitConverter.ToDouble(buf, 0) + Off; }
  void Isi(double potong) {
    IntPtr m = Tabel("SruDbIdMapTable"); uint cT = Kol(m, "IdType"), cI = Kol(m, "IdIndex"), cB = Kol(m, "IdBlob");
    for (int r = JetMove(ses, m, int.MinValue, 0); r >= 0; r = JetMove(ses, m, 1, 0)) {
      if ((int)Angka(m, cT) != 0) continue; uint a; JetRetrieveColumn(ses, m, cB, buf, (uint)buf.Length, out a, 0, IntPtr.Zero);
      if (a > buf.Length) a = (uint)buf.Length; string n = Encoding.Unicode.GetString(buf, 0, (int)a).TrimEnd('\0');
      if (n.StartsWith("!!")) { int e = n.IndexOf((char)33, 2); if (e > 2) n = n.Substring(2, e - 2); }
      else { int k = n.LastIndexOf((char)92); if (k >= 0 && k < n.Length - 1) n = n.Substring(k + 1); }
      Nama[(int)Angka(m, cI)] = n;
    }
    IntPtr t = Tabel("{D10CA2FE-6FCF-4F6D-848E-B2E99266FA89}");
    uint kT = Kol(t, "TimeStamp"), kA = Kol(t, "AppId"), kF = Kol(t, "ForegroundCycleTime"), kB = Kol(t, "BackgroundCycleTime"), kC = Kol(t, "FaceTime"),
         kRf = Kol(t, "ForegroundBytesRead"), kWf = Kol(t, "ForegroundBytesWritten"), kRb = Kol(t, "BackgroundBytesRead"), kWb = Kol(t, "BackgroundBytesWritten");
    var hari = new HashSet<int>(); MinDalam = double.MaxValue;
    for (int r = JetMove(ses, t, int.MinValue, 0); r >= 0; r = JetMove(ses, t, 1, 0)) {
      double ts = Waktu(t, kT); if (ts <= 0 || ts > Batas) continue; if (Awal == 0 || ts < Awal) Awal = ts; if (ts > Maks) Maks = ts;
      if (ts < potong) continue; Baris++; if (ts < MinDalam) MinDalam = ts; hari.Add((int)ts); double[] hh; if (!Harian.TryGetValue((int)ts, out hh)) { hh = new double[4]; Harian[(int)ts] = hh; }
      int id = (int)Angka(t, kA); double[] v; if (!App.TryGetValue(id, out v)) { v = new double[4]; App[id] = v; }
      { double[] ha = HD(ts, id); ha[0] += Angka(t, kF) + Angka(t, kB); ha[1] += Angka(t, kRf) + Angka(t, kRb); ha[2] += Angka(t, kWf) + Angka(t, kWb); }
      { double cy = Angka(t, kF) + Angka(t, kB); double[] hj = HJd(ts); hj[1] += cy; hj[2] += Angka(t, kRf) + Angka(t, kRb); hj[3] += Angka(t, kWf) + Angka(t, kWb); HJad(ts, id)[1] += cy; }
      v[0] += Angka(t, kF) + Angka(t, kB); v[1] += Angka(t, kC); v[2] += Angka(t, kRf) + Angka(t, kRb); v[3] += Angka(t, kWf) + Angka(t, kWb);
      hh[0] += Angka(t, kF) + Angka(t, kB); hh[1] += Angka(t, kRf) + Angka(t, kRb); hh[2] += Angka(t, kWf) + Angka(t, kWb);
    }
    Hari = hari.Count;
    IntPtr g = Tabel("{5C8CF1C7-7257-4F13-B223-970EF5939312}"); uint gT = Kol(g, "TimeStamp"), gA = Kol(g, "AppId"), gD = Kol(g, "DurationMS"), gS = Kol(g, "SpanMS");
    for (int r = JetMove(ses, g, int.MinValue, 0); r >= 0; r = JetMove(ses, g, 1, 0)) {
      double ts = Waktu(g, gT); if (ts < potong || ts > Batas) continue;
      int id = (int)Angka(g, gA); double[] v; if (!Garis.TryGetValue(id, out v)) { v = new double[2]; Garis[id] = v; }
      HD(ts, id)[3] += Angka(g, gD); HJd(ts)[0] += Angka(g, gD); HJad(ts, id)[0] += Angka(g, gD);
      v[0] += Angka(g, gD); v[1] += Angka(g, gS);
    }
    IntPtr n2 = Tabel("{973F5D5C-1D90-4944-BE8E-24B94231A174}"); uint nT = Kol(n2, "TimeStamp"), nS = Kol(n2, "BytesSent"), nR = Kol(n2, "BytesRecvd");
    for (int r = JetMove(ses, n2, int.MinValue, 0); r >= 0; r = JetMove(ses, n2, 1, 0)) {
      double tn = Waktu(n2, nT); if (tn < potong || tn > Batas) continue; double kr = Angka(n2, nS), tr = Angka(n2, nR); NetKirim += kr; NetTerima += tr;
      double[] hn; if (!Harian.TryGetValue((int)tn, out hn)) { hn = new double[4]; Harian[(int)tn] = hn; } hn[3] += kr + tr; HJd(tn)[4] += kr + tr;
    }
  }
}
'@
$kode = @"
using System; using System.Runtime.InteropServices;
public static class Nvme {
  [DllImport("kernel32.dll", CharSet=CharSet.Unicode)] static extern IntPtr CreateFile(string f, uint a, uint s, IntPtr p, uint d, uint fl, IntPtr t);
  [DllImport("kernel32.dll")] static extern bool DeviceIoControl(IntPtr h, uint c, IntPtr i, uint il, IntPtr o, uint ol, out uint r, IntPtr ov);
  [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
  public static byte[] Smart(int disk) {
    IntPtr h = CreateFile(@"\\.\PhysicalDrive" + disk, 0, 3, IntPtr.Zero, 3, 0, IntPtr.Zero);
    if (h == (IntPtr)(-1)) return null;
    int total = 560; IntPtr b = Marshal.AllocHGlobal(total);
    try {
      for (int i = 0; i < total; i++) Marshal.WriteByte(b, i, 0);
      Marshal.WriteInt32(b, 0, 50); Marshal.WriteInt32(b, 8, 3); Marshal.WriteInt32(b, 12, 2);
      Marshal.WriteInt32(b, 16, 2); Marshal.WriteInt32(b, 24, 40); Marshal.WriteInt32(b, 28, 512);
      uint r; if (!DeviceIoControl(h, 0x2D1400, b, (uint)total, b, (uint)total, out r, IntPtr.Zero)) return null;
      byte[] res = new byte[512]; Marshal.Copy(new IntPtr(b.ToInt64() + 48), res, 0, 512); return res;
    } finally { Marshal.FreeHGlobal(b); CloseHandle(h); }
  }
}
"@
try { Add-Type -TypeDefinition $kode -ErrorAction Stop } catch {}

$smart = @(); $sehat = @(); $jamDisk = @(); $suhu = @(); $tulis = @(); $errMedia = $null
$fisik = @(); try { $fisik = @(Get-PhysicalDisk -ErrorAction Stop | Where-Object { $_.BusType -ne 'USB' }) } catch {}
foreach ($p in $fisik) {
  $info = "$($p.FriendlyName) [$($p.BusType)]"
  $n = $null; try { if ("$($p.BusType)" -eq 'NVMe') { $n = [Nvme]::Smart([int]$p.DeviceId) } } catch {}
  if ($n) {
    $s = 100 - [math]::Min([int]$n[5], 100); $t = [BitConverter]::ToUInt16($n, 1) - 273
    $j = [BitConverter]::ToUInt64($n, 128); $w = [math]::Round([BitConverter]::ToUInt64($n, 48) * 512000 / 1e12, 1)
    $e = [BitConverter]::ToUInt64($n, 160)
    $sehat += $s; $suhu += $t; $jamDisk += $j; $tulis += $w; $errMedia = [double]$errMedia + $e
    $info += " sehat $s%, spare $($n[3])%, $t C, $j jam, tulis $w TB, error media $e, mati paksa $([BitConverter]::ToUInt64($n, 144)), peringatan $($n[0])"
  } else {
    $rc = $null; try { $rc = $p | Get-StorageReliabilityCounter -ErrorAction Stop } catch {}
    if ($rc) {
      if ($null -ne $rc.Wear -and "$($p.MediaType)" -eq 'SSD') { $sehat += 100 - $rc.Wear; $info += " sehat $(100 - $rc.Wear)%" }
      if ($rc.Temperature) { $suhu += $rc.Temperature; $info += " $($rc.Temperature) C" }
      if ($rc.PowerOnHours) { $jamDisk += $rc.PowerOnHours; $info += " $($rc.PowerOnHours) jam" }
      if ($null -ne $rc.ReadErrorsTotal) { $errMedia = [double]$errMedia + $rc.ReadErrorsTotal + $rc.WriteErrorsTotal }
    }
  }
  $smart += $info
}
$ramalGagal = @(Get-WmiObject -Namespace root\wmi -Class MSStorageDriver_FailurePredictStatus | Where-Object { $_.PredictFailure }).Count
if ($ramalGagal) { $smart += "SMART meramalkan $ramalGagal disk akan gagal" }
function minimal($a) { if ($a.Count) { ($a | Measure-Object -Minimum).Minimum } }
function maksimal($a) { if ($a.Count) { ($a | Measure-Object -Maximum).Maximum } }

$bat = ''; $siklus = ''
if (@(wmi Win32_Battery).Count) {
  $xmlBat = Join-Path $env:TEMP ('sipeka_baterai_' + [guid]::NewGuid().ToString('N') + '.xml')
  powercfg /batteryreport /xml /output $xmlBat 2>&1 | Out-Null
  if (Test-Path $xmlBat) {
    try {
      [xml]$x = (Get-Content $xmlBat) -join "`n"
      $b = @($x.BatteryReport.Batteries.Battery)[0]
      if ([double]$b.DesignCapacity -gt 0) { $bat = [math]::Round(100 * [double]$b.FullChargeCapacity / [double]$b.DesignCapacity) }
      $siklus = $b.CycleCount
    } catch {}
    Remove-Item $xmlBat -Force
  }
}

$sejak = (Get-Date).AddDays(-30)
function hitung($f) { @(Get-WinEvent -FilterHashtable $f -MaxEvents 200).Count }
$bsod = hitung @{LogName='System'; ProviderName='Microsoft-Windows-WER-SystemErrorReporting'; Id=1001; StartTime=$sejak}
$whea = hitung @{LogName='System'; ProviderName='Microsoft-Windows-WHEA-Logger'; Level=1,2,3; StartTime=$sejak}
$appCrash = hitung @{LogName='Application'; ProviderName='Application Error'; Id=1000; StartTime=$sejak}
$errDisk = hitung @{LogName='System'; ProviderName='disk'; Id=7,51,52,153; StartTime=$sejak}
$modul = @(wmi Win32_PhysicalMemory | ForEach-Object { '{0}GB {1}MHz' -f [math]::Round($_.Capacity/1GB), $_.Speed })
$gpu = @(wmi Win32_VideoController | ForEach-Object { $_.Name })
$volume = @(Get-WmiObject Win32_LogicalDisk -Filter 'DriveType=3' | ForEach-Object { '{0} sisa {1}/{2}GB' -f $_.DeviceID, [math]::Round($_.FreeSpace/1GB), [math]::Round($_.Size/1GB) })

# ---- Riwayat pemakaian hingga 90 hari per aplikasi (SRUM Windows). Hanya bila Administrator. ----
$srumStatus = 'butuh administrator'; $srumHari = ''; $srumSejak = ''; $srumApp = ''; $srumCpu = ''; $srumDisk = ''
$srumBaca = ''; $srumTulis = ''; $srumNet = ''; $srumIndeks = ''; $srumSemua = ''; $srumHarian = ''; $srumHariApp = ''; $srumPerJam = ''
if ($admin) {
  $tmpSrum = Join-Path $env:TEMP ('sipeka_srum_' + [guid]::NewGuid().ToString('N'))
  try {
    Write-Host 'Membaca riwayat pemakaian hingga 90 hari (SRUM)...'
    New-Item -ItemType Directory -Path $tmpSrum -Force | Out-Null
    # Database SRUM dikunci layanan DPS. DPS dihentikan beberapa detik agar salinannya bersih,
    # lalu langsung dinyalakan lagi (otomatis, aman).
    $dps = Get-Service DPS; $dpsJalan = ($dps.Status -eq 'Running')
    try {
      if ($dpsJalan) { Stop-Service DPS -Force -ErrorAction Stop; $dps.WaitForStatus('Stopped', [TimeSpan]::FromSeconds(30)) }
      $oe = esentutl.exe /y "$env:SystemRoot\System32\sru\SRUDB.dat" /d "$tmpSrum\SRUDB.dat" /o 2>&1 | Out-String
    } finally { if ($dpsJalan) { Start-Service DPS -ErrorAction SilentlyContinue } }
    if (-not (Test-Path "$tmpSrum\SRUDB.dat")) { throw ('salinan SRUDB gagal: ' + (($oe -replace '\s+', ' ').Trim())) }
    $hd = (esentutl.exe /mh "$tmpSrum\SRUDB.dat" 2>&1 | Select-String 'State' | Out-String) -replace '\s+', ' '
    Add-Type -TypeDefinition $kodeSrum -ErrorAction Stop
    [Srum]::Off = [TimeZoneInfo]::Local.GetUtcOffset([DateTime]::UtcNow).TotalDays
    $sr = [Srum]::Baca("$tmpSrum\SRUDB.dat", (Get-Date).AddDays(-90).ToOADate())
    $hr = [math]::Max($sr.Hari, 1)
    $nm = { param($id) $x = $sr.Nama[[int]$id]; if ($x) { $x } else { "app$id" } }
    $srumHari = $sr.Hari; $srumSejak = [DateTime]::FromOADate($sr.Awal).ToString('yyyy-MM-dd')
    $sistem = 'svchost|conhost|WmiPrvSE|RtlS5Wake|OfficeClickToRun|NvTelemetry|nvcontainer|MsMpEng|SearchHost|RuntimeBroker|dwm|csrss|lsass|services|smss|wininit|winlogon|fontdrvhost|sihost|taskhostw|ctfmon|TiWorker|MoUsoCoreWorker|backgroundTaskHost|SecurityHealth|audiodg|spoolsv|dllhost|MicrosoftEdgeUpdate|jhi_service|igfx|Registry|Idle|NVDisplay|NVIDIA|NisSrv|MpDefender|Defender|WidgetService|Widgets|StartMenuExperienceHost|ShellExperienceHost|TextInputHost|SgrmBroker|WUDFHost|LocationNotificationWindows|CompPkgSrv|DeviceCensus|vmmem|Realtek|RtkAudio|HPSupport|HP\.|Intel|igcc|ibtsiva|AggregatorHost|OneDrive|PhoneExperience|YourPhone|Copilot|WmiApSrv|VSSVC|sppsvc|ApplicationFrameHost|SystemSettings|LockApp|smartscreen|MsSense|Sysmon|SearchIndexer|SearchProtocolHost|SearchFilterHost|wlanext|WmiPrvSE|upfc|MusNotification|usocoreworker|ctfmon'
    $srumApp = (@($sr.Garis.GetEnumerator() | Where-Object { $n = & $nm $_.Key; $n -match '\.exe$' -and $n -notmatch $sistem } | Sort-Object { $_.Value[0] } -Descending | Select-Object -First 8 |
      ForEach-Object { '{0} {1} jam ({2} jam/hari)' -f (& $nm $_.Key), [math]::Round($_.Value[0]/3600000), [math]::Round($_.Value[0]/3600000/$hr, 1) }) -join '; ')
    $totC = 0; $totR = 0; $totW = 0
    foreach ($v in $sr.App.Values) { $totC += $v[0]; $totR += $v[2]; $totW += $v[3] }
    if ($totC -gt 0) {
      $srumCpu = (@($sr.App.GetEnumerator() | Sort-Object { $_.Value[0] } -Descending | Select-Object -First 5 |
        ForEach-Object { '{0} {1}%' -f (& $nm $_.Key), [math]::Round(100 * $_.Value[0] / $totC) }) -join '; ')
      $kap = [double]$cs.NumberOfLogicalProcessors * [double]$cpu.MaxClockSpeed * 1e6 * 86400 * $hr
      if ($kap -gt 0) { $srumIndeks = [math]::Round(100 * $totC / $kap, 1) }
    }
    $srumDisk = (@($sr.App.GetEnumerator() | Sort-Object { $_.Value[2] + $_.Value[3] } -Descending | Select-Object -First 5 |
      ForEach-Object { '{0} {1}GB' -f (& $nm $_.Key), [math]::Round(($_.Value[2] + $_.Value[3]) / 1e9) }) -join '; ')
    $srumBaca = [math]::Round($totR / 1e9 / $hr, 1); $srumTulis = [math]::Round($totW / 1e9 / $hr, 1)
    $srumNet = [math]::Round(($sr.NetKirim + $sr.NetTerima) / 1e9 / $hr, 1)
    $semua = New-Object System.Collections.Generic.List[string]
    foreach ($id in @($sr.App.Keys + $sr.Garis.Keys | Sort-Object -Unique)) {
      $a = $sr.App[$id]; $g = $sr.Garis[$id]; if (-not $a) { $a = @(0, 0, 0, 0) }; if (-not $g) { $g = @(0, 0) }
      $semua.Add(('{0}|{1}|{2}|{3}|{4}' -f ((& $nm $id) -replace '[|\r\n]', '_'), [math]::Round($g[0] / 3600000, 2), [math]::Round($a[0] / 1e9), [math]::Round($a[2] / 1e6), [math]::Round($a[3] / 1e6)))
    }
    $srumSemua = $semua -join "`n"
    $srumHarian = (@($sr.Harian.GetEnumerator() | Sort-Object Key | ForEach-Object { '{0}|{1}|{2}|{3}|{4}' -f [DateTime]::FromOADate($_.Key).ToString('yyyy-MM-dd'), [math]::Round($_.Value[0] / 1e9), [math]::Round($_.Value[1] / 1e6), [math]::Round($_.Value[2] / 1e6), [math]::Round($_.Value[3] / 1e6) }) -join "`n")
    $perHari = @{}
    foreach ($e in $sr.HA.GetEnumerator()) {
      $hari = [int]($e.Key -shr 32); $idp = [int]($e.Key -band 4294967295L); $namaP = & $nm $idp
      if ($namaP -notmatch '\.exe$' -or $namaP -match $sistem) { continue }
      $jamP = [math]::Min($e.Value[3] / 3600000, 24)
      if ($jamP -lt 0.02 -and $e.Value[0] -lt 1e9) { continue }
      if (-not $perHari[$hari]) { $perHari[$hari] = New-Object System.Collections.Generic.List[object] }
      $perHari[$hari].Add([pscustomobject]@{ n = ($namaP -replace '[|
]', '_'); j = $jamP; c = $e.Value[0] / 1e9; r = $e.Value[1] / 1e6; w = $e.Value[2] / 1e6 })
    }
    $srumHariApp = (@($perHari.GetEnumerator() | Sort-Object Key | ForEach-Object {
      $tg = [DateTime]::FromOADate($_.Key).ToString('yyyy-MM-dd')
      $_.Value | Sort-Object j -Descending | Select-Object -First 40 | ForEach-Object { '{0}|{1}|{2}|{3}|{4}|{5}' -f $tg, $_.n, [math]::Round($_.j, 2), [math]::Round($_.c, 1), [math]::Round($_.r), [math]::Round($_.w) }
    }) -join "`n")
    $topJam = @{}
    foreach ($e in $sr.HJA.GetEnumerator()) {
      $jm = [long]($e.Key -shr 32); $idq = [int]($e.Key -band 4294967295L); $namaQ = & $nm $idq
      if ($namaQ -notmatch '\.exe$' -or $namaQ -match $sistem) { continue }
      if ($e.Value[0] -lt 60000 -and $e.Value[1] -lt 5e8) { continue }
      if (-not $topJam[$jm]) { $topJam[$jm] = New-Object System.Collections.Generic.List[object] }
      $topJam[$jm].Add([pscustomobject]@{ n = ($namaQ -replace '[|

;]', '_'); j = [math]::Min($e.Value[0] / 60000, 60); c = $e.Value[1] })
    }
    $srumPerJam = (@($sr.HJ.GetEnumerator() | Sort-Object Key | ForEach-Object {
      $wk = [DateTime]::FromOADate($_.Key / 24.0).ToString('yyyy-MM-dd HH')
      $tp = ''
      if ($topJam[$_.Key]) { $tp = (@($topJam[$_.Key] | Sort-Object { $_.j * 1e9 + $_.c } -Descending | Select-Object -First 3 | ForEach-Object { '{0} {1} mnt' -f $_.n, [math]::Round($_.j) }) -join '; ') }
      '{0}|{1}|{2}|{3}|{4}|{5}' -f $wk, [math]::Round($_.Value[1] / 1e9, 1), [math]::Round($_.Value[2] / 1e6), [math]::Round($_.Value[3] / 1e6), [math]::Round($_.Value[4] / 1e6), $tp
    }) -join "`n")
    $srumStatus = 'ok'
  } catch { $srumStatus = 'gagal: ' + $_.Exception.Message + ' | ' + $hd }
  finally { Remove-Item $tmpSrum -Recurse -Force -ErrorAction SilentlyContinue }
}

# ---- Atribut SMART disk SATA/HDD (hanya Administrator): sektor rusak dan jam nyala ----
$hddRealokasi = $null; $hddPending = $null; $hddJam = $null
if ($admin) {
  foreach ($w in @(Get-WmiObject -Namespace root\wmi -Class MSStorageDriver_FailurePredictData)) {
    $vs = $w.VendorSpecific
    for ($o = 2; $o + 11 -lt 362; $o += 12) {
      $id = $vs[$o]; if ($id -eq 0) { continue }
      $mentah = [BitConverter]::ToUInt32($vs, $o + 5)
      if ($id -eq 5) { $hddRealokasi = [double]$hddRealokasi + $mentah }
      if ($id -eq 197 -or $id -eq 198) { $hddPending = [double]$hddPending + $mentah }
      if ($id -eq 9) { $hddJam = [math]::Max([double]$hddJam, $mentah) }
    }
  }
}
$suhuZona = $null
if ($admin) { $z = @(Get-WmiObject -Namespace root\wmi -Class MSAcpi_ThermalZoneTemperature | ForEach-Object { [math]::Round($_.CurrentTemperature / 10 - 273.15) }); if ($z.Count) { $suhuZona = ($z | Measure-Object -Maximum).Maximum } }

# ---- Beban saat dipindai. Bila SRUM terbaca (Administrator) cukup 1 cuplikan instan, karena beban
# historis sudah ada di SRUM. Tanpa Administrator: sampel 5 detik. ----
$sCpu = @(); $sRam = @(); $sDisk = @(); $sGpu = @(); $procCpu = @{}; $procRam = @{}
$inti = [math]::Max(1, [int]$cs.NumberOfLogicalProcessors)
$putaran = 1; if ($srumStatus -ne 'ok') { $putaran = 5; Write-Host 'Mengukur beban 5 detik...' }
for ($i = 0; $i -lt $putaran; $i++) {
  $sCpu += (Get-WmiObject Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'").PercentProcessorTime
  $o = Get-WmiObject Win32_OperatingSystem
  $sRam += [math]::Round(100 * ($o.TotalVisibleMemorySize - $o.FreePhysicalMemory) / $o.TotalVisibleMemorySize)
  $sDisk += (Get-WmiObject Win32_PerfFormattedData_PerfDisk_PhysicalDisk -Filter "Name='_Total'").PercentDiskTime
  $g = @(Get-WmiObject Win32_PerfFormattedData_GPUPerformanceCounters_GPUEngine | Where-Object { $_.Name -like '*engtype_3D*' } | Measure-Object -Property UtilizationPercentage -Sum).Sum
  if ($null -ne $g) { $sGpu += [math]::Min($g, 100) }
  foreach ($pr in @(Get-WmiObject Win32_PerfFormattedData_PerfProc_Process | Where-Object { $_.Name -notin '_Total', 'Idle' })) {
    $nm = $pr.Name -replace '#\d+$', ''
    $procCpu[$nm] = [double]$procCpu[$nm] + $pr.PercentProcessorTime / $inti
    $procRam[$nm] = [double]$procRam[$nm] + $pr.WorkingSetPrivate / 1MB
  }
  if ($putaran -gt 1) { Start-Sleep -Seconds 1 }
}
function rata($a) { if ($a.Count) { [math]::Round(($a | Measure-Object -Average).Average, 1) } }
$topCpu = @($procCpu.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 5 | ForEach-Object { '{0} {1}%' -f $_.Name, [math]::Round($_.Value / $putaran, 1) })
$topRam = @($procRam.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 5 | ForEach-Object { '{0} {1}MB' -f $_.Name, [math]::Round($_.Value / $putaran) })

# ---- Aplikasi yang sering dipakai (riwayat UserAssist profil yang menjalankan skrip ini) ----
function rot13($t) { -join ($t.ToCharArray() | ForEach-Object { $c = [int]$_
  if ($c -ge 65 -and $c -le 90) { [char](($c - 65 + 13) % 26 + 65) } elseif ($c -ge 97 -and $c -le 122) { [char](($c - 97 + 13) % 26 + 97) } else { $_ } }) }
$apl = @{}
foreach ($g in @(Get-ChildItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\UserAssist')) {
  $k = Get-Item (Join-Path $g.PSPath 'Count')
  foreach ($n in $k.GetValueNames()) {
    $b = $k.GetValue($n)
    if ($b -is [byte[]] -and $b.Length -ge 68) {
      $nama = (rot13 $n) -replace '^.*[\\!]', ''
      if ($nama -notmatch '^UEME_' -and ($nama -match '\.(exe|lnk)$' -or $nama -match '^[\w.]+_\w+$')) {
        $e = $apl[$nama]; if (-not $e) { $e = @{ n = 0; ms = 0 }; $apl[$nama] = $e }
        $e.n += [BitConverter]::ToUInt32($b, 4); $e.ms += [BitConverter]::ToUInt32($b, 12)
      }
    }
  }
}
$aplSering = @($apl.GetEnumerator() | Where-Object { $_.Value.ms -gt 0 } | Sort-Object { $_.Value.ms } -Descending | Select-Object -First 8 |
  ForEach-Object { '{0} {1} jam, {2}x' -f $_.Name, [math]::Round($_.Value.ms / 3600000, 1), $_.Value.n })
$boot30 = hitung @{LogName='System'; ProviderName='Microsoft-Windows-Kernel-General'; Id=12; StartTime=$sejak}
$mac = ''; if ($net.Count) { $mac = $net[0].MACAddress }
$uuid = (wmi Win32_ComputerSystemProduct).UUID


$d = @{
  jam_nyala_minggu = $jam
  disk_smart = ($smart -join '; '); ssd_sehat_persen = (minimal $sehat); disk_jam_nyala = (maksimal $jamDisk)
  disk_suhu_c = (maksimal $suhu); disk_tulis_tb = (maksimal $tulis); disk_error_media = $errMedia
  baterai_sehat_persen = $bat; baterai_siklus = $siklus; bsod_30_hari = $bsod; whea_30_hari = $whea
  disk_event_30_hari = $errDisk; ram_modul = ($modul -join '; '); gpu = ($gpu -join '; ')
  app_crash_30_hari = $appCrash; os_install = $(if ($os.InstallDate) { ("$($os.InstallDate)").Substring(0,8) })
  volume = ($volume -join '; '); inti_cpu = $cpu.NumberOfCores
  beban_cpu_rata = (rata $sCpu); beban_cpu_maks = $(if ($sCpu.Count) { ($sCpu | Measure-Object -Maximum).Maximum })
  beban_ram_persen = (rata $sRam); beban_disk_persen = (rata $sDisk); beban_gpu_persen = (rata $sGpu)
  app_top_cpu = ($topCpu -join '; '); app_top_ram = ($topRam -join '; '); app_sering_dipakai = ($aplSering -join '; ')
  boot_30_hari = $boot30; mac = $mac; uuid = $uuid
  srum_status = $srumStatus; srum_hari_data = $srumHari; srum_sejak = $srumSejak; srum_app_aktif = $srumApp; srum_app_cpu = $srumCpu
  srum_app_disk = $srumDisk; srum_disk_baca_gb_hari = $srumBaca; srum_disk_tulis_gb_hari = $srumTulis; srum_net_gb_hari = $srumNet
  srum_beban_cpu_indeks = $srumIndeks; hdd_sektor_realokasi = $hddRealokasi; hdd_sektor_pending = $hddPending; hdd_jam_nyala = $hddJam; suhu_zona_c = $suhuZona
  hak_admin = $(if ($admin) { 'ya' } else { 'tidak' })
  lab = $lab; nama_komputer = $env:COMPUTERNAME; merek = $cs.Manufacturer; model = $cs.Model
  nomor_seri = $bios.SerialNumber; cpu = "$($cpu.Name)".Trim(); ram_gb = [math]::Round($cs.TotalPhysicalMemory/1GB)
  disk = ($disk -join '; '); sisa_c_gb = [math]::Round($c.FreeSpace/1GB); os = $os.Caption
  tanggal_bios = $(if ($bios.ReleaseDate) { "$($bios.ReleaseDate)".Substring(0,8) })
  jaringan = $(if ($net) { 'ya' } else { 'tidak' })
  monitor = @(wmi Win32_DesktopMonitor).Count; keyboard = @(wmi Win32_Keyboard).Count; mouse = @(wmi Win32_PointingDevice).Count
  perangkat_error = ($bad -join '; '); uptime_jam = [math]::Round(((Get-Date) - $boot).TotalHours); crash_30_hari = $crash
}
$d['srum_semua_app'] = $srumSemua; $d['srum_harian'] = $srumHarian; $d['srum_harian_app'] = $srumHariApp; $d['srum_per_jam'] = $srumPerJam
# Hanya kirim hasil pemindaian ini. Jangan proses ulang CSV dari PC lain.
function Kirim-Hasil($tujuan, $token, $data) {
  [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
  $json = ConvertTo-Json -InputObject $data -Depth 4 -Compress -ErrorAction Stop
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

$waktu = Get-Date
$d['waktu_scan'] = $waktu.ToString('o')
if ($server) {
  Write-Host "PC $($d.nama_komputer), lab $lab. Tujuan $server" -ForegroundColor Cyan
  Write-Host 'Hasil mencakup identitas perangkat dan riwayat aplikasi. Enter untuk menyimpan CSV lokal.'
  $pilihan = Read-Host 'Ketik KIRIM untuk mengunggah hasil ini'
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

# Satu berkas per pemindaian. CSV yang sudah ada tidak ditimpa.
$nmFile = $env:COMPUTERNAME -replace '[^A-Za-z0-9_-]', '_'
try {
  $nama = 'hasil_scan_{0}_{1}.csv' -f $nmFile, $waktu.ToString('yyyyMMdd_HHmmss_fff')
  $tujuan = [IO.Path]::Combine($folder, $nama)
  $kolom = @('waktu_scan', 'lab', 'nama_komputer') + @($d.Keys | Where-Object { $_ -notin 'waktu_scan', 'lab', 'nama_komputer' } | Sort-Object)
  [pscustomobject]$d | Select-Object -Property $kolom |
    Export-Csv -LiteralPath $tujuan -NoTypeInformation -Encoding UTF8 -NoClobber -ErrorAction Stop
  Write-Host "Hasil scan tersimpan di $tujuan" -ForegroundColor Green
} catch {
  Write-Host "Gagal menyimpan hasil scan. $($_.Exception.Message)" -ForegroundColor Red
  Write-Host 'Pastikan folder file BAT bisa ditulisi dan ruang penyimpanan cukup.'
  exit 1
}
exit 0
