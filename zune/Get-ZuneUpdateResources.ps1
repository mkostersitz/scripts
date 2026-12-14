<#
.SYNOPSIS
    Downloads all resources, tools, artwork and backgrounds from zuneupdate.com.

.DESCRIPTION
    Crawls the four sections linked from https://www.zuneupdate.com/
    (Resources, Tools, Artwork, Backgrounds). Files linked directly from a
    section (zip files) go into that section's folder; each gallery linked from
    a section gets its own sub-folder named after the gallery's heading.

    Example layout:
        C:\Data\Zune\Resources\zune-software.zip
        C:\Data\Zune\Tools\zune-commands.zip
        C:\Data\Zune\Artwork\DJ\DJ 1.jpg
        C:\Data\Zune\Backgrounds\Zune Originals (2008)\...

    Files that already exist with a non-zero size are skipped, so the script
    can be re-run to pick up anything new.

.PARAMETER Destination
    Root folder to download into. Default: C:\Data\Zune

.PARAMETER Force
    Re-download files even if they already exist.

.EXAMPLE
    .\Get-ZuneUpdateResources.ps1
.EXAMPLE
    .\Get-ZuneUpdateResources.ps1 -Destination D:\Zune -Force
#>
[CmdletBinding()]
param(
    [string]$Destination = 'C:\Data\Zune',
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'   # makes Invoke-WebRequest much faster on PS 5.1
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$BaseUri   = [Uri]'https://www.zuneupdate.com/'
$UserAgent = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) ZuneResourceDownloader/1.0'
$Sections  = @('resources/', 'resources/tools/', 'resources/artwork/', 'resources/backgrounds/')

$script:Visited    = @{}
$script:Downloaded = 0
$script:Skipped    = 0
$script:Failed     = 0
$TextInfo = (Get-Culture).TextInfo

function Get-Html([Uri]$Uri) {
    (Invoke-WebRequest -Uri $Uri -UserAgent $UserAgent -UseBasicParsing).Content
}

function ConvertTo-FolderName([string]$Text) {
    $t = [Net.WebUtility]::HtmlDecode(($Text -replace '<[^>]+>', '')).Trim()
    # Title-case, but keep short acronyms like "DJ" upper-case
    $acronyms = @('DJ', 'MP3', 'PC', 'HD')
    $t = ($t -split ' ' | ForEach-Object { if ($acronyms -contains $_) { $_.ToUpper() } else { $TextInfo.ToTitleCase($_.ToLower()) } }) -join ' '
    foreach ($c in [IO.Path]::GetInvalidFileNameChars()) { $t = $t.Replace([string]$c, '_') }
    $t.TrimEnd('.', ' ')
}

# Inner HTML of the first <div class="NAME"> block (no nested div of the same class on this site).
function Get-DivBlock([string]$Html, [string]$Class) {
    $m = [regex]::Match($Html, "(?s)<div class=['""]$Class['""][^>]*>(.*?)<div class=['""](gallery_back|footer)['""]")
    if ($m.Success) { $m.Groups[1].Value } else { '' }
}

function Get-Links([string]$Block) {
    [regex]::Matches($Block, "(?s)<a\s+href=['""]([^'""]+)['""][^>]*>(.*?)</a>") |
        ForEach-Object { [pscustomobject]@{ Href = $_.Groups[1].Value; Text = $_.Groups[2].Value } }
}

function Save-File([Uri]$Uri, [string]$Folder) {
    $name = [Uri]::UnescapeDataString($Uri.Segments[-1])
    foreach ($c in [IO.Path]::GetInvalidFileNameChars()) { $name = $name.Replace([string]$c, '_') }
    $path = Join-Path $Folder $name
    if (-not $Force -and (Test-Path -LiteralPath $path) -and (Get-Item -LiteralPath $path).Length -gt 0) {
        $script:Skipped++
        Write-Verbose "Exists: $path"
        return
    }
    New-Item -ItemType Directory -Force -Path $Folder | Out-Null
    try {
        Invoke-WebRequest -Uri $Uri -UserAgent $UserAgent -UseBasicParsing -OutFile $path
        $script:Downloaded++
        Write-Host "  + $name"
    } catch {
        $script:Failed++
        Write-Warning "Failed: $Uri ($($_.Exception.Message))"
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
    }
}

# Process a page: download files in its .folders list and gallery, recurse into sub-pages.
function Invoke-Page([Uri]$PageUri, [string]$Folder) {
    $key = $PageUri.AbsoluteUri.TrimEnd('/')
    if ($script:Visited.ContainsKey($key)) { return }
    $script:Visited[$key] = $true

    Write-Host "[$Folder]  $PageUri" -ForegroundColor Cyan
    $html = Get-Html $PageUri

    # Gallery page: images under <div class='gallery'>
    $gallery = Get-DivBlock $html 'gallery'
    foreach ($l in Get-Links $gallery) {
        Save-File ([Uri]::new($PageUri, $l.Href)) $Folder
    }

    # Section page: list of downloads / sub-galleries under <div class="folders">
    $folders = Get-DivBlock $html 'folders'
    foreach ($l in Get-Links $folders) {
        $target = [Uri]::new($PageUri, $l.Href)
        if ($target.Host -ne $BaseUri.Host) {
            Write-Host "  - skipping external link: $target" -ForegroundColor DarkGray
            continue
        }
        if ([IO.Path]::HasExtension($target.AbsolutePath)) {
            Save-File $target $Folder
        } else {
            # Sub-page: folder named after its gallery heading (fallback: link text)
            $subUri  = [Uri]($target.AbsoluteUri.TrimEnd('/') + '/')
            $subHtml = Get-Html $subUri
            $title   = [regex]::Match($subHtml, "(?s)<div class=['""]gallery_title['""]>\s*<div>(.*?)</div>")
            $heading = if ($title.Success) { $title.Groups[1].Value } else { $l.Text }
            Invoke-Page $subUri (Join-Path $Folder (ConvertTo-FolderName $heading))
        }
    }
}

foreach ($s in $Sections) {
    $uri  = [Uri]::new($BaseUri, $s)
    $name = ConvertTo-FolderName ($s.TrimEnd('/') -split '/')[-1]
    Invoke-Page $uri (Join-Path $Destination $name)
}

# Site images from the home page (logos, etc.)
$homeHtml = Get-Html $BaseUri
[regex]::Matches($homeHtml, "<img[^>]+src=['""]([^'""]+)['""]") | ForEach-Object {
    Save-File ([Uri]::new($BaseUri, $_.Groups[1].Value)) (Join-Path $Destination 'Site Images')
}

Write-Host ""
Write-Host "Done. Downloaded: $script:Downloaded  Skipped (existing): $script:Skipped  Failed: $script:Failed" -ForegroundColor Green
Write-Host "Saved to: $Destination"
