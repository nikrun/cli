# Cross-compiling: Target Units, Cross-Tools and Sysroots as mock packs and with real archives
# Stage 1 & Stage 2 Cross-Compiling Packs, Index Entries, & Fast-Fail Guards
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
Assert-True (@($crossListJson.sdks).Count -eq 0) 'nik sdk list --json lists no SDK when only companion components (no Compiler) are installed'
Assert-True ($null -eq $crossListJson.PSObject.Properties['compilers'] -and $null -eq $crossListJson.PSObject.Properties['targetUnits'] -and $null -eq $crossListJson.PSObject.Properties['crossTools'] -and $null -eq $crossListJson.PSObject.Properties['sysroots'] -and $null -eq $crossListJson.PSObject.Properties['docs']) 'nik sdk list --json does not list companion components separately'

$uninstTarget = Invoke-Nik -NikHome $CrossMockHome -Arguments @('sdk', 'uninstall', '3.3.1', '--target', $MockTargetCrossWin.TargetTriplet, '--json')
$uninstTargetObj = $uninstTarget.Output.Trim() | ConvertFrom-Json
Assert-True ($uninstTarget.ExitCode -eq 0 -and @($uninstTargetObj.removed).Count -eq 1 -and @(@($uninstTargetObj.removed)[0].targets) -contains $MockTargetCrossWin.TargetTriplet) "nik sdk uninstall 3.3.1 --target $($MockTargetCrossWin.TargetTriplet) removes Target Units and prunes unused Cross-Tools and Sysroots cleanly"
Assert-True ((-not (Test-Path ([System.IO.Path]::Combine($CrossMockHome, 'sdk', 'crosstools', $MockToolsLinux.ToolsId)))) -and
             (-not (Test-Path ([System.IO.Path]::Combine($CrossMockHome, 'sdk', 'sysroots', $MockSysrootCrossLin.SysrootId))))) 'Unused Cross-Tools and Sysroot directories were automatically pruned on Target Units uninstall'

$remCrossList = (Invoke-Nik -NikHome $CrossMockHome -Arguments @('sdk', 'list', '--remote', '--index-url', $CrossIndexUrl, '--json')).Output | ConvertFrom-Json
Assert-True (@($remCrossList.sdks).Count -ge 1 -and @($remCrossList.sdks | ForEach-Object { $_.targets }).Count -eq 2 -and $null -eq $remCrossList.PSObject.Properties['targetUnits'] -and $null -eq $remCrossList.PSObject.Properties['crossTools'] -and $null -eq $remCrossList.PSObject.Properties['sysroots']) 'nik sdk list --remote --json exposes remote targets per SDK, not separate companion lists'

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

# Free Pascal 3.2.x cannot read the 80-bit constants of x86_64-linux units on hosts without an 80-bit Extended
if ($HostOs -eq 'win64' -or $HostCpu -eq 'aarch64') {
    $Fpc32Home = Join-Path $WorkDir 'nikrun-cross-fpc32-home'
    $Fpc32Proj = Join-Path $WorkDir 'cross-fpc32-proj'
    New-Item -ItemType Directory -Force -Path $Fpc32Home, $Fpc32Proj | Out-Null
    "program main;`nbegin`nend." | Set-Content -Path (Join-Path $Fpc32Proj 'main.pas') -Encoding ASCII
    $Fpc32Yaml = "program:`n  name: cross-fpc32`n  entry: main.pas`n  toolchain:`n    fpc: 3.2.4`n"
    $Fpc32Yaml | Set-Content -Path (Join-Path $Fpc32Proj 'nik.yaml') -Encoding UTF8
    $Fpc32Message = [regex]::Escape("Free Pascal 3.2.4 cannot build for x86_64-linux on $HostCpu-$HostOs. Use Free Pascal 3.3.1.")

    $fpc32Build = Invoke-Nik -NikHome $Fpc32Home -Arguments @('build', '-m', $Fpc32Proj, '--target', 'x86_64-linux') -AllowFailure
    Assert-True ($fpc32Build.ExitCode -ne 0 -and $fpc32Build.Output -match $Fpc32Message) 'nik build --target x86_64-linux rejects Free Pascal 3.2.x on a host without an 80-bit Extended'

    $fpc32Install = Invoke-Nik -NikHome $Fpc32Home -Arguments @('sdk', 'install', '3.2.4', '--target', 'x86_64-linux', '--index-url', $CrossIndexUrl) -AllowFailure
    Assert-True ($fpc32Install.ExitCode -ne 0 -and $fpc32Install.Output -match $Fpc32Message) 'nik sdk install 3.2.4 --target x86_64-linux rejects it too'

    ($Fpc32Yaml + "    target: x86_64-linux`n") | Set-Content -Path (Join-Path $Fpc32Proj 'nik.yaml') -Encoding UTF8
    $fpc32Manifest = Invoke-Nik -NikHome $Fpc32Home -Arguments @('build', '-m', $Fpc32Proj) -AllowFailure
    Assert-True ($fpc32Manifest.ExitCode -ne 0 -and $fpc32Manifest.Output -match $Fpc32Message -and $fpc32Manifest.Output -match 'nik\.yaml:6') 'A target in nik.yaml is rejected with its line'
    Assert-True (-not (Test-Path (Join-Path $Fpc32Home 'sdk'))) 'Nothing was installed for the rejected builds'
}

# The real SDK: programs for another target, when the archives of its components are there
$realSdk = Get-RealSdk
if ($null -eq $realSdk) {
    Write-RealSdkSkip 'cross-compiling'
    return
}
$TestHome = $realSdk.Home
$RealZip = $realSdk.Archive
$realFpcVersion = $realSdk.FpcVersion
$realInfo = $realSdk.Info

# Real Stage 1 Cross-Compile E2E test (when matching Target Pack ZIP is provided or alongside RealZip)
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

# Real Stage 2 Linux Cross-Compile E2E test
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

    $linuxSysManifest = @(Get-ChildItem -Path ([System.IO.Path]::Combine($TestHome, 'sdk', 'sysroots')) -Directory)[0]
    $linuxSysItem = Get-Content -Raw -Path (Join-Path $linuxSysManifest.FullName 'component.json') | ConvertFrom-Json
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
    Copy-Fixture 'cross/LinuxMain.pas' (Join-Path $LinuxCrossSrc 'LinuxMain.pas')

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
