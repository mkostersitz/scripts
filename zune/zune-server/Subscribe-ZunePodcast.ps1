<#
.SYNOPSIS
    Subscribes Zune to a podcast by its RSS feed URL, with no Microsoft sign-in.

.DESCRIPTION
    Zune's marketplace "Subscribe" button goes through a Live ID sign-in gate. This instead uses
    Zune's own zune://subscribe protocol handler, which takes the same subscribe path the app uses
    for feed links -- it adds the feed locally and makes only an anonymous catalog call
    (EPassportPolicyId.None), so it needs no sign-in.

    Zune pops a "Subscribe to <title>?" confirmation; click Yes. The podcast then appears under
    Collection > Podcasts and pulls episodes straight from the RSS feed.

.EXAMPLE
    .\Subscribe-ZunePodcast.ps1 -FeedUrl https://feeds.npr.org/510289/podcast.xml -Title "Planet Money"
#>
param(
    [Parameter(Mandatory = $true)][string]$FeedUrl,
    [string]$Title = 'Podcast'
)

$zune = 'C:\Program Files\Zune\Zune.exe'
if (-not (Test-Path $zune)) { throw "Zune not found at $zune" }

# Launching Zune.exe directly is required: the zune:// protocol is mapped to the Store app, not Zune.
# The handler regex splits the title (before the first '=') from the feed URL (everything after),
# and a literal space in the link breaks command-line tokenization -- so encode spaces in the title
# as %20 and drop '='. The real podcast title comes from the feed on refresh; this is only the
# text shown in the confirmation dialog.
$safeTitle = ($Title -replace '"', '') -replace '=', '' -replace ' ', '%20'
if ([string]::IsNullOrWhiteSpace($safeTitle)) { $safeTitle = 'Podcast' }

$link = "zune://subscribe/?$safeTitle=$FeedUrl"
Write-Host "Asking Zune to subscribe to: $Title" -ForegroundColor Cyan
Write-Host "  feed: $FeedUrl"
& $zune "-link:$link"
Write-Host "Launched. In Zune, confirm the 'Subscribe to $Title?' dialog, then check Collection > Podcasts." -ForegroundColor Green
