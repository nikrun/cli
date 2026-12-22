# nik sdk: list, install, update, info and uninstall with mock SDKs from the mock server. The checks build on each
# other: one NIKRUN_HOME goes through the whole life of its SDKs.
$TestHome = New-TestHome 'sdk-home'

# Empty local list & verify nik sdk default is removed
$emptyJson = (Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'list', '--json')).Output | ConvertFrom-Json
Assert-True ($null -eq $emptyJson.PSObject.Properties['defaultSdkId'] -and $emptyJson.sdks.Count -eq 0 -and $emptyJson.totalSizeBytes -eq 0) 'nik sdk list --json reports empty state with totalSizeBytes = 0 and without defaultSdkId'
Assert-True (($emptyJson.PSObject.Properties.Name -contains 'success') -and $emptyJson.success -eq $true) 'nik sdk list --json reports success: true like every other JSON result'

$removedDef = Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'default') -AllowFailure
Assert-True ($removedDef.ExitCode -ne 0 -and $removedDef.Output -match 'unknown command "default" for "nik sdk"') 'nik sdk default subcommand is removed cleanly'

# Remote list over HTTP
$remJson = (Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'list', '--remote', '--index-url', $IndexUrl, '--json')).Output | ConvertFrom-Json
Assert-True ($remJson.sdks.Count -eq 3) 'nik sdk list --remote fetches remote index over HTTP'
Assert-True (($remJson.PSObject.Properties.Name -contains 'success') -and $remJson.success -eq $true) 'nik sdk list --remote --json reports success: true'
Assert-True ($remJson.sdks[0].channel -eq 'stable' -and $null -eq $remJson.sdks[0].PSObject.Properties['default']) 'nik sdk list --remote --json reports channel and omits removed default property'

$remStable = (Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'list', '--remote', '--channel', 'stable', '--index-url', $IndexUrl, '--json')).Output | ConvertFrom-Json
Assert-True ($remStable.sdks.Count -eq 1 -and $remStable.sdks[0].fpc.version -eq '3.2.2') 'nik sdk list --remote --channel stable filters properly'

$rem322 = (Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'list', '--remote', '--version', '3.2.2', '--index-url', $IndexUrl, '--json')).Output | ConvertFrom-Json
Assert-True ($rem322.sdks.Count -eq 1 -and $rem322.sdks[0].fpc.version -eq '3.2.2') 'nik sdk list --remote --version 3.2.2 filters properly'

# Install 3.2.2 over HTTP (stateless: no config.json written)
$inst322 = Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'install', '3.2.2', '--index-url', $IndexUrl)
Assert-True ($inst322.Output -match 'Verified SHA-256' -and $inst322.Output -notmatch 'Default SDK') 'nik sdk install 3.2.2 downloads and verifies SHA-256 without setting a default SDK'

$cfgPath = Join-Path $TestHome 'config.json'
Assert-True (-not (Test-Path $cfgPath)) 'nik sdk install does not create global config.json'

$genFpcCfg = ((Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'info', '3.2.2', '--json')).Output | ConvertFrom-Json).paths.fpcCfg
Assert-True (Test-Path $genFpcCfg) 'fpc.cfg generated in SDK bin directory'

# Re-running install without --force skips re-download
$reInst = Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'install', '3.2.2', '--index-url', $IndexUrl)
Assert-True ($reInst.Output -match 'already installed') 'nik sdk install skips re-download when already installed'

# A damaged installation (compiler binary gone, e.g. after an interrupted uninstall) is repaired by
# 'nik sdk install' instead of being reported as "already installed" with exit code 0.
$sdkDir322 = [System.IO.Path]::Combine($TestHome, 'sdk', 'compilers', $Mock322.SdkId)
$sdkManifest322 = Get-Content (Join-Path $sdkDir322 'component.json') -Raw | ConvertFrom-Json
$fpcBin322 = Join-Path $sdkDir322 (([string]$sdkManifest322.paths.fpc) -replace '[/\\]', [System.IO.Path]::DirectorySeparatorChar)
Remove-Item -Force $fpcBin322
Assert-True (-not (Test-Path $fpcBin322)) 'Test setup removed the compiler binary of the installed Compiler'
$repairInst = Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'install', '3.2.2', '--index-url', $IndexUrl)
Assert-True ((Test-Path $fpcBin322) -and $repairInst.Output -notmatch 'is already installed') 'nik sdk install repairs a damaged Compiler installation instead of reporting it as already installed'
$oldLeftovers = @(Get-ChildItem -Path ([System.IO.Path]::Combine($TestHome, 'sdk', 'compilers')) -Force -Directory | Where-Object { $_.Name -like '*.old-*' -or $_.Name -like '.staging-*' })
Assert-True ($oldLeftovers.Count -eq 0) 'Repairing a Compiler leaves no .old-* or .staging-* directories behind'
$forceInst = Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'install', '3.2.2', '--force', '--index-url', $IndexUrl)
Assert-True ((Test-Path $fpcBin322) -and $forceInst.ExitCode -eq 0 -and @(Get-ChildItem -Path ([System.IO.Path]::Combine($TestHome, 'sdk', 'compilers')) -Force -Directory | Where-Object { $_.Name -like '*.old-*' }).Count -eq 0) 'nik sdk install --force replaces an intact Compiler and leaves no .old-* directory behind'

# Branch names, SemVer ranges, and component IDs are rejected by nik sdk install
$branchRej = Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'install', 'main', '--index-url', $IndexUrl) -AllowFailure
Assert-True ($branchRej.ExitCode -ne 0 -and $branchRej.Output -match 'Invalid Free Pascal version') 'nik sdk install rejects Git branch names (e.g. main)'

$idRej = Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'install', $Mock331.SdkId, '--index-url', $IndexUrl) -AllowFailure
Assert-True ($idRej.ExitCode -ne 0 -and $idRej.Output -match 'Invalid Free Pascal version') 'nik sdk install rejects component IDs and requires exact version or local path'

$noDefRej = Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'install', '3.3.1', '--no-default', '--index-url', $IndexUrl) -AllowFailure
Assert-True ($noDefRej.ExitCode -ne 0 -and $noDefRej.Output -match 'unknown flag') 'nik sdk install rejects removed --no-default flag'

# Install 3.3.1 alongside 3.2.2
$inst331 = Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'install', '3.3.1', '--index-url', $IndexUrl)
$listTwoRaw = (Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'list', '--json')).Output
Assert-True ($listTwoRaw -notmatch "[\r\n\t]" -and $listTwoRaw -match '^\{"success":true,"nikrunHome":"') 'Non-interactive --json output is emitted as compact single-line JSON without newlines or indentation'
$listTwo = $listTwoRaw | ConvertFrom-Json
Assert-True ($listTwo.sdks.Count -eq 2 -and $null -eq $listTwo.PSObject.Properties['defaultSdkId'] -and $null -eq $listTwo.sdks[0].PSObject.Properties['default']) 'nik sdk list --json lists both installed SDKs cleanly without default properties'
Assert-True ($listTwo.sdks[0].sizeBytes -gt 0 -and $listTwo.sdks[1].sizeBytes -gt 0 -and $listTwo.totalSizeBytes -eq ($listTwo.sdks[0].sizeBytes + $listTwo.sdks[1].sizeBytes)) 'nik sdk list --json reports positive sizeBytes per SDK and accurate totalSizeBytes'

# Human table layout checks (VERSION CHANNEL HOST COMMIT UPDATE SIZE PATH, total summary & INSTALLED commit column)
$localHuman = (Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'list')).Output
Assert-True ($localHuman -match '(?m)^VERSION\s+CHANNEL\s+HOST\s+COMMIT\s+UPDATE\s+SIZE\s+PATH\r?$' -and $localHuman -match '0d122c49' -and $localHuman -match '(?m)^2 SDKs installed \(.+ total\)\r?$' -and $localHuman -cnotmatch 'DEFAULT' -and $localHuman -cnotmatch 'SDK ID') 'nik sdk list displays VERSION CHANNEL HOST COMMIT UPDATE SIZE PATH header and total size summary without DEFAULT or SDK ID'
$localOneHuman = (Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'list', '--version', '3.2.2')).Output
Assert-True ($localOneHuman -match '(?m)^1 SDK installed \(.+ total\)\r?$') 'nik sdk list uses singular SDK noun when 1 SDK matches'

$remoteHuman = (Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'list', '--remote', '--index-url', $IndexUrl)).Output
Assert-True ($remoteHuman -match '(?m)^VERSION\s+CHANNEL\s+HOST\s+COMMIT\s+INSTALLED\s+UPDATE\s+SIZE\r?$' -and $remoteHuman -notmatch 'SDK ID') 'nik sdk list --remote displays clean VERSION CHANNEL HOST COMMIT INSTALLED UPDATE SIZE header'
Assert-True ($remoteHuman -match '(?m)^3\.2\.2\s+stable\s+\S+\s+0d122c49\s+0d122c49\s+\S+\s+\S+\r?$' -and $remoteHuman -match '(?m)^9\.9\.9\s+insider\s+\S+\s+deadbeef\s+\d+\.\d+\s+\S+\r?$') 'nik sdk list --remote shows channel and installed commit in INSTALLED column and leaves uninstalled blank'

# Outdated / legacy commit detection & nik sdk update lifecycle
$UpdateHome = Join-Path $WorkDir 'nikrun-update-home'
$UpdateSdksDir = [System.IO.Path]::Combine($UpdateHome, 'sdk', 'compilers')
New-Item -ItemType Directory -Force -Path $UpdateSdksDir | Out-Null

# Seed a legacy 3.2.2 SDK directory without gitCommit (old sdkId format)
$LegacySdkId = "nikrun-fpc-sdk-3.2.2-$HostOs-$Arch322"
$LegacyDir = Join-Path $UpdateSdksDir $LegacySdkId
Copy-Item -Recurse -Force (Join-Path $StageRoot $Mock322.SdkId) $LegacyDir
$LegacyManifestPath = Join-Path $LegacyDir 'component.json'
$LegacyManifest = Get-Content -Path $LegacyManifestPath -Raw | ConvertFrom-Json
$LegacyManifest.id = $LegacySdkId
$LegacyManifest.git.PSObject.Properties.Remove('commit')
$LegacyManifest.git.PSObject.Properties.Remove('commitShort')
$LegacyManifest | ConvertTo-Json -Depth 5 | Set-Content -Path $LegacyManifestPath -Encoding UTF8

# Also seed an older commit of 3.3.1
$Mock331Old = New-MockSdkZip -Version '3.3.1' -GitRef 'main' -GitCommit '1111222233334444555566667777888899990000' -TargetOs $HostOs -TargetCpu $HostCpu
$null = Invoke-Nik -NikHome $UpdateHome -Arguments @('sdk', 'install', $Mock331Old.ZipPath)

$updLocalOut = (Invoke-Nik -NikHome $UpdateHome -Arguments @('sdk', 'list')).Output
Assert-True ($updLocalOut -match '(?m)^3\.2\.2\s+stable\s+\S+\s+unknown\s+' -and $updLocalOut -match '(?m)^3\.3\.1\s+insider\s+\S+\s+11112222\s+') 'nik sdk list shows channel, unknown for legacy manifest without gitCommit, and short SHA for commit-tracked SDK'

$updRemOut = (Invoke-Nik -NikHome $UpdateHome -Arguments @('sdk', 'list', '--remote', '--index-url', $IndexUrl)).Output
Assert-True ($updRemOut -match '(?m)^3\.2\.2\s+stable\s+\S+\s+0d122c49\s+unknown\s+->\s+0d122c49\s' -and $updRemOut -match '(?m)^3\.3\.1\s+insider\s+\S+\s+4774b8cd\s+11112222\s+->\s+4774b8cd\s') 'nik sdk list --remote flags both legacy unknown and older commit SDKs in the UPDATE column'

$updRemJson = (Invoke-Nik -NikHome $UpdateHome -Arguments @('sdk', 'list', '--remote', '--index-url', $IndexUrl, '--json')).Output | ConvertFrom-Json
$rem322Item = $updRemJson.sdks | Where-Object { $_.fpc.version -eq '3.2.2' }
$rem331Item = $updRemJson.sdks | Where-Object { $_.fpc.version -eq '3.3.1' }
Assert-True ($rem322Item.installed -eq $true -and $rem322Item.updateAvailable -eq $true -and $null -eq $rem322Item.installedCommit -and $rem331Item.installed -eq $true -and $rem331Item.updateAvailable -eq $true -and $rem331Item.installedCommit -eq $Mock331Old.GitCommit) 'nik sdk list --remote --json reports installed, updateAvailable, and installedCommit accurately'

# Verify nik sdk install leaves existing older snapshot directory intact
$null = Invoke-Nik -NikHome $UpdateHome -Arguments @('sdk', 'install', '3.3.1', '--index-url', $IndexUrl)
Assert-True ((Test-Path (Join-Path $UpdateSdksDir $Mock331Old.SdkId)) -and (Test-Path (Join-Path $UpdateSdksDir $Mock331.SdkId))) 'nik sdk install leaves older snapshot directory untouched'

# Run nik sdk update (updates 3.2.2 from remote and prunes superseded 3.2.2 + 3.3.1 directories)
$updResJson = (Invoke-Nik -NikHome $UpdateHome -Arguments @('sdk', 'update', '--index-url', $IndexUrl, '--json')).Output | ConvertFrom-Json
Assert-True (($updResJson.PSObject.Properties.Name -contains 'success') -and $updResJson.success -eq $true -and $updResJson.updatedCount -eq 2 -and $updResJson.upToDateCount -eq 0) 'nik sdk update --json updates outdated SDKs and prunes superseded snapshots'
Assert-True ((-not (Test-Path $LegacyDir)) -and (Test-Path (Join-Path $UpdateSdksDir $Mock322.SdkId)) -and (-not (Test-Path (Join-Path $UpdateSdksDir $Mock331Old.SdkId))) -and (Test-Path (Join-Path $UpdateSdksDir $Mock331.SdkId))) 'nik sdk update removes superseded snapshot folders while keeping current SDKs'

# Subsequent nik sdk update reports everything up to date
$updNoopJson = (Invoke-Nik -NikHome $UpdateHome -Arguments @('sdk', 'update', '--index-url', $IndexUrl, '--json')).Output | ConvertFrom-Json
Assert-True ($updNoopJson.updatedCount -eq 0 -and $updNoopJson.upToDateCount -eq 2) 'Second nik sdk update reports all installed SDKs up to date'

$updMissing = Invoke-Nik -NikHome $UpdateHome -Arguments @('sdk', 'update', '3.2.4', '--index-url', $IndexUrl) -AllowFailure
Assert-True ($updMissing.ExitCode -ne 0 -and $updMissing.Output -match 'not found') 'nik sdk update <uninstalled-version> fails cleanly'

# nik sdk list (without --remote) does not ask the network: available updates come from the index cached by the
# last remote lookup, so an index URL that cannot be reached is never contacted.
$CacheHome = Join-Path $WorkDir 'nikrun-cache-home'
$null = Invoke-Nik -NikHome $CacheHome -Arguments @('sdk', 'install', $Mock331Old.ZipPath)
$cacheIdxFile = [System.IO.Path]::Combine($CacheHome, 'cache', 'sdk-index.json')
New-Item -ItemType Directory -Force -Path (Split-Path $cacheIdxFile) | Out-Null
Copy-Item -Force $IndexPath $cacheIdxFile
$deadIdxEnv = @{ NIKRUN_SDK_INDEX_URL = 'http://127.0.0.1:9/index.json' }
$cacheList = Invoke-NikSplitStreams -NikHome $CacheHome -EnvVars $deadIdxEnv -Arguments @('sdk', 'list', '--json') -TimeoutSeconds 60
$cacheItem = @(($cacheList.StdOut | ConvertFrom-Json).sdks)[0]
Assert-True ($cacheItem.updateAvailable -eq $true -and $cacheItem.latestCommit -eq $Mock331.GitCommit) 'nik sdk list takes available updates from the cached SDK index instead of the network'
$cacheHuman = Invoke-NikSplitStreams -NikHome $CacheHome -EnvVars $deadIdxEnv -Arguments @('sdk', 'list') -TimeoutSeconds 60
Assert-True ($cacheHuman.StdOut -match '(?m)^3\.3\.1\s+insider\s+\S+\s+11112222\s+->\s+4774b8cd\s') 'nik sdk list shows the cached update in the UPDATE column'

# nik sdk info requires explicit <version> and rejects missing argument or component IDs
$infoNoArg = Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'info') -AllowFailure
Assert-True ($infoNoArg.ExitCode -ne 0 -and $infoNoArg.Output -match 'missing required argument <version>') 'nik sdk info requires explicit version argument'

$infoById = Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'info', $Mock322.SdkId) -AllowFailure
Assert-True ($infoById.ExitCode -ne 0 -and $infoById.Output -match 'Invalid Free Pascal version') 'nik sdk info rejects component IDs and only accepts exact versions'

$info322 = (Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'info', '3.2.2', '--json')).Output | ConvertFrom-Json
Assert-True (($info322.PSObject.Properties.Name -contains 'success') -and $info322.success -eq $true -and $info322.id -eq $Mock322.SdkId -and $info322.git.commit -eq $Mock322.GitCommit -and $info322.sizeBytes -gt 0 -and $null -eq $info322.PSObject.Properties['default'] -and $info322.healthy -eq $true) 'nik sdk info 3.2.2 inspects SDK, git.commit, sizeBytes, and verifies health'
$info322Human = (Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'info', '3.2.2')).Output
Assert-True ($info322Human -match 'Install size\s+\d+') 'nik sdk info human output displays Install Size'

$info331 = (Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'info', '3.3.1', '--json')).Output | ConvertFrom-Json
Assert-True ($info331.id -eq $Mock331.SdkId -and $info331.git.ref -eq 'main' -and $info331.git.commit -eq $Mock331.GitCommit -and $info331.healthy -eq $true) 'nik sdk info 3.3.1 inspects installed 3.3.1 SDK'

# Corrupted SHA-256 checksum rejection
$badRes = Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'install', '9.9.9', '--index-url', $IndexUrl) -AllowFailure
Assert-True ($badRes.ExitCode -ne 0 -and $badRes.Output -match 'SHA-256 checksum mismatch') 'nik sdk install rejects archive with invalid SHA-256 checksum'
Assert-True (-not (Test-Path ([System.IO.Path]::Combine($TestHome, 'sdk', 'compilers', $MockBad.SdkId)))) 'Rejected archive leaves no partial Compiler directory behind'

# An archive whose component.json does not match its index entry (id, FPC version, host) is rejected
$MismatchIndex = [ordered]@{
    schemaVersion = 1
    releaseTag    = 'fpc-sdk-test'
    updatedAtUtc  = '2026-11-10T12:00:00Z'
    compilers     = @(
        [ordered]@{
            id          = "nikrun-fpc-sdk-3.2.9-0d122c49-$($Mock322.TargetTriplet)"
            channel     = 'stable'
            fpc         = [ordered]@{ version = '3.2.9' }
            git         = [ordered]@{ ref = $Mock322.GitRef; commit = $Mock322.GitCommit }
            host        = [ordered]@{ os = $Mock322.TargetOs; cpu = $Mock322.TargetCpu; triplet = $Mock322.TargetTriplet }
            builtAtUtc  = '2026-11-10T12:00:00Z'
            fileName    = $Mock322.FileName
            sizeBytes   = $Mock322.SizeBytes
            sha256      = $Mock322.Sha256
            downloadUrl = "$BaseUrl/$($Mock322.FileName)"
        }
    )
    targetUnits   = @()
}
$MismatchIndex | ConvertTo-Json -Depth 6 | Set-Content -Path (Join-Path $ServerDir 'index-mismatch.json') -Encoding UTF8
$MismatchHome = Join-Path $WorkDir 'nikrun-mismatch-home'
$mismatchRes = Invoke-Nik -NikHome $MismatchHome -Arguments @('sdk', 'install', '3.2.9', '--index-url', "$BaseUrl/index-mismatch.json") -AllowFailure
$mismatchSdks = @(Get-ChildItem -Path ([System.IO.Path]::Combine($MismatchHome, 'sdk', 'compilers')) -Directory -ErrorAction SilentlyContinue)
Assert-True ($mismatchRes.ExitCode -ne 0 -and $mismatchRes.Output -match 'does not match the SDK index' -and $mismatchSdks.Count -eq 0) 'nik sdk install rejects an archive whose component.json differs from its index entry and installs nothing'

# Uninstall Compilers by exact version (rejects component IDs)
$uninstById = Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'uninstall', $Mock322.SdkId) -AllowFailure
Assert-True ($uninstById.ExitCode -ne 0 -and $uninstById.Output -match 'Invalid Free Pascal version') 'nik sdk uninstall rejects component IDs and requires exact version'

$uninst322 = Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'uninstall', '3.2.2')
Assert-True ($uninst322.ExitCode -eq 0) 'nik sdk uninstall 3.2.2 removes 3.2.2 Compiler'
$uninst331 = Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'uninstall', '3.3.1')
Assert-True ($uninst331.ExitCode -eq 0) 'nik sdk uninstall 3.3.1 removes 3.3.1 Compiler'
Assert-True (-not (Test-Path $cfgPath)) 'No config.json created or left behind after SDK lifecycle'

# nik sdk uninstall removes only the Compiler the version resolves to (the one nik build uses); another Compiler of the
# same version and target, such as an own build installed from a directory, stays until it is named again.
$UninstHome = Join-Path $WorkDir 'nikrun-uninstall-home'
$UninstSdks = [System.IO.Path]::Combine($UninstHome, 'sdk', 'compilers')
$null = Invoke-Nik -NikHome $UninstHome -Arguments @('sdk', 'install', '3.3.1', '--index-url', $IndexUrl)
$OwnSdkDir = Join-Path $StageRoot 'own-fpc-3.3.1'
Copy-Item -Recurse -Force (Join-Path $StageRoot $Mock331.SdkId) $OwnSdkDir
$ownManifestPath = Join-Path $OwnSdkDir 'component.json'
$ownManifest = Get-Content -Raw -Path $ownManifestPath | ConvertFrom-Json
$ownManifest.id = 'own-fpc-3.3.1'
$ownManifest.git.commit = 'abcdefabcdefabcdefabcdefabcdefabcdefabcd'
$ownManifest.builtAtUtc = '2026-01-01T00:00:00Z'
$ownManifest | ConvertTo-Json -Depth 5 | Set-Content -Path $ownManifestPath -Encoding UTF8
$null = Invoke-Nik -NikHome $UninstHome -Arguments @('sdk', 'install', $OwnSdkDir)
$uninstOne = Invoke-NikSplitStreams -NikHome $UninstHome -Arguments @('sdk', 'uninstall', '3.3.1', '--json') -AllowFailure
$uninstOneObj = $null
try { $uninstOneObj = $uninstOne.StdOut.Trim() | ConvertFrom-Json } catch { }
Assert-True ($uninstOne.ExitCode -eq 0 -and $null -ne $uninstOneObj -and $uninstOneObj.success -eq $true -and @($uninstOneObj.removed).Count -eq 1 -and @($uninstOneObj.removed)[0].id -eq $Mock331.SdkId -and @($uninstOneObj.remaining).Count -eq 1 -and @($uninstOneObj.remaining)[0].id -eq 'own-fpc-3.3.1') 'nik sdk uninstall --json reports the removed SDK and the SDKs of that version that remain'
Assert-True ((-not (Test-Path (Join-Path $UninstSdks $Mock331.SdkId))) -and (Test-Path (Join-Path $UninstSdks 'own-fpc-3.3.1'))) 'nik sdk uninstall keeps an own SDK of the same version and target'
$uninstOwn = Invoke-Nik -NikHome $UninstHome -Arguments @('sdk', 'uninstall', '3.3.1')
Assert-True ($uninstOwn.ExitCode -eq 0 -and -not (Test-Path (Join-Path $UninstSdks 'own-fpc-3.3.1'))) 'A second nik sdk uninstall removes the remaining SDK of that version'

# Install from a local extracted Compiler directory
$LocalSdkDir = Join-Path $StageRoot $Mock322.SdkId
$instDir = Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'install', $LocalSdkDir)
Assert-True ($instDir.ExitCode -eq 0 -and $instDir.Output -match 'Installed Compiler to') 'nik sdk install <local-dir> installs local extracted Compiler directory'
$null = Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'uninstall', '3.2.2')
