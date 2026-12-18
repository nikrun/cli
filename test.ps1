<#
.SYNOPSIS
    Runs end-to-end automated integration tests for the nik CLI (`nik sdk` commands).

.EXAMPLE
    .\test.ps1
    .\test.ps1 -SkipBuild
    .\test.ps1 -SkipRealArchive
#>
[CmdletBinding()]
param(
    [Parameter()]
    [switch]$SkipBuild,

    [Parameter()]
    [switch]$SkipRealArchive,

    [Parameter()]
    [string]$NikBinaryPath = '',

    [Parameter()]
    [string]$RealSdkZipPath = '',

    # Without -RealSdkZipPath: the id of an SDK in the remote index whose archive section 14 downloads (CI)
    [Parameter()]
    [string]$RealSdkId = '',

    [Parameter()]
    [string]$RealTargetPackZipPath = '',

    [Parameter()]
    [string]$RealCrossToolsZipPath = '',

    [Parameter()]
    [string]$RealLinuxTargetPackZipPath = '',

    [Parameter()]
    [string]$RealLinuxSysrootZipPath = ''
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

# A terminating error leaves the script as an exception, which output redirection (*> log) does not capture:
# write it to the host streams first, so a log always ends with the failure and where it happened.
trap {
    Write-Host "`n [FAIL] $($_.Exception.Message)" -ForegroundColor Red
    Write-Host $_.InvocationInfo.PositionMessage
    Write-Host $_.ScriptStackTrace
    exit 1
}

$CliRoot  = $PSScriptRoot
$RepoRoot = $CliRoot
$IsWin    = if (Get-Variable -Name IsWindows -ErrorAction SilentlyContinue) {
    [bool]$IsWindows
} else {
    ($env:OS -match 'Windows')
}

if (-not [string]::IsNullOrWhiteSpace($NikBinaryPath)) {
    $NikExe = [System.IO.Path]::GetFullPath($NikBinaryPath)
} elseif (-not $SkipBuild) {
    $NikExe = & (Join-Path $CliRoot 'build.ps1') -Profile debug -RunTests:$false -GenerateSpecs:$false
} else {
    $ExeExt = if ($IsWin) { '.exe' } else { '' }
    $NikExe = [System.IO.Path]::Combine($CliRoot, '.nik', 'bin', "nik$ExeExt")
}

if (-not (Test-Path $NikExe)) {
    throw "nik CLI binary not found at $NikExe"
}

# The archive of SDK SdkId from the remote index, in .work/sdk-cache, downloaded unless it is there already.
function Save-RealSdkArchive([string]$SdkId) {
    $listJson = (& $NikExe --no-color sdk list --remote --json) | Out-String
    if ($LASTEXITCODE -ne 0) { throw "nik sdk list --remote --json failed: $listJson" }
    $entry = @(($listJson | ConvertFrom-Json).compilers | Where-Object { $_.id -eq $SdkId }) | Select-Object -First 1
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

if ([string]::IsNullOrWhiteSpace($RealSdkZipPath) -and (-not [string]::IsNullOrWhiteSpace($RealSdkId)) -and (-not $SkipRealArchive)) {
    $RealSdkZipPath = Save-RealSdkArchive -SdkId $RealSdkId
}

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) {
        throw "Assertion failed: $Message"
    }
    Write-Host " [PASS] $Message" -ForegroundColor Green
}

function Invoke-Nik {
    param(
        [string]$NikHome,
        [string[]]$Arguments,
        [switch]$AllowFailure
    )

    $allArgs = @('--no-color', '--nikrun-home', $NikHome) + $Arguments
    $prevErr = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $outLines = & $NikExe @allArgs 2>&1
    $code = $LASTEXITCODE
    if ($AllowFailure) {
        $global:LASTEXITCODE = 0
    }
    $ErrorActionPreference = $prevErr

    $outText = ($outLines | ForEach-Object { "$_" }) -join "`n"
    if ((-not $AllowFailure) -and ($code -ne 0)) {
        throw "Command failed (exit $code): nik $($Arguments -join ' ')`nOutput:`n$outText"
    }

    return [PSCustomObject]@{
        ExitCode = $code
        Output   = $outText
    }
}

function Invoke-NikSplitStreams {
    param(
        [string]$NikHome,
        [string[]]$Arguments,
        [hashtable]$EnvVars = @{},
        [switch]$AllowFailure,
        # > 0: kill nik and its child processes after this many seconds and fail
        [int]$TimeoutSeconds = 0,
        # Pass only $Arguments (no --no-color / --nikrun-home in front)
        [switch]$NoGlobalArgs
    )

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $NikExe
    $allArgs = if ($NoGlobalArgs) { @($Arguments) } else { @('--no-color', '--nikrun-home', $NikHome) + $Arguments }
    $escapedArgs = $allArgs | ForEach-Object {
        if ($_ -match '[\s"]') {
            '"' + ($_.Replace('"', '\"')) + '"'
        } else {
            $_
        }
    }
    $psi.Arguments = ($escapedArgs -join ' ')
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true

    foreach ($kv in $EnvVars.GetEnumerator()) {
        $psi.EnvironmentVariables[$kv.Key] = [string]$kv.Value
    }

    $proc = [System.Diagnostics.Process]::Start($psi)
    $stdoutTask = $proc.StandardOutput.ReadToEndAsync()
    $stderrTask = $proc.StandardError.ReadToEndAsync()
    if ($TimeoutSeconds -gt 0) {
        if (-not $proc.WaitForExit($TimeoutSeconds * 1000)) {
            $proc.Kill($true)
            $proc.WaitForExit()
            throw "Command did not finish within $TimeoutSeconds s: nik $($Arguments -join ' ')"
        }
    } else {
        $proc.WaitForExit()
    }
    $stdoutText = $stdoutTask.GetAwaiter().GetResult()
    $stderrText = $stderrTask.GetAwaiter().GetResult()
    $code = $proc.ExitCode

    if ((-not $AllowFailure) -and ($code -ne 0)) {
        throw "Command failed (exit $code): nik $($Arguments -join ' ')`nSTDOUT:`n$stdoutText`nSTDERR:`n$stderrText"
    }

    return [PSCustomObject]@{
        ExitCode = $code
        StdOut   = $stdoutText
        StdErr   = $stderrText
    }
}

# Detect host OS & CPU matching nik.host.pas
if ($IsWin) {
    $HostOs = 'win64'
    $ArchRaw = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }
    $HostCpu = if ($ArchRaw -eq 'ARM64') { 'aarch64' } else { 'x86_64' }
} else {
    $unameS = (& uname -s).Trim().ToLowerInvariant()
    $unameM = (& uname -m).Trim().ToLowerInvariant()
    $HostOs = if ($unameS -eq 'darwin') { 'darwin' } else { 'linux' }
    $HostCpu = if ($unameM -match 'arm64|aarch64') { 'aarch64' } else { 'x86_64' }
}

$WorkDir   = [System.IO.Path]::Combine($RepoRoot, '.work', 'cli-test')
if (Test-Path $WorkDir) {
    Remove-Item -Recurse -Force $WorkDir
}
$TestHome  = Join-Path $WorkDir 'nikrun-home'
$ServerDir = Join-Path $WorkDir 'http-root'
$StageRoot = Join-Path $WorkDir 'mock-stage'
New-Item -ItemType Directory -Force -Path $TestHome, $ServerDir, $StageRoot | Out-Null

function New-MockSdkZip {
    param(
        [string]$Version,
        [string]$GitRef,
        [string]$GitCommit,
        [string]$TargetOs,
        [string]$TargetCpu,
        [string]$Channel = ''
    )

    if ([string]::IsNullOrWhiteSpace($Channel)) {
        $Channel = if ($Version -match '^\d+\.\d+\.(\d+)$' -and ([int]$Matches[1] % 2 -eq 1)) { 'insider' } else { 'stable' }
    }

    $shortSha = $GitCommit.Substring(0, 8).ToLowerInvariant()
    $triplet  = "$TargetCpu-$TargetOs"
    $sdkId    = "nikrun-fpc-sdk-$Version-$shortSha-$triplet"
    $dir      = Join-Path $StageRoot $sdkId
    $binDir   = [System.IO.Path]::Combine($dir, 'bin', $triplet)
    $unitDir  = [System.IO.Path]::Combine($dir, 'units', $triplet, 'rtl')
    $rtlSrc   = [System.IO.Path]::Combine($dir, 'source', 'rtl')
    $pkgSrc   = [System.IO.Path]::Combine($dir, 'source', 'packages')
    New-Item -ItemType Directory -Force -Path $binDir, $unitDir, $rtlSrc, $pkgSrc | Out-Null

    $fpcName = if ($TargetOs -eq 'win64') { 'fpc.exe' } else { 'fpc' }
    $ppcName = if ($TargetCpu -eq 'aarch64') {
        if ($TargetOs -eq 'win64') { 'ppca64.exe' } else { 'ppca64' }
    } else {
        if ($TargetOs -eq 'win64') { 'ppcx64.exe' } else { 'ppcx64' }
    }

    "mock-fpc-$Version" | Set-Content -Path (Join-Path $binDir $fpcName) -Encoding ASCII
    "mock-ppc-$Version" | Set-Content -Path (Join-Path $binDir $ppcName) -Encoding ASCII
    "unit system; interface implementation end." | Set-Content -Path (Join-Path $rtlSrc 'system.pas') -Encoding ASCII
    "unit fpjson; interface implementation end." | Set-Content -Path (Join-Path $pkgSrc 'fpjson.pp') -Encoding ASCII

    $manifest = [ordered]@{
        schemaVersion = 1
        kind          = 'compiler'
        id            = $sdkId
        channel       = $Channel
        fpc           = [ordered]@{
            version = $Version
        }
        git           = [ordered]@{
            repo        = 'https://gitlab.com/freepascal.org/fpc/source.git'
            ref         = $GitRef
            commit      = $GitCommit.ToLowerInvariant()
            commitShort = $shortSha
        }
        host          = [ordered]@{
            os      = $TargetOs
            cpu     = $TargetCpu
            triplet = $triplet
        }
        builtAtUtc    = '2026-11-10T12:00:00Z'
        paths         = [ordered]@{
            bin            = "bin/$triplet"
            fpc            = "bin/$triplet/$fpcName"
            ppc            = "bin/$triplet/$ppcName"
            fpcmkcfg       = "bin/$triplet/fpcmkcfg"
            units          = "units/$triplet"
            rtlSource      = "source/rtl"
            packagesSource = "source/packages"
        }
    }
    $manifest | ConvertTo-Json -Depth 5 | Set-Content -Path (Join-Path $dir 'component.json') -Encoding UTF8

    $zipPath = Join-Path $ServerDir "$sdkId.zip"
    if ($IsWin -and (Get-Command tar.exe -ErrorAction SilentlyContinue)) {
        Push-Location $dir
        try { & tar.exe -a -cf $zipPath * | Out-Null } finally { Pop-Location }
    } else {
        Compress-Archive -Path (Join-Path $dir '*') -DestinationPath $zipPath -Force
    }

    $sha = (Get-FileHash -Path $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
    $len = (Get-Item $zipPath).Length

    return [PSCustomObject]@{
        SdkId         = $sdkId
        Channel       = $Channel
        FpcVersion    = $Version
        GitRef        = $GitRef
        GitCommit     = $GitCommit.ToLowerInvariant()
        TargetOs      = $TargetOs
        TargetCpu     = $TargetCpu
        TargetTriplet = $triplet
        FileName      = "$sdkId.zip"
        ZipPath       = $zipPath
        SizeBytes     = $len
        Sha256        = $sha
    }
}

function New-MockTargetPackZip {
    param(
        [string]$Version,
        [string]$GitRef,
        [string]$GitCommit,
        [string]$TargetOs,
        [string]$TargetCpu,
        [string]$Channel = ''
    )

    if ([string]::IsNullOrWhiteSpace($Channel)) {
        $Channel = if ($Version -match '^\d+\.\d+\.(\d+)$' -and ([int]$Matches[1] % 2 -eq 1)) { 'insider' } else { 'stable' }
    }

    $shortSha     = $GitCommit.Substring(0, 8).ToLowerInvariant()
    $triplet      = "$TargetCpu-$TargetOs"
    $targetPackId = "nikrun-fpc-target-$Version-$shortSha-$triplet"
    $dir          = Join-Path $StageRoot $targetPackId
    $unitDir      = [System.IO.Path]::Combine($dir, 'units', $triplet, 'rtl')
    New-Item -ItemType Directory -Force -Path $unitDir | Out-Null
    'mock-ppu' | Set-Content -Path (Join-Path $unitDir 'system.ppu') -Encoding ASCII

    $manifest = [ordered]@{
        schemaVersion = 1
        kind          = 'targetunits'
        id            = $targetPackId
        channel       = $Channel
        fpc           = [ordered]@{
            version = $Version
        }
        git           = [ordered]@{
            repo        = 'https://gitlab.com/freepascal.org/fpc/source.git'
            ref         = $GitRef
            commit      = $GitCommit.ToLowerInvariant()
            commitShort = $shortSha
        }
        target        = [ordered]@{
            os      = $TargetOs
            cpu     = $TargetCpu
            triplet = $triplet
        }
        builtAtUtc    = '2026-11-10T12:00:00Z'
        paths         = [ordered]@{
            units = "units/$triplet"
        }
    }
    $manifest | ConvertTo-Json -Depth 5 | Set-Content -Path (Join-Path $dir 'component.json') -Encoding UTF8

    $zipPath = Join-Path $ServerDir "$targetPackId.zip"
    if ($IsWin -and (Get-Command tar.exe -ErrorAction SilentlyContinue)) {
        Push-Location $dir
        try { & tar.exe -a -cf $zipPath * | Out-Null } finally { Pop-Location }
    } else {
        Compress-Archive -Path (Join-Path $dir '*') -DestinationPath $zipPath -Force
    }

    $sha = (Get-FileHash -Path $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
    $len = (Get-Item $zipPath).Length

    return [PSCustomObject]@{
        TargetPackId  = $targetPackId
        Channel       = $Channel
        FpcVersion    = $Version
        GitRef        = $GitRef
        GitCommit     = $GitCommit.ToLowerInvariant()
        TargetOs      = $TargetOs
        TargetCpu     = $TargetCpu
        TargetTriplet = $triplet
        FileName      = "$targetPackId.zip"
        ZipPath       = $zipPath
        SizeBytes     = $len
        Sha256        = $sha
    }
}

function New-MockCrossToolsZip {
    param(
        [string]$ToolsVersion = '2.45.1',
        [string]$TargetOs = 'linux',
        [string]$ToolsHostOs = $HostOs,
        [string]$ToolsHostCpu = $HostCpu
    )

    $hostTriplet = "$ToolsHostCpu-$ToolsHostOs"
    $toolsId = "nikrun-cross-tools-$TargetOs-$ToolsVersion-$hostTriplet"
    $dir = Join-Path $ServerDir "stage-tools-$toolsId"
    $binDir = Join-Path $dir 'bin'
    New-Item -ItemType Directory -Force -Path $binDir | Out-Null

    $exeSuffix = if ($ToolsHostOs -eq 'win64') { '.exe' } else { '' }
    foreach ($tgtTrip in @('x86_64-linux', 'aarch64-linux')) {
        foreach ($tool in @('as', 'ld', 'ar', 'strip', 'objcopy')) {
            "mock $tgtTrip-$tool" | Set-Content -Path (Join-Path $binDir "$tgtTrip-$tool$exeSuffix") -Encoding ASCII
        }
    }

    $manifest = [ordered]@{
        schemaVersion = 1
        kind          = 'crosstools'
        id            = $toolsId
        version       = $ToolsVersion
        host          = [ordered]@{ os = $ToolsHostOs; cpu = $ToolsHostCpu; triplet = $hostTriplet }
        targetOs      = $TargetOs
        targets       = @('x86_64-linux', 'aarch64-linux')
        builtAtUtc    = '2026-12-10T12:00:00Z'
        paths         = [ordered]@{
            bin      = 'bin'
            prefixes = [ordered]@{
                'x86_64-linux'  = 'x86_64-linux-'
                'aarch64-linux' = 'aarch64-linux-'
            }
        }
    }
    $manifest | ConvertTo-Json -Depth 5 | Set-Content -Path (Join-Path $dir 'component.json') -Encoding UTF8

    $zipPath = Join-Path $ServerDir "$toolsId.zip"
    if ($IsWin -and (Get-Command tar.exe -ErrorAction SilentlyContinue)) {
        Push-Location $dir
        try { & tar.exe -a -cf $zipPath * | Out-Null } finally { Pop-Location }
    } else {
        Compress-Archive -Path (Join-Path $dir '*') -DestinationPath $zipPath -Force
    }
    $sha = (Get-FileHash -Path $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
    $len = (Get-Item $zipPath).Length

    return [PSCustomObject]@{
        ToolsId     = $toolsId
        Version     = $ToolsVersion
        HostOs      = $ToolsHostOs
        HostCpu     = $ToolsHostCpu
        HostTriplet = $hostTriplet
        TargetOs    = $TargetOs
        Targets     = @('x86_64-linux', 'aarch64-linux')
        FileName    = "$toolsId.zip"
        ZipPath     = $zipPath
        SizeBytes   = $len
        Sha256      = $sha
    }
}

function New-MockSysrootZip {
    param(
        [string]$Baseline = 'glibc-2.31',
        [string]$Distro = 'debian-11',
        [string]$TargetOs = 'linux',
        [string]$TargetCpu = 'x86_64'
    )

    $triplet = "$TargetCpu-$TargetOs"
    $sysrootId = "nikrun-sysroot-$Baseline-$triplet"
    $dir = Join-Path $ServerDir "stage-sysroot-$sysrootId"
    $multiarch = "$TargetCpu-linux-gnu"
    $usrLib = [System.IO.Path]::Combine($dir, 'sysroot', 'usr', 'lib', $multiarch)
    $libDir = [System.IO.Path]::Combine($dir, 'sysroot', 'lib', $multiarch)
    New-Item -ItemType Directory -Force -Path $usrLib, $libDir | Out-Null
    '/* mock */' | Set-Content -Path (Join-Path $usrLib 'libc.so') -Encoding ASCII
    'mock'       | Set-Content -Path (Join-Path $libDir 'libc.so.6') -Encoding ASCII

    $dynLinker = if ($TargetCpu -eq 'aarch64') { '/lib/ld-linux-aarch64.so.1' } else { '/lib64/ld-linux-x86-64.so.2' }
    $manifest = [ordered]@{
        schemaVersion = 1
        kind          = 'sysroot'
        id            = $sysrootId
        baseline      = $Baseline
        distro        = $Distro
        target        = [ordered]@{ os = $TargetOs; cpu = $TargetCpu; triplet = $triplet }
        builtAtUtc    = '2026-12-10T12:00:00Z'
        paths         = [ordered]@{
            sysroot       = 'sysroot'
            dynamicLinker = $dynLinker
        }
    }
    $manifest | ConvertTo-Json -Depth 5 | Set-Content -Path (Join-Path $dir 'component.json') -Encoding UTF8

    $zipPath = Join-Path $ServerDir "$sysrootId.zip"
    if ($IsWin -and (Get-Command tar.exe -ErrorAction SilentlyContinue)) {
        Push-Location $dir
        try { & tar.exe -a -cf $zipPath * | Out-Null } finally { Pop-Location }
    } else {
        Compress-Archive -Path (Join-Path $dir '*') -DestinationPath $zipPath -Force
    }
    $sha = (Get-FileHash -Path $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
    $len = (Get-Item $zipPath).Length

    return [PSCustomObject]@{
        SysrootId     = $sysrootId
        Baseline      = $Baseline
        Distro        = $Distro
        TargetOs      = $TargetOs
        TargetCpu     = $TargetCpu
        TargetTriplet = $triplet
        DynamicLinker = $dynLinker
        FileName      = "$sysrootId.zip"
        ZipPath       = $zipPath
        SizeBytes     = $len
        Sha256        = $sha
    }
}

Write-Host "`n==> Checking the GitHub workflows..." -ForegroundColor Cyan
# The release workflow can write to the repository: an action from outside it runs at a fixed commit, since a
# tag can be moved to other code
$unpinnedActions = @(Get-ChildItem -Path (Join-Path $CliRoot '.github') -Recurse -File -Include '*.yml', '*.yaml' |
    Select-String -Pattern '^\s*(-\s*)?uses:\s*([^\s#]+)' |
    Where-Object { $_.Matches[0].Groups[2].Value -notmatch '^\./' -and $_.Matches[0].Groups[2].Value -notmatch '@[0-9a-f]{40}$' } |
    ForEach-Object { "$($_.Path):$($_.LineNumber) $($_.Matches[0].Groups[2].Value)" })
Assert-True ($unpinnedActions.Count -eq 0) ("Every action from outside the repository is pinned to a commit SHA" +
    $(if ($unpinnedActions.Count -gt 0) { ': ' + ($unpinnedActions -join '; ') } else { '' }))

Write-Host "`n==> Preparing mock SDK archives and local HTTP test server..." -ForegroundColor Cyan
$Arch322 = if ($HostOs -eq 'win64' -and $HostCpu -eq 'aarch64') { 'x86_64' } else { $HostCpu }
$Mock322 = New-MockSdkZip -Version '3.2.2' -GitRef 'release_3_2_2' -GitCommit '0d122c49534b480be9284c21bd60b53d99904346' -TargetOs $HostOs -TargetCpu $Arch322
$Mock331 = New-MockSdkZip -Version '3.3.1' -GitRef 'main'          -GitCommit '4774b8cd0e7522c0af70a4d3e2a740908e767b61' -TargetOs $HostOs -TargetCpu $HostCpu
$MockBad = New-MockSdkZip -Version '9.9.9' -GitRef 'corrupt'       -GitCommit 'deadbeefdeadbeefdeadbeefdeadbeefdeadbeef' -TargetOs $HostOs -TargetCpu $HostCpu

# Start lightweight local TCP HTTP server on an OS-assigned ephemeral port (no admin privileges or port-probe race)
$PortFile = Join-Path $WorkDir 'server.port'
$ServerJob = Start-Job -ArgumentList $ServerDir, $PortFile -ScriptBlock {
    param([string]$RootDir, [string]$BoundPortFile)
    $listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
    $listener.Start()
    $boundPort = ([System.Net.IPEndPoint]$listener.LocalEndpoint).Port
    [System.IO.File]::WriteAllText($BoundPortFile, "$boundPort", [System.Text.Encoding]::ASCII)
    try {
        while ($true) {
            if (-not $listener.Pending()) {
                Start-Sleep -Milliseconds 15
                continue
            }
            $client = $listener.AcceptTcpClient()
            try {
                $stream = $client.GetStream()
                $reader = New-Object System.IO.StreamReader($stream, [System.Text.Encoding]::ASCII, $false, 1024, $true)
                $reqLine = $reader.ReadLine()
                while ($true) {
                    $hdr = $reader.ReadLine()
                    if ([string]::IsNullOrEmpty($hdr)) { break }
                }
                if (-not [string]::IsNullOrEmpty($reqLine)) {
                    $parts = $reqLine -split ' '
                    $relPath = ($parts[1].TrimStart('/')) -replace '\?.*$', ''
                    $filePath = Join-Path $RootDir $relPath
                    if (Test-Path $filePath -PathType Leaf) {
                        $bytes = [System.IO.File]::ReadAllBytes($filePath)
                        $respHdr = "HTTP/1.1 200 OK`r`nContent-Length: $($bytes.Length)`r`nConnection: close`r`n`r`n"
                        $hdrBytes = [System.Text.Encoding]::ASCII.GetBytes($respHdr)
                        $stream.Write($hdrBytes, 0, $hdrBytes.Length)
                        $stream.Write($bytes, 0, $bytes.Length)
                    } else {
                        $body = [System.Text.Encoding]::ASCII.GetBytes("Not Found")
                        $respHdr = "HTTP/1.1 404 Not Found`r`nContent-Length: $($body.Length)`r`nConnection: close`r`n`r`n"
                        $hdrBytes = [System.Text.Encoding]::ASCII.GetBytes($respHdr)
                        $stream.Write($hdrBytes, 0, $hdrBytes.Length)
                        $stream.Write($body, 0, $body.Length)
                    }
                    $stream.Flush()
                }
            } catch {
                # Ignore transient client disconnect errors so the test server stays alive
            } finally {
                $client.Close()
            }
        }
    } finally {
        $listener.Stop()
    }
}

$Port = 0
$PortWaitSw = [System.Diagnostics.Stopwatch]::StartNew()
while ($PortWaitSw.ElapsedMilliseconds -lt 15000) {
    if ($ServerJob.State -in @('Failed', 'Stopped', 'Blocked')) {
        $jobErr = (Receive-Job -Job $ServerJob -ErrorAction Continue 2>&1) -join "`n"
        throw "Mock HTTP server job terminated unexpectedly (state=$($ServerJob.State)): $jobErr"
    }
    if (Test-Path $PortFile) {
        $rawPort = ([System.IO.File]::ReadAllText($PortFile)).Trim()
        if ($rawPort -match '^\d+$') {
            $Port = [int]$rawPort
            break
        }
    }
    Start-Sleep -Milliseconds 50
}
if ($Port -le 0) {
    Remove-Job -Job $ServerJob -Force -ErrorAction SilentlyContinue | Out-Null
    throw "Timed out waiting for local HTTP mock server to bind an ephemeral port."
}

$BaseUrl = "http://127.0.0.1:$Port"
$IndexObj = [ordered]@{
    schemaVersion = 1
    releaseTag    = 'fpc-sdk-test'
    updatedAtUtc  = '2026-11-10T12:00:00Z'
    compilers     = @(
        [ordered]@{
            id          = $Mock322.SdkId
            channel     = $Mock322.Channel
            fpc         = [ordered]@{ version = $Mock322.FpcVersion }
            git         = [ordered]@{ ref = $Mock322.GitRef; commit = $Mock322.GitCommit }
            host        = [ordered]@{ os = $Mock322.TargetOs; cpu = $Mock322.TargetCpu; triplet = $Mock322.TargetTriplet }
            builtAtUtc  = '2026-11-10T12:00:00Z'
            fileName    = $Mock322.FileName
            sizeBytes   = $Mock322.SizeBytes
            sha256      = $Mock322.Sha256
            downloadUrl = "$BaseUrl/$($Mock322.FileName)"
        },
        [ordered]@{
            id          = $Mock331.SdkId
            channel     = $Mock331.Channel
            fpc         = [ordered]@{ version = $Mock331.FpcVersion }
            git         = [ordered]@{ ref = $Mock331.GitRef; commit = $Mock331.GitCommit }
            host        = [ordered]@{ os = $Mock331.TargetOs; cpu = $Mock331.TargetCpu; triplet = $Mock331.TargetTriplet }
            builtAtUtc  = '2026-11-10T12:00:00Z'
            fileName    = $Mock331.FileName
            sizeBytes   = $Mock331.SizeBytes
            sha256      = $Mock331.Sha256
            downloadUrl = "$BaseUrl/$($Mock331.FileName)"
        },
        [ordered]@{
            id          = $MockBad.SdkId
            channel     = $MockBad.Channel
            fpc         = [ordered]@{ version = '9.9.9' }
            git         = [ordered]@{ ref = 'corrupt'; commit = $MockBad.GitCommit }
            host        = [ordered]@{ os = $MockBad.TargetOs; cpu = $MockBad.TargetCpu; triplet = $MockBad.TargetTriplet }
            builtAtUtc  = '2026-11-10T12:00:00Z'
            fileName    = $MockBad.FileName
            sizeBytes   = $MockBad.SizeBytes
            sha256      = ('0' * 64)
            downloadUrl = "$BaseUrl/$($MockBad.FileName)"
        }
    )
    targetUnits   = @()
}
$IndexPath = Join-Path $ServerDir 'index.json'
$IndexObj | ConvertTo-Json -Depth 6 | Set-Content -Path $IndexPath -Encoding UTF8
$IndexUrl = "$BaseUrl/index.json"

$ServerReady = $false
$ReadySw = [System.Diagnostics.Stopwatch]::StartNew()
while ($ReadySw.ElapsedMilliseconds -lt 10000) {
    try {
        $probeResp = Invoke-WebRequest -Uri $IndexUrl -UseBasicParsing -TimeoutSec 2
        if ($probeResp.StatusCode -eq 200) {
            $ServerReady = $true
            break
        }
    } catch {
        Start-Sleep -Milliseconds 50
    }
}
if (-not $ServerReady) {
    Remove-Job -Job $ServerJob -Force -ErrorAction SilentlyContinue | Out-Null
    throw "Local HTTP mock server at $IndexUrl did not become ready within 10s."
}

try {
    Write-Host "`n==> Running nik CLI & SDK command tests..." -ForegroundColor Cyan

    # 1. Version & Help
    $expectedCleanVer = [regex]::Escape(((Get-Content -Path (Join-Path $CliRoot 'version.txt') -Raw).Trim() -replace '^v', ''))
    $ver = Invoke-Nik -NikHome $TestHome -Arguments @('--version')
    if ($ver.Output -notmatch "^nik v?$expectedCleanVer\b") {
        # nik.yaml has no version (version.txt is the only source): a plain 'nik build' reports 0.1.0.
        Write-Host " [HINT] '$($ver.Output)' does not match version.txt; build with build.ps1 or 'nik build --build-version (Get-Content version.txt)'." -ForegroundColor Yellow
    }
    Assert-True ($ver.Output -match "^nik v?$expectedCleanVer\b") 'nik --version prints CLI version'
    if ($IsWin) {
        if (-not ('NikTest.IconProbe' -as [type])) {
            Add-Type -Namespace NikTest -Name IconProbe -MemberDefinition '[System.Runtime.InteropServices.DllImport("shell32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)] public static extern uint ExtractIconEx(string file, int index, System.IntPtr[] large, System.IntPtr[] small, uint count);'
        }
        $embeddedIcons = [NikTest.IconProbe]::ExtractIconEx($NikExe, -1, $null, $null, 0)
        Assert-True ($embeddedIcons -ge 1) 'nik.exe embeds the Nikrun icon resource (windows.icon in nik.yaml)'
    }

    $help = Invoke-Nik -NikHome $TestHome -Arguments @('--help')
    Assert-True ($help.Output -match 'COMMANDS' -and $help.Output -match 'init' -and $help.Output -match 'sdk') 'nik --help lists init and sdk commands'

    $sdkHelp = Invoke-Nik -NikHome $TestHome -Arguments @('sdk', '--help')
    Assert-True ($sdkHelp.Output -match 'install' -and $sdkHelp.Output -match 'update' -and $sdkHelp.Output -notmatch '(?m)^\s+default\s' -and $sdkHelp.Output -match 'uninstall' -and $sdkHelp.Output -match 'info') 'nik sdk --help lists subcommands including update without removed default command'

    $cliHelpJsonRes = Invoke-Nik -NikHome $TestHome -Arguments @('help', '--json')
    $cliHelpJson = $cliHelpJsonRes.Output | ConvertFrom-Json
    $rootCommandNames = @($cliHelpJson.command.commands | ForEach-Object { $_.name })
    $expectedCommands = @('init', 'build', 'run', 'test', 'clean', 'inspect', 'pkg', 'sdk', 'lsp', 'dap', 'mcp', 'export', 'version', 'help')
    $hasAllCommands = (@($expectedCommands | Where-Object { $rootCommandNames -notcontains $_ }).Count -eq 0) -and ($rootCommandNames -notcontains 'completion')
    $rootTopicNames = @($cliHelpJson.command.topics | ForEach-Object { $_.name })
    $rootFlagsByName = @{}
    foreach ($f in @($cliHelpJson.command.flags)) { $rootFlagsByName[$f.name] = $f }
    $hasRootFlags = ($rootFlagsByName.ContainsKey('nikrun-home') -and [bool]$rootFlagsByName['nikrun-home'].persistent) -and
                    ($rootFlagsByName.ContainsKey('no-color') -and [bool]$rootFlagsByName['no-color'].persistent) -and
                    ($rootFlagsByName.ContainsKey('help') -and [bool]$rootFlagsByName['help'].builtIn) -and
                    ($rootFlagsByName.ContainsKey('version') -and [bool]$rootFlagsByName['version'].builtIn)
    Assert-True ($cliHelpJsonRes.ExitCode -eq 0 -and $cliHelpJson.schemaVersion -eq 1 -and $cliHelpJson.command.name -eq 'nik' -and $hasAllCommands -and ($rootTopicNames -contains 'manifest') -and $hasRootFlags) 'nik help --json exports complete root command tree (with export instead of root completion), help topics, persistent flags, and built-in flags'

    $manifestTopicJsonRes = Invoke-Nik -NikHome $TestHome -Arguments @('help', 'manifest', 'build', '--json')
    $manifestTopicJson = $manifestTopicJsonRes.Output | ConvertFrom-Json
    Assert-True ($manifestTopicJsonRes.ExitCode -eq 0 -and $manifestTopicJson.success -eq $true -and @($manifestTopicJson.sections).Count -eq 1 -and $manifestTopicJson.sections[0].name -eq 'build') 'nik help manifest build --json returns structured build section reference'

    $exportSchemaRes = Invoke-Nik -NikHome $TestHome -Arguments @('export', 'manifest-schema')
    $exportSchemaJson = $exportSchemaRes.Output | ConvertFrom-Json
    Assert-True ($exportSchemaRes.ExitCode -eq 0 -and $exportSchemaJson.'$id' -eq 'https://nikrun.dev/schemas/nik-v1.schema.json') 'nik export manifest-schema outputs canonical Draft-07 JSON Schema'

    $exportCompRes = Invoke-Nik -NikHome $TestHome -Arguments @('export', 'completion', 'bash')
    Assert-True ($exportCompRes.ExitCode -eq 0 -and $exportCompRes.Output -match 'complete -F _nik nik') 'nik export completion bash outputs shell completion script'

    $sdkInstallHelpJsonRes = Invoke-Nik -NikHome $TestHome -Arguments @('help', 'sdk', 'install', '--json')
    $sdkInstallHelpJson = $sdkInstallHelpJsonRes.Output | ConvertFrom-Json
    $inheritedFlagNames = @($sdkInstallHelpJson.command.inheritedFlags | ForEach-Object { $_.name })
    Assert-True ($sdkInstallHelpJsonRes.ExitCode -eq 0 -and $sdkInstallHelpJson.command.path -eq 'nik sdk install' -and @($sdkInstallHelpJson.command.arguments).Count -ge 1 -and ($inheritedFlagNames -contains 'nikrun-home') -and ($inheritedFlagNames -contains 'no-color')) 'nik help sdk install --json exports subcommand path, arguments, and inherited global flags'

    # 2. Empty local list & verify nik sdk default is removed
    $emptyJson = (Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'list', '--json')).Output | ConvertFrom-Json
    Assert-True ($null -eq $emptyJson.PSObject.Properties['defaultSdkId'] -and $emptyJson.compilers.Count -eq 0 -and $emptyJson.totalSizeBytes -eq 0) 'nik sdk list --json reports empty state with totalSizeBytes = 0 and without defaultSdkId'
    Assert-True (($emptyJson.PSObject.Properties.Name -contains 'success') -and $emptyJson.success -eq $true) 'nik sdk list --json reports success: true like every other JSON result'
    $verJsonRaw = Invoke-Nik -NikHome $TestHome -Arguments @('version', '--json')
    $verJson = $verJsonRaw.Output | ConvertFrom-Json
    Assert-True (($verJson.PSObject.Properties.Name -contains 'success') -and $verJson.success -eq $true -and $verJson.name -eq 'nik') 'nik version --json reports success: true'

    $removedDef = Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'default') -AllowFailure
    Assert-True ($removedDef.ExitCode -ne 0 -and $removedDef.Output -match 'unknown command "default" for "nik sdk"') 'nik sdk default subcommand is removed cleanly'

    # 2b. nik init without installed SDK and without --fpc / template.yaml fails cleanly
    $EmptyInitDir = Join-Path $WorkDir 'init-no-sdk'
    $initNoSdkRes = Invoke-Nik -NikHome $TestHome -Arguments @('init', $EmptyInitDir) -AllowFailure
    Assert-True ($initNoSdkRes.ExitCode -ne 0 -and $initNoSdkRes.Output -match 'Cannot determine Free Pascal version') 'nik init fails cleanly when no SDK is installed and no --fpc or template.yaml is given'

    # 2d. With --json even errors raised outside the command-specific JSON paths stay machine readable:
    #     one JSON object on stdout, empty stderr, non-zero exit code.
    foreach ($jsonErrCase in @(
        @{ Name = 'unknown option'; Args = @('build', '--json', '--bogus'); Pattern = 'unknown flag: --bogus' },
        @{ Name = 'option not supported by the subcommand'; Args = @('run', '--json'); Pattern = 'unknown flag: --json' },
        @{ Name = 'unknown command'; Args = @('frobnicate', '--json'); Pattern = 'unknown command "frobnicate"' }
    )) {
        $jsonErrRaw = Invoke-NikSplitStreams -NikHome $TestHome -Arguments $jsonErrCase.Args -AllowFailure
        $jsonErrObj = $null
        try { $jsonErrObj = $jsonErrRaw.StdOut.Trim() | ConvertFrom-Json } catch { }
        Assert-True ($jsonErrRaw.ExitCode -ne 0 -and [string]::IsNullOrWhiteSpace($jsonErrRaw.StdErr) -and $null -ne $jsonErrObj -and $jsonErrObj.success -eq $false -and $jsonErrObj.exitCode -eq $jsonErrRaw.ExitCode -and $jsonErrObj.error -match $jsonErrCase.Pattern) "nik --json reports an $($jsonErrCase.Name) as a JSON object on stdout with empty stderr"
    }

    # 2c. nik init rejects an unsafe project name before it touches the SDK lookup or the file system
    $UnsafeInitDir = Join-Path $WorkDir 'init-unsafe-name'
    $initBadName = Invoke-Nik -NikHome $TestHome -Arguments @('init', $UnsafeInitDir, '--name', '../../escape') -AllowFailure
    Assert-True ($initBadName.ExitCode -ne 0 -and $initBadName.Output -match 'Invalid project name') 'nik init rejects a project name with path traversal (even without an installed SDK)'
    Assert-True (-not (Test-Path $UnsafeInitDir)) 'nik init leaves no directory behind when the project name is invalid'

    # 2e. Global options: '--no-color=<bool>' is honored, an empty '--nikrun-home=' is an error, and a '--json'
    #     after '--' belongs to the program (nik run) and does not switch nik's own errors to JSON.
    $colorEnv = @{ FORCE_COLOR = '1'; NO_COLOR = ''; CLICOLOR = '' }
    $esc = [string][char]27
    $colorOn = Invoke-NikSplitStreams -NikHome $TestHome -NoGlobalArgs -EnvVars $colorEnv -Arguments @('--nikrun-home', $TestHome, 'sdk', 'list')
    Assert-True ($colorOn.StdOut.Contains($esc)) 'Test setup: FORCE_COLOR=1 colors the output of nik sdk list'
    $colorOffEq = Invoke-NikSplitStreams -NikHome $TestHome -NoGlobalArgs -EnvVars $colorEnv -Arguments @('--nikrun-home', $TestHome, '--no-color=true', 'sdk', 'list') -AllowFailure
    Assert-True ($colorOffEq.ExitCode -eq 0 -and -not $colorOffEq.StdOut.Contains($esc) -and $colorOffEq.StdOut -match 'No SDK components installed') 'nik --no-color=true turns colors off like --no-color'
    $colorOnEq = Invoke-NikSplitStreams -NikHome $TestHome -NoGlobalArgs -EnvVars $colorEnv -Arguments @('--nikrun-home', $TestHome, '--no-color=false', 'sdk', 'list') -AllowFailure
    Assert-True ($colorOnEq.ExitCode -eq 0 -and $colorOnEq.StdOut.Contains($esc)) 'nik --no-color=false keeps colors on'
    $colorBad = Invoke-NikSplitStreams -NikHome $TestHome -NoGlobalArgs -EnvVars $colorEnv -Arguments @('--nikrun-home', $TestHome, '--no-color=maybe', 'sdk', 'list') -AllowFailure
    Assert-True ($colorBad.ExitCode -eq 2 -and $colorBad.StdErr -match 'invalid value "maybe" for flag --no-color') 'nik --no-color=maybe is rejected as a usage error'

    $emptyHome = Invoke-NikSplitStreams -NikHome $TestHome -NoGlobalArgs -Arguments @('--nikrun-home=', 'sdk', 'list', '--json') -AllowFailure
    $emptyHomeObj = $null
    try { $emptyHomeObj = $emptyHome.StdOut.Trim() | ConvertFrom-Json } catch { }
    Assert-True ($emptyHome.ExitCode -eq 2 -and $null -ne $emptyHomeObj -and $emptyHomeObj.success -eq $false -and $emptyHomeObj.error -match '--nikrun-home requires a directory') 'nik --nikrun-home= (empty) is rejected instead of falling back to ~/.nikrun'

    $jsonAfterDash = Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('frobnicate', '--', '--json') -AllowFailure
    Assert-True ($jsonAfterDash.ExitCode -ne 0 -and [string]::IsNullOrWhiteSpace($jsonAfterDash.StdOut) -and $jsonAfterDash.StdErr -match 'unknown command "frobnicate"') 'A --json after -- does not turn nik''s own error into JSON'

    # 3. Remote list over HTTP
    $remJson = (Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'list', '--remote', '--index-url', $IndexUrl, '--json')).Output | ConvertFrom-Json
    Assert-True ($remJson.compilers.Count -eq 3) 'nik sdk list --remote fetches remote index over HTTP'
    Assert-True (($remJson.PSObject.Properties.Name -contains 'success') -and $remJson.success -eq $true) 'nik sdk list --remote --json reports success: true'
    Assert-True ($remJson.compilers[0].channel -eq 'stable' -and $null -eq $remJson.compilers[0].PSObject.Properties['default']) 'nik sdk list --remote --json reports channel and omits removed default property'

    $remStable = (Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'list', '--remote', '--channel', 'stable', '--index-url', $IndexUrl, '--json')).Output | ConvertFrom-Json
    Assert-True ($remStable.compilers.Count -eq 1 -and $remStable.compilers[0].fpc.version -eq '3.2.2') 'nik sdk list --remote --channel stable filters properly'

    $rem322 = (Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'list', '--remote', '--version', '3.2.2', '--index-url', $IndexUrl, '--json')).Output | ConvertFrom-Json
    Assert-True ($rem322.compilers.Count -eq 1 -and $rem322.compilers[0].fpc.version -eq '3.2.2') 'nik sdk list --remote --version 3.2.2 filters properly'

    # 4. Install 3.2.2 over HTTP (stateless: no config.json written)
    $inst322 = Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'install', '3.2.2', '--index-url', $IndexUrl)
    Assert-True ($inst322.Output -match 'Verified SHA-256' -and $inst322.Output -notmatch 'Default SDK') 'nik sdk install 3.2.2 downloads and verifies SHA-256 without setting a default SDK'

    $cfgPath = Join-Path $TestHome 'config.json'
    Assert-True (-not (Test-Path $cfgPath)) 'nik sdk install does not create global config.json'

    $genFpcCfg = ((Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'info', '3.2.2', '--json')).Output | ConvertFrom-Json).paths.fpcCfg
    Assert-True (Test-Path $genFpcCfg) 'fpc.cfg generated in SDK bin directory'

    # 5. Re-running install without --force skips re-download
    $reInst = Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'install', '3.2.2', '--index-url', $IndexUrl)
    Assert-True ($reInst.Output -match 'already installed') 'nik sdk install skips re-download when already installed'

    # 5b. A damaged installation (compiler binary gone, e.g. after an interrupted uninstall) is repaired by
    #     'nik sdk install' instead of being reported as "already installed" with exit code 0.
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

    # 6. Branch names, SemVer ranges, and component IDs are rejected by nik sdk install
    $branchRej = Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'install', 'main', '--index-url', $IndexUrl) -AllowFailure
    Assert-True ($branchRej.ExitCode -ne 0 -and $branchRej.Output -match 'Invalid Free Pascal version') 'nik sdk install rejects Git branch names (e.g. main)'

    $idRej = Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'install', $Mock331.SdkId, '--index-url', $IndexUrl) -AllowFailure
    Assert-True ($idRej.ExitCode -ne 0 -and $idRej.Output -match 'Invalid Free Pascal version') 'nik sdk install rejects component IDs and requires exact version or local path'

    $noDefRej = Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'install', '3.3.1', '--no-default', '--index-url', $IndexUrl) -AllowFailure
    Assert-True ($noDefRej.ExitCode -ne 0 -and $noDefRej.Output -match 'unknown flag') 'nik sdk install rejects removed --no-default flag'

    # 7. Install 3.3.1 alongside 3.2.2
    $inst331 = Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'install', '3.3.1', '--index-url', $IndexUrl)
    $listTwoRaw = (Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'list', '--json')).Output
    Assert-True ($listTwoRaw -notmatch "[\r\n\t]" -and $listTwoRaw -match '^\{"success":true,"nikrunHome":"') 'Non-interactive --json output is emitted as compact single-line JSON without newlines or indentation'
    $listTwo = $listTwoRaw | ConvertFrom-Json
    Assert-True ($listTwo.compilers.Count -eq 2 -and $null -eq $listTwo.PSObject.Properties['defaultSdkId'] -and $null -eq $listTwo.compilers[0].PSObject.Properties['default']) 'nik sdk list --json lists both installed Compilers cleanly without default properties'
    Assert-True ($listTwo.compilers[0].sizeBytes -gt 0 -and $listTwo.compilers[1].sizeBytes -gt 0 -and $listTwo.totalSizeBytes -eq ($listTwo.compilers[0].sizeBytes + $listTwo.compilers[1].sizeBytes)) 'nik sdk list --json reports positive sizeBytes per Compiler and accurate totalSizeBytes'

    # 7b. Human table layout checks (VERSION CHANNEL HOST COMMIT UPDATE SIZE PATH, total summary & INSTALLED commit column)
    $localHuman = (Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'list')).Output
    Assert-True ($localHuman -match '(?m)^VERSION\s+CHANNEL\s+HOST\s+COMMIT\s+UPDATE\s+SIZE\s+PATH\r?$' -and $localHuman -match '0d122c49' -and $localHuman -match '(?m)^2 Compilers installed \(.+ total\)\r?$' -and $localHuman -cnotmatch 'DEFAULT' -and $localHuman -cnotmatch 'SDK ID') 'nik sdk list displays VERSION CHANNEL HOST COMMIT UPDATE SIZE PATH header and total size summary without DEFAULT or SDK ID'
    $localOneHuman = (Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'list', '--version', '3.2.2')).Output
    Assert-True ($localOneHuman -match '(?m)^1 Compiler installed \(.+ total\)\r?$') 'nik sdk list uses singular Compiler noun when 1 Compiler matches'

    $remoteHuman = (Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'list', '--remote', '--index-url', $IndexUrl)).Output
    Assert-True ($remoteHuman -match '(?m)^VERSION\s+CHANNEL\s+HOST\s+COMMIT\s+INSTALLED\s+UPDATE\s+SIZE\r?$' -and $remoteHuman -notmatch 'SDK ID') 'nik sdk list --remote displays clean VERSION CHANNEL HOST COMMIT INSTALLED UPDATE SIZE header'
    Assert-True ($remoteHuman -match '(?m)^3\.2\.2\s+stable\s+\S+\s+0d122c49\s+0d122c49\s+\S+\s+\S+\r?$' -and $remoteHuman -match '(?m)^9\.9\.9\s+insider\s+\S+\s+deadbeef\s+\d+\.\d+\s+\S+\r?$') 'nik sdk list --remote shows channel and installed commit in INSTALLED column and leaves uninstalled blank'

    # 7c. Outdated / legacy commit detection & nik sdk update lifecycle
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
    $rem322Item = $updRemJson.compilers | Where-Object { $_.fpc.version -eq '3.2.2' }
    $rem331Item = $updRemJson.compilers | Where-Object { $_.fpc.version -eq '3.3.1' }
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

    # 7d. nik sdk list (without --remote) does not ask the network: available updates come from the index cached by the
    #     last remote lookup, so an index URL that cannot be reached is never contacted; --no-check skips the comparison.
    $CacheHome = Join-Path $WorkDir 'nikrun-cache-home'
    $null = Invoke-Nik -NikHome $CacheHome -Arguments @('sdk', 'install', $Mock331Old.ZipPath)
    $cacheIdxFile = [System.IO.Path]::Combine($CacheHome, 'cache', 'sdk-index.json')
    New-Item -ItemType Directory -Force -Path (Split-Path $cacheIdxFile) | Out-Null
    Copy-Item -Force $IndexPath $cacheIdxFile
    $deadIdxEnv = @{ NIKRUN_SDK_INDEX_URL = 'http://127.0.0.1:9/index.json' }
    $cacheList = Invoke-NikSplitStreams -NikHome $CacheHome -EnvVars $deadIdxEnv -Arguments @('sdk', 'list', '--json') -TimeoutSeconds 60
    $cacheItem = @(($cacheList.StdOut | ConvertFrom-Json).compilers)[0]
    Assert-True ($cacheItem.updateAvailable -eq $true -and $cacheItem.latestCommit -eq $Mock331.GitCommit) 'nik sdk list takes available updates from the cached SDK index instead of the network'
    $cacheHuman = Invoke-NikSplitStreams -NikHome $CacheHome -EnvVars $deadIdxEnv -Arguments @('sdk', 'list') -TimeoutSeconds 60
    Assert-True ($cacheHuman.StdOut -match '(?m)^3\.3\.1\s+insider\s+\S+\s+11112222\s+->\s+4774b8cd\s') 'nik sdk list shows the cached update in the UPDATE column'
    $noCheckList = Invoke-NikSplitStreams -NikHome $CacheHome -EnvVars $deadIdxEnv -Arguments @('sdk', 'list', '--no-check', '--json') -TimeoutSeconds 60
    $noCheckItem = @(($noCheckList.StdOut | ConvertFrom-Json).compilers)[0]
    Assert-True ($noCheckItem.updateAvailable -eq $false -and $null -eq $noCheckItem.latestCommit) 'nik sdk list --no-check skips the update comparison'

    # 8. nik sdk info requires explicit <version> and rejects missing argument or component IDs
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

    # 9. Corrupted SHA-256 checksum rejection
    $badRes = Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'install', '9.9.9', '--index-url', $IndexUrl) -AllowFailure
    Assert-True ($badRes.ExitCode -ne 0 -and $badRes.Output -match 'SHA-256 checksum mismatch') 'nik sdk install rejects archive with invalid SHA-256 checksum'
    Assert-True (-not (Test-Path ([System.IO.Path]::Combine($TestHome, 'sdk', 'compilers', $MockBad.SdkId)))) 'Rejected archive leaves no partial Compiler directory behind'

    # 9b. An archive whose component.json does not match its index entry (id, FPC version, host) is rejected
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

    # 10. nik init & ~/.nikrun/template.yaml tests
    $InitProgDir = Join-Path $WorkDir 'init-default-prog'
    $initProgJson = (Invoke-Nik -NikHome $TestHome -Arguments @('init', $InitProgDir, '--json')).Output | ConvertFrom-Json
    Assert-True ($initProgJson.success -eq $true -and $initProgJson.kind -eq 'program' -and $initProgJson.fpcVersion -eq '3.3.1' -and $initProgJson.usedTemplate -eq $false) 'nik init detects highest installed SDK version when no template.yaml exists'
    Assert-True ((Test-Path (Join-Path $InitProgDir 'nik.yaml')) -and (Test-Path (Join-Path (Join-Path $InitProgDir 'src') 'main.pas')) -and (Test-Path (Join-Path $InitProgDir '.gitignore'))) 'nik init creates nik.yaml, src/main.pas, and .gitignore'
    $initIgnoreLines = @((Get-Content -Path (Join-Path $InitProgDir '.gitignore')) | Where-Object { $_.Trim() -ne '' })
    Assert-True (($initIgnoreLines.Count -eq 1) -and ($initIgnoreLines[0].Trim() -eq '.nik/')) 'nik init writes a .gitignore that only ignores .nik/ (build artifacts live in .nik/bin)'

    $dupInit = Invoke-Nik -NikHome $TestHome -Arguments @('init', $InitProgDir) -AllowFailure
    Assert-True ($dupInit.ExitCode -ne 0 -and $dupInit.Output -match 'already exists') 'nik init refuses to overwrite existing nik.yaml without --force'
    $dupInitJson = Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('init', $InitProgDir, '--json') -AllowFailure
    $dupInitObj = $null
    try { $dupInitObj = $dupInitJson.StdOut.Trim() | ConvertFrom-Json } catch { }
    Assert-True ($dupInitJson.ExitCode -ne 0 -and $null -ne $dupInitObj -and $dupInitObj.success -eq $false -and ($dupInitObj.PSObject.Properties.Name -contains 'exitCode') -and $dupInitObj.exitCode -eq $dupInitJson.ExitCode -and $dupInitObj.error -match 'already exists' -and [string]::IsNullOrWhiteSpace($dupInitJson.StdErr)) 'nik init --json reports an error with success, exitCode and error like every other command'

    $InitEndDir = Join-Path $WorkDir 'init-reserved-name'
    $initEnd = (Invoke-Nik -NikHome $TestHome -Arguments @('init', $InitEndDir, '--pkg', '--name', 'types', '--json')).Output | ConvertFrom-Json
    $initEndSource = Get-Content -Raw -Path (Join-Path (Join-Path $InitEndDir 'src') 'TypesUnit.pas')
    Assert-True ($initEnd.success -eq $true -and $initEndSource -match '(?m)^unit TypesUnit;') 'nik init --pkg never generates a unit that hides a standard unit (types -> TypesUnit)'

    # 10b. ~/.nikrun/template.yaml applied by nik init (--lib and --pkg) + typo validation
    $TemplateYamlPath = Join-Path $TestHome 'template.yaml'
    @"
schemaVersion: 1

template:
  license: Apache-2.0
  authors: ["Jane Doe"]
  toolchain:
    fpc: 3.2.2
  build:
    mode: delphi
    cOperators: true
    modeSwitches: [advancedRecords]
    warnings:
      hints: true
      suppress: [5024]
  profiles:
    release:
      build:
        optimization: 3
"@ | Set-Content -Path $TemplateYamlPath -Encoding UTF8

    $InitLibDir = Join-Path $WorkDir 'init-tpl-lib'
    $initLibJson = (Invoke-Nik -NikHome $TestHome -Arguments @('init', $InitLibDir, '--lib', '--json')).Output | ConvertFrom-Json
    Assert-True ($initLibJson.success -eq $true -and $initLibJson.kind -eq 'library' -and $initLibJson.fpcVersion -eq '3.2.2' -and $initLibJson.usedTemplate -eq $true) 'nik init --lib applies ~/.nikrun/template.yaml automatically'
    $genLibYaml = Get-Content -Path (Join-Path $InitLibDir 'nik.yaml') -Raw
    Assert-True ($genLibYaml -match 'license:\s*Apache-2\.0' -and $genLibYaml -match 'mode:\s*delphi' -and $genLibYaml -match 'cOperators:\s*true' -and $genLibYaml -match 'optimization:\s*3') 'Generated nik.yaml carries template metadata, toolchain.fpc, build options, and profiles'

    $InitPkgDir = Join-Path $WorkDir 'init-tpl-pkg'
    $initPkgJson = (Invoke-Nik -NikHome $TestHome -Arguments @('init', $InitPkgDir, '--pkg', '--fpc', '3.3.1', '--json')).Output | ConvertFrom-Json
    Assert-True ($initPkgJson.success -eq $true -and $initPkgJson.kind -eq 'package' -and $initPkgJson.fpcVersion -eq '3.3.1') 'nik init --pkg --fpc 3.3.1 overrides template toolchain.fpc cleanly'
    Remove-Item -Force $TemplateYamlPath

    # 10c. nik init: the starter source follows the template's build.mode, --force replaces an existing nik.yml
    #      instead of adding a second manifest, and the alias flags of one kind can be combined.
    $TpTemplatePath = Join-Path $WorkDir 'template-tp.yaml'
    @"
schemaVersion: 1

template:
  build:
    mode: tp
"@ | Set-Content -Path $TpTemplatePath -Encoding UTF8
    $InitTpDir = Join-Path $WorkDir 'init-tp-mode'
    $null = Invoke-Nik -NikHome $TestHome -Arguments @('init', $InitTpDir, '--template', $TpTemplatePath, '--fpc', '3.3.1')
    $initTpSource = Get-Content -Raw -Path ([System.IO.Path]::Combine($InitTpDir, 'src', 'main.pas'))
    Assert-True ($initTpSource -match '\{\$mode tp\}' -and $initTpSource -notmatch 'objfpc') 'nik init writes the build.mode of the template (tp) into the starter source'

    $IsoTemplatePath = Join-Path $WorkDir 'template-iso.yaml'
    "schemaVersion: 1`ntemplate:`n  build:`n    mode: iso`n" | Set-Content -Path $IsoTemplatePath -Encoding UTF8
    foreach ($isoKind in @('--lib', '--pkg')) {
        $InitIsoDir = Join-Path $WorkDir ('init-iso' + $isoKind)
        $initIso = Invoke-Nik -NikHome $TestHome -Arguments @('init', $InitIsoDir, $isoKind, '--template', $IsoTemplatePath, '--fpc', '3.3.1') -AllowFailure
        Assert-True ($initIso.ExitCode -eq 2 -and $initIso.Output -match "Mode 'iso'.*cannot be used with $isoKind" -and -not (Test-Path $InitIsoDir)) "nik init $isoKind rejects a template with mode iso (exit 2, nothing created)"
    }
    $InitIsoProgDir = Join-Path $WorkDir 'init-iso-program'
    $initIsoProg = Invoke-Nik -NikHome $TestHome -Arguments @('init', $InitIsoProgDir, '--template', $IsoTemplatePath, '--fpc', '3.3.1') -AllowFailure
    Assert-True ($initIsoProg.ExitCode -eq 0 -and (Test-Path (Join-Path $InitIsoProgDir 'nik.yaml'))) 'nik init --program still accepts a template with mode iso'

    $InitYmlDir = Join-Path $WorkDir 'init-force-yml'
    New-Item -ItemType Directory -Force -Path $InitYmlDir | Out-Null
    "schemaVersion: 1`nprogram:`n  name: old-name`n  entry: src/old.pas`n  toolchain:`n    fpc: 3.2.2`n" | Set-Content -Path (Join-Path $InitYmlDir 'nik.yml') -Encoding UTF8
    $initYml = Invoke-Nik -NikHome $TestHome -Arguments @('init', $InitYmlDir, '--force', '--fpc', '3.3.1', '--name', 'new-name', '--json') -AllowFailure
    $initYmlObj = $null
    try { $initYmlObj = $initYml.Output | ConvertFrom-Json } catch { }
    Assert-True ($initYml.ExitCode -eq 0 -and $null -ne $initYmlObj -and $initYmlObj.manifestPath -eq (Join-Path $InitYmlDir 'nik.yml') -and -not (Test-Path (Join-Path $InitYmlDir 'nik.yaml')) -and (Get-Content -Raw (Join-Path $InitYmlDir 'nik.yml')) -match 'name: new-name') 'nik init --force overwrites an existing nik.yml instead of writing a second manifest nik.yaml'

    $InitAliasDir = Join-Path $WorkDir 'init-alias-flags'
    $initAlias = Invoke-Nik -NikHome $TestHome -Arguments @('init', $InitAliasDir, '--program', '--bin', '--fpc', '3.3.1', '--json') -AllowFailure
    $initAliasObj = $null
    try { $initAliasObj = $initAlias.Output | ConvertFrom-Json } catch { }
    Assert-True ($initAlias.ExitCode -eq 0 -and $null -ne $initAliasObj -and $initAliasObj.kind -eq 'program') 'nik init --program --bin (two names of one kind) creates a program'
    $initMixed = Invoke-Nik -NikHome $TestHome -Arguments @('init', (Join-Path $WorkDir 'init-mixed-flags'), '--lib', '--pkg', '--fpc', '3.3.1') -AllowFailure
    Assert-True ($initMixed.ExitCode -ne 0 -and $initMixed.Output -match 'Cannot combine') 'nik init still rejects two different project kinds (--lib --pkg)'

    # 11. Uninstall Compilers by exact version (rejects component IDs)
    $uninstById = Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'uninstall', $Mock322.SdkId) -AllowFailure
    Assert-True ($uninstById.ExitCode -ne 0 -and $uninstById.Output -match 'Invalid Free Pascal version') 'nik sdk uninstall rejects component IDs and requires exact version'

    $uninst322 = Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'uninstall', '3.2.2')
    Assert-True ($uninst322.ExitCode -eq 0) 'nik sdk uninstall 3.2.2 removes 3.2.2 Compiler'
    $uninst331 = Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'uninstall', '3.3.1')
    Assert-True ($uninst331.ExitCode -eq 0) 'nik sdk uninstall 3.3.1 removes 3.3.1 Compiler'
    Assert-True (-not (Test-Path $cfgPath)) 'No config.json created or left behind after SDK lifecycle'

    # 11b. nik sdk uninstall removes only the Compiler the version resolves to (the one nik build uses); another Compiler of the
    #      same version and target, such as an own build installed from a directory, stays until it is named again.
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

    # 12. Install from a local extracted Compiler directory
    $LocalSdkDir = Join-Path $StageRoot $Mock322.SdkId
    $instDir = Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'install', $LocalSdkDir)
    Assert-True ($instDir.ExitCode -eq 0 -and $instDir.Output -match 'Installed Compiler to') 'nik sdk install <local-dir> installs local extracted Compiler directory'
    $null = Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'uninstall', '3.2.2')

    # 13. nik build help & strict nik.yaml schema validation (artifact roots, typo detection, JSON preflight errors)
    $buildHelp = Invoke-Nik -NikHome $TestHome -Arguments @('build', '--help')
    Assert-True ($buildHelp.ExitCode -eq 0 -and $buildHelp.Output -match '--profile') 'nik build --help displays usage and options'

    # 13a. Root artifact key typo detection
    $BadRootDir = Join-Path $WorkDir 'bad-root-proj'
    New-Item -ItemType Directory -Force -Path $BadRootDir | Out-Null
    @"
progarm:
  name: typo-root
  entry: main.pas
"@ | Set-Content -Path (Join-Path $BadRootDir 'nik.yaml') -Encoding UTF8
    $badRootRes = Invoke-Nik -NikHome $TestHome -Arguments @('build', '-m', $BadRootDir) -AllowFailure
    Assert-True ($badRootRes.ExitCode -ne 0 -and $badRootRes.Output -match "Unknown key 'progarm'" -and $badRootRes.Output -match "did you mean 'program'") 'nik build detects root artifact key typos with suggestion'

    # 13b. Typo inside 'program:' section & JSON preflight error
    $BadProjDir = Join-Path $WorkDir 'bad-yaml-proj'
    New-Item -ItemType Directory -Force -Path $BadProjDir | Out-Null
    @"
program:
  name: typo-app
  entry: main.pas
  buid:
    mode: objfpc
"@ | Set-Content -Path (Join-Path $BadProjDir 'nik.yaml') -Encoding UTF8

    $typoRes = Invoke-Nik -NikHome $TestHome -Arguments @('build', '-m', $BadProjDir) -AllowFailure
    Assert-True ($typoRes.ExitCode -ne 0 -and $typoRes.Output -match "Unknown key 'buid'" -and $typoRes.Output -match "did you mean 'build'") 'nik build detects nested YAML key typos with line number and suggestion'

    $typoJson = (Invoke-Nik -NikHome $TestHome -Arguments @('build', '-m', $BadProjDir, '--json') -AllowFailure).Output | ConvertFrom-Json
    Assert-True ($typoJson.success -eq $false -and $typoJson.error -match "Unknown key 'buid'") 'nik build --json emits valid JSON on manifest validation error'

    # 13c. 'library:' without 'entry' hints about 'package:' for source unit collections
    $LibNoEntryDir = Join-Path $WorkDir 'lib-no-entry'
    New-Item -ItemType Directory -Force -Path $LibNoEntryDir | Out-Null
    @"
library:
  name: confused-lib
  build:
    unitPaths: [src]
"@ | Set-Content -Path (Join-Path $LibNoEntryDir 'nik.yaml') -Encoding UTF8
    $libNoEntryRes = Invoke-Nik -NikHome $TestHome -Arguments @('build', '-m', $LibNoEntryDir) -AllowFailure
    Assert-True ($libNoEntryRes.ExitCode -ne 0 -and $libNoEntryRes.Output -match "Did you mean 'package'") "nik build hints about 'package' when 'library' omits 'entry'"

    # 13e. 'package:' rejects top-level 'entry', and direct 'nik build' explains package nature
    $PkgWithEntryDir = Join-Path $WorkDir 'pkg-with-entry'
    $ValidPkgDir = Join-Path $WorkDir 'valid-pkg-only'
    New-Item -ItemType Directory -Force -Path $PkgWithEntryDir, $ValidPkgDir | Out-Null
    @"
package:
  name: invalid-pkg
  entry: main.pas
"@ | Set-Content -Path (Join-Path $PkgWithEntryDir 'nik.yaml') -Encoding UTF8
    $pkgEntryRes = Invoke-Nik -NikHome $TestHome -Arguments @('build', '-m', $PkgWithEntryDir) -AllowFailure
    Assert-True ($pkgEntryRes.ExitCode -ne 0 -and $pkgEntryRes.Output -match "cannot specify 'entry'") "nik build rejects 'entry' directly inside 'package'"

    @"
package:
  name: pure-units
  version: 0.1.0
  toolchain:
    fpc: 3.2.2
  build:
    unitPaths: [src]
"@ | Set-Content -Path (Join-Path $ValidPkgDir 'nik.yaml') -Encoding UTF8
    $pkgBuildRes = Invoke-Nik -NikHome $TestHome -Arguments @('build', '-m', $ValidPkgDir) -AllowFailure
    Assert-True ($pkgBuildRes.ExitCode -ne 0 -and $pkgBuildRes.Output -match "source unit package without a binary target") "nik build on 'package' explains that packages have no binary target"

    # 13f. Required exact toolchain.fpc validation (rejects missing fpc, SemVer ranges, and SDK IDs)
    $MissingFpcDir = Join-Path $WorkDir 'missing-fpc-proj'
    $RangeFpcDir   = Join-Path $WorkDir 'range-fpc-proj'
    New-Item -ItemType Directory -Force -Path $MissingFpcDir, $RangeFpcDir | Out-Null
    @"
program:
  name: no-fpc-app
  entry: main.pas
"@ | Set-Content -Path (Join-Path $MissingFpcDir 'nik.yaml') -Encoding UTF8
    $noFpcRes = Invoke-Nik -NikHome $TestHome -Arguments @('build', '-m', $MissingFpcDir) -AllowFailure
    Assert-True ($noFpcRes.ExitCode -ne 0 -and $noFpcRes.Output -match "Missing required 'program\.toolchain\.fpc'") 'nik build requires explicit toolchain.fpc in nik.yaml'

    @"
program:
  name: range-fpc-app
  entry: main.pas
  toolchain:
    fpc: ">=3.2.2"
"@ | Set-Content -Path (Join-Path $RangeFpcDir 'nik.yaml') -Encoding UTF8
    $rangeFpcRes = Invoke-Nik -NikHome $TestHome -Arguments @('build', '-m', $RangeFpcDir) -AllowFailure
    Assert-True ($rangeFpcRes.ExitCode -ne 0 -and $rangeFpcRes.Output -match "Invalid program\.toolchain\.fpc '>=3\.2\.2'") 'nik build rejects SemVer ranges in toolchain.fpc'

    # 13f. Target selector typo detection in 'targets:'
    $BadTargetDir = Join-Path $WorkDir 'bad-target-proj'
    New-Item -ItemType Directory -Force -Path $BadTargetDir | Out-Null
    @"
program:
  name: bad-target
  entry: main.pas
  targets:
    windwos:
      build:
        defines: [WIN]
"@ | Set-Content -Path (Join-Path $BadTargetDir 'nik.yaml') -Encoding UTF8
    $badTargetRes = Invoke-Nik -NikHome $TestHome -Arguments @('build', '-m', $BadTargetDir) -AllowFailure
    Assert-True ($badTargetRes.ExitCode -ne 0 -and $badTargetRes.Output -match "Unknown target selector 'windwos'" -and $badTargetRes.Output -match "did you mean 'windows'") "nik build detects target selector typos in 'targets'"

    # 13g. nik build automatic missing-SDK provisioning via mock index, --offline guard & --json stdout purity
    $AutoMockHome = Join-Path $WorkDir 'nikrun-auto-mock-home'
    $AutoMockProj = Join-Path $WorkDir 'auto-mock-proj'
    $AutoCorruptProj = Join-Path $WorkDir 'auto-corrupt-proj'
    New-Item -ItemType Directory -Force -Path $AutoMockHome, $AutoMockProj, $AutoCorruptProj | Out-Null

    @"
program:
  name: auto-mock-app
  entry: missing_entry.pas
  toolchain:
    fpc: 3.2.2
"@ | Set-Content -Path (Join-Path $AutoMockProj 'nik.yaml') -Encoding UTF8

    # --offline must NEVER touch the network (even with an unreachable index URL) and must report missing local Compiler cleanly
    $offlineMissHuman = Invoke-NikSplitStreams -NikHome $AutoMockHome -Arguments @('build', '-m', $AutoMockProj, '--offline') -EnvVars @{ NIKRUN_SDK_INDEX_URL = 'http://127.0.0.1:1/unreachable-index.json' } -AllowFailure
    Assert-True ($offlineMissHuman.ExitCode -ne 0 -and $offlineMissHuman.StdErr -match "Installed Free Pascal Compiler '3\.2\.2' not found" -and -not (Test-Path ([System.IO.Path]::Combine($AutoMockHome, 'sdk', 'compilers')))) 'nik build --offline fails cleanly without network access when required Compiler is missing locally'

    $offlineMissJsonRaw = Invoke-NikSplitStreams -NikHome $AutoMockHome -Arguments @('build', '-m', $AutoMockProj, '--offline', '--json') -EnvVars @{ NIKRUN_SDK_INDEX_URL = 'http://127.0.0.1:1/unreachable-index.json' } -AllowFailure
    Assert-True ($offlineMissJsonRaw.ExitCode -ne 0 -and [string]::IsNullOrWhiteSpace($offlineMissJsonRaw.StdErr)) 'nik build --offline --json keeps stderr clean and emits structured error on stdout'
    $offlineMissJson = $offlineMissJsonRaw.StdOut.Trim() | ConvertFrom-Json
    Assert-True ($offlineMissJson.success -eq $false -and $offlineMissJson.sdkInstalled -eq $false -and $offlineMissJson.error -match "Installed Free Pascal Compiler '3\.2\.2' not found") 'nik build --offline --json reports sdkInstalled=false and missing local Compiler error'

    # Corrupted SHA-256 archive must be rejected during nik build auto-install with clean JSON stdout
    @"
program:
  name: auto-corrupt-app
  entry: main.pas
  toolchain:
    fpc: 9.9.9
"@ | Set-Content -Path (Join-Path $AutoCorruptProj 'nik.yaml') -Encoding UTF8
    $corruptBuildRaw = Invoke-NikSplitStreams -NikHome $AutoMockHome -Arguments @('build', '-m', $AutoCorruptProj, '--json') -EnvVars @{ NIKRUN_SDK_INDEX_URL = $IndexUrl } -AllowFailure
    Assert-True ($corruptBuildRaw.ExitCode -ne 0 -and [string]::IsNullOrWhiteSpace($corruptBuildRaw.StdErr)) 'nik build --json keeps stdout/stderr clean when auto-installed Compiler fails SHA-256 verification'
    $corruptBuildJson = $corruptBuildRaw.StdOut.Trim() | ConvertFrom-Json
    Assert-True ($corruptBuildJson.success -eq $false -and $corruptBuildJson.sdkInstalled -eq $false -and $corruptBuildJson.error -match 'SHA-256 checksum mismatch' -and -not (Test-Path ([System.IO.Path]::Combine($AutoMockHome, 'sdk', 'compilers', $MockBad.SdkId)))) 'nik build rejects auto-downloaded Compiler archive with invalid SHA-256 checksum'

    # Online nik build --json downloads, SHA-256-verifies & installs missing 3.2.2 Compiler without polluting stdout, and reports sdkInstalled=true even when entry file fails afterwards
    $autoMockJsonRaw = Invoke-NikSplitStreams -NikHome $AutoMockHome -Arguments @('build', '-m', $AutoMockProj, '--json') -EnvVars @{ NIKRUN_SDK_INDEX_URL = $IndexUrl } -AllowFailure
    Assert-True ($autoMockJsonRaw.ExitCode -ne 0 -and [string]::IsNullOrWhiteSpace($autoMockJsonRaw.StdErr) -and $autoMockJsonRaw.StdOut.Trim() -notmatch "[\r\n]") 'nik build --json auto-installing missing Compiler emits single-line valid JSON on stdout with zero progress noise'
    $autoMockJson = $autoMockJsonRaw.StdOut.Trim() | ConvertFrom-Json
    Assert-True ($autoMockJson.sdkInstalled -eq $true -and $autoMockJson.error -match 'Entry source file not found') 'nik build --json reports sdkInstalled=true when Compiler was provisioned before subsequent preflight error'
    Assert-True (Test-Path ([System.IO.Path]::Combine($AutoMockHome, 'sdk', 'compilers', $Mock322.SdkId, 'bin', $Mock322.TargetTriplet, 'fpc.cfg'))) 'Auto-installed mock Compiler contains generated isolated fpc.cfg in ~/.nikrun/sdk/compilers'

    # 13g2. The toolchain section of nik.lock pins the SDK build: the automatic install takes the pinned build
    #       (not the newest), --locked refuses another installed build, and a pin the index no longer lists is an error.
    $Mock331New = New-MockSdkZip -Version '3.3.1' -GitRef 'main' -GitCommit 'b331b331b331b331b331b331b331b331b331b331' -TargetOs $HostOs -TargetCpu $HostCpu
    $pinIndexEntries = @()
    foreach ($pinMock in @(@($Mock331, '2026-11-10T12:00:00Z'), @($Mock331New, '2026-11-20T12:00:00Z'))) {
        $m = $pinMock[0]
        $pinIndexEntries += [ordered]@{
            id          = $m.SdkId
            channel     = $m.Channel
            fpc         = [ordered]@{ version = $m.FpcVersion }
            git         = [ordered]@{ ref = $m.GitRef; commit = $m.GitCommit }
            host        = [ordered]@{ os = $m.TargetOs; cpu = $m.TargetCpu; triplet = $m.TargetTriplet }
            builtAtUtc  = $pinMock[1]
            fileName    = $m.FileName
            sizeBytes   = $m.SizeBytes
            sha256      = $m.Sha256
            downloadUrl = "$BaseUrl/$($m.FileName)"
        }
    }
    [ordered]@{ schemaVersion = 1; releaseTag = 'fpc-sdk-pin-test'; updatedAtUtc = '2026-11-20T12:00:00Z'; compilers = $pinIndexEntries; targetUnits = @() } |
        ConvertTo-Json -Depth 6 | Set-Content -Path (Join-Path $ServerDir 'pin-index.json') -Encoding UTF8
    $PinIndexEnv = @{ NIKRUN_SDK_INDEX_URL = "$BaseUrl/pin-index.json" }

    $PinMockProj = Join-Path $WorkDir 'pin-mock-proj'
    New-Item -ItemType Directory -Force -Path $PinMockProj | Out-Null
    @"
program:
  name: pin-mock-app
  entry: missing_entry.pas
  toolchain:
    fpc: 3.3.1
"@ | Set-Content -Path (Join-Path $PinMockProj 'nik.yaml') -Encoding UTF8
    function Set-PinMockLock([string]$SdkId, [string]$Commit, [string]$Sha) {
        $shaLine = if ($Sha) { "`n    sha256: $Sha" } else { '' }
        "lockVersion: 1`n`ntoolchain:`n  - target: $HostCpu-$HostOs`n    fpc: 3.3.1`n    sdkId: $SdkId`n    gitCommit: $Commit$shaLine`n`npackages: []`n" |
            Set-Content -Path (Join-Path $PinMockProj 'nik.lock') -Encoding UTF8 -NoNewline
    }
    $PinMockHome = Join-Path $WorkDir 'nikrun-pin-mock-home'
    New-Item -ItemType Directory -Force -Path $PinMockHome | Out-Null

    Set-PinMockLock $Mock331.SdkId $Mock331.GitCommit $Mock331.Sha256
    $pinInstall = (Invoke-NikSplitStreams -NikHome $PinMockHome -Arguments @('build', '-m', $PinMockProj, '--locked', '--json') -EnvVars $PinIndexEnv -AllowFailure).StdOut.Trim() | ConvertFrom-Json
    Assert-True ($pinInstall.sdkInstalled -eq $true -and $pinInstall.error -match 'Entry source file not found' -and (Test-Path ([System.IO.Path]::Combine($PinMockHome, 'sdk', 'compilers', $Mock331.SdkId))) -and -not (Test-Path ([System.IO.Path]::Combine($PinMockHome, 'sdk', 'compilers', $Mock331New.SdkId)))) 'nik build installs the Compiler build nik.lock pins, not the newest build of the index'

    Set-PinMockLock $Mock331New.SdkId $Mock331New.GitCommit ''
    $pinLockedOffline = (Invoke-NikSplitStreams -NikHome $PinMockHome -Arguments @('build', '-m', $PinMockProj, '--locked', '--offline', '--json') -EnvVars $PinIndexEnv -AllowFailure).StdOut.Trim() | ConvertFrom-Json
    Assert-True ($pinLockedOffline.success -eq $false -and $pinLockedOffline.error -match 'commit b331b331' -and $pinLockedOffline.error -match "commit $($Mock331.GitCommit.Substring(0, 8))" -and $pinLockedOffline.error -match '--locked') "nik build --locked refuses an installed Compiler build other than the pinned one and names both commits"

    $pinLockedOnline = (Invoke-NikSplitStreams -NikHome $PinMockHome -Arguments @('build', '-m', $PinMockProj, '--locked', '--json') -EnvVars $PinIndexEnv -AllowFailure).StdOut.Trim() | ConvertFrom-Json
    Assert-True ($pinLockedOnline.sdkInstalled -eq $true -and $pinLockedOnline.error -match 'Entry source file not found' -and (Test-Path ([System.IO.Path]::Combine($PinMockHome, 'sdk', 'compilers', $Mock331New.SdkId)))) 'nik build --locked installs the pinned Compiler build when another build of that version is installed'

    $PinGoneHome = Join-Path $WorkDir 'nikrun-pin-gone-home'
    New-Item -ItemType Directory -Force -Path $PinGoneHome | Out-Null
    Set-PinMockLock 'nikrun-fpc-sdk-3.3.1-c0ffee00-gone' 'c0ffee00c0ffee00c0ffee00c0ffee00c0ffee00' ''
    $pinGone = (Invoke-NikSplitStreams -NikHome $PinGoneHome -Arguments @('build', '-m', $PinMockProj, '--json') -EnvVars $PinIndexEnv -AllowFailure).StdOut.Trim() | ConvertFrom-Json
    Assert-True ($pinGone.success -eq $false -and $pinGone.error -match 'no longer offers' -and $pinGone.error -match 'c0ffee00' -and -not (Test-Path ([System.IO.Path]::Combine($PinGoneHome, 'sdk', 'compilers', '*')))) 'nik build stops with a clear error when the SDK index no longer lists the pinned build'

    # 13g2. Stage 1 & Stage 2 Cross-Compiling Packs, Index Entries, & Fast-Fail Guards
    $MockCrossWinCpu    = if ("$HostCpu-$HostOs" -eq 'x86_64-win64') { 'aarch64' } else { 'x86_64' }
    $MockCrossLinuxCpu  = if ("$HostCpu-$HostOs" -eq 'x86_64-linux') { 'aarch64' } else { 'x86_64' }
    $MockTargetCrossWin   = New-MockTargetPackZip -Version '3.3.1' -GitRef 'main' -GitCommit $Mock331.GitCommit -TargetOs 'win64' -TargetCpu $MockCrossWinCpu
    $MockTargetCrossLinux = New-MockTargetPackZip -Version '3.3.1' -GitRef 'main' -GitCommit $Mock331.GitCommit -TargetOs 'linux' -TargetCpu $MockCrossLinuxCpu
    $MockToolsLinux       = New-MockCrossToolsZip -ToolsVersion '2.45.1' -TargetOs 'linux' -ToolsHostOs $HostOs -ToolsHostCpu $HostCpu
    $MockSysrootCrossLin  = New-MockSysrootZip -Baseline 'glibc-2.31' -Distro 'debian-11' -TargetOs 'linux' -TargetCpu $MockCrossLinuxCpu
    $CrossMockIndex = [ordered]@{
        schemaVersion = 1
        releaseTag    = 'fpc-cross-test'
        updatedAtUtc  = '2026-12-10T12:00:00Z'
        compilers     = @(
            [ordered]@{
                id          = $Mock331.SdkId
                channel     = $Mock331.Channel
                fpc         = [ordered]@{ version = $Mock331.FpcVersion }
                git         = [ordered]@{ ref = $Mock331.GitRef; commit = $Mock331.GitCommit }
                host        = [ordered]@{ os = $Mock331.TargetOs; cpu = $Mock331.TargetCpu; triplet = $Mock331.TargetTriplet }
                crossCpus   = @('x86_64', 'aarch64')
                builtAtUtc  = '2026-12-10T12:00:00Z'
                fileName    = $Mock331.FileName
                sizeBytes   = $Mock331.SizeBytes
                sha256      = $Mock331.Sha256
                downloadUrl = "$BaseUrl/$($Mock331.FileName)"
            }
        )
        targetUnits   = @(
            [ordered]@{
                id          = $MockTargetCrossWin.TargetPackId
                channel     = $MockTargetCrossWin.Channel
                fpc         = [ordered]@{ version = $MockTargetCrossWin.FpcVersion }
                git         = [ordered]@{ ref = $MockTargetCrossWin.GitRef; commit = $MockTargetCrossWin.GitCommit }
                target      = [ordered]@{ os = $MockTargetCrossWin.TargetOs; cpu = $MockTargetCrossWin.TargetCpu; triplet = $MockTargetCrossWin.TargetTriplet }
                builtAtUtc  = '2026-12-10T12:00:00Z'
                fileName    = $MockTargetCrossWin.FileName
                sizeBytes   = $MockTargetCrossWin.SizeBytes
                sha256      = $MockTargetCrossWin.Sha256
                downloadUrl = "$BaseUrl/$($MockTargetCrossWin.FileName)"
            },
            [ordered]@{
                id          = $MockTargetCrossLinux.TargetPackId
                channel     = $MockTargetCrossLinux.Channel
                fpc         = [ordered]@{ version = $MockTargetCrossLinux.FpcVersion }
                git         = [ordered]@{ ref = $MockTargetCrossLinux.GitRef; commit = $MockTargetCrossLinux.GitCommit }
                target      = [ordered]@{ os = $MockTargetCrossLinux.TargetOs; cpu = $MockTargetCrossLinux.TargetCpu; triplet = $MockTargetCrossLinux.TargetTriplet }
                builtAtUtc  = '2026-12-10T12:00:00Z'
                fileName    = $MockTargetCrossLinux.FileName
                sizeBytes   = $MockTargetCrossLinux.SizeBytes
                sha256      = $MockTargetCrossLinux.Sha256
                downloadUrl = "$BaseUrl/$($MockTargetCrossLinux.FileName)"
            }
        )
        crossTools    = @(
            [ordered]@{
                id          = $MockToolsLinux.ToolsId
                version     = $MockToolsLinux.Version
                host        = [ordered]@{ os = $MockToolsLinux.HostOs; cpu = $MockToolsLinux.HostCpu; triplet = $MockToolsLinux.HostTriplet }
                targetOs    = $MockToolsLinux.TargetOs
                targets     = $MockToolsLinux.Targets
                builtAtUtc  = '2026-12-10T12:00:00Z'
                fileName    = $MockToolsLinux.FileName
                sizeBytes   = $MockToolsLinux.SizeBytes
                sha256      = $MockToolsLinux.Sha256
                downloadUrl = "$BaseUrl/$($MockToolsLinux.FileName)"
            }
        )
        sysroots      = @(
            [ordered]@{
                id            = $MockSysrootCrossLin.SysrootId
                baseline      = $MockSysrootCrossLin.Baseline
                distro        = $MockSysrootCrossLin.Distro
                target        = [ordered]@{ os = $MockSysrootCrossLin.TargetOs; cpu = $MockSysrootCrossLin.TargetCpu; triplet = $MockSysrootCrossLin.TargetTriplet }
                dynamicLinker = $MockSysrootCrossLin.DynamicLinker
                builtAtUtc    = '2026-12-10T12:00:00Z'
                fileName      = $MockSysrootCrossLin.FileName
                sizeBytes     = $MockSysrootCrossLin.SizeBytes
                sha256        = $MockSysrootCrossLin.Sha256
                downloadUrl   = "$BaseUrl/$($MockSysrootCrossLin.FileName)"
            }
        )
    }
    $CrossIndexUrl = "$BaseUrl/cross-index.json"
    $CrossMockIndex | ConvertTo-Json -Depth 6 | Set-Content -Path (Join-Path $ServerDir 'cross-index.json') -Encoding UTF8

    $CrossMockHome = Join-Path $WorkDir 'nikrun-cross-mock-home'
    New-Item -ItemType Directory -Force -Path $CrossMockHome | Out-Null
    $instTargetLocal = Invoke-Nik -NikHome $CrossMockHome -Arguments @('sdk', 'install', $MockTargetCrossWin.ZipPath)
    Assert-True ($instTargetLocal.ExitCode -eq 0 -and $instTargetLocal.Output -match 'Installed Target Units to') 'nik sdk install <target-units.zip> auto-detects and installs local Target Units'

    $instToolsLocal = Invoke-Nik -NikHome $CrossMockHome -Arguments @('sdk', 'install', $MockToolsLinux.ZipPath)
    Assert-True ($instToolsLocal.ExitCode -eq 0 -and $instToolsLocal.Output -match 'Installed Cross-Tools to') 'nik sdk install <cross-tools.zip> auto-detects and installs local Cross-Tools'

    $instSysrootLocal = Invoke-Nik -NikHome $CrossMockHome -Arguments @('sdk', 'install', $MockSysrootCrossLin.ZipPath)
    Assert-True ($instSysrootLocal.ExitCode -eq 0 -and $instSysrootLocal.Output -match 'Installed Sysroot to') 'nik sdk install <sysroot.zip> auto-detects and installs local Sysroot'

    $crossListJson = (Invoke-Nik -NikHome $CrossMockHome -Arguments @('sdk', 'list', '--json')).Output | ConvertFrom-Json
    Assert-True (@($crossListJson.targetUnits).Count -eq 1 -and @($crossListJson.targetUnits)[0].id -eq $MockTargetCrossWin.TargetPackId -and @($crossListJson.targetUnits)[0].target.triplet -eq $MockTargetCrossWin.TargetTriplet) 'nik sdk list --json lists installed Target Units cleanly'
    Assert-True (@($crossListJson.crossTools).Count -eq 1 -and @($crossListJson.crossTools)[0].id -eq $MockToolsLinux.ToolsId) 'nik sdk list --json lists installed Cross-Tools cleanly'
    Assert-True (@($crossListJson.sysroots).Count -eq 1 -and @($crossListJson.sysroots)[0].id -eq $MockSysrootCrossLin.SysrootId) 'nik sdk list --json lists installed Sysroots cleanly'

    $uninstTarget = Invoke-Nik -NikHome $CrossMockHome -Arguments @('sdk', 'uninstall', '3.3.1', '--target', $MockTargetCrossWin.TargetTriplet, '--json')
    $uninstTargetObj = $uninstTarget.Output.Trim() | ConvertFrom-Json
    Assert-True ($uninstTarget.ExitCode -eq 0 -and @($uninstTargetObj.removed).Count -eq 1 -and @($uninstTargetObj.removed)[0].id -eq $MockTargetCrossWin.TargetPackId) "nik sdk uninstall 3.3.1 --target $($MockTargetCrossWin.TargetTriplet) removes Target Units cleanly"

    $uninstTools = Invoke-Nik -NikHome $CrossMockHome -Arguments @('sdk', 'uninstall', '--tools', 'linux', '--json')
    $uninstToolsObj = $uninstTools.Output.Trim() | ConvertFrom-Json
    Assert-True ($uninstTools.ExitCode -eq 0 -and @($uninstToolsObj.removed).Count -eq 1 -and @($uninstToolsObj.removed)[0].id -eq $MockToolsLinux.ToolsId) 'nik sdk uninstall --tools linux removes Cross-Tools cleanly'

    $uninstSysroot = Invoke-Nik -NikHome $CrossMockHome -Arguments @('sdk', 'uninstall', '--sysroot', $MockSysrootCrossLin.TargetTriplet, '--json')
    $uninstSysrootObj = $uninstSysroot.Output.Trim() | ConvertFrom-Json
    Assert-True ($uninstSysroot.ExitCode -eq 0 -and @($uninstSysrootObj.removed).Count -eq 1 -and @($uninstSysrootObj.removed)[0].id -eq $MockSysrootCrossLin.SysrootId) "nik sdk uninstall --sysroot $($MockSysrootCrossLin.TargetTriplet) removes Sysroot cleanly"

    $remCrossList = (Invoke-Nik -NikHome $CrossMockHome -Arguments @('sdk', 'list', '--remote', '--index-url', $CrossIndexUrl, '--json')).Output | ConvertFrom-Json
    Assert-True (@($remCrossList.targetUnits).Count -eq 2 -and @($remCrossList.crossTools).Count -eq 1 -and @($remCrossList.sysroots).Count -eq 1) 'nik sdk list --remote --json exposes remote targetUnits, crossTools, and sysroots'

    $instLinuxRemote = Invoke-Nik -NikHome $CrossMockHome -Arguments @('sdk', 'install', '3.3.1', '--target', $MockTargetCrossLinux.TargetTriplet, '--index-url', $CrossIndexUrl)
    Assert-True ($instLinuxRemote.ExitCode -eq 0 -and
        (Test-Path ([System.IO.Path]::Combine($CrossMockHome, 'sdk', 'targetunits', $MockTargetCrossLinux.TargetPackId, 'component.json'))) -and
        (Test-Path ([System.IO.Path]::Combine($CrossMockHome, 'sdk', 'crosstools', $MockToolsLinux.ToolsId, 'component.json'))) -and
        (Test-Path ([System.IO.Path]::Combine($CrossMockHome, 'sdk', 'sysroots', $MockSysrootCrossLin.SysrootId, 'component.json')))) "nik sdk install 3.3.1 --target $($MockTargetCrossLinux.TargetTriplet) installs Target Units, Cross-Tools, and Sysroot together from index.json"

    $CrossFailProj = Join-Path $WorkDir 'cross-fail-proj'
    New-Item -ItemType Directory -Force -Path $CrossFailProj | Out-Null
    @"
program:
  name: cross-fail-app
  entry: main.pas
  toolchain:
    fpc: 3.3.1
"@ | Set-Content -Path (Join-Path $CrossFailProj 'nik.yaml') -Encoding UTF8
    "program main;`nbegin`nend." | Set-Content -Path (Join-Path $CrossFailProj 'main.pas') -Encoding ASCII
    $UnsupStage3Target = if ($HostOs -eq 'darwin') { 'aarch64-win64' } else { 'x86_64-darwin' }
    $unsupportedBuild = Invoke-Nik -NikHome $CrossMockHome -Arguments @('build', '-m', $CrossFailProj, '--target', $UnsupStage3Target, '--offline') -AllowFailure
    Assert-True ($unsupportedBuild.ExitCode -ne 0 -and $unsupportedBuild.Output -match 'not supported' -and $unsupportedBuild.Output -match $UnsupStage3Target) "nik build --target $UnsupStage3Target fails fast with clear unsupported message before network/SDK download"

    $NonRunTarget = if ($HostOs -eq 'linux') { 'x86_64-darwin' } else { 'x86_64-linux' }
    $unsupportedRun = Invoke-Nik -NikHome $CrossMockHome -Arguments @('run', '-m', $CrossFailProj, '--target', $NonRunTarget, '--offline') -AllowFailure
    Assert-True ($unsupportedRun.ExitCode -ne 0 -and $unsupportedRun.Output -match 'nik build --target') 'nik run --target fails fast for non-runnable targets and points to nik build --target'

    # 13h. nik test: static discovery without a compiler (--list), naming conventions, JSON & error handling
    $TestListDir = Join-Path $WorkDir 'test-list-proj'
    $TestListSrc = Join-Path $TestListDir 'src'
    $TestListVendor = [System.IO.Path]::Combine($TestListDir, 'vendor', 'x')
    New-Item -ItemType Directory -Force -Path $TestListSrc, $TestListVendor | Out-Null
    @'
program:
  name: test-list-app
  entry: src/main.pas
  toolchain:
    fpc: 3.3.1
  build:
    unitPaths: [src]
'@ | Set-Content -Path (Join-Path $TestListDir 'nik.yaml') -Encoding UTF8
    'program main; begin end.' | Set-Content -Path (Join-Path $TestListSrc 'main.pas') -Encoding UTF8
    'unit plain; interface implementation end.' | Set-Content -Path (Join-Path $TestListSrc 'plain.pas') -Encoding UTF8
    @'
unit foo_test;
{$mode objfpc}{$H+}
interface
uses fpcunit, testregistry;
type
  TFoo = class(TTestCase)
  published
    procedure TestA;
    procedure TestB;
  end;
implementation
procedure TFoo.TestA; begin end;
procedure TFoo.TestB; begin end;
initialization
  RegisterTest(TFoo);
end.
'@ | Set-Content -Path (Join-Path $TestListSrc 'foo_test.pas') -Encoding UTF8
    @'
unit bar.test;
{$mode objfpc}{$H+}
interface
uses fpcunit, testregistry;
type
  TBar = class(TTestCase)
  published
    procedure TestC;
  end;
implementation
procedure TBar.TestC; begin end;
end.
'@ | Set-Content -Path (Join-Path $TestListSrc 'bar.test.pas') -Encoding UTF8
    @'
unit y_test;
interface
implementation
end.
'@ | Set-Content -Path (Join-Path $TestListVendor 'y_test.pas') -Encoding UTF8

    $testHelp = Invoke-Nik -NikHome $TestHome -Arguments @('test', '--help')
    Assert-True ($testHelp.ExitCode -eq 0 -and $testHelp.Output -match '--json-stream' -and $testHelp.Output -match 'FILTER') 'nik test --help documents filters and --json-stream'
    Assert-True ((Invoke-Nik -NikHome $TestHome -Arguments @('--help')).Output -match '(?m)^\s+test\s+Discover') 'nik --help lists the test command'

    $listJson = (Invoke-Nik -NikHome $TestHome -Arguments @('test', '-m', $TestListDir, '--list', '--json')).Output | ConvertFrom-Json
    $listIds = @($listJson.tests | ForEach-Object { $_.id })
    Assert-True ($listJson.success -eq $true -and $listJson.mode -eq 'list' -and $listIds.Count -eq 3) 'nik test --list --json discovers both *_test.pas and *.test.pas units (3 tests)'
    Assert-True (($listIds -contains 'foo_test.TFoo.TestA') -and ($listIds -contains 'bar.test.TBar.TestC')) 'nik test --list reports ids as <unit>.<Class>.<Method> including dotted unit names'
    Assert-True (-not ($listIds | Where-Object { $_ -match '^y_test' })) 'nik test --list ignores test units outside the project unit paths'
    $listA = $listJson.tests | Where-Object { $_.id -eq 'foo_test.TFoo.TestA' }
    Assert-True ($listA.line -gt 0 -and $listA.file -match 'foo_test\.pas$') 'nik test --list reports the test method file and line'
    Assert-True (@($listJson.warnings).Count -eq 1 -and $listJson.warnings[0].message -match 'RegisterTest') 'nik test --list warns when a test unit never calls RegisterTest'

    $listFiltered = (Invoke-Nik -NikHome $TestHome -Arguments @('test', '-m', $TestListDir, '--list', '--json', 'foo_test')).Output | ConvertFrom-Json
    Assert-True (@($listFiltered.tests).Count -eq 2) 'nik test --list <filter> selects tests by unit prefix'
    $listGlob = (Invoke-Nik -NikHome $TestHome -Arguments @('test', '-m', $TestListDir, '--list', '--json', '*.TestC')).Output | ConvertFrom-Json
    Assert-True (@($listGlob.tests).Count -eq 1 -and $listGlob.tests[0].method -eq 'TestC') 'nik test --list supports * wildcards in filters'

    $noMatch = Invoke-Nik -NikHome $TestHome -Arguments @('test', '-m', $TestListDir, 'nothing.here') -AllowFailure
    Assert-True ($noMatch.ExitCode -eq 2 -and $noMatch.Output -match 'No tests match') 'nik test exits with 2 when no test matches the filter'
    $badOpt = Invoke-Nik -NikHome $TestHome -Arguments @('test', '--bogus') -AllowFailure
    Assert-True ($badOpt.ExitCode -eq 2 -and $badOpt.Output -match 'unknown flag: --bogus') 'nik test rejects unknown options with exit code 2'
    $badOptStream = Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '--json-stream', '--bogus') -AllowFailure
    $badOptEvents = @($badOptStream.StdOut -split "`r?`n" | Where-Object { $_.Trim() -ne '' } | ForEach-Object { $_ | ConvertFrom-Json })
    Assert-True ($badOptStream.ExitCode -eq 2 -and [string]::IsNullOrWhiteSpace($badOptStream.StdErr) -and $badOptEvents.Count -eq 2 -and $badOptEvents[0].event -eq 'build' -and $badOptEvents[0].success -eq $false -and $badOptEvents[1].event -eq 'summary' -and $badOptEvents[1].error -match 'unknown flag: --bogus') 'nik test --json-stream reports an unknown option as build and summary events with empty stderr'
    $bothJson = Invoke-Nik -NikHome $TestHome -Arguments @('test', '--json', '--json-stream') -AllowFailure
    Assert-True ($bothJson.ExitCode -eq 2) 'nik test rejects --json combined with --json-stream'

    # A package without entry and unitPaths searches the project directory (flat); finding nothing names the searched directories
    $NoPathsDir = Join-Path $WorkDir 'test-no-unitpaths-proj'
    New-Item -ItemType Directory -Force -Path (Join-Path $NoPathsDir 'sub') | Out-Null
    @'
package:
  name: no-unitpaths
  toolchain:
    fpc: 3.3.1
'@ | Set-Content -Path (Join-Path $NoPathsDir 'nik.yaml') -Encoding UTF8
    $noTestsRes = Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $NoPathsDir, '--json') -AllowFailure
    $noTestsJson = $noTestsRes.StdOut.Trim() | ConvertFrom-Json
    Assert-True ($noTestsRes.ExitCode -eq 0 -and $noTestsJson.success -eq $true -and @($noTestsJson.warnings | Where-Object { $_.message -match 'No tests found \(searched: \./\)' }).Count -eq 1) 'nik test --json warns with the searched directories when it finds no tests (exit 0)'
    $noTestsHuman = Invoke-Nik -NikHome $TestHome -Arguments @('test', '-m', $NoPathsDir) -AllowFailure
    Assert-True ($noTestsHuman.ExitCode -eq 0 -and $noTestsHuman.Output -match 'No tests found \(searched: \./\)') 'nik test names the searched directories when it finds no tests'
    $noTestsStream = Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $NoPathsDir, '--json-stream') -AllowFailure
    $noTestsEvents = @($noTestsStream.StdOut -split "`r?`n" | Where-Object { $_.Trim() -ne '' } | ForEach-Object { $_ | ConvertFrom-Json })
    Assert-True ($noTestsStream.ExitCode -eq 0 -and $noTestsEvents.Count -eq 2 -and $noTestsEvents[0].event -eq 'build' -and $noTestsEvents[0].success -eq $true -and $noTestsEvents[1].event -eq 'summary' -and $noTestsEvents[1].success -eq $true) 'nik test --json-stream without tests emits a build event before the summary'
    $badTimeout = Invoke-Nik -NikHome $TestHome -Arguments @('test', '-m', $NoPathsDir, '--timeout', '-1') -AllowFailure
    Assert-True ($badTimeout.ExitCode -eq 2 -and $badTimeout.Output -match '--timeout') 'nik test rejects a negative --timeout with exit code 2'
    @'
unit root_test;
interface
uses fpcunit, testregistry;
type
  TRoot = class(TTestCase)
  published
    procedure TestRoot;
  end;
implementation
procedure TRoot.TestRoot; begin end;
initialization
  RegisterTest(TRoot);
end.
'@ | Set-Content -Path (Join-Path $NoPathsDir 'root_test.pas') -Encoding UTF8
    'unit sub_test; interface implementation end.' | Set-Content -Path ([System.IO.Path]::Combine($NoPathsDir, 'sub', 'sub_test.pas')) -Encoding UTF8
    $rootList = (Invoke-Nik -NikHome $TestHome -Arguments @('test', '-m', $NoPathsDir, '--list', '--json')).Output | ConvertFrom-Json
    $rootIds = @($rootList.tests | ForEach-Object { $_.id })
    Assert-True ($rootIds.Count -eq 1 -and $rootIds[0] -eq 'root_test.TRoot.TestRoot') 'nik test --list searches the project directory (flat) of a package without entry and unitPaths'

    # Removed test.entry / test.output are rejected with a migration hint
    $OldEntryDir = Join-Path $WorkDir 'test-old-entry-proj'
    New-Item -ItemType Directory -Force -Path $OldEntryDir | Out-Null
    @'
program:
  name: old-entry
  entry: main.pas
  toolchain:
    fpc: 3.3.1
  test:
    entry: tests/all.pas
'@ | Set-Content -Path (Join-Path $OldEntryDir 'nik.yaml') -Encoding UTF8
    $oldEntryRes = Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $OldEntryDir, '--json') -AllowFailure
    $oldEntryJson = $oldEntryRes.StdOut.Trim() | ConvertFrom-Json
    Assert-True ($oldEntryRes.ExitCode -ne 0 -and $oldEntryJson.success -eq $false -and $oldEntryJson.error -match 'no longer supported' -and [string]::IsNullOrWhiteSpace($oldEntryRes.StdErr)) 'nik test --json reports a removed test.entry as a JSON error with empty stderr'

    # 14. End-to-end real FPC SDK archive install + nik build tests (if dist/, .work/sdk-cache/, or -RealSdkZipPath exists)
    if (-not $SkipRealArchive) {
        $RealZip = if (-not [string]::IsNullOrWhiteSpace($RealSdkZipPath) -and (Test-Path $RealSdkZipPath)) {
            Get-Item $RealSdkZipPath
        } else {
            $SearchDirs = @(@(
                (Join-Path $RepoRoot 'dist'),
                ([System.IO.Path]::Combine($RepoRoot, '.work', 'sdk-cache')),
                ([System.IO.Path]::Combine((Split-Path -Parent $RepoRoot), 'sdk', 'dist'))
            ) | Where-Object { Test-Path $_ })

            if ($SearchDirs.Count -gt 0) {
                Get-ChildItem -Path $SearchDirs -Filter "nikrun-fpc-sdk-*-$HostCpu-$HostOs.zip" -ErrorAction SilentlyContinue |
                    Sort-Object LastWriteTime -Descending |
                    Select-Object -First 1
            } else {
                $null
            }
        }

        if ($null -ne $RealZip) {
            Write-Host "`n==> Running real FPC SDK archive + nik build end-to-end tests ($($RealZip.Name))..." -ForegroundColor Cyan
            $realInst = Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'install', $RealZip.FullName)
            Assert-True ($realInst.ExitCode -eq 0) "Installed real FPC SDK archive via 'nik sdk install <zip>'"

            $realList = (Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'list', '--json')).Output | ConvertFrom-Json
            $realFpcVersion = [string]$realList.compilers[0].fpc.version
            $realInfo = (Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'info', $realFpcVersion, '--json')).Output | ConvertFrom-Json
            Assert-True ($realInfo.healthy -eq $true) 'Real FPC SDK passes nik sdk info <version> health check'

            # End-to-end nik init -> nik build -> run executable
            $QuickInitDir = Join-Path $WorkDir 'quick-init-app'
            $quickInitRes = Invoke-Nik -NikHome $TestHome -Arguments @('init', $QuickInitDir)
            Assert-True ($quickInitRes.ExitCode -eq 0) 'nik init scaffolds runnable program project with installed real SDK'
            $quickBuild = (Invoke-Nik -NikHome $TestHome -Arguments @('build', '-m', $QuickInitDir, '--json')).Output | ConvertFrom-Json
            Assert-True ($quickBuild.success -eq $true -and $quickBuild.toolchain.sdkInstalled -eq $false -and (Test-Path $quickBuild.output.binaryPath)) 'nik build compiles freshly initialized nik init project out of the box (sdkInstalled=false when already present)'
            $quickExpectedDir = [System.IO.Path]::GetFullPath((Join-Path (Join-Path $QuickInitDir '.nik') 'bin'))
            $quickActualDir = [System.IO.Path]::GetFullPath([System.IO.Path]::GetDirectoryName($quickBuild.output.binaryPath))
            Assert-True ($quickActualDir -eq $quickExpectedDir) "nik build writes the default output to <project>/.nik/bin ($quickActualDir)"
            # 'nik build <file>' leaves the binary in ./.nik/bin of the current directory
            $SingleFileDir = Join-Path $WorkDir 'single-file-build'
            New-Item -ItemType Directory -Force -Path $SingleFileDir | Out-Null
            Set-Content -Path (Join-Path $SingleFileDir 'hello.pas') -Value "program hello;`nbegin`n  WriteLn('single file');`nend." -Encoding ASCII
            Push-Location $SingleFileDir
            try {
                $singleBuild = (Invoke-Nik -NikHome $TestHome -Arguments @('build', 'hello.pas', '--json')).Output | ConvertFrom-Json
            } finally {
                Pop-Location
            }
            $singleExpectedDir = [System.IO.Path]::GetFullPath((Join-Path (Join-Path $SingleFileDir '.nik') 'bin'))
            Assert-True ($singleBuild.success -eq $true -and ([System.IO.Path]::GetFullPath([System.IO.Path]::GetDirectoryName($singleBuild.output.binaryPath)) -eq $singleExpectedDir) -and (Test-Path $singleBuild.output.binaryPath)) "nik build <file> writes the binary to ./.nik/bin of the current directory ($($singleBuild.output.binaryPath))"
            # 'nik run' passes the exit code of the program through unchanged
            Set-Content -Path (Join-Path $SingleFileDir 'halts.pas') -Value "program halts;`nbegin`n  Halt(3);`nend." -Encoding ASCII
            Push-Location $SingleFileDir
            try {
                $haltRun = Invoke-Nik -NikHome $TestHome -Arguments @('run', 'halts.pas', '--quiet') -AllowFailure
            } finally {
                Pop-Location
            }
            Assert-True ($haltRun.ExitCode -eq 3) "nik run returns the exit code of the program (Halt(3) -> $($haltRun.ExitCode))"

            # 'nik run' hands arguments with spaces, quotes, apostrophes and backslashes over unchanged. nik reads
            # its own command line like CommandLineToArgvW and quotes for the Free Pascal runtime of the program.
            # An empty argument cannot be tested here: the runtime of Free Pascal 3.3 never yields one on Windows.
            # Embedded double quotes cannot be tested on Windows with Free Pascal 3.2: its setup_arguments skips
            # doubled '""' without emitting '"' (fixed in Free Pascal 3.3).
            Set-Content -Path (Join-Path $SingleFileDir 'args.pas') -Value "program args;`nvar`n  I: Integer;`nbegin`n  WriteLn(ParamCount);`n  for I := 1 to ParamCount do`n    WriteLn('[', ParamStr(I), ']');`nend." -Encoding ASCII
            $fpcSupportsWindowsDoubleQuotes = (-not $IsWin) -or ($realFpcVersion -match '^(\d+)\.(\d+)' -and (([int]$Matches[1] -gt 3) -or (([int]$Matches[1] -eq 3) -and ([int]$Matches[2] -ge 3))))
            if ($fpcSupportsWindowsDoubleQuotes) {
                $runArgs = @('a b', 'x"y', "it's", 'C:\dir with space\', 'a\\"b', 'plain')
            } else {
                $runArgs = @('a b', "it's", 'C:\dir with space\', 'a\\b', 'plain')
            }
            if (-not $IsWin) {
                $runArgs = @('') + $runArgs
            }
            $argsPsi = New-Object System.Diagnostics.ProcessStartInfo
            $argsPsi.FileName = $NikExe
            $argsPsi.WorkingDirectory = $SingleFileDir
            foreach ($a in (@('--no-color', '--nikrun-home', $TestHome, 'run', 'args.pas', '--quiet', '--') + $runArgs)) { $argsPsi.ArgumentList.Add($a) }
            $argsPsi.UseShellExecute = $false
            $argsPsi.RedirectStandardOutput = $true
            $argsPsi.RedirectStandardError = $true
            $argsProc = [System.Diagnostics.Process]::Start($argsPsi)
            $argsErrTask = $argsProc.StandardError.ReadToEndAsync()
            $argsOut = $argsProc.StandardOutput.ReadToEnd()
            $argsProc.WaitForExit()
            $argsErr = $argsErrTask.GetAwaiter().GetResult()
            $argsExpected = (@("$($runArgs.Count)") + ($runArgs | ForEach-Object { "[$_]" })) -join "`n"
            $argsActual = (($argsOut -split "`r?`n") | Where-Object { $_ -ne '' }) -join "`n"
            Assert-True ($argsProc.ExitCode -eq 0 -and $argsActual -ceq $argsExpected) "nik run passes arguments with spaces, quotes, apostrophes and backslashes unchanged (got: $argsActual $argsErr)"

            # A compile error is one error: FPC's closing 'There were N errors' line is not counted again
            Set-Content -Path (Join-Path $SingleFileDir 'broken.pas') -Value "program broken;`nbegin`n  NoSuchProc;`nend." -Encoding ASCII
            Push-Location $SingleFileDir
            try {
                $brokenJsonRes = Invoke-Nik -NikHome $TestHome -Arguments @('build', 'broken.pas', '--json') -AllowFailure
                $brokenHuman = Invoke-Nik -NikHome $TestHome -Arguments @('build', 'broken.pas') -AllowFailure
            } finally {
                Pop-Location
            }
            $brokenJson = $brokenJsonRes.Output | ConvertFrom-Json
            $brokenSummaryDiags = @($brokenJson.diagnostics | Where-Object { $_.code -eq 10026 })
            Assert-True ($brokenJson.success -eq $false -and $brokenJson.counts.errors -eq 1 -and $brokenSummaryDiags.Count -eq 0) "nik build --json counts one compile error once (errors=$($brokenJson.counts.errors), summary lines=$($brokenSummaryDiags.Count))"
            Assert-True ($brokenHuman.ExitCode -ne 0 -and $brokenHuman.Output -match '\(1 error\(s\)') "nik build reports '1 error(s)' for one compile error ($($brokenHuman.Output))"

            # Unit cache: description changes keep it, build-relevant changes and --clean empty it (also the generated files)
            $CacheAppDir = Join-Path $WorkDir 'cache-app'
            New-Item -ItemType Directory -Force -Path $CacheAppDir | Out-Null
            "program cacheapp;`nbegin`n  WriteLn('cache app');`nend." | Set-Content -Path (Join-Path $CacheAppDir 'cacheapp.pas') -Encoding ASCII
            $cacheYaml = @"
program:
  name: cache-app
  description: first
  entry: cacheapp.pas
  toolchain:
    fpc: $($realInfo.fpc.version)
"@
            $cacheYaml | Set-Content -Path (Join-Path $CacheAppDir 'nik.yaml') -Encoding UTF8
            $cacheFirst = (Invoke-Nik -NikHome $TestHome -Arguments @('build', '-m', $CacheAppDir, '--json')).Output | ConvertFrom-Json
            $cacheDir = [string]$cacheFirst.output.cacheDir
            $cacheMarker = Join-Path $cacheDir 'keep.marker'
            Set-Content -Path $cacheMarker -Value 'x'
            $cacheYaml.Replace('description: first', 'description: second') | Set-Content -Path (Join-Path $CacheAppDir 'nik.yaml') -Encoding UTF8
            $cacheSecond = (Invoke-Nik -NikHome $TestHome -Arguments @('build', '-m', $CacheAppDir, '--json')).Output | ConvertFrom-Json
            Assert-True ($cacheSecond.success -eq $true -and (Test-Path $cacheMarker)) 'a changed description in nik.yaml keeps the unit cache'
            ($cacheYaml.Replace('description: first', 'description: second') + "`n  build:`n    defines: [CACHE_APP_EXTRA]`n") | Set-Content -Path (Join-Path $CacheAppDir 'nik.yaml') -Encoding UTF8
            $cacheThird = (Invoke-Nik -NikHome $TestHome -Arguments @('build', '-m', $CacheAppDir, '--json')).Output | ConvertFrom-Json
            Assert-True ($cacheThird.success -eq $true -and -not (Test-Path $cacheMarker)) 'a new define in nik.yaml empties the unit cache'
            # The unit directory and the generated files are siblings in the cache slot of the build
            $cacheGenDir = Join-Path (Split-Path $cacheDir) 'gen'
            $genMarker = Join-Path $cacheGenDir 'keep.marker'
            Set-Content -Path $genMarker -Value 'x'
            $cacheClean = (Invoke-Nik -NikHome $TestHome -Arguments @('build', '-m', $CacheAppDir, '--clean', '--json')).Output | ConvertFrom-Json
            Assert-True ($cacheClean.success -eq $true -and -not (Test-Path $genMarker) -and (Test-Path (Join-Path $cacheGenDir 'nikmanifest.pas'))) 'nik build --clean also regenerates the generated files'

            # A second build of the same cache waits until the first one is done instead of emptying it underneath
            $cacheLockPath = "$(Split-Path $cacheDir).lock"
            $heldLock = [System.IO.File]::Open($cacheLockPath, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
            try {
                $lockErrFile = Join-Path $WorkDir 'cache-lock.err'
                $lockOutFile = Join-Path $WorkDir 'cache-lock.out'
                $lockProc = Start-Process -FilePath $NikExe -ArgumentList (@('--no-color', '--nikrun-home', $TestHome, 'build', '-m', $CacheAppDir, '--clean') | ForEach-Object { '"' + $_ + '"' }) -RedirectStandardError $lockErrFile -RedirectStandardOutput $lockOutFile -NoNewWindow -PassThru
                $null = $lockProc.Handle
                $lockWaitSeen = $false
                $lockDeadline = (Get-Date).AddSeconds(60)
                while ((Get-Date) -lt $lockDeadline -and -not $lockProc.HasExited) {
                    if ((Test-Path $lockErrFile) -and ((Get-Content -Raw $lockErrFile) -match 'Waiting for another nik')) {
                        $lockWaitSeen = $true
                        break
                    }
                    Start-Sleep -Milliseconds 200
                }
                Assert-True ($lockWaitSeen -and -not $lockProc.HasExited) "a second nik build of the same unit cache waits for the first one and says so (exited=$($lockProc.HasExited), stderr: $(Get-Content -Raw $lockErrFile))"
            } finally {
                $heldLock.Dispose()
            }
            if (-not $lockProc.WaitForExit(180000)) {
                $lockProc.Kill($true)
                throw 'nik build did not finish after the unit cache lock was released'
            }
            Assert-True ($lockProc.ExitCode -eq 0) "the waiting nik build continues once the unit cache is free ($(Get-Content -Raw $lockErrFile))"
            $quickOut = (& $quickBuild.output.binaryPath).Trim()
            Assert-True ($quickOut -eq 'Hello from quick-init-app!') "Compiled nik init starter binary runs cleanly ($quickOut)"

            # Generated unit 'nikmanifest' + Windows resource from the 'windows' section, --build-version override
            $MetaDir = Join-Path $WorkDir 'meta-app'
            New-Item -ItemType Directory -Force -Path (Join-Path $MetaDir 'src'), (Join-Path $MetaDir 'assets') | Out-Null
            Copy-Item -Force (Join-Path $RepoRoot 'brand/ico/nikrun.ico') (Join-Path $MetaDir 'assets/app.ico')
            $copyright = "$([char]0x00A9) 2026 Beispiel GmbH $([char]0x2013) `"Demo`" \ Test"
            @"
schemaVersion: 1
program:
  name: meta-app
  version: 1.4.2
  description: "Metadata demo"
  entry: src/meta.pas
  toolchain:
    fpc: $($realInfo.fpc.version)
  build:
    unitPaths: [src]
  windows:
    icon: assets/app.ico
    info:
      company: Beispiel GmbH
      copyright: "$($copyright.Replace('\', '\\').Replace('"', '\"'))"
      flags: [prerelease]
    manifest:
      dpiAwareness: perMonitorV2
      utf8: true
"@ | Set-Content -Path (Join-Path $MetaDir 'nik.yaml') -Encoding UTF8
            @'
program meta;
{$mode objfpc}{$H+}
uses nikmanifest;
begin
  WriteLn(ProjectName, '|', ProjectVersion, '|', ProjectVersionMajor, '.', ProjectVersionMinor, '.',
    ProjectVersionPatch, '.', ProjectVersionBuild, '|', BuildProfile);
end.
'@ | Set-Content -Path (Join-Path $MetaDir 'src/meta.pas') -Encoding ASCII

            $metaPlain = (Invoke-Nik -NikHome $TestHome -Arguments @('build', '-m', $MetaDir, '--json')).Output | ConvertFrom-Json
            Assert-True ($metaPlain.success -eq $true -and (& $metaPlain.output.binaryPath).Trim() -eq 'meta-app|1.4.2|1.4.2.0|debug') 'nik build generates unit nikmanifest with the manifest version and build profile'

            $metaTag = 'v0.2.0-build.16-channel.stable'
            $metaTagged = (Invoke-Nik -NikHome $TestHome -Arguments @('build', '-m', $MetaDir, '--build-version', $metaTag, '--json')).Output | ConvertFrom-Json
            Assert-True ($metaTagged.success -eq $true -and (& $metaTagged.output.binaryPath).Trim() -eq "meta-app|$metaTag|0.2.0.16|debug") 'nik build --build-version replaces the version in nikmanifest and derives the numeric parts from the build number'

            # A second build with unchanged inputs reuses the cached nikmanifest unit and must still find its resource
            $metaAgain = (Invoke-Nik -NikHome $TestHome -Arguments @('build', '-m', $MetaDir, '--build-version', $metaTag, '--json')).Output | ConvertFrom-Json
            Assert-True ($metaAgain.success -eq $true -and (& $metaAgain.output.binaryPath).Trim() -eq "meta-app|$metaTag|0.2.0.16|debug") 'an unchanged second nik build reuses the cached nikmanifest unit and still links the resource'

            # Non-ASCII manifest values reach the program as UTF-8, independent of the ANSI code page.
            # On Unix the program converts to UnicodeString only with cwstring: without a widestring
            # manager the RTL turns every byte into one character and ignores the code page.
            $Utf8MetaDir = Join-Path $WorkDir 'meta-utf8'
            New-Item -ItemType Directory -Force -Path $Utf8MetaDir | Out-Null
            @"
program:
  name: meta-utf8
  description: Gr$([char]0x00FC)$([char]0x00DF)e $([char]0x2192) ok
  authors: [J$([char]0x00FC)rgen]
  entry: meta.pas
  toolchain:
    fpc: $($realInfo.fpc.version)
"@ | Set-Content -Path (Join-Path $Utf8MetaDir 'nik.yaml') -Encoding UTF8
            @'
program meta;
{$mode objfpc}{$H+}
uses {$IFDEF UNIX}cwstring,{$ENDIF} nikmanifest;
procedure WriteHex(const U: UnicodeString);
var
  I: Integer;
begin
  for I := 1 to Length(U) do
    Write(HexStr(Ord(U[I]), 4));
end;

var
  S: string;
begin
  WriteHex(UnicodeString(ProjectDescription));
  Write('|');
  S := ProjectAuthors;
  WriteHex(UnicodeString(S));
  WriteLn;
end.
'@ | Set-Content -Path (Join-Path $Utf8MetaDir 'meta.pas') -Encoding ASCII
            $utf8Meta = (Invoke-Nik -NikHome $TestHome -Arguments @('build', '-m', $Utf8MetaDir, '--json')).Output | ConvertFrom-Json
            $utf8MetaOut = if ($utf8Meta.success -eq $true) { (& $utf8Meta.output.binaryPath).Trim() } else { '' }
            Assert-True ($utf8MetaOut -eq '0047007200FC00DF0065002021920020006F006B|004A00FC007200670065006E') "nikmanifest keeps non-ASCII manifest values intact ($utf8MetaOut)"

            if ($IsWin) {
                $metaExe = $metaTagged.output.binaryPath
                $metaInfo = (Get-Item $metaExe).VersionInfo
                Assert-True ($metaInfo.CompanyName -eq 'Beispiel GmbH' -and $metaInfo.FileDescription -eq 'Metadata demo' -and $metaInfo.ProductName -eq 'meta-app') 'windows section writes company, description and product into the VERSIONINFO'
                Assert-True ($metaInfo.FileVersion -eq $metaTag -and $metaInfo.FileMajorPart -eq 0 -and $metaInfo.FileMinorPart -eq 2 -and $metaInfo.FileBuildPart -eq 0 -and $metaInfo.FilePrivatePart -eq 16 -and $metaInfo.IsPreRelease) 'VERSIONINFO follows --build-version (numeric parts, prerelease flag)'
                Assert-True ($metaInfo.LegalCopyright -ceq $copyright) 'VERSIONINFO keeps non-ASCII characters, quotes and backslashes of info strings intact'
                if (-not ('NikTest.ResourceProbe' -as [type])) {
                    Add-Type -Namespace NikTest -Name ResourceProbe -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("shell32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)] public static extern uint ExtractIconEx(string file, int index, System.IntPtr[] large, System.IntPtr[] small, uint count);
[System.Runtime.InteropServices.DllImport("kernel32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)] public static extern System.IntPtr LoadLibraryEx(string file, System.IntPtr reserved, uint flags);
[System.Runtime.InteropServices.DllImport("kernel32.dll")] public static extern System.IntPtr FindResource(System.IntPtr module, System.IntPtr name, System.IntPtr type);
'@
                }
                Assert-True ([NikTest.ResourceProbe]::ExtractIconEx($metaExe, -1, $null, $null, 0) -ge 1) 'windows.icon is embedded as the application icon'
                $metaModule = [NikTest.ResourceProbe]::LoadLibraryEx($metaExe, [System.IntPtr]::Zero, 2)
                Assert-True ($metaModule -ne [System.IntPtr]::Zero -and [NikTest.ResourceProbe]::FindResource($metaModule, [System.IntPtr]1, [System.IntPtr]24) -ne [System.IntPtr]::Zero) 'windows.manifest embeds the generated application manifest (RT_MANIFEST)'

                # Without 'uses nikmanifest' the resource is never linked: nik says so
                $NoUseDir = Join-Path $WorkDir 'meta-app-nouse'
                New-Item -ItemType Directory -Force -Path (Join-Path $NoUseDir 'src') | Out-Null
                (Get-Content -Raw (Join-Path $MetaDir 'nik.yaml')) -replace 'name: meta-app', 'name: nouse-app' -replace 'src/meta.pas', 'src/nouse.pas' -replace 'assets/app.ico', '../meta-app/assets/app.ico' | Set-Content -Path (Join-Path $NoUseDir 'nik.yaml') -Encoding UTF8
                "program nouse;`nbegin`n  WriteLn('x');`nend." | Set-Content -Path (Join-Path $NoUseDir 'src/nouse.pas') -Encoding ASCII
                $noUse = Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('build', '-m', $NoUseDir)
                Assert-True ($noUse.StdErr -match 'uses nikmanifest') 'nik build warns when the windows section is set but no source uses nikmanifest'
                $noUseJson = (Invoke-Nik -NikHome $TestHome -Arguments @('build', '-m', $NoUseDir, '--json')).Output | ConvertFrom-Json
                $noUseWarnings = @(if ($noUseJson.PSObject.Properties.Name -contains 'warnings') { $noUseJson.warnings } else { @() })
                Assert-True ($noUseJson.success -eq $true -and $noUseWarnings.Count -eq 1 -and $noUseWarnings[0].message -match 'uses nikmanifest' -and ([string]$noUseWarnings[0].file).EndsWith('nik.yaml')) 'nik build --json lists the warning about nikmanifest in warnings[]'

                # Windows treats a program without manifest whose name looks like an installer (update, setup, patch, ...)
                # as one and refuses to start it without administrator rights (error 740). A windows section without
                # 'manifest' embeds a manifest with requestedExecutionLevel asInvoker.
                $UpdateDir = Join-Path $WorkDir 'installer-name'
                New-Item -ItemType Directory -Force -Path $UpdateDir | Out-Null
                @"
program:
  name: update
  entry: update.pas
  toolchain:
    fpc: $($realInfo.fpc.version)
  windows:
    info:
      company: Beispiel GmbH
"@ | Set-Content -Path (Join-Path $UpdateDir 'nik.yaml') -Encoding UTF8
                "program update;`nuses nikmanifest;`nbegin`n  WriteLn('update runs');`nend." | Set-Content -Path (Join-Path $UpdateDir 'update.pas') -Encoding ASCII
                $updateRun = Invoke-Nik -NikHome $TestHome -Arguments @('run', '-m', $UpdateDir, '--quiet') -AllowFailure
                Assert-True ($updateRun.ExitCode -eq 0 -and $updateRun.Output -match 'update runs') "nik run starts a program named 'update' whose windows section has no manifest ($($updateRun.Output))"
                $updateExe = Join-Path $UpdateDir '.nik/bin/update.exe'
                $updateModule = [NikTest.ResourceProbe]::LoadLibraryEx($updateExe, [System.IntPtr]::Zero, 2)
                Assert-True ($updateModule -ne [System.IntPtr]::Zero -and [NikTest.ResourceProbe]::FindResource($updateModule, [System.IntPtr]1, [System.IntPtr]24) -ne [System.IntPtr]::Zero) 'a windows section without manifest embeds the default application manifest (RT_MANIFEST)'

                # Without a manifest nik cannot help, but the error names the program and explains error 740
                $PatchDir = Join-Path $WorkDir 'installer-name-plain'
                New-Item -ItemType Directory -Force -Path $PatchDir | Out-Null
                @"
program:
  name: patch
  entry: patch.pas
  toolchain:
    fpc: $($realInfo.fpc.version)
"@ | Set-Content -Path (Join-Path $PatchDir 'nik.yaml') -Encoding UTF8
                "program patch;`nbegin`n  WriteLn('patch runs');`nend." | Set-Content -Path (Join-Path $PatchDir 'patch.pas') -Encoding ASCII
                $patchRun = Invoke-Nik -NikHome $TestHome -Arguments @('run', '-m', $PatchDir, '--quiet') -AllowFailure
                # Whether Windows asks for elevation depends on the UAC settings of the host: either it runs, or nik explains why not
                Assert-True (($patchRun.ExitCode -eq 0 -and $patchRun.Output -match 'patch runs') -or ($patchRun.Output -match 'Cannot start .*patch\.exe' -and $patchRun.Output -match 'administrator rights' -and $patchRun.Output -notmatch 'Failed to execute')) "nik run names the program and explains error 740 when Windows wants administrator rights ($($patchRun.Output))"
            }

            # End-to-end nik build auto-install of a real missing FPC SDK via local HTTP index (--offline vs --json vs cached second run)
            # Serve from a subdirectory so a real 3.2.2 archive with the same commit hash as $Mock322 never collides with the mock zip.
            $RealServerSubDir = Join-Path $ServerDir 'real-sdk'
            New-Item -ItemType Directory -Force -Path $RealServerSubDir | Out-Null
            $RealServerZipPath = Join-Path $RealServerSubDir $RealZip.Name
            Copy-Item -Force $RealZip.FullName $RealServerZipPath
            $RealZipSha = (Get-FileHash -Path $RealServerZipPath -Algorithm SHA256).Hash.ToLowerInvariant()
            $RealZipLen = (Get-Item $RealServerZipPath).Length
            $RealIndexObj = [ordered]@{
                schemaVersion = 1
                releaseTag    = 'fpc-sdk-real-e2e'
                updatedAtUtc  = '2026-11-19T12:00:00Z'
                compilers     = @(
                    [ordered]@{
                        id          = [string]$realInfo.id
                        channel     = if ($realInfo.PSObject.Properties['channel'] -and $realInfo.channel) { [string]$realInfo.channel } else { 'stable' }
                        fpc         = [ordered]@{ version = [string]$realInfo.fpc.version }
                        git         = [ordered]@{ ref = [string]$realInfo.git.ref; commit = [string]$realInfo.git.commit }
                        host        = [ordered]@{ os = [string]$realInfo.host.os; cpu = [string]$realInfo.host.cpu; triplet = [string]$realInfo.host.triplet }
                        builtAtUtc  = '2026-11-19T12:00:00Z'
                        fileName    = $RealZip.Name
                        sizeBytes   = $RealZipLen
                        sha256      = $RealZipSha
                        downloadUrl = "$BaseUrl/real-sdk/$($RealZip.Name)"
                    }
                )
                targetUnits   = @()
            }
            $RealIndexObj | ConvertTo-Json -Depth 6 | Set-Content -Path (Join-Path $ServerDir 'real-sdk-index.json') -Encoding UTF8
            $RealIndexUrl = "$BaseUrl/real-sdk-index.json"

            $AutoRealHome = Join-Path $WorkDir 'nikrun-auto-real-home'
            New-Item -ItemType Directory -Force -Path $AutoRealHome | Out-Null

            $autoRealOffline = Invoke-NikSplitStreams -NikHome $AutoRealHome -Arguments @('build', '-m', $QuickInitDir, '--offline') -EnvVars @{ NIKRUN_SDK_INDEX_URL = $RealIndexUrl } -AllowFailure
            Assert-True ($autoRealOffline.ExitCode -ne 0 -and $autoRealOffline.StdErr -match "Installed Free Pascal Compiler '$([regex]::Escape($realFpcVersion))' not found" -and -not (Test-Path ([System.IO.Path]::Combine($AutoRealHome, 'sdk', 'compilers')))) 'nik build --offline refuses to download real Compiler into empty NIKRUN_HOME'

            $autoRealFirst = Invoke-NikSplitStreams -NikHome $AutoRealHome -Arguments @('build', '-m', $QuickInitDir, '--clean', '--json') -EnvVars @{ NIKRUN_SDK_INDEX_URL = $RealIndexUrl }
            Assert-True ([string]::IsNullOrWhiteSpace($autoRealFirst.StdErr) -and $autoRealFirst.StdOut.Trim() -notmatch "[\r\n]" -and $autoRealFirst.StdOut.Trim() -match '^\{') 'nik build --json auto-installing real SDK emits pure single-line JSON on stdout with empty stderr'
            $autoRealFirstJson = $autoRealFirst.StdOut.Trim() | ConvertFrom-Json
            Assert-True ($autoRealFirstJson.success -eq $true -and $autoRealFirstJson.toolchain.sdkInstalled -eq $true -and $autoRealFirstJson.toolchain.fpcVersion -eq $realFpcVersion -and (Test-Path $autoRealFirstJson.toolchain.installPath) -and (Test-Path $autoRealFirstJson.toolchain.fpcCfg) -and (Test-Path $autoRealFirstJson.output.binaryPath)) 'nik build --json automatically downloads, SHA-256-verifies, configures fpc.cfg, compiles project, and sets toolchain.sdkInstalled=true'
            $autoRealOut = (& $autoRealFirstJson.output.binaryPath).Trim()
            Assert-True ($autoRealOut -eq 'Hello from quick-init-app!') "Binary compiled with auto-installed real SDK executes cleanly ($autoRealOut)"

            $autoRealSecond = Invoke-NikSplitStreams -NikHome $AutoRealHome -Arguments @('build', '-m', $QuickInitDir, '--json') -EnvVars @{ NIKRUN_SDK_INDEX_URL = 'http://127.0.0.1:1/unreachable-index.json' }
            $autoRealSecondJson = $autoRealSecond.StdOut.Trim() | ConvertFrom-Json
            Assert-True ($autoRealSecondJson.success -eq $true -and $autoRealSecondJson.toolchain.sdkInstalled -eq $false) 'Subsequent nik build --json uses newly installed local SDK without network and sets toolchain.sdkInstalled=false'

            # Create a local 'package:' dependency + multi-profile 'program:' + shared 'library:'
            $DepDir = Join-Path $WorkDir 'ext-greeting'
            $DepSrc = Join-Path $DepDir 'src'
            $AppDir = Join-Path $WorkDir 'sample-app'
            $AppSrc = Join-Path $AppDir 'src'
            $AppInc = Join-Path $AppDir 'inc'
            $LibDir = Join-Path $WorkDir 'sample-lib'
            $LibSrc = Join-Path $LibDir 'src'
            New-Item -ItemType Directory -Force -Path $DepSrc, $AppSrc, $AppInc, $LibSrc | Out-Null

            @"
package:
  name: ext-greeting
  version: 0.3.0
  description: "Sample local unit package"
  license: MIT
  toolchain:
    fpc: $($realInfo.fpc.version)
  build:
    mode: objfpc
    unitPaths: [src]
  test:
    dependencies:
      mock-assert: https://github.com/example/mock-assert@^0.1.0
"@ | Set-Content -Path (Join-Path $DepDir 'nik.yaml') -Encoding UTF8

            @"
unit ExtGreeting;
{`$mode objfpc}{`$H+}
interface
function GetGreetingPrefix: string;
implementation
function GetGreetingPrefix: string;
begin
  Result := 'EXT_OK';
end;
end.
"@ | Set-Content -Path (Join-Path $DepSrc 'ExtGreeting.pas') -Encoding UTF8

            @"
const APP_BANNER = 'INC_OK';
"@ | Set-Content -Path (Join-Path $AppInc 'banner.inc') -Encoding UTF8

            @"
unit AppHelper;
interface
type
  TIntHelper = type helper for Integer
    function AddTen: Integer;
  end;

function UnusedParamCheck(AUsed, AUnused: Integer): Integer;

implementation

function TIntHelper.AddTen: Integer;
begin
  Result := Self + 10;
end;

function UnusedParamCheck(AUsed, AUnused: Integer): Integer;
begin
  Result := AUsed;
end;

end.
"@ | Set-Content -Path (Join-Path $AppSrc 'AppHelper.pas') -Encoding UTF8

            @"
program MainEntry;
uses
  SysUtils, ExtGreeting, AppHelper;
{`$I banner.inc}
var
  N: Integer;
  Tags: string;
begin
  N := 30;
  N += 2; // C-style operator enabled via build.cOperators
  N := UnusedParamCheck(N.AddTen, 99); // Type helper enabled via build.modeSwitches
  Assert(N = 42, 'Expected 42');
  Tags := GetGreetingPrefix + '|' + APP_BANNER + '|' + IntToStr(N) + '|STR' + IntToStr(SizeOf(Char));
  {`$IFDEF BASE_TAG}Tags := Tags + '|BASE';{`$ENDIF}
  {`$IFDEF TARGET_OS_OK}Tags := Tags + '|TOS';{`$ENDIF}
  {`$IFDEF TARGET_CPU_OK}Tags := Tags + '|TCPU';{`$ENDIF}
  {`$IFDEF DEBUG}Tags := Tags + '|DEBUG';{`$ENDIF}
  {`$IFDEF EXTRA_DBG}Tags := Tags + '|EXTRA_DBG';{`$ENDIF}
  {`$IFDEF RELEASE}Tags := Tags + '|RELEASE';{`$ENDIF}
  {`$IFDEF ONLY_CUSTOM}Tags := Tags + '|ONLY_CUSTOM';{`$ENDIF}
  WriteLn(Tags);
end.
"@ | Set-Content -Path (Join-Path $AppSrc 'MainEntry.pas') -Encoding UTF8

            @"
schemaVersion: 1

program:
  name: sample-app
  version: 0.2.0
  entry: src/MainEntry.pas
  output: out/custom-binary

  toolchain:
    fpc: $($realInfo.fpc.version)

  build:
    mode: objfpc
    longStrings: true
    cOperators: true
    modeSwitches: [advancedRecords, typeHelpers]
    includePaths: [inc]
    unitPaths: [src]
    defines: [BASE_TAG]
    warnings:
      hints: true
      suppress: [5024]

  dependencies:
    ext-greeting:
      path: ../ext-greeting

  test:
    build:
      unitPaths: [tests]
      defines: [TESTING]
      heaptrc: true
    dependencies:
      test-only-helper: https://github.com/example/test-only-helper@^1.0.0

  targets:
    windows:
      build:
        defines: [TARGET_OS_OK]
    unix:
      build:
        defines: [TARGET_OS_OK]
    "$($realInfo.host.triplet.Split('-')[0])":
      build:
        defines: [TARGET_CPU_OK]

  profiles:
    debug:
      build:
        defines: [EXTRA_DBG]
        debugInfo: dwarf2
    custom:
      output: out/alt-binary
      build:
        defines: [`$reset, ONLY_CUSTOM]
    missing-sdk:
      toolchain:
        fpc: "9.8.7"
"@ | Set-Content -Path (Join-Path $AppDir 'nik.yaml') -Encoding UTF8

            # 14a. Default debug profile build (--json) -> direct ppc* invocation, package dep, targets, modeswitches, warnings.suppress
            $dbgBuildRaw = Invoke-Nik -NikHome $TestHome -Arguments @('build', '-m', $AppDir, '--json')
            $dbgBuild = $dbgBuildRaw.Output | ConvertFrom-Json
            Assert-True ($dbgBuild.success -eq $true -and $dbgBuild.project.kind -eq 'program' -and $dbgBuild.project.profile -eq 'debug') 'nik build --json succeeds for program manifest in default debug profile'
            Assert-True ($dbgBuild.toolchain.compilerBinary -match 'ppc') 'nik build invokes SDK ppc* backend directly (bypassing fpc wrapper)'
            Assert-True (Test-Path $dbgBuild.output.binaryPath) 'nik build produces binary at custom program.output path'
            Assert-True (Test-Path $dbgBuild.output.cacheDir) 'nik build creates isolated .nik/cache/<sdk>/<profile>/cli-build directory'
            Assert-True (@($dbgBuild.diagnostics | Where-Object { $_.code -eq 5024 }).Count -eq 0) 'warnings.suppress [5024] suppresses unused parameter hint cleanly'

            $dbgRunOut = (& $dbgBuild.output.binaryPath).Trim()
            Assert-True ($dbgRunOut -match '^EXT_OK\|INC_OK\|42\|' -and $dbgRunOut -match '\|BASE\|TOS\|TCPU\|DEBUG\|EXTRA_DBG$') "Debug binary reflects package dep, cOperators, modeSwitches, targets overlays, and profile defines ($dbgRunOut)"

            # 14b. Release profile build (-p release) -> separate cache, smaller stripped binary, RELEASE define
            $legacyRelOpt = Invoke-Nik -NikHome $TestHome -Arguments @('build', '-m', $AppDir, '--release') -AllowFailure
            Assert-True ($legacyRelOpt.ExitCode -ne 0 -and $legacyRelOpt.Output -match 'unknown flag: --release') 'nik build rejects --release shorthand in favor of uniform -p/--profile'

            $relBuild = (Invoke-Nik -NikHome $TestHome -Arguments @('build', '-m', $AppDir, '-p', 'release', '--json')).Output | ConvertFrom-Json
            Assert-True ($relBuild.success -eq $true -and $relBuild.project.profile -eq 'release') 'nik build -p release builds release profile'
            Assert-True ($relBuild.output.cacheDir -ne $dbgBuild.output.cacheDir) 'Release and debug profiles use distinct checkout-local cache directories'
            Assert-True ($relBuild.output.sizeBytes -lt $dbgBuild.output.sizeBytes) 'Release profile produces smaller stripped binary than DWARF debug profile'
            $relRunOut = (& $relBuild.output.binaryPath).Trim()
            Assert-True ($relRunOut -match '\|BASE\|TOS\|TCPU\|RELEASE$') "Release binary carries BASE_TAG + target overlays + RELEASE defines ($relRunOut)"

            # 14c. Custom profile overriding program.output and $reset defines
            $custBuild = (Invoke-Nik -NikHome $TestHome -Arguments @('build', '-m', $AppDir, '--profile', 'custom', '--json')).Output | ConvertFrom-Json
            Assert-True ($custBuild.success -eq $true -and $custBuild.output.binaryPath -match 'alt-binary') 'Custom profile overrides program.output'
            $custRunOut = (& $custBuild.output.binaryPath).Trim()
            Assert-True ($custRunOut -notmatch 'BASE' -and $custRunOut -match '\|ONLY_CUSTOM$') "Custom profile `$reset replaces base and target defines cleanly ($custRunOut)"

            # 14d. Profile overriding toolchain.fpc triggers target Compiler lookup (--offline local check & online remote index lookup)
            $missSdkOffline = Invoke-Nik -NikHome $TestHome -Arguments @('build', '-m', $AppDir, '--profile', 'missing-sdk', '--offline') -AllowFailure
            Assert-True ($missSdkOffline.ExitCode -ne 0 -and $missSdkOffline.Output -match "Installed Free Pascal Compiler '9\.8\.7' not found") 'Profile toolchain.fpc override selects profile-specific Compiler version (--offline)'
            $missSdkOnline = Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('build', '-m', $AppDir, '--profile', 'missing-sdk') -EnvVars @{ NIKRUN_SDK_INDEX_URL = $RealIndexUrl } -AllowFailure
            Assert-True ($missSdkOnline.ExitCode -ne 0 -and $missSdkOnline.StdErr -match "No prebuilt Compiler '9\.8\.7' found") 'Profile toolchain.fpc override attempts remote lookup when online and fails cleanly if absent from index'

            # 14e. Shared 'library:' build produces native .dll/.so/.dylib automatically
            @"
library SampleLib;
{`$mode objfpc}{`$H+}

function MultiplyInts(A, B: Int32): Int32; cdecl;
begin
  Result := A * B;
end;

exports
  MultiplyInts;

begin
end.
"@ | Set-Content -Path (Join-Path $LibSrc 'SampleLib.pas') -Encoding UTF8

            @"
library:
  name: samplemath
  version: 0.1.0
  entry: src/SampleLib.pas
  output: out/samplemath
  toolchain:
    fpc: $($realInfo.fpc.version)
"@ | Set-Content -Path (Join-Path $LibDir 'nik.yaml') -Encoding UTF8

            $libBuild = (Invoke-Nik -NikHome $TestHome -Arguments @('build', '-m', $LibDir, '-p', 'release', '--json')).Output | ConvertFrom-Json
            Assert-True ($libBuild.success -eq $true -and $libBuild.project.kind -eq 'library') "nik build compiles 'library:' manifest cleanly"
            Assert-True ((Test-Path $libBuild.output.binaryPath) -and ($libBuild.output.binaryPath -match '\.(dll|so|dylib)$')) "Shared library output automatically uses OS extension ($($libBuild.output.binaryPath))"

            # 14e2. Real Stage 1 Cross-Compile E2E test (when matching Target Pack ZIP is provided or alongside RealZip)
            $RealCrossZip = if (-not [string]::IsNullOrWhiteSpace($RealTargetPackZipPath) -and (Test-Path $RealTargetPackZipPath)) {
                Get-Item $RealTargetPackZipPath
            } elseif ($IsWin) {
                $RealCrossSearchDir = $RealZip.DirectoryName
                Get-ChildItem -Path $RealCrossSearchDir -Filter "nikrun-fpc-target-$realFpcVersion-$($realInfo.git.commit.Substring(0, 8))-x86_64-win64.zip" -ErrorAction SilentlyContinue |
                    Select-Object -First 1
            } else {
                $null
            }
            if ($null -ne $RealCrossZip) {
                Write-Host "`n==> Running real Stage 1 cross-compile E2E tests ($($RealCrossZip.Name))..." -ForegroundColor Cyan
                $instRealTarget = Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'install', $RealCrossZip.FullName)
                Assert-True ($instRealTarget.ExitCode -eq 0) "Installed real Target Units Pack ($($RealCrossZip.Name))"

                $CrossAppDir = Join-Path $WorkDir 'real-cross-win64'
                $CrossAppSrc = Join-Path $CrossAppDir 'src'
                New-Item -ItemType Directory -Force -Path $CrossAppSrc | Out-Null
                @"
program:
  name: cross-hello
  version: 1.0.0
  description: Stage 1 cross-compile test
  entry: src/CrossMain.pas
  toolchain:
    fpc: $realFpcVersion
  build:
    mode: objfpc
    longStrings: true
  targets:
    x86_64:
      build:
        defines: [CROSS_X64_OK]
"@ | Set-Content -Path (Join-Path $CrossAppDir 'nik.yaml') -Encoding UTF8
                @"
program cross_hello;
uses nikmanifest;
var
  Out: string;
begin
  Out := BuildTarget;
  {`$IFDEF CROSS_X64_OK}Out := Out + '|CROSS_X64_OK';{`$ENDIF}
  WriteLn(Out);
end.
"@ | Set-Content -Path (Join-Path $CrossAppSrc 'CrossMain.pas') -Encoding UTF8

                $crossBuild = (Invoke-Nik -NikHome $TestHome -Arguments @('build', '-m', $CrossAppDir, '--target', 'x86_64-win64', '--json')).Output | ConvertFrom-Json
                Assert-True ($crossBuild.success -eq $true -and $crossBuild.toolchain.crossBuild -eq $true -and $crossBuild.toolchain.hostTriplet -eq [string]$realInfo.host.triplet -and $crossBuild.toolchain.targetTriplet -eq 'x86_64-win64') 'nik build --target x86_64-win64 reports crossBuild=true, hostTriplet, and targetTriplet'
                $crossExpectedDir = [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($CrossAppDir, '.nik', 'bin', 'x86_64-win64'))
                $crossActualDir = [System.IO.Path]::GetFullPath([System.IO.Path]::GetDirectoryName($crossBuild.output.binaryPath))
                Assert-True ($crossActualDir -eq $crossExpectedDir -and (Test-Path $crossBuild.output.binaryPath)) "Cross build places output under .nik/bin/x86_64-win64 ($($crossBuild.output.binaryPath))"

                # Check PE machine header 0x8664 (IMAGE_FILE_MACHINE_AMD64)
                $peFs = [System.IO.File]::OpenRead($crossBuild.output.binaryPath)
                try {
                    $peBr = New-Object System.IO.BinaryReader($peFs)
                    $peFs.Position = 0x3C
                    $peOffset = $peBr.ReadInt32()
                    $peFs.Position = $peOffset + 4
                    $peMachine = $peBr.ReadUInt16()
                } finally {
                    $peFs.Close()
                }
                Assert-True ($peMachine -eq 0x8664) "Cross-compiled x86_64-win64 binary has PE machine type 0x8664 (got 0x$($peMachine.ToString('X4')))"

                $crossRunOut = (& $crossBuild.output.binaryPath).Trim()
                Assert-True ($crossRunOut -eq 'x86_64-win64|CROSS_X64_OK') "Cross-compiled x86_64-win64 executable runs cleanly with nikmanifest BuildTarget + x86_64 defines ($crossRunOut)"
            }

            # 14e3. Real Stage 2 Linux Cross-Compile E2E test
            if (-not [string]::IsNullOrWhiteSpace($RealCrossToolsZipPath) -and (Test-Path $RealCrossToolsZipPath) -and
                -not [string]::IsNullOrWhiteSpace($RealLinuxTargetPackZipPath) -and (Test-Path $RealLinuxTargetPackZipPath) -and
                -not [string]::IsNullOrWhiteSpace($RealLinuxSysrootZipPath) -and (Test-Path $RealLinuxSysrootZipPath)) {
                Write-Host "`n==> Running real Stage 2 Linux cross-compile E2E tests..." -ForegroundColor Cyan
                $instTools = Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'install', $RealCrossToolsZipPath)
                Assert-True ($instTools.ExitCode -eq 0) "Installed real Cross-Tools pack ($RealCrossToolsZipPath)"

                $instLinTgt = Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'install', $RealLinuxTargetPackZipPath)
                Assert-True ($instLinTgt.ExitCode -eq 0) "Installed real Linux Target Pack ($RealLinuxTargetPackZipPath)"

                $instLinSys = Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'install', $RealLinuxSysrootZipPath)
                Assert-True ($instLinSys.ExitCode -eq 0) "Installed real Linux Sysroot ($RealLinuxSysrootZipPath)"

                $linuxSdkList = (Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'list', '--json')).Output | ConvertFrom-Json
                $linuxSysItem = @($linuxSdkList.sysroots)[0]
                $linuxTriplet = [string]$linuxSysItem.target.triplet
                $linuxCpu     = [string]$linuxSysItem.target.cpu

                $LinuxCrossDir = Join-Path $WorkDir 'real-cross-linux'
                $LinuxCrossSrc = Join-Path $LinuxCrossDir 'src'
                New-Item -ItemType Directory -Force -Path $LinuxCrossSrc | Out-Null
                @"
program:
  name: cross-linux-hello
  version: 1.0.0
  description: Stage 2 Linux cross-compile E2E
  entry: src/LinuxMain.pas
  toolchain:
    fpc: $realFpcVersion
  build:
    mode: objfpc
    longStrings: true
  targets:
    linux:
      build:
        defines: [CROSS_LINUX_OK]
"@ | Set-Content -Path (Join-Path $LinuxCrossDir 'nik.yaml') -Encoding UTF8
                @"
program cross_linux_hello;
uses
  cthreads, cwstring, SysUtils, Classes, nikmanifest;
var
  Out: string;
  SL: TStringList;
begin
  SL := TStringList.Create;
  try
    SL.Add(BuildTarget);
    {`$IFDEF CROSS_LINUX_OK}SL.Add('CROSS_LINUX_OK');{`$ENDIF}
    Out := StringReplace(Trim(SL.Text), LineEnding, '|', [rfReplaceAll]);
    WriteLn(Out);
  finally
    SL.Free;
  end;
end.
"@ | Set-Content -Path (Join-Path $LinuxCrossSrc 'LinuxMain.pas') -Encoding UTF8

                $linBuild = (Invoke-Nik -NikHome $TestHome -Arguments @('build', '-m', $LinuxCrossDir, '--target', $linuxTriplet, '--offline', '--json')).Output | ConvertFrom-Json
                Assert-True ($linBuild.success -eq $true -and $linBuild.toolchain.crossBuild -eq $true -and $linBuild.toolchain.targetTriplet -eq $linuxTriplet -and -not [string]::IsNullOrWhiteSpace($linBuild.toolchain.crossToolsId) -and -not [string]::IsNullOrWhiteSpace($linBuild.toolchain.sysrootId)) "nik build --target $linuxTriplet --offline compiles with CrossTools and Sysroot ($($linBuild.toolchain.crossToolsId), $($linBuild.toolchain.sysrootId))"
                Assert-True (Test-Path $linBuild.output.binaryPath) "Linux ELF output exists at $($linBuild.output.binaryPath)"

                $elfBytes = [System.IO.File]::ReadAllBytes($linBuild.output.binaryPath)
                $elfMagicOk = ($elfBytes.Length -ge 20) -and ($elfBytes[0] -eq 0x7F) -and ($elfBytes[1] -eq 0x45) -and ($elfBytes[2] -eq 0x4C) -and ($elfBytes[3] -eq 0x46)
                $elfMachine = [BitConverter]::ToUInt16($elfBytes, 18)
                $expectedElfMachine = if ($linuxCpu -eq 'aarch64') { 0x00B7 } else { 0x003E }
                Assert-True ($elfMagicOk -and $elfMachine -eq $expectedElfMachine) "Cross-compiled $linuxTriplet binary is valid ELF with e_machine=0x$($expectedElfMachine.ToString('X4')) (got 0x$($elfMachine.ToString('X4')))"

                # Verify --sysroot override flag works identically
                $customSysrootRoot = Join-Path ([string]$linuxSysItem.installPath) 'sysroot'
                $linOverrideBuild = (Invoke-Nik -NikHome $TestHome -Arguments @('build', '-m', $LinuxCrossDir, '--target', $linuxTriplet, '--sysroot', $customSysrootRoot, '--clean', '--offline', '--json')).Output | ConvertFrom-Json
                Assert-True ($linOverrideBuild.success -eq $true -and $linOverrideBuild.toolchain.sysrootPath -eq $customSysrootRoot -and $null -eq $linOverrideBuild.toolchain.sysrootId) "nik build --target $linuxTriplet --sysroot override links cleanly without managed sysroot lookup"

                if ($IsWin -and (Get-Command wsl.exe -ErrorAction SilentlyContinue)) {
                    $elfFull = [System.IO.Path]::GetFullPath($linBuild.output.binaryPath)
                    $driveLetter = $elfFull.Substring(0, 1).ToLowerInvariant()
                    $wslElfPath = '/mnt/' + $driveLetter + $elfFull.Substring(2).Replace('\', '/')
                    $verOut = (& wsl.exe -- readelf -V $wslElfPath 2>&1) -join "`n"
                    Assert-True ($LASTEXITCODE -eq 0 -and $verOut -match 'GLIBC_') "readelf -V inspects ELF version table on $wslElfPath"
                    $higherGlibc = $verOut -match 'GLIBC_2\.(3[2-9]|[4-9][0-9])'
                    Assert-True (-not $higherGlibc) "ELF requires only <= GLIBC_2.31 symbols (no GLIBC_2.32+ symbols)"

                    $wslArch = (& wsl.exe -- uname -m).Trim()
                    if (($linuxCpu -eq 'aarch64' -and $wslArch -eq 'aarch64') -or ($linuxCpu -eq 'x86_64' -and $wslArch -eq 'x86_64')) {
                        $wslRunOut = (& wsl.exe -- $wslElfPath).Trim()
                        Assert-True ($LASTEXITCODE -eq 0 -and $wslRunOut -eq "$linuxTriplet|CROSS_LINUX_OK") "Cross-compiled $linuxTriplet ELF executes directly in WSL2 with expected output ($wslRunOut)"
                    }
                }
            }

            # 14f. Structured compiler diagnostics on broken source (--json)
            $BrokenDir = Join-Path $WorkDir 'broken-app'
            New-Item -ItemType Directory -Force -Path $BrokenDir | Out-Null
            @"
program:
  name: broken-app
  entry: broken.pas
  toolchain:
    fpc: $($realInfo.fpc.version)
"@ | Set-Content -Path (Join-Path $BrokenDir 'nik.yaml') -Encoding UTF8
            @"
program broken;
begin
  DoesNotExist := 123;
end.
"@ | Set-Content -Path (Join-Path $BrokenDir 'broken.pas') -Encoding UTF8

            $brokenRes = Invoke-Nik -NikHome $TestHome -Arguments @('build', '-m', $BrokenDir, '--json') -AllowFailure
            Assert-True ($brokenRes.ExitCode -eq 1) 'nik build --json exits with code 1 on compiler error'
            $brokenJson = $brokenRes.Output | ConvertFrom-Json
            Assert-True ($brokenJson.success -eq $false -and $brokenJson.exitCode -eq 1 -and $brokenJson.counts.errors -ge 1) 'nik build --json reports normalized exitCode 1 and error count on failed compile'
            $errDiag = @($brokenJson.diagnostics | Where-Object { $_.severity -eq 'error' })[0]
            Assert-True ($errDiag.line -eq 3 -and $errDiag.code -eq 5000 -and $errDiag.message -match 'DoesNotExist') 'nik build --json extracts exact file, line, column, code (5000), and message'

            # 14g. nik test end-to-end: generated fpcunit runner, failures with file/line, filters, JSON stream, leaks, crashes
            function New-NikTestFixture {
                param([string]$Name, [string]$UnitName, [string]$UnitSource, [hashtable]$ExtraFiles = @{})
                $dir = Join-Path $WorkDir $Name
                $src = Join-Path $dir 'src'
                New-Item -ItemType Directory -Force -Path $src | Out-Null
                @"
package:
  name: $Name
  build:
    unitPaths: [src]
  test:
    toolchain:
      fpc: $($realInfo.fpc.version)
"@ | Set-Content -Path (Join-Path $dir 'nik.yaml') -Encoding UTF8
                $UnitSource | Set-Content -Path (Join-Path $src "$UnitName.pas") -Encoding UTF8
                foreach ($extra in $ExtraFiles.GetEnumerator()) {
                    $extra.Value | Set-Content -Path (Join-Path $src $extra.Key) -Encoding UTF8
                }
                return $dir
            }

            $MixedDir = New-NikTestFixture -Name 'nik-test-mixed' -UnitName 'mixed_test' -UnitSource @'
unit mixed_test;
{$mode objfpc}{$H+}
interface
uses SysUtils, fpcunit, testregistry;
type
  TMixed = class(TTestCase)
  published
    procedure TestPass;
    procedure TestFail;
    procedure TestError;
    procedure TestIgnored;
    procedure TestOutput;
  end;
implementation
procedure TMixed.TestPass;
begin
  AssertEquals(2, 1 + 1);
end;
procedure TMixed.TestFail;
begin
  AssertEquals('values differ', 1, 2);
end;
procedure TMixed.TestError;
begin
  raise Exception.Create('boom');
end;
procedure TMixed.TestIgnored;
begin
  Ignore('not ready');
end;
procedure TMixed.TestOutput;
begin
  WriteLn('hello from test');
end;
initialization
  RegisterTest(TMixed);
end.
'@

            $mixedRaw = Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $MixedDir, '--json') -AllowFailure
            Assert-True ($mixedRaw.ExitCode -eq 1 -and [string]::IsNullOrWhiteSpace($mixedRaw.StdErr) -and $mixedRaw.StdOut.Trim() -notmatch "[\r\n]") 'nik test --json exits 1 on failing tests and emits single-line JSON with empty stderr'
            $mixed = $mixedRaw.StdOut.Trim() | ConvertFrom-Json
            Assert-True ($mixed.success -eq $false -and $mixed.build.success -eq $true -and $mixed.summary.total -eq 5 -and $mixed.summary.passed -eq 2 -and $mixed.summary.failed -eq 1 -and $mixed.summary.errors -eq 1 -and $mixed.summary.ignored -eq 1) 'nik test --json summarizes passed, failed, error and ignored tests'
            $mFail = $mixed.tests | Where-Object { $_.method -eq 'TestFail' }
            $mErr = $mixed.tests | Where-Object { $_.method -eq 'TestError' }
            $mOut = $mixed.tests | Where-Object { $_.method -eq 'TestOutput' }
            $mIgn = $mixed.tests | Where-Object { $_.method -eq 'TestIgnored' }
            Assert-True ($mFail.status -eq 'failed' -and $mFail.failure.message -match 'values differ' -and $mFail.failure.file -match 'mixed_test\.pas$' -and $mFail.failure.line -gt 0) "nik test --json reports the failing assertion message, file and line (got: $($mFail | ConvertTo-Json -Compress))"
            Assert-True ($mErr.status -eq 'error' -and $mErr.failure.message -eq 'boom') 'nik test --json reports unexpected exceptions as errors'
            Assert-True ($mIgn.status -eq 'ignored' -and $mOut.status -eq 'passed' -and $mOut.output -match 'hello from test') 'nik test --json marks ignored tests and attributes stdout to the running test'
            Assert-True ($mIgn.failure.kind -eq 'ignored' -and $mIgn.failure.message -eq 'not ready') 'nik test --json carries the Ignore message of an ignored test in failure'
            Assert-True ($mixed.leaks.unfreedBlocks -eq 0) 'nik test --json reports zero unfreed blocks when the runner is leak free'

            $mixedHuman = Invoke-Nik -NikHome $TestHome -Arguments @('test', '-m', $MixedDir) -AllowFailure
            Assert-True ($mixedHuman.ExitCode -eq 1 -and $mixedHuman.Output -match 'FAIL mixed_test\.TMixed\.TestFail' -and $mixedHuman.Output -match '2 of 5 test\(s\) failed') 'nik test prints failing tests with their location and a failure summary'

            $filtered = (Invoke-Nik -NikHome $TestHome -Arguments @('test', '-m', $MixedDir, '--json', 'mixed_test.TMixed.TestPass', '*TestOutput')).Output | ConvertFrom-Json
            Assert-True ($filtered.success -eq $true -and $filtered.summary.total -eq 2 -and $filtered.summary.passed -eq 2) 'nik test <filter...> runs only the selected tests'

            $streamRaw = Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $MixedDir, '--json-stream') -AllowFailure
            $streamEvents = @($streamRaw.StdOut -split "`r?`n" | Where-Object { $_.Trim() -ne '' } | ForEach-Object { $_ | ConvertFrom-Json })
            Assert-True ($streamRaw.ExitCode -eq 1 -and $streamEvents[0].event -eq 'build' -and $streamEvents[0].success -eq $true -and $streamEvents[-1].event -eq 'summary' -and $streamEvents[-1].success -eq $false) 'nik test --json-stream emits build first and summary last as NDJSON'
            $failEvent = $streamEvents | Where-Object { $_.event -eq 'fail' -and $_.id -eq 'mixed_test.TMixed.TestFail' } | Select-Object -First 1
            Assert-True ($null -ne $failEvent -and $failEvent.kind -eq 'failure' -and $failEvent.line -gt 0 -and (@($streamEvents | Where-Object { $_.event -eq 'start' }).Count -eq 5)) 'nik test --json-stream emits start and fail events with file and line'

            # Runner sources are only rewritten when they change (keeps compiled unit timestamps)
            $RunnerSrc = (Resolve-Path ([System.IO.Path]::Combine($MixedDir, '.nik', 'cache', '*', 'debug', 'cli-test', 'runner', 'nik_test_runner.pas'))).Path
            $runnerStamp1 = (Get-Item $RunnerSrc).LastWriteTimeUtc
            Start-Sleep -Milliseconds 1100
            $null = Invoke-Nik -NikHome $TestHome -Arguments @('test', '-m', $MixedDir, '--json') -AllowFailure
            Assert-True ((Get-Item $RunnerSrc).LastWriteTimeUtc -eq $runnerStamp1) 'nik test keeps the generated runner untouched when the set of test units is unchanged'

            $noRun = (Invoke-Nik -NikHome $TestHome -Arguments @('test', '-m', $MixedDir, '--no-run', '--json')).Output | ConvertFrom-Json
            Assert-True ($noRun.success -eq $true -and $noRun.build.success -eq $true) 'nik test --no-run compiles the runner without executing tests'
            Assert-True ($noRun.build.binaryPath -and (Test-Path -LiteralPath $noRun.build.binaryPath -PathType Leaf)) "nik test --no-run --json names the compiled runner in build.binaryPath ($($noRun.build.binaryPath))"

            $LeakDir = New-NikTestFixture -Name 'nik-test-leak' -UnitName 'leak_test' -UnitSource @'
unit leak_test;
{$mode objfpc}{$H+}
interface
uses fpcunit, testregistry;
type
  TLeak = class(TTestCase)
  published
    procedure TestLeaks;
  end;
implementation
procedure TLeak.TestLeaks;
var
  O: TObject;
begin
  O := TObject.Create;
  AssertTrue(O <> nil);
end;
initialization
  RegisterTest(TLeak);
end.
'@
            $leak = (Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $LeakDir, '--json') -AllowFailure).StdOut.Trim() | ConvertFrom-Json
            Assert-True ($leak.success -eq $false -and $leak.exitCode -eq 1 -and $leak.summary.passed -eq 1 -and $leak.leaks.unfreedBlocks -ge 1) 'nik test fails the run and reports unfreed blocks when a test leaks memory'

            $CrashDir = New-NikTestFixture -Name 'nik-test-crash' -UnitName 'crash_test' -UnitSource @'
unit crash_test;
{$mode objfpc}{$H+}
interface
uses fpcunit, testregistry;
type
  TCrash = class(TTestCase)
  published
    procedure TestBefore;
    procedure TestHalts;
  end;
implementation
procedure TCrash.TestBefore;
begin
  AssertTrue(True);
end;
procedure TCrash.TestHalts;
begin
  Halt(3);
end;
initialization
  RegisterTest(TCrash);
end.
'@
            $crash = (Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $CrashDir, '--json') -AllowFailure).StdOut.Trim() | ConvertFrom-Json
            $crashItem = $crash.tests | Where-Object { $_.method -eq 'TestHalts' }
            Assert-True ($crash.success -eq $false -and $crashItem.status -eq 'error' -and $crashItem.failure.message -match 'terminated unexpectedly') 'nik test reports a test that terminates the runner as an error'

            $BrokenTestDir = New-NikTestFixture -Name 'nik-test-broken' -UnitName 'broken_test' -UnitSource @'
unit broken_test;
{$mode objfpc}{$H+}
interface
uses fpcunit, testregistry;
type
  TBroken = class(TTestCase)
  published
    procedure TestX;
  end;
implementation
procedure TBroken.TestX;
begin
  DoesNotExist := 1;
end;
initialization
  RegisterTest(TBroken);
end.
'@
            $brokenTest = (Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $BrokenTestDir, '--json') -AllowFailure).StdOut.Trim() | ConvertFrom-Json
            Assert-True ($brokenTest.success -eq $false -and $brokenTest.build.success -eq $false -and @($brokenTest.build.diagnostics | Where-Object { $_.message -match 'DoesNotExist' }).Count -ge 1 -and @($brokenTest.tests).Count -eq 0) 'nik test --json reports compiler diagnostics when the test runner does not compile'

            # Failures point at the failing assertion, not at the start of the test method
            $LineTestSource = @'
unit line_test;
{$mode objfpc}{$H+}
interface
uses fpcunit, testregistry;
type
  TLine = class(TTestCase)
  published
    procedure TestAssertLine;
  end;
implementation
procedure TLine.TestAssertLine;
var
  X: Integer;
begin
  X := 1;
  X := X + 1;
  AssertEquals('assertion line', 3, X); // failing assertion
end;
initialization
  RegisterTest(TLine);
end.
'@
            $LineDir = New-NikTestFixture -Name 'nik-test-line' -UnitName 'line_test' -UnitSource $LineTestSource
            $lineSrcLines = $LineTestSource -split "`r?`n"
            $assertLine = 1 + @(0..($lineSrcLines.Count - 1) | Where-Object { $lineSrcLines[$_] -match '// failing assertion' })[0]
            $methodLine = 1 + @(0..($lineSrcLines.Count - 1) | Where-Object { $lineSrcLines[$_] -match '^procedure TLine\.TestAssertLine;' })[0]
            $fpcIs33OrNewer = ($realFpcVersion -match '^(\d+)\.(\d+)' -and (([int]$Matches[1] -gt 3) -or (([int]$Matches[1] -eq 3) -and ([int]$Matches[2] -ge 3))))
            # fpcunit's AssertEquals uses CallerAddr, which depends on frame pointers inside the SDK's precompiled
            # fpcunit.o (-O2 omits rbp on x86_64 Unix, so CallerAddr cannot locate the test method there). On macOS
            # with Free Pascal 3.2, exeinfo.pp also lacks a Mach-O .dSYM loader (added in 3.3). In those cases
            # nik test falls back cleanly to the discovered test method line.
            $fpcHasAssertCallSiteLineInfo = $IsWin -or (($HostCpu -ne 'x86_64') -and (($HostOs -ne 'darwin') -or $fpcIs33OrNewer))
            $expectedFailLine = if ($fpcHasAssertCallSiteLineInfo) { $assertLine } else { $methodLine }
            $lineJson = (Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $LineDir, '--json') -AllowFailure).StdOut.Trim() | ConvertFrom-Json
            $lineItem = $lineJson.tests | Where-Object { $_.method -eq 'TestAssertLine' }
            Assert-True ($lineItem.status -eq 'failed' -and $lineItem.failure.line -eq $expectedFailLine -and $lineItem.failure.file -match 'line_test\.pas$') "nik test --json reports the failure location ($expectedFailLine) (got file=$($lineItem.failure.file) line=$($lineItem.failure.line))"
            $lineStream = @((Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $LineDir, '--json-stream') -AllowFailure).StdOut -split "`r?`n" | Where-Object { $_.Trim() -ne '' } | ForEach-Object { $_ | ConvertFrom-Json })
            $lineFail = $lineStream | Where-Object { $_.event -eq 'fail' } | Select-Object -First 1
            Assert-True ($null -ne $lineFail -and $lineFail.line -eq $expectedFailLine) "nik test --json-stream reports the failure line ($expectedFailLine, got $($lineFail.line))"
            $lineHuman = Invoke-Nik -NikHome $TestHome -Arguments @('test', '-m', $LineDir) -AllowFailure
            Assert-True ($lineHuman.ExitCode -eq 1 -and $lineHuman.Output -match "line_test\.pas\($expectedFailLine\)") "nik test prints the failure location (line_test.pas($expectedFailLine))"

            # Test classes whose ancestor lives in a test support unit (*.testkit.pas) run and are listed
            $KitDir = New-NikTestFixture -Name 'nik-test-kit' -UnitName 'kit.test' -UnitSource @'
unit kit.test;
{$mode objfpc}{$H+}
interface
uses fpcunit, testregistry, kit.testkit;
type
  TKitTests = class(TKitCase)
  published
    procedure TestMustFail;
  end;
implementation
procedure TKitTests.TestMustFail;
begin
  Fail('kit failure');
end;
initialization
  RegisterTest(TKitTests);
end.
'@ -ExtraFiles @{ 'kit.testkit.pas' = @'
unit kit.testkit;
{$mode objfpc}{$H+}
interface
uses fpcunit;
type
  TKitCase = class(TTestCase)
  end;
implementation
end.
'@ }
            $kitList = (Invoke-Nik -NikHome $TestHome -Arguments @('test', '-m', $KitDir, '--list', '--json')).Output | ConvertFrom-Json
            Assert-True (@($kitList.tests | Where-Object { $_.id -eq 'kit.test.TKitTests.TestMustFail' }).Count -eq 1 -and @($kitList.warnings).Count -eq 0) 'nik test --list finds test classes whose ancestor is declared in a test support unit'
            $kitRun = Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $KitDir, '--json') -AllowFailure
            $kitJson = $kitRun.StdOut.Trim() | ConvertFrom-Json
            Assert-True ($kitRun.ExitCode -eq 1 -and $kitJson.summary.failed -eq 1 -and @($kitJson.tests | Where-Object { $_.id -eq 'kit.test.TKitTests.TestMustFail' -and $_.status -eq 'failed' }).Count -eq 1) 'nik test runs and fails a test class whose ancestor is declared in a test support unit'
            $kitFiltered = Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $KitDir, '--json', 'kit.test.TKitTests') -AllowFailure
            Assert-True ($kitFiltered.ExitCode -eq 1 -and ($kitFiltered.StdOut.Trim() | ConvertFrom-Json).summary.failed -eq 1) 'nik test <class filter> selects a test class whose ancestor is declared in a test support unit'

            # A unit-qualified ancestor (fpcunit.TTestCase) is a test class
            $QualDir = New-NikTestFixture -Name 'nik-test-qualified' -UnitName 'qual_test' -UnitSource @'
unit qual_test;
{$mode objfpc}{$H+}
interface
uses fpcunit, testregistry;
type
  TQualified = class(fpcunit.TTestCase)
  published
    procedure TestMustFail;
  end;
implementation
procedure TQualified.TestMustFail;
begin
  Fail('qualified failure');
end;
initialization
  RegisterTest(TQualified);
end.
'@
            $qualRun = Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $QualDir, '--json') -AllowFailure
            Assert-True ($qualRun.ExitCode -eq 1 -and ($qualRun.StdOut.Trim() | ConvertFrom-Json).summary.failed -eq 1) 'nik test runs and fails a test class derived from fpcunit.TTestCase'

            # Inherited published methods belong to the derived class: listed, selectable by filter and run
            $InheritDir = New-NikTestFixture -Name 'nik-test-inherit' -UnitName 'inherit_test' -UnitSource @'
unit inherit_test;
{$mode objfpc}{$H+}
interface
uses fpcunit, testregistry;
type
  TBaseTests = class(TTestCase)
  published
    procedure TestInheritedFails;
  end;
  TDerivedTests = class(TBaseTests)
  published
    procedure TestOwnOk;
  end;
implementation
procedure TBaseTests.TestInheritedFails;
begin
  Fail('inherited failure');
end;
procedure TDerivedTests.TestOwnOk;
begin
  AssertTrue(True);
end;
initialization
  RegisterTest(TDerivedTests);
end.
'@
            $inhList = (Invoke-Nik -NikHome $TestHome -Arguments @('test', '-m', $InheritDir, '--list', '--json')).Output | ConvertFrom-Json
            Assert-True (@($inhList.tests | Where-Object { $_.id -eq 'inherit_test.TDerivedTests.TestInheritedFails' }).Count -eq 1) 'nik test --list lists inherited published methods under the derived class'
            $inhMethod = Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $InheritDir, '--json', 'inherit_test.TDerivedTests.TestInheritedFails') -AllowFailure
            Assert-True ($inhMethod.ExitCode -eq 1 -and ($inhMethod.StdOut.Trim() | ConvertFrom-Json).summary.failed -eq 1) 'nik test <filter> selects an inherited published method of the derived class'
            $inhClass = Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $InheritDir, '--json', 'inherit_test.TDerivedTests') -AllowFailure
            Assert-True ($inhClass.ExitCode -eq 1 -and ($inhClass.StdOut.Trim() | ConvertFrom-Json).summary.failed -eq 1) 'nik test <class filter> runs the inherited published methods of the class'
            $inhRun = (Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $InheritDir, '--json') -AllowFailure).StdOut.Trim() | ConvertFrom-Json
            Assert-True (@($inhList.tests).Count -eq 2 -and $inhRun.summary.total -eq 2 -and $inhRun.summary.failed -eq 1 -and $inhRun.summary.passed -eq 1 -and -not ($inhRun.summary.PSObject.Properties.Name -contains 'notRun')) 'nik test lists an unregistered ancestor test class only through its registered descendant'

            # A test class that is never registered is reported and fails the run
            $NotRegDir = New-NikTestFixture -Name 'nik-test-notreg' -UnitName 'notreg_test' -UnitSource @'
unit notreg_test;
{$mode objfpc}{$H+}
interface
uses fpcunit, testregistry;
type
  TRegisteredTests = class(TTestCase)
  published
    procedure TestOk;
  end;
  TForgottenTests = class(TTestCase)
  published
    procedure TestNeverRuns;
  end;
implementation
procedure TRegisteredTests.TestOk;
begin
  AssertTrue(True);
end;
procedure TForgottenTests.TestNeverRuns;
begin
  AssertTrue(True);
end;
initialization
  RegisterTest(TRegisteredTests);
end.
'@
            $notRegRun = Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $NotRegDir, '--json') -AllowFailure
            $notRegJson = $notRegRun.StdOut.Trim() | ConvertFrom-Json
            Assert-True (@($notRegJson.warnings | Where-Object { $_.message -match 'TForgottenTests' }).Count -eq 1) 'nik test warns about a test class that is never registered'
            Assert-True ($notRegRun.ExitCode -eq 1 -and $notRegJson.success -eq $false -and $notRegJson.summary.passed -eq 1 -and $notRegJson.summary.notRun -eq 1) 'nik test fails the run when discovered tests did not run'
            $notRegHuman = Invoke-Nik -NikHome $TestHome -Arguments @('test', '-m', $NotRegDir) -AllowFailure
            Assert-True ($notRegHuman.ExitCode -eq 1 -and $notRegHuman.Output -match '1 test\(s\) did not run') 'nik test names the tests that did not run in the failure summary'
            $notRegFiltered = Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $NotRegDir, '--json', 'notreg_test.TRegisteredTests') -AllowFailure
            Assert-True ($notRegFiltered.ExitCode -eq 0 -and ($notRegFiltered.StdOut.Trim() | ConvertFrom-Json).summary.total -eq 1) 'nik test <filter> ignores unselected tests that did not run'

            # Tests registered through a decorator (RegisterTestDecorator / TTestSetup) run
            $DecoDir = New-NikTestFixture -Name 'nik-test-deco' -UnitName 'deco_test' -UnitSource @'
unit deco_test;
{$mode objfpc}{$H+}
interface
uses fpcunit, testregistry, testdecorator;
type
  TInnerTests = class(TTestCase)
  published
    procedure TestMustFail;
    procedure TestOk;
  end;
  TOnceSetup = class(TTestSetup)
  protected
    procedure OneTimeSetup; override;
    procedure OneTimeTearDown; override;
  end;
implementation
procedure TInnerTests.TestMustFail;
begin
  Fail('decorated failure');
end;
procedure TInnerTests.TestOk;
begin
  AssertTrue(True);
end;
procedure TOnceSetup.OneTimeSetup;
begin
end;
procedure TOnceSetup.OneTimeTearDown;
begin
end;
initialization
  RegisterTestDecorator(TOnceSetup, TInnerTests);
end.
'@
            $decoRun = Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $DecoDir, '--json') -AllowFailure
            $decoJson = $decoRun.StdOut.Trim() | ConvertFrom-Json
            Assert-True (@($decoJson.warnings).Count -eq 0) 'nik test accepts RegisterTestDecorator as registration (no warning)'
            Assert-True ($decoRun.ExitCode -eq 1 -and $decoJson.summary.failed -eq 1 -and $decoJson.summary.passed -eq 1) 'nik test runs and fails tests registered through a test decorator'
            $decoFiltered = Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $DecoDir, '--json', 'deco_test.TInnerTests.TestOk') -AllowFailure
            $decoFilteredJson = $decoFiltered.StdOut.Trim() | ConvertFrom-Json
            Assert-True ($decoFiltered.ExitCode -eq 0 -and $decoFilteredJson.summary.total -eq 1 -and $decoFilteredJson.summary.passed -eq 1) 'nik test <filter> reports only the selected test inside a test decorator'

            # An exception outside of any test (finalization) is reported with its cause
            $FinitDir = New-NikTestFixture -Name 'nik-test-finit' -UnitName 'finit_test' -UnitSource @'
unit finit_test;
{$mode objfpc}{$H+}
interface
uses SysUtils, fpcunit, testregistry;
type
  TFinit = class(TTestCase)
  published
    procedure TestOk;
  end;
implementation
procedure TFinit.TestOk;
begin
  AssertTrue(True);
end;
initialization
  RegisterTest(TFinit);
finalization
  raise Exception.Create('boom in finalization');
end.
'@
            # A test binary named like an installer (setup-test.exe) starts: the runner embeds an asInvoker manifest
            $SetupDir = New-NikTestFixture -Name 'setup' -UnitName 'setup_test' -UnitSource @'
unit setup_test;
{$mode objfpc}{$H+}
interface
uses fpcunit, testregistry;
type
  TSetupTests = class(TTestCase)
  published
    procedure TestOk;
  end;
implementation
procedure TSetupTests.TestOk;
begin
  AssertTrue(True);
end;
initialization
  RegisterTest(TSetupTests);
end.
'@
            $setupRun = Invoke-Nik -NikHome $TestHome -Arguments @('test', '-m', $SetupDir) -AllowFailure
            Assert-True ($setupRun.ExitCode -eq 0 -and $setupRun.Output -match '1 test\(s\) passed') "nik test runs the tests of a project named 'setup' ($($setupRun.Output))"
            if ($IsWin -and ('NikTest.ResourceProbe' -as [type])) {
                $setupExe = Get-ChildItem -Path (Join-Path $SetupDir '.nik') -Recurse -Filter 'setup-test.exe' | Select-Object -First 1
                $setupModule = if ($null -ne $setupExe) { [NikTest.ResourceProbe]::LoadLibraryEx($setupExe.FullName, [System.IntPtr]::Zero, 2) } else { [System.IntPtr]::Zero }
                Assert-True ($setupModule -ne [System.IntPtr]::Zero -and [NikTest.ResourceProbe]::FindResource($setupModule, [System.IntPtr]1, [System.IntPtr]24) -ne [System.IntPtr]::Zero) 'the nik test runner embeds an application manifest (RT_MANIFEST)'
            }

            # A package without entry and unitPaths: test units and the units they test live in the project directory
            $RootPkgDir = Join-Path $WorkDir 'nik-test-rootpkg'
            New-Item -ItemType Directory -Force -Path $RootPkgDir | Out-Null
            @"
package:
  name: nik-test-rootpkg
  test:
    toolchain:
      fpc: $($realInfo.fpc.version)
"@ | Set-Content -Path (Join-Path $RootPkgDir 'nik.yaml') -Encoding UTF8
            @'
unit calc;
{$mode objfpc}{$H+}
interface
function Twice(Value: Integer): Integer;
implementation
function Twice(Value: Integer): Integer;
begin
  Result := Value * 3;
end;
end.
'@ | Set-Content -Path (Join-Path $RootPkgDir 'calc.pas') -Encoding UTF8
            @'
unit calc_test;
{$mode objfpc}{$H+}
interface
uses fpcunit, testregistry, calc;
type
  TCalcTests = class(TTestCase)
  published
    procedure TestTwice;
  end;
implementation
procedure TCalcTests.TestTwice;
begin
  AssertEquals(4, Twice(2));
end;
initialization
  RegisterTest(TCalcTests);
end.
'@ | Set-Content -Path (Join-Path $RootPkgDir 'calc_test.pas') -Encoding UTF8
            $rootPkgRun = Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $RootPkgDir, '--json') -AllowFailure
            $rootPkgJson = $rootPkgRun.StdOut.Trim() | ConvertFrom-Json
            Assert-True ($rootPkgRun.ExitCode -eq 1 -and $rootPkgJson.build.success -eq $true -and $rootPkgJson.summary.total -eq 1 -and $rootPkgJson.summary.failed -eq 1) "nik test runs and fails the tests of a package without unitPaths (exit $($rootPkgRun.ExitCode))"

            $finitHuman = Invoke-Nik -NikHome $TestHome -Arguments @('test', '-m', $FinitDir) -AllowFailure
            Assert-True ($finitHuman.ExitCode -ne 0 -and $finitHuman.Output -match 'boom in finalization') 'nik test shows the output of a runner that fails outside of any test'
            $finitJson = Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $FinitDir, '--json') -AllowFailure
            Assert-True ($finitJson.ExitCode -ne 0 -and ($finitJson.StdOut.Trim() | ConvertFrom-Json).success -eq $false -and $finitJson.StdOut -match 'boom in finalization') 'nik test --json carries the output of a runner that fails outside of any test'

            # The standard input of the test process is closed: ReadLn sees end of file instead of waiting forever
            $StdinDir = New-NikTestFixture -Name 'nik-test-stdin' -UnitName 'stdin_test' -UnitSource @'
unit stdin_test;
{$mode objfpc}{$H+}
interface
uses fpcunit, testregistry;
type
  TStdin = class(TTestCase)
  published
    procedure TestReadsEndOfInput;
  end;
implementation
procedure TStdin.TestReadsEndOfInput;
var
  S: string;
begin
  ReadLn(S);
  AssertTrue(EOF(Input));
end;
initialization
  RegisterTest(TStdin);
end.
'@
            $stdinRun = Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $StdinDir, '--json') -AllowFailure -TimeoutSeconds 300
            Assert-True ($stdinRun.ExitCode -eq 0 -and ($stdinRun.StdOut.Trim() | ConvertFrom-Json).summary.passed -eq 1) 'nik test closes the standard input of the test process (ReadLn does not hang)'

            # --timeout stops a hanging test process and reports the running test as error
            $SleepDir = New-NikTestFixture -Name 'nik-test-sleep' -UnitName 'sleep_test' -UnitSource @'
unit sleep_test;
{$mode objfpc}{$H+}
interface
uses SysUtils, fpcunit, testregistry;
type
  TSleep = class(TTestCase)
  published
    procedure TestFast;
    procedure TestHangs;
  end;
implementation
procedure TSleep.TestFast;
begin
  AssertTrue(True);
end;
procedure TSleep.TestHangs;
begin
  Sleep(120000);
end;
initialization
  RegisterTest(TSleep);
end.
'@
            $null = Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $SleepDir, '--no-run') -TimeoutSeconds 300
            $sleepWatch = [System.Diagnostics.Stopwatch]::StartNew()
            $sleepRun = Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $SleepDir, '--json', '--timeout', '3') -AllowFailure -TimeoutSeconds 90
            $sleepWatch.Stop()
            $sleepJson = $sleepRun.StdOut.Trim() | ConvertFrom-Json
            $sleepHang = $sleepJson.tests | Where-Object { $_.method -eq 'TestHangs' }
            Assert-True ($sleepRun.ExitCode -eq 1 -and $sleepJson.success -eq $false -and $sleepJson.summary.passed -eq 1 -and $sleepHang.status -eq 'error' -and $sleepHang.failure.message -match 'timed out' -and $sleepWatch.Elapsed.TotalSeconds -lt 60) "nik test --timeout terminates the test process and reports the running test as error ($([int]$sleepWatch.Elapsed.TotalSeconds) s)"
            $sleepHuman = Invoke-Nik -NikHome $TestHome -Arguments @('test', '-m', $SleepDir, '--timeout', '3') -AllowFailure
            Assert-True ($sleepHuman.ExitCode -eq 1 -and $sleepHuman.Output -match 'timed out after 3 s') 'nik test names the timeout in the failure summary'

            # A filtered run removes its selection file again
            $sleepRunnerDir = [System.IO.Path]::Combine($SleepDir, '.nik', 'cache', '*', 'debug', 'cli-test', 'runner')
            $sleepFiltered = Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $SleepDir, '--json', 'sleep_test.TSleep.TestFast') -AllowFailure -TimeoutSeconds 300
            Assert-True ($sleepFiltered.ExitCode -eq 0 -and @(Get-ChildItem -Path (Resolve-Path $sleepRunnerDir).Path -Filter '*.txt').Count -eq 0) 'nik test <filter> deletes its test selection file after the run'

            # A second nik test of the project waits while the first one still runs the test runner: linking the
            # runner again underneath it fails on Windows
            $holdOutFile = Join-Path $WorkDir 'test-lock-first.out'
            $holdErrFile = Join-Path $WorkDir 'test-lock-first.err'
            $waitOutFile = Join-Path $WorkDir 'test-lock-second.out'
            $waitErrFile = Join-Path $WorkDir 'test-lock-second.err'
            $holdNik = $null
            $waitNik = $null
            try {
                $holdNik = Start-Process -FilePath $NikExe -ArgumentList (@('--no-color', '--nikrun-home', $TestHome, 'test', '-m', $SleepDir, '--json-stream', '--timeout', '90', 'sleep_test.TSleep.TestHangs') | ForEach-Object { '"' + $_ + '"' }) -RedirectStandardOutput $holdOutFile -RedirectStandardError $holdErrFile -NoNewWindow -PassThru
                $null = $holdNik.Handle
                $holdDeadline = (Get-Date).AddSeconds(120)
                while ((Get-Date) -lt $holdDeadline -and -not $holdNik.HasExited -and -not ((Test-Path $holdOutFile) -and ((Get-Content -Raw $holdOutFile) -match '"event"\s*:\s*"start"'))) {
                    Start-Sleep -Milliseconds 100
                }
                Assert-True (-not $holdNik.HasExited) "the first nik test runs its hanging test (stdout: $(Get-Content -Raw $holdOutFile), stderr: $(Get-Content -Raw $holdErrFile))"
                $waitNik = Start-Process -FilePath $NikExe -ArgumentList (@('--no-color', '--nikrun-home', $TestHome, 'test', '-m', $SleepDir, '--json', 'sleep_test.TSleep.TestFast') | ForEach-Object { '"' + $_ + '"' }) -RedirectStandardOutput $waitOutFile -RedirectStandardError $waitErrFile -NoNewWindow -PassThru
                $null = $waitNik.Handle
                $testLockSeen = $false
                $waitDeadline = (Get-Date).AddSeconds(60)
                while ((Get-Date) -lt $waitDeadline -and -not $waitNik.HasExited) {
                    if ((Test-Path $waitErrFile) -and ((Get-Content -Raw $waitErrFile) -match 'Waiting for another nik')) {
                        $testLockSeen = $true
                        break
                    }
                    Start-Sleep -Milliseconds 200
                }
                Assert-True ($testLockSeen -and -not $waitNik.HasExited -and -not $holdNik.HasExited) "a second nik test of the project waits while the first one runs its tests (exited=$($waitNik.HasExited), stdout: $(Get-Content -Raw $waitOutFile), stderr: $(Get-Content -Raw $waitErrFile))"
            } finally {
                if (($null -ne $holdNik) -and -not $holdNik.HasExited) { $holdNik.Kill($true); $null = $holdNik.WaitForExit(10000) }
            }
            if (-not $waitNik.WaitForExit(180000)) {
                $waitNik.Kill($true)
                throw 'the waiting nik test did not finish after the first one was stopped'
            }
            Assert-True ($waitNik.ExitCode -eq 0) "the waiting nik test runs once the first one is gone (stdout: $(Get-Content -Raw $waitOutFile), stderr: $(Get-Content -Raw $waitErrFile))"

            if ($IsWin) {
                # The test process does not outlive nik (job object). nik is killed as soon as its test process
                # appears (nik is still starting it) and once while the test runs. Only nik's own child counts:
                # test processes left by other runs carry the same name.
                Add-Type -Namespace NikTest -Name ParentProbe -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("ntdll.dll")]
static extern int NtQueryInformationProcess(System.IntPtr process, int infoClass, System.IntPtr[] info, int size, out int returned);
public static long ParentId(System.IntPtr process) {
    var info = new System.IntPtr[6];
    int returned;
    if (NtQueryInformationProcess(process, 0, info, System.IntPtr.Size * 6, out returned) != 0) return -1;
    return info[5].ToInt64();
}
'@
                $sleepChildName = 'nik-test-sleep-test'
                foreach ($killWhen in @('starting', 'running')) {
                    $sleepNik = $null
                    $sleepChild = $null
                    try {
                        $notOurs = @{}
                        $psi = New-Object System.Diagnostics.ProcessStartInfo
                        $psi.FileName = $NikExe
                        $psi.Arguments = "--no-color --nikrun-home `"$TestHome`" test -m `"$SleepDir`""
                        $psi.UseShellExecute = $false
                        $psi.RedirectStandardOutput = $true
                        $psi.RedirectStandardError = $true
                        $psi.CreateNoWindow = $true
                        $sleepNik = [System.Diagnostics.Process]::Start($psi)
                        $sleepOut = $sleepNik.StandardOutput.ReadToEndAsync()
                        $null = $sleepNik.StandardError.ReadToEndAsync()
                        $sleepWatch = [System.Diagnostics.Stopwatch]::StartNew()
                        while (($null -eq $sleepChild) -and (-not $sleepNik.HasExited) -and ($sleepWatch.Elapsed.TotalSeconds -lt 120)) {
                            foreach ($candidate in [System.Diagnostics.Process]::GetProcessesByName($sleepChildName)) {
                                if ($notOurs.ContainsKey($candidate.Id)) { continue }
                                # A process that is gone or cannot be opened is not ours either
                                $candidateParent = -1
                                try { $candidateParent = [NikTest.ParentProbe]::ParentId($candidate.Handle) } catch { }
                                if ($candidateParent -eq $sleepNik.Id) { $sleepChild = $candidate; break }
                                $notOurs[$candidate.Id] = $true
                            }
                            if ($null -eq $sleepChild) { [System.Threading.Thread]::Sleep(1) }
                        }
                        if ($null -eq $sleepChild) {
                            $nikOutput = if ($sleepNik.HasExited -and $sleepOut.Wait(2000)) { $sleepOut.Result } else { '(nik still running)' }
                            throw "nik $($sleepNik.Id) did not start its test process within $([int]$sleepWatch.Elapsed.TotalSeconds) s: $nikOutput"
                        }
                        if ($killWhen -eq 'running') { Start-Sleep -Seconds 2 }
                        # Only nik: its job object has to end the test process
                        $sleepNik.Kill()
                        $sleepNik.WaitForExit()
                        $sleepChildGone = $sleepChild.WaitForExit(10000)
                        $sleepDetail = ''
                        if (-not $sleepChildGone) {
                            $sleepChild.Refresh()
                            $sleepThread = $sleepChild.Threads | Select-Object -First 1
                            $sleepDetail = " (test process $($sleepChild.Id) still alive 10 s later, first thread $($sleepThread.ThreadState)/$($sleepThread.WaitReason))"
                        }
                        Assert-True $sleepChildGone "the test process ends when nik is terminated while it is $killWhen$sleepDetail"
                    } catch {
                        throw "job object check (nik killed while the test process is $killWhen) failed: $($_.Exception.Message)"
                    } finally {
                        # Leave nothing of this check behind; only processes this check started are touched
                        if (($null -ne $sleepNik) -and -not $sleepNik.HasExited) { $sleepNik.Kill(); $null = $sleepNik.WaitForExit(5000) }
                        if (($null -ne $sleepChild) -and -not $sleepChild.HasExited) { $sleepChild.Kill(); $null = $sleepChild.WaitForExit(5000) }
                    }
                }
            } else {
                # The test process does not outlive nik (own process group, signal handler, on Linux also
                # PR_SET_PDEATHSIG): SIGTERM is how editors cancel a run, SIGINT and SIGHUP come from a terminal.
                # macOS has nothing that ends it when nik is killed with SIGKILL.
                $unixSignals = @('TERM', 'INT', 'HUP')
                if ($IsLinux) { $unixSignals += 'KILL' }
                foreach ($signal in $unixSignals) {
                    $sleepNik = $null
                    $sleepChildId = 0
                    try {
                        $psi = New-Object System.Diagnostics.ProcessStartInfo
                        $psi.FileName = $NikExe
                        $psi.Arguments = "--no-color --nikrun-home `"$TestHome`" test -m `"$SleepDir`" sleep_test.TSleep.TestHangs"
                        $psi.UseShellExecute = $false
                        $psi.RedirectStandardOutput = $true
                        $psi.RedirectStandardError = $true
                        $sleepNik = [System.Diagnostics.Process]::Start($psi)
                        $sleepOut = $sleepNik.StandardOutput.ReadToEndAsync()
                        $null = $sleepNik.StandardError.ReadToEndAsync()
                        $sleepWatch = [System.Diagnostics.Stopwatch]::StartNew()
                        while (($sleepChildId -eq 0) -and (-not $sleepNik.HasExited) -and ($sleepWatch.Elapsed.TotalSeconds -lt 120)) {
                            # The compiler also names the test binary (its output); only the test process gets --ids-file
                            $found = @(& pgrep -P $sleepNik.Id -f 'nik-test-sleep-test --ids-file' 2>$null)
                            if ($found.Count -gt 0) { $sleepChildId = [int]$found[0] } else { Start-Sleep -Milliseconds 50 }
                        }
                        if ($sleepChildId -eq 0) {
                            $nikOutput = if ($sleepNik.HasExited -and $sleepOut.Wait(2000)) { $sleepOut.Result } else { '(nik still running)' }
                            throw "nik $($sleepNik.Id) did not start its test process within $([int]$sleepWatch.Elapsed.TotalSeconds) s: $nikOutput"
                        }
                        Start-Sleep -Seconds 1
                        & /bin/kill -s $signal $sleepNik.Id
                        $null = $sleepNik.WaitForExit(10000)
                        # Gone or a zombie waiting for init
                        $sleepWatch.Restart()
                        do {
                            $childState = "$(& ps -o stat= -p $sleepChildId 2>$null)".Trim()
                            $sleepChildGone = ($childState -eq '') -or $childState.StartsWith('Z')
                            if (-not $sleepChildGone) { Start-Sleep -Milliseconds 100 }
                        } until ($sleepChildGone -or $sleepWatch.Elapsed.TotalSeconds -ge 10)
                        Assert-True ($sleepNik.HasExited -and $sleepChildGone) "the test process ends with nik on SIG$signal (nik exited: $($sleepNik.HasExited), test process state: '$childState')"
                    } catch {
                        throw "process group check (SIG$signal) failed: $($_.Exception.Message)"
                    } finally {
                        if (($null -ne $sleepNik) -and -not $sleepNik.HasExited) { $sleepNik.Kill(); $null = $sleepNik.WaitForExit(5000) }
                        if ($sleepChildId -ne 0) { & /bin/kill -s KILL $sleepChildId 2>$null }
                    }
                }

                # A cancelled run leaves nothing that holds the unit cache lock: the next run starts at once
                $sleepNik = $null
                try {
                    $psi = New-Object System.Diagnostics.ProcessStartInfo
                    $psi.FileName = $NikExe
                    $psi.Arguments = "--no-color --nikrun-home `"$TestHome`" test -m `"$SleepDir`" sleep_test.TSleep.TestHangs"
                    $psi.UseShellExecute = $false
                    $psi.RedirectStandardOutput = $true
                    $psi.RedirectStandardError = $true
                    $sleepNik = [System.Diagnostics.Process]::Start($psi)
                    $null = $sleepNik.StandardOutput.ReadToEndAsync()
                    $null = $sleepNik.StandardError.ReadToEndAsync()
                    $sleepWatch = [System.Diagnostics.Stopwatch]::StartNew()
                    while ((@(& pgrep -P $sleepNik.Id -f 'nik-test-sleep-test --ids-file' 2>$null).Count -eq 0) -and (-not $sleepNik.HasExited) -and ($sleepWatch.Elapsed.TotalSeconds -lt 120)) { Start-Sleep -Milliseconds 50 }
                    # SIGKILL leaves the test process running on macOS; it must not keep the lock all the same
                    & /bin/kill -s KILL $sleepNik.Id
                    $null = $sleepNik.WaitForExit(10000)
                    $lockWatch = [System.Diagnostics.Stopwatch]::StartNew()
                    $lockRun = Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $SleepDir, '--json', 'sleep_test.TSleep.TestFast') -AllowFailure -TimeoutSeconds 120
                    $lockWatch.Stop()
                    Assert-True ($lockRun.ExitCode -eq 0 -and $lockRun.StdErr -notmatch 'Waiting for another nik process' -and $lockWatch.Elapsed.TotalSeconds -lt 30) "a cancelled nik test does not leave the unit cache locked ($([int]$lockWatch.Elapsed.TotalSeconds) s)"
                } finally {
                    if (($null -ne $sleepNik) -and -not $sleepNik.HasExited) { $sleepNik.Kill(); $null = $sleepNik.WaitForExit(5000) }
                    & pkill -KILL -f 'nik-test-sleep-test' 2>$null
                }
            }

            # --timeout also ends the processes the test started: they would keep the output pipe open
            $GrandchildDir = New-NikTestFixture -Name 'nik-test-grandchild' -UnitName 'grandchild_test' -UnitSource @'
unit grandchild_test;
{$mode objfpc}{$H+}
interface
uses SysUtils, Process, fpcunit, testregistry;
type
  TGrandchild = class(TTestCase)
  published
    procedure TestHangsWithChild;
  end;
implementation
procedure TGrandchild.TestHangsWithChild;
var
  Child: TProcess;
begin
  Child := TProcess.Create(nil);
  {$IFDEF WINDOWS}
  Child.Executable := GetEnvironmentVariable('SystemRoot') + '\System32\PING.EXE';
  Child.Parameters.Add('-n');
  Child.Parameters.Add('120');
  Child.Parameters.Add('127.0.0.1');
  {$ELSE}
  Child.Executable := '/bin/sleep';
  Child.Parameters.Add('120');
  {$ENDIF}
  Child.Execute;
  Sleep(120000);
end;
initialization
  RegisterTest(TGrandchild);
end.
'@
            $null = Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $GrandchildDir, '--no-run') -TimeoutSeconds 300
            $grandchildWatch = [System.Diagnostics.Stopwatch]::StartNew()
            $grandchildRun = Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $GrandchildDir, '--json', '--timeout', '3') -AllowFailure -TimeoutSeconds 150
            $grandchildWatch.Stop()
            Assert-True ($grandchildRun.ExitCode -eq 1 -and $grandchildRun.StdOut -match 'timed out' -and $grandchildWatch.Elapsed.TotalSeconds -lt 30) "nik test --timeout also ends a process the test started ($([int]$grandchildWatch.Elapsed.TotalSeconds) s)"

            # A test that reports more than once (registered twice) is printed and streamed as failed once
            $TwiceDir = New-NikTestFixture -Name 'nik-test-twice' -UnitName 'twice_test' -UnitSource @'
unit twice_test;
{$mode objfpc}{$H+}
interface
uses SysUtils, fpcunit, testregistry;
type
  TTwice = class(TTestCase)
  published
    procedure TestFails;
  end;
  TTearDownFails = class(TTestCase)
  protected
    procedure TearDown; override;
  published
    procedure TestFailsToo;
  end;
implementation
procedure TTwice.TestFails;
begin
  Fail('twice failure');
end;
procedure TTearDownFails.TearDown;
begin
  raise Exception.Create('teardown boom');
end;
procedure TTearDownFails.TestFailsToo;
begin
  Fail('method failure');
end;
initialization
  RegisterTest('first', TTwice);
  RegisterTest('second', TTwice);
  RegisterTest(TTearDownFails);
end.
'@
            $twiceHuman = Invoke-Nik -NikHome $TestHome -Arguments @('test', '-m', $TwiceDir) -AllowFailure
            $twiceLines = $twiceHuman.Output -split "`r?`n"
            Assert-True ($twiceHuman.ExitCode -eq 1 -and @($twiceLines | Where-Object { $_ -match 'FAIL twice_test\.TTwice\.TestFails' }).Count -eq 1 -and @($twiceLines | Where-Object { $_ -match 'FAIL twice_test\.TTearDownFails\.TestFailsToo' }).Count -eq 1 -and $twiceHuman.Output -match 'Further failure: EAssertionFailedError: twice failure') 'nik test prints FAIL once per test and shows further failures in its output'
            $twiceStream = Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $TwiceDir, '--json-stream') -AllowFailure
            $twiceEvents = @($twiceStream.StdOut -split "`r?`n" | Where-Object { $_.Trim() -ne '' } | ForEach-Object { $_ | ConvertFrom-Json })
            Assert-True (@($twiceEvents | Where-Object { $_.event -eq 'fail' -and $_.id -eq 'twice_test.TTwice.TestFails' }).Count -eq 1) 'nik test --json-stream emits one fail event per test'
            $twiceJson = (Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $TwiceDir, '--json') -AllowFailure).StdOut.Trim() | ConvertFrom-Json
            $twiceItem = $twiceJson.tests | Where-Object { $_.id -eq 'twice_test.TTwice.TestFails' }
            Assert-True ($twiceJson.summary.failed -eq 1 -and $twiceJson.summary.errors -eq 1 -and $twiceItem.failure.message -eq 'twice failure' -and $twiceItem.output -match 'Further failure') 'nik test --json keeps the first failure of a test and adds further ones to its output'
        } else {
            Write-Host " [SKIP] real Free Pascal SDK end-to-end tests (nik build, run, test with a compiler): no nikrun-fpc-sdk-*-$HostCpu-$HostOs.zip from -RealSdkZipPath, dist/, .work/sdk-cache/ or ../sdk/dist" -ForegroundColor Yellow
        }
    } else {
        Write-Host ' [SKIP] real Free Pascal SDK end-to-end tests: -SkipRealArchive' -ForegroundColor Yellow
    }

    # 15. Source checks + End-to-End 'nik lsp' session over binary stdio
    # A UTF-8 byte order mark switches Free Pascal to {$codepage utf8} for that one unit.
    $bomUnits = @(Get-ChildItem -Path ([System.IO.Path]::Combine($RepoRoot, 'src')) -Filter '*.pas' -File -Recurse | Where-Object {
        $head = [System.IO.File]::ReadAllBytes($_.FullName) | Select-Object -First 3
        $head.Count -eq 3 -and $head[0] -eq 0xEF -and $head[1] -eq 0xBB -and $head[2] -eq 0xBF
    } | ForEach-Object { $_.Name })
    Assert-True ($bomUnits.Count -eq 0) "Pascal units under src/ have no UTF-8 byte order mark (found: $($bomUnits -join ', '))"

    Write-Host "`n==> Running 'nik lsp' Language Server end-to-end tests..." -ForegroundColor Cyan
    $lspHelp = Invoke-Nik -NikHome $TestHome -Arguments @('lsp', '--help')
    Assert-True ($lspHelp.ExitCode -eq 0 -and $lspHelp.Output -match '--stdio' -and $lspHelp.Output -match '--socket') 'nik lsp --help prints usage and transport options'

    $HostHomeDir = if (($HostOs -eq 'win64') -and $env:USERPROFILE) { $env:USERPROFILE } elseif ($env:HOME) { $env:HOME } else { $env:USERPROFILE }
    $CandidateLspHome = ''
    $CandidateLspFpcVersion = ''
    foreach ($candHome in @($TestHome, ([System.IO.Path]::Combine($HostHomeDir, '.nikrun')))) {
        $candSdks = [System.IO.Path]::Combine($candHome, 'sdk', 'compilers')
        if (Test-Path $candSdks) {
            # Compilers for the host CPU first: nik dap cannot debug an emulated program (x86_64 on ARM64 Windows).
            $allDirs = @(Get-ChildItem -Path $candSdks -Directory -ErrorAction SilentlyContinue)
            $candDirs = @($allDirs | Where-Object { $_.Name -match "-$HostCpu-" }) + @($allDirs | Where-Object { $_.Name -notmatch "-$HostCpu-" })
            foreach ($sd in $candDirs) {
                $mf = [System.IO.Path]::Combine($sd.FullName, 'component.json')
                if (Test-Path $mf) {
                    $mObj = Get-Content $mf -Raw | ConvertFrom-Json
                    if ($null -eq $mObj.PSObject.Properties['host'] -or $null -eq $mObj.PSObject.Properties['channel']) {
                        continue
                    }
                    $ppcRel = if (($null -ne $mObj.PSObject.Properties['paths']) -and ($null -ne $mObj.paths) -and ($null -ne $mObj.paths.PSObject.Properties['ppc'])) {
                        [string]$mObj.paths.ppc
                    } else {
                        ''
                    }
                    if ($ppcRel -and (Test-Path ([System.IO.Path]::Combine($sd.FullName, ($ppcRel -replace '[/\\]', [System.IO.Path]::DirectorySeparatorChar))))) {
                        # Skip tiny mock SDKs whose ppc is just a dummy file (< 100 KB)
                        $ppcFull = [System.IO.Path]::Combine($sd.FullName, ($ppcRel -replace '[/\\]', [System.IO.Path]::DirectorySeparatorChar))
                        if ((Get-Item $ppcFull).Length -gt 102400) {
                            $CandidateLspHome = $candHome
                            $CandidateLspFpcVersion = [string]$mObj.fpc.version
                            break
                        }
                    }
                }
            }
        }
        if ($CandidateLspHome) { break }
    }

    if ($CandidateLspHome) {
        function Format-LspFrame([hashtable]$Msg) {
            $json = ConvertTo-Json -InputObject $Msg -Depth 6 -Compress
            $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
            $header = [System.Text.Encoding]::ASCII.GetBytes("Content-Length: $($bytes.Length)`r`n`r`n")
            $combined = New-Object byte[] ($header.Length + $bytes.Length)
            [System.Buffer]::BlockCopy($header, 0, $combined, 0, $header.Length)
            [System.Buffer]::BlockCopy($bytes, 0, $combined, $header.Length, $bytes.Length)
            return ,$combined
        }

        function ConvertTo-FileUri([string]$LocalFile) {
            $norm = ([System.IO.Path]::GetFullPath($LocalFile)).Replace('\', '/')
            if ($norm -match '^([A-Za-z]):(.*)$') {
                return "file:///$($Matches[1].ToLowerInvariant()):$($Matches[2])"
            }
            return "file://$norm"
        }

        function Invoke-LspSession([string]$NikHomeDir, [string]$ProjectPath, [string]$LogPath, [array]$Messages, [string]$ExtraArgs = '') {
            $psi = New-Object System.Diagnostics.ProcessStartInfo
            $psi.FileName = $NikExe
            $logArg = if ($LogPath) { " --log-file `"$LogPath`"" } else { '' }
            $extraArg = if ($ExtraArgs) { " $ExtraArgs" } else { '' }
            $psi.Arguments = "--no-color --nikrun-home `"$NikHomeDir`" lsp --stdio -m `"$ProjectPath`"$logArg$extraArg"
            $psi.UseShellExecute = $false
            $psi.RedirectStandardInput = $true
            $psi.RedirectStandardOutput = $true
            $psi.RedirectStandardError = $true
            $psi.CreateNoWindow = $true

            $proc = [System.Diagnostics.Process]::Start($psi)
            $stderrTask = $proc.StandardError.ReadToEndAsync()

            $accum = [System.Collections.Generic.List[byte]]::new()
            $parsedFrames = [System.Collections.Generic.List[object]]::new()
            # Milliseconds between sending a request and parsing its response, by request id
            $sessionSw = [System.Diagnostics.Stopwatch]::StartNew()
            $sentAtMs = @{}
            $responseMs = @{}
            $probeResults = [System.Collections.Generic.List[object]]::new()
            $readBuf = New-Object byte[] 8192
            $state = @{
                ParsePos    = 0
                PendingRead = $proc.StandardOutput.BaseStream.ReadAsync($readBuf, 0, $readBuf.Length)
            }

            $pumpOutput = {
                param([int]$WaitMs)
                while ($null -ne $state.PendingRead) {
                    if (-not $state.PendingRead.Wait($WaitMs)) {
                        break
                    }
                    $n = $state.PendingRead.Result
                    if ($n -le 0) {
                        $state.PendingRead = $null
                    } else {
                        for ($k = 0; $k -lt $n; $k++) {
                            $accum.Add($readBuf[$k])
                        }
                        $state.PendingRead = $proc.StandardOutput.BaseStream.ReadAsync($readBuf, 0, $readBuf.Length)
                    }

                    while ($state.ParsePos -lt $accum.Count) {
                        $sep = -1
                        for ($i = $state.ParsePos; $i -le ($accum.Count - 4); $i++) {
                            if ($accum[$i] -eq 13 -and $accum[$i + 1] -eq 10 -and $accum[$i + 2] -eq 13 -and $accum[$i + 3] -eq 10) {
                                $sep = $i
                                break
                            }
                        }
                        if ($sep -lt 0) { break }
                        $hdrBytes = $accum.GetRange($state.ParsePos, $sep - $state.ParsePos).ToArray()
                        $hdr = [System.Text.Encoding]::ASCII.GetString($hdrBytes)
                        if ($hdr -notmatch 'Content-Length:\s*(\d+)') {
                            throw "Invalid LSP frame header: $hdr"
                        }
                        $len = [int]$Matches[1]
                        $bodyStart = $sep + 4
                        if (($bodyStart + $len) -gt $accum.Count) { break }
                        $bodyBytes = $accum.GetRange($bodyStart, $len).ToArray()
                        $jsonBody = [System.Text.Encoding]::UTF8.GetString($bodyBytes)
                        $frameObj = $jsonBody | ConvertFrom-Json
                        $parsedFrames.Add($frameObj)
                        if (($frameObj.PSObject.Properties.Name -contains 'id') -and ($frameObj.PSObject.Properties.Name -notcontains 'method') -and $sentAtMs.ContainsKey([string]$frameObj.id)) {
                            $responseMs[[string]$frameObj.id] = $sessionSw.ElapsedMilliseconds - $sentAtMs[[string]$frameObj.id]
                        }
                        $state.ParsePos = $bodyStart + $len
                    }
                    # Drain any immediately buffered bytes without blocking again
                    $WaitMs = 0
                }
            }

            # Read the CPU time while the process is still alive (reading it after exit fails on Linux and macOS):
            # just before shutdown is sent, because a fast runner has ended nik lsp by the time the loop is done.
            $cpuSeconds = -1.0
            foreach ($m in $Messages) {
                if ($m -is [hashtable] -and $m['method'] -eq 'shutdown' -and $cpuSeconds -lt 0) {
                    try { $cpuSeconds = $proc.TotalProcessorTime.TotalSeconds } catch { }
                }
                if ($m -is [hashtable] -and $m.ContainsKey('__sleepMs')) {
                    $proc.StandardInput.BaseStream.Flush()
                    $sw = [System.Diagnostics.Stopwatch]::StartNew()
                    $targetMs = [int]$m['__sleepMs']
                    while ($sw.ElapsedMilliseconds -lt $targetMs) {
                        $rem = [Math]::Max(1, [int]($targetMs - $sw.ElapsedMilliseconds))
                        & $pumpOutput ([Math]::Min(25, $rem))
                    }
                } elseif ($m -is [hashtable] -and $m.ContainsKey('__waitDiagCount')) {
                    $proc.StandardInput.BaseStream.Flush()
                    $waitCfg   = $m['__waitDiagCount']
                    $targetUri = [string]$waitCfg['uri']
                    # A file no client opened gets the URI the server builds from the compiler's path: match its end
                    $uriPattern = if ($waitCfg.ContainsKey('uriPattern')) { [string]$waitCfg['uriPattern'] } else { '' }
                    $minCount  = [int]$waitCfg['count']
                    $timeoutMs = if ($waitCfg.ContainsKey('timeoutMs')) { [int]$waitCfg['timeoutMs'] } else { 15000 }
                    $sw = [System.Diagnostics.Stopwatch]::StartNew()
                    while ($sw.ElapsedMilliseconds -lt $timeoutMs) {
                        $matched = @($parsedFrames | Where-Object {
                            $_.PSObject.Properties['method'] -and
                            $_.method -eq 'textDocument/publishDiagnostics' -and
                            ($(if ($uriPattern) { $_.params.uri -match $uriPattern } else { $_.params.uri -eq $targetUri }))
                        }).Count
                        if ($matched -ge $minCount) {
                            break
                        }
                        if ($proc.HasExited -and $null -eq $state.PendingRead) {
                            break
                        }
                        & $pumpOutput 50
                    }
                } elseif ($m -is [hashtable] -and $m.ContainsKey('__run')) {
                    # Runs a check while the session is open; its result is returned in Probes
                    $proc.StandardInput.BaseStream.Flush()
                    $probeResults.Add((& $m['__run']))
                } elseif ($m -is [hashtable] -and $m.ContainsKey('__waitPath')) {
                    $proc.StandardInput.BaseStream.Flush()
                    $targetPath = [string]$m['__waitPath']
                    $sw = [System.Diagnostics.Stopwatch]::StartNew()
                    while ((-not (Test-Path $targetPath)) -and ($sw.ElapsedMilliseconds -lt 10000)) {
                        if ($proc.HasExited -and $null -eq $state.PendingRead) {
                            break
                        }
                        & $pumpOutput 25
                    }
                } else {
                    $frm = Format-LspFrame $m
                    $proc.StandardInput.BaseStream.Write($frm, 0, $frm.Length)
                    if ($m.ContainsKey('id') -and $m.ContainsKey('method')) {
                        $proc.StandardInput.BaseStream.Flush()
                        $sentAtMs[[string]$m['id']] = $sessionSw.ElapsedMilliseconds
                    }
                    & $pumpOutput 0
                }
            }

            if ($cpuSeconds -lt 0) {
                try { $cpuSeconds = $proc.TotalProcessorTime.TotalSeconds } catch { }
            }


            $proc.StandardInput.BaseStream.Flush()
            $proc.StandardInput.Close()

            $exitSw = [System.Diagnostics.Stopwatch]::StartNew()
            while ((-not $proc.HasExited) -and ($exitSw.ElapsedMilliseconds -lt 20000)) {
                & $pumpOutput 50
            }
            $exited = $proc.WaitForExit(1000)

            $drainSw = [System.Diagnostics.Stopwatch]::StartNew()
            while (($null -ne $state.PendingRead) -and ($drainSw.ElapsedMilliseconds -lt 5000)) {
                & $pumpOutput 50
            }
            $stderrTask.Wait(5000) | Out-Null
            $stderrText = $stderrTask.Result

            return [PSCustomObject]@{
                Exited     = $exited
                ExitCode   = $proc.ExitCode
                Frames     = $parsedFrames.ToArray()
                Stderr     = $stderrText
                CpuSeconds = $cpuSeconds
                ResponseMs = $responseMs
                Probes     = $probeResults.ToArray()
            }
        }

        $LspPkgDir = Join-Path $WorkDir 'lsp-dep-pkg'
        $LspPkgSrc = Join-Path $LspPkgDir 'src'
        $LspAppDir = Join-Path $WorkDir 'lsp-app'
        $LspAppSrc = Join-Path $LspAppDir 'src'
        $LspErrDir = Join-Path $WorkDir 'lsp-broken'
        New-Item -ItemType Directory -Force -Path $LspPkgSrc, $LspAppSrc, $LspErrDir | Out-Null

        @"
package:
  name: lsp-dep-pkg
  version: 0.1.0
  toolchain:
    fpc: $CandidateLspFpcVersion
  build:
    unitPaths: [src]
"@ | Set-Content -Path (Join-Path $LspPkgDir 'nik.yaml') -Encoding UTF8

        @"
unit GreeterUnit;
{`$mode objfpc}{`$H+}
interface

/// Builds a friendly greeting string for the given user.
function BuildGreeting(const AName: string): string;

implementation

function BuildGreeting(const AName: string): string;
begin
  Result := 'Hello, ' + AName;
end;

end.
"@ | Set-Content -Path (Join-Path $LspPkgSrc 'GreeterUnit.pas') -Encoding UTF8

        @"
program:
  name: lsp-app
  entry: src/AppMain.pas
  toolchain:
    fpc: $CandidateLspFpcVersion
  build:
    unitPaths: [src]
  dependencies:
    lsp-dep-pkg:
      path: ../lsp-dep-pkg
"@ | Set-Content -Path (Join-Path $LspAppDir 'nik.yaml') -Encoding UTF8

        $AppMainPas = Join-Path $LspAppSrc 'AppMain.pas'
        @"
program AppMain;
{`$mode objfpc}{`$H+}
uses
  SysUtils, GreeterUnit;

type
  TRunner = class
  public
    procedure Execute;
  end;

procedure TRunner.Execute;
begin
  WriteLn(BuildGreeting('Nikrun'));
end;

begin
end.
"@ | Set-Content -Path $AppMainPas -Encoding UTF8

        @"
program:
  name: lsp-broken
  entry: broken_lsp.pas
  toolchain:
    fpc: $CandidateLspFpcVersion
"@ | Set-Content -Path (Join-Path $LspErrDir 'nik.yaml') -Encoding UTF8

        $BrokenLspPas = Join-Path $LspErrDir 'broken_lsp.pas'
        @"
program broken_lsp;
begin
  UnknownSymbolXYZ := 42;
end.
"@ | Set-Content -Path $BrokenLspPas -Encoding UTF8

        # Session 1: Live ppc* -Cn compiler diagnostics on broken source + trace logging
        $lspLogFile  = Join-Path $WorkDir 'nik-lsp.log'
        $brokenUri   = ConvertTo-FileUri $BrokenLspPas
        $brokenRoot  = ConvertTo-FileUri $LspErrDir
        $brokenText  = [System.IO.File]::ReadAllText($BrokenLspPas)

        $sess1 = Invoke-LspSession -NikHomeDir $CandidateLspHome -ProjectPath $LspErrDir -LogPath $lspLogFile -Messages @(
            @{ jsonrpc = '2.0'; id = 1; method = 'initialize'; params = @{ processId = $PID; rootUri = $brokenRoot; clientInfo = @{ name = 'nik-e2e'; version = '1.0' } } },
            @{ jsonrpc = '2.0'; method = 'initialized'; params = @{} },
            @{ jsonrpc = '2.0'; method = 'textDocument/didOpen'; params = @{ textDocument = @{ uri = $brokenUri; languageId = 'objectpascal'; version = 1; text = $brokenText } } },
            @{ __waitDiagCount = @{ uri = $brokenUri; count = 1 } },
            @{ jsonrpc = '2.0'; id = 2; method = 'shutdown' },
            @{ jsonrpc = '2.0'; method = 'exit' }
        )

        Assert-True ($sess1.Exited -and $sess1.ExitCode -eq 0) "nik lsp exits cleanly with code 0 after shutdown+exit (got $($sess1.ExitCode))"
        $initResp = @($sess1.Frames | Where-Object { $_.PSObject.Properties['id'] -and $_.id -eq 1 })[0]
        Assert-True ($null -ne $initResp -and $initResp.result.serverInfo.name -eq 'nik lsp') 'nik lsp responds to initialize with serverInfo and capabilities'
        $diagNotifs = @($sess1.Frames | Where-Object { $_.PSObject.Properties['method'] -and $_.method -eq 'textDocument/publishDiagnostics' })
        Assert-True ($diagNotifs.Count -ge 1 -and $diagNotifs[0].params.diagnostics[0].code -eq 5000 -and $diagNotifs[0].params.diagnostics[0].message -match 'UnknownSymbolXYZ') 'nik lsp publishes exact ppc* -Cn compiler diagnostics (code 5000) on didOpen'
        Assert-True (Test-Path $lspLogFile) 'nik lsp writes protocol trace log when --log-file is specified'

        # Session 1b: the check compiles with the arguments of 'nik build', so build.warnings.suppress hides a note
        $LspSuppressDir = Join-Path $WorkDir 'lsp-suppress'
        New-Item -ItemType Directory -Force -Path $LspSuppressDir | Out-Null
        @"
program:
  name: lsp-suppress
  entry: suppress_lsp.pas
  toolchain:
    fpc: $CandidateLspFpcVersion
  build:
    warnings:
      suppress: [5025]
"@ | Set-Content -Path (Join-Path $LspSuppressDir 'nik.yaml') -Encoding UTF8
        $SuppressLspPas = Join-Path $LspSuppressDir 'suppress_lsp.pas'
        @"
program suppress_lsp;

procedure Work;
var
  UnusedLocal: Integer;
begin
end;

begin
  Work;
  UnknownSuppressXYZ := 1;
end.
"@ | Set-Content -Path $SuppressLspPas -Encoding UTF8
        $suppressUri = ConvertTo-FileUri $SuppressLspPas
        $sess1b = Invoke-LspSession -NikHomeDir $CandidateLspHome -ProjectPath $LspSuppressDir -LogPath '' -Messages @(
            @{ jsonrpc = '2.0'; id = 1; method = 'initialize'; params = @{ processId = $PID; rootUri = (ConvertTo-FileUri $LspSuppressDir) } },
            @{ jsonrpc = '2.0'; method = 'initialized'; params = @{} },
            @{ jsonrpc = '2.0'; method = 'textDocument/didOpen'; params = @{ textDocument = @{ uri = $suppressUri; languageId = 'objectpascal'; version = 1; text = [System.IO.File]::ReadAllText($SuppressLspPas) } } },
            @{ __waitDiagCount = @{ uri = $suppressUri; count = 1 } },
            @{ jsonrpc = '2.0'; id = 2; method = 'shutdown' },
            @{ jsonrpc = '2.0'; method = 'exit' }
        )
        $suppressDiags = @($sess1b.Frames | Where-Object { $_.PSObject.Properties['method'] -and $_.method -eq 'textDocument/publishDiagnostics' -and $_.params.uri -eq $suppressUri } | ForEach-Object { @($_.params.diagnostics) })
        $suppressCodes = @($suppressDiags | Where-Object { $_.PSObject.Properties.Name -contains 'code' } | ForEach-Object { [int]$_.code })
        Assert-True (($suppressCodes -contains 5000) -and ($suppressCodes -notcontains 5025)) "nik lsp checks with build.warnings.suppress like nik build (codes: $($suppressCodes -join ', '))"

        # Session 1c: closing nik.yaml reloads the workspace while the check of another file runs; that check
        # must run again instead of being dropped (its diagnostics would never arrive)
        $brokenManifestPath = Join-Path $LspErrDir 'nik.yaml'
        $brokenManifestUri = ConvertTo-FileUri $brokenManifestPath
        $prevCloseIdxEnv = $env:NIKRUN_SDK_INDEX_URL
        $env:NIKRUN_SDK_INDEX_URL = $IndexUrl
        try {
            $sess1c = Invoke-LspSession -NikHomeDir $CandidateLspHome -ProjectPath $LspErrDir -LogPath '' -Messages @(
                @{ jsonrpc = '2.0'; id = 1; method = 'initialize'; params = @{ processId = $PID; rootUri = $brokenRoot } },
                @{ jsonrpc = '2.0'; method = 'initialized'; params = @{} },
                @{ jsonrpc = '2.0'; method = 'textDocument/didOpen'; params = @{ textDocument = @{ uri = $brokenManifestUri; languageId = 'yaml'; version = 1; text = [System.IO.File]::ReadAllText($brokenManifestPath) } } },
                @{ jsonrpc = '2.0'; method = 'textDocument/didOpen'; params = @{ textDocument = @{ uri = $brokenUri; languageId = 'objectpascal'; version = 1; text = $brokenText } } },
                @{ jsonrpc = '2.0'; method = 'textDocument/didClose'; params = @{ textDocument = @{ uri = $brokenManifestUri } } },
                @{ __waitDiagCount = @{ uri = $brokenUri; count = 1; timeoutMs = 10000 } },
                @{ jsonrpc = '2.0'; id = 2; method = 'shutdown' },
                @{ jsonrpc = '2.0'; method = 'exit' }
            )
        } finally {
            $env:NIKRUN_SDK_INDEX_URL = $prevCloseIdxEnv
        }
        Assert-True ($sess1c.Exited -and $sess1c.ExitCode -eq 0) 'nik lsp exits cleanly after nik.yaml was closed during a check'
        $closeDiags = @($sess1c.Frames | Where-Object { $_.PSObject.Properties['method'] -and $_.method -eq 'textDocument/publishDiagnostics' -and $_.params.uri -eq $brokenUri })
        Assert-True ($closeDiags.Count -ge 1 -and @($closeDiags[$closeDiags.Count - 1].params.diagnostics | Where-Object { $_.message -match 'UnknownSymbolXYZ' }).Count -ge 1) "nik lsp checks an open file again when closing nik.yaml interrupted its check (got $($closeDiags.Count) notifications)"

        # Session 2: DocumentSymbol, Cross-Package Go-to-Definition, Hover (with PasDoc), SignatureHelp & Completion
        $appMainUri  = ConvertTo-FileUri $AppMainPas
        $appRootUri  = ConvertTo-FileUri $LspAppDir
        $appMainText = [System.IO.File]::ReadAllText($AppMainPas)

        # Line 13 (0-based): "  WriteLn(BuildGreeting('Nikrun'));" -> 'BuildGreeting' starts at col 10, '(' is at col 23
        $sess2 = Invoke-LspSession -NikHomeDir $CandidateLspHome -ProjectPath $LspAppDir -LogPath '' -Messages @(
            @{ jsonrpc = '2.0'; id = 10; method = 'initialize'; params = @{ processId = $PID; rootUri = $appRootUri } },
            @{ jsonrpc = '2.0'; method = 'initialized'; params = @{} },
            @{ jsonrpc = '2.0'; method = 'textDocument/didOpen'; params = @{ textDocument = @{ uri = $appMainUri; languageId = 'objectpascal'; version = 1; text = $appMainText } } },
            @{ jsonrpc = '2.0'; id = 11; method = 'textDocument/documentSymbol'; params = @{ textDocument = @{ uri = $appMainUri } } },
            @{ jsonrpc = '2.0'; id = 12; method = 'textDocument/definition'; params = @{ textDocument = @{ uri = $appMainUri }; position = @{ line = 13; character = 14 } } },
            @{ jsonrpc = '2.0'; id = 13; method = 'textDocument/hover'; params = @{ textDocument = @{ uri = $appMainUri }; position = @{ line = 13; character = 14 } } },
            @{ jsonrpc = '2.0'; id = 14; method = 'textDocument/signatureHelp'; params = @{ textDocument = @{ uri = $appMainUri }; position = @{ line = 13; character = 25 } } },
            @{ jsonrpc = '2.0'; id = 15; method = 'textDocument/completion'; params = @{ textDocument = @{ uri = $appMainUri }; position = @{ line = 13; character = 14 } } },
            @{ jsonrpc = '2.0'; id = 16; method = 'textDocument/definition'; params = @{ textDocument = @{ uri = $appMainUri }; position = @{ line = 3; character = 4 } } },
            @{ jsonrpc = '2.0'; id = 17; method = 'shutdown' },
            @{ jsonrpc = '2.0'; method = 'exit' }
        )

        Assert-True ($sess2.Exited -and $sess2.ExitCode -eq 0) 'Multi-feature nik lsp session exits cleanly with code 0'

        $symResp = @($sess2.Frames | Where-Object { $_.PSObject.Properties['id'] -and $_.id -eq 11 })[0]
        Assert-True ($null -ne $symResp -and $symResp.result[0].name -eq 'TRunner' -and $symResp.result[0].children[0].name -eq 'Execute') 'nik lsp returns hierarchical DocumentSymbol tree (TRunner -> Execute)'

        $defResp = @($sess2.Frames | Where-Object { $_.PSObject.Properties['id'] -and $_.id -eq 12 })[0]
        Assert-True ($null -ne $defResp -and @($defResp.result).Count -ge 1 -and $defResp.result[0].uri -match 'GreeterUnit\.pas$') 'nik lsp resolves cross-package Go-to-Definition via nik.yaml dependencies'

        $hovResp = @($sess2.Frames | Where-Object { $_.PSObject.Properties['id'] -and $_.id -eq 13 })[0]
        Assert-True ($null -ne $hovResp -and $hovResp.result.contents.value -match 'function BuildGreeting\(const AName: string\): string;' -and $hovResp.result.contents.value -match 'friendly greeting string') 'nik lsp Hover displays formatted signature and preceding /// doc comment'

        $sigResp = @($sess2.Frames | Where-Object { $_.PSObject.Properties['id'] -and $_.id -eq 14 })[0]
        Assert-True ($null -ne $sigResp -and @($sigResp.result.signatures).Count -ge 1 -and $sigResp.result.signatures[0].parameters[0].label -match 'const AName: string') 'nik lsp SignatureHelp extracts formatted routine parameter labels'

        $cmpResp = @($sess2.Frames | Where-Object { $_.PSObject.Properties['id'] -and $_.id -eq 15 })[0]
        $cmpLabels = @($cmpResp.result.items | ForEach-Object { $_.label })
        $bgItem = @($cmpResp.result.items | Where-Object { $_.label -eq 'BuildGreeting' })[0]
        Assert-True ($cmpLabels -contains 'BuildGreeting' -and $cmpLabels -contains 'TRunner' -and $bgItem.detail -eq 'function BuildGreeting(const AName: string): string;') 'nik lsp Completion suggests local and imported package symbols with formatted detail'

        $rtlDefResp = @($sess2.Frames | Where-Object { $_.PSObject.Properties['id'] -and $_.id -eq 16 })[0]
        Assert-True ($null -ne $rtlDefResp -and @($rtlDefResp.result).Count -ge 1 -and $rtlDefResp.result[0].uri -match 'sysutils\.(pp|pas)$') 'nik lsp resolves Go-to-Definition directly into bundled Nikrun SDK source/rtl (SysUtils)'

        # Session 3: Graceful degradation + diagnostic squiggle when nik.yaml is invalid (e.g. legacy 'project:' root)
        $LspBadYmlDir = Join-Path $WorkDir 'lsp-bad-yaml'
        $LspBadYmlSrc = Join-Path $LspBadYmlDir 'Source'
        New-Item -ItemType Directory -Force -Path $LspBadYmlSrc | Out-Null
        @"
project:
  name: legacy-manifest
  entry: Source/LegacyUnit.pas
"@ | Set-Content -Path (Join-Path $LspBadYmlDir 'nik.yaml') -Encoding UTF8
        $LegacyPas = Join-Path $LspBadYmlSrc 'LegacyUnit.pas'
        @"
unit LegacyUnit;
interface
function LegacyAnswer: Integer;
implementation
function LegacyAnswer: Integer;
begin
  Result := 42;
end;
end.
"@ | Set-Content -Path $LegacyPas -Encoding UTF8

        $badRootUri = ConvertTo-FileUri $LspBadYmlDir
        $legacyUri  = ConvertTo-FileUri $LegacyPas
        $legacyText = [System.IO.File]::ReadAllText($LegacyPas)

        $sess3 = Invoke-LspSession -NikHomeDir $CandidateLspHome -ProjectPath $LspBadYmlDir -LogPath '' -Messages @(
            @{ jsonrpc = '2.0'; id = 30; method = 'initialize'; params = @{ processId = $PID; rootUri = $badRootUri } },
            @{ jsonrpc = '2.0'; method = 'initialized'; params = @{} },
            @{ jsonrpc = '2.0'; method = 'textDocument/didOpen'; params = @{ textDocument = @{ uri = $legacyUri; languageId = 'objectpascal'; version = 1; text = $legacyText } } },
            @{ jsonrpc = '2.0'; id = 31; method = 'textDocument/documentSymbol'; params = @{ textDocument = @{ uri = $legacyUri } } },
            @{ jsonrpc = '2.0'; id = 32; method = 'shutdown' },
            @{ jsonrpc = '2.0'; method = 'exit' }
        )

        Assert-True ($sess3.Exited -and $sess3.ExitCode -eq 0) 'nik lsp stays alive and exits cleanly with 0 even when workspace nik.yaml is invalid'
        $ymlDiagNotif = @($sess3.Frames | Where-Object { $_.PSObject.Properties['method'] -and $_.method -eq 'textDocument/publishDiagnostics' -and $_.params.uri -match 'nik\.yaml$' })[0]
        Assert-True ($null -ne $ymlDiagNotif -and $ymlDiagNotif.params.diagnostics[0].source -eq 'nik.yaml' -and $ymlDiagNotif.params.diagnostics[0].message -match "use 'program'") 'nik lsp publishes helpful error diagnostic directly onto broken nik.yaml'
        $fallbackSymResp = @($sess3.Frames | Where-Object { $_.PSObject.Properties['id'] -and $_.id -eq 31 })[0]
        Assert-True ($null -ne $fallbackSymResp -and $fallbackSymResp.result[0].name -eq 'LegacyAnswer') 'nik lsp still provides Pascal symbol intelligence via fallback SDK when nik.yaml is broken'

        # Session 3a: queued re-checks must not spin the server loop while the workspace is not ready.
        # Changing an .inc file queues every open Pascal document; without a usable nik.yaml none of them can start.
        $LspIncFile = Join-Path $LspBadYmlSrc 'Shared.inc'
        'const SharedValue = 1;' | Set-Content -Path $LspIncFile -Encoding UTF8
        $incUri  = ConvertTo-FileUri $LspIncFile
        $incText = [System.IO.File]::ReadAllText($LspIncFile)
        $sess3a = Invoke-LspSession -NikHomeDir $CandidateLspHome -ProjectPath $LspBadYmlDir -LogPath '' -Messages @(
            @{ jsonrpc = '2.0'; id = 35; method = 'initialize'; params = @{ processId = $PID; rootUri = $badRootUri } },
            @{ jsonrpc = '2.0'; method = 'initialized'; params = @{} },
            @{ jsonrpc = '2.0'; method = 'textDocument/didOpen'; params = @{ textDocument = @{ uri = $incUri; languageId = 'objectpascal'; version = 1; text = $incText } } },
            @{ jsonrpc = '2.0'; method = 'textDocument/didOpen'; params = @{ textDocument = @{ uri = $legacyUri; languageId = 'objectpascal'; version = 1; text = $legacyText } } },
            @{ jsonrpc = '2.0'; method = 'textDocument/didChange'; params = @{ textDocument = @{ uri = $incUri; version = 2 }; contentChanges = @(@{ text = 'const SharedValue = 2;' }) } },
            @{ __sleepMs = 3000 },
            @{ jsonrpc = '2.0'; id = 36; method = 'shutdown' },
            @{ jsonrpc = '2.0'; method = 'exit' }
        )
        Assert-True ($sess3a.Exited -and $sess3a.ExitCode -eq 0) 'nik lsp exits cleanly after queued re-checks with an unusable workspace'
        Assert-True (($sess3a.CpuSeconds -ge 0) -and ($sess3a.CpuSeconds -lt 1.5)) "nik lsp idles instead of spinning while queued checks cannot start (CPU $([math]::Round($sess3a.CpuSeconds, 2)) s over a 3 s idle window)"

        # Session 3b: nik lsp must NEVER auto-download a missing SDK silently in the background (even when NIKRUN_SDK_INDEX_URL is valid)
        $LspNoAutoHome = Join-Path $WorkDir 'nikrun-lsp-no-auto-home'
        $LspMissingSdkProj = Join-Path $WorkDir 'lsp-missing-sdk-proj'
        New-Item -ItemType Directory -Force -Path $LspNoAutoHome, $LspMissingSdkProj | Out-Null
        @"
program:
  name: lsp-no-auto
  entry: main.pas
  toolchain:
    fpc: 3.2.2
"@ | Set-Content -Path (Join-Path $LspMissingSdkProj 'nik.yaml') -Encoding UTF8
        @"
program LspNoAuto;
function LocalHelperValue: Integer;
begin
  Result := 7;
end;
begin
end.
"@ | Set-Content -Path (Join-Path $LspMissingSdkProj 'main.pas') -Encoding UTF8

        $prevIdxEnv = $env:NIKRUN_SDK_INDEX_URL
        $env:NIKRUN_SDK_INDEX_URL = $IndexUrl
        try {
            $noAutoRootUri = ConvertTo-FileUri $LspMissingSdkProj
            $noAutoMainPas = Join-Path $LspMissingSdkProj 'main.pas'
            $noAutoMainUri = ConvertTo-FileUri $noAutoMainPas
            $noAutoMainText = [System.IO.File]::ReadAllText($noAutoMainPas)
            $sessNoAuto = Invoke-LspSession -NikHomeDir $LspNoAutoHome -ProjectPath $LspMissingSdkProj -LogPath '' -Messages @(
                @{ jsonrpc = '2.0'; id = 35; method = 'initialize'; params = @{ processId = $PID; rootUri = $noAutoRootUri } },
                @{ jsonrpc = '2.0'; method = 'initialized'; params = @{} },
                @{ jsonrpc = '2.0'; method = 'textDocument/didOpen'; params = @{ textDocument = @{ uri = $noAutoMainUri; languageId = 'objectpascal'; version = 1; text = $noAutoMainText } } },
                @{ jsonrpc = '2.0'; id = 36; method = 'textDocument/documentSymbol'; params = @{ textDocument = @{ uri = $noAutoMainUri } } },
                @{ jsonrpc = '2.0'; id = 37; method = 'shutdown' },
                @{ jsonrpc = '2.0'; method = 'exit' }
            )
            Assert-True ($sessNoAuto.Exited -and $sessNoAuto.ExitCode -eq 0) 'nik lsp starts and shuts down cleanly when required SDK is missing locally'
            Assert-True (-not (Test-Path ([System.IO.Path]::Combine($LspNoAutoHome, 'sdk', 'compilers')))) 'nik lsp never downloads missing Compilers silently in the background'
            $noAutoYmlDiag = @($sessNoAuto.Frames | Where-Object { $_.PSObject.Properties['method'] -and $_.method -eq 'textDocument/publishDiagnostics' -and $_.params.uri -match 'nik\.yaml$' })[0]
            Assert-True ($null -ne $noAutoYmlDiag -and $noAutoYmlDiag.params.diagnostics[0].message -match "Installed Free Pascal Compiler '3\.2\.2' not found" -and $noAutoYmlDiag.params.diagnostics[0].range.start.line -eq 4) 'nik lsp reports missing Compiler diagnostic on toolchain.fpc line of nik.yaml instead of blocking on network download'
            $noAutoSymResp = @($sessNoAuto.Frames | Where-Object { $_.PSObject.Properties['id'] -and $_.id -eq 36 })[0]
            Assert-True ($null -ne $noAutoSymResp -and @($noAutoSymResp.result | Where-Object { $_.name -eq 'LocalHelperValue' }).Count -eq 1) 'nik lsp still provides local AST document symbols via CodeTools even without an installed SDK'

            # Session 3c: opening and editing nik.yaml must keep the workspace error (the SDK is still missing);
            # only problems of the text itself follow the unsaved buffer
            $noAutoManifestPath = Join-Path $LspMissingSdkProj 'nik.yaml'
            $noAutoManifestUri = ConvertTo-FileUri $noAutoManifestPath
            $noAutoManifestText = [System.IO.File]::ReadAllText($noAutoManifestPath)
            $sessNoAutoYml = Invoke-LspSession -NikHomeDir $LspNoAutoHome -ProjectPath $LspMissingSdkProj -LogPath '' -Messages @(
                @{ jsonrpc = '2.0'; id = 38; method = 'initialize'; params = @{ processId = $PID; rootUri = $noAutoRootUri } },
                @{ jsonrpc = '2.0'; method = 'initialized'; params = @{} },
                @{ jsonrpc = '2.0'; method = 'textDocument/didOpen'; params = @{ textDocument = @{ uri = $noAutoManifestUri; languageId = 'yaml'; version = 1; text = $noAutoManifestText } } },
                @{ jsonrpc = '2.0'; method = 'textDocument/didChange'; params = @{ textDocument = @{ uri = $noAutoManifestUri; version = 2 }; contentChanges = @( @{ text = $noAutoManifestText + "`n" } ) } },
                @{ jsonrpc = '2.0'; id = 40; method = 'shutdown' },
                @{ jsonrpc = '2.0'; method = 'exit' }
            )
            Assert-True ($sessNoAutoYml.Exited -and $sessNoAutoYml.ExitCode -eq 0) 'nik lsp exits cleanly after nik.yaml of a workspace without SDK was opened'
            $noAutoYmlFrames = @($sessNoAutoYml.Frames | Where-Object { $_.PSObject.Properties['method'] -and $_.method -eq 'textDocument/publishDiagnostics' -and $_.params.uri -eq $noAutoManifestUri })
            $noAutoYmlMessages = @($noAutoYmlFrames | ForEach-Object { @($_.params.diagnostics | ForEach-Object { $_.message }) -join ' | ' })
            Assert-True (($noAutoYmlFrames.Count -ge 3) -and @($noAutoYmlFrames | Where-Object { @($_.params.diagnostics | Where-Object { $_.message -match "Installed Free Pascal Compiler '3\.2\.2' not found" }).Count -ne 1 }).Count -eq 0) "nik lsp keeps the workspace error on nik.yaml when it is opened and edited (published: $($noAutoYmlMessages -join ' ; '))"

            # A problem in the unsaved text is reported next to it
            $sessNoAutoBad = Invoke-LspSession -NikHomeDir $LspNoAutoHome -ProjectPath $LspMissingSdkProj -LogPath '' -Messages @(
                @{ jsonrpc = '2.0'; id = 41; method = 'initialize'; params = @{ processId = $PID; rootUri = $noAutoRootUri } },
                @{ jsonrpc = '2.0'; method = 'initialized'; params = @{} },
                @{ jsonrpc = '2.0'; method = 'textDocument/didOpen'; params = @{ textDocument = @{ uri = $noAutoManifestUri; languageId = 'yaml'; version = 1; text = $noAutoManifestText.Replace('program:', 'project:') } } },
                @{ jsonrpc = '2.0'; id = 42; method = 'shutdown' },
                @{ jsonrpc = '2.0'; method = 'exit' }
            )
            $noAutoBadFrames = @($sessNoAutoBad.Frames | Where-Object { $_.PSObject.Properties['method'] -and $_.method -eq 'textDocument/publishDiagnostics' -and $_.params.uri -eq $noAutoManifestUri })
            $noAutoBadLast = @($noAutoBadFrames[$noAutoBadFrames.Count - 1].params.diagnostics | ForEach-Object { $_.message })
            Assert-True ((@($noAutoBadLast | Where-Object { $_ -match "use 'program'" }).Count -eq 1) -and (@($noAutoBadLast | Where-Object { $_ -match 'not found' }).Count -eq 1)) "nik lsp reports an error of the unsaved nik.yaml together with the workspace error (published: $($noAutoBadLast -join ' | '))"
        } finally {
            $env:NIKRUN_SDK_INDEX_URL = $prevIdxEnv
        }

        # Session 4: Live debounced didChange overlay (unsaved buffers), exact %3A client URI preservation, and cross-unit didClose re-validation
        $GreeterPas = Join-Path $LspPkgSrc 'GreeterUnit.pas'
        $greeterRawUri = (ConvertTo-FileUri $GreeterPas) -replace '^file:///([a-z]):/', 'file:///$1%3A/'
        $appEncodedUri = (ConvertTo-FileUri $AppMainPas) -replace '^file:///([a-z]):/', 'file:///$1%3A/'
        $greeterDiskText = [System.IO.File]::ReadAllText($GreeterPas)
        $brokenInMemoryApp = $appMainText.Replace("WriteLn(BuildGreeting('Nikrun'));", "BrokenUnsavedIdent := 99;")
        $brokenInMemoryGreeter = $greeterDiskText.Replace('BuildGreeting', 'BuildGreetingRenamed')

        $sess4 = Invoke-LspSession -NikHomeDir $CandidateLspHome -ProjectPath $LspAppDir -LogPath '' -Messages @(
            @{ jsonrpc = '2.0'; id = 40; method = 'initialize'; params = @{ processId = $PID; rootUri = $appRootUri } },
            @{ jsonrpc = '2.0'; method = 'initialized'; params = @{} },
            @{ jsonrpc = '2.0'; method = 'textDocument/didOpen'; params = @{ textDocument = @{ uri = $appEncodedUri; languageId = 'objectpascal'; version = 1; text = $appMainText } } },
            @{ __waitDiagCount = @{ uri = $appEncodedUri; count = 1 } },
            # Rapid unsaved typing burst (should coalesce via 250ms debounce and report BrokenUnsavedIdent on exact %3A URI)
            @{ jsonrpc = '2.0'; method = 'textDocument/didChange'; params = @{ textDocument = @{ uri = $appEncodedUri; version = 2 }; contentChanges = @( @{ text = $brokenInMemoryApp } ) } },
            @{ jsonrpc = '2.0'; method = 'textDocument/didChange'; params = @{ textDocument = @{ uri = $appEncodedUri; version = 3 }; contentChanges = @( @{ text = $brokenInMemoryApp } ) } },
            @{ __waitDiagCount = @{ uri = $appEncodedUri; count = 2 } },
            # Fix unsaved buffer in memory without saving to disk -> diagnostics must clear to []
            @{ jsonrpc = '2.0'; method = 'textDocument/didChange'; params = @{ textDocument = @{ uri = $appEncodedUri; version = 4 }; contentChanges = @( @{ text = $appMainText } ) } },
            @{ __waitDiagCount = @{ uri = $appEncodedUri; count = 3 } },
            # Open imported GreeterUnit.pas and rename BuildGreeting in memory (unsaved) -> AppMain.pas must detect broken call site
            @{ jsonrpc = '2.0'; method = 'textDocument/didOpen'; params = @{ textDocument = @{ uri = $greeterRawUri; languageId = 'objectpascal'; version = 1; text = $brokenInMemoryGreeter } } },
            @{ __waitDiagCount = @{ uri = $appEncodedUri; count = 4 } },
            # Close GreeterUnit.pas without saving -> reverts overlay to disk file and clears AppMain.pas error automatically
            @{ jsonrpc = '2.0'; method = 'textDocument/didClose'; params = @{ textDocument = @{ uri = $greeterRawUri } } },
            @{ __waitDiagCount = @{ uri = $appEncodedUri; count = 5 } },
            @{ jsonrpc = '2.0'; id = 41; method = 'shutdown' },
            @{ jsonrpc = '2.0'; method = 'exit' }
        )

        Assert-True ($sess4.Exited -and $sess4.ExitCode -eq 0) 'Debounced live-overlay nik lsp session exits cleanly with code 0'
        $appDiagFrames = @($sess4.Frames | Where-Object { $_.PSObject.Properties['method'] -and $_.method -eq 'textDocument/publishDiagnostics' -and $_.params.uri -eq $appEncodedUri })
        Assert-True ($appDiagFrames.Count -ge 4) "nik lsp preserves exact client URI ($appEncodedUri) across live didChange and cross-unit updates (got $($appDiagFrames.Count) notifications)"
        $sawUnsavedErr = @($appDiagFrames | Where-Object { @($_.params.diagnostics).Count -ge 1 -and $_.params.diagnostics[0].message -match 'BrokenUnsavedIdent' }).Count -ge 1
        Assert-True $sawUnsavedErr 'nik lsp detects compiler errors in unsaved didChange buffers via checkout-local overlay'
        $sawCrossUnitErr = @($appDiagFrames | Where-Object { @($_.params.diagnostics).Count -ge 1 -and $_.params.diagnostics[0].message -match 'BuildGreeting' }).Count -ge 1
        Assert-True $sawCrossUnitErr 'nik lsp re-validates open dependent units against unsaved edits in imported units'
        $finalAppDiags = @($appDiagFrames[$appDiagFrames.Count - 1].params.diagnostics)
        Assert-True ($finalAppDiags.Count -eq 0) 'nik lsp clears dependent unit diagnostics automatically when unsaved imported unit is closed'

        # Session 5: CodeTools semantic resolution — {$IFDEF} + {$I *.inc}, incomplete-line dot completion (Worker.), declaration vs definition toggle, and checkout-local cache
        $LspCtDir = Join-Path $WorkDir 'lsp-codetools'
        $LspCtSrc = Join-Path $LspCtDir 'src'
        $LspCtInc = Join-Path $LspCtDir 'inc'
        New-Item -ItemType Directory -Force -Path $LspCtSrc, $LspCtInc | Out-Null

        @"
program:
  name: lsp-codetools
  entry: src/CtApp.pas
  toolchain:
    fpc: $CandidateLspFpcVersion
  build:
    unitPaths: [src]
    includePaths: [inc]
    defines: [FEATURE_ALPHA]
"@ | Set-Content -Path (Join-Path $LspCtDir 'nik.yaml') -Encoding UTF8

        @"
{`$IFDEF FEATURE_ALPHA}
/// Returned only when FEATURE_ALPHA is active in nik.yaml.
function ActiveFeatureValue: Integer;
{`$ELSE}
function InactiveFeatureOnly: Integer;
{`$ENDIF}
"@ | Set-Content -Path (Join-Path $LspCtInc 'feature_header.inc') -Encoding UTF8

        @"
unit FeatureUnit;
{`$mode objfpc}{`$H+}
interface

{`$I feature_header.inc}

implementation

{`$IFDEF FEATURE_ALPHA}
function ActiveFeatureValue: Integer;
begin
  Result := 7;
end;
{`$ELSE}
function InactiveFeatureOnly: Integer;
begin
  Result := 0;
end;
{`$ENDIF}

end.
"@ | Set-Content -Path (Join-Path $LspCtSrc 'FeatureUnit.pas') -Encoding UTF8

        $CtAppPas = Join-Path $LspCtSrc 'CtApp.pas'
        @"
program CtApp;
{`$mode objfpc}{`$H+}
uses
  SysUtils, FeatureUnit;

type
  TWorker = class
  public
    procedure RunTask;
  end;

procedure TWorker.RunTask;
begin
  WriteLn(ActiveFeatureValue);
end;

var
  Worker: TWorker;
begin
  Worker.RunTask;
end.
"@ | Set-Content -Path $CtAppPas -Encoding UTF8

        $FeaturePas = Join-Path $LspCtSrc 'FeatureUnit.pas'
        $ctRootUri = ConvertTo-FileUri $LspCtDir
        $ctAppUri  = ConvertTo-FileUri $CtAppPas
        $featureUri = ConvertTo-FileUri $FeaturePas
        $ctAppText = [System.IO.File]::ReadAllText($CtAppPas)
        $featureText = [System.IO.File]::ReadAllText($FeaturePas)
        $ctIncompleteDotText = $ctAppText.Replace('  Worker.RunTask;', '  Worker.')

        $sess5 = Invoke-LspSession -NikHomeDir $CandidateLspHome -ProjectPath $LspCtDir -LogPath '' -Messages @(
            @{ jsonrpc = '2.0'; id = 50; method = 'initialize'; params = @{ processId = $PID; rootUri = $ctRootUri } },
            @{ jsonrpc = '2.0'; method = 'initialized'; params = @{} },
            # Open FeatureUnit.pas (UTF-8 BOM on disk, stripped by ReadAllText/VS Code) which includes UTF-8 BOM feature_header.inc -> must NOT emit FPC Error 2089
            @{ jsonrpc = '2.0'; method = 'textDocument/didOpen'; params = @{ textDocument = @{ uri = $featureUri; languageId = 'objectpascal'; version = 1; text = $featureText } } },
            @{ __waitDiagCount = @{ uri = $featureUri; count = 1 } },
            @{ jsonrpc = '2.0'; method = 'textDocument/didOpen'; params = @{ textDocument = @{ uri = $ctAppUri; languageId = 'objectpascal'; version = 1; text = $ctAppText } } },
            # 51: Go to Definition on ActiveFeatureValue (line 13, char 14) -> resolves into inc/feature_header.inc
            @{ jsonrpc = '2.0'; id = 51; method = 'textDocument/definition'; params = @{ textDocument = @{ uri = $ctAppUri }; position = @{ line = 13; character = 14 } } },
            # 52: Completion inside RunTask body -> contains ActiveFeatureValue, excludes InactiveFeatureOnly from inactive {$ELSE}
            @{ jsonrpc = '2.0'; id = 52; method = 'textDocument/completion'; params = @{ textDocument = @{ uri = $ctAppUri }; position = @{ line = 13; character = 14 } } },
            # 53: Definition on interface/class header 'procedure RunTask;' (line 8, char 16) -> jumps to implementation body (line 11)
            @{ jsonrpc = '2.0'; id = 53; method = 'textDocument/definition'; params = @{ textDocument = @{ uri = $ctAppUri }; position = @{ line = 8; character = 16 } } },
            # 54: Declaration on implementation body 'procedure TWorker.RunTask;' (line 11, char 20) -> jumps to class header (line 8)
            @{ jsonrpc = '2.0'; id = 54; method = 'textDocument/declaration'; params = @{ textDocument = @{ uri = $ctAppUri }; position = @{ line = 11; character = 20 } } },
            # Unsaved incomplete typing edit: '  Worker.' (broken syntax without semicolon/member) -> dot completion at line 19, char 9
            @{ jsonrpc = '2.0'; method = 'textDocument/didChange'; params = @{ textDocument = @{ uri = $ctAppUri; version = 2 }; contentChanges = @( @{ text = $ctIncompleteDotText } ) } },
            @{ jsonrpc = '2.0'; id = 55; method = 'textDocument/completion'; params = @{ textDocument = @{ uri = $ctAppUri }; position = @{ line = 19; character = 9 } } },
            @{ jsonrpc = '2.0'; id = 56; method = 'shutdown' },
            @{ jsonrpc = '2.0'; method = 'exit' }
        )

        Assert-True ($sess5.Exited -and $sess5.ExitCode -eq 0) 'CodeTools semantic nik lsp session exits cleanly with code 0'

        $featureDiagFrame = @($sess5.Frames | Where-Object { $_.PSObject.Properties['method'] -and $_.method -eq 'textDocument/publishDiagnostics' -and $_.params.uri -eq $featureUri })[0]
        Assert-True ($null -ne $featureDiagFrame -and @($featureDiagFrame.params.diagnostics).Count -eq 0) 'nik lsp preserves UTF-8 BOM on overlay files so open units including UTF-8 BOM .inc files do not trigger FPC Error 2089'

        $incDefResp = @($sess5.Frames | Where-Object { $_.PSObject.Properties['id'] -and $_.id -eq 51 })[0]
        Assert-True ($null -ne $incDefResp -and @($incDefResp.result).Count -ge 1 -and $incDefResp.result[0].uri -match 'feature_header\.inc$') 'CodeTools resolves Go-to-Definition into {$I feature_header.inc} via nik.yaml includePaths and defines'

        $condCmpResp = @($sess5.Frames | Where-Object { $_.PSObject.Properties['id'] -and $_.id -eq 52 })[0]
        $condLabels = @($condCmpResp.result.items | ForEach-Object { $_.label })
        Assert-True (($condLabels -contains 'ActiveFeatureValue') -and ($condLabels -notcontains 'InactiveFeatureOnly')) 'CodeTools evaluates nik.yaml defines ({$IFDEF FEATURE_ALPHA}) accurately in Completion'

        $jumpImplResp = @($sess5.Frames | Where-Object { $_.PSObject.Properties['id'] -and $_.id -eq 53 })[0]
        Assert-True ($null -ne $jumpImplResp -and @($jumpImplResp.result).Count -ge 1 -and $jumpImplResp.result[0].range.start.line -ge 11 -and $jumpImplResp.result[0].range.start.line -le 13) 'Go-to-Definition on class method header jumps to implementation body'

        $jumpDeclResp = @($sess5.Frames | Where-Object { $_.PSObject.Properties['id'] -and $_.id -eq 54 })[0]
        Assert-True ($null -ne $jumpDeclResp -and @($jumpDeclResp.result).Count -ge 1 -and $jumpDeclResp.result[0].range.start.line -eq 8) 'Go-to-Declaration on method implementation jumps back to class declaration'

        $dotCmpResp = @($sess5.Frames | Where-Object { $_.PSObject.Properties['id'] -and $_.id -eq 55 })[0]
        $dotLabels = @($dotCmpResp.result.items | ForEach-Object { $_.label })
        Assert-True (($dotLabels -contains 'RunTask') -and ($dotLabels -contains 'Free') -and ($dotLabels -notcontains 'ActiveFeatureValue')) 'CodeTools resolves instance variable type on incomplete line (Worker.) for dot completion'

        $ctCacheXml = Get-ChildItem -Path (Join-Path $LspCtDir '.nik') -Recurse -Filter 'codetools-config.xml' -ErrorAction SilentlyContinue
        Assert-True ($null -ne $ctCacheXml -and @($ctCacheXml).Count -ge 1) 'CodeTools persists compiler defines cache strictly inside checkout-local .nik/cache/'

        # Session 6: Automatic .ppu cache invalidation when nik.yaml changes (both nik build and nik lsp)
        $ctManifestPath = Join-Path $LspCtDir 'nik.yaml'
        $buildAlpha = Invoke-Nik -NikHome $CandidateLspHome -Arguments @('build', '--manifest', $ctManifestPath)
        Assert-True ($buildAlpha.ExitCode -eq 0) 'nik build compiles CtApp cleanly when FEATURE_ALPHA is defined in nik.yaml'

        $ctManifestRaw = [System.IO.File]::ReadAllText($ctManifestPath)
        $ctManifestRaw.Replace('FEATURE_ALPHA', 'FEATURE_TYPO') | Set-Content -Path $ctManifestPath -Encoding UTF8

        $buildTypo = Invoke-Nik -NikHome $CandidateLspHome -Arguments @('build', '--manifest', $ctManifestPath) -AllowFailure
        Assert-True (($buildTypo.ExitCode -ne 0) -and ($buildTypo.Output -match 'ActiveFeatureValue')) 'nik build invalidates cached .ppu files automatically when nik.yaml defines change without requiring --clean'

        $sess6 = Invoke-LspSession -NikHomeDir $CandidateLspHome -ProjectPath $LspCtDir -LogPath '' -Messages @(
            @{ jsonrpc = '2.0'; id = 60; method = 'initialize'; params = @{ processId = $PID; rootUri = $ctRootUri } },
            @{ jsonrpc = '2.0'; method = 'initialized'; params = @{} },
            @{ jsonrpc = '2.0'; method = 'textDocument/didOpen'; params = @{ textDocument = @{ uri = $ctAppUri; languageId = 'objectpascal'; version = 1; text = $ctAppText } } },
            @{ __waitDiagCount = @{ uri = $ctAppUri; count = 1 } },
            @{ jsonrpc = '2.0'; id = 61; method = 'shutdown' },
            @{ jsonrpc = '2.0'; method = 'exit' }
        )

        Assert-True ($sess6.Exited -and $sess6.ExitCode -eq 0) 'Cache-invalidation nik lsp session exits cleanly with code 0'
        $ctAppDiagFrame = @($sess6.Frames | Where-Object { $_.PSObject.Properties['method'] -and $_.method -eq 'textDocument/publishDiagnostics' -and $_.params.uri -eq $ctAppUri })[0]
        Assert-True ($null -ne $ctAppDiagFrame -and @($ctAppDiagFrame.params.diagnostics).Count -ge 1 -and $ctAppDiagFrame.params.diagnostics[0].message -match 'ActiveFeatureValue') 'nik lsp purges stale cached .ppu files when nik.yaml defines change so dependent main program reports missing identifier immediately'

        # Session 6b: shutdown must not wait for a running check. VS Code gives the server 2 s, so a check still
        # compiling is stopped. The "compiler" of a mock SDK is a program that hangs on every check (-Cn) of a
        # file named main.pas and ends at once for other files.
        $LspSleeperDir = Join-Path $WorkDir 'lsp-sleeper'
        New-Item -ItemType Directory -Force -Path $LspSleeperDir | Out-Null
        @"
program:
  name: sleeper
  entry: sleeper.pas
  toolchain:
    fpc: $CandidateLspFpcVersion
"@ | Set-Content -Path (Join-Path $LspSleeperDir 'nik.yaml') -Encoding UTF8
        @"
program sleeper;
uses SysUtils;
var
  I: Integer;
begin
  for I := 1 to ParamCount do
    if ParamStr(I) = '-Cn' then
    begin
      if SameText(ExtractFileName(ParamStr(ParamCount)), 'main.pas') then
        Sleep(30000);
      Halt(0);
    end;
  Halt(1);
end.
"@ | Set-Content -Path (Join-Path $LspSleeperDir 'sleeper.pas') -Encoding UTF8
        $sleeperBuild = Invoke-Nik -NikHome $CandidateLspHome -Arguments @('build', '--manifest', (Join-Path $LspSleeperDir 'nik.yaml'))
        Assert-True ($sleeperBuild.ExitCode -eq 0) 'nik build compiles the hanging mock compiler for the shutdown test'
        $slowExeSuffix = if ($HostOs -eq 'win64') { '.exe' } else { '' }
        $slowTriplet = "$HostCpu-$HostOs"
        $LspSlowHome = Join-Path $WorkDir 'nikrun-lsp-slow-home'
        $LspSlowSdkDir = [System.IO.Path]::Combine($LspSlowHome, 'sdk', 'compilers', "nikrun-fpc-sdk-3.2.2-slow-$slowTriplet")
        New-Item -ItemType Directory -Force -Path (Join-Path $LspSlowSdkDir 'bin') | Out-Null
        $slowPpc = [System.IO.Path]::Combine($LspSlowSdkDir, 'bin', "ppcslow$slowExeSuffix")
        Copy-Item -Path ([System.IO.Path]::Combine($LspSleeperDir, '.nik', 'bin', "sleeper$slowExeSuffix")) -Destination $slowPpc -Force
        if ($HostOs -ne 'win64') { & chmod +x $slowPpc }
        Set-Content -Path ([System.IO.Path]::Combine($LspSlowSdkDir, 'bin', 'fpc.cfg')) -Value '# mock' -Encoding ASCII
        ([ordered]@{
            schemaVersion = 1
            kind          = 'compiler'
            id            = "nikrun-fpc-sdk-3.2.2-slow-$slowTriplet"
            channel       = 'stable'
            fpc           = [ordered]@{ version = '3.2.2' }
            host          = [ordered]@{ os = $HostOs; cpu = $HostCpu; triplet = $slowTriplet }
            paths         = [ordered]@{
                bin = 'bin'
                fpc = "bin/ppcslow$slowExeSuffix"
                ppc = "bin/ppcslow$slowExeSuffix"
            }
        } | ConvertTo-Json -Depth 5) | Set-Content -Path (Join-Path $LspSlowSdkDir 'component.json') -Encoding UTF8
        $LspSlowProj = Join-Path $WorkDir 'lsp-slow-proj'
        New-Item -ItemType Directory -Force -Path $LspSlowProj | Out-Null
        @"
program:
  name: lsp-slow
  entry: main.pas
  toolchain:
    fpc: 3.2.2
"@ | Set-Content -Path (Join-Path $LspSlowProj 'nik.yaml') -Encoding UTF8
        $slowMainPas = Join-Path $LspSlowProj 'main.pas'
        "program main;`nbegin`nend.`n" | Set-Content -Path $slowMainPas -Encoding UTF8
        $countSlowCompilers = {
            @(Get-Process -Name 'ppcslow' -ErrorAction SilentlyContinue | Where-Object { $procPath = $null; try { $procPath = $_.Path } catch { }; $procPath -and ($procPath -eq $slowPpc) }).Count
        }
        $sessSlow = Invoke-LspSession -NikHomeDir $LspSlowHome -ProjectPath $LspSlowProj -LogPath '' -Messages @(
            @{ jsonrpc = '2.0'; id = 90; method = 'initialize'; params = @{ processId = $PID; rootUri = (ConvertTo-FileUri $LspSlowProj) } },
            @{ jsonrpc = '2.0'; method = 'initialized'; params = @{} },
            @{ jsonrpc = '2.0'; method = 'textDocument/didOpen'; params = @{ textDocument = @{ uri = (ConvertTo-FileUri $slowMainPas); languageId = 'objectpascal'; version = 1; text = [System.IO.File]::ReadAllText($slowMainPas) } } },
            @{ __sleepMs = 500 },
            @{ __run = $countSlowCompilers },
            @{ jsonrpc = '2.0'; id = 91; method = 'shutdown' },
            @{ jsonrpc = '2.0'; method = 'exit' }
        )
        Assert-True ($sessSlow.Exited -and $sessSlow.ExitCode -eq 0) 'nik lsp exits cleanly when shut down during a check'
        Assert-True ([int]$sessSlow.Probes[0] -eq 1) "the check runs the hanging mock compiler before shutdown (running: $($sessSlow.Probes[0]))"
        $shutdownMs = if ($sessSlow.ResponseMs.ContainsKey('91')) { [int]$sessSlow.ResponseMs['91'] } else { -1 }
        Assert-True (($shutdownMs -ge 0) -and ($shutdownMs -lt 1500)) "nik lsp answers shutdown without waiting for a running check (took $shutdownMs ms, VS Code waits 2000 ms)"
        Assert-True ((& $countSlowCompilers) -eq 0) 'nik lsp stops the running compiler on shutdown'

        # Saving a file in the hanging mock workspace queues the project check behind the running check: never
        # two compilers at once
        $slowMainUri = ConvertTo-FileUri $slowMainPas
        $sessSlowSave = Invoke-LspSession -NikHomeDir $LspSlowHome -ProjectPath $LspSlowProj -LogPath '' -Messages @(
            @{ jsonrpc = '2.0'; id = 92; method = 'initialize'; params = @{ processId = $PID; rootUri = (ConvertTo-FileUri $LspSlowProj) } },
            @{ jsonrpc = '2.0'; method = 'initialized'; params = @{} },
            @{ jsonrpc = '2.0'; method = 'textDocument/didOpen'; params = @{ textDocument = @{ uri = $slowMainUri; languageId = 'objectpascal'; version = 1; text = [System.IO.File]::ReadAllText($slowMainPas) } } },
            @{ jsonrpc = '2.0'; method = 'textDocument/didSave'; params = @{ textDocument = @{ uri = $slowMainUri } } },
            @{ jsonrpc = '2.0'; method = 'textDocument/didSave'; params = @{ textDocument = @{ uri = $slowMainUri } } },
            @{ __sleepMs = 800 },
            @{ __run = $countSlowCompilers },
            @{ jsonrpc = '2.0'; id = 93; method = 'shutdown' },
            @{ jsonrpc = '2.0'; method = 'exit' }
        )
        Assert-True ($sessSlowSave.Exited -and $sessSlowSave.ExitCode -eq 0) 'nik lsp exits cleanly when shut down while a project check waits'
        Assert-True ([int]$sessSlowSave.Probes[0] -eq 1) "nik lsp runs one compiler at a time when saves ask for project checks (running: $($sessSlowSave.Probes[0]))"
        Assert-True ((& $countSlowCompilers) -eq 0) 'nik lsp stops the running compiler on shutdown after saves'

        # The project check (of main.pas, the hanging entry) gives way to the check of an edited document and
        # starts again after it
        $slowOtherPas = Join-Path $LspSlowProj 'other.pas'
        "unit other;`ninterface`nimplementation`nend.`n" | Set-Content -Path $slowOtherPas -Encoding UTF8
        $slowOtherUri = ConvertTo-FileUri $slowOtherPas
        $slowOtherText = [System.IO.File]::ReadAllText($slowOtherPas)
        $slowCompilerIds = {
            @(Get-Process -Name 'ppcslow' -ErrorAction SilentlyContinue | Where-Object { $procPath = $null; try { $procPath = $_.Path } catch { }; $procPath -and ($procPath -eq $slowPpc) } | ForEach-Object { $_.Id }) -join ','
        }
        $sessSlowYield = Invoke-LspSession -NikHomeDir $LspSlowHome -ProjectPath $LspSlowProj -LogPath '' -Messages @(
            @{ jsonrpc = '2.0'; id = 94; method = 'initialize'; params = @{ processId = $PID; rootUri = (ConvertTo-FileUri $LspSlowProj) } },
            @{ jsonrpc = '2.0'; method = 'initialized'; params = @{} },
            @{ jsonrpc = '2.0'; method = 'textDocument/didOpen'; params = @{ textDocument = @{ uri = $slowOtherUri; languageId = 'objectpascal'; version = 1; text = $slowOtherText } } },
            @{ __waitDiagCount = @{ uri = $slowOtherUri; count = 1 } },
            @{ jsonrpc = '2.0'; method = 'textDocument/didSave'; params = @{ textDocument = @{ uri = $slowOtherUri } } },
            @{ __waitDiagCount = @{ uri = $slowOtherUri; count = 2 } },
            @{ __sleepMs = 800 },
            @{ __run = $slowCompilerIds },
            @{ jsonrpc = '2.0'; method = 'textDocument/didChange'; params = @{ textDocument = @{ uri = $slowOtherUri; version = 2 }; contentChanges = @( @{ text = $slowOtherText + "`n" } ) } },
            @{ __waitDiagCount = @{ uri = $slowOtherUri; count = 3 } },
            @{ __sleepMs = 800 },
            @{ __run = $slowCompilerIds },
            @{ jsonrpc = '2.0'; id = 95; method = 'shutdown' },
            @{ jsonrpc = '2.0'; method = 'exit' }
        )
        Assert-True ($sessSlowYield.Exited -and $sessSlowYield.ExitCode -eq 0) 'nik lsp exits cleanly when shut down during a project check'
        $yieldBefore = [string]$sessSlowYield.Probes[0]
        $yieldAfter = [string]$sessSlowYield.Probes[1]
        Assert-True (($yieldBefore -match '^\d+$') -and ($yieldAfter -match '^\d+$') -and ($yieldBefore -ne $yieldAfter)) "nik lsp stops the project check for the check of an edited file and runs it again afterwards (compiler before: $yieldBefore, after: $yieldAfter)"
        Assert-True ((& $countSlowCompilers) -eq 0) 'nik lsp stops the project check on shutdown'

        # Session 6c: check on save. Unit B is reached only through the entry (app -> B -> A) and only A is open:
        # the check of A never compiles B, the project check after saving A reports B's error and clears it
        # once B is fixed. --no-project-check turns it off.
        $LspProjDir = Join-Path $WorkDir 'lsp-project-check'
        $LspProjSrc = Join-Path $LspProjDir 'src'
        New-Item -ItemType Directory -Force -Path $LspProjSrc | Out-Null
        @"
program:
  name: lsp-project-check
  entry: src/app.pas
  toolchain:
    fpc: $CandidateLspFpcVersion
"@ | Set-Content -Path (Join-Path $LspProjDir 'nik.yaml') -Encoding UTF8
        @"
program app;
{`$mode objfpc}{`$H+}
uses unitb;
begin
  WriteLn(Twice(21));
end.
"@ | Set-Content -Path (Join-Path $LspProjSrc 'app.pas') -Encoding UTF8
        $projUnitA = Join-Path $LspProjSrc 'unita.pas'
        @"
unit unita;
{`$mode objfpc}{`$H+}
interface
function Base: Integer;
implementation
function Base: Integer;
begin
  Result := 1;
end;
end.
"@ | Set-Content -Path $projUnitA -Encoding UTF8
        $projUnitB = Join-Path $LspProjSrc 'unitb.pas'
        $projUnitBFixed = @"
unit unitb;
{`$mode objfpc}{`$H+}
interface
function Twice(Value: Integer): Integer;
implementation
uses unita;
function Twice(Value: Integer): Integer;
begin
  Result := Value * 2 + Base;
end;
end.
"@
        $projUnitBFixed.Replace('+ Base;', '+ Base + MissingInUnitB;') | Set-Content -Path $projUnitB -Encoding UTF8
        $projRootUri = ConvertTo-FileUri $LspProjDir
        $projUnitAUri = ConvertTo-FileUri $projUnitA
        $projUnitAText = [System.IO.File]::ReadAllText($projUnitA)
        $projUnitBPattern = '/src/unitb\.pas$'
        $projDiagFrames = {
            param($Session, [string]$Pattern)
            @($Session.Frames | Where-Object { $_.PSObject.Properties['method'] -and $_.method -eq 'textDocument/publishDiagnostics' -and $_.params.uri -match $Pattern })
        }

        $sessProjOff = Invoke-LspSession -NikHomeDir $CandidateLspHome -ProjectPath $LspProjDir -LogPath '' -ExtraArgs '--no-project-check' -Messages @(
            @{ jsonrpc = '2.0'; id = 100; method = 'initialize'; params = @{ processId = $PID; rootUri = $projRootUri } },
            @{ jsonrpc = '2.0'; method = 'initialized'; params = @{} },
            @{ jsonrpc = '2.0'; method = 'textDocument/didOpen'; params = @{ textDocument = @{ uri = $projUnitAUri; languageId = 'objectpascal'; version = 1; text = $projUnitAText } } },
            @{ __waitDiagCount = @{ uri = $projUnitAUri; count = 1; timeoutMs = 30000 } },
            @{ jsonrpc = '2.0'; method = 'textDocument/didSave'; params = @{ textDocument = @{ uri = $projUnitAUri } } },
            @{ __waitDiagCount = @{ uri = $projUnitAUri; count = 2; timeoutMs = 30000 } },
            @{ __sleepMs = 3000 },
            @{ jsonrpc = '2.0'; id = 101; method = 'shutdown' },
            @{ jsonrpc = '2.0'; method = 'exit' }
        )
        Assert-True ($sessProjOff.Exited -and $sessProjOff.ExitCode -eq 0) 'nik lsp --no-project-check session exits cleanly'
        Assert-True (@(& $projDiagFrames $sessProjOff 'unita\.pas$').Count -ge 2) 'nik lsp --no-project-check still checks the saved file'
        Assert-True (@(& $projDiagFrames $sessProjOff $projUnitBPattern).Count -eq 0) 'nik lsp --no-project-check does not check the project on save'

        $fixUnitB = { $projUnitBFixed | Set-Content -Path $projUnitB -Encoding UTF8; 'fixed' }
        $sessProj = Invoke-LspSession -NikHomeDir $CandidateLspHome -ProjectPath $LspProjDir -LogPath '' -Messages @(
            @{ jsonrpc = '2.0'; id = 102; method = 'initialize'; params = @{ processId = $PID; rootUri = $projRootUri } },
            @{ jsonrpc = '2.0'; method = 'initialized'; params = @{} },
            @{ jsonrpc = '2.0'; method = 'textDocument/didOpen'; params = @{ textDocument = @{ uri = $projUnitAUri; languageId = 'objectpascal'; version = 1; text = $projUnitAText } } },
            @{ __waitDiagCount = @{ uri = $projUnitAUri; count = 1; timeoutMs = 30000 } },
            @{ __sleepMs = 1000 },
            @{ __run = { @($parsedFrames | Where-Object { $_.PSObject.Properties['method'] -and $_.method -eq 'textDocument/publishDiagnostics' -and $_.params.uri -match '/src/unitb\.pas$' }).Count } },
            @{ jsonrpc = '2.0'; method = 'textDocument/didSave'; params = @{ textDocument = @{ uri = $projUnitAUri } } },
            @{ __waitDiagCount = @{ uriPattern = $projUnitBPattern; count = 1; timeoutMs = 30000 } },
            @{ __run = $fixUnitB },
            # Two quick saves: the second one arrives while the project check of the first one may run
            @{ jsonrpc = '2.0'; method = 'textDocument/didSave'; params = @{ textDocument = @{ uri = $projUnitAUri } } },
            @{ jsonrpc = '2.0'; method = 'textDocument/didSave'; params = @{ textDocument = @{ uri = $projUnitAUri } } },
            @{ __waitDiagCount = @{ uriPattern = $projUnitBPattern; count = 2; timeoutMs = 30000 } },
            @{ __sleepMs = 2000 },
            @{ jsonrpc = '2.0'; id = 103; method = 'shutdown' },
            @{ jsonrpc = '2.0'; method = 'exit' }
        )
        Assert-True ($sessProj.Exited -and $sessProj.ExitCode -eq 0) 'Check-on-save nik lsp session exits cleanly'
        Assert-True ([int]$sessProj.Probes[0] -eq 0) "the check of the open unit A does not reach unit B (published for B: $($sessProj.Probes[0]))"
        $projBFrames = @(& $projDiagFrames $sessProj $projUnitBPattern)
        $projBFirst = @(if ($projBFrames.Count -ge 1) { $projBFrames[0].params.diagnostics })
        Assert-True (($projBFirst.Count -ge 1) -and ($projBFirst[0].message -match 'MissingInUnitB') -and ($projBFirst[0].range.start.line -eq 8)) "nik lsp checks the project entry on save and reports the error of unit B that no open file reaches (got $($projBFrames.Count) notifications for B: $(@($projBFirst | ForEach-Object { $_.message }) -join ' | '))"
        $projBLast = @(if ($projBFrames.Count -ge 2) { $projBFrames[$projBFrames.Count - 1].params.diagnostics } else { 'missing' })
        Assert-True ($projBFrames.Count -ge 2 -and $projBLast.Count -eq 0) "nik lsp clears the project check's diagnostics of unit B after B was fixed and A saved again (got $($projBFrames.Count) notifications for B)"
        $projAErrors = @(& $projDiagFrames $sessProj 'unita\.pas$' | ForEach-Object { @($_.params.diagnostics) } | Where-Object { $_.severity -eq 1 })
        Assert-True ($projAErrors.Count -eq 0) 'nik lsp keeps the open unit A free of the errors of unit B'
        Assert-True (-not (Test-Path ([System.IO.Path]::Combine($LspProjDir, '.nik', 'bin')))) 'the project check does not build into the output directory of nik build'

        # Session 6d: the compiler reports a unit only when it compiles it. Unit W has a note and is reached only
        # through the entry; the second project check takes W from its .ppu and must keep W's note. Its range
        # covers the identifier, read from W on disk (W is not open).
        $LspKeepDir = Join-Path $WorkDir 'lsp-project-keep'
        $LspKeepSrc = Join-Path $LspKeepDir 'src'
        New-Item -ItemType Directory -Force -Path $LspKeepSrc | Out-Null
        @"
program:
  name: lsp-project-keep
  entry: src/app.pas
  toolchain:
    fpc: $CandidateLspFpcVersion
"@ | Set-Content -Path (Join-Path $LspKeepDir 'nik.yaml') -Encoding UTF8
        @"
program app;
{`$mode objfpc}{`$H+}
uses unitw, unito;
begin
  WriteLn(Seven + Eight);
end.
"@ | Set-Content -Path (Join-Path $LspKeepSrc 'app.pas') -Encoding UTF8
        @"
unit unitw;
{`$mode objfpc}{`$H+}
interface
function Seven: Integer;
implementation
function Seven: Integer;
var
  unused: Integer;
begin
  Result := 7;
end;
end.
"@ | Set-Content -Path (Join-Path $LspKeepSrc 'unitw.pas') -Encoding UTF8
        $keepUnitO = Join-Path $LspKeepSrc 'unito.pas'
        @"
unit unito;
{`$mode objfpc}{`$H+}
interface
function Eight: Integer;
implementation
function Eight: Integer;
begin
  Result := 8;
end;
end.
"@ | Set-Content -Path $keepUnitO -Encoding UTF8
        $keepRootUri = ConvertTo-FileUri $LspKeepDir
        $keepUnitOUri = ConvertTo-FileUri $keepUnitO
        $keepUnitOText = [System.IO.File]::ReadAllText($keepUnitO)
        $keepUnitWPattern = '/src/unitw\.pas$'
        $sessKeep = Invoke-LspSession -NikHomeDir $CandidateLspHome -ProjectPath $LspKeepDir -LogPath '' -Messages @(
            @{ jsonrpc = '2.0'; id = 104; method = 'initialize'; params = @{ processId = $PID; rootUri = $keepRootUri } },
            @{ jsonrpc = '2.0'; method = 'initialized'; params = @{} },
            @{ jsonrpc = '2.0'; method = 'textDocument/didOpen'; params = @{ textDocument = @{ uri = $keepUnitOUri; languageId = 'objectpascal'; version = 1; text = $keepUnitOText } } },
            @{ __waitDiagCount = @{ uri = $keepUnitOUri; count = 1; timeoutMs = 30000 } },
            @{ jsonrpc = '2.0'; method = 'textDocument/didSave'; params = @{ textDocument = @{ uri = $keepUnitOUri } } },
            @{ __waitDiagCount = @{ uriPattern = $keepUnitWPattern; count = 1; timeoutMs = 30000 } },
            @{ jsonrpc = '2.0'; method = 'textDocument/didSave'; params = @{ textDocument = @{ uri = $keepUnitOUri } } },
            @{ __waitDiagCount = @{ uriPattern = $keepUnitWPattern; count = 2; timeoutMs = 30000 } },
            @{ __sleepMs = 1000 },
            @{ jsonrpc = '2.0'; id = 105; method = 'shutdown' },
            @{ jsonrpc = '2.0'; method = 'exit' }
        )
        Assert-True ($sessKeep.Exited -and $sessKeep.ExitCode -eq 0) 'Keep-diagnostics nik lsp session exits cleanly'
        $keepWFrames = @(& $projDiagFrames $sessKeep $keepUnitWPattern)
        $keepWFirst = @(if ($keepWFrames.Count -ge 1) { $keepWFrames[0].params.diagnostics | Where-Object { $_.message -match '"unused"' } })
        Assert-True (($keepWFirst.Count -eq 1) -and ($keepWFirst[0].range.start.line -eq 7) -and ($keepWFirst[0].range.start.character -eq 2) -and ($keepWFirst[0].range.end.character -eq 8)) "the project check reports the note of unit W over the whole identifier (got $($keepWFrames.Count) notifications: $(@($keepWFirst | ForEach-Object { "$($_.message) $($_.range.start.character)-$($_.range.end.character)" }) -join ' | '))"
        $keepWLast = @(if ($keepWFrames.Count -ge 2) { $keepWFrames[$keepWFrames.Count - 1].params.diagnostics | Where-Object { $_.message -match '"unused"' } })
        Assert-True ($keepWFrames.Count -ge 2 -and $keepWLast.Count -eq 1) "the next project check keeps the note of unit W, which it took from its .ppu (got $($keepWFrames.Count) notifications for W)"

        # A package has no entry: the project check compiles the test runner of nik test. Unit pkgb is reached
        # only through its test unit.
        $LspProjPkgDir = Join-Path $WorkDir 'lsp-project-check-pkg'
        $LspProjPkgSrc = Join-Path $LspProjPkgDir 'src'
        New-Item -ItemType Directory -Force -Path $LspProjPkgSrc | Out-Null
        @"
package:
  name: lsp-project-check-pkg
  toolchain:
    fpc: $CandidateLspFpcVersion
  build:
    unitPaths: [src]
"@ | Set-Content -Path (Join-Path $LspProjPkgDir 'nik.yaml') -Encoding UTF8
        $projPkgA = Join-Path $LspProjPkgSrc 'pkga.pas'
        $projUnitAText.Replace('unit unita;', 'unit pkga;') | Set-Content -Path $projPkgA -Encoding UTF8
        $projUnitBFixed.Replace('unit unitb;', 'unit pkgb;').Replace('uses unita;', 'uses pkga;').Replace('+ Base;', '+ Base + MissingInPkgB;') | Set-Content -Path (Join-Path $LspProjPkgSrc 'pkgb.pas') -Encoding UTF8
        @"
unit pkgb.test;
{`$mode objfpc}{`$H+}
interface
uses fpcunit, testregistry, pkgb;
type
  TPkgBTests = class(TTestCase)
  published
    procedure TestTwice;
  end;
implementation
procedure TPkgBTests.TestTwice;
begin
  AssertEquals(5, Twice(2));
end;
initialization
  RegisterTest(TPkgBTests);
end.
"@ | Set-Content -Path (Join-Path $LspProjPkgSrc 'pkgb.test.pas') -Encoding UTF8
        $projPkgAUri = ConvertTo-FileUri $projPkgA
        $sessProjPkg = Invoke-LspSession -NikHomeDir $CandidateLspHome -ProjectPath $LspProjPkgDir -LogPath '' -Messages @(
            @{ jsonrpc = '2.0'; id = 104; method = 'initialize'; params = @{ processId = $PID; rootUri = (ConvertTo-FileUri $LspProjPkgDir) } },
            @{ jsonrpc = '2.0'; method = 'initialized'; params = @{} },
            @{ jsonrpc = '2.0'; method = 'textDocument/didOpen'; params = @{ textDocument = @{ uri = $projPkgAUri; languageId = 'objectpascal'; version = 1; text = [System.IO.File]::ReadAllText($projPkgA) } } },
            @{ __waitDiagCount = @{ uri = $projPkgAUri; count = 1; timeoutMs = 30000 } },
            @{ jsonrpc = '2.0'; method = 'textDocument/didSave'; params = @{ textDocument = @{ uri = $projPkgAUri } } },
            @{ __waitDiagCount = @{ uriPattern = '/src/pkgb\.pas$'; count = 1; timeoutMs = 60000 } },
            @{ jsonrpc = '2.0'; id = 105; method = 'shutdown' },
            @{ jsonrpc = '2.0'; method = 'exit' }
        )
        Assert-True ($sessProjPkg.Exited -and $sessProjPkg.ExitCode -eq 0) 'Check-on-save nik lsp session of a package exits cleanly'
        $projPkgBFrames = @(& $projDiagFrames $sessProjPkg '/src/pkgb\.pas$')
        $projPkgBDiags = @(if ($projPkgBFrames.Count -ge 1) { $projPkgBFrames[0].params.diagnostics })
        Assert-True (($projPkgBDiags.Count -ge 1) -and ($projPkgBDiags[0].message -match 'MissingInPkgB')) "nik lsp checks the test runner of a package on save and reports the error of a unit only its tests reach (got $($projPkgBFrames.Count) notifications: $(@($projPkgBDiags | ForEach-Object { $_.message }) -join ' | '))"
        Assert-True (-not (Test-Path ([System.IO.Path]::Combine($LspProjPkgDir, '.nik', 'cache', '*', 'debug', 'cli-test', 'runner')))) 'the project check of a package leaves the test runner of nik test alone'

        # Session 7: nik.yaml Manifest Code Intelligence (DocumentSymbol, Hover with FPC flags & SDK status, Key/Enum/SDK/Path Completions, background sdk-index.json refresh, and Go-to-Definition)
        $HostTriplet = "$HostCpu-$HostOs"
        $LspYamlHome = Join-Path $WorkDir 'nikrun-lsp-yaml-home'
        $LspYamlSdkDir = [System.IO.Path]::Combine($LspYamlHome, 'sdk', 'compilers', "nikrun-fpc-sdk-3.2.2-test-$HostTriplet")
        New-Item -ItemType Directory -Force -Path (Join-Path $LspYamlSdkDir 'bin') | Out-Null
        $exeSuffix = if ($HostOs -eq 'win64') { '.exe' } else { '' }
        $ppcDummyRel = if ($HostCpu -eq 'aarch64') { "bin/ppca64$exeSuffix" } else { "bin/ppcx64$exeSuffix" }
        Set-Content -Path (Join-Path $LspYamlSdkDir ($ppcDummyRel -replace '/', [System.IO.Path]::DirectorySeparatorChar)) -Value 'stub' -Encoding ASCII
        Set-Content -Path (Join-Path $LspYamlSdkDir "bin\fpc$exeSuffix") -Value 'stub' -Encoding ASCII
        Set-Content -Path (Join-Path $LspYamlSdkDir 'bin\fpc.cfg') -Value '# stub' -Encoding ASCII
        ([ordered]@{
            schemaVersion = 1
            kind          = 'compiler'
            id            = "nikrun-fpc-sdk-3.2.2-test-$HostTriplet"
            channel       = 'stable'
            fpc           = [ordered]@{ version = '3.2.2' }
            git           = [ordered]@{ commit = 'abcdef1234567890' }
            host          = [ordered]@{ os = $HostOs; cpu = $HostCpu; triplet = $HostTriplet }
            builtAtUtc    = '2026-11-19T12:00:00Z'
            paths         = [ordered]@{
                bin = 'bin'
                fpc = "bin/fpc$exeSuffix"
                ppc = $ppcDummyRel
            }
        } | ConvertTo-Json -Depth 5) | Set-Content -Path (Join-Path $LspYamlSdkDir 'component.json') -Encoding UTF8

        # Serve a dedicated remote index.json advertising both installed 3.2.2 and online-only 3.99.0
        $LspYamlRemoteIndexFile = Join-Path $ServerDir 'lsp-yaml-index.json'
        ([ordered]@{
            schemaVersion = 1
            releaseTag    = 'fpc-sdk-lsp-test'
            updatedAtUtc  = '2026-11-19T12:00:00Z'
            compilers     = @(
                [ordered]@{
                    id          = "nikrun-fpc-sdk-3.2.2-test-$HostTriplet"
                    channel     = 'stable'
                    fpc         = [ordered]@{ version = '3.2.2' }
                    git         = [ordered]@{ commit = 'abcdef1234567890' }
                    host        = [ordered]@{ os = $HostOs; cpu = $HostCpu; triplet = $HostTriplet }
                    builtAtUtc  = '2026-11-19T12:00:00Z'
                    fileName    = "nikrun-fpc-sdk-3.2.2-$HostTriplet.zip"
                    sizeBytes   = 41943040
                    sha256      = ('a' * 64)
                    downloadUrl = "$BaseUrl/nikrun-fpc-sdk-3.2.2-$HostTriplet.zip"
                },
                [ordered]@{
                    id          = "nikrun-fpc-sdk-3.99.0-online-$HostTriplet"
                    channel     = 'stable'
                    fpc         = [ordered]@{ version = '3.99.0' }
                    git         = [ordered]@{ commit = '9999999911111111' }
                    host        = [ordered]@{ os = $HostOs; cpu = $HostCpu; triplet = $HostTriplet }
                    builtAtUtc  = '2026-11-19T12:00:00Z'
                    fileName    = "nikrun-fpc-sdk-3.99.0-$HostTriplet.zip"
                    sizeBytes   = 52428800
                    sha256      = ('b' * 64)
                    downloadUrl = "$BaseUrl/nikrun-fpc-sdk-3.99.0-$HostTriplet.zip"
                }
            )
            targetUnits   = @()
        } | ConvertTo-Json -Depth 6) | Set-Content -Path $LspYamlRemoteIndexFile -Encoding UTF8

        $appManifestPath = Join-Path $LspAppDir 'nik.yaml'
        $appManifestUri  = ConvertTo-FileUri $appManifestPath
        $yamlDocText = @"
program:
  name: lsp-app
  entry: src/AppMain.pas
  toolchain:
    fpc: 3.2.2
  build:
    mode: objfpc
    cOperators: true
    unitPaths: [src]
  dependencies:
    lsp-dep-pkg:
      path: ../lsp-dep-pkg
"@
        $yamlEditingText = @"
program:
  name: lsp-app
  entry: 
  toolchain:
    fpc: 
  build:
    mode: 
    cOperators: true
    
  dependencies:
    lsp-dep-pkg:
      path: ../lsp-dep-pkg
"@

        $prevYamlIdxEnv = $env:NIKRUN_SDK_INDEX_URL
        $env:NIKRUN_SDK_INDEX_URL = "$BaseUrl/lsp-yaml-index.json"
        try {
            $sess7 = Invoke-LspSession -NikHomeDir $LspYamlHome -ProjectPath $LspAppDir -LogPath '' -Messages @(
                @{ jsonrpc = '2.0'; id = 70; method = 'initialize'; params = @{ processId = $PID; rootUri = $appRootUri } },
                @{ jsonrpc = '2.0'; method = 'initialized'; params = @{} },
                # Opening nik.yaml triggers non-blocking background sdk-index.json cache refresh from $BaseUrl/lsp-yaml-index.json
                @{ jsonrpc = '2.0'; method = 'textDocument/didOpen'; params = @{ textDocument = @{ uri = $appManifestUri; languageId = 'yaml'; version = 1; text = $yamlDocText } } },
                @{ __waitPath = (Join-Path $LspYamlHome 'cache\sdk-index.json') },
                # 71: DocumentSymbol outline on nik.yaml
                @{ jsonrpc = '2.0'; id = 71; method = 'textDocument/documentSymbol'; params = @{ textDocument = @{ uri = $appManifestUri } } },
                # 72: Hover on 'cOperators' key (line 7, char 6) -> explains -Sc compiler flag
                @{ jsonrpc = '2.0'; id = 72; method = 'textDocument/hover'; params = @{ textDocument = @{ uri = $appManifestUri }; position = @{ line = 7; character = 6 } } },
                # 73: Hover on '3.2.2' SDK version value (line 4, char 10) -> reports Installed locally + SDK ID
                @{ jsonrpc = '2.0'; id = 73; method = 'textDocument/hover'; params = @{ textDocument = @{ uri = $appManifestUri }; position = @{ line = 4; character = 10 } } },
                # 74: Go-to-Definition on 'entry: src/AppMain.pas' (line 2, char 12) -> jumps to AppMain.pas
                @{ jsonrpc = '2.0'; id = 74; method = 'textDocument/definition'; params = @{ textDocument = @{ uri = $appManifestUri }; position = @{ line = 2; character = 12 } } },
                # 75: Go-to-Definition on 'path: ../lsp-dep-pkg' (line 11, char 15) -> jumps to lsp-dep-pkg/nik.yaml
                @{ jsonrpc = '2.0'; id = 75; method = 'textDocument/definition'; params = @{ textDocument = @{ uri = $appManifestUri }; position = @{ line = 11; character = 15 } } },
                # Switch to incomplete editing buffer to test context-aware completions
                @{ jsonrpc = '2.0'; method = 'textDocument/didChange'; params = @{ textDocument = @{ uri = $appManifestUri; version = 2 }; contentChanges = @( @{ text = $yamlEditingText } ) } },
                # 76: Completion on 'fpc: ' (line 4, char 9, triggered by ' ') -> installed 3.2.2 + online 3.99.0
                @{ jsonrpc = '2.0'; id = 76; method = 'textDocument/completion'; params = @{ textDocument = @{ uri = $appManifestUri }; position = @{ line = 4; character = 9 }; context = @{ triggerKind = 2; triggerCharacter = ' ' } } },
                # 77: Completion on 'mode: ' (line 6, char 10, triggered by ' ') -> objfpc, delphi, delphiunicode
                @{ jsonrpc = '2.0'; id = 77; method = 'textDocument/completion'; params = @{ textDocument = @{ uri = $appManifestUri }; position = @{ line = 6; character = 10 }; context = @{ triggerKind = 2; triggerCharacter = ' ' } } },
                # 78: Key completion inside 'build:' (line 8, char 4) -> suggests heaptrc/smartLink, excludes already-present cOperators
                @{ jsonrpc = '2.0'; id = 78; method = 'textDocument/completion'; params = @{ textDocument = @{ uri = $appManifestUri }; position = @{ line = 8; character = 4 } } },
                # 79: Path completion on 'entry: ' (line 2, char 9, triggered by ' ') -> suggests src/AppMain.pas
                @{ jsonrpc = '2.0'; id = 79; method = 'textDocument/completion'; params = @{ textDocument = @{ uri = $appManifestUri }; position = @{ line = 2; character = 9 }; context = @{ triggerKind = 2; triggerCharacter = ' ' } } },
                @{ jsonrpc = '2.0'; id = 80; method = 'shutdown' },
                @{ jsonrpc = '2.0'; method = 'exit' }
            )

            Assert-True ($sess7.Exited -and $sess7.ExitCode -eq 0) 'nik.yaml manifest intelligence nik lsp session exits cleanly with code 0'
            Assert-True (Test-Path (Join-Path $LspYamlHome 'cache\sdk-index.json')) 'nik lsp caches remote SDK index asynchronously into ~/.nikrun/cache/sdk-index.json on nik.yaml didOpen'

            $ymlSymResp = @($sess7.Frames | Where-Object { $_.PSObject.Properties['id'] -and $_.id -eq 71 })[0]
            $ymlRootSym = $ymlSymResp.result[0]
            $ymlChildNames = @($ymlRootSym.children | ForEach-Object { $_.name })
            Assert-True ($ymlRootSym.name -eq 'program' -and ($ymlChildNames -contains 'toolchain') -and ($ymlChildNames -contains 'build') -and ($ymlChildNames -contains 'dependencies')) 'nik lsp returns hierarchical DocumentSymbol outline for nik.yaml'

            $cOpHovResp = @($sess7.Frames | Where-Object { $_.PSObject.Properties['id'] -and $_.id -eq 72 })[0]
            Assert-True ($null -ne $cOpHovResp -and $cOpHovResp.result.contents.value -match '-Sc' -and $cOpHovResp.result.contents.value -match 'cOperators') 'nik lsp Hover on nik.yaml attribute explains attribute purpose and exact ppc* compiler flag (-Sc)'

            $fpcHovResp = @($sess7.Frames | Where-Object { $_.PSObject.Properties['id'] -and $_.id -eq 73 })[0]
            Assert-True ($null -ne $fpcHovResp -and $fpcHovResp.result.contents.value -match 'Installed locally' -and $fpcHovResp.result.contents.value -match 'nikrun-fpc-sdk-3\.2\.2-test') 'nik lsp Hover on toolchain.fpc value reports live local SDK installation status'

            $entryDefResp = @($sess7.Frames | Where-Object { $_.PSObject.Properties['id'] -and $_.id -eq 74 })[0]
            Assert-True ($null -ne $entryDefResp -and @($entryDefResp.result).Count -eq 1 -and $entryDefResp.result[0].uri -match 'AppMain\.pas$') 'nik lsp Go-to-Definition on nik.yaml entry jumps to target .pas file'

            $depDefResp = @($sess7.Frames | Where-Object { $_.PSObject.Properties['id'] -and $_.id -eq 75 })[0]
            Assert-True ($null -ne $depDefResp -and @($depDefResp.result).Count -eq 1 -and $depDefResp.result[0].uri -match 'lsp-dep-pkg/nik\.yaml$') 'nik lsp Go-to-Definition on nik.yaml local dependency jumps to package nik.yaml'

            $sdkCmpResp = @($sess7.Frames | Where-Object { $_.PSObject.Properties['id'] -and $_.id -eq 76 })[0]
            $sdk322Item = @($sdkCmpResp.result.items | Where-Object { $_.label -eq '3.2.2' })[0]
            $sdk399Item = @($sdkCmpResp.result.items | Where-Object { $_.label -eq '3.99.0' })[0]
            Assert-True ($null -ne $sdk322Item -and $sdk322Item.detail -match 'installed' -and $null -ne $sdk399Item -and $sdk399Item.detail -match 'available online') 'nik lsp Completion on toolchain.fpc combines locally installed SDKs and online index.json SDK versions with status detail'

            $modeCmpResp = @($sess7.Frames | Where-Object { $_.PSObject.Properties['id'] -and $_.id -eq 77 })[0]
            $modeLabels = @($modeCmpResp.result.items | ForEach-Object { $_.label })
            Assert-True (($modeLabels -contains 'objfpc') -and ($modeLabels -contains 'delphi') -and ($modeLabels -contains 'delphiunicode')) 'nik lsp Completion on build.mode suggests valid Object Pascal dialect modes'

            $buildKeyCmpResp = @($sess7.Frames | Where-Object { $_.PSObject.Properties['id'] -and $_.id -eq 78 })[0]
            $buildKeyLabels = @($buildKeyCmpResp.result.items | ForEach-Object { $_.label })
            $heapItem = @($buildKeyCmpResp.result.items | Where-Object { $_.label -eq 'heaptrc' })[0]
            Assert-True (($buildKeyLabels -contains 'heaptrc') -and ($buildKeyLabels -contains 'smartLink') -and ($buildKeyLabels -notcontains 'cOperators') -and $heapItem.textEdit.newText -eq 'heaptrc: ') 'nik lsp Key Completion suggests missing build attributes with trailing ": " and omits duplicate sibling keys'

            $entryCmpResp = @($sess7.Frames | Where-Object { $_.PSObject.Properties['id'] -and $_.id -eq 79 })[0]
            $entryCmpLabels = @($entryCmpResp.result.items | ForEach-Object { $_.label })
            Assert-True ($entryCmpLabels -contains 'src/AppMain.pas') 'nik lsp Completion on entry suggests discovered relative .pas entry files'
        } finally {
            $env:NIKRUN_SDK_INDEX_URL = $prevYamlIdxEnv
        }
    }

    # -------------------------------------------------------------------------
    # nik dap: Debug Adapter Protocol sessions over stdio against a real debug build
    # -------------------------------------------------------------------------
    Write-Host "`n==> Running 'nik dap' Debug Adapter end-to-end tests..." -ForegroundColor Cyan
    $dapHelp = Invoke-Nik -NikHome $TestHome -Arguments @('dap', '--help')
    Assert-True ($dapHelp.ExitCode -eq 0 -and $dapHelp.Output -match '--stdio') 'nik dap --help prints usage and transport options'

    if ($CandidateLspHome) {
        function Start-DapSession([string]$NikHomeDir, [string]$ProjectPath) {
            $psi = New-Object System.Diagnostics.ProcessStartInfo
            $psi.FileName = $NikExe
            $psi.Arguments = "--no-color --nikrun-home `"$NikHomeDir`" dap --stdio"
            $psi.WorkingDirectory = $ProjectPath
            $psi.UseShellExecute = $false
            $psi.RedirectStandardInput = $true
            $psi.RedirectStandardOutput = $true
            $psi.RedirectStandardError = $true
            $psi.CreateNoWindow = $true
            $proc = [System.Diagnostics.Process]::Start($psi)
            $dap = @{
                Proc    = $proc
                Stderr  = $proc.StandardError.ReadToEndAsync()
                Buf     = New-Object byte[] 8192
                Accum   = [System.Collections.Generic.List[byte]]::new()
                Queue   = [System.Collections.Generic.List[object]]::new()
                Output  = [System.Text.StringBuilder]::new()
                Seq     = 0
                Arrived = 0
                Pending = $null
            }
            $dap.Pending = $proc.StandardOutput.BaseStream.ReadAsync($dap.Buf, 0, $dap.Buf.Length)
            return $dap
        }

        # Reads what nik dap has written so far; output events are collected apart from the queue.
        function Read-DapFrames($Dap, [int]$WaitMs) {
            while ($null -ne $Dap.Pending) {
                if (-not $Dap.Pending.Wait($WaitMs)) { break }
                $n = $Dap.Pending.Result
                if ($n -le 0) {
                    $Dap.Pending = $null
                } else {
                    for ($k = 0; $k -lt $n; $k++) { $Dap.Accum.Add($Dap.Buf[$k]) }
                    $Dap.Pending = $Dap.Proc.StandardOutput.BaseStream.ReadAsync($Dap.Buf, 0, $Dap.Buf.Length)
                }
                for (;;) {
                    $sep = -1
                    for ($i = 0; $i -le ($Dap.Accum.Count - 4); $i++) {
                        if ($Dap.Accum[$i] -eq 13 -and $Dap.Accum[$i + 1] -eq 10 -and $Dap.Accum[$i + 2] -eq 13 -and $Dap.Accum[$i + 3] -eq 10) { $sep = $i; break }
                    }
                    if ($sep -lt 0) { break }
                    $hdr = [System.Text.Encoding]::ASCII.GetString($Dap.Accum.GetRange(0, $sep).ToArray())
                    if ($hdr -notmatch 'Content-Length:\s*(\d+)') { throw "Invalid DAP frame header: $hdr" }
                    $len = [int]$Matches[1]
                    if (($sep + 4 + $len) -gt $Dap.Accum.Count) { break }
                    $body = [System.Text.Encoding]::UTF8.GetString($Dap.Accum.GetRange($sep + 4, $len).ToArray())
                    $Dap.Accum.RemoveRange(0, $sep + 4 + $len)
                    $msg = $body | ConvertFrom-Json
                    $Dap.Arrived++
                    $msg | Add-Member -NotePropertyName Arrival -NotePropertyValue $Dap.Arrived
                    if ($msg.type -eq 'event' -and $msg.event -eq 'output') {
                        [void]$Dap.Output.Append([string]$msg.body.output)
                    } else {
                        $Dap.Queue.Add($msg)
                    }
                }
                $WaitMs = 0
            }
        }

        function Send-DapRequest($Dap, [string]$Command, [hashtable]$Arguments) {
            $Dap.Seq++
            $json = ConvertTo-Json -InputObject @{ seq = $Dap.Seq; type = 'request'; command = $Command; arguments = $Arguments } -Depth 8 -Compress
            $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
            $header = [System.Text.Encoding]::ASCII.GetBytes("Content-Length: $($bytes.Length)`r`n`r`n")
            $Dap.Proc.StandardInput.BaseStream.Write($header, 0, $header.Length)
            $Dap.Proc.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
            $Dap.Proc.StandardInput.BaseStream.Flush()
            return $Dap.Seq
        }

        # lldb (macOS) starts and loads the program much more slowly on the CI runners, x86_64 most of all.
        $dapWaitMs = if ($HostOs -eq 'darwin') { 90000 } else { 30000 }

        # Removes and returns the first queued message that matches, waiting for it up to TimeoutMs.
        function Wait-DapMessage($Dap, [scriptblock]$Match, [int]$TimeoutMs = $dapWaitMs) {
            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            for (;;) {
                for ($i = 0; $i -lt $Dap.Queue.Count; $i++) {
                    if (& $Match $Dap.Queue[$i]) {
                        $found = $Dap.Queue[$i]
                        $Dap.Queue.RemoveAt($i)
                        return $found
                    }
                }
                if ($sw.ElapsedMilliseconds -ge $TimeoutMs) { return $null }
                if ($null -eq $Dap.Pending) { return $null }
                Read-DapFrames $Dap 50
            }
        }

        function Wait-DapEvent($Dap, [string]$Name, [int]$TimeoutMs = $dapWaitMs) {
            $isEvent = { param($m) $m.type -eq 'event' -and $m.event -eq $Name }.GetNewClosure()
            return Wait-DapMessage $Dap $isEvent $TimeoutMs
        }

        function Invoke-DapRequest($Dap, [string]$Command, [hashtable]$Arguments = @{}) {
            $seq = Send-DapRequest $Dap $Command $Arguments
            $isResponse = { param($m) $m.type -eq 'response' -and $m.request_seq -eq $seq }.GetNewClosure()
            return Wait-DapMessage $Dap $isResponse
        }

        function Wait-DapOutput($Dap, [string]$Pattern, [int]$TimeoutMs = 15000) {
            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            while (($Dap.Output.ToString() -notmatch $Pattern) -and ($sw.ElapsedMilliseconds -lt $TimeoutMs) -and ($null -ne $Dap.Pending)) {
                Read-DapFrames $Dap 50
            }
            return ($Dap.Output.ToString() -match $Pattern)
        }

        function Stop-DapSession($Dap) {
            $Dap.Proc.StandardInput.Close()
            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            while ((-not $Dap.Proc.HasExited) -and ($sw.ElapsedMilliseconds -lt 20000)) { Read-DapFrames $Dap 50 }
            if (-not $Dap.Proc.WaitForExit(1000)) {
                $Dap.Proc.Kill()
                return -1
            }
            $Dap.Stderr.Wait(5000) | Out-Null
            return $Dap.Proc.ExitCode
        }

        # The top frame and its locals of the thread that stopped.
        function Get-DapStop($Dap) {
            $threads = Invoke-DapRequest $Dap 'threads'
            $tid = $threads.body.threads[0].id
            $stack = Invoke-DapRequest $Dap 'stackTrace' @{ threadId = $tid; startFrame = 0; levels = 20 }
            $top = $stack.body.stackFrames[0]
            $scopes = Invoke-DapRequest $Dap 'scopes' @{ frameId = $top.id }
            $locals = Invoke-DapRequest $Dap 'variables' @{ variablesReference = $scopes.body.scopes[0].variablesReference }
            return [PSCustomObject]@{ ThreadId = $tid; Frame = $top; Locals = @($locals.body.variables) }
        }

        function Get-DapChild($Dap, $Variable, [string]$Name) {
            if ($null -eq $Variable -or [int]$Variable.variablesReference -le 0) { return $null }
            $children = Invoke-DapRequest $Dap 'variables' @{ variablesReference = [int]$Variable.variablesReference }
            return @($children.body.variables | Where-Object { $_.name -eq $Name })[0]
        }

        $DapAppDir = Join-Path $WorkDir 'dap-app'
        New-Item -ItemType Directory -Force -Path (Join-Path $DapAppDir 'src') | Out-Null
        @"
program:
  name: dapapp
  entry: src/dapapp.pas
  toolchain:
    fpc: $CandidateLspFpcVersion
  build:
    unitPaths: [src]
"@ | Set-Content -Path (Join-Path $DapAppDir 'nik.yaml') -Encoding UTF8

        $DapAppPas = Join-Path $DapAppDir 'src/dapapp.pas'
        @"
program dapapp;
{`$mode objfpc}{`$H+}

type
  TInner = class
    Value: Integer;
  end;

  TOuter = class
    Inner: TInner;
  end;

procedure Run(const Mode: string);
var
  Outer: TOuter;
  I, Total: Integer;
  Line: string;
begin
  Outer := TOuter.Create;
  Outer.Inner := TInner.Create;
  Outer.Inner.Value := 42;
  Total := 0;
  for I := 1 to 10 do
    Total := Total + I; // @loop
  WriteLn('Total: ', Total); // @total
  if Mode = 'input' then // @afterTotal
  begin
    ReadLn(Line);
    WriteLn('Got: ', Line);
  end;
  Outer.Inner.Free;
  Outer.Free;
end;

function Twice(N: Integer): Integer;
begin
  Result := N * 2; // @twice
end;

begin
  WriteLn('Args: [', ParamStr(1), '] [', ParamStr(2), ']'); // @main
  Run(ParamStr(1));
  WriteLn('Twice: ', Twice(21));
end.
"@ | Set-Content -Path $DapAppPas -Encoding UTF8

        $dapSrcLines = Get-Content -Path $DapAppPas
        $dapLine = @{}
        for ($i = 0; $i -lt $dapSrcLines.Count; $i++) {
            if ($dapSrcLines[$i] -match '// @(\w+)') { $dapLine[$Matches[1]] = $i + 1 }
        }
        Invoke-Nik -NikHome $CandidateLspHome -Arguments @('build', '--manifest', (Join-Path $DapAppDir 'nik.yaml')) | Out-Null

        # The macOS backend (LLDB) starts the program without stdio (process launch -n): its output never
        # reaches nik dap and it cannot read input (BEFUNDE B83). The session there leaves the ReadLn out
        # and the output checks are skipped.
        $dapHasOutput = $HostOs -ne 'darwin'
        $dapCanInput = $dapHasOutput
        $dapMode = if ($dapCanInput) { 'input' } else { 'plain' }
        if (-not $dapHasOutput) {
            Write-Host " [SKIP] nik dap program output checks: the LLDB backend on macOS starts the program without stdio" -ForegroundColor Yellow
        }

        # Session 1: breakpoints with hit conditions, locals, nested objects, evaluate, next, continue, program input
        $dap = Start-DapSession -NikHomeDir $CandidateLspHome -ProjectPath $DapAppDir
        try {
            $init = Invoke-DapRequest $dap 'initialize' @{ clientID = 'test'; adapterID = 'nik'; linesStartAt1 = $true; columnsStartAt1 = $true; pathFormat = 'path' }
            Assert-True ($null -ne $init -and $init.success -and $init.body.supportsConfigurationDoneRequest) 'nik dap answers initialize with its capabilities'
            $launchSeq = Send-DapRequest $dap 'launch' @{ cwd = $DapAppDir; args = @($dapMode, 'two words') }
            Assert-True ($null -ne (Wait-DapEvent $dap 'initialized')) 'nik dap sends initialized after launch'
            $bps = Invoke-DapRequest $dap 'setBreakpoints' @{ source = @{ path = $DapAppPas }; breakpoints = @(
                @{ line = $dapLine['loop']; hitCondition = '%5' },
                @{ line = $dapLine['total'] },
                @{ line = $dapLine['main']; hitCondition = 'sometimes' }) }
            $bpList = @($bps.body.breakpoints)
            Assert-True ($bpList.Count -eq 3 -and -not $bpList[0].verified -and $bpList[2].message -match 'Unsupported hit condition') 'nik dap leaves breakpoints unverified until the program starts and reports unsupported hit conditions'
            [void](Invoke-DapRequest $dap 'setExceptionBreakpoints' @{ filters = @() })
            $configDone = Invoke-DapRequest $dap 'configurationDone'
            $launch = Wait-DapMessage $dap { param($m) $m.type -eq 'response' -and $m.request_seq -eq $launchSeq }
            Assert-True ($null -ne $launch -and $launch.success) 'nik dap launches the debug build of the program'

            $stopped = Wait-DapEvent $dap 'stopped'
            Assert-True ($null -ne $stopped -and $stopped.Arrival -gt $configDone.Arrival -and $stopped.Arrival -gt $launch.Arrival) 'nik dap sends the first stop after the responses to launch and configurationDone'
            $changed = @($dap.Queue | Where-Object { $_.type -eq 'event' -and $_.event -eq 'breakpoint' -and $_.body.breakpoint.verified })
            Assert-True ($changed.Count -ge 2) "nik dap reports breakpoints as verified once the program is loaded (got $($changed.Count) changed events)"
            Assert-True ($null -ne $stopped -and $stopped.body.reason -eq 'breakpoint') 'nik dap stops at a breakpoint'
            $stop = Get-DapStop $dap
            $evalI = Invoke-DapRequest $dap 'evaluate' @{ expression = 'I'; frameId = $stop.Frame.id; context = 'watch' }
            Assert-True ($stop.Frame.line -eq $dapLine['loop'] -and $evalI.success -and $evalI.body.result -eq '5') "nik dap honours the hit condition %5 (first stop at I = $($evalI.body.result))"
            [void](Invoke-DapRequest $dap 'continue' @{ threadId = $stop.ThreadId })
            [void](Wait-DapEvent $dap 'stopped')
            $stop = Get-DapStop $dap
            $evalI = Invoke-DapRequest $dap 'evaluate' @{ expression = 'I'; frameId = $stop.Frame.id; context = 'watch' }
            Assert-True ($stop.Frame.line -eq $dapLine['loop'] -and $evalI.body.result -eq '10') "nik dap stops again on the fifth hit after that (I = $($evalI.body.result))"

            [void](Invoke-DapRequest $dap 'continue' @{ threadId = $stop.ThreadId })
            [void](Wait-DapEvent $dap 'stopped')
            $stop = Get-DapStop $dap
            $total = @($stop.Locals | Where-Object { $_.name -match '^total$' })[0]
            Assert-True ($stop.Frame.line -eq $dapLine['total'] -and $null -ne $total -and $total.value -eq '55') "nik dap shows the locals of the current frame (TOTAL = $($total.value))"
            $outer = @($stop.Locals | Where-Object { $_.name -match '^outer$' })[0]
            $inner = Get-DapChild $dap $outer 'INNER'
            $value = Get-DapChild $dap $inner 'VALUE'
            Assert-True ($null -ne $value -and $value.value -eq '42') 'nik dap expands nested class instances below the evaluation depth (OUTER.INNER.VALUE = 42)'
            $innerNames = @()
            if ($null -ne $inner -and [int]$inner.variablesReference -gt 0) {
                $innerNames = @((Invoke-DapRequest $dap 'variables' @{ variablesReference = [int]$inner.variablesReference }).body.variables | ForEach-Object { $_.name })
            }
            Assert-True (($innerNames -contains 'VALUE') -and -not ($innerNames | Where-Object { $_ -match '^_' })) "nik dap hides internal class fields (fields: $($innerNames -join ', '))"
            $evalNested = Invoke-DapRequest $dap 'evaluate' @{ expression = 'Outer.Inner.Value'; frameId = $stop.Frame.id; context = 'watch' }
            Assert-True ($evalNested.success -and $evalNested.body.result -eq '42') 'nik dap evaluates field expressions'

            [void](Invoke-DapRequest $dap 'next' @{ threadId = $stop.ThreadId })
            $stepStop = Wait-DapEvent $dap 'stopped'
            $stop = Get-DapStop $dap
            Assert-True ($stepStop.body.reason -eq 'step' -and $stop.Frame.line -eq $dapLine['afterTotal']) "nik dap steps over a line with next (now at line $($stop.Frame.line))"

            [void](Invoke-DapRequest $dap 'continue' @{ threadId = $stop.ThreadId })
            if ($dapCanInput) {
                Assert-True (Wait-DapOutput $dap 'Total: 55') 'nik dap forwards program output while the program runs'
                $watchRunning = Invoke-DapRequest $dap 'evaluate' @{ expression = 'Line'; context = 'watch' }
                Assert-True ($null -ne $watchRunning -and -not $watchRunning.success -and $watchRunning.message -match 'pause') 'nik dap refuses watch evaluation while the program runs'
                $replInput = Invoke-DapRequest $dap 'evaluate' @{ expression = 'Ada'; context = 'repl' }
                Assert-True ($null -ne $replInput -and $replInput.success) 'nik dap passes a debug console line to the running program as input'
            }
            $exited = Wait-DapEvent $dap 'exited'
            Assert-True ($null -ne $exited -and $exited.body.exitCode -eq 0) 'nik dap reports the exit code of the program (exited 0)'
            Assert-True ($null -ne (Wait-DapEvent $dap 'terminated')) 'nik dap ends the session with terminated'
            $out = $dap.Output.ToString()
            if ($dapHasOutput) {
                Assert-True ($out -match 'Args: \[' + $dapMode + '\] \[two words\]') "nik dap passes program arguments with spaces (output: $($out.Trim()))"
            }
            if ($dapCanInput) {
                Assert-True ($out -match 'Got: Ada') 'the program read the line typed into the debug console'
            }
            $disc = Invoke-DapRequest $dap 'disconnect'
            Assert-True ($null -ne $disc -and $disc.success) 'nik dap answers disconnect'
        } finally {
            $dapExit = Stop-DapSession $dap
        }
        Assert-True ($dapExit -eq 0) "nik dap exits with code 0 after disconnect (got $dapExit)"

        # Session 2: running without debugging ignores breakpoints and never stops
        $dap = Start-DapSession -NikHomeDir $CandidateLspHome -ProjectPath $DapAppDir
        try {
            [void](Invoke-DapRequest $dap 'initialize' @{ adapterID = 'nik'; linesStartAt1 = $true; columnsStartAt1 = $true })
            $launchSeq = Send-DapRequest $dap 'launch' @{ cwd = $DapAppDir; noDebug = $true; stopOnEntry = $true; args = @('plain') }
            [void](Wait-DapEvent $dap 'initialized')
            $bps = Invoke-DapRequest $dap 'setBreakpoints' @{ source = @{ path = $DapAppPas }; breakpoints = @(@{ line = $dapLine['loop'] }) }
            Assert-True (-not $bps.body.breakpoints[0].verified -and $bps.body.breakpoints[0].message -match 'without debugging') 'nik dap marks breakpoints as ignored when running without debugging'
            [void](Invoke-DapRequest $dap 'setExceptionBreakpoints' @{ filters = @('raised') })
            [void](Invoke-DapRequest $dap 'configurationDone')
            [void](Wait-DapMessage $dap { param($m) $m.type -eq 'response' -and $m.request_seq -eq $launchSeq })
            $exited = Wait-DapEvent $dap 'exited'
            $stoppedNoDebug = @($dap.Queue | Where-Object { $_.type -eq 'event' -and $_.event -eq 'stopped' })
            Assert-True ($null -ne $exited -and $exited.body.exitCode -eq 0 -and $stoppedNoDebug.Count -eq 0 -and ((-not $dapHasOutput) -or $dap.Output.ToString() -match 'Total: 55')) 'nik dap runs the program to the end without stopping when noDebug is set'
            [void](Wait-DapEvent $dap 'terminated')
            [void](Invoke-DapRequest $dap 'disconnect')
        } finally {
            $dapExit = Stop-DapSession $dap
        }
        Assert-True ($dapExit -eq 0) "nik dap exits with code 0 after a noDebug session (got $dapExit)"

        # Session 3: a conditional breakpoint, the whole call stack and a function result
        $dap = Start-DapSession -NikHomeDir $CandidateLspHome -ProjectPath $DapAppDir
        try {
            [void](Invoke-DapRequest $dap 'initialize' @{ adapterID = 'nik'; linesStartAt1 = $true; columnsStartAt1 = $true })
            $launchSeq = Send-DapRequest $dap 'launch' @{ cwd = $DapAppDir; args = @('plain') }
            [void](Wait-DapEvent $dap 'initialized')
            [void](Invoke-DapRequest $dap 'setBreakpoints' @{ source = @{ path = $DapAppPas }; breakpoints = @(
                @{ line = $dapLine['loop']; condition = 'I = 7' },
                @{ line = $dapLine['twice'] }) })
            [void](Invoke-DapRequest $dap 'setExceptionBreakpoints' @{ filters = @() })
            [void](Invoke-DapRequest $dap 'configurationDone')
            [void](Wait-DapMessage $dap { param($m) $m.type -eq 'response' -and $m.request_seq -eq $launchSeq })
            [void](Wait-DapEvent $dap 'stopped')
            $stop = Get-DapStop $dap
            $evalI = Invoke-DapRequest $dap 'evaluate' @{ expression = 'I'; frameId = $stop.Frame.id; context = 'watch' }
            Assert-True ($stop.Frame.line -eq $dapLine['loop'] -and $evalI.success -and $evalI.body.result -eq '7') "nik dap stops at a conditional breakpoint only when the condition holds (I = $($evalI.body.result))"
            [void](Invoke-DapRequest $dap 'continue' @{ threadId = $stop.ThreadId })
            [void](Wait-DapEvent $dap 'stopped')
            $stop = Get-DapStop $dap
            Assert-True ($stop.Frame.line -eq $dapLine['twice']) "nik dap runs past the conditional breakpoint to the next one (line $($stop.Frame.line))"
            $fullStack = Invoke-DapRequest $dap 'stackTrace' @{ threadId = $stop.ThreadId; startFrame = 0; levels = 0 }
            $frameCount = @($fullStack.body.stackFrames).Count
            Assert-True ($frameCount -ge 2 -and $frameCount -eq $fullStack.body.totalFrames) "nik dap returns the whole call stack for levels 0 ($frameCount of $($fullStack.body.totalFrames) frames)"
            $localNames = @($stop.Locals | ForEach-Object { $_.name })
            $resultNames = @($localNames | Where-Object { $_ -match '^(\$result|result|twice)$' })
            Assert-True ($resultNames.Count -eq 1 -and $resultNames[0] -match '^result$' -and ($localNames -contains 'N')) "nik dap shows a function result once, as Result (locals: $($localNames -join ', '))"
            [void](Invoke-DapRequest $dap 'continue' @{ threadId = $stop.ThreadId })
            $exited = Wait-DapEvent $dap 'exited'
            Assert-True ($null -ne $exited -and $exited.body.exitCode -eq 0 -and ((-not $dapHasOutput) -or $dap.Output.ToString() -match 'Twice: 42')) 'nik dap runs the program to the end after the last breakpoint'
            [void](Wait-DapEvent $dap 'terminated')
            [void](Invoke-DapRequest $dap 'disconnect')
        } finally {
            $dapExit = Stop-DapSession $dap
        }
        Assert-True ($dapExit -eq 0) "nik dap exits with code 0 after the conditional breakpoint session (got $dapExit)"

        # Session 4: a program file the debugger cannot load ends the session instead of hanging
        $DapBogusExe = Join-Path $DapAppDir 'not-a-program.exe'
        'this is not an executable' | Set-Content -Path $DapBogusExe -Encoding UTF8
        $dap = Start-DapSession -NikHomeDir $CandidateLspHome -ProjectPath $DapAppDir
        try {
            [void](Invoke-DapRequest $dap 'initialize' @{ adapterID = 'nik'; linesStartAt1 = $true; columnsStartAt1 = $true })
            $launchSeq = Send-DapRequest $dap 'launch' @{ cwd = $DapAppDir; program = $DapBogusExe }
            [void](Wait-DapEvent $dap 'initialized' 10000)
            [void](Invoke-DapRequest $dap 'configurationDone')
            $launch = Wait-DapMessage $dap { param($m) $m.type -eq 'response' -and $m.request_seq -eq $launchSeq }
            $bogusEnd = if ($null -ne $launch -and $launch.success) { Wait-DapEvent $dap 'terminated' 20000 } else { $launch }
            Assert-True ($null -ne $bogusEnd) 'nik dap ends the session when the program cannot be started (launch error or terminated)'
            [void](Invoke-DapRequest $dap 'disconnect')
        } finally {
            $dapExit = Stop-DapSession $dap
        }
        Assert-True ($dapExit -eq 0) "nik dap exits with code 0 after a failed start (got $dapExit)"

        # Session 5: Pascal values (records, arrays, sets, pointers, floats) and a raised exception
        $DapTypesDir = Join-Path $WorkDir 'dap-types'
        New-Item -ItemType Directory -Force -Path (Join-Path $DapTypesDir 'src') | Out-Null
        @"
program:
  name: daptypes
  entry: src/daptypes.pas
  toolchain:
    fpc: $CandidateLspFpcVersion
  build:
    unitPaths: [src]
"@ | Set-Content -Path (Join-Path $DapTypesDir 'nik.yaml') -Encoding UTF8
        $DapTypesPas = Join-Path $DapTypesDir 'src/daptypes.pas'
        @"
program daptypes;
{`$mode objfpc}{`$H+}
uses
  SysUtils;

type
  TColor = (cRed, cGreen, cBlue);
  TColors = set of TColor;
  TPoint3 = record
    X, Y, Z: Integer;
  end;
  PPoint3 = ^TPoint3;
  EProbe = class(Exception);

procedure Inspect;
var
  Tags: array[1..3] of string;
  Pt: TPoint3;
  PPt: PPoint3;
  Colors: TColors;
  Big: array of Integer;
  Ratio: Double;
  I: Integer;
begin
  Tags[1] := 'a'; Tags[2] := 'b'; Tags[3] := 'c';
  Pt.X := 1; Pt.Y := 2; Pt.Z := 3;
  PPt := @Pt;
  Colors := [cRed, cBlue];
  SetLength(Big, 300);
  for I := 0 to High(Big) do
    Big[I] := I * 2;
  Ratio := 1.5;
  WriteLn('inspect ', Tags[2], Pt.Z, Length(Big), Ratio:0:1, PPt^.X); // @inspect
end;

procedure Fail;
begin
  raise EProbe.Create('probe failure'); // @raise
end;

begin
  Inspect;
  try
    Fail;
  except
    on E: EProbe do
      WriteLn('caught ', E.Message);
  end;
end.
"@ | Set-Content -Path $DapTypesPas -Encoding UTF8
        $typesSrcLines = Get-Content -Path $DapTypesPas
        $typesLine = @{}
        for ($i = 0; $i -lt $typesSrcLines.Count; $i++) {
            if ($typesSrcLines[$i] -match '// @(\w+)') { $typesLine[$Matches[1]] = $i + 1 }
        }
        Invoke-Nik -NikHome $CandidateLspHome -Arguments @('build', '--manifest', (Join-Path $DapTypesDir 'nik.yaml')) | Out-Null

        $dap = Start-DapSession -NikHomeDir $CandidateLspHome -ProjectPath $DapTypesDir
        try {
            $init = Invoke-DapRequest $dap 'initialize' @{ adapterID = 'nik'; linesStartAt1 = $true; columnsStartAt1 = $true }
            Assert-True ($init.body.supportsExceptionInfoRequest) 'nik dap announces the exceptionInfo request'
            $launchSeq = Send-DapRequest $dap 'launch' @{ cwd = $DapTypesDir }
            [void](Wait-DapEvent $dap 'initialized')
            [void](Invoke-DapRequest $dap 'setBreakpoints' @{ source = @{ path = $DapTypesPas }; breakpoints = @(@{ line = $typesLine['inspect'] }) })
            [void](Invoke-DapRequest $dap 'setExceptionBreakpoints' @{ filters = @('raised') })
            [void](Invoke-DapRequest $dap 'configurationDone')
            [void](Wait-DapMessage $dap { param($m) $m.type -eq 'response' -and $m.request_seq -eq $launchSeq })
            [void](Wait-DapEvent $dap 'stopped')
            $stop = Get-DapStop $dap
            $byName = @{}
            foreach ($v in $stop.Locals) { $byName[$v.name.ToUpperInvariant()] = $v }
            Assert-True ($byName['TAGS'].value -eq "('a', 'b', 'c') [len=3]") "nik dap shows every string of a static array as a string (TAGS = $($byName['TAGS'].value))"
            $tag2 = Get-DapChild $dap $byName['TAGS'] '[2]'
            Assert-True ($null -ne $tag2 -and $tag2.value -eq "'b'" -and [int]$tag2.variablesReference -eq 0) "nik dap shows a later string element as a plain string (TAGS[2] = $($tag2.value))"
            Assert-True ($byName['RATIO'].value -eq '1.5') "nik dap shows floats in Pascal notation whatever the locale (RATIO = $($byName['RATIO'].value))"
            Assert-True ($byName['COLORS'].value -eq '[CRED, CBLUE]') "nik dap shows sets by their members (COLORS = $($byName['COLORS'].value))"
            $ptY = Get-DapChild $dap $byName['PT'] 'Y'
            Assert-True ($null -ne $ptY -and $ptY.value -eq '2') 'nik dap expands record fields (PT.Y = 2)'
            $deref = Get-DapChild $dap $byName['PPT'] '^'
            Assert-True ($null -ne $deref -and $deref.value -match 'Z = 3') "nik dap expands a typed pointer to its target (PPT^ = $($deref.value))"
            Assert-True ([int]$byName['BIG'].indexedVariables -eq 300) "nik dap announces the elements of a large dynamic array for paging (indexedVariables = $($byName['BIG'].indexedVariables))"
            $page = Invoke-DapRequest $dap 'variables' @{ variablesReference = [int]$byName['BIG'].variablesReference; start = 100; count = 3 }
            $pageItems = @($page.body.variables)
            Assert-True ($pageItems.Count -eq 3 -and $pageItems[0].name -eq '[100]' -and $pageItems[0].value -eq '200') "nik dap returns a page of array elements ($(($pageItems | ForEach-Object { "$($_.name)=$($_.value)" }) -join ', '))"
            $evalSet = Invoke-DapRequest $dap 'evaluate' @{ expression = 'cBlue in Colors'; frameId = $stop.Frame.id; context = 'watch' }
            Assert-True ($evalSet.success -and $evalSet.body.result -eq 'True') "nik dap evaluates set membership (cBlue in Colors = $($evalSet.body.result))"
            $noInfo = Invoke-DapRequest $dap 'exceptionInfo' @{ threadId = $stop.ThreadId }
            Assert-True (-not $noInfo.success) 'nik dap refuses exceptionInfo when the program did not stop at an exception'

            [void](Invoke-DapRequest $dap 'continue' @{ threadId = $stop.ThreadId })
            $excStop = Wait-DapEvent $dap 'stopped'
            Assert-True ($null -ne $excStop -and $excStop.body.reason -eq 'exception' -and $excStop.body.text -match 'EProbe') "nik dap stops at a raised exception with the raised filter ($($excStop.body.reason): $($excStop.body.text))"
            $excThreads = Invoke-DapRequest $dap 'threads'
            $excTid = $excThreads.body.threads[0].id
            $info = Invoke-DapRequest $dap 'exceptionInfo' @{ threadId = $excTid }
            # The LLDB backend (macOS) reads the message at an offset that does not fit Free Pascal 3.3.1: no message there,
            # and an empty description is left out of the response.
            $dapMsg = if ($null -ne $info -and $info.body -and $info.body.PSObject.Properties['description']) { [string]$info.body.description } else { '' }
            $dapMsgOk = $dapMsg -eq 'probe failure' -or ($HostOs -eq 'darwin' -and $dapMsg -eq '')
            Assert-True ($info.success -and $info.body.exceptionId -eq 'EProbe' -and $dapMsgOk) "nik dap describes the exception (exceptionInfo: $($info.body.exceptionId) / $dapMsg)"
            $excStack = Invoke-DapRequest $dap 'stackTrace' @{ threadId = $excTid; startFrame = 0; levels = 20 }
            $raiseFrame = @($excStack.body.stackFrames | Where-Object { $_.PSObject.Properties['source'] -and $_.line -eq $typesLine['raise'] })
            Assert-True ($raiseFrame.Count -ge 1) "nik dap shows the raising line in the call stack ($((@($excStack.body.stackFrames) | ForEach-Object { "$($_.name):$($_.line)" }) -join ' | '))"
            [void](Invoke-DapRequest $dap 'continue' @{ threadId = $excTid })
            $exited = Wait-DapEvent $dap 'exited'
            Assert-True ($null -ne $exited -and $exited.body.exitCode -eq 0 -and ((-not $dapHasOutput) -or $dap.Output.ToString() -match 'caught probe failure')) 'the program handles the exception after nik dap continues'
            [void](Wait-DapEvent $dap 'terminated')
            [void](Invoke-DapRequest $dap 'disconnect')
        } finally {
            $dapExit = Stop-DapSession $dap
        }
        Assert-True ($dapExit -eq 0) "nik dap exits with code 0 after the Pascal values session (got $dapExit)"

        # Session 6: debugging one test of the test runner that nik test --no-run built
        $DapTestDir = Join-Path $WorkDir 'dap-test'
        New-Item -ItemType Directory -Force -Path (Join-Path $DapTestDir 'src') | Out-Null
        @"
program:
  name: daptest
  entry: src/daptest.pas
  toolchain:
    fpc: $CandidateLspFpcVersion
  build:
    unitPaths: [src]
"@ | Set-Content -Path (Join-Path $DapTestDir 'nik.yaml') -Encoding UTF8
        @"
program daptest;
{`$mode objfpc}{`$H+}
uses Calc;
begin
  WriteLn(Twice(2));
end.
"@ | Set-Content -Path (Join-Path $DapTestDir 'src/daptest.pas') -Encoding UTF8
        @"
unit Calc;
{`$mode objfpc}{`$H+}
interface
function Twice(N: Integer): Integer;
implementation
function Twice(N: Integer): Integer;
begin
  Result := N * 2;
end;
end.
"@ | Set-Content -Path (Join-Path $DapTestDir 'src/Calc.pas') -Encoding UTF8
        $DapTestPas = Join-Path $DapTestDir 'src/Calc.Test.pas'
        @"
unit Calc.Test;
{`$mode objfpc}{`$H+}
interface
uses fpcunit, testregistry, Calc;
type
  TCalcTests = class(TTestCase)
  published
    procedure DoublesTwo;
    procedure DoublesZero;
  end;
implementation
procedure TCalcTests.DoublesTwo;
var
  Got: Integer;
begin
  Got := Twice(2);
  AssertEquals(4, Got); // @selected
end;
procedure TCalcTests.DoublesZero;
begin
  AssertEquals(0, Twice(0)); // @other
end;
initialization
  RegisterTest(TCalcTests);
end.
"@ | Set-Content -Path $DapTestPas -Encoding UTF8
        $testSrcLines = Get-Content -Path $DapTestPas
        $testLine = @{}
        for ($i = 0; $i -lt $testSrcLines.Count; $i++) {
            if ($testSrcLines[$i] -match '// @(\w+)') { $testLine[$Matches[1]] = $i + 1 }
        }
        $runnerBuild = (Invoke-Nik -NikHome $CandidateLspHome -Arguments @('test', '--manifest', (Join-Path $DapTestDir 'nik.yaml'), '--no-run', '--json')).Output | ConvertFrom-Json
        $runnerExe = $runnerBuild.build.binaryPath
        Assert-True ($runnerExe -and (Test-Path -LiteralPath $runnerExe -PathType Leaf)) "nik test --no-run builds a test runner nik dap can start ($runnerExe)"
        $idsFile = Join-Path $DapTestDir 'debug-ids.txt'
        "calc.test.tcalctests.doublestwo" | Set-Content -Path $idsFile -Encoding ASCII

        $dap = Start-DapSession -NikHomeDir $CandidateLspHome -ProjectPath $DapTestDir
        try {
            [void](Invoke-DapRequest $dap 'initialize' @{ adapterID = 'nik'; linesStartAt1 = $true; columnsStartAt1 = $true })
            $launchSeq = Send-DapRequest $dap 'launch' @{ program = $runnerExe; cwd = $DapTestDir; args = @('--ids-file', $idsFile) }
            [void](Wait-DapEvent $dap 'initialized')
            [void](Invoke-DapRequest $dap 'setBreakpoints' @{ source = @{ path = $DapTestPas }; breakpoints = @(@{ line = $testLine['selected'] }, @{ line = $testLine['other'] }) })
            [void](Invoke-DapRequest $dap 'setExceptionBreakpoints' @{ filters = @() })
            [void](Invoke-DapRequest $dap 'configurationDone')
            [void](Wait-DapMessage $dap { param($m) $m.type -eq 'response' -and $m.request_seq -eq $launchSeq })
            [void](Wait-DapEvent $dap 'stopped')
            $stop = Get-DapStop $dap
            $got = @($stop.Locals | Where-Object { $_.name -match '^got$' })[0]
            Assert-True ($stop.Frame.line -eq $testLine['selected'] -and $null -ne $got -and $got.value -eq '4') "nik dap stops inside the selected test of the test runner (line $($stop.Frame.line), GOT = $($got.value))"
            [void](Invoke-DapRequest $dap 'continue' @{ threadId = $stop.ThreadId })
            $exited = Wait-DapEvent $dap 'exited'
            $stoppedOther = @($dap.Queue | Where-Object { $_.type -eq 'event' -and $_.event -eq 'stopped' })
            $runnerOut = $dap.Output.ToString()
            Assert-True ($null -ne $exited -and $exited.body.exitCode -eq 0 -and $stoppedOther.Count -eq 0) 'the test runner runs only the selected test under nik dap and ends with exit code 0'
            if ($dapHasOutput) {
                Assert-True ($runnerOut -match '@@nik-test \{"event":"pass","unit":"Calc.Test","class":"TCalcTests","method":"DoublesTwo"' -and $runnerOut -notmatch 'DoublesZero') 'the runner reports the debugged test with @@nik-test lines in the debug output'
            }
            [void](Wait-DapEvent $dap 'terminated')
            [void](Invoke-DapRequest $dap 'disconnect')
        } finally {
            $dapExit = Stop-DapSession $dap
        }
        Assert-True ($dapExit -eq 0) "nik dap exits with code 0 after debugging a test (got $dapExit)"
    } else {
        Write-Host " [SKIP] nik dap end-to-end sessions need a real Free Pascal SDK" -ForegroundColor Yellow
    }

    # -------------------------------------------------------------------------
    # build.ps1 defaults
    # -------------------------------------------------------------------------
    Write-Host "`n==> Testing build.ps1 defaults (release staging directory)..." -ForegroundColor Cyan

    $buildPs1Ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $CliRoot 'build.ps1'), [ref]$null, [ref]$null)
    $outDirParam = @($buildPs1Ast.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'OutDir' })[0]
    Assert-True ($null -ne $outDirParam -and $outDirParam.DefaultValue.Value -eq '.out') 'build.ps1 stages ZIP, release-notes.md and manifest.json in .out/ by default (separate from .nik/bin/)'

    # CI builds with the checked-in nik.lock, runs nik test --locked, and checks the oldest supported compiler
    # (AGENTS.md: Free Pascal 3.2.2 and 3.3.1).
    $crossTargetsParam = @($buildPs1Ast.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'CrossTargets' })[0]
    Assert-True ($null -ne $crossTargetsParam) 'build.ps1 accepts -CrossTargets for cross-compiling additional CLI binaries'
    $stageFn = $buildPs1Ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-NikBuildStage' }, $true)
    $stageStrings = @(if ($null -ne $stageFn) { $stageFn.FindAll({ param($n) $n -is [System.Management.Automation.Language.StringConstantExpressionAst] }, $true) | ForEach-Object { $_.Value } })
    Assert-True ($stageStrings -contains 'build' -and $stageStrings -contains '--locked' -and $stageStrings -contains '--target') 'build.ps1 compiles the CLI with nik build --locked and supports --target'
    $unitTestCmd = @($buildPs1Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and (@($n.CommandElements | ForEach-Object { $_.Extent.Text }) -contains 'test') }, $true))
    Assert-True ($unitTestCmd.Count -eq 1 -and (@($unitTestCmd[0].CommandElements | ForEach-Object { $_.Extent.Text }) -contains '--locked')) 'build.ps1 runs nik test --locked'
    $buildPs1Text = Get-Content -Path (Join-Path $CliRoot 'build.ps1') -Raw
    Assert-True ($buildPs1Text -notmatch '(nik\.protocol\.rpc(\.\w+)?|lsp-protocol)[\\/]test\.ps1') 'build.ps1 runs unit tests via nik test --locked without separate protocol test scripts'
    Assert-True ($buildPs1Text -match '\$ProductKey\s*=\s*["'']nikrun-cli["'']') 'build.ps1 uses nikrun-cli as ProductKey'
    $zipCall = @($buildPs1Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and (@($n.CommandElements | ForEach-Object { $_.Extent.Text }) -contains 'New-ZipArchive') }, $true))
    Assert-True ($zipCall.Count -eq 1 -and ($zipCall[0].Extent.Text -notmatch 'LicenseFile|LICENSE')) 'build.ps1 packages only the CLI binary in the ZIP without LICENSE'

    $buildActionText = Get-Content -Path ([System.IO.Path]::Combine($CliRoot, '.github', 'actions', 'build', 'action.yml')) -Raw
    $releaseYmlText  = Get-Content -Path ([System.IO.Path]::Combine($CliRoot, '.github', 'workflows', 'release.yml')) -Raw
    Assert-True ($buildActionText -match 'nikrun-cli-\$\(\$env:VERSION_TAG\)-\*\.zip' -and $buildActionText -match 'name:\s*nikrun-cli-') 'CI build action uses nikrun-cli-* artifact naming'
    Assert-True ($releaseYmlText -match 'pattern:\s*nikrun-cli-\*' -and $releaseYmlText -match 'nikrun-cli-\$\{VERSION_TAG\}-release-notes\.md') 'Release workflow downloads nikrun-cli-* artifacts and reads nikrun-cli-*-release-notes.md'

    $manifestStagingDir = Join-Path $WorkDir 'build-manifest-only'
    New-Item -ItemType Directory -Force -Path $manifestStagingDir | Out-Null
    try {
        $dummyZipName = 'nikrun-cli-v0.0.0-test-x86_64-win64.zip'
        [System.IO.File]::WriteAllBytes((Join-Path $manifestStagingDir $dummyZipName), [byte[]]@(80, 75, 5, 6, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
        $null = & (Join-Path $CliRoot 'build.ps1') -OutDir $manifestStagingDir -Version 'v0.0.0-test' -ManifestOnly -NikPath $NikExe
        Assert-True ($LASTEXITCODE -eq 0 -or $null -eq $LASTEXITCODE) 'build.ps1 -ManifestOnly completes cleanly'
        $stagingManifestPath = Join-Path $manifestStagingDir 'manifest.json'
        $stagingNotesPath = Join-Path $manifestStagingDir 'nikrun-cli-v0.0.0-test-release-notes.md'
        $stagingSchemaPath = Join-Path $manifestStagingDir 'nikrun-cli-v0.0.0-test-nik-yaml-schema.json'
        $stagingCliRefPath = Join-Path $manifestStagingDir 'nikrun-cli-v0.0.0-test-cli-reference.json'
        Assert-True ((Test-Path $stagingManifestPath) -and (Test-Path $stagingNotesPath) -and (Test-Path $stagingSchemaPath) -and (Test-Path $stagingCliRefPath)) 'build.ps1 -ManifestOnly writes manifest.json, release-notes.md, nik-yaml-schema.json, and cli-reference.json into -OutDir'
        $stagingManifest = Get-Content -Path $stagingManifestPath -Raw | ConvertFrom-Json
        Assert-True (
            ($null -ne $stagingManifest.PSObject.Properties['nikrun-cli']) -and
            ($null -eq $stagingManifest.PSObject.Properties['nik']) -and
            ($stagingManifest.'nikrun-cli'.downloads.'x86_64-win64'.url -eq $dummyZipName) -and
            ($stagingManifest.'nikrun-cli'.specs.'release-notes' -eq 'nikrun-cli-v0.0.0-test-release-notes.md') -and
            ($stagingManifest.'nikrun-cli'.specs.'nik-yaml-schema' -eq 'nikrun-cli-v0.0.0-test-nik-yaml-schema.json') -and
            ($stagingManifest.'nikrun-cli'.specs.'cli-reference' -eq 'nikrun-cli-v0.0.0-test-cli-reference.json')
        ) 'build.ps1 -ManifestOnly writes nikrun-cli product key, download entry, release-notes, nik-yaml-schema, and cli-reference specs'
    } finally {
        Remove-Item -Path $manifestStagingDir -Recurse -Force -ErrorAction SilentlyContinue
    }

    $buildYmlText = Get-Content -Path ([System.IO.Path]::Combine($CliRoot, '.github', 'workflows', 'build.yml')) -Raw
    Assert-True ($buildYmlText -match "(?m)^\s+two-stage:\s*'false'\s*$") 'CI builds in single stage for fast feedback'
    Assert-True ($releaseYmlText -match "(?m)^\s+two-stage:\s*'true'\s*$") 'Release workflow builds in two stages'
    Assert-True ($releaseYmlText -match '(?m)^\s+submodules:\s*recursive\s*$' -and $releaseYmlText -notmatch 'Initialize build-lib Submodule') 'Release publish job checks out submodules recursively via actions/checkout'
    Assert-True ($buildYmlText -notmatch 'macos-15-intel' -and $releaseYmlText -notmatch 'macos-15-intel') 'Workflows no longer depend on the slow macos-15-intel runner'
    Assert-True ($buildYmlText -match '(?m)^\s+cross_targets:\s*x86_64-darwin\s*$' -and $releaseYmlText -match '(?m)^\s+cross_targets:\s*x86_64-darwin\s*$') 'Workflows cross-compile x86_64-darwin on macos-latest'
    Assert-True ($buildYmlText -match '(?m)--profile fpc322\b') 'CI builds and tests the CLI with the fpc322 profile'

    $compatHome = Join-Path $WorkDir 'compat-profile-home'
    New-Item -ItemType Directory -Force -Path $compatHome | Out-Null
    # An empty NIKRUN_HOME and --offline stop before compiling; the error names the SDK version the profile selects.
    foreach ($compatRun in @(@('build', $CliRoot), @('test', $CliRoot))) {
        $compatRes = Invoke-Nik -NikHome $compatHome -Arguments @($compatRun[0], '-m', $compatRun[1], '--profile', 'fpc322', '--offline', '--json') -AllowFailure
        $compatJson = $compatRes.Output | ConvertFrom-Json
        Assert-True ($compatRes.ExitCode -ne 0 -and $compatJson.error -match "Compiler '3\.2\.2' not found") "nik $($compatRun[0]) --profile fpc322 selects Free Pascal 3.2.2 ($(Split-Path -Leaf $compatRun[1]))"
    }

    # -------------------------------------------------------------------------
    # Decentralized URL & Path Package Management (nik pkg, nik.lock, MVS, Archives & LSP)
    # -------------------------------------------------------------------------
    Write-Host "`n==> Testing decentralized URL & path package manager (nik pkg, nik.lock, MVS, archives & overrides)..." -ForegroundColor Cyan

    $PkgTestHome = Join-Path $WorkDir 'pkg-nik-home'
    New-Item -ItemType Directory -Force -Path $PkgTestHome | Out-Null

    # 1. Pure-Pascal Git Smart HTTP pkt-line parser test via local HTTP server (zero git invocation)
    function Format-GitPktLine([string]$Payload) {
        $bytes = [System.Text.Encoding]::ASCII.GetBytes($Payload)
        $total = $bytes.Length + 4
        $hex = $total.ToString('x4')
        return ($hex + $Payload)
    }

    $SmartGitDir = Join-Path $ServerDir 'smart-demo.git\info'
    New-Item -ItemType Directory -Force -Path $SmartGitDir | Out-Null
    $shaHead = '1111111111111111111111111111111111111111'
    $shaTagObj = '2222222222222222222222222222222222222222'
    $shaV100 = '3333333333333333333333333333333333333333'
    $shaV120 = '4444444444444444444444444444444444444444'
    $pktBody = (Format-GitPktLine "# service=git-upload-pack`n") +
               '0000' +
               (Format-GitPktLine "$shaHead HEAD`0multi_ack symref=HEAD:refs/heads/main agent=git/2.45`n") +
               (Format-GitPktLine "$shaHead refs/heads/main`n") +
               (Format-GitPktLine "$shaTagObj refs/tags/v1.0.0`n") +
               (Format-GitPktLine "$shaV100 refs/tags/v1.0.0^{}`n") +
               (Format-GitPktLine "$shaV120 refs/tags/v1.2.0`n") +
               '0000'
    [System.IO.File]::WriteAllBytes((Join-Path $SmartGitDir 'refs'), [System.Text.Encoding]::ASCII.GetBytes($pktBody))

    $smartInfoJson = (Invoke-Nik -NikHome $PkgTestHome -Arguments @('pkg', 'info', "http://127.0.0.1:$Port/smart-demo", '--json')).Output | ConvertFrom-Json
    Assert-True ($smartInfoJson.success -eq $true -and $smartInfoJson.defaultBranch -eq 'main' -and $smartInfoJson.headCommit -eq $shaHead) 'nik pkg info parses Git Smart HTTP pkt-line symref and HEAD without git CLI'
    Assert-True ($smartInfoJson.latestVersion -eq '1.2.0' -and @($smartInfoJson.tags).Count -eq 2) 'nik pkg info extracts sorted SemVer tags from Smart HTTP'
    $v100Entry = @($smartInfoJson.tags | Where-Object { $_.version -eq '1.0.0' })[0]
    Assert-True ($v100Entry.rev -eq $shaV100) 'nik pkg info peels annotated tag ^{} to underlying commit SHA'

    # 2. Manifest prefix & validation error checks (ambiguous bare strings, relative file://, moving @main branch)
    $BadDepDir = Join-Path $WorkDir 'bad-dep-manifests'
    New-Item -ItemType Directory -Force -Path $BadDepDir | Out-Null

    @"
package:
  name: bad-ambiguous
  toolchain:
    fpc: 3.2.2
  dependencies:
    ambiguous-pkg: github.com/owner/repo@^1.0.0
"@ | Set-Content -Path (Join-Path $BadDepDir 'ambiguous.yaml') -Encoding UTF8
    $ambigRes = Invoke-Nik -NikHome $PkgTestHome -Arguments @('pkg', 'fetch', '-m', (Join-Path $BadDepDir 'ambiguous.yaml')) -AllowFailure
    Assert-True ($ambigRes.ExitCode -ne 0 -and $ambigRes.Output -match 'Ambiguous dependency') 'Manifest parser rejects unprefixed dependency value without https:// or ./ / ../'

    @"
package:
  name: bad-branch
  toolchain:
    fpc: 3.2.2
  dependencies:
    moving-branch: https://github.com/owner/repo@main
"@ | Set-Content -Path (Join-Path $BadDepDir 'branch.yaml') -Encoding UTF8
    $branchRes = Invoke-Nik -NikHome $PkgTestHome -Arguments @('pkg', 'fetch', '-m', (Join-Path $BadDepDir 'branch.yaml')) -AllowFailure
    # Branches are valid specifiers (pinned by nik.lock); the fetch only fails later because the repository does not exist.
    Assert-True ($branchRes.ExitCode -ne 0 -and $branchRes.Output -notmatch 'Invalid version or commit specifier' -and $branchRes.Output -match 'Failed to query Git repository') 'Manifest parser accepts a branch name (@main) in nik.yaml'

    @"
package:
  name: bad-relfile
  toolchain:
    fpc: 3.2.2
  dependencies:
    rel-file: file://../some-lib
"@ | Set-Content -Path (Join-Path $BadDepDir 'relfile.yaml') -Encoding UTF8
    $relFileRes = Invoke-Nik -NikHome $PkgTestHome -Arguments @('pkg', 'fetch', '-m', (Join-Path $BadDepDir 'relfile.yaml')) -AllowFailure
    Assert-True ($relFileRes.ExitCode -ne 0 -and $relFileRes.Output -match 'Relative file:// URLs') 'Manifest parser rejects malformed relative file://../ URLs'

    # 3. Full Git + Local/Remote Archive + MVS + Lockfile + Build + LSP E2E Suite
    $GitExeCheck = Get-Command git -ErrorAction SilentlyContinue
    if ($CandidateLspHome -and $GitExeCheck) {
        # Share installed Free Pascal SDK directory into isolated $PkgTestHome without touching user ~/.nikrun/cache/pkg
        $srcSdks = Join-Path $CandidateLspHome 'sdk'
        $dstSdks = Join-Path $PkgTestHome 'sdk'
        if ($IsWin) {
            New-Item -ItemType Junction -Path $dstSdks -Target $srcSdks | Out-Null
        } else {
            New-Item -ItemType SymbolicLink -Path $dstSdks -Target $srcSdks | Out-Null
        }

        function Invoke-GitRepo([string]$Dir, [string[]]$GitArgs) {
            $prev = $ErrorActionPreference
            $ErrorActionPreference = 'Continue'
            & git -C $Dir -c user.name="NikTest" -c user.email="test@nikrun.dev" -c commit.gpgsign=false -c tag.gpgSign=false @GitArgs 2>&1 | Out-Null
            $ec = $LASTEXITCODE
            $ErrorActionPreference = $prev
            if ($ec -ne 0) {
                throw "git $($GitArgs -join ' ') failed in $Dir with exit code $ec"
            }
        }

        function ConvertTo-RepoFileUrl([string]$Dir) {
            $norm = ([System.IO.Path]::GetFullPath($Dir)).Replace('\', '/')
            if ($norm -match '^([A-Za-z]):(.*)$') {
                return "file:///$($Matches[1].ToLowerInvariant()):$($Matches[2])"
            }
            return "file://$norm"
        }

        $ReposRoot = Join-Path $WorkDir 'git-fixtures'
        New-Item -ItemType Directory -Force -Path $ReposRoot | Out-Null

        # Fixture Repo A: shared-core with SemVer tags v1.1.0, v1.2.0, v1.2.1, v2.0.0 (tests MVS + nik pkg update + conflict)
        $SharedRepo = Join-Path $ReposRoot 'shared-core'
        New-Item -ItemType Directory -Force -Path (Join-Path $SharedRepo 'src') | Out-Null
        Invoke-GitRepo $SharedRepo @('init', '-b', 'main')

        foreach ($ver in @('1.1.0', '1.2.0', '1.2.1', '2.0.0')) {
            @"
package:
  name: shared-core
  version: $ver
  toolchain:
    fpc: $CandidateLspFpcVersion
  build:
    unitPaths: [src]
"@ | Set-Content -Path (Join-Path $SharedRepo 'nik.yaml') -Encoding UTF8

            @"
unit SharedCoreUnit;
{`$mode objfpc}{`$H+}
interface
/// Returns active shared-core version tag.
function GetSharedVer: string;
implementation
function GetSharedVer: string;
begin
  Result := '$ver';
end;
end.
"@ | Set-Content -Path (Join-Path $SharedRepo 'src\SharedCoreUnit.pas') -Encoding UTF8

            Invoke-GitRepo $SharedRepo @('add', '.')
            Invoke-GitRepo $SharedRepo @('commit', '-m', "Release $ver")
            if ($ver -eq '1.2.0') {
                # Annotated tag test
                Invoke-GitRepo $SharedRepo @('tag', '-a', "v$ver", '-m', "Annotated v$ver")
            } else {
                Invoke-GitRepo $SharedRepo @('tag', "v$ver")
            }
        }
        $SharedUrl = ConvertTo-RepoFileUrl $SharedRepo

        # Fixture Repo B: mid-kit v1.0.0 (transitively requires shared-core@^1.2.0 + monorepo subpath 'sub-pkg')
        $MonoRepo = Join-Path $ReposRoot 'mono-suite'
        New-Item -ItemType Directory -Force -Path (Join-Path $MonoRepo 'packages\sub-pkg\src') | Out-Null
        Invoke-GitRepo $MonoRepo @('init', '-b', 'main')
        @"
package:
  name: sub-pkg
  version: 0.3.0
  build:
    unitPaths: [src]
"@ | Set-Content -Path (Join-Path $MonoRepo 'packages\sub-pkg\nik.yaml') -Encoding UTF8
        @"
unit MonoSubUnit;
{`$mode objfpc}{`$H+}
interface
function GetMonoTag: string;
implementation
function GetMonoTag: string;
begin
  Result := 'MONO_SUB';
end;
end.
"@ | Set-Content -Path (Join-Path $MonoRepo 'packages\sub-pkg\src\MonoSubUnit.pas') -Encoding UTF8
        Invoke-GitRepo $MonoRepo @('add', '.')
        Invoke-GitRepo $MonoRepo @('commit', '-m', 'Initial monorepo')
        Invoke-GitRepo $MonoRepo @('tag', 'v0.3.0')
        $MonoUrl = ConvertTo-RepoFileUrl $MonoRepo

        $MidRepo = Join-Path $ReposRoot 'mid-kit'
        New-Item -ItemType Directory -Force -Path (Join-Path $MidRepo 'src') | Out-Null
        Invoke-GitRepo $MidRepo @('init', '-b', 'main')
        @"
package:
  name: mid-kit
  version: 1.0.0
  toolchain:
    fpc: $CandidateLspFpcVersion
  build:
    unitPaths: [src]
  dependencies:
    shared-core: $SharedUrl@^1.2.0
    mono-sub:
      url: $MonoUrl
      version: ^0.3.0
      subpath: packages/sub-pkg
"@ | Set-Content -Path (Join-Path $MidRepo 'nik.yaml') -Encoding UTF8
        @"
unit MidKitUnit;
{`$mode objfpc}{`$H+}
interface
uses SharedCoreUnit, MonoSubUnit;
function GetMidSummary: string;
implementation
function GetMidSummary: string;
begin
  Result := 'MID(' + GetSharedVer + ',' + GetMonoTag + ')';
end;
end.
"@ | Set-Content -Path (Join-Path $MidRepo 'src\MidKitUnit.pas') -Encoding UTF8
        Invoke-GitRepo $MidRepo @('add', '.')
        Invoke-GitRepo $MidRepo @('commit', '-m', 'Release 1.0.0')
        Invoke-GitRepo $MidRepo @('tag', 'v1.0.0')
        $MidUrl = ConvertTo-RepoFileUrl $MidRepo

        # Fixture Repo C: tagless legacy Pascal repo without nik.yaml (pinned via short commit SHA + unitPaths: [Source])
        $LegacyRepo = Join-Path $ReposRoot 'legacy-pas'
        New-Item -ItemType Directory -Force -Path (Join-Path $LegacyRepo 'Source') | Out-Null
        Invoke-GitRepo $LegacyRepo @('init', '-b', 'main')
        @"
unit LegacyUnit;
{`$mode objfpc}{`$H+}
interface
function GetLegacyTag: string;
implementation
function GetLegacyTag: string;
begin
  Result := 'LEGACY_PIN';
end;
end.
"@ | Set-Content -Path (Join-Path $LegacyRepo 'Source\LegacyUnit.pas') -Encoding UTF8
        Invoke-GitRepo $LegacyRepo @('add', '.')
        Invoke-GitRepo $LegacyRepo @('commit', '-m', 'Untagged commit')
        $LegacyFullSha = (& git -C $LegacyRepo rev-parse HEAD).Trim().ToLowerInvariant()
        $LegacyShortSha = $LegacyFullSha.Substring(0, 8)
        $LegacyUrl = ConvertTo-RepoFileUrl $LegacyRepo

        # Verify nik pkg info on tagless repo suggests commit pin
        $legInfo = (Invoke-Nik -NikHome $PkgTestHome -Arguments @('pkg', 'info', $LegacyUrl, '--json')).Output | ConvertFrom-Json
        Assert-True ($legInfo.latestVersion -eq $null -and $legInfo.headCommit -eq $LegacyFullSha -and $legInfo.suggestedYaml -match "@$LegacyShortSha$") 'nik pkg info on tagless repo reports HEAD commit and commit-pinned YAML snippet'

        # Fixture D: Local .zip archive (./vendor/local-arch.zip) AND Remote HTTP .tar.gz archive (with outer wrapper folder!)
        $LocalArchStage = Join-Path $WorkDir 'stage-local-arch\local-arch-1.0.0'
        New-Item -ItemType Directory -Force -Path (Join-Path $LocalArchStage 'src') | Out-Null
        @"
package:
  name: local-arch
  version: 1.0.0
  toolchain:
    fpc: $CandidateLspFpcVersion
  build:
    unitPaths: [src]
"@ | Set-Content -Path (Join-Path $LocalArchStage 'nik.yaml') -Encoding UTF8
        @"
unit LocalArchUnit;
{`$mode objfpc}{`$H+}
interface
function GetLocalArchTag: string;
implementation
function GetLocalArchTag: string;
begin
  Result := 'LOCAL_ZIP';
end;
end.
"@ | Set-Content -Path (Join-Path $LocalArchStage 'src\LocalArchUnit.pas') -Encoding UTF8

        $RemoteArchStage = Join-Path $WorkDir 'stage-remote-arch\remote-arch-2.0.0'
        New-Item -ItemType Directory -Force -Path (Join-Path $RemoteArchStage 'src') | Out-Null
        @"
package:
  name: remote-arch
  version: 2.0.0
  toolchain:
    fpc: $CandidateLspFpcVersion
  build:
    unitPaths: [src]
"@ | Set-Content -Path (Join-Path $RemoteArchStage 'nik.yaml') -Encoding UTF8
        @"
unit RemoteArchUnit;
{`$mode objfpc}{`$H+}
interface
function GetRemoteArchTag: string;
implementation
function GetRemoteArchTag: string;
begin
  Result := 'HTTP_TARGZ';
end;
end.
"@ | Set-Content -Path (Join-Path $RemoteArchStage 'src\RemoteArchUnit.pas') -Encoding UTF8

        $RemoteTarGzPath = Join-Path $ServerDir 'remote-arch-2.0.0.tar.gz'
        $TarCmd = if ($IsWin -and (Test-Path 'C:\Windows\System32\tar.exe')) { 'C:\Windows\System32\tar.exe' } else { 'tar' }
        & $TarCmd -czf $RemoteTarGzPath -C (Join-Path $WorkDir 'stage-remote-arch') 'remote-arch-2.0.0'
        Assert-True (Test-Path $RemoteTarGzPath) 'Created .tar.gz package fixture with single wrapper root directory'

        # Local workspace directory sibling (compact ../local-sibling without fake URL!)
        $SiblingDir = Join-Path $WorkDir 'pkg-e2e\local-sibling'
        New-Item -ItemType Directory -Force -Path (Join-Path $SiblingDir 'src') | Out-Null
        @"
package:
  name: local-sibling
  version: 0.1.0
  toolchain:
    fpc: $CandidateLspFpcVersion
  build:
    unitPaths: [src]
"@ | Set-Content -Path (Join-Path $SiblingDir 'nik.yaml') -Encoding UTF8
        @"
unit LocalSiblingUnit;
{`$mode objfpc}{`$H+}
interface
function GetSiblingTag: string;
implementation
function GetSiblingTag: string;
begin
  Result := 'SIBLING_DIR';
end;
end.
"@ | Set-Content -Path (Join-Path $SiblingDir 'src\LocalSiblingUnit.pas') -Encoding UTF8

        # Create main E2E consumer app combining ALL dependency types + Diamond MVS (^1.1.0 + transitive ^1.2.0)
        $ConsumerDir = Join-Path $WorkDir 'pkg-e2e\consumer-app'
        New-Item -ItemType Directory -Force -Path (Join-Path $ConsumerDir 'src'), (Join-Path $ConsumerDir 'vendor') | Out-Null
        $LocalZipPath = Join-Path $ConsumerDir 'vendor\local-arch-1.0.0.zip'
        if ($IsWin -and (Test-Path 'C:\Windows\System32\tar.exe')) {
            & 'C:\Windows\System32\tar.exe' -a -cf $LocalZipPath -C (Join-Path $WorkDir 'stage-local-arch') 'local-arch-1.0.0'
        } else {
            Compress-Archive -Path $LocalArchStage -DestinationPath $LocalZipPath -Force
        }

        $ConsumerYamlPath = Join-Path $ConsumerDir 'nik.yaml'
        $BaseConsumerYaml = @"
program:
  name: consumer-app
  version: 0.1.0
  entry: src/main.pas
  toolchain:
    fpc: $CandidateLspFpcVersion
  build:
    unitPaths: [src]
  dependencies:
    local-sibling: ../local-sibling
    local-arch: ./vendor/local-arch-1.0.0.zip
    remote-arch: http://127.0.0.1:$Port/remote-arch-2.0.0.tar.gz
    shared-core: $SharedUrl@^1.1.0
    mid-kit: $MidUrl@^1.0.0
    legacy-pas:
      url: $LegacyUrl
      rev: $LegacyShortSha
      unitPaths: [Source]
"@
        $BaseConsumerYaml | Set-Content -Path $ConsumerYamlPath -Encoding UTF8

        $ConsumerMainPas = Join-Path $ConsumerDir 'src\main.pas'
        @"
program ConsumerMain;
{`$mode objfpc}{`$H+}
uses
  LocalSiblingUnit, LocalArchUnit, RemoteArchUnit, SharedCoreUnit, MidKitUnit, LegacyUnit;
begin
  WriteLn(GetSiblingTag + '|' + GetLocalArchTag + '|' + GetRemoteArchTag + '|' + GetSharedVer + '|' + GetMidSummary + '|' + GetLegacyTag);
end.
"@ | Set-Content -Path $ConsumerMainPas -Encoding UTF8

        # 3a. --locked before nik.lock exists must fail cleanly
        $failLocked = Invoke-Nik -NikHome $PkgTestHome -Arguments @('build', '-m', $ConsumerDir, '--locked') -AllowFailure
        Assert-True ($failLocked.ExitCode -ne 0 -and $failLocked.Output -match 'nik\.lock') 'nik build --locked fails cleanly before nik.lock is generated'

        # 3b. Automatic hydration on 'nik build': MVS must pick shared-core 1.2.0 (minimum satisfying ^1.1.0 AND mid-kit ^1.2.0, NOT 1.2.1!)
        $e2eBuild = (Invoke-Nik -NikHome $PkgTestHome -Arguments @('build', '-m', $ConsumerDir, '--json')).Output | ConvertFrom-Json
        Assert-True ($e2eBuild.success -eq $true -and (Test-Path (Join-Path $ConsumerDir 'nik.lock'))) 'nik build automatically fetches all Git/archive dependencies and writes nik.lock'
        $e2eRunOut = (& $e2eBuild.output.binaryPath).Trim()
        Assert-True ($e2eRunOut -eq 'SIBLING_DIR|LOCAL_ZIP|HTTP_TARGZ|1.2.0|MID(1.2.0,MONO_SUB)|LEGACY_PIN') "Compiled binary links local dir, local .zip, HTTP .tar.gz, MVS diamond Git (1.2.0), monorepo subpath & short-SHA legacy repo ($e2eRunOut)"

        # Verify immutable global package cache contains zero compiled .ppu/.o artifacts
        $pkgCacheFiles = @(Get-ChildItem -Path (Join-Path $PkgTestHome 'cache\pkg') -Recurse -File | Where-Object { $_.Extension -in @('.ppu', '.o') })
        Assert-True ($pkgCacheFiles.Count -eq 0) 'Global ~/.nikrun/cache/pkg stays strictly immutable with zero .ppu/.o artifacts'

        # 3c. nik build --locked & --offline succeed once cached and locked
        $lockedBuild = Invoke-Nik -NikHome $PkgTestHome -Arguments @('build', '-m', $ConsumerDir, '--locked', '--offline')
        Assert-True ($lockedBuild.ExitCode -eq 0) 'nik build --locked --offline succeeds with zero network/git calls'

        # 3c2. nik.lock pins the Free Pascal Compiler build of the build (toolchain section, one entry per target and FPC version)
        $ConsumerLockPath = Join-Path $ConsumerDir 'nik.lock'
        $usedSdkManifest = Get-Content -Raw -Path (Join-Path $e2eBuild.toolchain.installPath 'component.json') | ConvertFrom-Json
        $usedCommit = ([string]$usedSdkManifest.git.commit).ToLowerInvariant()
        $usedTriplet = [string]$e2eBuild.toolchain.hostTriplet
        $consumerLock = [System.IO.File]::ReadAllText($ConsumerLockPath)
        Assert-True ($consumerLock -match '(?m)^toolchain:' -and
            $consumerLock -match "(?m)^  - target: $([regex]::Escape($usedTriplet))\s*$" -and
            $consumerLock -match "(?m)^    fpc: $([regex]::Escape($CandidateLspFpcVersion))\s*$" -and
            $consumerLock -match "(?m)^    sdkId: $([regex]::Escape([string]$e2eBuild.toolchain.sdkId))\s*$" -and
            $consumerLock -match "(?m)^    gitCommit: $usedCommit\s*$") 'nik build pins the Free Pascal SDK it used in nik.lock (target, fpc, sdkId, gitCommit)'

        # 3c3. --locked refuses another SDK build than the pinned one; without --locked nik warns, pins the SDK it
        #      used and keeps the pins of other targets and FPC versions.
        $otherCommit = 'feedfacefeedfacefeedfacefeedfacefeedface'
        # A pin may only name a target nik supports: take one that is not the host
        $otherTarget = @('x86_64-darwin', 'aarch64-darwin', 'x86_64-linux') | Where-Object { $_ -ne $usedTriplet } | Select-Object -First 1
        $otherPins = "toolchain:`n  - target: $otherTarget`n    fpc: $CandidateLspFpcVersion`n    sdkId: nikrun-fpc-sdk-other-$otherTarget`n    gitCommit: $otherCommit`n" +
            "  - target: $usedTriplet`n    fpc: 9.9.9`n    sdkId: nikrun-fpc-sdk-9.9.9-other`n    gitCommit: $otherCommit`n"
        $tamperedConsumerLock = $consumerLock.Replace("gitCommit: $usedCommit", "gitCommit: $otherCommit").Replace("toolchain:`n", $otherPins)
        [System.IO.File]::WriteAllText($ConsumerLockPath, $tamperedConsumerLock)
        $pinMismatch = Invoke-Nik -NikHome $PkgTestHome -Arguments @('build', '-m', $ConsumerDir, '--locked', '--offline') -AllowFailure
        Assert-True ($pinMismatch.ExitCode -ne 0 -and $pinMismatch.Output -match 'to commit feedface' -and
            $pinMismatch.Output -match "is commit $($usedCommit.Substring(0, 8))" -and $pinMismatch.Output -match 'without --locked') 'nik build --locked fails when the installed SDK is not the build nik.lock pins, naming both commits'
        Assert-True ([System.IO.File]::ReadAllText($ConsumerLockPath) -eq $tamperedConsumerLock) 'A failed nik build --locked leaves nik.lock untouched'

        $pinWarnBuild = (Invoke-Nik -NikHome $PkgTestHome -Arguments @('build', '-m', $ConsumerDir, '--json')).Output | ConvertFrom-Json
        $pinWarnings = @($pinWarnBuild.warnings | ForEach-Object { [string]$_.message } | Where-Object { $_ -match 'nik\.lock pins Free Pascal Compiler' -and $_ -match 'feedface' })
        Assert-True ($pinWarnBuild.success -eq $true -and $pinWarnings.Count -eq 1) 'nik build without --locked warns when it uses another SDK build than nik.lock pins'
        $relockedConsumer = [System.IO.File]::ReadAllText($ConsumerLockPath)
        Assert-True ($relockedConsumer -match "(?m)^    gitCommit: $usedCommit\s*$" -and $relockedConsumer -match "(?m)^  - target: $([regex]::Escape($otherTarget))\s*$" -and
            $relockedConsumer -match '(?m)^    fpc: 9\.9\.9\s*$' -and ([regex]::Matches($relockedConsumer, "gitCommit: $otherCommit")).Count -eq 2) 'nik build pins the SDK it used and keeps the pins of other targets and FPC versions'
        $pinLockedAgain = Invoke-Nik -NikHome $PkgTestHome -Arguments @('build', '-m', $ConsumerDir, '--locked', '--offline')
        Assert-True ($pinLockedAgain.ExitCode -eq 0) 'nik build --locked accepts the SDK pin it wrote'

        # 3d. nik pkg list --json inspects direct and transitive graph
        $pkgList = (Invoke-Nik -NikHome $PkgTestHome -Arguments @('pkg', 'list', '-m', $ConsumerDir, '--offline', '--json')).Output | ConvertFrom-Json
        $sharedResolved = @($pkgList.packages | Where-Object { $_.name -eq 'shared-core' })[0]
        $monoResolved = @($pkgList.packages | Where-Object { $_.subpath -eq 'packages/sub-pkg' })[0]
        Assert-True ($sharedResolved.version -eq '1.2.0' -and $sharedResolved.integrity -match '^sha256-[0-9a-f]{64}$') 'nik pkg list --json reports MVS version 1.2.0 and sha256 tree integrity'
        Assert-True ($null -ne $monoResolved -and $monoResolved.direct -eq $false) 'nik pkg list --json includes transitive monorepo subpath dependency'

        # 3e. nik lsp resolves Go-to-Definition and Hover into cached Git package in ~/.nikrun/cache/pkg/
        $consumerRootUri = ConvertTo-FileUri $ConsumerDir
        $consumerMainUri = ConvertTo-FileUri $ConsumerMainPas
        $consumerMainText = [System.IO.File]::ReadAllText($ConsumerMainPas)
        $consumerLines = $consumerMainText -split "`r?`n"
        $callLineIdx = 0
        for ($li = 0; $li -lt $consumerLines.Count; $li++) {
            if ($consumerLines[$li] -match 'GetSharedVer') { $callLineIdx = $li; break }
        }
        $callColIdx = $consumerLines[$callLineIdx].IndexOf('GetSharedVer') + 3

        $lspPkgSess = Invoke-LspSession -NikHomeDir $PkgTestHome -ProjectPath $ConsumerDir -LogPath '' -Messages @(
            @{ jsonrpc = '2.0'; id = 60; method = 'initialize'; params = @{ processId = $PID; rootUri = $consumerRootUri } },
            @{ jsonrpc = '2.0'; method = 'initialized'; params = @{} },
            @{ jsonrpc = '2.0'; method = 'textDocument/didOpen'; params = @{ textDocument = @{ uri = $consumerMainUri; languageId = 'objectpascal'; version = 1; text = $consumerMainText } } },
            @{ __waitDiagCount = @{ uri = $consumerMainUri; count = 1 } },
            @{ jsonrpc = '2.0'; id = 61; method = 'textDocument/definition'; params = @{ textDocument = @{ uri = $consumerMainUri }; position = @{ line = $callLineIdx; character = $callColIdx } } },
            @{ jsonrpc = '2.0'; id = 62; method = 'shutdown' },
            @{ jsonrpc = '2.0'; method = 'exit' }
        )
        $lspPkgDef = @($lspPkgSess.Frames | Where-Object { $_.PSObject.Properties['id'] -and $_.id -eq 61 })[0]
        Assert-True ($null -ne $lspPkgDef -and @($lspPkgDef.result).Count -ge 1 -and $lspPkgDef.result[0].uri -match 'SharedCoreUnit\.pas$') 'nik lsp resolves Go-to-Definition directly into cached package inside ~/.nikrun/cache/pkg'
        $lspPkgDiags = @($lspPkgSess.Frames | Where-Object { $_.PSObject.Properties['method'] -and $_.method -eq 'textDocument/publishDiagnostics' -and $_.params.uri -eq $consumerMainUri })
        Assert-True ($lspPkgDiags.Count -ge 1 -and @($lspPkgDiags[$lspPkgDiags.Count - 1].params.diagnostics).Count -eq 0) 'nik lsp live ppc* check passes with 0 errors across all cached Git and archive dependencies'

        # 3f. nik pkg update upgrades shared-core in nik.lock from 1.2.0 -> 1.2.1 WITHOUT mutating nik.yaml!
        $yamlBeforeUpdate = [System.IO.File]::ReadAllText($ConsumerYamlPath)
        $updRes = (Invoke-Nik -NikHome $PkgTestHome -Arguments @('pkg', 'update', 'shared-core', '-m', $ConsumerDir, '--json')).Output | ConvertFrom-Json
        $yamlAfterUpdate = [System.IO.File]::ReadAllText($ConsumerYamlPath)
        Assert-True ($updRes.success -eq $true -and $updRes.lockUpdated -eq $true) 'nik pkg update shared-core updates nik.lock to newest compatible SemVer tag'
        Assert-True ($yamlBeforeUpdate -eq $yamlAfterUpdate) 'nik pkg update never mutates human-authored nik.yaml'
        $rebuiltAfterUpd = (Invoke-Nik -NikHome $PkgTestHome -Arguments @('build', '-m', $ConsumerDir, '--json')).Output | ConvertFrom-Json
        $updRunOut = (& $rebuiltAfterUpd.output.binaryPath).Trim()
        Assert-True ($updRunOut -match '\|1\.2\.1\|MID\(1\.2\.1,MONO_SUB\)\|') "Rebuilt binary after nik pkg update links upgraded shared-core 1.2.1 ($updRunOut)"

        # 3g. Local URL override ({ url: ..., path: ... }) replaces shared-core across both root AND transitive mid-kit!
        $OverrideSharedDir = Join-Path $WorkDir 'pkg-e2e\shared-override'
        New-Item -ItemType Directory -Force -Path (Join-Path $OverrideSharedDir 'src') | Out-Null
        @"
package:
  name: shared-core
  version: 1.9.9-local
  toolchain:
    fpc: $CandidateLspFpcVersion
  build:
    unitPaths: [src]
"@ | Set-Content -Path (Join-Path $OverrideSharedDir 'nik.yaml') -Encoding UTF8
        @"
unit SharedCoreUnit;
{`$mode objfpc}{`$H+}
interface
function GetSharedVer: string;
implementation
function GetSharedVer: string;
begin
  Result := 'LOCAL_OVERRIDE';
end;
end.
"@ | Set-Content -Path (Join-Path $OverrideSharedDir 'src\SharedCoreUnit.pas') -Encoding UTF8

        ($BaseConsumerYaml -replace "shared-core: $([regex]::Escape($SharedUrl))@\^1\.1\.0", "shared-core:`n      url: $SharedUrl`n      path: ../shared-override") | Set-Content -Path $ConsumerYamlPath -Encoding UTF8
        $ovrBuild = (Invoke-Nik -NikHome $PkgTestHome -Arguments @('build', '-m', $ConsumerDir, '--clean', '--json')).Output | ConvertFrom-Json
        $ovrOut = (& $ovrBuild.output.binaryPath).Trim()
        Assert-True ($ovrOut -match '\|LOCAL_OVERRIDE\|MID\(LOCAL_OVERRIDE,MONO_SUB\)\|') "Local url+path override substitutes remote dependency across transitive packages ($ovrOut)"

        # 3h. Removing a dependency from nik.yaml prunes it cleanly from nik.lock; nik pkg fetch works on package: manifests
        $PurePkgDir = Join-Path $WorkDir 'pkg-e2e\pure-pkg'
        New-Item -ItemType Directory -Force -Path (Join-Path $PurePkgDir 'src') | Out-Null
        @"
package:
  name: pure-pkg
  version: 0.1.0
  toolchain:
    fpc: $CandidateLspFpcVersion
  build:
    unitPaths: [src]
  dependencies:
    shared-core: $SharedUrl@^1.1.0
    mono-sub:
      url: $MonoUrl
      version: ^0.3.0
      subpath: packages/sub-pkg
"@ | Set-Content -Path (Join-Path $PurePkgDir 'nik.yaml') -Encoding UTF8
        $fetchPkgRes = (Invoke-Nik -NikHome $PkgTestHome -Arguments @('pkg', 'fetch', '-m', $PurePkgDir, '--json')).Output | ConvertFrom-Json
        Assert-True ($fetchPkgRes.success -eq $true -and @($fetchPkgRes.packages).Count -eq 2 -and (Test-Path (Join-Path $PurePkgDir 'nik.lock'))) 'nik pkg fetch resolves and locks dependencies for a package: manifest without entry'

        # Remove mono-sub from pure-pkg/nik.yaml -> nik pkg fetch prunes mono-sub from nik.lock
        @"
package:
  name: pure-pkg
  version: 0.1.0
  toolchain:
    fpc: $CandidateLspFpcVersion
  build:
    unitPaths: [src]
  dependencies:
    shared-core: $SharedUrl@^1.1.0
"@ | Set-Content -Path (Join-Path $PurePkgDir 'nik.yaml') -Encoding UTF8
        $pruneRes = (Invoke-Nik -NikHome $PkgTestHome -Arguments @('pkg', 'fetch', '-m', $PurePkgDir, '--json')).Output | ConvertFrom-Json
        $lockAfterPrune = [System.IO.File]::ReadAllText((Join-Path $PurePkgDir 'nik.lock'))
        Assert-True ($pruneRes.lockUpdated -eq $true -and $lockAfterPrune -notmatch 'mono-suite') 'Deleting a dependency from nik.yaml prunes its entry from nik.lock'

        # 3h2. A target-specific build must keep the lock entries (also the transitive ones) of the other targets,
        #      otherwise CI on another OS fails with --locked after a developer built locally.
        $OtherOsTarget = if ($HostOs -eq 'win64') { 'unix' } else { 'windows' }
        $KeepLockDir = Join-Path $WorkDir 'pkg-e2e\keep-other-target-lock'
        New-Item -ItemType Directory -Force -Path (Join-Path $KeepLockDir 'src') | Out-Null
        @"
program:
  name: keep-lock
  version: 0.1.0
  entry: src/main.pas
  toolchain:
    fpc: $CandidateLspFpcVersion
  build:
    unitPaths: [src]
  dependencies:
    shared-core: $SharedUrl@^1.1.0
  targets:
    ${OtherOsTarget}:
      dependencies:
        mid-kit: $MidUrl@^1.0.0
"@ | Set-Content -Path (Join-Path $KeepLockDir 'nik.yaml') -Encoding UTF8
        @"
program KeepLock;
{`$mode objfpc}{`$H+}
uses SharedCoreUnit;
begin
  WriteLn(GetSharedVer);
end.
"@ | Set-Content -Path (Join-Path $KeepLockDir 'src\main.pas') -Encoding UTF8
        $keepFetch = (Invoke-Nik -NikHome $PkgTestHome -Arguments @('pkg', 'fetch', '-m', $KeepLockDir, '--json')).Output | ConvertFrom-Json
        $keepLockFull = [System.IO.File]::ReadAllText((Join-Path $KeepLockDir 'nik.lock'))
        Assert-True ($keepFetch.success -eq $true -and $keepLockFull -match 'mid-kit' -and $keepLockFull -match 'mono-suite') 'nik pkg fetch locks the dependencies and the transitive packages of every target'
        $keepBuild = (Invoke-Nik -NikHome $PkgTestHome -Arguments @('build', '-m', $KeepLockDir, '--json')).Output | ConvertFrom-Json
        $keepLockAfterBuild = [System.IO.File]::ReadAllText((Join-Path $KeepLockDir 'nik.lock'))
        Assert-True ($keepBuild.success -eq $true -and $keepLockAfterBuild -match 'mid-kit' -and $keepLockAfterBuild -match 'mono-suite') 'nik build keeps the lock entries of other targets, including their transitive packages'

        # 3h3. A commit pin must stay tied to the integrity recorded in nik.lock: a changed tree is an error, not a silent lock rewrite.
        $PinLockDir = Join-Path $WorkDir 'pkg-e2e\pin-lock'
        New-Item -ItemType Directory -Force -Path (Join-Path $PinLockDir 'src') | Out-Null
        @"
package:
  name: pin-lock
  toolchain:
    fpc: $CandidateLspFpcVersion
  dependencies:
    legacy-pas:
      url: $LegacyUrl
      rev: $LegacyShortSha
"@ | Set-Content -Path (Join-Path $PinLockDir 'nik.yaml') -Encoding UTF8
        $pinFetch = (Invoke-Nik -NikHome $PkgTestHome -Arguments @('pkg', 'fetch', '-m', $PinLockDir, '--json')).Output | ConvertFrom-Json
        Assert-True ($pinFetch.success -eq $true) 'nik pkg fetch locks a commit-pinned dependency'
        $pinLockPath = Join-Path $PinLockDir 'nik.lock'
        $pinLockText = [System.IO.File]::ReadAllText($pinLockPath)
        $pinIntegrity = [regex]::Match($pinLockText, 'integrity:\s*"?sha256-([0-9a-f]{64})').Groups[1].Value
        Assert-True ($pinIntegrity.Length -eq 64) 'nik.lock records the tree integrity of the pinned dependency'
        $tamperedIntegrity = ('0' * 64)
        $tamperedLock = $pinLockText.Replace($pinIntegrity, $tamperedIntegrity)
        [System.IO.File]::WriteAllText($pinLockPath, $tamperedLock)
        $pinUpdate = Invoke-Nik -NikHome $PkgTestHome -Arguments @('pkg', 'update', 'legacy-pas', '-m', $PinLockDir, '--json') -AllowFailure
        $lockAfterPinUpdate = [System.IO.File]::ReadAllText($pinLockPath)
        Assert-True ($pinUpdate.ExitCode -ne 0 -and $pinUpdate.Output -match 'integrity mismatch') 'nik pkg update refuses a commit-pinned dependency whose tree differs from the integrity in nik.lock'
        Assert-True ($lockAfterPinUpdate -eq $tamperedLock) 'A failed nik pkg update leaves nik.lock untouched'

        # 3h4. nik pkg fetch resolves every target like nik build: an overlay that replaces a dependency with another
        #      major version is locked next to the base version, and the lock settles (--locked accepts it).
        $AltDir = Join-Path $WorkDir 'pkg-e2e\target-alternatives'
        New-Item -ItemType Directory -Force -Path $AltDir | Out-Null
        @"
package:
  name: target-alternatives
  toolchain:
    fpc: $CandidateLspFpcVersion
  dependencies:
    shared-core: $SharedUrl@^1.1.0
  targets:
    ${OtherOsTarget}:
      dependencies:
        shared-core: $SharedUrl@^2.0.0
"@ | Set-Content -Path (Join-Path $AltDir 'nik.yaml') -Encoding UTF8
        $altFetch = Invoke-Nik -NikHome $PkgTestHome -Arguments @('pkg', 'fetch', '-m', $AltDir) -AllowFailure
        $altLock = if (Test-Path (Join-Path $AltDir 'nik.lock')) { [System.IO.File]::ReadAllText((Join-Path $AltDir 'nik.lock')) } else { '' }
        Assert-True ($altFetch.ExitCode -eq 0 -and $altLock -match 'version: 1\.1\.0' -and $altLock -match 'version: 2\.0\.0') 'nik pkg fetch locks the version of every target when an overlay replaces a dependency'
        $altLocked = Invoke-Nik -NikHome $PkgTestHome -Arguments @('pkg', 'fetch', '-m', $AltDir, '--locked') -AllowFailure
        Assert-True ($altLocked.ExitCode -eq 0) 'nik pkg fetch --locked accepts the nik.lock written for all targets'

        # 3h5. nik pkg update <name> updates the package the root manifest names, also when a dependency reached it
        #      first under another name (mid-kit calls shared-core 'shared-core', the root calls it 'core-alias').
        $AliasDir = Join-Path $WorkDir 'pkg-e2e\update-alias'
        New-Item -ItemType Directory -Force -Path $AliasDir | Out-Null
        @"
package:
  name: update-alias
  toolchain:
    fpc: $CandidateLspFpcVersion
  dependencies:
    mid-kit: $MidUrl@^1.0.0
    core-alias: $SharedUrl@^1.2.0
"@ | Set-Content -Path (Join-Path $AliasDir 'nik.yaml') -Encoding UTF8
        $aliasFetch = Invoke-Nik -NikHome $PkgTestHome -Arguments @('pkg', 'fetch', '-m', $AliasDir)
        $aliasUpdate = Invoke-Nik -NikHome $PkgTestHome -Arguments @('pkg', 'update', 'core-alias', '-m', $AliasDir) -AllowFailure
        $aliasLock = [System.IO.File]::ReadAllText((Join-Path $AliasDir 'nik.lock'))
        Assert-True ($aliasFetch.ExitCode -eq 0 -and $aliasUpdate.ExitCode -eq 0 -and $aliasLock -match 'version: 1\.2\.1' -and $aliasLock -notmatch 'version: 1\.2\.0') 'nik pkg update <name> updates a package that a dependency reached first under another name'

        # 3i. Incompatible SemVer major conflict (^2.0.0 vs mid-kit ^1.2.0) reports clear dependency chains
        @"
package:
  name: conflict-pkg
  toolchain:
    fpc: $CandidateLspFpcVersion
  dependencies:
    shared-core: $SharedUrl@^2.0.0
    mid-kit: $MidUrl@^1.0.0
"@ | Set-Content -Path (Join-Path $PurePkgDir 'nik.yaml') -Encoding UTF8
        $conflictRes = Invoke-Nik -NikHome $PkgTestHome -Arguments @('pkg', 'fetch', '-m', $PurePkgDir) -AllowFailure
        Assert-True ($conflictRes.ExitCode -ne 0 -and $conflictRes.Output -match 'No SemVer tag' -and $conflictRes.Output -match 'mid-kit -> shared-core') 'Resolver reports incompatible SemVer conflict with full transitive dependency chain'
    }

    # =========================================================================
    # Self-Managed Lifecycle ('nik self install / update / uninstall') & WinGet
    # =========================================================================
    Write-Host "`n==> Testing 'nik self' lifecycle & WinGet manifest generation..." -ForegroundColor Cyan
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

        $VerInfoJson = ((& $SelfBinPath --no-color --nikrun-home $SelfTestHome version --json) | Out-String).Trim() | ConvertFrom-Json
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
    $GenWingetDir = & (Join-Path $CliRoot 'scripts/new-winget-manifest.ps1') -ManifestPath $WingetFixturePath -OutRoot $WingetOutDir
    $InstallerYamlText = [System.IO.File]::ReadAllText((Join-Path $GenWingetDir 'Nikrun.Cli.installer.yaml'))
    Assert-True ((Test-Path -LiteralPath (Join-Path $GenWingetDir 'Nikrun.Cli.yaml')) -and (Test-Path -LiteralPath (Join-Path $GenWingetDir 'Nikrun.Cli.locale.en-US.yaml')) -and ($InstallerYamlText -match 'NestedInstallerType: exe') -and ($InstallerYamlText -match 'Silent: self install --quiet')) 'new-winget-manifest.ps1 generates multi-arch WinGet 1.9.0 manifests invoking nik self install'

    Write-Host "`n [OK] All nik CLI tests PASSED!" -ForegroundColor Green
} finally {
    Remove-Job -Job $ServerJob -Force -ErrorAction SilentlyContinue | Out-Null
    if (Test-Path $WorkDir) {
        Remove-Item -Recurse -Force $WorkDir -ErrorAction SilentlyContinue
    }
}

$global:LASTEXITCODE = 0
exit 0
