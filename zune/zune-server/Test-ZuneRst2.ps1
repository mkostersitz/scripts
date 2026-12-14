<#
  Sends the same Windows Live ID (RST2.srf) sign-in request the Zune app sends, directly to
  login.live.com, to test the credential outside the app. Enter the password when prompted;
  it is read securely, used only for this one request, and never written to disk.

  Usage (normal PowerShell, no admin needed):
      powershell -ExecutionPolicy Bypass -File .\Test-ZuneRst2.ps1
      powershell -ExecutionPolicy Bypass -File .\Test-ZuneRst2.ps1 -Endpoint https://login.zune.net/RST2.srf   # test HomeServer pass-through

  Reads: a 200 with <wsse:BinarySecurityToken> = success. A <S:Fault> = rejected, with the
  internal error text (e.g. "passwords do not match").
#>
param(
    [Parameter(Mandatory)][string]$User,   # the Microsoft account to test, e.g. you@outlook.com
    [string]$Endpoint = 'https://login.live.com/RST2.srf',
    [switch]$PassportOnly   # request only http://Passport.NET/tb, drop the kdc.xboxlive.com (Xbox) token
)

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 -bor [Net.SecurityProtocolType]::Tls13

$sec = Read-Host "Password for $User" -AsSecureString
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

$u = [Security.SecurityElement]::Escape($User)
$p = [Security.SecurityElement]::Escape($pw)
$created = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
$expires = (Get-Date).ToUniversalTime().AddMinutes(5).ToString('yyyy-MM-ddTHH:mm:ssZ')
$msgid = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()

# The Xbox (kdc.xboxlive.com, MBI_SSL) token request; dropped when -PassportOnly is set.
$rst1 = if ($PassportOnly) { '' } else {
    '<wst:RequestSecurityToken Id="RST1"><wst:RequestType>http://schemas.xmlsoap.org/ws/2005/02/trust/Issue</wst:RequestType><wsp:AppliesTo><wsa:EndpointReference><wsa:Address>kdc.xboxlive.com</wsa:Address></wsa:EndpointReference></wsp:AppliesTo><wsp:PolicyReference URI="MBI_SSL"></wsp:PolicyReference></wst:RequestSecurityToken>'
}
if ($PassportOnly) { Write-Host "Requesting ONLY http://Passport.NET/tb (Xbox token dropped)" -ForegroundColor DarkCyan }

$body = @"
<?xml version="1.0" encoding="UTF-8"?><s:Envelope xmlns:s="http://www.w3.org/2003/05/soap-envelope" xmlns:wsse="http://docs.oasis-open.org/wss/2004/01/oasis-200401-wss-wssecurity-secext-1.0.xsd" xmlns:saml="urn:oasis:names:tc:SAML:1.0:assertion" xmlns:wsp="http://schemas.xmlsoap.org/ws/2004/09/policy" xmlns:wsu="http://docs.oasis-open.org/wss/2004/01/oasis-200401-wss-wssecurity-utility-1.0.xsd" xmlns:wsa="http://www.w3.org/2005/08/addressing" xmlns:wssc="http://schemas.xmlsoap.org/ws/2005/02/sc" xmlns:wst="http://schemas.xmlsoap.org/ws/2005/02/trust"><s:Header><wsa:Action s:mustUnderstand="1">http://schemas.xmlsoap.org/ws/2005/02/trust/RST/Issue</wsa:Action><wsa:To s:mustUnderstand="1">HTTPS://login.live.com:443//RST2.srf</wsa:To><wsa:MessageID>$msgid</wsa:MessageID><ps:AuthInfo xmlns:ps="http://schemas.microsoft.com/Passport/SoapServices/PPCRL" Id="PPAuthInfo"><ps:HostingApp>{3650DDED-E884-4C73-8662-CE3A557F1582}</ps:HostingApp><ps:BinaryVersion>5</ps:BinaryVersion><ps:UIVersion>1</ps:UIVersion><ps:Cookies></ps:Cookies><ps:RequestParams>AQAAAAAAAAACAAAAbGMEAAAAMTAzMw==</ps:RequestParams></ps:AuthInfo><wsse:Security><wsse:UsernameToken wsu:Id="user"><wsse:Username>$u</wsse:Username><wsse:Password>$p</wsse:Password></wsse:UsernameToken><wsu:Timestamp Id="Timestamp"><wsu:Created>$created</wsu:Created><wsu:Expires>$expires</wsu:Expires></wsu:Timestamp></wsse:Security></s:Header><s:Body><ps:RequestMultipleSecurityTokens xmlns:ps="http://schemas.microsoft.com/Passport/SoapServices/PPCRL" Id="RSTS"><wst:RequestSecurityToken Id="RST0"><wst:RequestType>http://schemas.xmlsoap.org/ws/2005/02/trust/Issue</wst:RequestType><wsp:AppliesTo><wsa:EndpointReference><wsa:Address>http://Passport.NET/tb</wsa:Address></wsa:EndpointReference></wsp:AppliesTo></wst:RequestSecurityToken>$rst1</ps:RequestMultipleSecurityTokens></s:Body></s:Envelope>
"@

$ua = 'Mozilla/4.0 (compatible; MSIE 6.0; Windows NT 6.2; Win64; IDCRL 5.000.740.1; App Zune.exe, 4.8.2345.0, {3650DDED-E884-4C73-8662-CE3A557F1582})'
Write-Host "POST $Endpoint  (user $User)" -ForegroundColor Cyan

$raw = $null; $code = $null
try {
    $r = Invoke-WebRequest -Uri $Endpoint -Method Post -ContentType 'application/soap+xml' `
        -Headers @{ 'User-Agent' = $ua; 'Accept' = '*/*' } -Body $body -UseBasicParsing -TimeoutSec 30
    $code = [int]$r.StatusCode; $raw = $r.Content
} catch {
    $resp = $_.Exception.Response
    if ($resp) {
        $code = [int]$resp.StatusCode
        $sr = New-Object IO.StreamReader($resp.GetResponseStream()); $raw = $sr.ReadToEnd()
    } else { Write-Host "Request failed: $($_.Exception.Message)" -ForegroundColor Red; return }
}
$pw = $null

Write-Host "HTTP $code" -ForegroundColor Yellow
if ($raw -match 'BinarySecurityToken') {
    Write-Host "SUCCESS - Microsoft issued a token. The credential works at this endpoint." -ForegroundColor Green
} elseif ($raw -match '<S:Fault|faultcode') {
    Write-Host "REJECTED - Microsoft returned a fault:" -ForegroundColor Red
    foreach ($m in [regex]::Matches($raw, '<psf:(authstate|reqstatus)>([^<]+)')) { "  $($m.Groups[1].Value) = $($m.Groups[2].Value)" }
    $ie = [regex]::Match($raw, '<psf:code>([^<]+)</psf:code><psf:text>([^<]+)')
    if ($ie.Success) { "  internal $($ie.Groups[1].Value): $($ie.Groups[2].Value.Trim())" }
}
Write-Host "`n--- full response ---"; $raw
