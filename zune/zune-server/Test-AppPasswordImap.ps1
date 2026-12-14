<#
  Isolation test for the Zune sign-in investigation.

  Tries the SAME app password on a different Microsoft legacy-auth path (IMAP basic auth to
  outlook.office365.com) to find out whether the app password itself is valid, independent of
  the RST2.srf endpoint that Zune uses.

  Reading the result together with Test-ZuneRst2.ps1:
    IMAP OK  + RST2 "passwords do not match"  -> the app password IS valid; RST2's app-password
                                                 check specifically is dead -> Zune sign-in unreachable.
    IMAP NO  + RST2 "passwords do not match"  -> the app password value (or propagation) is the
                                                 problem, not RST2 -> regenerate, wait, retry.
    IMAP NO "basic/legacy auth disabled"      -> inconclusive (basic auth turned off for IMAP too);
                                                 fall back to the regenerate-and-wait cycle.

  The password is read securely, used only for this one login, and never written to disk or printed.

  Usage (normal PowerShell, no admin needed):
      powershell -ExecutionPolicy Bypass -File .\Test-AppPasswordImap.ps1 -User you@outlook.com
#>
param(
    [Parameter(Mandatory)][string]$User,
    [string]$Server = 'outlook.office365.com',
    [int]$Port = 993
)

$sec = Read-Host "App password for $User" -AsSecureString
$bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec)
try { $pwRaw = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) }
finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }

# Shape check (never prints the value). App passwords are 16 lowercase letters, no spaces.
$pw = $pwRaw.Trim()
$hadSpace = ($pwRaw -ne $pw) -or ($pwRaw -match '\s')
$looksApp = $pw -cmatch '^[a-z]{16}$'
Write-Host ("Entered: {0} chars; {1}{2}" -f $pw.Length,
    $(if ($hadSpace) { 'had spaces (trimmed off) - ' } else { 'no stray spaces - ' }),
    $(if ($looksApp) { 'looks like an app password (16 lowercase)' } else { 'NOT the 16-lowercase app-password shape' })) -ForegroundColor DarkCyan

Write-Host "IMAP LOGIN to $Server`:$Port  (user $User)" -ForegroundColor Cyan

$client = $null; $ssl = $null; $reader = $null; $writer = $null
try {
    $client = New-Object Net.Sockets.TcpClient
    $client.Connect($Server, $Port)
    $ssl = New-Object Net.Security.SslStream($client.GetStream(), $false)
    $ssl.AuthenticateAsClient($Server)
    $ssl.ReadTimeout = 15000
    $ssl.WriteTimeout = 15000

    $reader = New-Object IO.StreamReader($ssl, [Text.Encoding]::ASCII)
    $writer = New-Object IO.StreamWriter($ssl, [Text.Encoding]::ASCII)
    $writer.NewLine = "`r`n"
    $writer.AutoFlush = $true

    $greeting = $reader.ReadLine()
    Write-Host "  < $greeting" -ForegroundColor DarkGray

    # Quote both arguments as IMAP strings; app passwords have no chars that need escaping.
    $writer.WriteLine("a1 LOGIN `"$User`" `"$pw`"")

    # Read until the tagged response for a1 arrives (server may emit untagged lines first).
    $final = $null
    for ($i = 0; $i -lt 50; $i++) {
        $line = $reader.ReadLine()
        if ($null -eq $line) { break }
        if ($line -match '^a1 (OK|NO|BAD)\b') { $final = $line; break }
        Write-Host "  < $line" -ForegroundColor DarkGray
    }

    # Be polite; ignore any logout error.
    try { $writer.WriteLine("a2 LOGOUT") } catch {}
}
catch {
    Write-Host "Connection/TLS error: $($_.Exception.Message)" -ForegroundColor Red
    return
}
finally {
    if ($reader) { $reader.Dispose() }
    if ($writer) { $writer.Dispose() }
    if ($ssl) { $ssl.Dispose() }
    if ($client) { $client.Dispose() }
    $pw = $null; $pwRaw = $null
}

Write-Host ""
if ($final -match '^a1 OK') {
    Write-Host "  > $final" -ForegroundColor DarkGray
    Write-Host "SUCCESS - IMAP accepted the app password. The app password itself is VALID." -ForegroundColor Green
    Write-Host "Meaning: since RST2.srf rejects this same password, RST2's app-password check is" -ForegroundColor Green
    Write-Host "specifically dead -> Zune sign-in is unreachable this way." -ForegroundColor Green
}
elseif ($final -match '^a1 (NO|BAD)') {
    Write-Host "  > $final" -ForegroundColor Yellow
    if ($final -match '(?i)disabled|basic|legacy|not enabled|OAuth') {
        Write-Host "INCONCLUSIVE - IMAP looks like basic auth is turned off, so this path can't" -ForegroundColor Yellow
        Write-Host "vouch for the app password either way. Fall back to regenerate + wait + retype." -ForegroundColor Yellow
    } else {
        Write-Host "REJECTED - IMAP also refused this app password." -ForegroundColor Red
        Write-Host "Meaning: the app-password VALUE (or propagation) is the problem, not RST2." -ForegroundColor Red
        Write-Host "Regenerate exactly one app password, wait ~15 min, retype by hand, and retest both." -ForegroundColor Red
    }
}
else {
    Write-Host "No tagged IMAP response received; inconclusive." -ForegroundColor Yellow
}
