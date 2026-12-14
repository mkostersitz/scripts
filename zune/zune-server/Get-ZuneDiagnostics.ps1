<#
.SYNOPSIS
    Read-only checks for why the Zune software fails to start (e.g. error C00D11CD).
    Changes nothing. Run from an Administrator PowerShell for the Windows feature checks.

.DESCRIPTION
    Reports:
      - Windows edition and build ("N" editions lack the media components Zune needs)
      - Windows Media Player Legacy feature/capability state
      - Media components Zune loads (wmvcore.dll, wmp.dll and others) in System32
      - Zune install, version, and any wmvcore.dll copy from ZuneModdingHelper's Fix Video Sync
      - Zune folder settings and collection database files
      - Recent Zune crashes in the Application event log, with the module that failed
      - Hosts entries for zune.net names
    Saves the report as ZuneDiagnostics.txt in the current folder.
#>
$ErrorActionPreference = 'SilentlyContinue'
$out = [System.Collections.Generic.List[string]]::new()
function Add-Line([string]$s = '') { $out.Add($s); Write-Host $s }
function Add-Section([string]$s) { Add-Line ''; Add-Line "=== $s" }

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
Add-Line "Zune diagnostics  $(Get-Date -Format 'yyyy-MM-dd HH:mm')  (admin: $isAdmin)"

Add-Section 'Windows'
$os = Get-CimInstance Win32_OperatingSystem
$cv = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
Add-Line "$($os.Caption)  version $($cv.DisplayVersion)  build $($cv.CurrentBuild).$($cv.UBR)  $env:PROCESSOR_ARCHITECTURE"
if ($cv.EditionID -match 'N$') { Add-Line "!! '$($cv.EditionID)' is an N edition: it lacks Windows media components unless the Media Feature Pack is installed." }

Add-Section 'Windows Media Player Legacy / media features'
if ($isAdmin) {
    foreach ($f in 'MediaPlayback', 'WindowsMediaPlayer') {
        $st = (Get-WindowsOptionalFeature -Online -FeatureName $f).State
        Add-Line ("feature {0,-20} {1}" -f $f, $(if ($st) { $st } else { 'not present' }))
    }
    Get-WindowsCapability -Online | Where-Object Name -match 'WindowsMediaPlayer|MediaFeaturePack' |
        ForEach-Object { Add-Line ("capability {0,-45} {1}" -f $_.Name, $_.State) }
} else { Add-Line '(skipped: run as Administrator to check Windows features)' }

Add-Section 'Media components in System32'
foreach ($d in 'wmvcore.dll', 'wmp.dll', 'wmasf.dll', 'wmnetmgr.dll', 'wmvdecod.dll', 'wmadmod.dll', 'msmpeg2vdec.dll', 'mfplat.dll', 'mfreadwrite.dll') {
    $p = Join-Path "$env:SystemRoot\System32" $d
    if (Test-Path $p) { $v = (Get-Item $p).VersionInfo.FileVersion; Add-Line ("{0,-16} present  {1}" -f $d, $v) } else { Add-Line ("{0,-16} MISSING" -f $d) }
}

Add-Section 'Zune software'
$zdir = 'C:\Program Files\Zune'
if (Test-Path "$zdir\Zune.exe") {
    Add-Line "Zune.exe version $((Get-Item "$zdir\Zune.exe").VersionInfo.FileVersion)"
    if (Test-Path "$zdir\wmvcore.dll") { Add-Line "Note: $zdir\wmvcore.dll exists (ZuneModdingHelper Fix Video Sync) version $((Get-Item "$zdir\wmvcore.dll").VersionInfo.FileVersion)" }
    $zs = Get-Item "$zdir\ZuneService.dll"; if ($zs) { Add-Line "ZuneService.dll modified $($zs.LastWriteTime)  (changes if ZuneModdingHelper patched it)" }
} else { Add-Line "!! Zune.exe not found in $zdir" }
$zp = Get-Process Zune
Add-Line "Running now: $(if ($zp) { 'yes' } else { 'no' })"
if ($zp) {
    $zp = $zp | Select-Object -First 1
    $cpu1 = $zp.TotalProcessorTime.TotalSeconds; Start-Sleep -Seconds 5; $zp.Refresh()
    $busy = [math]::Round(($zp.TotalProcessorTime.TotalSeconds - $cpu1) / 5 / [Environment]::ProcessorCount * 100, 1)
    Add-Line ("CPU over 5 s: {0}%   memory: {1:N0} MB   threads: {2}   responding: {3}" -f $busy, ($zp.WorkingSet64 / 1MB), $zp.Threads.Count, $zp.Responding)
    $io = Get-CimInstance Win32_Process -Filter "ProcessId=$($zp.Id)"
    Add-Line ("Disk I/O so far: read {0:N0} MB, write {1:N0} MB" -f ($io.ReadTransferCount / 1MB), ($io.WriteTransferCount / 1MB))
    $ids = @($zp.Id) + @(Get-CimInstance Win32_Process -Filter "ParentProcessId=$($zp.Id)" | ForEach-Object ProcessId)
    Get-Process -Id $ids | Where-Object Id -ne $zp.Id | ForEach-Object { Add-Line "Child process: $($_.Name) ($($_.Id))" }
    Get-NetTCPConnection -OwningProcess $ids | Where-Object RemoteAddress -notin '0.0.0.0', '::', '127.0.0.1', '::1' |
        ForEach-Object { Add-Line ("Connection: {0}:{1}  {2}" -f $_.RemoteAddress, $_.RemotePort, $_.State) }
}
foreach ($svc in 'ZuneNetworkSvc', 'ZuneWlanCfgSvc', 'ZuneBusEnum') { $sv = Get-Service $svc; if ($sv) { Add-Line ("service {0,-16} {1}" -f $svc, $sv.Status) } }

Add-Section 'Zune folder settings'
$g = Get-ItemProperty 'HKCU:\Software\Microsoft\Zune\Groveler'
if ($g) { $g.PSObject.Properties | Where-Object Name -notmatch '^PS' | ForEach-Object { Add-Line ("{0,-24} {1}" -f $_.Name, (@($_.Value) -join '; ')) } } else { Add-Line '(no settings yet)' }
Get-ChildItem "$env:LOCALAPPDATA\Microsoft\Zune" -File | ForEach-Object { Add-Line ("data file {0,-40} {1,12:N0} bytes  {2}" -f $_.Name, $_.Length, $_.LastWriteTime) }

Add-Section 'Recent Zune crashes (Application log, last 14 days)'
$since = (Get-Date).AddDays(-14)
$ev = Get-WinEvent -FilterHashtable @{ LogName = 'Application'; StartTime = $since; Id = 1000, 1001, 1026 } -MaxEvents 400 |
    Where-Object { $_.Message -match 'Zune' } | Select-Object -First 6
if ($ev) {
    foreach ($e in $ev) {
        Add-Line "--- $($e.TimeCreated)  event $($e.Id)  $($e.ProviderName)"
        ($e.Message -split "`r?`n" | Where-Object { $_ -match 'Faulting|Exception|module|P[1-9]:|Application:|Description|code' } | Select-Object -First 8) | ForEach-Object { Add-Line "    $($_.Trim())" }
    }
} else { Add-Line '(none found: the error dialog may be handled by Zune itself without a crash event)' }

Add-Section 'Hosts entries for Zune names'
Select-String "$env:SystemRoot\System32\drivers\etc\hosts" -Pattern 'zune|metaservices|windowsmedia' | ForEach-Object { Add-Line $_.Line }

$file = Join-Path (Get-Location) 'ZuneDiagnostics.txt'
$out | Set-Content $file -Encoding utf8
Write-Host "`nSaved to $file" -ForegroundColor Green
