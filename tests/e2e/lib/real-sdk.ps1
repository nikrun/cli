# The real Free Pascal SDK: the areas that compile programs share one NIKRUN_HOME it is installed in once.

# The archive of SDK SdkId from the remote index, in .work/sdk-cache, downloaded unless it is there already.
function Save-RealSdkArchive([string]$SdkId) {
    $listJson = (& $NikExe --no-color sdk list --remote --json) | Out-String
    if ($LASTEXITCODE -ne 0) { throw "nik sdk list --remote --json failed: $listJson" }
    $entry = @(($listJson | ConvertFrom-Json).sdks | Where-Object { $_.id -eq $SdkId }) | Select-Object -First 1
    if (-not $entry) { throw "SDK $SdkId is not in the remote index; the end-to-end tests need its archive" }
    $cacheDir = [System.IO.Path]::Combine($RepoRoot, '.work', 'sdk-cache')
    New-Item -ItemType Directory -Force -Path $cacheDir | Out-Null
    $zipPath = Join-Path $cacheDir $entry.fileName
    if ((-not (Test-Path $zipPath)) -or ((Get-FileHash -Algorithm SHA256 $zipPath).Hash -ne $entry.sha256)) {
        Write-Host "Downloading $($entry.fileName) for the end-to-end tests..."
        Invoke-WebRequest -Uri $entry.downloadUrl -OutFile $zipPath
        $hash = (Get-FileHash -Algorithm SHA256 $zipPath).Hash
        if ($hash -ne $entry.sha256) {
            Remove-Item $zipPath -Force
            throw "SHA-256 of $($entry.downloadUrl) is $hash, the index says $($entry.sha256)"
        }
    }
    return $zipPath
}

# The SDK archive to test with: -RealSdkZipPath, else the archive of -RealSdkId, else the newest one of the host in
# dist/, .work/sdk-cache/ or ../sdk/dist. $null: there is none.
function Find-RealSdkArchive {
    if (-not [string]::IsNullOrWhiteSpace($RealSdkZipPath)) {
        if (Test-Path $RealSdkZipPath) { return Get-Item $RealSdkZipPath }
    } elseif (-not [string]::IsNullOrWhiteSpace($RealSdkId)) {
        return Get-Item (Save-RealSdkArchive -SdkId $RealSdkId)
    }
    $searchDirs = @(@(
        (Join-Path $RepoRoot 'dist'),
        ([System.IO.Path]::Combine($RepoRoot, '.work', 'sdk-cache')),
        ([System.IO.Path]::Combine((Split-Path -Parent $RepoRoot), 'sdk', 'dist'))
    ) | Where-Object { Test-Path $_ })
    if ($searchDirs.Count -eq 0) { return $null }
    return Get-ChildItem -Path $searchDirs -Filter "nikrun-fpc-sdk-*-$HostCpu-$HostOs.zip" -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending |
        Select-Object -First 1
}

$RealSdkCache = @{}

# The real SDK, installed by the first area that asks for it: Archive, Home (its NIKRUN_HOME, which holds no other
# Compiler), Install (the result of 'nik sdk install'), FpcVersion and Info ('nik sdk info --json').
# $null with -SkipRealArchive or without an archive.
function Get-RealSdk {
    if (-not $RealSdkCache.ContainsKey('Sdk')) {
        $RealSdkCache['Sdk'] = $null
        $archive = if ($SkipRealArchive) { $null } else { Find-RealSdkArchive }
        if ($null -ne $archive) {
            Write-Host "Installing $($archive.Name) for the areas that compile..."
            $sdkHome = New-TestHome 'nikrun-real-home'
            $install = Invoke-Nik -NikHome $sdkHome -Arguments @('sdk', 'install', $archive.FullName)
            $list = (Invoke-Nik -NikHome $sdkHome -Arguments @('sdk', 'list', '--json')).Output | ConvertFrom-Json
            $version = [string]$list.sdks[0].fpc.version
            $RealSdkCache['Sdk'] = [PSCustomObject]@{
                Archive    = $archive
                Home       = $sdkHome
                Install    = $install
                FpcVersion = $version
                Info       = (Invoke-Nik -NikHome $sdkHome -Arguments @('sdk', 'info', $version, '--json')).Output | ConvertFrom-Json
            }
        }
    }
    return $RealSdkCache['Sdk']
}

# Says which checks are left out because Get-RealSdk returned $null.
function Write-RealSdkSkip([string]$What) {
    $reason = if ($SkipRealArchive) {
        '-SkipRealArchive'
    } else {
        "no nikrun-fpc-sdk-*-$HostCpu-$HostOs.zip from -RealSdkZipPath, dist/, .work/sdk-cache/ or ../sdk/dist"
    }
    Write-Skip "real Free Pascal SDK end-to-end tests ($What): $reason"
}

# The version of a real Compiler installed in a NIKRUN_HOME, '' without one.
function Find-InstalledCompilerVersion([string]$NikHome) {
    $compilersDir = [System.IO.Path]::Combine($NikHome, 'sdk', 'compilers')
    if (-not (Test-Path $compilersDir)) { return '' }
    # Compilers for the host CPU first: nik dap cannot debug an emulated program (x86_64 on ARM64 Windows).
    $allDirs = @(Get-ChildItem -Path $compilersDir -Directory -ErrorAction SilentlyContinue)
    foreach ($dir in (@($allDirs | Where-Object { $_.Name -match "-$HostCpu-" }) + @($allDirs | Where-Object { $_.Name -notmatch "-$HostCpu-" }))) {
        $manifestPath = Join-Path $dir.FullName 'component.json'
        if (-not (Test-Path $manifestPath)) { continue }
        $manifest = Get-Content $manifestPath -Raw | ConvertFrom-Json
        if ($null -eq $manifest.PSObject.Properties['host'] -or $null -eq $manifest.PSObject.Properties['channel']) { continue }
        if ($null -eq $manifest.PSObject.Properties['paths'] -or $null -eq $manifest.paths -or $null -eq $manifest.paths.PSObject.Properties['ppc']) { continue }
        $ppcRel = [string]$manifest.paths.ppc
        if (-not $ppcRel) { continue }
        $ppc = [System.IO.Path]::Combine($dir.FullName, ($ppcRel -replace '[/\\]', [System.IO.Path]::DirectorySeparatorChar))
        # The compiler of a mock SDK is a dummy file (< 100 KB)
        if ((Test-Path $ppc) -and (Get-Item $ppc).Length -gt 102400) { return [string]$manifest.fpc.version }
    }
    return ''
}

# A NIKRUN_HOME with a real Compiler (Home, FpcVersion) for the sessions of nik lsp and nik dap and for nik pkg: the
# one of Get-RealSdk, else ~/.nikrun of the user. $null: neither has one.
function Get-CompilerHome {
    $userHome = if (($HostOs -eq 'win64') -and $env:USERPROFILE) { $env:USERPROFILE } elseif ($env:HOME) { $env:HOME } else { $env:USERPROFILE }
    $realSdk = Get-RealSdk
    foreach ($candidate in @(if ($null -ne $realSdk) { $realSdk.Home }) + @([System.IO.Path]::Combine($userHome, '.nikrun'))) {
        $version = Find-InstalledCompilerVersion $candidate
        if ($version) { return [PSCustomObject]@{ Home = $candidate; FpcVersion = $version } }
    }
    return $null
}
