<#
.SYNOPSIS
    Archives and reviews upstream changes to your forks of the zunes and ZuneDev repos.

.DESCRIPTION
    Report-only by default, so a compromised upstream repo can't slip code into what you build:

      1. With -ForkNew, forks any repos added to the orgs since last time.
      2. Clones any fork that isn't in -Destination yet.
      3. For every clone, fetches the original repo into an "upstream" remote. New commits are
         stored locally (preserved if the original disappears) but NOT merged into your fork
         on GitHub or into your checked-out branch.
      4. Writes a report to -ReportPath covering every branch: new commits on existing branches,
         branches new upstream, and branches deleted upstream (which are kept, never deleted).

    After reviewing a repo's new commits, bring them in with -Apply <repo name>:
    that updates every changed branch of the fork on GitHub, adds new branches, and
    fast-forwards the local clone.

    Nothing is ever force-pushed or reset.

.PARAMETER Destination
    Folder holding the local clones. Default: C:\Data\Zune\repos

.PARAMETER Orgs
    GitHub orgs/users whose repos you fork. Default: zunes, ZuneDev

.PARAMETER ExtraRepos
    Individual repos outside -Orgs that you have forked and want archived and reviewed too
    (as owner/name of the original). -ForkNew never forks other repos from these owners.
    Default: the two libraries ZuneNetApi builds from.

.PARAMETER ForkNew
    Also fork repos in the orgs that you don't have a fork of yet.

.PARAMETER Apply
    Names of forks whose new upstream commits you have reviewed and want merged.

.PARAMETER ReportPath
    Where to write the review report. Default: C:\Data\Zune\sync-report.md

.EXAMPLE
    .\Sync-ZuneForks.ps1 -ForkNew
    Weekly run: archive and report only.
.EXAMPLE
    .\Sync-ZuneForks.ps1 -Apply ZuneNetApi, ZuneModdingHelper
    Merge reviewed changes for two repos.
#>
[CmdletBinding()]
param(
    [string]$Destination = 'C:\Data\Zune\repos',
    [string[]]$Orgs = @('zunes', 'ZuneDev'),
    [string[]]$ExtraRepos = @('yoshiask/lastfm', 'yoshiask/MetaBrainz.ListenBrainz'),
    [switch]$ForkNew,
    [string[]]$Apply = @(),
    [string]$ReportPath = 'C:\Data\Zune\sync-report.md'
)

$ErrorActionPreference = 'Continue'

if (-not (Get-Command gh -ErrorAction SilentlyContinue)) { throw 'GitHub CLI (gh) is not installed.' }
if (-not (Get-Command git -ErrorAction SilentlyContinue)) { throw 'git is not installed.' }
$me = gh api user --jq .login
if ($LASTEXITCODE -ne 0 -or -not $me) { throw 'Not logged in to GitHub. Run: gh auth login' }
Write-Host "GitHub account: $me" -ForegroundColor Cyan

$results = [System.Collections.Generic.List[object]]::new()
function Add-Result($Repo, $Step, $Status, $Detail = '') {
    $results.Add([pscustomobject]@{ Repo = $Repo; Step = $Step; Status = $Status; Detail = $Detail })
    $color = @{ New = 'Green'; Applied = 'Green'; 'Up to date' = 'DarkGray'; 'Needs review' = 'Yellow'; Skipped = 'Yellow'; Failed = 'Red' }[$Status]
    Write-Host ("  {0,-12} {1,-8} {2} {3}" -f $Status, $Step, $Repo, $Detail) -ForegroundColor $color
}

function Get-MyForks {
    gh repo list $me --fork --limit 1000 --json name,parent | ConvertFrom-Json |
        Where-Object { $_.parent -and ($Orgs -contains $_.parent.owner.login -or $ExtraRepos -contains "$($_.parent.owner.login)/$($_.parent.name)") }
}

# --- 1. Fork any new upstream repos -------------------------------------------
$forks = @(Get-MyForks)
if ($ForkNew) {
    Write-Host "`nChecking for new repos to fork..." -ForegroundColor Cyan
    $haveParents = $forks | ForEach-Object { "$($_.parent.owner.login)/$($_.parent.name)".ToLower() }
    $myNames = gh repo list $me --limit 1000 --json name -q '.[].name'
    foreach ($org in $Orgs) {
        foreach ($u in (gh repo list $org --limit 1000 --json name | ConvertFrom-Json)) {
            $full = "$org/$($u.name)"
            if ($haveParents -contains $full.ToLower()) { continue }
            $forkArgs = @('-X', 'POST', "repos/$full/forks", '-F', 'default_branch_only=false')
            if ($myNames -contains $u.name) { $forkArgs += @('-f', "name=$org-$($u.name)") }
            $out = gh api @forkArgs --jq .full_name 2>&1
            if ($LASTEXITCODE -eq 0) { Add-Result $full 'fork' 'New' "-> $out" }
            elseif ("$out" -match 'no Git content') { Add-Result $full 'fork' 'Skipped' '(empty repo)' }
            else { Add-Result $full 'fork' 'Failed' "$out" }
        }
    }
    Start-Sleep -Seconds 3   # GitHub creates forks asynchronously
    $forks = @(Get-MyForks)
}

# --- 2. Clone, fetch upstream, report -----------------------------------------
Write-Host "`nFetching upstream changes for $($forks.Count) forks..." -ForegroundColor Cyan
New-Item -ItemType Directory -Force -Path $Destination | Out-Null
$report = [System.Text.StringBuilder]::new()
[void]$report.AppendLine("# Zune fork review report`n`nGenerated $(Get-Date -Format 'yyyy-MM-dd HH:mm'). New commits in the original repos that are NOT yet in your forks.`nReview them, then run: ``Sync-ZuneForks.ps1 -Apply <repo>```n")
$pending = 0

foreach ($f in $forks | Sort-Object name) {
    $name = $f.name
    $upstreamFull = "$($f.parent.owner.login)/$($f.parent.name)"
    $path = Join-Path $Destination $name

    if (-not (Test-Path (Join-Path $path '.git'))) {
        git -c core.longpaths=true clone --quiet "https://github.com/$me/$name.git" $path 2>&1 | Out-Null
        if ($LASTEXITCODE -ne 0) { Add-Result $name 'local' 'Failed' 'clone failed'; continue }
        git -C $path config core.longpaths true
        Add-Result $name 'local' 'New' '(cloned)'
    }

    $upUrl = "https://github.com/$upstreamFull.git"
    if (git -C $path remote 2>$null | Select-String -SimpleMatch -Pattern 'upstream' -Quiet) {
        git -C $path remote set-url upstream $upUrl
    } else {
        git -C $path remote add upstream $upUrl
    }

    git -C $path fetch --quiet --prune origin 2>&1 | Out-Null
    git -C $path fetch --quiet --prune --no-tags upstream 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Add-Result $name 'upstream' 'Failed' "can't fetch $upstreamFull (removed or private?) - your fork is intact"
        [void]$report.AppendLine("## $name`n`n**Upstream $upstreamFull could not be fetched.** It may have been deleted or made private. Your fork and local copy are intact.`n")
        continue
    }
    git -C $path remote set-head upstream --auto 2>&1 | Out-Null
    git -C $path remote set-head origin --auto 2>&1 | Out-Null
    $upDefault = (git -C $path symbolic-ref --short refs/remotes/upstream/HEAD 2>$null) -replace '^upstream/', ''
    $myDefault = (git -C $path symbolic-ref --short refs/remotes/origin/HEAD 2>$null) -replace '^origin/', ''
    $upBranches = @(git -C $path for-each-ref refs/remotes/upstream --format='%(refname:lstrip=3)' | Where-Object { $_ -ne 'HEAD' })
    $myBranches = @(git -C $path for-each-ref refs/remotes/origin --format='%(refname:lstrip=3)' | Where-Object { $_ -ne 'HEAD' })
    if (-not $upBranches -or -not $myDefault) { Add-Result $name 'upstream' 'Failed' 'no branches found'; continue }

    # Every upstream branch with commits your fork doesn't have: updated branches, and branches new upstream
    $changes = @(foreach ($b in $upBranches) {
        if ($myBranches -contains $b) {
            $kind = 'updated'; $range = @("origin/$b..upstream/$b"); $base = "origin/$b"
        } else {
            $kind = 'new'; $range = @("upstream/$b", '--not', '--remotes=origin')
            $base = git -C $path merge-base "upstream/$b" "origin/$myDefault" 2>$null
        }
        $n = [int](git -C $path rev-list --count @range)
        if ($n -gt 0) { [pscustomobject]@{ Branch = $b; Kind = $kind; Count = $n; Range = $range; Base = $base; IsDefault = ($b -eq $upDefault) } }
    })
    # Branches deleted upstream are kept in your fork, never deleted; listed for awareness
    $removed = @($myBranches | Where-Object { $upBranches -notcontains $_ })
    $total = ($changes | Measure-Object Count -Sum).Sum
    $isApply = $Apply -contains $name

    if (-not $changes -and -not $removed) {
        Add-Result $name 'upstream' 'Up to date'
    } elseif (-not $isApply) {
        $pending++
        $what = @()
        if ($changes) { $what += "$total new commits on $($changes.Count) branch$(if ($changes.Count -ne 1) { 'es' })" }
        if ($removed) { $what += "$($removed.Count) branch$(if ($removed.Count -ne 1) { 'es' }) deleted upstream" }
        Add-Result $name 'upstream' 'Needs review' "($($what -join ', '))"
        [void]$report.AppendLine("## $name ($($what -join ', '))`n`nUpstream: https://github.com/$upstreamFull`n")
        foreach ($c in $changes | Sort-Object { -not $_.IsDefault }, Branch) {
            $label = if ($c.Kind -eq 'new') { 'new branch' } else { 'updated' }
            if ($c.IsDefault) { $label += ', default branch' }
            [void]$report.AppendLine("### ``$($c.Branch)`` ($label, $($c.Count) commit$(if ($c.Count -ne 1) { 's' }))`n`nReview with:`n`n``````powershell`ngit -C `"$path`" log -p $($c.Range -join ' ')`n```````n")
            $log = git -C $path log --format='- `%h` %cs %an: %s' -n 20 @($c.Range)
            [void]$report.AppendLine(($log -join "`n"))
            if ($c.Count -gt 20) { [void]$report.AppendLine("- ...and $($c.Count - 20) more") }
            if ($c.Base) {
                $stat = git -C $path diff --stat=100 "$($c.Base)...upstream/$($c.Branch)" | Select-Object -Last 1
                $risky = git -C $path diff --name-only "$($c.Base)...upstream/$($c.Branch)" |
                    Where-Object { $_ -match '\.(ps1|psm1|bat|cmd|sh|exe|dll|msi|yml|yaml)$|Dockerfile|\.csproj$|package\.json$|requirements\.txt$|nuget|/workflows/' }
                [void]$report.AppendLine("`nChanges: $stat")
                if ($risky) { [void]$report.AppendLine("`n**Check closely** (build, script or binary files changed):`n" + (($risky | Select-Object -First 15 | ForEach-Object { "- ``$_``" }) -join "`n")) }
            } else {
                [void]$report.AppendLine("`nChanges: unrelated history (no common commit with your fork); review the full log.")
            }
            [void]$report.AppendLine('')
        }
        if ($removed) {
            [void]$report.AppendLine("### Deleted upstream`n`nStill in your fork and local copy, and never deleted by this script: " + (($removed | ForEach-Object { "``$_``" }) -join ', ') + "`n")
        }
    }

    # --- Apply reviewed changes (every branch; deleted-upstream branches are kept) ---
    if ($isApply) {
        $failed = $false
        foreach ($c in $changes) {
            if ($c.Kind -eq 'updated') {
                $out = gh repo sync "$me/$name" --branch $c.Branch 2>&1 | Out-String
            } else {
                $sha = git -C $path rev-parse "upstream/$($c.Branch)"
                $out = gh api -X POST "repos/$me/$name/git/refs" -f "ref=refs/heads/$($c.Branch)" -f "sha=$sha" 2>&1 | Out-String
            }
            if ($LASTEXITCODE -ne 0) { Add-Result $name 'github' 'Failed' "$($c.Branch): $(($out.Trim() -split "`n")[0])"; $failed = $true }
        }
        if ($failed) { continue }
        git -C $path fetch --quiet --prune origin 2>&1 | Out-Null
        if (git -C $path status --porcelain) { Add-Result $name 'local' 'Skipped' 'uncommitted changes; fork synced on GitHub only'; continue }
        git -C $path pull --ff-only --quiet 2>&1 | Out-Null
        if ($LASTEXITCODE -ne 0) { Add-Result $name 'local' 'Skipped' "can't fast-forward; fork synced on GitHub only"; continue }
        Add-Result $name 'apply' 'Applied' "($total commits on $($changes.Count) branches)"
    }
}

foreach ($a in $Apply) { if (-not ($forks.name -contains $a)) { Add-Result $a 'apply' 'Failed' 'no fork with that name' } }

if ($pending -eq 0) { [void]$report.AppendLine('No new upstream commits waiting for review.') }
New-Item -ItemType Directory -Force -Path (Split-Path $ReportPath) | Out-Null
$report.ToString() | Set-Content -Path $ReportPath -Encoding utf8

# --- Summary -------------------------------------------------------------------
Write-Host "`nSummary" -ForegroundColor Cyan
$results | Group-Object Step, Status | Sort-Object Name | ForEach-Object { Write-Host ("  {0,-25} {1}" -f $_.Name, $_.Count) }
Write-Host "`nReview report: $ReportPath ($pending repos with new commits)"
$problems = $results | Where-Object { $_.Status -in 'Failed', 'Skipped' -and $_.Detail -ne '(empty repo)' }
if ($problems) {
    Write-Host "`nNeeds attention:" -ForegroundColor Yellow
    $problems | Format-Table Repo, Step, Status, Detail -AutoSize | Out-String | Write-Host
}
