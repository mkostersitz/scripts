<#
.SYNOPSIS
    Stops the Zune software from scanning cloud folders (OneDrive, iCloud...) by pointing it at local folders.

.DESCRIPTION
    On first launch the Zune software builds its collection from the folders listed under
    HKCU\Software\Microsoft\Zune\Groveler. By default it copies them from the Windows Music, Videos
    and Pictures libraries on every start. When those include OneDrive or iCloud folders with
    online-only files, the scan makes the cloud app download everything (Zune sits on its splash
    screen), or fails when syncing is paused.

    This script:
      1. Closes the Zune software.
      2. Backs up the Groveler settings to a .reg file in -Root (your Desktop may be in OneDrive).
      3. Turns off Zune's Windows-library syncing (LibrarySync = -1), then replaces every watched
         folder and save folder in OneDrive, iCloud, Dropbox, Google Drive or Box with a local folder
         under -Root (Music, Videos, Pictures, Podcasts), creating them. Your Windows libraries
         themselves are not changed.
      4. With -ResetCollection, renames Zune's collection database files (*.zmdb) to *.bak, so Zune
         rebuilds its collection from the new folders and forgets the OneDrive tracks. Nothing is deleted.

    Run as your normal user (these are per-user settings). Pause OneDrive first.

.PARAMETER Root
    Local folder for Zune's media. Default: %USERPROFILE%\Zune Media

.PARAMETER ResetCollection
    Make Zune rebuild its collection from scratch (recommended when it already started on OneDrive).

.EXAMPLE
    .\Set-ZuneMediaFolders.ps1 -ResetCollection
.EXAMPLE
    .\Set-ZuneMediaFolders.ps1 -Root D:\Music\Zune -ResetCollection
#>
[CmdletBinding()]
param(
    [string]$Root = (Join-Path $env:USERPROFILE 'Zune Media'),
    [switch]$ResetCollection,
    # For testing against a copy of the settings; leave as is.
    [string]$RegistryKey = 'HKCU\Software\Microsoft\Zune\Groveler'
)
$ErrorActionPreference = 'Stop'
$key = 'Registry::' + ($RegistryKey -replace '^HKCU\\', 'HKEY_CURRENT_USER\')

# Cloud-synced folders whose files may be online-only: OneDrive, iCloud, Dropbox, Google Drive, Box
$cloudRoots = @($env:OneDrive, $env:OneDriveConsumer, $env:OneDriveCommercial) | Where-Object { $_ } | Sort-Object -Unique
function Test-InOneDrive([string]$p) {
    if (-not $p) { return $false }
    foreach ($o in $cloudRoots) { if ($p.TrimEnd('\').StartsWith($o.TrimEnd('\'), [StringComparison]::OrdinalIgnoreCase)) { return $true } }
    $p -match '\\(OneDrive( - [^\\]+)?|iCloud ?Photos|iCloud ?Drive|iCloudDrive|Dropbox|Google ?Drive|My Drive|Box)(\\|$)'
}
if (Test-InOneDrive $Root) { throw "-Root '$Root' is inside OneDrive. Pick a local folder." }
if (-not (Test-Path $key)) { throw "No Zune settings found at $key. Has the Zune software been started once on this account?" }

# 1. Close Zune
$zune = Get-Process -Name Zune -ErrorAction SilentlyContinue
if ($zune) { $zune | Stop-Process -Force; Start-Sleep -Seconds 2; Write-Host 'Closed the Zune software.' }

# 2. Back up settings
New-Item -ItemType Directory -Force -Path $Root | Out-Null
$backup = Join-Path $Root "Zune-Groveler-backup-$(Get-Date -Format yyyyMMdd-HHmmss).reg"
reg export $RegistryKey $backup /y | Out-Null
Write-Host "Backed up Zune folder settings to $backup"

# 3a. Stop Zune from copying the Windows Music/Videos/Pictures library folders back in on every start
#     (Zune source: UsingWin7Libraries => LibrarySync != -1; -1 = DoNotIntegrate)
Set-ItemProperty -Path $key -Name LibrarySync -Value -1 -Type DWord
Write-Host '  LibrarySync             -1 (Zune no longer follows the Windows libraries)'

# 3b. Replace cloud folders with local ones
$local = @{ Audio = 'Music'; Video = 'Videos'; Photo = 'Pictures'; Podcast = 'Podcasts' }
foreach ($kind in $local.Keys) {
    $dir = Join-Path $Root $local[$kind]
    New-Item -ItemType Directory -Force -Path $dir | Out-Null

    $mName = "Monitored${kind}Folders"
    $current = @((Get-ItemProperty $key -ErrorAction SilentlyContinue).$mName | Where-Object { $_ })
    $kept = @($current | Where-Object { -not (Test-InOneDrive $_) })
    $removed = @($current | Where-Object { Test-InOneDrive $_ })
    $new = @($kept)
    if ($removed -or ($kind -eq 'Audio' -and -not $kept)) { $new += $dir }
    $new = @($new | Sort-Object -Unique)
    Set-ItemProperty -Path $key -Name $mName -Value ([string[]]$new) -Type MultiString
    foreach ($r in $removed) { Write-Host "  Stopped watching: $r" -ForegroundColor Yellow }
    Write-Host ("  {0,-23} {1}" -f $mName, ($(if ($new) { $new -join '; ' } else { '(none)' })))

    $sName = if ($kind -eq 'Audio') { 'RipDirectory' } else { "${kind}MediaFolder" }
    $save = (Get-ItemProperty $key -ErrorAction SilentlyContinue).$sName
    if (-not $save -or (Test-InOneDrive $save)) {
        Set-ItemProperty -Path $key -Name $sName -Value $dir -Type String
        Write-Host ("  {0,-23} {1}" -f $sName, $dir)
    }
}

# 4. Optional: make Zune rebuild its collection
if ($ResetCollection) {
    $dbDir = Join-Path $env:LOCALAPPDATA 'Microsoft\Zune'
    $dbs = @(Get-ChildItem $dbDir -Filter *.zmdb -ErrorAction SilentlyContinue)
    foreach ($db in $dbs) { Rename-Item $db.FullName "$($db.Name).bak" -Force; Write-Host "  Set aside collection database: $($db.Name) -> $($db.Name).bak" }
    if (-not $dbs) { Write-Host '  No collection database found yet; Zune will build a fresh one.' }
}

Write-Host "`nDone. Put the music you want in Zune into: $(Join-Path $Root 'Music')" -ForegroundColor Green
Write-Host 'Then start the Zune software. You can resume OneDrive once Zune is past the splash screen.'
