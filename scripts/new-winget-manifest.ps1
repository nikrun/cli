<#
.SYNOPSIS
    Generates (and optionally validates or submits) Microsoft WinGet 1.28.0 manifests for Nikrun CLI (Nikrun.Cli).

.DESCRIPTION
    Reads a Nikrun CLI release manifest.json (from a local -ManifestPath or fetched from GitHub Releases via
    -VersionTag / the 'stable' channel index), verifies that both x86_64-win64 (x64) and aarch64-win64 (arm64)
    archives and SHA-256 digests are present, and writes the multi-file WinGet 1.28.0 manifests under:
      <OutRoot>/manifests/n/Nikrun/Cli/<PackageVersion>/

    Because nik.exe includes 'nik self install' and 'nik self uninstall', the installer manifest uses
    InstallerType: zip + NestedInstallerType: exe so WinGet installs strictly into ~/.nikrun/bin/nik.exe
    (identical to install.ps1 and manual archive installs).

    With -Validate, runs 'winget validate --manifest <dir>'.
    With -Submit, commits the manifests to a fork of microsoft/winget-pkgs and opens a pull request (or updates
    an already open pull request for the package in-place) using the GitHub CLI ('gh') authenticated via
    WINGET_GITHUB_TOKEN (or GH_TOKEN).

.EXAMPLE
    .\scripts\new-winget-manifest.ps1 -ManifestPath .\artifacts\manifest.json
    .\scripts\new-winget-manifest.ps1 -VersionTag v0.12.0 -Validate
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
    [string]$ForkOwner = 'nikrun',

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
if ($ResolvedTag -notmatch '^[vV]') {
    $ResolvedTag = "v$ResolvedTag"
} else {
    $ResolvedTag = 'v' + $ResolvedTag.Substring(1)
}

if ((-not $AllowPrerelease.IsPresent) -and ($ResolvedTag -notmatch '^v(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)$')) {
    throw "Refusing to generate stable WinGet manifests for pre-release '$ResolvedTag' (pass -AllowPrerelease for local testing)."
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
    $RawDateVal = Get-ObjPropValue $ProductNode 'published_at'
    if ($null -eq $RawDateVal) {
        $RawDateVal = Get-ObjPropValue $ProductNode 'releasedAtUtc'
    }
    if ($null -eq $RawDateVal) {
        $RawDateVal = Get-ObjPropValue $ProductNode 'builtAtUtc'
    }
    $ParsedDto = [DateTimeOffset]::MinValue
    if ($RawDateVal -is [DateTimeOffset]) {
        $ReleaseDate = $RawDateVal.UtcDateTime.ToString('yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture)
    } elseif ($RawDateVal -is [DateTime]) {
        $ReleaseDate = $RawDateVal.ToUniversalTime().ToString('yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture)
    } elseif ((-not [string]::IsNullOrWhiteSpace([string]$RawDateVal)) -and
        [DateTimeOffset]::TryParse([string]$RawDateVal, [System.Globalization.CultureInfo]::InvariantCulture,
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

# 4. Emit the three canonical WinGet 1.28.0 YAML manifests (UTF-8 without BOM, LF line endings)
$ManifestSchemaVersion = '1.28.0'

$VersionYaml = @(
    "# yaml-language-server: `$schema=https://aka.ms/winget-manifest.version.$ManifestSchemaVersion.schema.json"
    ''
    "PackageIdentifier: $PackageIdentifier"
    "PackageVersion: $PackageVersion"
    'DefaultLocale: en-US'
    'ManifestType: version'
    "ManifestVersion: $ManifestSchemaVersion"
    ''
) -join "`n"

$InstallerYaml = @(
    "# yaml-language-server: `$schema=https://aka.ms/winget-manifest.installer.$ManifestSchemaVersion.schema.json"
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
    "ManifestVersion: $ManifestSchemaVersion"
    ''
) -join "`n"

$LocaleYaml = @(
    "# yaml-language-server: `$schema=https://aka.ms/winget-manifest.defaultLocale.$ManifestSchemaVersion.schema.json"
    ''
    "PackageIdentifier: $PackageIdentifier"
    "PackageVersion: $PackageVersion"
    'PackageLocale: en-US'
    'Publisher: Nikrun'
    'PublisherUrl: https://nikrun.dev'
    "PublisherSupportUrl: https://github.com/$Repository/issues"
    'PrivacyUrl: https://nikrun.dev/docs/reference/privacy'
    'Author: Nikrun'
    'PackageName: Nikrun CLI'
    'PackageUrl: https://nikrun.dev'
    'License: GPL-3.0-or-later'
    "LicenseUrl: https://github.com/$Repository/blob/main/LICENSE"
    'Copyright: Copyright (c) The Nikrun Contributors'
    'ShortDescription: Zero-config toolchain, SDK manager, nik.yaml build system, package manager, and LSP for Free Pascal.'
    'Description: |-'
    '  Standalone toolchain, SDK manager, nik.yaml build system, package manager, test runner, and JSON-RPC servers (Language Server, Debug Adapter, and Model Context Protocol) for Free Pascal & Object Pascal, running in user scope (~/.nikrun).'
    '  Builds, test runs, and editor or agent servers operate locally offline without telemetry or background network checks; outbound HTTPS and Git connections occur only when directly invoked to download portable SDKs (nik sdk), declared packages (nik pkg), or CLI updates (nik self update).'
    'Moniker: nik'
    'Tags:'
    '  - compiler'
    '  - fpc'
    '  - freepascal'
    '  - lsp'
    '  - object-pascal'
    '  - pascal'
    '  - toolchain'
    'Documentations:'
    '  - DocumentLabel: Documentation'
    '    DocumentUrl: https://nikrun.dev/docs/'
    "ReleaseNotesUrl: $ReleaseNotesUrl"
    'ManifestType: defaultLocale'
    "ManifestVersion: $ManifestSchemaVersion"
    ''
) -join "`n"

$Utf8NoBom = [System.Text.UTF8Encoding]::new($false)
[System.IO.File]::WriteAllText((Join-Path $TargetManifestDir "$PackageIdentifier.yaml"), $VersionYaml, $Utf8NoBom)
[System.IO.File]::WriteAllText((Join-Path $TargetManifestDir "$PackageIdentifier.installer.yaml"), $InstallerYaml, $Utf8NoBom)
[System.IO.File]::WriteAllText((Join-Path $TargetManifestDir "$PackageIdentifier.locale.en-US.yaml"), $LocaleYaml, $Utf8NoBom)

Write-Host "Generated WinGet $ManifestSchemaVersion manifests for $PackageIdentifier $PackageVersion ($ResolvedTag):" -ForegroundColor Cyan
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
    & $WingetCmd.Source validate --manifest $TargetManifestDir --ignore-warnings --disable-interactivity | ForEach-Object { Write-Host $_ }
    if ($LASTEXITCODE -ne 0) {
        throw "winget validate failed with exit code $LASTEXITCODE."
    }
    Write-Host "[OK] winget validate passed." -ForegroundColor Green
}

# 6. Optional automated fork + pull request submission to microsoft/winget-pkgs (via GitHub Git Data API; zero clone)
if ($Submit.IsPresent) {
    if (-not (Get-Command gh -ErrorAction SilentlyContinue)) {
        throw "GitHub CLI ('gh') is required for -Submit."
    }

    function Invoke-NativeChecked {
        param(
            [Parameter(Mandatory)] [string]$Exe,
            [Parameter(Mandatory)] [string[]]$Arguments,
            [Parameter(Mandatory)] [string]$ErrorMessage,
            [switch]$CaptureStdout
        )
        $prevErr = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        $global:LASTEXITCODE = 0
        if ($CaptureStdout.IsPresent) {
            $stdoutLines = & $Exe @Arguments
            $code = $LASTEXITCODE
            $ErrorActionPreference = $prevErr
            if ($code -ne 0) {
                throw "$ErrorMessage (exit $code)"
            }
            return (($stdoutLines | ForEach-Object { "$_" }) -join "`n").Trim()
        } else {
            $allLines = & $Exe @Arguments 2>&1
            $code = $LASTEXITCODE
            $ErrorActionPreference = $prevErr
            foreach ($line in @($allLines)) {
                Write-Host "$line"
            }
            if ($code -ne 0) {
                throw "$ErrorMessage (exit $code)"
            }
        }
    }

    $WingetToken = if (-not [string]::IsNullOrWhiteSpace($env:WINGET_GITHUB_TOKEN)) {
        $env:WINGET_GITHUB_TOKEN.Trim()
    } elseif (-not [string]::IsNullOrWhiteSpace($env:GH_TOKEN)) {
        $env:GH_TOKEN.Trim()
    } else {
        $prevErr = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        $ghTok = ((& gh auth token 2>$null) | Out-String).Trim()
        $ghTokCode = $LASTEXITCODE
        $ErrorActionPreference = $prevErr
        if ($ghTokCode -eq 0 -and -not [string]::IsNullOrWhiteSpace($ghTok)) {
            $ghTok
        } else {
            throw "WINGET_GITHUB_TOKEN, GH_TOKEN, or an authenticated 'gh auth login' session is required when -Submit is specified."
        }
    }

    $PrevGhToken = $env:GH_TOKEN
    $PayloadWorkDir = Join-Path ([System.IO.Path]::GetTempPath()) ("nikrun-winget-api-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force -Path $PayloadWorkDir | Out-Null
    try {
        $env:GH_TOKEN = $WingetToken
        $UserJson = Invoke-NativeChecked -Exe 'gh' -Arguments @('api', 'user') -ErrorMessage 'Failed to query authenticated GitHub user' -CaptureStdout
        $UserObj = $UserJson | ConvertFrom-Json
        $ActorLogin = ([string]$UserObj.login).Trim()
        if ([string]::IsNullOrWhiteSpace($ActorLogin)) {
            throw "Authenticated GitHub user login is empty."
        }

        $ResolvedForkOwner = if (-not [string]::IsNullOrWhiteSpace($ForkOwner)) {
            $ForkOwner.Trim()
        } else {
            $ActorLogin
        }
        $ForkRepo = "$ResolvedForkOwner/winget-pkgs"

        $prevErr = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        & gh repo view $ForkRepo --json nameWithOwner >$null 2>&1
        $forkExists = ($LASTEXITCODE -eq 0)
        $ErrorActionPreference = $prevErr

        if (-not $forkExists) {
            Write-Host "Creating fork $ForkRepo from $UpstreamWingetRepo..." -ForegroundColor Cyan
            $forkArgs = @('repo', 'fork', $UpstreamWingetRepo, '--clone=false', '--default-branch-only')
            if ($ResolvedForkOwner -ine $ActorLogin) {
                $forkArgs += @('--org', $ResolvedForkOwner)
            }
            Invoke-NativeChecked -Exe 'gh' -Arguments $forkArgs -ErrorMessage "Failed to fork $UpstreamWingetRepo into $ForkRepo"

            $forkReady = $false
            for ($attempt = 1; $attempt -le 20; $attempt++) {
                $prevErr = $ErrorActionPreference
                $ErrorActionPreference = 'Continue'
                & gh api "repos/$ForkRepo/git/ref/heads/master" >$null 2>&1
                $viewCode = $LASTEXITCODE
                $ErrorActionPreference = $prevErr
                if ($viewCode -eq 0) {
                    $forkReady = $true
                    break
                }
                Start-Sleep -Seconds 2
            }
            if (-not $forkReady) {
                throw "Timed out waiting for newly created fork '$ForkRepo' to become ready on GitHub."
            }
        } else {
            $prevErr = $ErrorActionPreference
            $ErrorActionPreference = 'Continue'
            & gh repo sync $ForkRepo --source $UpstreamWingetRepo --branch master >$null 2>&1
            $ErrorActionPreference = $prevErr
        }

        $BranchPrefix = $PackageIdentifier.ToLowerInvariant().Replace('.', '-')
        $BranchName   = "$BranchPrefix-$PackageVersion"
        $CommitTitle  = "New version: $PackageIdentifier version $PackageVersion"
        $PrBody       = "Automated submission of **$PackageIdentifier** ``$PackageVersion`` (``$ResolvedTag``) from [$Repository]($ReleaseNotesUrl)."

        # Reuse an already open PR for this package from ForkOwner if one exists; otherwise open a new PR
        $ExistingPr = $null
        $OpenPrsJson = Invoke-NativeChecked -Exe 'gh' -Arguments @(
            'pr', 'list',
            '--repo', $UpstreamWingetRepo,
            '--state', 'open',
            '--search', $PackageIdentifier,
            '--limit', '20',
            '--json', 'number,url,headRefName,headRepositoryOwner'
        ) -ErrorMessage "Failed to check open pull requests on $UpstreamWingetRepo" -CaptureStdout
        $OpenPrs = @($OpenPrsJson | ConvertFrom-Json) | Where-Object {
            ($null -ne $_.headRepositoryOwner) -and
            ([string]$_.headRepositoryOwner.login -ieq $ResolvedForkOwner) -and
            ([string]$_.headRefName -like "$BranchPrefix-*")
        }
        if ($OpenPrs.Count -gt 0) {
            $ExistingPr = $OpenPrs | Sort-Object number | Select-Object -First 1
            $BranchName = ([string]$ExistingPr.headRefName).Trim()
        }

        # Resolve latest master commit & base tree SHA directly on GitHub (no local clone of winget-pkgs needed)
        $RefObj = (Invoke-NativeChecked -Exe 'gh' -Arguments @('api', "repos/$ForkRepo/git/ref/heads/master") -ErrorMessage "Failed to read master ref on $ForkRepo" -CaptureStdout) | ConvertFrom-Json
        $BaseCommitSha = [string]$RefObj.object.sha

        $BaseCommitObj = (Invoke-NativeChecked -Exe 'gh' -Arguments @('api', "repos/$ForkRepo/git/commits/$BaseCommitSha") -ErrorMessage "Failed to read base commit $BaseCommitSha" -CaptureStdout) | ConvertFrom-Json
        $BaseTreeSha = [string]$BaseCommitObj.tree.sha

        $TreeItems = @()
        foreach ($yamlFile in @(Get-ChildItem -LiteralPath $TargetManifestDir -Filter '*.yaml' | Sort-Object Name)) {
            $TreeItems += [ordered]@{
                path    = "$RelativeManifestDir/$($yamlFile.Name)"
                mode    = '100644'
                type    = 'blob'
                content = [System.IO.File]::ReadAllText($yamlFile.FullName, [System.Text.Encoding]::UTF8)
            }
        }

        $TreePayloadFile = Join-Path $PayloadWorkDir 'tree.json'
        $TreePayloadJson = ([ordered]@{
            base_tree = $BaseTreeSha
            tree      = $TreeItems
        } | ConvertTo-Json -Depth 6)
        [System.IO.File]::WriteAllText($TreePayloadFile, $TreePayloadJson, $Utf8NoBom)

        $CreatedTreeObj = (Invoke-NativeChecked -Exe 'gh' -Arguments @('api', '--method', 'POST', "repos/$ForkRepo/git/trees", '--input', $TreePayloadFile) -ErrorMessage "Failed to create Git tree on $ForkRepo" -CaptureStdout) | ConvertFrom-Json
        $NewTreeSha = [string]$CreatedTreeObj.sha

        $CommitPayloadFile = Join-Path $PayloadWorkDir 'commit.json'
        $CommitPayloadJson = ([ordered]@{
            message = $CommitTitle
            tree    = $NewTreeSha
            parents = @($BaseCommitSha)
        } | ConvertTo-Json -Depth 5)
        [System.IO.File]::WriteAllText($CommitPayloadFile, $CommitPayloadJson, $Utf8NoBom)

        $CreatedCommitObj = (Invoke-NativeChecked -Exe 'gh' -Arguments @('api', '--method', 'POST', "repos/$ForkRepo/git/commits", '--input', $CommitPayloadFile) -ErrorMessage "Failed to create Git commit on $ForkRepo" -CaptureStdout) | ConvertFrom-Json
        $NewCommitSha = [string]$CreatedCommitObj.sha

        # Create or force-update branch ref on ForkRepo
        $prevErr = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        & gh api "repos/$ForkRepo/git/ref/heads/$BranchName" >$null 2>&1
        $branchExists = ($LASTEXITCODE -eq 0)
        $ErrorActionPreference = $prevErr

        $RefPayloadFile = Join-Path $PayloadWorkDir 'ref.json'
        if ($branchExists) {
            $RefPayloadJson = ([ordered]@{ sha = $NewCommitSha; force = $true } | ConvertTo-Json -Depth 3)
            [System.IO.File]::WriteAllText($RefPayloadFile, $RefPayloadJson, $Utf8NoBom)
            [void](Invoke-NativeChecked -Exe 'gh' -Arguments @('api', '--method', 'PATCH', "repos/$ForkRepo/git/refs/heads/$BranchName", '--input', $RefPayloadFile) -ErrorMessage "Failed to update branch '$BranchName' on $ForkRepo" -CaptureStdout)
        } else {
            $RefPayloadJson = ([ordered]@{ ref = "refs/heads/$BranchName"; sha = $NewCommitSha } | ConvertTo-Json -Depth 3)
            [System.IO.File]::WriteAllText($RefPayloadFile, $RefPayloadJson, $Utf8NoBom)
            [void](Invoke-NativeChecked -Exe 'gh' -Arguments @('api', '--method', 'POST', "repos/$ForkRepo/git/refs", '--input', $RefPayloadFile) -ErrorMessage "Failed to create branch '$BranchName' on $ForkRepo" -CaptureStdout)
        }
        Write-Host "Committed and pushed '$BranchName' ($($NewCommitSha.Substring(0, 8))) to $ForkRepo via GitHub API." -ForegroundColor Cyan

        if ($null -ne $ExistingPr) {
            $EditBody = "$PrBody`n`n###### Microsoft Reviewers: [Open in CodeFlow](https://microsoft.github.io/open-pr/?codeflow=$($ExistingPr.url))"
            [void](Invoke-NativeChecked -Exe 'gh' -Arguments @(
                'pr', 'edit', "$($ExistingPr.number)",
                '--repo', $UpstreamWingetRepo,
                '--title', $CommitTitle,
                '--body', $EditBody
            ) -ErrorMessage "Failed to update pull request #$($ExistingPr.number) on $UpstreamWingetRepo" -CaptureStdout)
            Write-Host "[OK] Updated existing WinGet PR #$($ExistingPr.number): $($ExistingPr.url)" -ForegroundColor Green
        } else {
            $PrUrl = Invoke-NativeChecked -Exe 'gh' -Arguments @(
                'pr', 'create',
                '--repo', $UpstreamWingetRepo,
                '--base', 'master',
                '--head', "${ResolvedForkOwner}:${BranchName}",
                '--title', $CommitTitle,
                '--body', $PrBody
            ) -ErrorMessage "Failed to open pull request against $UpstreamWingetRepo" -CaptureStdout
            Write-Host "[OK] Opened WinGet PR: $PrUrl" -ForegroundColor Green
        }
    } finally {
        $env:GH_TOKEN = $PrevGhToken
        if (Test-Path -LiteralPath $PayloadWorkDir) {
            Remove-Item -LiteralPath $PayloadWorkDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

return $TargetManifestDir
