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

function Get-CimInstance($Namespace, $Query, $ErrorAction) {
  switch -Regex ($Query) {
    'SMBIOSAssetTag FROM Win32_SystemEnclosure' { return [pscustomobject]@{SMBIOSAssetTag=$script:tag} }
    'IdentifyingNumber FROM Win32_ComputerSystemProduct' { return [pscustomobject]@{IdentifyingNumber=$script:serial} }
    'FROM Win32_ComputerSystem$' { return [pscustomobject]@{Manufacturer='Demo';Model='Test';PCSystemType=1;TotalPhysicalMemory=16GB} }
    'FROM Win32_Processor' { return [pscustomobject]@{Name='Test CPU'} }
    'FROM Win32_OperatingSystem' { return [pscustomobject]@{Caption='Windows';Version='Demo'} }
    'FROM MSFT_PhysicalDisk' { return [pscustomobject]@{MediaType=4;BusType=17;Size=512000000000} }
    default { throw "Unexpected query $Query" }
  }
}
function Read-Host($Prompt) {
  if ($Prompt -like 'Nomor lab*') { return $script:lab }
  if ($Prompt -like 'Masukkan kode internal*' -and $script:answers.Count) { return $script:answers.Dequeue() }
  throw "Unexpected input $Prompt"
}
function Invoke-RestMethod($Uri,$Method,$Headers,$ContentType,$Body,$TimeoutSec,$MaximumRedirection,$ErrorAction) {
  if ($Uri -ne 'https://example.invalid/api/scan') { throw 'Unexpected test destination' }
  if ($script:offline) { throw 'Offline test' }
  if ($Method -eq 'Get') { return [pscustomobject]@{assetGuard=$true} }
  $script:attempts++
  $obj = [Text.Encoding]::UTF8.GetString($Body) | ConvertFrom-Json
  if (($obj.PSObject.Properties.Name -join ',') -cne 'kode_aset,lab,jenis_perangkat,waktu_scan,merek,model,cpu,ram_gb,disk,os') { throw 'Invalid JSON fields' }
  $code = $obj.kode_aset
  if ($owners.ContainsKey($code) -and $owners[$code] -ne $Headers['X-Asset-Receipt']) {
    $err = [Exception]::new('Duplicate')
    $err | Add-Member -NotePropertyName Response -NotePropertyValue ([pscustomobject]@{StatusCode=409})
    throw $err
  }
  if (!$owners.ContainsKey($code)) { $owners[$code] = ('{0:x64}' -f ($owners.Count+1)) }
  $script:writes++
  $script:last = $code
  return [pscustomobject]@{ok=$true;id=[guid]::NewGuid().ToString();receipt=$owners[$code]}
}

function Test-Unit($unit, $serialValue, $expected, $entries=@(), $official='', $labNumber='1') {
  $env:LOCALAPPDATA = Join-Path $root $unit
  $script:serial = $serialValue
  $script:tag = $official
  $script:lab = $labNumber
  $script:answers = [Collections.Queue]::new()
  foreach ($item in $entries) { $script:answers.Enqueue($item) }
  $script:last = $null
  $before = $script:writes
  $messages = @(& $client 6>&1)
  $output = $messages -join ' '
  if ($messages[-1] -ne 0 -or $script:answers.Count -or $output.IndexOf('Ringkasan inventaris') -lt 0 -or
      $output.IndexOf('Ringkasan inventaris') -gt $output.IndexOf('Mengirim otomatis')) {throw "Wrong flow $unit $output"}
  if (!$script:offline -and ($script:last -cne $expected -or $script:writes -ne $before + 1)) { throw "Wrong report $unit $output" }
  $state = Get-Content -LiteralPath (Join-Path $env:LOCALAPPDATA 'LabTrack\aset.json') -Raw | ConvertFrom-Json
  if ($state.kode_aset -cne $expected) { throw "Wrong cache $unit" }
  Write-Output "PASS $unit $expected"
}
try {
  [void][IO.Directory]::CreateDirectory($root)
  [IO.File]::WriteAllText((Join-Path $root 'scan.config.json'), (@{server='https://example.invalid';token='b'*64}|ConvertTo-Json))
  Test-Unit 'valid' '  sn-00_a  ' 'SN-00_A'
  Test-Unit 'valid' '  sn-00_a  ' 'SN-00_A'
  Test-Unit 'empty' '' 'R-JR-01' @('a', 'A B', 'A/01', ('A'*33), '  r-jr-01  ')
  Test-Unit 'empty' '' 'R-JR-01'
  Test-Unit 'generic' 'To Be Filled By O.E.M.' 'R-JR-02' @('R-JR-02') 'No Asset Tag'
  Test-Unit 'invalid' 'BAD/SN' 'R-JR-03' @('R-JR-03')
  Test-Unit 'tag' 'SN-9' 'LAB_01' @() ' lab_01 '
  $folder = Join-Path $root 'official\LabTrack'
  [void][IO.Directory]::CreateDirectory($folder)
  [IO.File]::WriteAllText((Join-Path $folder 'kode_resmi.txt'), ' A2 ')
  Test-Unit 'official' 'SN-9' 'A2' @() 'OEM-99'
  $count = $script:attempts
  Test-Unit 'duplicate' 'sn-00_a' 'R-JR-04' @('SN-00_A', 'R-JR-01', 'R-JR-04') '' '2'
  if ($script:attempts -ne $count+3) { throw 'Wrong conflict handling' }
  Test-Unit 'duplicate' 'sn-00_a' 'R-JR-04'
  Test-Unit 'valid' 'sn-00_a' 'SN-00_A'
  Test-Unit 'length' ('A'*32) ('A'*32)
  $script:offline = $true
  Test-Unit 'csv' '' 'R-JR-05' @('r-jr-05')
  $csv = @(Get-ChildItem -LiteralPath $root -Filter '*.csv')
  if ($csv.Count -ne 1 -or (Import-Csv -LiteralPath $csv[0].FullName).kode_aset -ne 'R-JR-05') {throw 'Wrong CSV'}
  $script:offline = $false
  Test-Unit 'csv' '' 'R-JR-05'
} finally {
  $env:LOCALAPPDATA = $originalLocal
  $env:SELF = $originalSelf
  if ((Split-Path -Parent $root) -eq $env:TEMP.TrimEnd('\') -and (Split-Path -Leaf $root) -like 'LabTrack-test-*') {
    Remove-Item -LiteralPath $root -Recurse -Force
  }
}
