# nik build and nik run: manifest errors, automatic SDK installation, and real programs and libraries
$TestHome = New-TestHome 'build-home'

# nik build help & strict nik.yaml schema validation (artifact roots, typo detection, JSON preflight errors)
$buildHelp = Invoke-Nik -NikHome $TestHome -Arguments @('build', '--help')
Assert-True ($buildHelp.ExitCode -eq 0 -and $buildHelp.Output -match '--profile') 'nik build --help displays usage and options'

# Root artifact key typo detection
$BadRootDir = Join-Path $WorkDir 'bad-root-proj'
New-Item -ItemType Directory -Force -Path $BadRootDir | Out-Null
@"
progarm:
  name: typo-root
  entry: main.pas
"@ | Set-Content -Path (Join-Path $BadRootDir 'nik.yaml') -Encoding UTF8
$badRootRes = Invoke-Nik -NikHome $TestHome -Arguments @('build', '-m', $BadRootDir) -AllowFailure
Assert-True ($badRootRes.ExitCode -ne 0 -and $badRootRes.Output -match "Unknown key progarm" -and $badRootRes.Output -match "did you mean program") 'nik build detects root artifact key typos with suggestion'

# Typo inside 'program:' section & JSON preflight error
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
Assert-True ($typoRes.ExitCode -ne 0 -and $typoRes.Output -match "Unknown key buid" -and $typoRes.Output -match "did you mean build") 'nik build detects nested YAML key typos with line number and suggestion'

$typoJson = (Invoke-Nik -NikHome $TestHome -Arguments @('build', '-m', $BadProjDir, '--json') -AllowFailure).Output | ConvertFrom-Json
Assert-True ($typoJson.success -eq $false -and $typoJson.error -match 'Unknown key `buid`') 'nik build --json emits valid JSON on manifest validation error'

# 'library:' without 'entry' hints about 'package:' for source unit collections
$LibNoEntryDir = Join-Path $WorkDir 'lib-no-entry'
New-Item -ItemType Directory -Force -Path $LibNoEntryDir | Out-Null
@"
library:
  name: confused-lib
  build:
    unitPaths: [src]
"@ | Set-Content -Path (Join-Path $LibNoEntryDir 'nik.yaml') -Encoding UTF8
$libNoEntryRes = Invoke-Nik -NikHome $TestHome -Arguments @('build', '-m', $LibNoEntryDir) -AllowFailure
Assert-True ($libNoEntryRes.ExitCode -ne 0 -and $libNoEntryRes.Output -match "Did you mean package") "nik build hints about 'package' when 'library' omits 'entry'"

# 'package:' rejects top-level 'entry', and direct 'nik build' explains package nature
$PkgWithEntryDir = Join-Path $WorkDir 'pkg-with-entry'
$ValidPkgDir = Join-Path $WorkDir 'valid-pkg-only'
New-Item -ItemType Directory -Force -Path $PkgWithEntryDir, $ValidPkgDir | Out-Null
@"
package:
  name: invalid-pkg
  entry: main.pas
"@ | Set-Content -Path (Join-Path $PkgWithEntryDir 'nik.yaml') -Encoding UTF8
$pkgEntryRes = Invoke-Nik -NikHome $TestHome -Arguments @('build', '-m', $PkgWithEntryDir) -AllowFailure
Assert-True ($pkgEntryRes.ExitCode -ne 0 -and $pkgEntryRes.Output -match "cannot specify entry") "nik build rejects 'entry' directly inside 'package'"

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

# Required exact toolchain.fpc validation (rejects missing fpc, SemVer ranges, and SDK IDs)
$MissingFpcDir = Join-Path $WorkDir 'missing-fpc-proj'
$RangeFpcDir   = Join-Path $WorkDir 'range-fpc-proj'
New-Item -ItemType Directory -Force -Path $MissingFpcDir, $RangeFpcDir | Out-Null
@"
program:
  name: no-fpc-app
  entry: main.pas
"@ | Set-Content -Path (Join-Path $MissingFpcDir 'nik.yaml') -Encoding UTF8
$noFpcRes = Invoke-Nik -NikHome $TestHome -Arguments @('build', '-m', $MissingFpcDir) -AllowFailure
Assert-True ($noFpcRes.ExitCode -ne 0 -and $noFpcRes.Output -match "Missing required program\.toolchain\.fpc") 'nik build requires explicit toolchain.fpc in nik.yaml'

@"
program:
  name: range-fpc-app
  entry: main.pas
  toolchain:
    fpc: ">=3.2.2"
"@ | Set-Content -Path (Join-Path $RangeFpcDir 'nik.yaml') -Encoding UTF8
$rangeFpcRes = Invoke-Nik -NikHome $TestHome -Arguments @('build', '-m', $RangeFpcDir) -AllowFailure
Assert-True ($rangeFpcRes.ExitCode -ne 0 -and $rangeFpcRes.Output -match "Invalid program\.toolchain\.fpc >=3\.2\.2") 'nik build rejects SemVer ranges in toolchain.fpc'

# Target selector typo detection in 'targets:'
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
Assert-True ($badTargetRes.ExitCode -ne 0 -and $badTargetRes.Output -match "Unknown target selector windwos" -and $badTargetRes.Output -match "did you mean windows") "nik build detects target selector typos in 'targets'"

# nik build automatic missing-SDK provisioning via mock index, --offline guard & --json stdout purity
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
Assert-True ($offlineMissHuman.ExitCode -ne 0 -and $offlineMissHuman.StdErr -match "Installed Free Pascal Compiler 3\.2\.2 not found" -and -not (Test-Path ([System.IO.Path]::Combine($AutoMockHome, 'sdk', 'compilers')))) 'nik build --offline fails cleanly without network access when required Compiler is missing locally'

$offlineMissJsonRaw = Invoke-NikSplitStreams -NikHome $AutoMockHome -Arguments @('build', '-m', $AutoMockProj, '--offline', '--json') -EnvVars @{ NIKRUN_SDK_INDEX_URL = 'http://127.0.0.1:1/unreachable-index.json' } -AllowFailure
Assert-True ($offlineMissJsonRaw.ExitCode -ne 0 -and [string]::IsNullOrWhiteSpace($offlineMissJsonRaw.StdErr)) 'nik build --offline --json keeps stderr clean and emits structured error on stdout'
$offlineMissJson = $offlineMissJsonRaw.StdOut.Trim() | ConvertFrom-Json
Assert-True ($offlineMissJson.success -eq $false -and $offlineMissJson.sdkInstalled -eq $false -and $offlineMissJson.error -match 'Installed Free Pascal Compiler `3\.2\.2` not found') 'nik build --offline --json reports sdkInstalled=false and missing local Compiler error'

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

# The real SDK: everything below compiles
$realSdk = Get-RealSdk
if ($null -eq $realSdk) {
    Write-RealSdkSkip 'nik build and nik run with a compiler'
    return
}
$TestHome = $realSdk.Home
$RealZip = $realSdk.Archive
$realFpcVersion = $realSdk.FpcVersion
$realInfo = $realSdk.Info
Write-Host "`n==> Running real FPC SDK archive + nik build end-to-end tests ($($RealZip.Name))..." -ForegroundColor Cyan
Assert-True ($realSdk.Install.ExitCode -eq 0) "Installed real FPC SDK archive via 'nik sdk install <zip>'"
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

# NIKRUN_HOME below a folder with an umlaut, as for a user whose name has one: the compiler reads its fpc.cfg in the
# ANSI code page of Windows and found no units (Can't find unit system)
$UmlautHome = [System.IO.Path]::Combine($WorkDir, "pr$([char]0xFC)f", 'home')
$umlautInstall = Invoke-Nik -NikHome $UmlautHome -Arguments @('sdk', 'install', $RealZip.FullName)
Assert-True ($umlautInstall.ExitCode -eq 0) 'nik sdk install works with an umlaut in the path of NIKRUN_HOME'
Set-Content -Path (Join-Path $SingleFileDir 'umlaut.pas') -Value "program umlaut;`nuses SysUtils, fpjson;`nbegin`n  WriteLn(IntToStr(42));`nend." -Encoding ASCII
# Only stdout: with Free Pascal 3.2.2 on macOS the linker warns on stderr (-multiply_defined is obsolete)
$umlautRun = Invoke-NikSplitStreams -NikHome $UmlautHome -Arguments @('run', 'umlaut.pas', '--quiet') -WorkingDirectory $SingleFileDir -AllowFailure
Assert-True ($umlautRun.ExitCode -eq 0 -and $umlautRun.StdOut.Trim() -eq '42') "nik run compiles with an umlaut in the path of NIKRUN_HOME (got: $($umlautRun.StdOut) $($umlautRun.StdErr))"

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

$metaTag = '0.2.0+build.16'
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
Copy-Fixture 'build/meta_utf8.pas' (Join-Path $Utf8MetaDir 'meta.pas')
$utf8Meta = (Invoke-Nik -NikHome $TestHome -Arguments @('build', '-m', $Utf8MetaDir, '--json')).Output | ConvertFrom-Json
$utf8MetaOut = if ($utf8Meta.success -eq $true) { (& $utf8Meta.output.binaryPath).Trim() } else { '' }
Assert-True ($utf8MetaOut -eq '0047007200FC00DF0065002021920020006F006B|004A00FC007200670065006E') "nikmanifest keeps non-ASCII manifest values intact ($utf8MetaOut)"

if ($IsWin) {
    $metaExe = $metaTagged.output.binaryPath
    $metaInfo = (Get-Item $metaExe).VersionInfo
    Assert-True ($metaInfo.CompanyName -eq 'Beispiel GmbH' -and $metaInfo.FileDescription -eq 'Metadata demo' -and $metaInfo.ProductName -eq 'meta-app') 'windows section writes company, description and product into the VERSIONINFO'
    Assert-True ($metaInfo.FileVersion -eq $metaTag -and $metaInfo.FileMajorPart -eq 0 -and $metaInfo.FileMinorPart -eq 2 -and $metaInfo.FileBuildPart -eq 0 -and $metaInfo.FilePrivatePart -eq 16 -and $metaInfo.IsPreRelease) 'VERSIONINFO follows --build-version (numeric parts, prerelease flag)'
    Assert-True ($metaInfo.LegalCopyright -ceq $copyright) 'VERSIONINFO keeps non-ASCII characters, quotes and backslashes of info strings intact'
    Initialize-ResourceProbe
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
Assert-True ($autoRealOffline.ExitCode -ne 0 -and $autoRealOffline.StdErr -match "Installed Free Pascal Compiler $([regex]::Escape($realFpcVersion)) not found" -and -not (Test-Path ([System.IO.Path]::Combine($AutoRealHome, 'sdk', 'compilers')))) 'nik build --offline refuses to download real Compiler into empty NIKRUN_HOME'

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

Copy-Fixture 'build/AppHelper.pas' (Join-Path $AppSrc 'AppHelper.pas')

Copy-Fixture 'build/MainEntry.pas' (Join-Path $AppSrc 'MainEntry.pas')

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

# Default debug profile build (--json) -> direct ppc* invocation, package dep, targets, modeswitches, warnings.suppress
$dbgBuildRaw = Invoke-Nik -NikHome $TestHome -Arguments @('build', '-m', $AppDir, '--json')
$dbgBuild = $dbgBuildRaw.Output | ConvertFrom-Json
Assert-True ($dbgBuild.success -eq $true -and $dbgBuild.project.kind -eq 'program' -and $dbgBuild.project.profile -eq 'debug') 'nik build --json succeeds for program manifest in default debug profile'
Assert-True ($dbgBuild.toolchain.compilerBinary -match 'ppc') 'nik build invokes SDK ppc* backend directly (bypassing fpc wrapper)'
Assert-True (Test-Path $dbgBuild.output.binaryPath) 'nik build produces binary at custom program.output path'
Assert-True (Test-Path $dbgBuild.output.cacheDir) 'nik build creates isolated .nik/cache/<sdk>/<profile>/cli-build directory'
Assert-True (@($dbgBuild.diagnostics | Where-Object { $_.code -eq 5024 }).Count -eq 0) 'warnings.suppress [5024] suppresses unused parameter hint cleanly'

$dbgRunOut = (& $dbgBuild.output.binaryPath).Trim()
Assert-True ($dbgRunOut -match '^EXT_OK\|INC_OK\|42\|' -and $dbgRunOut -match '\|BASE\|TOS\|TCPU\|DEBUG\|EXTRA_DBG$') "Debug binary reflects package dep, cOperators, modeSwitches, targets overlays, and profile defines ($dbgRunOut)"

# Release profile build (-p release) -> separate cache, smaller stripped binary, RELEASE define
$legacyRelOpt = Invoke-Nik -NikHome $TestHome -Arguments @('build', '-m', $AppDir, '--release') -AllowFailure
Assert-True ($legacyRelOpt.ExitCode -ne 0 -and $legacyRelOpt.Output -match 'unknown flag: --release') 'nik build rejects --release shorthand in favor of uniform -p/--profile'

$relBuild = (Invoke-Nik -NikHome $TestHome -Arguments @('build', '-m', $AppDir, '-p', 'release', '--json')).Output | ConvertFrom-Json
Assert-True ($relBuild.success -eq $true -and $relBuild.project.profile -eq 'release') 'nik build -p release builds release profile'
Assert-True ($relBuild.output.cacheDir -ne $dbgBuild.output.cacheDir) 'Release and debug profiles use distinct checkout-local cache directories'
Assert-True ($relBuild.output.sizeBytes -lt $dbgBuild.output.sizeBytes) 'Release profile produces smaller stripped binary than DWARF debug profile'
$relRunOut = (& $relBuild.output.binaryPath).Trim()
Assert-True ($relRunOut -match '\|BASE\|TOS\|TCPU\|RELEASE$') "Release binary carries BASE_TAG + target overlays + RELEASE defines ($relRunOut)"

# Custom profile overriding program.output and $reset defines
$custBuild = (Invoke-Nik -NikHome $TestHome -Arguments @('build', '-m', $AppDir, '--profile', 'custom', '--json')).Output | ConvertFrom-Json
Assert-True ($custBuild.success -eq $true -and $custBuild.output.binaryPath -match 'alt-binary') 'Custom profile overrides program.output'
$custRunOut = (& $custBuild.output.binaryPath).Trim()
Assert-True ($custRunOut -notmatch 'BASE' -and $custRunOut -match '\|ONLY_CUSTOM$') "Custom profile `$reset replaces base and target defines cleanly ($custRunOut)"

# Profile overriding toolchain.fpc triggers target Compiler lookup (--offline local check & online remote index lookup)
$missSdkOffline = Invoke-Nik -NikHome $TestHome -Arguments @('build', '-m', $AppDir, '--profile', 'missing-sdk', '--offline') -AllowFailure
Assert-True ($missSdkOffline.ExitCode -ne 0 -and $missSdkOffline.Output -match "Installed Free Pascal Compiler 9\.8\.7 not found") 'Profile toolchain.fpc override selects profile-specific Compiler version (--offline)'
$missSdkOnline = Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('build', '-m', $AppDir, '--profile', 'missing-sdk') -EnvVars @{ NIKRUN_SDK_INDEX_URL = $RealIndexUrl } -AllowFailure
Assert-True ($missSdkOnline.ExitCode -ne 0 -and $missSdkOnline.StdErr -match "No prebuilt Compiler 9\.8\.7 found") 'Profile toolchain.fpc override attempts remote lookup when online and fails cleanly if absent from index'

# Shared 'library:' build produces native .dll/.so/.dylib automatically
Copy-Fixture 'build/SampleLib.pas' (Join-Path $LibSrc 'SampleLib.pas')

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

# Structured compiler diagnostics on broken source (--json)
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
