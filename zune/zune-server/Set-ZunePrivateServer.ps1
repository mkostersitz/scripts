<#
.SYNOPSIS
    Points this PC's Zune software at your private ZuneNetApi on HomeServer, and optionally
    blocks the community servers. Run in an elevated (Administrator) PowerShell.

.DESCRIPTION
    -Apply       Adds hosts-file entries sending the zune.net service names and the Microsoft
                 "metaservices" album-info names to HomeServer's Tailscale address. Removes any
                 entries pointing those names elsewhere (such as the community server
                 135.181.88.32 that ZuneModdingHelper's Community Webservices mod adds).
                 The hosts file is backed up first.
    -BlockCommunity
                 Also adds outbound Windows Firewall rules blocking the community servers
                 (zunes.me addresses, resolved now, plus 135.181.88.32).
    -Remove      Removes everything this script added (hosts entries and firewall rules).

    resources.zune.net (device firmware, from zuneupdate.com's hosts file) is left untouched,
    because ZuneNetApi doesn't serve firmware.

    After -Apply it requests the genre list from catalog.zune.net to confirm your server answers.

.EXAMPLE
    .\Set-ZunePrivateServer.ps1 -Apply
.EXAMPLE
    .\Set-ZunePrivateServer.ps1 -Apply -ServerIP 100.x.y.z
    Use HomeServer's Tailscale address (a PC away from home that is on your tailnet).
.EXAMPLE
    .\Set-ZunePrivateServer.ps1 -Apply -BlockCommunity
.EXAMPLE
    .\Set-ZunePrivateServer.ps1 -Remove
#>
[CmdletBinding(DefaultParameterSetName = 'Apply')]
param(
    [Parameter(ParameterSetName = 'Apply')][switch]$Apply,
    [Parameter(ParameterSetName = 'Apply')][switch]$BlockCommunity,
    [Parameter(ParameterSetName = 'Remove')][switch]$Remove,
    # HomeServer's address. Default: ZUNE_LAN_IP from site.env next to this script (not in git).
    # Use the Tailscale address (ZUNE_TAILSCALE_IP) on a PC away from home.
    [string]$ServerIP
)
$ErrorActionPreference = 'Stop'

if (-not $ServerIP) {
    $siteEnv = Join-Path $PSScriptRoot 'site.env'
    if (Test-Path $siteEnv) {
        $line = Get-Content $siteEnv | Where-Object { $_ -match '^\s*ZUNE_LAN_IP\s*=' } | Select-Object -First 1
        if ($line) { $ServerIP = ($line -split '=', 2)[1].Trim().Trim('"', "'") }
    }
    if (-not $ServerIP -and ($Apply)) { throw 'Pass -ServerIP, or copy site.env.example to site.env and set ZUNE_LAN_IP.' }
}

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) { throw 'Run this from an elevated PowerShell (Run as Administrator).' }
if (-not $Apply -and -not $Remove) { Get-Help $PSCommandPath -Detailed; return }

$HostsPath = "$env:SystemRoot\System32\drivers\etc\hosts"
$Begin = '# BEGIN private Zune server (Set-ZunePrivateServer.ps1)'
$End   = '# END private Zune server'
$RulePrefix = 'Zune private - block community'

$names = @(
    # zune.net services (ZuneNetApi; unimplemented ones return 404 from your server)
    'catalog.zune.net', 'image.catalog.zune.net', 'commerce.zune.net', 'inbox.zune.net',
    'login.zune.net', 'mix.zune.net', 'socialapi.zune.net', 'tiles.zune.net', 'tuners.zune.net',
    'comments.zune.net', 'social.zune.net', 'stats.zune.net', 'zune.net', 'www.zune.net',
    # Microsoft metaservices (album info) -> your MetaServices container
    'toc.music.metaservices.microsoft.com', 'info.music.metaservices.microsoft.com',
    'images.metaservices.microsoft.com', 'redir.metaservices.microsoft.com', 'windowsmedia.com',
    # clientconfig.passport.net: on startup Zune's sign-in component downloads ppcrlconfig.bin (its sign-in
    # settings file) over HTTP from this Microsoft name. Redirecting it to HomeServer makes the server
    # serve a copy whose endpoints point at login.zune.net, so sign-in reaches the private login proxy
    # instead of the real login.live.com. Without this, byte-patching the local ppcrlconfig.dll never
    # sticks -- Zune re-downloads the real (login.live.com) config from Microsoft on the next launch.
    'clientconfig.passport.net'
)

$lines = [System.Collections.Generic.List[string]](Get-Content $HostsPath)
Copy-Item $HostsPath "$HostsPath.zune-backup-$(Get-Date -Format yyyyMMdd-HHmmss)"

# Drop our previous block and any other entry for these names (e.g. the community server's)
$out = [System.Collections.Generic.List[string]]::new(); $inBlock = $false; $dropped = @()
foreach ($l in $lines) {
    if ($l -eq $Begin) { $inBlock = $true; continue }
    if ($l -eq $End) { $inBlock = $false; continue }
    if ($inBlock) { continue }
    $fields = ($l -replace '#.*$', '').Trim() -split '\s+'
    if ($fields.Count -ge 2 -and ($fields[1..($fields.Count - 1)] | Where-Object { $names -contains $_ })) { $dropped += $l; continue }
    $out.Add($l)
}
if ($dropped) { Write-Host "Removed existing entries:"; $dropped | ForEach-Object { Write-Host "  $_" -ForegroundColor Yellow } }

if ($Apply) {
    $out.Add($Begin)
    foreach ($n in $names) { $out.Add("$ServerIP $n") }
    $out.Add($End)
}
Set-Content -Path $HostsPath -Value $out -Encoding ascii
ipconfig /flushdns | Out-Null
Write-Host ($(if ($Apply) { "Hosts file now sends $($names.Count) Zune names to $ServerIP." } else { 'Hosts entries removed.' })) -ForegroundColor Green

Get-NetFirewallRule -DisplayName "$RulePrefix*" -ErrorAction SilentlyContinue | Remove-NetFirewallRule
if ($Apply -and $BlockCommunity) {
    $ips = [System.Collections.Generic.HashSet[string]]::new()
    [void]$ips.Add('135.181.88.32')
    foreach ($h in 'zunes.me', 'www.zunes.me', 'catalog.zunes.me', 'image.catalog.zunes.me', 'commerce.zunes.me', 'login.zunes.me',
                   'socialapi.zunes.me', 'mix.zunes.me', 'metaservices.zunes.me', 'resources.zunes.me', 'stat.zunes.me', 'tuners.zunes.me') {
        try { Resolve-DnsName $h -Type A -DnsOnly -ErrorAction Stop | Where-Object IPAddress | ForEach-Object { [void]$ips.Add($_.IPAddress) } } catch {}
    }
    New-NetFirewallRule -DisplayName "$RulePrefix servers" -Direction Outbound -Action Block -RemoteAddress @($ips) -Profile Any `
        -Description 'Blocks the community Zune servers (zunes.me). Added by Set-ZunePrivateServer.ps1; remove with -Remove.' | Out-Null
    Write-Host "Firewall now blocks outbound traffic to: $($ips -join ', ')" -ForegroundColor Green
    Write-Host 'Re-run with -BlockCommunity occasionally: zunes.me addresses can change.'
}
if ($Remove) { Write-Host 'Firewall rules removed.' -ForegroundColor Green }

if ($Apply) {
    # Confirm the Zune catalog now comes from your server
    try {
        $r = Invoke-WebRequest -Uri 'http://catalog.zune.net/v3.2/en-US/music/genre/' -UseBasicParsing -TimeoutSec 15
        if ($r.Content -match '<a:title>Rock</a:title>') { Write-Host 'Check passed: catalog.zune.net is answered by your private server.' -ForegroundColor Green }
        else { Write-Warning "catalog.zune.net answered, but not with Zune data. Is something else on port 80 of $ServerIP?" }
    } catch {
        Write-Warning "Couldn't reach catalog.zune.net at $ServerIP ($($_.Exception.Message)). Is HomeServer up, and Traefik listening on that address?"
    }
}
