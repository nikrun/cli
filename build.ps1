<#
.SYNOPSIS
    Builds, tests, and packages the nik CLI with an already installed (bootstrap) nik.

.DESCRIPTION
    Unified build script aligned with the Nikrun/Niksphere CI & Release pipeline:
    - Resolves CleanVersion and VersionTag from version.txt (or -Version).
    - Compiles .nik/bin/nik(.exe) with `nik build` (bootstrap nik from -NikPath, PATH or ~/.nikrun/bin; the Free Pascal
      SDK comes from nik.yaml and is installed by nik on demand). The version tag is passed with
      `--build-version` (without modifying tracked sources); the bootstrap nik must understand the `windows`
      section of nik.yaml, i.e. be a release that contains it.
    - With -TwoStage the nik that was just built compiles the CLI a second time (stage 2) and that binary is
      tested and packaged, so a release comes from the new nik itself (used by the release workflow).
    - Builds and tests with --locked: the checked-in nik.lock must be up to date.
    - Runs build-lib Pester tests, nik unit tests (including src/nik.protocol.rpc, src/nik.protocol.rpc.mcp,
      src/nik.protocol.rpc.lsp, and src/nik.protocol.rpc.dap), and the nik CLI E2E tests (test.ps1) when -RunTests is active.
    - With -FetchRealSdk the E2E tests download the archive of the SDK this build used from the SDK index,
      so they compile real programs (used by CI).
    - Packages nikrun-cli-<VersionTag>-<targetTriplet>.zip (and any requested -CrossTargets archives), nikrun-cli-<VersionTag>-release-notes.md, nikrun-cli-<VersionTag>-nik-yaml-schema.json, nikrun-cli-<VersionTag>-cli-reference.json, and manifest.json into -OutDir
      (default: .out; compiled binary stays in .nik/bin/; CI passes -OutDir artifacts).
    - With -CrossTargets, uses the newly built nik binary to cross-compile, architecture-check, and package additional target triplets.
    - Supports -ManifestOnly to assemble a unified multi-platform manifest.json from prebuilt CI matrix artifacts.

.EXAMPLE
    .\build.ps1
    .\build.ps1 -RunTests:$false
    .\build.ps1 -Profile release -Install -RunTests:$false
    .\build.ps1 -NikPath C:\tools\nik\nik.exe -RunTests:$false
    .\build.ps1 -TwoStage -RunTests:$false
    .\build.ps1 -CrossTargets x86_64-darwin -RunTests:$false
    .\build.ps1 -OutDir artifacts -Version "v0.1.0-build.42-channel.insider" -RunTests
    .\build.ps1 -OutDir artifacts -Version "v0.1.0-build.42-channel.stable" -ManifestOnly
#>
[CmdletBinding(PositionalBinding = $false)]
param (
    [string]$OutDir = ".out",
    [string]$Version = "",
    [ValidateSet('debug', 'release')]
    [string]$Profile = "release",
    [switch]$RunTests = $true,
    [switch]$GenerateSpecs = $true,
    [switch]$ManifestOnly,
    [string]$NikPath = "",
    [string]$NikrunHome = "",
    [switch]$Install,
    [switch]$Clean,
    [switch]$TwoStage,
    [string[]]$CrossTargets = @(),
    # With -RunTests: the end-to-end tests download the archive of the SDK this build used (CI)
    [switch]$FetchRealSdk
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

$RootDir = $PSScriptRoot
$ProductKey = "nikrun-cli"
Import-Module (Join-Path $RootDir "build-lib/ps-modules/Common/Common.psd1") -Force

$resolvedVersion = Resolve-BuildVersion -RootDir $RootDir -Version $Version
$VersionTag      = $resolvedVersion.VersionTag
$CleanVersion    = $resolvedVersion.CleanVersion

function Resolve-FullPsPath([string]$RawPath) {
    return $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($RawPath)
}

$ResolvedOutDir = if ([System.IO.Path]::IsPathRooted($OutDir)) {
    Resolve-FullPsPath $OutDir
} else {
    Resolve-FullPsPath (Join-Path $RootDir $OutDir)
}
if (-not (Test-Path $ResolvedOutDir)) {
    New-Item -ItemType Directory -Path $ResolvedOutDir -Force | Out-Null
}

$NormalizedCrossTargets = @()
if (@($CrossTargets).Count -gt 0) {
    $seenTargets = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $collectedTargets = [System.Collections.Generic.List[string]]::new()
    foreach ($rawItem in @($CrossTargets)) {
        if ([string]::IsNullOrWhiteSpace($rawItem)) { continue }
        foreach ($part in $rawItem.Split(',')) {
            $trimmed = $part.Trim().ToLowerInvariant()
            if (-not [string]::IsNullOrWhiteSpace($trimmed) -and $seenTargets.Add($trimmed)) {
                $collectedTargets.Add($trimmed)
            }
        }
    }
    $NormalizedCrossTargets = $collectedTargets.ToArray()
}

Write-Host "Building nik CLI..." -ForegroundColor Cyan
Write-Host "  Version:       $VersionTag ($CleanVersion)"
Write-Host "  Profile:       $Profile"
Write-Host "  OutDir:        $ResolvedOutDir"
Write-Host "  RunTests:      $RunTests"
Write-Host "  GenerateSpecs: $GenerateSpecs"
if ($NormalizedCrossTargets.Count -gt 0) {
    Write-Host "  CrossTargets:  $($NormalizedCrossTargets -join ', ')"
}
if ($ManifestOnly) {
    Write-Host "  Mode:          ManifestOnly (multi-platform aggregation)"
}

$BuiltExe = ""

if (-not $ManifestOnly) {
    $BrandIcoPath      = [System.IO.Path]::Combine($RootDir, 'brand', 'ico', 'nikrun.ico')
    $CodeToolsDir      = [System.IO.Path]::Combine($RootDir, 'vendor', 'lazarus', 'components', 'codetools')
    $BinOutDir         = [System.IO.Path]::Combine($RootDir, '.nik', 'bin')

    foreach ($protoName in @('nik.protocol.rpc', 'nik.protocol.rpc.mcp', 'nik.protocol.rpc.lsp', 'nik.protocol.rpc.dap')) {
        $protoDir = [System.IO.Path]::Combine($RootDir, 'src', $protoName)
        if (-not (Test-Path $protoDir)) {
            throw "Protocol source directory not found at: $protoDir"
        }
    }
    if (-not (Test-Path ([System.IO.Path]::Combine($CodeToolsDir, 'codetoolmanager.pas')))) {
        throw "Lazarus CodeTools submodule not found at: $CodeToolsDir (run 'git submodule update --init --depth 1')."
    }

    $IsWinHost = if (Get-Variable -Name IsWindows -ErrorAction SilentlyContinue) {
        [bool]$IsWindows
    } else {
        ($env:OS -match 'Windows')
    }

    # windows.icon in nik.yaml embeds brand/ico/nikrun.ico into Windows builds.
    if (($IsWinHost -or (@($NormalizedCrossTargets | Where-Object { $_ -like '*-win64' }).Count -gt 0)) -and -not (Test-Path $BrandIcoPath)) {
        throw "Nikrun brand icon not found at: $BrandIcoPath (run 'git submodule update --init --depth 1')."
    }

    $HomeDir = if ($IsWinHost -and $env:USERPROFILE) {
        $env:USERPROFILE
    } elseif ($env:HOME) {
        $env:HOME
    } else {
        $env:USERPROFILE
    }

    $EffectiveNikHome = if (-not [string]::IsNullOrWhiteSpace($NikrunHome)) {
        Resolve-FullPsPath $NikrunHome
    } elseif (-not [string]::IsNullOrWhiteSpace($env:NIKRUN_HOME)) {
        Resolve-FullPsPath $env:NIKRUN_HOME
    } else {
        [System.IO.Path]::Combine($HomeDir, '.nikrun')
    }

    function Resolve-BootstrapNik {
        param([string]$ExplicitPath)

        if (-not [string]::IsNullOrWhiteSpace($ExplicitPath)) {
            $resolvedExplicit = Resolve-FullPsPath $ExplicitPath
            if (-not (Test-Path $resolvedExplicit)) {
                throw "Specified -NikPath does not exist: $resolvedExplicit"
            }
            return $resolvedExplicit
        }

        $onPath = Get-Command nik -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($null -ne $onPath) {
            return $onPath.Source
        }

        $homeNik = [System.IO.Path]::Combine($EffectiveNikHome, 'bin', $(if ($IsWinHost) { 'nik.exe' } else { 'nik' }))
        if (Test-Path $homeNik) {
            return $homeNik
        }

        throw "No bootstrap nik found (checked -NikPath, PATH and '$homeNik'). Install a released nik first (see https://nikrun.dev, or use the nikrun/github-setup action in CI)."
    }

    if ($RunTests) {
        Write-Host "  -> Running build-lib Pester tests..."
        Invoke-BuildLibTests -RootDir $RootDir
    }

    $ExeExt     = if ($IsWinHost) { '.exe' } else { '' }
    $OutExePath = [System.IO.Path]::Combine($BinOutDir, "nik$ExeExt")
    New-Item -ItemType Directory -Force -Path $BinOutDir | Out-Null

    $BootstrapNik = Resolve-BootstrapNik -ExplicitPath $NikPath
    if ([string]::Equals([System.IO.Path]::GetFullPath($BootstrapNik), [System.IO.Path]::GetFullPath($OutExePath), [System.StringComparison]::OrdinalIgnoreCase)) {
        # The bootstrap nik is the file about to be overwritten: use a private copy instead.
        $BootstrapDir = [System.IO.Path]::Combine($RootDir, '.work', 'bootstrap')
        New-Item -ItemType Directory -Force -Path $BootstrapDir | Out-Null
        $BootstrapCopy = [System.IO.Path]::Combine($BootstrapDir, "nik$ExeExt")
        Copy-Item -Path $BootstrapNik -Destination $BootstrapCopy -Force
        $BootstrapNik = $BootstrapCopy
    }

    # One compile of the CLI with the given nik. The version tag reaches the binary through the generated unit
    # nikmanifest (nik.types: NIK_VERSION) and the Windows VERSIONINFO; nik.yaml itself stays untouched.
    # Returns the `nik build --json` report.
    function Invoke-NikBuildStage {
        param(
            [Parameter(Mandatory)] [string]$NikExe,
            [Parameter(Mandatory)] [string]$StageName,
            [switch]$ForceClean,
            [string]$TargetTriplet = ''
        )

        Write-Host "  -> ${StageName}: compiling nik with $NikExe ..."
        # --locked: build exactly the dependency versions of the checked-in nik.lock and fail when it is out of date.
        $stageArgs = @('--no-color', '--nikrun-home', $EffectiveNikHome, 'build', '-p', $Profile,
            '--build-version', $VersionTag, '--locked', '--json')
        if (-not [string]::IsNullOrWhiteSpace($TargetTriplet)) {
            $stageArgs += @('--target', $TargetTriplet)
        }
        if ($ForceClean) {
            $stageArgs += '--clean'
        }

        $prevErr = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        Push-Location $RootDir
        try {
            $global:LASTEXITCODE = -1   # stays -1 when the executable could not be started at all
            $buildAll    = & $NikExe @stageArgs 2>&1
            $CompileExit = $LASTEXITCODE
        } finally {
            Pop-Location
            $ErrorActionPreference = $prevErr
        }
        $buildStdout = @($buildAll | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] })
        $buildStderr = @($buildAll | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
        $jsonText    = (($buildStdout | ForEach-Object { "$_" }) -join "`n").Trim()
        $stderrText  = (($buildStderr | ForEach-Object { "$_" }) -join "`n").Trim()

        $StageReport = $null
        try { $StageReport = $jsonText | ConvertFrom-Json } catch { $StageReport = $null }
        if ($null -eq $StageReport) {
            throw "${StageName}: 'nik build' returned no JSON report (exit $CompileExit):`n$jsonText`n$stderrText"
        }

        $StageOk = ($null -ne $StageReport.PSObject.Properties['success']) -and [bool]$StageReport.success
        if ($CompileExit -ne 0 -or -not $StageOk) {
            if ($null -ne $StageReport.PSObject.Properties['error']) {
                Write-Host "  error: $($StageReport.error)" -ForegroundColor Red
            }
            foreach ($diag in @($StageReport.diagnostics)) {
                if ($diag.severity -in @('error', 'fatal')) {
                    Write-Host "  $($diag.file)($($diag.line),$($diag.column)) $($diag.severity) [$($diag.code)]: $($diag.message)" -ForegroundColor Red
                }
            }
            throw "${StageName}: nik CLI compilation failed with exit code $CompileExit"
        }
        return $StageReport
    }

    $Report = Invoke-NikBuildStage -NikExe $BootstrapNik -ForceClean:$Clean `
        -StageName $(if ($TwoStage) { 'Stage 1 (bootstrap nik)' } else { 'Build' })

    if ($TwoStage) {
        # Stage 2: the nik that was just built compiles the CLI again, so the released binary comes from the new
        # nik itself. --clean forces a full recompile; the private copy keeps stage 1 runnable while .nik/bin/nik is replaced.
        $Stage1Built = [string]$Report.output.binaryPath
        if (-not (Test-Path $Stage1Built)) {
            throw "Stage 1 did not produce the CLI binary at: $Stage1Built"
        }
        $Stage1Dir = [System.IO.Path]::Combine($RootDir, '.work', 'stage1')
        New-Item -ItemType Directory -Force -Path $Stage1Dir | Out-Null
        $Stage1Exe = [System.IO.Path]::Combine($Stage1Dir, "nik$ExeExt")
        Copy-Item -Path $Stage1Built -Destination $Stage1Exe -Force
        if ((-not $IsWinHost) -and (Get-Command chmod -ErrorAction SilentlyContinue)) {
            & chmod +x $Stage1Exe
        }
        Write-Host "  -> Stage 1 built ($([math]::Round((Get-Item $Stage1Exe).Length / 1KB, 1)) KB, $($Report.durationMs) ms)"
        $Report = Invoke-NikBuildStage -NikExe $Stage1Exe -ForceClean -StageName 'Stage 2 (compiled by stage 1)'
    }

    $SdkCommit = ''
    $SdkManifestPath = Join-Path ([string]$Report.toolchain.installPath) 'component.json'
    if (Test-Path $SdkManifestPath) {
        $sdkManifest = Get-Content $SdkManifestPath -Raw | ConvertFrom-Json
        if ($null -ne $sdkManifest.PSObject.Properties['git'] -and
            $null -ne $sdkManifest.git -and
            $null -ne $sdkManifest.git.PSObject.Properties['commit']) {
            $SdkCommit = [string]$sdkManifest.git.commit
        }
    }
    $Toolchain = [PSCustomObject]@{
        SdkId         = [string]$Report.toolchain.sdkId
        FpcVersion    = [string]$Report.toolchain.fpcVersion
        TargetTriplet = [string]$Report.toolchain.targetTriplet
        GitCommit     = $SdkCommit
    }
    Write-Host "  -> nik build ($($Toolchain.TargetTriplet), SDK $($Toolchain.SdkId)): $($Report.counts.warnings) warning(s), $($Report.durationMs) ms"

    $BuiltExe = [string]$Report.output.binaryPath
    if (-not (Test-Path $BuiltExe)) {
        throw "Expected CLI binary was not produced at: $BuiltExe"
    }

    if ((-not $IsWinHost) -and (Get-Command chmod -ErrorAction SilentlyContinue)) {
        & chmod +x $BuiltExe
    }

    $prevErr = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $verLines = & $BuiltExe --no-color --nikrun-home $EffectiveNikHome --version 2>&1
    $verCode  = $LASTEXITCODE
    $ErrorActionPreference = $prevErr
    $verText  = (($verLines | ForEach-Object { "$_" }) -join "`n").Trim()

    if ($verCode -ne 0) {
        throw "'nik --version' verification failed (exit $verCode): $verText"
    }
    $expectedVer = "nik $VersionTag ($($Toolchain.TargetTriplet), FPC $($Toolchain.FpcVersion))"
    if ($verText -ne $expectedVer) {
        throw "Unexpected 'nik --version' output: expected '$expectedVer', got '$verText'"
    }

    $SizeKb = [math]::Round((Get-Item $BuiltExe).Length / 1KB, 1)
    Write-Host "  -> Verified binary: $verText ($SizeKb KB)" -ForegroundColor Green

    if ($Install) {
        $InstallBinDir = [System.IO.Path]::Combine($EffectiveNikHome, 'bin')
        New-Item -ItemType Directory -Force -Path $InstallBinDir | Out-Null
        $InstalledExe = [System.IO.Path]::Combine($InstallBinDir, "nik$ExeExt")
        Copy-Item -Path $BuiltExe -Destination $InstalledExe -Force
        if ((-not $IsWinHost) -and (Get-Command chmod -ErrorAction SilentlyContinue)) {
            & chmod +x $InstalledExe
        }
        Write-Host "  -> Installed nik CLI to: $InstalledExe" -ForegroundColor Green
    }

    if ($RunTests) {
        Write-Host "  -> Running nik unit tests (nik test)..."
        & $BuiltExe --no-color --nikrun-home $EffectiveNikHome test -m $RootDir --locked | Out-Host
        if ($LASTEXITCODE -ne 0 -and $null -ne $LASTEXITCODE) { throw "nik unit tests failed" }

        # nik test --locked already covers src/{rpc,lsp,dap}-protocol; test.ps1 checks layer boundaries and E2E flows.
        Write-Host "  -> Running nik CLI & LSP integration tests..."
        $realSdkId = if ($FetchRealSdk) { $Toolchain.SdkId } else { '' }
        & (Join-Path $RootDir "test.ps1") -SkipBuild -NikBinaryPath $BuiltExe -RealSdkId $realSdkId | Out-Host
        if ($LASTEXITCODE -ne 0 -and $null -ne $LASTEXITCODE) { throw "nik CLI integration tests failed" }
    }

    function Assert-BinaryArchitecture {
        param(
            [Parameter(Mandatory)] [string]$BinaryPath,
            [Parameter(Mandatory)] [string]$ExpectedTriplet
        )

        if (-not (Test-Path $BinaryPath -PathType Leaf)) {
            throw "Expected binary not found for architecture check: $BinaryPath"
        }

        $fs = [System.IO.File]::OpenRead($BinaryPath)
        try {
            $buf = New-Object byte[] 4096
            $read = $fs.Read($buf, 0, $buf.Length)
        } finally {
            $fs.Dispose()
        }

        switch ($ExpectedTriplet) {
            'x86_64-darwin' {
                if ($read -lt 8 -or $buf[0] -ne 0xCF -or $buf[1] -ne 0xFA -or $buf[2] -ne 0xED -or $buf[3] -ne 0xFE) {
                    throw "Binary '$BinaryPath' is not a 64-bit Mach-O executable (expected $ExpectedTriplet)."
                }
                $cpuType = [BitConverter]::ToUInt32($buf, 4)
                if ($cpuType -ne 0x01000007) {
                    throw ("Binary '$BinaryPath' has Mach-O cputype 0x{0:X8} instead of 0x01000007 (x86_64)." -f $cpuType)
                }
            }
            'aarch64-darwin' {
                if ($read -lt 8 -or $buf[0] -ne 0xCF -or $buf[1] -ne 0xFA -or $buf[2] -ne 0xED -or $buf[3] -ne 0xFE) {
                    throw "Binary '$BinaryPath' is not a 64-bit Mach-O executable (expected $ExpectedTriplet)."
                }
                $cpuType = [BitConverter]::ToUInt32($buf, 4)
                if ($cpuType -ne 0x0100000C) {
                    throw ("Binary '$BinaryPath' has Mach-O cputype 0x{0:X8} instead of 0x0100000C (aarch64)." -f $cpuType)
                }
            }
            'x86_64-linux' {
                if ($read -lt 20 -or $buf[0] -ne 0x7F -or $buf[1] -ne 0x45 -or $buf[2] -ne 0x4C -or $buf[3] -ne 0x46 -or $buf[4] -ne 2) {
                    throw "Binary '$BinaryPath' is not a 64-bit ELF executable (expected $ExpectedTriplet)."
                }
                $machine = [BitConverter]::ToUInt16($buf, 18)
                if ($machine -ne 0x003E) {
                    throw ("Binary '$BinaryPath' has ELF e_machine 0x{0:X4} instead of 0x003E (x86_64)." -f $machine)
                }
            }
            'aarch64-linux' {
                if ($read -lt 20 -or $buf[0] -ne 0x7F -or $buf[1] -ne 0x45 -or $buf[2] -ne 0x4C -or $buf[3] -ne 0x46 -or $buf[4] -ne 2) {
                    throw "Binary '$BinaryPath' is not a 64-bit ELF executable (expected $ExpectedTriplet)."
                }
                $machine = [BitConverter]::ToUInt16($buf, 18)
                if ($machine -ne 0x00B7) {
                    throw ("Binary '$BinaryPath' has ELF e_machine 0x{0:X4} instead of 0x00B7 (aarch64)." -f $machine)
                }
            }
            'x86_64-win64' {
                if ($read -lt 0x40 -or $buf[0] -ne 0x4D -or $buf[1] -ne 0x5A) {
                    throw "Binary '$BinaryPath' is not a PE/MZ executable (expected $ExpectedTriplet)."
                }
                $peOff = [BitConverter]::ToInt32($buf, 0x3C)
                if ($peOff -lt 0 -or ($peOff + 6) -gt $read -or $buf[$peOff] -ne 0x50 -or $buf[$peOff + 1] -ne 0x45 -or $buf[$peOff + 2] -ne 0 -or $buf[$peOff + 3] -ne 0) {
                    throw "Binary '$BinaryPath' has invalid PE header offset (expected $ExpectedTriplet)."
                }
                $machine = [BitConverter]::ToUInt16($buf, $peOff + 4)
                if ($machine -ne 0x8664) {
                    throw ("Binary '$BinaryPath' has PE Machine 0x{0:X4} instead of 0x8664 (x86_64)." -f $machine)
                }
            }
            'aarch64-win64' {
                if ($read -lt 0x40 -or $buf[0] -ne 0x4D -or $buf[1] -ne 0x5A) {
                    throw "Binary '$BinaryPath' is not a PE/MZ executable (expected $ExpectedTriplet)."
                }
                $peOff = [BitConverter]::ToInt32($buf, 0x3C)
                if ($peOff -lt 0 -or ($peOff + 6) -gt $read -or $buf[$peOff] -ne 0x50 -or $buf[$peOff + 1] -ne 0x45 -or $buf[$peOff + 2] -ne 0 -or $buf[$peOff + 3] -ne 0) {
                    throw "Binary '$BinaryPath' has invalid PE header offset (expected $ExpectedTriplet)."
                }
                $machine = [BitConverter]::ToUInt16($buf, $peOff + 4)
                if ($machine -ne 0xAA64) {
                    throw ("Binary '$BinaryPath' has PE Machine 0x{0:X4} instead of 0xAA64 (aarch64)." -f $machine)
                }
            }
            default {
                throw "Unsupported target triplet for binary architecture verification: '$ExpectedTriplet'."
            }
        }
    }

    function Publish-CliTargetArchive {
        param(
            [Parameter(Mandatory)] [string]$BinaryPath,
            [Parameter(Mandatory)] [PSCustomObject]$TargetToolchain,
            [string]$TargetPackId = '',
            [switch]$IsCross
        )

        $ZipName    = "${ProductKey}-${VersionTag}-$($TargetToolchain.TargetTriplet).zip"
        $ZipOutPath = Join-Path $ResolvedOutDir $ZipName
        Write-Host "  -> Packaging archive: $ZipOutPath"
        New-ZipArchive -SourceFiles @($BinaryPath) -DestinationZipPath $ZipOutPath | Out-Null
        $ZipSha256  = Get-FileSha256 -FilePath $ZipOutPath

        if (-not [string]::IsNullOrWhiteSpace($env:GITHUB_STEP_SUMMARY)) {
            $commitStr   = $TargetToolchain.GitCommit
            $shortCommit = if ($commitStr.Length -ge 8) { $commitStr.Substring(0, 8) } else { $commitStr }
            $sdkDisplay  = if (-not [string]::IsNullOrWhiteSpace($shortCommit)) {
                "``$($TargetToolchain.SdkId)`` (FPC ``$($TargetToolchain.FpcVersion)`` @ ``$shortCommit``)"
            } else {
                "``$($TargetToolchain.SdkId)`` (FPC ``$($TargetToolchain.FpcVersion)``)"
            }
            $targetDisplay = if ($IsCross) {
                "``$($TargetToolchain.TargetTriplet)`` (cross-compiled)"
            } else {
                "``$($TargetToolchain.TargetTriplet)``"
            }
            $summaryLines = [System.Collections.Generic.List[string]]::new()
            $summaryLines.Add("### ``nik`` CLI Build — ``$($TargetToolchain.TargetTriplet)``")
            $summaryLines.Add("")
            $summaryLines.Add("| Property | Value |")
            $summaryLines.Add("| :--- | :--- |")
            $summaryLines.Add("| **Version** | ``$VersionTag`` (``$Profile``) |")
            $summaryLines.Add("| **Target** | $targetDisplay |")
            $summaryLines.Add("| **Archive** | ``$ZipName`` |")
            $summaryLines.Add("| **SHA-256** | ``$ZipSha256`` |")
            $summaryLines.Add("| **Compiler** | $sdkDisplay |")
            if (-not [string]::IsNullOrWhiteSpace($TargetPackId)) {
                $summaryLines.Add("| **Target Units** | ``$TargetPackId`` |")
            }
            $summaryLines.Add("")
            [System.IO.File]::AppendAllText($env:GITHUB_STEP_SUMMARY, ($summaryLines -join "`n"), [System.Text.UTF8Encoding]::new($false))
        }
    }

    Publish-CliTargetArchive -BinaryPath $BuiltExe -TargetToolchain $Toolchain

    foreach ($crossTarget in $NormalizedCrossTargets) {
        if ($crossTarget -eq $Toolchain.TargetTriplet) {
            throw "Cross target '$crossTarget' matches the native host target '$($Toolchain.TargetTriplet)'."
        }

        $CrossReport = Invoke-NikBuildStage -NikExe $BuiltExe -ForceClean:($Clean -or $TwoStage) `
            -TargetTriplet $crossTarget -StageName "Cross-build ($crossTarget)"

        $reportedCross = ($null -ne $CrossReport.toolchain.PSObject.Properties['crossBuild']) -and [bool]$CrossReport.toolchain.crossBuild
        if (-not $reportedCross) {
            throw "Cross-build ($crossTarget): nik build did not report toolchain.crossBuild = true."
        }
        $reportedTriplet = [string]$CrossReport.toolchain.targetTriplet
        if ($reportedTriplet -ne $crossTarget) {
            throw "Cross-build ($crossTarget): expected targetTriplet '$crossTarget', got '$reportedTriplet'."
        }

        $CrossBuiltExe = [string]$CrossReport.output.binaryPath
        if (-not (Test-Path $CrossBuiltExe -PathType Leaf)) {
            throw "Expected cross-compiled CLI binary was not produced at: $CrossBuiltExe"
        }

        if ((-not $IsWinHost) -and ($crossTarget -notlike '*-win64') -and (Get-Command chmod -ErrorAction SilentlyContinue)) {
            & chmod +x $CrossBuiltExe
        }

        Assert-BinaryArchitecture -BinaryPath $CrossBuiltExe -ExpectedTriplet $crossTarget

        $CrossSdkCommit = $SdkCommit
        if ($null -ne $CrossReport.toolchain.PSObject.Properties['installPath'] -and -not [string]::IsNullOrWhiteSpace([string]$CrossReport.toolchain.installPath)) {
            $crossSdkManifestPath = Join-Path ([string]$CrossReport.toolchain.installPath) 'component.json'
            if (Test-Path $crossSdkManifestPath) {
                $crossSdkManifest = Get-Content $crossSdkManifestPath -Raw | ConvertFrom-Json
                if ($null -ne $crossSdkManifest.PSObject.Properties['git'] -and
                    $null -ne $crossSdkManifest.git -and
                    $null -ne $crossSdkManifest.git.PSObject.Properties['commit']) {
                    $CrossSdkCommit = [string]$crossSdkManifest.git.commit
                }
            }
        }

        $CrossToolchain = [PSCustomObject]@{
            SdkId         = [string]$CrossReport.toolchain.sdkId
            FpcVersion    = [string]$CrossReport.toolchain.fpcVersion
            TargetTriplet = $reportedTriplet
            GitCommit     = $CrossSdkCommit
        }
        $CrossTargetPackId = if ($null -ne $CrossReport.toolchain.PSObject.Properties['targetPackId'] -and $null -ne $CrossReport.toolchain.targetPackId) {
            [string]$CrossReport.toolchain.targetPackId
        } else {
            ''
        }

        $isMacHost = (Get-Variable -Name IsMacOS -ErrorAction SilentlyContinue) -and [bool]$IsMacOS
        if ($isMacHost -and $crossTarget -eq 'x86_64-darwin' -and (Test-Path '/Library/Apple/usr/libexec/oah/libRosettaRuntime')) {
            $prevErr = $ErrorActionPreference
            $ErrorActionPreference = 'Continue'
            $crossVerLines = & $CrossBuiltExe --no-color --nikrun-home $EffectiveNikHome --version 2>&1
            $crossVerCode  = $LASTEXITCODE
            $ErrorActionPreference = $prevErr
            $crossVerText  = (($crossVerLines | ForEach-Object { "$_" }) -join "`n").Trim()
            if ($crossVerCode -ne 0) {
                throw "Cross-compiled '$crossTarget' binary failed Rosetta '--version' check (exit $crossVerCode): $crossVerText"
            }
            $expectedCrossVer = "nik $VersionTag ($crossTarget, FPC $($CrossToolchain.FpcVersion))"
            if ($crossVerText -ne $expectedCrossVer) {
                throw "Unexpected cross-compiled 'nik --version' output: expected '$expectedCrossVer', got '$crossVerText'"
            }
            Write-Host "  -> Verified cross binary (Rosetta 2): $crossVerText" -ForegroundColor Green
        } else {
            Write-Host "  -> Verified cross binary header ($crossTarget); host execution check skipped" -ForegroundColor Green
        }

        $CrossSizeKb = [math]::Round((Get-Item $CrossBuiltExe).Length / 1KB, 1)
        Write-Host "  -> nik cross-build ($crossTarget, SDK $($CrossToolchain.SdkId), target $CrossTargetPackId): $($CrossReport.counts.warnings) warning(s), $($CrossReport.durationMs) ms ($CrossSizeKb KB)"
        Publish-CliTargetArchive -BinaryPath $CrossBuiltExe -TargetToolchain $CrossToolchain -TargetPackId $CrossTargetPackId -IsCross
    }
}

$downloads = [ordered]@{}
$knownTriplets = @(
    "aarch64-darwin",
    "aarch64-linux",
    "aarch64-win64",
    "x86_64-darwin",
    "x86_64-linux",
    "x86_64-win64"
)

foreach ($triplet in $knownTriplets) {
    $zipName = "${ProductKey}-${VersionTag}-${triplet}.zip"
    $zipPath = Join-Path $ResolvedOutDir $zipName
    if (Test-Path $zipPath) {
        $sha256 = Get-FileSha256 -FilePath $zipPath
        $downloads[$triplet] = [ordered]@{
            "url"    = $zipName
            "size"   = (Get-Item $zipPath).Length
            "sha256" = $sha256
        }
    }
}

function Export-ManifestJsonSchema {
    param(
        [Parameter(Mandatory)] [string]$NikBinary,
        [Parameter(Mandatory)] [string]$DestinationPath
    )

    $prevErr = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $rawLines = & $NikBinary --no-color inspect schema --json-schema 2>&1
    $exitCode = $LASTEXITCODE
    $ErrorActionPreference = $prevErr

    $schemaText = (($rawLines | ForEach-Object { "$_" }) -join "`n").TrimEnd("`r", "`n")
    if ($exitCode -ne 0) {
        throw "Failed to export nik.yaml JSON schema via '$NikBinary' (exit $exitCode):`n$schemaText"
    }

    try {
        $parsed = $schemaText | ConvertFrom-Json
    } catch {
        throw "Exported nik.yaml JSON schema is not valid JSON: $($_.Exception.Message)"
    }
    if (-not $parsed.PSObject.Properties['$schema'] -or -not $parsed.PSObject.Properties['$id']) {
        throw "Exported nik.yaml JSON schema is missing expected `$schema or `$id properties."
    }

    $normalized = ($schemaText -replace "`r`n", "`n") + "`n"
    [System.IO.File]::WriteAllText($DestinationPath, $normalized, [System.Text.UTF8Encoding]::new($false))
}

function Export-CliReferenceJson {
    param(
        [Parameter(Mandatory)] [string]$NikBinary,
        [Parameter(Mandatory)] [string]$DestinationPath
    )

    $prevErr = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $rawLines = & $NikBinary --no-color help --json 2>&1
    $exitCode = $LASTEXITCODE
    $ErrorActionPreference = $prevErr

    $cliRefText = (($rawLines | ForEach-Object { "$_" }) -join "`n").TrimEnd("`r", "`n")
    if ($exitCode -ne 0) {
        throw "Failed to export CLI reference JSON via '$NikBinary' (exit $exitCode):`n$cliRefText"
    }

    try {
        $parsed = $cliRefText | ConvertFrom-Json
    } catch {
        throw "Exported CLI reference JSON is not valid JSON: $($_.Exception.Message)"
    }
    if (-not $parsed.PSObject.Properties['schemaVersion'] -or $parsed.schemaVersion -ne 1) {
        throw "Exported CLI reference JSON has unexpected or missing schemaVersion."
    }
    if (-not $parsed.PSObject.Properties['command'] -or $null -eq $parsed.command -or $parsed.command.name -ne 'nik') {
        throw "Exported CLI reference JSON is missing expected root command 'nik'."
    }
    if (-not $parsed.command.PSObject.Properties['commands'] -or @($parsed.command.commands).Count -eq 0) {
        throw "Exported CLI reference JSON has no subcommands."
    }

    $normalized = ($cliRefText -replace "`r`n", "`n") + "`n"
    [System.IO.File]::WriteAllText($DestinationPath, $normalized, [System.Text.UTF8Encoding]::new($false))
}

$SchemaFileName = "${ProductKey}-${VersionTag}-nik-yaml-schema.json"
$SchemaOutPath  = Join-Path $ResolvedOutDir $SchemaFileName
$CliRefFileName = "${ProductKey}-${VersionTag}-cli-reference.json"
$CliRefOutPath  = Join-Path $ResolvedOutDir $CliRefFileName

$releaseNotesFile = $null
$schemaSpecFile   = $null
$cliRefSpecFile   = $null
if ($GenerateSpecs) {
    Write-Host "  -> Generating release-notes.md, nik-yaml-schema.json, cli-reference.json, and manifest.json..."
    $repoSlug = if ($env:GITHUB_REPOSITORY) { $env:GITHUB_REPOSITORY } else { "nikrun/cli" }
    $releaseNotesFile = New-GitReleaseNotesMarkdown `
        -RepoDir $RootDir `
        -ProductKey $ProductKey `
        -VersionTag $VersionTag `
        -OutDir $ResolvedOutDir `
        -Repository $repoSlug

    if (-not $ManifestOnly) {
        Export-ManifestJsonSchema -NikBinary $BuiltExe -DestinationPath $SchemaOutPath
        $schemaSpecFile = $SchemaFileName
        Export-CliReferenceJson -NikBinary $BuiltExe -DestinationPath $CliRefOutPath
        $cliRefSpecFile = $CliRefFileName
    } else {
        if (Test-Path $SchemaOutPath) {
            $schemaSpecFile = $SchemaFileName
        }
        if (Test-Path $CliRefOutPath) {
            $cliRefSpecFile = $CliRefFileName
        }
        if (-not $schemaSpecFile -or -not $cliRefSpecFile) {
            if (-not [string]::IsNullOrWhiteSpace($NikPath)) {
                $resolvedNik = Resolve-FullPsPath $NikPath
                if (-not (Test-Path $resolvedNik)) {
                    throw "Specified -NikPath does not exist: $resolvedNik"
                }
                if (-not $schemaSpecFile) {
                    Export-ManifestJsonSchema -NikBinary $resolvedNik -DestinationPath $SchemaOutPath
                    $schemaSpecFile = $SchemaFileName
                }
                if (-not $cliRefSpecFile) {
                    Export-CliReferenceJson -NikBinary $resolvedNik -DestinationPath $CliRefOutPath
                    $cliRefSpecFile = $CliRefFileName
                }
            } else {
                $isWin = ($env:OS -match 'Windows') -or ((Get-Variable -Name IsWindows -ErrorAction SilentlyContinue) -and [bool]$IsWindows)
                $isMac = (Get-Variable -Name IsMacOS -ErrorAction SilentlyContinue) -and [bool]$IsMacOS
                $hostOsTag = if ($isWin) { 'win64' } elseif ($isMac) { 'darwin' } else { 'linux' }
                $archStr = try { [System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString().ToLowerInvariant() } catch { "$env:PROCESSOR_ARCHITECTURE".ToLowerInvariant() }
                $hostCpuTag = if ($archStr -match 'arm64|aarch64') { 'aarch64' } else { 'x86_64' }
                $hostZipPath = Join-Path $ResolvedOutDir "${ProductKey}-${VersionTag}-${hostCpuTag}-${hostOsTag}.zip"

                if (Test-Path $hostZipPath) {
                    $extractDir = Join-Path ([System.IO.Path]::GetTempPath()) ("nik-spec-gen-" + [Guid]::NewGuid().ToString('N'))
                    New-Item -ItemType Directory -Path $extractDir -Force | Out-Null
                    try {
                        Expand-Archive -Path $hostZipPath -DestinationPath $extractDir -Force
                        $exeName = if ($isWin) { 'nik.exe' } else { 'nik' }
                        $extractedExe = Join-Path $extractDir $exeName
                        if (-not (Test-Path $extractedExe)) {
                            throw "Expected '$exeName' inside '$hostZipPath' to generate release spec assets."
                        }
                        if ((-not $isWin) -and (Get-Command chmod -ErrorAction SilentlyContinue)) {
                            & chmod +x $extractedExe
                        }
                        if (-not $schemaSpecFile) {
                            Export-ManifestJsonSchema -NikBinary $extractedExe -DestinationPath $SchemaOutPath
                            $schemaSpecFile = $SchemaFileName
                        }
                        if (-not $cliRefSpecFile) {
                            Export-CliReferenceJson -NikBinary $extractedExe -DestinationPath $CliRefOutPath
                            $cliRefSpecFile = $CliRefFileName
                        }
                    } finally {
                        Remove-Item -Path $extractDir -Recurse -Force -ErrorAction SilentlyContinue
                    }
                }
            }
        }
    }
} else {
    Write-Host "  -> Skipping release-notes.md, nik-yaml-schema.json, and cli-reference.json generation (GenerateSpecs = false); generating manifest.json..."
}

$specs = [ordered]@{}
if ($releaseNotesFile) {
    $specs["release-notes"] = $releaseNotesFile
}
if ($schemaSpecFile) {
    $specs["nik-yaml-schema"] = $schemaSpecFile
}
if ($cliRefSpecFile) {
    $specs["cli-reference"] = $cliRefSpecFile
}

New-Manifest `
    -ProductKey $ProductKey `
    -ProductName "Nikrun CLI" `
    -VersionTag $VersionTag `
    -OutDir $ResolvedOutDir `
    -Downloads $downloads `
    -Specs $specs | Out-Null

Write-Host "Build complete! Output in $ResolvedOutDir" -ForegroundColor Green

if (-not $ManifestOnly) {
    return $BuiltExe
}
