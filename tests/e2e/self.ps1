# nik self: install, update and uninstall of the running binary, and the WinGet manifests
$SelfUserHome = Join-Path $WorkDir 'self-e2e-user'
$SelfTestHome = Join-Path $SelfUserHome '.nikrun'
$SelfExeExt   = if ($IsWin) { '.exe' } else { '' }
$SelfBinPath  = [System.IO.Path]::Combine($SelfTestHome, 'bin', "nik$SelfExeExt")
New-Item -ItemType Directory -Force -Path $SelfUserHome | Out-Null

$PrevTestRegRoot = $env:NIKRUN_SELF_TEST_WIN_REG_ROOT
$PrevHomeEnv     = $env:HOME
$SelfRegSubKey   = "Software\NikrunSelfE2ETests\" + [guid]::NewGuid().ToString('N')
try {
    if ($IsWin) {
        $env:NIKRUN_SELF_TEST_WIN_REG_ROOT = $SelfRegSubKey
    } else {
        $env:HOME = $SelfUserHome
    }

    # 1. nik self install --json
    $selfInst = Invoke-Nik -NikHome $SelfTestHome -Arguments @('self', 'install', '--json')
    $selfInstObj = $selfInst.Output | ConvertFrom-Json
    Assert-True ($selfInst.ExitCode -eq 0 -and $selfInstObj.success -eq $true -and $selfInstObj.pathUpdated -eq $true -and (Test-Path -LiteralPath $SelfBinPath -PathType Leaf)) 'nik self install installs nik into <NikrunHome>/bin and updates isolated user PATH'

    # 2. Running installed binary updates itself in-place via local file:// release feed
    $SelfFeedDir = Join-Path $WorkDir 'self-feed'
    $SelfUpdateTag = 'v99.42.0-build.777-channel.stable'
    $SelfChannelsDir = Join-Path $SelfFeedDir 'channels'
    $SelfReleaseDir  = Join-Path $SelfFeedDir $SelfUpdateTag
    New-Item -ItemType Directory -Force -Path $SelfChannelsDir, $SelfReleaseDir | Out-Null

    $VerInfoJson = ((& $SelfBinPath --no-color --nikrun-home $SelfTestHome self version --json) | Out-String).Trim() | ConvertFrom-Json
    $HostTriplet = "$($VerInfoJson.cpu)-$($VerInfoJson.os)"
    $SelfZipName = "nikrun-cli-$SelfUpdateTag-$HostTriplet.zip"
    $SelfZipPath = Join-Path $SelfReleaseDir $SelfZipName
    Compress-Archive -LiteralPath $NikExe -DestinationPath $SelfZipPath -Force
    $SelfZipSha  = (Get-FileHash -LiteralPath $SelfZipPath -Algorithm SHA256).Hash.ToLowerInvariant()
    $SelfZipSize = (Get-Item -LiteralPath $SelfZipPath).Length

    $SelfIndexJson = @{
        schemaVersion = 1
        channels      = @{ stable = $SelfUpdateTag }
        releases      = @(@{ tag = $SelfUpdateTag; version = '99.42.0'; channel = 'stable' })
    } | ConvertTo-Json -Depth 5
    [System.IO.File]::WriteAllText((Join-Path $SelfChannelsDir 'index.json'), $SelfIndexJson, [System.Text.UTF8Encoding]::new($false))

    $SelfManifestJson = @{
        'nikrun-cli' = @{
            version   = $SelfUpdateTag
            downloads = @{
                $HostTriplet = @{
                    url    = $SelfZipName
                    size   = $SelfZipSize
                    sha256 = $SelfZipSha
                }
            }
        }
    } | ConvertTo-Json -Depth 6
    [System.IO.File]::WriteAllText((Join-Path $SelfReleaseDir 'manifest.json'), $SelfManifestJson, [System.Text.UTF8Encoding]::new($false))

    $SelfFeedUri = ([System.Uri]::new($SelfFeedDir)).AbsoluteUri.TrimEnd('/')
    $prevErr = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $updOut = ((& $SelfBinPath --no-color --nikrun-home $SelfTestHome self update --base-url $SelfFeedUri --channel stable --json 2>&1) | Out-String).Trim()
    $updCode = $LASTEXITCODE
    $ErrorActionPreference = $prevErr
    $updObj = $updOut | ConvertFrom-Json
    Assert-True ($updCode -eq 0 -and $updObj.success -eq $true -and $updObj.updated -eq $true -and (Test-Path -LiteralPath $SelfBinPath -PathType Leaf)) 'Running nik binary updates itself in-place via nik self update'

    # 3. Running installed binary uninstalls itself cleanly (keeping data on --quiet, purging on --purge)
    New-Item -ItemType Directory -Force -Path (Join-Path $SelfTestHome 'sdk') | Out-Null
    $SelfMarkerFile = [System.IO.Path]::Combine($SelfTestHome, 'sdk', 'marker.txt')
    [System.IO.File]::WriteAllText($SelfMarkerFile, 'keep-me', [System.Text.UTF8Encoding]::new($false))
    $prevErr = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $uninstKeepOut = ((& $SelfBinPath --no-color --nikrun-home $SelfTestHome self uninstall --quiet --json 2>&1) | Out-String).Trim()
    $uninstKeepCode = $LASTEXITCODE
    $ErrorActionPreference = $prevErr
    $uninstKeepObj = $uninstKeepOut | ConvertFrom-Json
    Assert-True ($uninstKeepCode -eq 0 -and $uninstKeepObj.binaryRemoved -eq $true -and $uninstKeepObj.keptData -eq $true -and (-not (Test-Path -LiteralPath $SelfBinPath)) -and (Test-Path -LiteralPath $SelfMarkerFile)) 'Running nik binary removes itself synchronously on nik self uninstall --quiet while preserving SDK data'

    $reInst = Invoke-Nik -NikHome $SelfTestHome -Arguments @('self', 'install', '--json')
    Assert-True ($reInst.ExitCode -eq 0 -and (Test-Path -LiteralPath $SelfBinPath -PathType Leaf)) 'Re-installed nik binary for --purge uninstall test'
    $prevErr = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $uninstPurgeOut = ((& $SelfBinPath --no-color --nikrun-home $SelfTestHome self uninstall --purge --quiet --json 2>&1) | Out-String).Trim()
    $uninstPurgeCode = $LASTEXITCODE
    $ErrorActionPreference = $prevErr
    $uninstPurgeObj = $uninstPurgeOut | ConvertFrom-Json
    Assert-True ($uninstPurgeCode -eq 0 -and $uninstPurgeObj.purged -eq $true -and (-not (Test-Path -LiteralPath $SelfTestHome))) 'Running nik binary purges entire NikrunHome synchronously on nik self uninstall --purge'

    if ($IsWin) {
        # Also exercise the cross-volume fallback explicitly when %TEMP% cannot receive same-volume MoveFileExW
        $reInstCross = Invoke-Nik -NikHome $SelfTestHome -Arguments @('self', 'install', '--json')
        New-Item -ItemType Directory -Force -Path (Join-Path $SelfTestHome 'sdk') | Out-Null
        [System.IO.File]::WriteAllText([System.IO.Path]::Combine($SelfTestHome, 'sdk', 'marker.txt'), 'purge-cross-vol', [System.Text.UTF8Encoding]::new($false))
        $PrevTmp = $env:TMP
        $PrevTemp = $env:TEMP
        $prevErr = $ErrorActionPreference
        try {
            $UnreachableTemp = Join-Path $WorkDir '__nonexistent_cross_volume_temp__\sub'
            $env:TMP = $UnreachableTemp
            $env:TEMP = $UnreachableTemp
            $ErrorActionPreference = 'Continue'
            $crossPurgeOut = ((& $SelfBinPath --no-color --nikrun-home $SelfTestHome self uninstall --purge --quiet --json 2>&1) | Out-String).Trim()
            $crossPurgeCode = $LASTEXITCODE
        } finally {
            $ErrorActionPreference = $prevErr
            $env:TMP = $PrevTmp
            $env:TEMP = $PrevTemp
        }
        $crossPurgeObj = $crossPurgeOut | ConvertFrom-Json
        Assert-True ($reInstCross.ExitCode -eq 0 -and $crossPurgeCode -eq 0 -and $crossPurgeObj.purged -eq $true -and (-not (Test-Path -LiteralPath $SelfTestHome))) 'Running nik binary purges NikrunHome synchronously across volumes on Windows'
    }
} finally {
    $env:NIKRUN_SELF_TEST_WIN_REG_ROOT = $PrevTestRegRoot
    $env:HOME = $PrevHomeEnv
    if ($IsWin) {
        Remove-Item -Path ("HKCU:\" + $SelfRegSubKey) -Recurse -Force -ErrorAction SilentlyContinue
        $SelfRegParent = "HKCU:\Software\NikrunSelfE2ETests"
        if ((Test-Path $SelfRegParent) -and @(Get-ChildItem $SelfRegParent -ErrorAction SilentlyContinue).Count -eq 0) {
            Remove-Item -Path $SelfRegParent -Force -ErrorAction SilentlyContinue
        }
    }
}

# 4. WinGet 1.9.0 manifest generator produces valid x64 + arm64 NestedInstallerType: exe manifests
$WingetFixturePath = Join-Path $WorkDir 'winget-fixture-manifest.json'
$WingetOutDir      = Join-Path $WorkDir 'winget-out'
$WingetFixtureJson = @{
    'nikrun-cli' = @{
        version       = 'v0.12.0-build.42-channel.stable'
        releasedAtUtc = '2026-12-18T10:00:00Z'
        downloads     = @{
            'x86_64-win64'  = @{ url = 'nikrun-cli-v0.12.0-build.42-channel.stable-x86_64-win64.zip';  size = 5000000; sha256 = '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef' }
            'aarch64-win64' = @{ url = 'nikrun-cli-v0.12.0-build.42-channel.stable-aarch64-win64.zip'; size = 4900000; sha256 = 'fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210' }
        }
    }
} | ConvertTo-Json -Depth 6
[System.IO.File]::WriteAllText($WingetFixturePath, $WingetFixtureJson, [System.Text.UTF8Encoding]::new($false))
$GenWingetDir = & (Join-Path $RepoRoot 'scripts/new-winget-manifest.ps1') -ManifestPath $WingetFixturePath -OutRoot $WingetOutDir
$InstallerYamlText = [System.IO.File]::ReadAllText((Join-Path $GenWingetDir 'Nikrun.Cli.installer.yaml'))
Assert-True ((Test-Path -LiteralPath (Join-Path $GenWingetDir 'Nikrun.Cli.yaml')) -and (Test-Path -LiteralPath (Join-Path $GenWingetDir 'Nikrun.Cli.locale.en-US.yaml')) -and ($InstallerYamlText -match 'NestedInstallerType: exe') -and ($InstallerYamlText -match 'Silent: self install --quiet')) 'new-winget-manifest.ps1 generates multi-arch WinGet 1.9.0 manifests invoking nik self install'
