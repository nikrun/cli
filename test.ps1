<#
.SYNOPSIS
    Runs the end-to-end tests of the nik CLI (tests/e2e/<area>.ps1).

.DESCRIPTION
    Builds nik with build.ps1 (or takes the binary of -SkipBuild / -NikBinaryPath) and runs the areas one after the
    other; the first failing check ends the run with exit code 1. Every area sets up what it needs, so each of them
    also runs alone (-Area). Areas that compile programs need a real Free Pascal SDK archive (-RealSdkZipPath,
    -RealSdkId, dist/, .work/sdk-cache/ or ../sdk/dist) and skip those checks without one.

.EXAMPLE
    .\test.ps1
    .\test.ps1 -SkipBuild
    .\test.ps1 -SkipRealArchive
    .\test.ps1 -SkipBuild -Area sdk,build
    .\test.ps1 -SkipBuild -Area lsp*
#>
[CmdletBinding()]
param(
    [Parameter()]
    [switch]$SkipBuild,

    [Parameter()]
    [switch]$SkipRealArchive,

    # Only these areas (names or patterns such as lsp*, separated by commas); default: all
    [Parameter()]
    [string[]]$Area = @(),

    [Parameter()]
    [string]$NikBinaryPath = '',

    [Parameter()]
    [string]$RealSdkZipPath = '',

    # Without -RealSdkZipPath: the id of an SDK in the remote index whose archive the tests download (CI)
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

# The areas in the order of a complete run: cheap checks first. They share nothing but the variables set below and the
# real SDK, which the first area that needs it installs (Get-RealSdk).
$Areas = [ordered]@{
    'repo'         = 'Checking workflows, sources and build.ps1'
    'cli'          = 'Testing the nik command line (help, options, errors)'
    'sdk'          = 'Testing nik sdk'
    'init'         = 'Testing nik init'
    'build'        = 'Testing nik build and nik run'
    'cross'        = 'Testing cross-compiling'
    'test'         = 'Testing nik test'
    'lsp'          = "Running 'nik lsp' Language Server end-to-end tests"
    'lsp-check'    = "Running 'nik lsp' file and project checks"
    'lsp-manifest' = "Running 'nik lsp' sessions for nik.yaml"
    'dap'          = "Running 'nik dap' Debug Adapter end-to-end tests"
    'pkg'          = 'Testing decentralized URL & path package manager (nik pkg, nik.lock, MVS, archives & overrides)'
    'self'         = "Testing 'nik self' lifecycle & WinGet manifest generation"
}
# 'pwsh -File' passes a list as one string
$areaPatterns = @($Area | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
foreach ($pattern in $areaPatterns) {
    if (@($Areas.Keys | Where-Object { $_ -like $pattern }).Count -eq 0) {
        throw "Unknown area '$pattern'. Areas: $($Areas.Keys -join ', ')"
    }
}
$selectedAreas = @($Areas.Keys | Where-Object {
    $name = $_
    $areaPatterns.Count -eq 0 -or @($areaPatterns | Where-Object { $name -like $_ }).Count -gt 0
})

$RepoRoot = $PSScriptRoot
$IsWin    = if (Get-Variable -Name IsWindows -ErrorAction SilentlyContinue) {
    [bool]$IsWindows
} else {
    ($env:OS -match 'Windows')
}

if (-not [string]::IsNullOrWhiteSpace($NikBinaryPath)) {
    $NikExe = [System.IO.Path]::GetFullPath($NikBinaryPath)
} elseif (-not $SkipBuild) {
    $NikExe = & (Join-Path $RepoRoot 'build.ps1') -Profile debug -RunTests:$false -GenerateSpecs:$false
} else {
    $ExeExt = if ($IsWin) { '.exe' } else { '' }
    $NikExe = [System.IO.Path]::Combine($RepoRoot, '.nik', 'bin', "nik$ExeExt")
}

if (-not (Test-Path $NikExe)) {
    throw "nik CLI binary not found at $NikExe"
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
$ServerDir = Join-Path $WorkDir 'http-root'
$StageRoot = Join-Path $WorkDir 'mock-stage'
New-Item -ItemType Directory -Force -Path $ServerDir, $StageRoot | Out-Null

foreach ($lib in @('core', 'mock-sdk', 'real-sdk', 'lsp', 'dap')) {
    . ([System.IO.Path]::Combine($RepoRoot, 'tests', 'e2e', 'lib', "$lib.ps1"))
}

$MockServer = $null
try {
    Write-Host "`n==> Preparing mock SDK archives and local HTTP test server..." -ForegroundColor Cyan
    $Arch322 = if ($HostOs -eq 'win64' -and $HostCpu -eq 'aarch64') { 'x86_64' } else { $HostCpu }
    $Mock322 = New-MockSdkZip -Version '3.2.2' -GitRef 'release_3_2_2' -GitCommit '0d122c49534b480be9284c21bd60b53d99904346' -TargetOs $HostOs -TargetCpu $Arch322
    $Mock331 = New-MockSdkZip -Version '3.3.1' -GitRef 'main'          -GitCommit '4774b8cd0e7522c0af70a4d3e2a740908e767b61' -TargetOs $HostOs -TargetCpu $HostCpu
    $MockBad = New-MockSdkZip -Version '9.9.9' -GitRef 'corrupt'       -GitCommit 'deadbeefdeadbeefdeadbeefdeadbeefdeadbeef' -TargetOs $HostOs -TargetCpu $HostCpu
    $MockServer = Start-MockServer -RootDir $ServerDir -PortFile (Join-Path $WorkDir 'server.port')
    $Port       = $MockServer.Port
    $BaseUrl    = "http://127.0.0.1:$Port"
    $IndexPath  = Join-Path $ServerDir 'index.json'
    $IndexUrl   = "$BaseUrl/index.json"
    Write-MockSdkIndex $IndexPath
    Wait-MockServer $IndexUrl

    foreach ($name in $selectedAreas) {
        Write-Host "`n==> $($Areas[$name])... [$name]" -ForegroundColor Cyan
        # In a scope of its own: a variable of another area is an error (Set-StrictMode)
        & ([System.IO.Path]::Combine($RepoRoot, 'tests', 'e2e', "$name.ps1"))
    }

    if ($selectedAreas.Count -eq $Areas.Count) {
        Write-Host "`n [OK] All nik CLI tests PASSED!" -ForegroundColor Green
    } else {
        Write-Host "`n [OK] nik CLI tests PASSED for: $($selectedAreas -join ', ')" -ForegroundColor Green
    }
} finally {
    if ($null -ne $MockServer) {
        Remove-Job -Job $MockServer.Job -Force -ErrorAction SilentlyContinue | Out-Null
    }
    if (Test-Path $WorkDir) {
        Remove-Item -Recurse -Force $WorkDir -ErrorAction SilentlyContinue
    }
}

$global:LASTEXITCODE = 0
exit 0
