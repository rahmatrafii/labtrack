# Uji hanya memakai profil sementara, perangkat simulasi dan HTTP tiruan.
$ErrorActionPreference = 'Stop'
$path = Join-Path $PSScriptRoot '..\SCAN_MATI_Lab.bat'
$text = [IO.File]::ReadAllText($path)
$tokens = $null; $errors = $null
$null = [Management.Automation.Language.Parser]::ParseInput($text, [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw $errors[0].Message }
if ($text -match 'Stop-Service|Start-Service|UserAssist|SRUDB|Win32_Network|Win32_DesktopMonitor|Win32_Keyboard|Win32_PointingDevice|Win32_Perf|Get-WinEvent|\.UUID|RunAs') { throw 'Unexpected collection or elevation' }
$client = [scriptblock]::Create(($text -replace '\bexit ([01])','return $1'))
$root = Join-Path $env:TEMP ('LabTrack-test-' + [IO.Path]::GetRandomFileName())
$originalLocal = $env:LOCALAPPDATA
$originalSelf = $env:SELF
$env:SELF = Join-Path $root 'SCAN_MATI_Lab.bat'
$owners = @{}
$script:writes = 0
$script:attempts = 0
$script:offline = $false
$script:requests = 0
$script:payloads = @()
$script:rejectNext = $false

function Get-CimInstance($Namespace, $Query, $ErrorAction) {
  switch -Regex ($Query) {
    'SMBIOSAssetTag FROM Win32_SystemEnclosure' { return [pscustomobject]@{SMBIOSAssetTag=$script:tag} }
    'IdentifyingNumber FROM Win32_ComputerSystemProduct' { return [pscustomobject]@{IdentifyingNumber=$script:serial} }
    'FROM Win32_ComputerSystem$' {
      if ($script:blockWrite) {
        # Sampai tahap ini kode sudah dipilih, tetapi file belum ditulis.
        [void][IO.Directory]::CreateDirectory((Join-Path $env:LOCALAPPDATA 'LabTrack\aset.pending.json'))
      }
      return [pscustomobject]@{Manufacturer='Demo';Model='Test';PCSystemType=1;TotalPhysicalMemory=16GB}
    }
    'FROM Win32_Processor' { return [pscustomobject]@{Name='Test CPU'} }
    'FROM Win32_OperatingSystem' { return [pscustomobject]@{Caption='Windows';Version='Demo'} }
    'FROM MSFT_PhysicalDisk' { return [pscustomobject]@{MediaType=4;BusType=17;Size=512000000000} }
    default { throw "Unexpected query $Query" }
  }
}
function Read-Host($Prompt) {
  if ($Prompt -like 'Nomor lab*') { return $script:lab }
  if (($Prompt -like '1 = masukkan kode lama*' -or $Prompt -like 'Kode dari label*') -and $script:answers.Count) { return $script:answers.Dequeue() }
  throw "Unexpected input $Prompt"
}
function Invoke-RestMethod($Uri,$Method,$Headers,$ContentType,$Body,$TimeoutSec,$MaximumRedirection,$ErrorAction) {
  $script:requests++
  if ($Uri -ne 'https://example.invalid/api/scan') { throw 'Unexpected test destination' }
  if ($script:offline) { throw 'Offline test' }
  if ($Method -eq 'Get') { return [pscustomobject]@{assetGuard=$true} }
  $script:attempts++
  $obj = [Text.Encoding]::UTF8.GetString($Body) | ConvertFrom-Json
  if (($obj.PSObject.Properties.Name -join ',') -cne 'kode_aset,lab,jenis_perangkat,waktu_scan,merek,model,cpu,ram_gb,disk,os') { throw 'Invalid JSON fields' }
  $code = $obj.kode_aset
  $script:payloads += $obj
  $folder = Join-Path $env:LOCALAPPDATA 'LabTrack'
  $saved = Join-Path $folder 'aset.json'
  if (![IO.File]::Exists($saved)) { $saved = Join-Path $folder 'aset.pending.json' }
  $savedCode = ([IO.File]::ReadAllText($saved) | ConvertFrom-Json).kode_aset
  if ($savedCode.Trim().ToUpperInvariant() -cne $code) { throw 'Code not persisted before request' }
  if ($script:rejectNext -or ($owners.ContainsKey($code) -and $owners[$code] -ne $Headers['X-Asset-Receipt'])) {
    $script:rejectNext = $false
    $err = [Exception]::new('Duplicate')
    $err | Add-Member -NotePropertyName Response -NotePropertyValue ([pscustomobject]@{StatusCode=409})
    throw $err
  }
  if (!$owners.ContainsKey($code)) { $owners[$code] = ('{0:x64}' -f ($owners.Count+1)) }
  $script:writes++
  $script:last = $code
  return [pscustomobject]@{ok=$true;id=[guid]::NewGuid().ToString();receipt=$owners[$code]}
}

function Test-Unit($unit, $serialValue, $expected, $entries=@(), $official='', $labNumber='1', $failure='') {
  $env:LOCALAPPDATA = Join-Path $root $unit
  $script:serial = $serialValue
  $script:tag = $official
  $script:lab = $labNumber
  $script:answers = [Collections.Queue]::new()
  foreach ($item in $entries) { $script:answers.Enqueue($item) }
  $script:last = $null
  $before = $script:writes
  $requestsBefore = $script:requests
  $messages = @(& $client 6>&1)
  $output = $messages -join ' '
  if ($script:answers.Count) { throw "Unused answers $unit $output" }
  if ($failure) {
    if ($messages[-1] -ne 1 -or $output -notlike "*$failure*" -or $script:writes -ne $before) { throw "Expected stop $unit $output" }
    if ($failure -ne 'sudah terdaftar' -and $script:requests -ne $requestsBefore) { throw 'Network called before local validation' }
    Write-Output "PASS stopped $unit ($failure)"
    return
  }
  if ($messages[-1] -ne 0 -or $output.IndexOf('Ringkasan inventaris') -lt 0 -or
      $output.IndexOf('Ringkasan inventaris') -gt $output.IndexOf('Mengirim otomatis')) {throw "Wrong flow $unit $output"}
  $dir = Join-Path $env:LOCALAPPDATA 'LabTrack'
  $file = if ($script:offline) { 'aset.pending.json' } else { 'aset.json' }
  $state = [IO.File]::ReadAllText((Join-Path $dir $file)) | ConvertFrom-Json
  if ($expected -eq '<random>') {
    if ($state.kode_aset -cnotmatch '^R-[0-9A-F]{12}$') {throw "Wrong random code $unit $output"}
    $expected = $state.kode_aset
  }
  if ($state.kode_aset -cne $expected) { throw "Wrong cache $unit $output" }
  if (!$script:offline) {
    if ($script:last -cne $expected -or $script:writes -ne $before + 1) { throw "Wrong report $unit $output" }
    if ([IO.File]::Exists((Join-Path $dir 'aset.pending.json'))) {throw 'Pending code still present'}
    if (![IO.File]::Exists((Join-Path $dir 'bukti.pemulihan.json'))) {throw "No recovery backup $output"}
  }
  $script:code = $state.kode_aset
  Write-Output "PASS $unit $expected"
}

try {
  [void][IO.Directory]::CreateDirectory($root)
  [IO.File]::WriteAllText((Join-Path $root 'scan.config.json'), (@{server='https://example.invalid';token='b'*64}|ConvertTo-Json))
  Test-Unit 'valid' '  sn-00_a  ' 'SN-00_A' @('2')
  Test-Unit 'valid' 'CHANGED' 'SN-00_A' @() 'NEW-TAG'
  Test-Unit 'tag' 'SN-9' 'LAB_01' @('2') ' lab_01 '
  $folder = Join-Path $root 'official\LabTrack'
  [void][IO.Directory]::CreateDirectory($folder)
  [IO.File]::WriteAllText((Join-Path $folder 'kode_resmi.txt'), ' A2 ')
  Test-Unit 'official' 'SN-9' 'A2' @('2') 'OEM-99'
  [IO.File]::WriteAllText((Join-Path $folder 'kode_resmi.txt'), 'CHANGED')
  Test-Unit 'official' 'SN-10' 'A2'
  Test-Unit 'length' ('a'*32) ('A'*32) @('2')
  foreach ($case in @(
      @{unit='empty'; sn=''}, @{unit='generic'; sn='To Be Filled By O.E.M.'},
      @{unit='zeros'; sn='00000000'}, @{unit='invalid'; sn='BAD/SN'},
      @{unit='long'; sn=('A'*33)}, @{unit='short'; sn='Z'})) {
    Test-Unit $case.unit $case.sn '<random>' @('2') 'No Asset Tag'
    Test-Unit $case.unit 'DIFFERENT' $script:code
  }
  $count = $script:attempts
  Test-Unit 'duplicate' 'sn-00_a' '<random>' @('2') '' '2'
  if ($script:attempts -ne $count+2) { throw 'Wrong conflict handling' }
  $duplicate = $script:code
  $initial = $script:payloads[-2] | Select-Object -Property * -ExcludeProperty kode_aset | ConvertTo-Json
  $retry = $script:payloads[-1] | Select-Object -Property * -ExcludeProperty kode_aset | ConvertTo-Json
  if ($initial -cne $retry) {throw 'Retry changed other report fields'}
  Test-Unit 'duplicate' 'sn-00_a' $duplicate
  Test-Unit 'valid' 'sn-00_a' 'SN-00_A'
  $script:rejectNext = $true
  Test-Unit 'random-collision' '' '<random>' @('2')
  if ($script:payloads[-1].kode_aset -eq $script:payloads[-2].kode_aset) {throw 'Random collision not retried'}
  Test-Unit 'random-collision' '' $script:code

  # Simulasi hilangnya file kode, dengan dan tanpa bukti asli.
  $oldPath = Join-Path $root 'duplicate\LabTrack\aset.json'
  [IO.File]::Delete($oldPath)
  Test-Unit 'duplicate' '' '' @('1','WRONG-01') '' '1' 'tidak cocok'
  Test-Unit 'duplicate' '' $duplicate @('1','X','A B','A/01',('A'*33),('  '+$duplicate.ToLowerInvariant()+'  '))
  Test-Unit 'duplicate' '' $duplicate
  Test-Unit 'recover' 'IGNORED' 'R-JR-01' @('1',' r-jr-01 ')
  Test-Unit 'recover' 'IGNORED' 'R-JR-01'
  Test-Unit 'unproven' '' '' @('1','SN-00_A') '' '1' 'sudah terdaftar'
  Test-Unit 'unproven' '' 'PREVIOUS-02' @('1','previous-02')
  Test-Unit 'official-conflict' 'NOT-USED' '' @('2') 'LAB_01' '1' 'sudah terdaftar'
  Test-Unit 'valid' 'sn-00_a' 'SN-00_A'
  $owners[$duplicate] = 'f'*64
  Test-Unit 'duplicate' 'ANY' '' @() '' '1' 'sudah terdaftar'

  # I/O gagal sebelum pengiriman. Simulasikan path yang tidak bisa dibuat.
  $script:blockWrite = $true
  Test-Unit 'write-failure' '' '' @('2') '' '1' 'Gagal menyimpan kode aset'
  $script:blockWrite = $false
  $broken = Join-Path $root 'blocked\LabTrack'
  [void][IO.Directory]::CreateDirectory((Split-Path -Parent $broken))
  [IO.File]::WriteAllText($broken,'test')
  Test-Unit 'blocked' '' '' @() '' '1' 'Scan dihentikan'
  $broken = Join-Path $root 'broken\LabTrack'
  [void][IO.Directory]::CreateDirectory($broken)
  [IO.File]::WriteAllText((Join-Path $broken 'aset.json'), '{"kode_aset":"bad code"}')
  Test-Unit 'broken' '' '' @() '' '1' 'tidak valid'

  $script:offline = $true
  Test-Unit 'csv' '' '<random>' @('2')
  $offlineCode = $script:code
  $csv = @(Get-ChildItem -LiteralPath $root -Filter '*.csv')
  if ($csv.Count -ne 1 -or (Import-Csv -LiteralPath $csv[0].FullName).kode_aset -ne $offlineCode) {throw 'Wrong CSV'}
  $script:offline = $false
  Test-Unit 'csv' '' $offlineCode
  Test-Unit 'csv' '' $offlineCode

} finally {
  $env:LOCALAPPDATA = $originalLocal
  $env:SELF = $originalSelf
  if ((Split-Path -Parent $root) -eq $env:TEMP.TrimEnd('\') -and (Split-Path -Leaf $root) -like 'LabTrack-test-*') {
    Remove-Item -LiteralPath $root -Recurse -Force
  }
}
