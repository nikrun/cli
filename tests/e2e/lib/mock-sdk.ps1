# Mock SDK archives (tiny archives with a valid component.json, their compiler is a text file) and the local HTTP
# server the SDK index and the archives are downloaded from.

# Packs the content of a directory (not the directory itself).
function New-ZipOfDirectory([string]$Dir, [string]$ZipPath) {
    if ($IsWin -and (Get-Command tar.exe -ErrorAction SilentlyContinue)) {
        Push-Location $Dir
        try { & tar.exe -a -cf $ZipPath * | Out-Null } finally { Pop-Location }
    } else {
        Compress-Archive -Path (Join-Path $Dir '*') -DestinationPath $ZipPath -Force
    }
}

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
    New-ZipOfDirectory $dir $zipPath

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
    New-ZipOfDirectory $dir $zipPath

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
    New-ZipOfDirectory $dir $zipPath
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
    New-ZipOfDirectory $dir $zipPath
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

# Starts a small HTTP server for the files below RootDir on an ephemeral port chosen by the OS (no administrator
# rights, no race for a free port). Returns its background job and its port.
function Start-MockServer([string]$RootDir, [string]$PortFile) {
    $job = Start-Job -ArgumentList $RootDir, $PortFile -ScriptBlock {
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

    $port = 0
    $portWait = [System.Diagnostics.Stopwatch]::StartNew()
    while ($portWait.ElapsedMilliseconds -lt 15000) {
        if ($job.State -in @('Failed', 'Stopped', 'Blocked')) {
            $jobErr = (Receive-Job -Job $job -ErrorAction Continue 2>&1) -join "`n"
            throw "Mock HTTP server job terminated unexpectedly (state=$($job.State)): $jobErr"
        }
        if (Test-Path $PortFile) {
            $rawPort = ([System.IO.File]::ReadAllText($PortFile)).Trim()
            if ($rawPort -match '^\d+$') {
                $port = [int]$rawPort
                break
            }
        }
        Start-Sleep -Milliseconds 50
    }
    if ($port -le 0) {
        Remove-Job -Job $job -Force -ErrorAction SilentlyContinue | Out-Null
        throw "Timed out waiting for local HTTP mock server to bind an ephemeral port."
    }

    return [PSCustomObject]@{ Job = $job; Port = $port }
}

# Writes the SDK index with the three mock Compilers ($Mock322, $Mock331, and $MockBad with a wrong checksum).
function Write-MockSdkIndex([string]$Path) {
    $index = [ordered]@{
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
    $index | ConvertTo-Json -Depth 6 | Set-Content -Path $Path -Encoding UTF8
}

# Waits until the mock server answers.
function Wait-MockServer([string]$ProbeUrl) {
    $ready = $false
    $readyWait = [System.Diagnostics.Stopwatch]::StartNew()
    while ($readyWait.ElapsedMilliseconds -lt 10000) {
        try {
            $probeResp = Invoke-WebRequest -Uri $ProbeUrl -UseBasicParsing -TimeoutSec 2
            if ($probeResp.StatusCode -eq 200) {
                $ready = $true
                break
            }
        } catch {
            Start-Sleep -Milliseconds 50
        }
    }
    if (-not $ready) {
        throw "Local HTTP mock server at $ProbeUrl did not become ready within 10s."
    }
}
