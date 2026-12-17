<#
.SYNOPSIS
    Generates (and optionally validates or submits) Microsoft WinGet 1.9.0 manifests for Nikrun CLI (Nikrun.Cli).

.DESCRIPTION
    Reads a Nikrun CLI release manifest.json (from a local -ManifestPath or fetched from GitHub Releases via
    -VersionTag / the 'stable' channel index), verifies that both x86_64-win64 (x64) and aarch64-win64 (arm64)
    archives and SHA-256 digests are present, and writes the multi-file WinGet 1.9.0 manifests under:
      <OutRoot>/manifests/n/Nikrun/Cli/<PackageVersion>/

    Because nik.exe includes 'nik self install' and 'nik self uninstall', the installer manifest uses
    InstallerType: zip + NestedInstallerType: exe so WinGet installs strictly into ~/.nikrun/bin/nik.exe
    (identical to install.ps1 and manual archive installs).

    With -Validate, runs 'winget validate --manifest <dir>'.
    With -Submit, commits the manifests to a fork of microsoft/winget-pkgs and opens a pull request using
    the GitHub CLI ('gh') authenticated via WINGET_GITHUB_TOKEN (or GH_TOKEN).

.EXAMPLE
    .\scripts\new-winget-manifest.ps1 -ManifestPath .\artifacts\manifest.json
    .\scripts\new-winget-manifest.ps1 -VersionTag v0.12.0-build.42-channel.stable -Validate
    .\scripts\new-winget-manifest.ps1 -ManifestPath .\artifacts\manifest.json -Validate -Submit
#>
[CmdletBinding()]
param(
    [Parameter()]
    [string]$ManifestPath = '',

    [Parameter()]
    [string]$VersionTag = '',

    [Parameter()]
    [string]$Repository = '',

    [Parameter()]
    [string]$PackageIdentifier = 'Nikrun.Cli',

    [Parameter()]
    [string]$PackageVersion = '',

    [Parameter()]
    [string]$ReleaseDate = '',

    [Parameter()]
    [string]$OutRoot = '.out/winget',

    [Parameter()]
    [switch]$AllowPrerelease,

    [Parameter()]
    [switch]$Validate,

    [Parameter()]
    [switch]$Submit,

    [Parameter()]
    [string]$UpstreamWingetRepo = 'microsoft/winget-pkgs'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

if ([string]::IsNullOrWhiteSpace($Repository)) {
    $Repository = if (-not [string]::IsNullOrWhiteSpace($env:GITHUB_REPOSITORY)) {
        $env:GITHUB_REPOSITORY.Trim()
    } else {
        'nikrun/cli'
    }
}

$ReleaseBaseUrl = "https://github.com/$Repository/releases/download"
$Headers = @{ 'User-Agent' = 'nikrun-winget-generator' }

function Get-ObjPropValue {
    param(
        [Parameter()] [object]$InputObject,
        [Parameter(Mandatory)] [string]$Name
    )
    if ($null -eq $InputObject) { return $null }
    if ($InputObject -is [System.Collections.IDictionary]) {
        if ($InputObject.Contains($Name)) { return $InputObject[$Name] }
        return $null
    }
    $prop = $InputObject.PSObject.Properties[$Name]
    if ($null -ne $prop) { return $prop.Value }
    return $null
}

# 1. Load manifest.json (local file or remote GitHub Release)
$ManifestObj = $null
if (-not [string]::IsNullOrWhiteSpace($ManifestPath)) {
    if (-not (Test-Path -LiteralPath $ManifestPath -PathType Leaf)) {
        throw "Manifest file not found at: $ManifestPath"
    }
    $ManifestObj = Get-Content -LiteralPath $ManifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
} else {
    if ([string]::IsNullOrWhiteSpace($VersionTag)) {
        $Index = Invoke-RestMethod -Uri "$ReleaseBaseUrl/channels/index.json" -Headers $Headers -UseBasicParsing
        $ChannelsObj = Get-ObjPropValue $Index 'channels'
        $VersionTag = [string](Get-ObjPropValue $ChannelsObj 'stable')
        if ([string]::IsNullOrWhiteSpace($VersionTag)) {
            throw "No 'stable' release found in $ReleaseBaseUrl/channels/index.json."
        }
    }
    $VersionTag = $VersionTag.Trim()
    $ManifestObj = Invoke-RestMethod -Uri "$ReleaseBaseUrl/$VersionTag/manifest.json" -Headers $Headers -UseBasicParsing
}

$ProductNode = Get-ObjPropValue $ManifestObj 'nikrun-cli'
if ($null -eq $ProductNode) {
    throw "manifest.json does not contain a 'nikrun-cli' root entry."
}

$ManifestTag = [string](Get-ObjPropValue $ProductNode 'version')
if ([string]::IsNullOrWhiteSpace($ManifestTag)) {
    $ManifestTag = [string](Get-ObjPropValue $ProductNode 'versionTag')
}
if (-not [string]::IsNullOrWhiteSpace($VersionTag)) {
    $ResolvedTag = $VersionTag.Trim()
} elseif (-not [string]::IsNullOrWhiteSpace($ManifestTag)) {
    $ResolvedTag = $ManifestTag.Trim()
} else {
    throw "Unable to determine release version tag from manifest.json (pass -VersionTag explicitly)."
}

if ((-not $AllowPrerelease.IsPresent) -and ($ResolvedTag -match '-channel\.insider$')) {
    throw "Refusing to generate stable WinGet manifests for insider release '$ResolvedTag' (pass -AllowPrerelease for local testing)."
}

if ([string]::IsNullOrWhiteSpace($PackageVersion)) {
    if ($ResolvedTag -match '^v?([0-9]+\.[0-9]+\.[0-9]+)') {
        $PackageVersion = $Matches[1]
    } else {
        $PackageVersion = ($ResolvedTag -replace '^[vV]', '').Trim()
    }
}
if ($PackageVersion -notmatch '^[0-9]+\.[0-9]+\.[0-9]+(\.[0-9]+)?$') {
    throw "Invalid WinGet PackageVersion '$PackageVersion' (expected numeric MAJOR.MINOR.PATCH[.BUILD])."
}

if ([string]::IsNullOrWhiteSpace($ReleaseDate)) {
    $RawDate = [string](Get-ObjPropValue $ProductNode 'releasedAtUtc')
    if ([string]::IsNullOrWhiteSpace($RawDate)) {
        $RawDate = [string](Get-ObjPropValue $ProductNode 'builtAtUtc')
    }
    $ParsedDto = [DateTimeOffset]::MinValue
    if ((-not [string]::IsNullOrWhiteSpace($RawDate)) -and
        [DateTimeOffset]::TryParse($RawDate, [System.Globalization.CultureInfo]::InvariantCulture,
            [System.Globalization.DateTimeStyles]::AssumeUniversal, [ref]$ParsedDto)) {
        $ReleaseDate = $ParsedDto.UtcDateTime.ToString('yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture)
    } else {
        $ReleaseDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture)
    }
}

# 2. Extract and validate Windows x64 + arm64 installer URLs and uppercase SHA-256 digests
$DownloadsNode = Get-ObjPropValue $ProductNode 'downloads'
if ($null -eq $DownloadsNode) {
    throw "manifest.json is missing 'nikrun-cli.downloads'."
}

function Resolve-WinGetArchEntry {
    param(
        [Parameter(Mandatory)] [string]$Triplet,
        [Parameter(Mandatory)] [string]$WingetArch
    )
    $Entry = Get-ObjPropValue $DownloadsNode $Triplet
    if ($null -eq $Entry) {
        throw "manifest.json is missing required Windows target '$Triplet' for WinGet architecture '$WingetArch'."
    }
    $RawUrl = ([string](Get-ObjPropValue $Entry 'url')).Trim()
    if ([string]::IsNullOrWhiteSpace($RawUrl)) {
        $RawUrl = "nikrun-cli-$ResolvedTag-$Triplet.zip"
    }
    $FullUrl = if ($RawUrl -match '^https?://') {
        $RawUrl
    } else {
        "$ReleaseBaseUrl/$ResolvedTag/$RawUrl"
    }

    $RawSha = ([string](Get-ObjPropValue $Entry 'sha256')).Trim().ToUpperInvariant()
    if ($RawSha -notmatch '^[0-9A-F]{64}$') {
        throw "Invalid SHA-256 digest '$RawSha' for target '$Triplet' in manifest.json."
    }

    return [PSCustomObject]@{
        Architecture    = $WingetArch
        InstallerUrl    = $FullUrl
        InstallerSha256 = $RawSha
    }
}

$X64Installer   = Resolve-WinGetArchEntry -Triplet 'x86_64-win64'  -WingetArch 'x64'
$Arm64Installer = Resolve-WinGetArchEntry -Triplet 'aarch64-win64' -WingetArch 'arm64'

# 3. Compute winget-pkgs directory layout: manifests/<firstLetterLower>/<Publisher>/<Package>/.../<PackageVersion>
$IdSegments = @($PackageIdentifier.Split('.'))
if ($IdSegments.Count -lt 2) {
    throw "Invalid PackageIdentifier '$PackageIdentifier' (expected Publisher.Package format)."
}
$PartitionLetter = $IdSegments[0].Substring(0, 1).ToLowerInvariant()
$RelativeManifestDir = (@('manifests', $PartitionLetter) + $IdSegments + @($PackageVersion)) -join '/'

$ResolvedOutRoot = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutRoot)
$TargetManifestDir = Join-Path $ResolvedOutRoot ($RelativeManifestDir -replace '/', [System.IO.Path]::DirectorySeparatorChar)
New-Item -ItemType Directory -Force -Path $TargetManifestDir | Out-Null

$ReleaseNotesUrl = "https://github.com/$Repository/releases/tag/$ResolvedTag"

# 4. Emit the three canonical WinGet 1.9.0 YAML manifests (UTF-8 without BOM, LF line endings)
$VersionYaml = @(
    '# yaml-language-server: $schema=https://aka.ms/winget-manifest.version.1.9.0.schema.json'
    ''
    "PackageIdentifier: $PackageIdentifier"
    "PackageVersion: $PackageVersion"
    'DefaultLocale: en-US'
    'ManifestType: version'
    'ManifestVersion: 1.9.0'
    ''
) -join "`n"

$InstallerYaml = @(
    '# yaml-language-server: $schema=https://aka.ms/winget-manifest.installer.1.9.0.schema.json'
    ''
    "PackageIdentifier: $PackageIdentifier"
    "PackageVersion: $PackageVersion"
    'InstallerType: zip'
    'NestedInstallerType: exe'
    'NestedInstallerFiles:'
    '  - RelativeFilePath: nik.exe'
    'Scope: user'
    'InstallModes:'
    '  - interactive'
    '  - silent'
    '  - silentWithProgress'
    'InstallerSwitches:'
    '  Silent: self install --quiet'
    '  SilentWithProgress: self install'
    '  Interactive: self install'
    '  InstallLocation: --nikrun-home "<INSTALLPATH>"'
    'UpgradeBehavior: install'
    'Commands:'
    '  - nik'
    "ReleaseDate: $ReleaseDate"
    'AppsAndFeaturesEntries:'
    '  - DisplayName: Nikrun CLI'
    '    Publisher: Nikrun'
    "    DisplayVersion: $PackageVersion"
    'Installers:'
    "  - Architecture: $($X64Installer.Architecture)"
    "    InstallerUrl: $($X64Installer.InstallerUrl)"
    "    InstallerSha256: $($X64Installer.InstallerSha256)"
    "  - Architecture: $($Arm64Installer.Architecture)"
    "    InstallerUrl: $($Arm64Installer.InstallerUrl)"
    "    InstallerSha256: $($Arm64Installer.InstallerSha256)"
    'ManifestType: installer'
    'ManifestVersion: 1.9.0'
    ''
) -join "`n"

$LocaleYaml = @(
    '# yaml-language-server: $schema=https://aka.ms/winget-manifest.defaultLocale.1.9.0.schema.json'
    ''
    "PackageIdentifier: $PackageIdentifier"
    "PackageVersion: $PackageVersion"
    'PackageLocale: en-US'
    'Publisher: Nikrun'
    'PublisherUrl: https://nikrun.dev'
    "PublisherSupportUrl: https://github.com/$Repository/issues"
    'Author: Nikrun'
    'PackageName: Nikrun CLI'
    'PackageUrl: https://nikrun.dev'
    'License: GPL-3.0-or-later'
    "LicenseUrl: https://github.com/$Repository/blob/main/LICENSE"
    'ShortDescription: Zero-config toolchain, SDK manager, nik.yaml build system, package manager, and LSP for Free Pascal.'
    'Moniker: nik'
    'Tags:'
    '  - compiler'
    '  - fpc'
    '  - freepascal'
    '  - lsp'
    '  - object-pascal'
    '  - pascal'
    '  - toolchain'
    "ReleaseNotesUrl: $ReleaseNotesUrl"
    'ManifestType: defaultLocale'
    'ManifestVersion: 1.9.0'
    ''
) -join "`n"

$Utf8NoBom = [System.Text.UTF8Encoding]::new($false)
[System.IO.File]::WriteAllText((Join-Path $TargetManifestDir "$PackageIdentifier.yaml"), $VersionYaml, $Utf8NoBom)
[System.IO.File]::WriteAllText((Join-Path $TargetManifestDir "$PackageIdentifier.installer.yaml"), $InstallerYaml, $Utf8NoBom)
[System.IO.File]::WriteAllText((Join-Path $TargetManifestDir "$PackageIdentifier.locale.en-US.yaml"), $LocaleYaml, $Utf8NoBom)

Write-Host "Generated WinGet 1.9.0 manifests for $PackageIdentifier $PackageVersion ($ResolvedTag):" -ForegroundColor Cyan
Write-Host "  Directory: $TargetManifestDir"
Write-Host "  x64:       $($X64Installer.InstallerUrl)"
Write-Host "  arm64:     $($Arm64Installer.InstallerUrl)"

# 5. Optional local schema & manifest validation via winget
if ($Validate.IsPresent) {
    $WingetCmd = Get-Command winget -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -eq $WingetCmd) {
        throw "winget executable not found on PATH; cannot run -Validate."
    }
    Write-Host "Validating WinGet manifests with winget..." -ForegroundColor Cyan
    $global:LASTEXITCODE = 0
    & $WingetCmd.Source validate --manifest $TargetManifestDir --disable-interactivity | ForEach-Object { Write-Host $_ }
    if ($LASTEXITCODE -ne 0) {
        throw "winget validate failed with exit code $LASTEXITCODE."
    }
    Write-Host "[OK] winget validate passed." -ForegroundColor Green
}

# 6. Optional automated fork + pull request submission to microsoft/winget-pkgs
if ($Submit.IsPresent) {
    $WingetToken = if (-not [string]::IsNullOrWhiteSpace($env:WINGET_GITHUB_TOKEN)) {
        $env:WINGET_GITHUB_TOKEN.Trim()
    } elseif (-not [string]::IsNullOrWhiteSpace($env:GH_TOKEN)) {
        $env:GH_TOKEN.Trim()
    } else {
        throw "WINGET_GITHUB_TOKEN (or GH_TOKEN) is required when -Submit is specified."
    }

    if (-not (Get-Command gh -ErrorAction SilentlyContinue)) {
        throw "GitHub CLI ('gh') is required for -Submit."
    }
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
        throw "Git ('git') is required for -Submit."
    }

    $PrevGhToken = $env:GH_TOKEN
    $WorkCloneDir = Join-Path ([System.IO.Path]::GetTempPath()) ("nikrun-winget-pr-" + [guid]::NewGuid().ToString('N'))
    try {
        $env:GH_TOKEN = $WingetToken
        $ActorLogin = (& gh api user --jq '.login').Trim()
        if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($ActorLogin)) {
            throw "Failed to query authenticated GitHub user via WINGET_GITHUB_TOKEN."
        }

        $ForkRepo = "$ActorLogin/winget-pkgs"
        & gh repo view $ForkRepo >$null 2>&1
        if ($LASTEXITCODE -ne 0) {
            Write-Host "Creating fork $ForkRepo from $UpstreamWingetRepo..." -ForegroundColor Cyan
            & gh repo fork $UpstreamWingetRepo --clone=false --default-branch-only | ForEach-Object { Write-Host $_ }
            if ($LASTEXITCODE -ne 0) {
                throw "Failed to fork $UpstreamWingetRepo into $ForkRepo."
            }
        } else {
            & gh repo sync $ForkRepo --source $UpstreamWingetRepo --branch master >$null 2>&1
        }

        $BranchName = ($PackageIdentifier.ToLowerInvariant().Replace('.', '-') + "-$PackageVersion")
        New-Item -ItemType Directory -Force -Path $WorkCloneDir | Out-Null

        $AuthedUpstreamUrl = "https://github.com/$UpstreamWingetRepo.git"
        $AuthedForkUrl = "https://x-access-token:$WingetToken@github.com/$ForkRepo.git"

        & git clone --filter=blob:none --no-checkout --depth 1 --branch master $AuthedUpstreamUrl $WorkCloneDir | ForEach-Object { Write-Host $_ }
        if ($LASTEXITCODE -ne 0) { throw "Sparse clone of $UpstreamWingetRepo failed." }

        & git -C $WorkCloneDir sparse-checkout init --cone | ForEach-Object { Write-Host $_ }
        & git -C $WorkCloneDir sparse-checkout set $RelativeManifestDir | ForEach-Object { Write-Host $_ }
        & git -C $WorkCloneDir checkout -b $BranchName | ForEach-Object { Write-Host $_ }
        if ($LASTEXITCODE -ne 0) { throw "Failed to create branch '$BranchName'." }

        $CloneManifestDir = Join-Path $WorkCloneDir ($RelativeManifestDir -replace '/', [System.IO.Path]::DirectorySeparatorChar)
        New-Item -ItemType Directory -Force -Path $CloneManifestDir | Out-Null
        Copy-Item -Path (Join-Path $TargetManifestDir '*.yaml') -Destination $CloneManifestDir -Force

        & git -C $WorkCloneDir config user.name $ActorLogin
        & git -C $WorkCloneDir config user.email "$ActorLogin@users.noreply.github.com"
        & git -C $WorkCloneDir add $RelativeManifestDir
        $CommitTitle = "New version: $PackageIdentifier version $PackageVersion"
        & git -C $WorkCloneDir commit -m $CommitTitle | ForEach-Object { Write-Host $_ }
        if ($LASTEXITCODE -ne 0) { throw "Failed to commit WinGet manifests." }

        & git -C $WorkCloneDir push --force $AuthedForkUrl "HEAD:refs/heads/$BranchName" | ForEach-Object { Write-Host $_ }
        if ($LASTEXITCODE -ne 0) { throw "Failed to push branch '$BranchName' to $ForkRepo." }

        $PrUrl = (& gh pr create `
            --repo $UpstreamWingetRepo `
            --base master `
            --head "${ActorLogin}:${BranchName}" `
            --title $CommitTitle `
            --body "Automated submission of **$PackageIdentifier** ``$PackageVersion`` (``$ResolvedTag``) from [$Repository]($ReleaseNotesUrl).").Trim()
        if ($LASTEXITCODE -ne 0) {
            throw "Failed to open pull request against $UpstreamWingetRepo."
        }
        Write-Host "[OK] Opened WinGet PR: $PrUrl" -ForegroundColor Green
    } finally {
        $env:GH_TOKEN = $PrevGhToken
        if (Test-Path -LiteralPath $WorkCloneDir) {
            Remove-Item -LiteralPath $WorkCloneDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

return $TargetManifestDir
