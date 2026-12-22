<#
.SYNOPSIS
    Builds and publishes the Nikrun CLI channel index (index.json) to a rolling GitHub Release tag.

.DESCRIPTION
    Queries all published GitHub Releases for the target repository (or reads -ReleasesJsonPath
    for offline testing), filters out drafts, the rolling channel-index tag itself, and releases
    without a manifest.json asset, resolves the latest tag per channel (stable, insider), writes a
    lean index.json, and uploads it to the rolling release tag (default: 'channels') with
    --latest=false so GitHub's Latest badge stays on the newest stable release.

.EXAMPLE
    .\scripts\update-channel-index.ps1 -Repository nikrun/cli -DryRun
    .\scripts\update-channel-index.ps1 -Repository nikrun/cli
#>
[CmdletBinding()]
param(
    [Parameter()]
    [string]$Repository = '',

    [Parameter()]
    [string]$ReleaseTag = 'channels',

    [Parameter()]
    [string]$ReleasesJsonPath = '',

    [Parameter()]
    [string]$IndexOutputPath = '',

    [Parameter()]
    [string]$NotesOutputPath = '',

    [Parameter()]
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

if ([string]::IsNullOrWhiteSpace($Repository) -and -not [string]::IsNullOrWhiteSpace($env:GITHUB_REPOSITORY)) {
    $Repository = $env:GITHUB_REPOSITORY
}

if ([string]::IsNullOrWhiteSpace($Repository) -and ((-not $DryRun.IsPresent) -or [string]::IsNullOrWhiteSpace($ReleasesJsonPath))) {
    throw "Parameter -Repository (or GITHUB_REPOSITORY) is required."
}

function ConvertTo-IsoUtc {
    param(
        [Parameter()]
        [object]$Value
    )
    if ($null -eq $Value) { return '' }
    $utc = $null
    if ($Value -is [DateTimeOffset]) {
        $utc = $Value.UtcDateTime
    } elseif ($Value -is [DateTime]) {
        $utc = if ($Value.Kind -eq [DateTimeKind]::Unspecified) {
            [DateTime]::SpecifyKind($Value, [DateTimeKind]::Utc)
        } else {
            $Value.ToUniversalTime()
        }
    } else {
        $text = ([string]$Value).Trim()
        if ($text -eq '') { return '' }
        $parsed = [DateTimeOffset]::MinValue
        $styles = [System.Globalization.DateTimeStyles]::AssumeUniversal
        if (-not [DateTimeOffset]::TryParse($text, [System.Globalization.CultureInfo]::InvariantCulture, $styles, [ref]$parsed)) {
            return $text
        }
        $utc = $parsed.UtcDateTime
    }
    return $utc.ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture)
}

function Get-PropValue {
    param(
        [Parameter()]
        [object]$InputObject,
        [Parameter(Mandatory = $true)]
        [string]$Name,
        [Parameter()]
        [object]$Default = $null
    )
    if ($null -eq $InputObject) { return $Default }
    if ($InputObject -is [System.Collections.IDictionary]) {
        if ($InputObject.Contains($Name) -and $null -ne $InputObject[$Name]) {
            return $InputObject[$Name]
        }
        return $Default
    }
    $prop = $InputObject.PSObject.Properties[$Name]
    if ($null -ne $prop -and $null -ne $prop.Value) {
        return $prop.Value
    }
    return $Default
}

$tempWorkDir = $null
if ([string]::IsNullOrWhiteSpace($IndexOutputPath) -or [string]::IsNullOrWhiteSpace($NotesOutputPath)) {
    $tempWorkDir = Join-Path ([System.IO.Path]::GetTempPath()) ("nikrun-channel-index-{0}" -f [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force -Path $tempWorkDir | Out-Null
    if ([string]::IsNullOrWhiteSpace($IndexOutputPath)) {
        $IndexOutputPath = Join-Path $tempWorkDir 'index.json'
    }
    if ([string]::IsNullOrWhiteSpace($NotesOutputPath)) {
        $NotesOutputPath = Join-Path $tempWorkDir 'channel-index-notes.md'
    }
}

try {
    $rawReleasesJson = ''
    if (-not [string]::IsNullOrWhiteSpace($ReleasesJsonPath)) {
        if (-not (Test-Path -LiteralPath $ReleasesJsonPath -PathType Leaf)) {
            throw "Releases JSON file not found at: $ReleasesJsonPath"
        }
        $rawReleasesJson = Get-Content -LiteralPath $ReleasesJsonPath -Raw -Encoding UTF8
    } else {
        if (-not (Get-Command gh -ErrorAction SilentlyContinue)) {
            throw "GitHub CLI ('gh') is required to query releases for '$Repository'."
        }
        $prevErr = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        $ghOutput = & gh api --paginate --slurp "repos/$Repository/releases?per_page=100" 2>&1
        $ghExit = $LASTEXITCODE
        $ErrorActionPreference = $prevErr
        if ($ghExit -ne 0) {
            $errText = (($ghOutput | ForEach-Object { "$_" }) -join "`n").Trim()
            throw "gh api failed while querying releases for '$Repository' (exit $ghExit): $errText"
        }
        $rawReleasesJson = (($ghOutput | ForEach-Object { "$_" }) -join "`n").Trim()
    }

    $parsedReleases = [System.Collections.Generic.List[object]]::new()
    if (-not [string]::IsNullOrWhiteSpace($rawReleasesJson)) {
        $converted = $rawReleasesJson | ConvertFrom-Json
        if ($null -ne $converted) {
            foreach ($entry in @($converted)) {
                if ($null -eq $entry) { continue }
                if (($entry -is [System.Collections.IEnumerable]) -and -not ($entry -is [string]) -and -not ($entry -is [System.Collections.IDictionary])) {
                    foreach ($nested in $entry) {
                        if ($null -ne $nested) { $parsedReleases.Add($nested) }
                    }
                } else {
                    $parsedReleases.Add($entry)
                }
            }
        }
    }

    $candidates = [System.Collections.Generic.List[object]]::new()
    foreach ($rel in $parsedReleases) {
        if ($null -eq $rel) { continue }

        $isDraft = [bool](Get-PropValue $rel 'draft' $false)
        if ($isDraft) { continue }

        $tag = [string](Get-PropValue $rel 'tag_name' '')
        if ([string]::IsNullOrWhiteSpace($tag)) { continue }
        if ($tag -ieq $ReleaseTag) { continue }

        $assets = @(Get-PropValue $rel 'assets' @())
        $hasManifest = $false
        foreach ($asset in $assets) {
            if ([string](Get-PropValue $asset 'name' '') -eq 'manifest.json') {
                $hasManifest = $true
                break
            }
        }
        if (-not $hasManifest) { continue }

        $stableMatch = [regex]::Match($tag, '^v(?<maj>0|[1-9][0-9]*)\.(?<min>0|[1-9][0-9]*)\.(?<pat>0|[1-9][0-9]*)$')
        $insiderMatch = [regex]::Match($tag, '^v(?<maj>0|[1-9][0-9]*)\.(?<min>0|[1-9][0-9]*)\.(?<pat>0|[1-9][0-9]*)-insider\.(?<build>0|[1-9][0-9]*)$')

        if ($stableMatch.Success -and (-not [bool](Get-PropValue $rel 'prerelease' $false))) {
            $major       = [int64]$stableMatch.Groups['maj'].Value
            $minor       = [int64]$stableMatch.Groups['min'].Value
            $patch       = [int64]$stableMatch.Groups['pat'].Value
            $version     = "$major.$minor.$patch"
            $channel     = 'stable'
            $isRelease   = 1
            $buildNumber = [int64]0
        } elseif ($insiderMatch.Success) {
            $major       = [int64]$insiderMatch.Groups['maj'].Value
            $minor       = [int64]$insiderMatch.Groups['min'].Value
            $patch       = [int64]$insiderMatch.Groups['pat'].Value
            $buildNumber = [int64]$insiderMatch.Groups['build'].Value
            $version     = "$major.$minor.$patch-insider.$buildNumber"
            $channel     = 'insider'
            $isRelease   = 0
        } else {
            continue
        }

        $rawTimestamp = Get-PropValue $rel 'published_at' $null
        if ($null -eq $rawTimestamp -or [string]::IsNullOrWhiteSpace([string]$rawTimestamp)) {
            $rawTimestamp = Get-PropValue $rel 'created_at' ''
        }
        $publishedAtUtc = ConvertTo-IsoUtc $rawTimestamp

        $candidates.Add([PSCustomObject]@{
            tag            = $tag
            version        = $version
            channel        = $channel
            publishedAtUtc = $publishedAtUtc
            major          = $major
            minor          = $minor
            patch          = $patch
            isRelease      = $isRelease
            buildNumber    = $buildNumber
        })
    }

    $sortedCandidates = @(
        $candidates | Sort-Object `
            @{ Expression = { [int64]$_.major }; Descending = $true }, `
            @{ Expression = { [int64]$_.minor }; Descending = $true }, `
            @{ Expression = { [int64]$_.patch }; Descending = $true }, `
            @{ Expression = { [int]$_.isRelease }; Descending = $true }, `
            @{ Expression = { [int64]$_.buildNumber }; Descending = $true }, `
            @{ Expression = { [string]$_.publishedAtUtc }; Descending = $true }
    )

    $channelsMap = [ordered]@{}
    foreach ($chanName in @('stable', 'insider')) {
        $match = $sortedCandidates | Where-Object { $_.channel -eq $chanName } | Select-Object -First 1
        if ($null -ne $match) {
            $channelsMap[$chanName] = [string]$match.tag
        }
    }

    $releasesOut = @()
    foreach ($item in $sortedCandidates) {
        $releasesOut += [ordered]@{
            tag            = [string]$item.tag
            version        = [string]$item.version
            channel        = [string]$item.channel
            publishedAtUtc = [string]$item.publishedAtUtc
        }
    }

    $updatedAtUtc = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture)
    $indexObj = [ordered]@{
        schemaVersion = 1
        updatedAtUtc  = $updatedAtUtc
        channels      = $channelsMap
        releases      = $releasesOut
    }

    $indexParent = Split-Path -Parent $IndexOutputPath
    if (-not [string]::IsNullOrWhiteSpace($indexParent) -and -not (Test-Path -LiteralPath $indexParent)) {
        New-Item -ItemType Directory -Force -Path $indexParent | Out-Null
    }
    $indexJson = ($indexObj | ConvertTo-Json -Depth 5) + "`n"
    [System.IO.File]::WriteAllText($IndexOutputPath, $indexJson, [System.Text.UTF8Encoding]::new($false))

    $repoDisplay = if (-not [string]::IsNullOrWhiteSpace($Repository)) { $Repository } else { 'nikrun/cli' }
    $stableDisplay = if ($channelsMap.Contains('stable')) {
        "[``$($channelsMap['stable'])``](https://github.com/$repoDisplay/releases/tag/$($channelsMap['stable']))"
    } else {
        '*(none)*'
    }
    $insiderDisplay = if ($channelsMap.Contains('insider')) {
        "[``$($channelsMap['insider'])``](https://github.com/$repoDisplay/releases/tag/$($channelsMap['insider']))"
    } else {
        '*(none)*'
    }

    $notesLines = @(
        "Rolling channel index for **Nikrun CLI** (``index.json``), consumed by the official installers without hitting the GitHub REST API."
        ""
        "### Active Channels"
        ""
        "| Channel | Release Tag |"
        "| :--- | :--- |"
        "| **``stable``** | $stableDisplay |"
        "| **``insider``** | $insiderDisplay |"
        ""
        "- **Indexed releases:** $($releasesOut.Count)"
        "- **Updated (UTC):** ``$updatedAtUtc``"
        "- **Static URL:** ``https://github.com/$repoDisplay/releases/download/$ReleaseTag/index.json``"
        ""
    )
    $notesParent = Split-Path -Parent $NotesOutputPath
    if (-not [string]::IsNullOrWhiteSpace($notesParent) -and -not (Test-Path -LiteralPath $notesParent)) {
        New-Item -ItemType Directory -Force -Path $notesParent | Out-Null
    }
    [System.IO.File]::WriteAllText($NotesOutputPath, ($notesLines -join "`n"), [System.Text.UTF8Encoding]::new($false))

    Write-Host "Generated channel index ($($releasesOut.Count) releases) -> $IndexOutputPath" -ForegroundColor Cyan
    if ($channelsMap.Contains('stable')) { Write-Host "  stable:  $($channelsMap['stable'])" }
    if ($channelsMap.Contains('insider')) { Write-Host "  insider: $($channelsMap['insider'])" }

    if ($DryRun.IsPresent) {
        Write-Host "[DryRun] Skipping GitHub Release update for '$ReleaseTag'." -ForegroundColor Green
        return
    }

    if (-not [string]::IsNullOrWhiteSpace($env:GITHUB_STEP_SUMMARY)) {
        [System.IO.File]::AppendAllText($env:GITHUB_STEP_SUMMARY, ($notesLines -join "`n"), [System.Text.UTF8Encoding]::new($false))
    }

    $prevErr = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    & gh release view $ReleaseTag --repo $Repository >$null 2>&1
    $viewExit = $LASTEXITCODE
    $ErrorActionPreference = $prevErr

    if ($viewExit -ne 0) {
        Write-Host "==> Creating rolling release '$ReleaseTag' on $Repository..." -ForegroundColor Cyan
        & gh release create $ReleaseTag --repo $Repository --title "Nikrun CLI Channel Index" --notes-file $NotesOutputPath --latest=false $IndexOutputPath
        if ($LASTEXITCODE -ne 0) {
            throw "gh release create failed for '$ReleaseTag' with exit code $LASTEXITCODE."
        }
    } else {
        Write-Host "==> Updating rolling release '$ReleaseTag' on $Repository..." -ForegroundColor Cyan
        & gh release upload $ReleaseTag $IndexOutputPath --repo $Repository --clobber
        if ($LASTEXITCODE -ne 0) {
            throw "gh release upload failed for '$ReleaseTag' with exit code $LASTEXITCODE."
        }
        & gh release edit $ReleaseTag --repo $Repository --title "Nikrun CLI Channel Index" --notes-file $NotesOutputPath --latest=false
        if ($LASTEXITCODE -ne 0) {
            throw "gh release edit failed for '$ReleaseTag' with exit code $LASTEXITCODE."
        }
    }

    Write-Host "[OK] Published '$ReleaseTag/index.json' to $Repository." -ForegroundColor Green
} finally {
    if ($null -ne $tempWorkDir -and (Test-Path -LiteralPath $tempWorkDir)) {
        Remove-Item -LiteralPath $tempWorkDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}
