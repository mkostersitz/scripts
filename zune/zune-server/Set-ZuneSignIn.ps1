<#
.SYNOPSIS
    Points the Zune software's sign-in at your HomeServer, which passes it through to Microsoft.

.DESCRIPTION
    Run in an elevated (Run as administrator) PowerShell, as the Windows user who uses Zune.

    -Apply (default)
      1. Closes Zune.
      2. Trusts the HomeServer private certificate authority (Local Machine > Trusted Root).
         It is name-constrained to zune.net: Windows will not accept it for any other site.
      3. Edits Zune's own sign-in settings file, ppcrlconfig.dll, in
         %ProgramData%\Microsoft\IdentityCRL\production and %APPDATA%\Microsoft\IdentityCRL\production:
         every "login.live.com" becomes "login.zune.net" (same length). The originals are kept as
         ppcrlconfig.dll.zune-original. Windows' own Microsoft-account sign-in uses a different
         file (wlidsvcconfig.xml) and is not touched.
      4. Checks that login.zune.net points at HomeServer and answers over HTTPS.
    -Remove   Restores the original settings files and removes the certificate authority.
    -Status   Shows what is currently in place, changes nothing.

    Your password goes from Zune to HomeServer over HTTPS and from there to Microsoft over HTTPS.
    HomeServer does not log or store it; it logs only Microsoft's error codes.

.NOTES
    login.zune.net must already point at HomeServer (Set-ZunePrivateServer.ps1 -Apply does that).
#>
[CmdletBinding(DefaultParameterSetName = 'Apply')]
param(
    [Parameter(ParameterSetName = 'Apply')][switch]$Apply,
    [Parameter(ParameterSetName = 'Remove')][switch]$Remove,
    [Parameter(ParameterSetName = 'Status')][switch]$Status
)
$ErrorActionPreference = 'Stop'

# Public certificate of the HomeServer private CA (created by make-certs.sh on 2026-12-11).
$CaThumbprint = '78997805A6BD6271A9E8253CBA1BE0292D11D194'
$CaPem = @'
-----BEGIN CERTIFICATE-----
MIIEkDCCAvigAwIBAgIUAeHOhvZNkF0hbqPBNyZdbgROMxswDQYJKoZIhvcNAQEL
BQAwSjEzMDEGA1UEAwwqWnVuZSBIb21lU2VydmVyIHByaXZhdGUgQ0EgKHp1bmUu
bmV0IG9ubHkpMRMwEQYDVQQKDApIb21lU2VydmVyMB4XDTI2MTIxMTE1MTU0MVoX
DTM2MTIwODE1MTU0MVowSjEzMDEGA1UEAwwqWnVuZSBIb21lU2VydmVyIHByaXZh
dGUgQ0EgKHp1bmUubmV0IG9ubHkpMRMwEQYDVQQKDApIb21lU2VydmVyMIIBojAN
BgkqhkiG9w0BAQEFAAOCAY8AMIIBigKCAYEA7sfrDykbSiDjdfcayLA6d85I+tK2
m9y0e9fdceQqKFaOgT7d3pjEdtC3keMhx1ju38aFFJ4NwUh49o/t7B6VCZlecK4E
PfXB7xtH2jTaGIXwW89/fQaJyUCM3bvcFIUxDdyi6E/kbFlBjtkk/eaPb40XQsMN
cjyMujLR8hPLquduZOFOUoGn0ymkNcYCfj+aAILSxvEkbvV/fbQutr31LYCzD7BB
imBvbjjWKEGBRN/7aOghDz2fqrF19vdPHjtFyvWmOAQk7RPuiyl2t3qVqPGtEHHu
9XvDLNGvaQAzE7tr4qTD+HOgRvqReH1m/4tghx1FEfhbSY/CZWAfUBybl/GVgEaV
umUhwJafuE4hqGpdvNtchlRaNUr6Sabo24PcYLazDT03aefRVS/2V00D9HSB9UpB
B5XwtsoEP1MPyZkZtzuuJSUT1X9MDcpF5kox54tufBvGerzDmPnySDZ8XErR0ds0
TJo1Lx77kPlhmYMloJmhBdIsvGmxMKRmQcOHAgMBAAGjbjBsMBIGA1UdEwEB/wQI
MAYBAf8CAQAwDgYDVR0PAQH/BAQDAgEGMB0GA1UdDgQWBBSJfyKsfVkxBV2gPZab
PEi/YKtU4jAnBgNVHR4BAf8EHTAboBkwCoIIenVuZS5uZXQwC4IJLnp1bmUubmV0
MA0GCSqGSIb3DQEBCwUAA4IBgQB1HPbsa5JCsrJIbW+Vioyui7bN0ddnPxm4vXJR
/9fqBVQEY7/6x0VT9jlmRtX1jrNXCG/I5Ij27089SHJ6YGEBtxL99d+4JnoPYbes
RLlQo4keqJstEqi+9B/0po8zD7xnBcZ44BGOei08/LsOj1pjgPnv0rVBRpAH+Rd1
K3+SeHJhgiaaVd/eGq6TJ1+MH/Lea+gXWQjKLWTzBJ7uScQxfo2h80rby5cT7DN+
uHxKg7q0TW7skRG3ZMY+GdJe0USV4wkCrMwviasDU77G3JXr/4zdClVG1l1E/XOA
5mntW+E4oMueknwI7s2bwnlCM2j7y4g+HK9xnvez6bf8z2ejRWpAP+/fPY+MxwQh
O6cg8z69QOlfE58NrfExvx4y0+ytThfS/wxsLwQQNRbudviXKbIigPS5mIGCxUlA
7XwwyVWEZLQrR/tv4gkltko2Ua7AWHKOFvOuOKdRtvPERwua8BaGtdzXwzqrXrAT
e8/9e9xfSaOsBknBtNyxq5GX7xY=
-----END CERTIFICATE-----
'@

$ConfigFiles = @(
    "$env:ProgramData\Microsoft\IdentityCRL\production\ppcrlconfig.dll",
    "$env:APPDATA\Microsoft\IdentityCRL\production\ppcrlconfig.dll"
)
$From = [Text.Encoding]::ASCII.GetBytes('login.live.com')
$To   = [Text.Encoding]::ASCII.GetBytes('login.zune.net')

function Find-Bytes([byte[]]$Data, [byte[]]$Pattern) {
    $hits = [Collections.Generic.List[int]]::new()
    for ($i = 0; $i -le $Data.Length - $Pattern.Length; $i++) {
        if ($Data[$i] -ne $Pattern[0]) { continue }
        $ok = $true
        for ($j = 1; $j -lt $Pattern.Length; $j++) { if ($Data[$i + $j] -ne $Pattern[$j]) { $ok = $false; break } }
        if ($ok) { $hits.Add($i) }
    }
    , $hits
}

function Show-State {
    $ca = Get-ChildItem Cert:\LocalMachine\Root | Where-Object Thumbprint -eq $CaThumbprint
    Write-Host ("Certificate authority trusted: " + $(if ($ca) { 'yes' } else { 'no' }))
    foreach ($f in $ConfigFiles) {
        if (-not (Test-Path $f)) { Write-Host "  $f : missing"; continue }
        $d = [IO.File]::ReadAllBytes($f)
        $live = (Find-Bytes $d $From).Count; $zune = (Find-Bytes $d $To).Count
        $state = if ($live -eq 0 -and $zune -gt 0) { 'points at HomeServer' } elseif ($zune -eq 0) { 'original (Microsoft)' } else { 'partly edited' }
        Write-Host "  $f : $state ($zune x login.zune.net, $live x login.live.com)"
    }
    try {
        $ip = [Net.Dns]::GetHostAddresses('login.zune.net') | Select-Object -First 1
        Write-Host "login.zune.net resolves to $ip"
    } catch { Write-Host 'login.zune.net does not resolve' }
}

if ($Status) { Show-State; return }

$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $admin) { throw 'Run this in an elevated PowerShell (Run as administrator).' }

$zune = Get-Process Zune -ErrorAction SilentlyContinue
if ($zune) {
    Write-Host 'Closing Zune...'
    $zune | ForEach-Object { $_.CloseMainWindow() | Out-Null }
    Start-Sleep 3
    Get-Process Zune -ErrorAction SilentlyContinue | Stop-Process -Force
}

if ($Remove) {
    foreach ($f in $ConfigFiles) {
        $orig = "$f.zune-original"
        if (Test-Path $orig) { Copy-Item $orig $f -Force; Remove-Item $orig; Write-Host "Restored $f" -ForegroundColor Green }
    }
    Get-ChildItem Cert:\LocalMachine\Root | Where-Object Thumbprint -eq $CaThumbprint | Remove-Item
    Write-Host 'Removed the HomeServer certificate authority.' -ForegroundColor Green
    Show-State
    return
}

# 1. Trust the CA
$tmp = Join-Path $env:TEMP 'zune-root-ca.crt'
Set-Content -Path $tmp -Value $CaPem -Encoding ascii
$cert = [Security.Cryptography.X509Certificates.X509Certificate2]::new($tmp)
if ($cert.Thumbprint -ne $CaThumbprint) { throw "Embedded certificate has thumbprint $($cert.Thumbprint), expected $CaThumbprint. Not installing." }
if (-not (Get-ChildItem Cert:\LocalMachine\Root | Where-Object Thumbprint -eq $CaThumbprint)) {
    Import-Certificate -FilePath $tmp -CertStoreLocation Cert:\LocalMachine\Root | Out-Null
    Write-Host 'Trusted the HomeServer certificate authority (zune.net names only).' -ForegroundColor Green
} else { Write-Host 'HomeServer certificate authority already trusted.' }
Remove-Item $tmp

# 2. Point Zune's sign-in settings at login.zune.net
$edited = 0
foreach ($f in $ConfigFiles) {
    if (-not (Test-Path $f)) { Write-Warning "$f not found (start Zune once, close it, and run this again)."; continue }
    $data = [IO.File]::ReadAllBytes($f)
    $hits = Find-Bytes $data $From
    if ($hits.Count -eq 0) {
        if ((Find-Bytes $data $To).Count -gt 0) { Write-Host "$f already points at HomeServer." ; $edited++ }
        else { Write-Warning "$f has no login.live.com entries; left unchanged." }
        continue
    }
    if (-not (Test-Path "$f.zune-original")) { Copy-Item $f "$f.zune-original" }
    foreach ($h in $hits) { [Array]::Copy($To, 0, $data, $h, $To.Length) }
    [IO.File]::WriteAllBytes($f, $data)
    Write-Host "Edited $f ($($hits.Count) addresses now login.zune.net)." -ForegroundColor Green
    $edited++
}
if ($edited -eq 0) { Write-Warning 'No settings file was edited.' }

# 3. Check the server
try {
    $ip = [Net.Dns]::GetHostAddresses('login.zune.net') | Select-Object -First 1
    Write-Host "login.zune.net resolves to $ip"
    $r = Invoke-WebRequest -Uri 'https://login.zune.net/' -UseBasicParsing -TimeoutSec 15
    Write-Host "Check passed: login.zune.net answers over HTTPS with a trusted certificate (HTTP $($r.StatusCode))." -ForegroundColor Green
} catch {
    Write-Warning "HTTPS check of login.zune.net failed: $($_.Exception.Message)"
    Write-Warning 'Is login.zune.net in the hosts file (Set-ZunePrivateServer.ps1 -Apply), and is HomeServer up?'
}

Write-Host ''
Write-Host 'Now start Zune and sign in with your Microsoft account. Undo with: .\Set-ZuneSignIn.ps1 -Remove'
