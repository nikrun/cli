# nik test: discovery without a compiler, then real test runners (results, filters, timeouts, cancelled runs)
$TestHome = New-TestHome 'test-home'

# nik test: static discovery without a compiler (--list), naming conventions, JSON & error handling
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
Copy-Fixture 'test/foo_test.pas' (Join-Path $TestListSrc 'foo_test.pas')
Copy-Fixture 'test/bar.test.pas' (Join-Path $TestListSrc 'bar.test.pas')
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
Copy-Fixture 'test/root_test.pas' (Join-Path $NoPathsDir 'root_test.pas')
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

# nik test end-to-end: generated fpcunit runner, failures with file/line, filters, JSON stream, leaks, crashes
$realSdk = Get-RealSdk
if ($null -eq $realSdk) {
    Write-RealSdkSkip 'nik test with a compiler'
    return
}
$TestHome = $realSdk.Home
$realFpcVersion = $realSdk.FpcVersion
$realInfo = $realSdk.Info

# A package project whose src folder holds the given units of tests/e2e/fixtures/test.
function New-NikTestFixture([string]$Name, [string[]]$Units) {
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
    foreach ($unit in $Units) {
        Copy-Fixture "test/$unit.pas" (Join-Path $src "$unit.pas")
    }
    return $dir
}

$MixedDir = New-NikTestFixture -Name 'nik-test-mixed' -Units 'mixed_test'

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

$LeakDir = New-NikTestFixture -Name 'nik-test-leak' -Units 'leak_test'
$leak = (Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $LeakDir, '--json') -AllowFailure).StdOut.Trim() | ConvertFrom-Json
Assert-True ($leak.success -eq $false -and $leak.exitCode -eq 1 -and $leak.summary.passed -eq 1 -and $leak.leaks.unfreedBlocks -ge 1) 'nik test fails the run and reports unfreed blocks when a test leaks memory'

$CrashDir = New-NikTestFixture -Name 'nik-test-crash' -Units 'crash_test'
$crash = (Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $CrashDir, '--json') -AllowFailure).StdOut.Trim() | ConvertFrom-Json
$crashItem = $crash.tests | Where-Object { $_.method -eq 'TestHalts' }
Assert-True ($crash.success -eq $false -and $crashItem.status -eq 'error' -and $crashItem.failure.message -match 'terminated unexpectedly') 'nik test reports a test that terminates the runner as an error'

$BrokenTestDir = New-NikTestFixture -Name 'nik-test-broken' -Units 'broken_test'
$brokenTest = (Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $BrokenTestDir, '--json') -AllowFailure).StdOut.Trim() | ConvertFrom-Json
Assert-True ($brokenTest.success -eq $false -and $brokenTest.build.success -eq $false -and @($brokenTest.build.diagnostics | Where-Object { $_.message -match 'DoesNotExist' }).Count -ge 1 -and @($brokenTest.tests).Count -eq 0) 'nik test --json reports compiler diagnostics when the test runner does not compile'

# Failures point at the failing assertion, not at the start of the test method
$LineDir = New-NikTestFixture -Name 'nik-test-line' -Units 'line_test'
$lineSrcLines = @(Get-Content -Path ([System.IO.Path]::Combine($LineDir, 'src', 'line_test.pas')))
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
$KitDir = New-NikTestFixture -Name 'nik-test-kit' -Units 'kit.test', 'kit.testkit'
$kitList = (Invoke-Nik -NikHome $TestHome -Arguments @('test', '-m', $KitDir, '--list', '--json')).Output | ConvertFrom-Json
Assert-True (@($kitList.tests | Where-Object { $_.id -eq 'kit.test.TKitTests.TestMustFail' }).Count -eq 1 -and @($kitList.warnings).Count -eq 0) 'nik test --list finds test classes whose ancestor is declared in a test support unit'
$kitRun = Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $KitDir, '--json') -AllowFailure
$kitJson = $kitRun.StdOut.Trim() | ConvertFrom-Json
Assert-True ($kitRun.ExitCode -eq 1 -and $kitJson.summary.failed -eq 1 -and @($kitJson.tests | Where-Object { $_.id -eq 'kit.test.TKitTests.TestMustFail' -and $_.status -eq 'failed' }).Count -eq 1) 'nik test runs and fails a test class whose ancestor is declared in a test support unit'
$kitFiltered = Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $KitDir, '--json', 'kit.test.TKitTests') -AllowFailure
Assert-True ($kitFiltered.ExitCode -eq 1 -and ($kitFiltered.StdOut.Trim() | ConvertFrom-Json).summary.failed -eq 1) 'nik test <class filter> selects a test class whose ancestor is declared in a test support unit'

# A unit-qualified ancestor (fpcunit.TTestCase) is a test class
$QualDir = New-NikTestFixture -Name 'nik-test-qualified' -Units 'qual_test'
$qualRun = Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $QualDir, '--json') -AllowFailure
Assert-True ($qualRun.ExitCode -eq 1 -and ($qualRun.StdOut.Trim() | ConvertFrom-Json).summary.failed -eq 1) 'nik test runs and fails a test class derived from fpcunit.TTestCase'

# Inherited published methods belong to the derived class: listed, selectable by filter and run
$InheritDir = New-NikTestFixture -Name 'nik-test-inherit' -Units 'inherit_test'
$inhList = (Invoke-Nik -NikHome $TestHome -Arguments @('test', '-m', $InheritDir, '--list', '--json')).Output | ConvertFrom-Json
Assert-True (@($inhList.tests | Where-Object { $_.id -eq 'inherit_test.TDerivedTests.TestInheritedFails' }).Count -eq 1) 'nik test --list lists inherited published methods under the derived class'
$inhMethod = Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $InheritDir, '--json', 'inherit_test.TDerivedTests.TestInheritedFails') -AllowFailure
Assert-True ($inhMethod.ExitCode -eq 1 -and ($inhMethod.StdOut.Trim() | ConvertFrom-Json).summary.failed -eq 1) 'nik test <filter> selects an inherited published method of the derived class'
$inhClass = Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $InheritDir, '--json', 'inherit_test.TDerivedTests') -AllowFailure
Assert-True ($inhClass.ExitCode -eq 1 -and ($inhClass.StdOut.Trim() | ConvertFrom-Json).summary.failed -eq 1) 'nik test <class filter> runs the inherited published methods of the class'
$inhRun = (Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $InheritDir, '--json') -AllowFailure).StdOut.Trim() | ConvertFrom-Json
Assert-True (@($inhList.tests).Count -eq 2 -and $inhRun.summary.total -eq 2 -and $inhRun.summary.failed -eq 1 -and $inhRun.summary.passed -eq 1 -and -not ($inhRun.summary.PSObject.Properties.Name -contains 'notRun')) 'nik test lists an unregistered ancestor test class only through its registered descendant'

# A test class that is never registered is reported and fails the run
$NotRegDir = New-NikTestFixture -Name 'nik-test-notreg' -Units 'notreg_test'
$notRegRun = Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $NotRegDir, '--json') -AllowFailure
$notRegJson = $notRegRun.StdOut.Trim() | ConvertFrom-Json
Assert-True (@($notRegJson.warnings | Where-Object { $_.message -match 'TForgottenTests' }).Count -eq 1) 'nik test warns about a test class that is never registered'
Assert-True ($notRegRun.ExitCode -eq 1 -and $notRegJson.success -eq $false -and $notRegJson.summary.passed -eq 1 -and $notRegJson.summary.notRun -eq 1) 'nik test fails the run when discovered tests did not run'
$notRegHuman = Invoke-Nik -NikHome $TestHome -Arguments @('test', '-m', $NotRegDir) -AllowFailure
Assert-True ($notRegHuman.ExitCode -eq 1 -and $notRegHuman.Output -match '1 test\(s\) did not run') 'nik test names the tests that did not run in the failure summary'
$notRegFiltered = Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $NotRegDir, '--json', 'notreg_test.TRegisteredTests') -AllowFailure
Assert-True ($notRegFiltered.ExitCode -eq 0 -and ($notRegFiltered.StdOut.Trim() | ConvertFrom-Json).summary.total -eq 1) 'nik test <filter> ignores unselected tests that did not run'

# Tests registered through a decorator (RegisterTestDecorator / TTestSetup) run
$DecoDir = New-NikTestFixture -Name 'nik-test-deco' -Units 'deco_test'
$decoRun = Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $DecoDir, '--json') -AllowFailure
$decoJson = $decoRun.StdOut.Trim() | ConvertFrom-Json
Assert-True (@($decoJson.warnings).Count -eq 0) 'nik test accepts RegisterTestDecorator as registration (no warning)'
Assert-True ($decoRun.ExitCode -eq 1 -and $decoJson.summary.failed -eq 1 -and $decoJson.summary.passed -eq 1) 'nik test runs and fails tests registered through a test decorator'
$decoFiltered = Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $DecoDir, '--json', 'deco_test.TInnerTests.TestOk') -AllowFailure
$decoFilteredJson = $decoFiltered.StdOut.Trim() | ConvertFrom-Json
Assert-True ($decoFiltered.ExitCode -eq 0 -and $decoFilteredJson.summary.total -eq 1 -and $decoFilteredJson.summary.passed -eq 1) 'nik test <filter> reports only the selected test inside a test decorator'

# An exception outside of any test (finalization) is reported with its cause
$FinitDir = New-NikTestFixture -Name 'nik-test-finit' -Units 'finit_test'
# A test binary named like an installer (setup-test.exe) starts: the runner embeds an asInvoker manifest
$SetupDir = New-NikTestFixture -Name 'setup' -Units 'setup_test'
$setupRun = Invoke-Nik -NikHome $TestHome -Arguments @('test', '-m', $SetupDir) -AllowFailure
Assert-True ($setupRun.ExitCode -eq 0 -and $setupRun.Output -match '1 test\(s\) passed') "nik test runs the tests of a project named 'setup' ($($setupRun.Output))"
if ($IsWin) {
    Initialize-ResourceProbe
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
Copy-Fixture 'test/calc_test.pas' (Join-Path $RootPkgDir 'calc_test.pas')
$rootPkgRun = Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $RootPkgDir, '--json') -AllowFailure
$rootPkgJson = $rootPkgRun.StdOut.Trim() | ConvertFrom-Json
Assert-True ($rootPkgRun.ExitCode -eq 1 -and $rootPkgJson.build.success -eq $true -and $rootPkgJson.summary.total -eq 1 -and $rootPkgJson.summary.failed -eq 1) "nik test runs and fails the tests of a package without unitPaths (exit $($rootPkgRun.ExitCode))"

$finitHuman = Invoke-Nik -NikHome $TestHome -Arguments @('test', '-m', $FinitDir) -AllowFailure
Assert-True ($finitHuman.ExitCode -ne 0 -and $finitHuman.Output -match 'boom in finalization') 'nik test shows the output of a runner that fails outside of any test'
$finitJson = Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $FinitDir, '--json') -AllowFailure
$finit = $finitJson.StdOut.Trim() | ConvertFrom-Json
Assert-True ($finit.build.success -eq $true) "nik test builds the same runner again right after it ran $(if (-not $finit.build.success) { $finit.build.compilerOutput })"
Assert-True ($finitJson.ExitCode -ne 0 -and $finit.success -eq $false -and $finitJson.StdOut -match 'boom in finalization') "nik test --json carries the output of a runner that fails outside of any test (exit $($finitJson.ExitCode)) $(if ($finitJson.StdOut -notmatch 'boom in finalization') { $finitJson.StdOut })"

# The standard input of the test process is closed: ReadLn sees end of file instead of waiting forever
$StdinDir = New-NikTestFixture -Name 'nik-test-stdin' -Units 'stdin_test'
$stdinRun = Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $StdinDir, '--json') -AllowFailure -TimeoutSeconds 300
Assert-True ($stdinRun.ExitCode -eq 0 -and ($stdinRun.StdOut.Trim() | ConvertFrom-Json).summary.passed -eq 1) 'nik test closes the standard input of the test process (ReadLn does not hang)'

# --timeout stops a hanging test process and reports the running test as error
$SleepDir = New-NikTestFixture -Name 'nik-test-sleep' -Units 'sleep_test'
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
$GrandchildDir = New-NikTestFixture -Name 'nik-test-grandchild' -Units 'grandchild_test'
$null = Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $GrandchildDir, '--no-run') -TimeoutSeconds 300
$grandchildWatch = [System.Diagnostics.Stopwatch]::StartNew()
$grandchildRun = Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $GrandchildDir, '--json', '--timeout', '3') -AllowFailure -TimeoutSeconds 150
$grandchildWatch.Stop()
Assert-True ($grandchildRun.ExitCode -eq 1 -and $grandchildRun.StdOut -match 'timed out' -and $grandchildWatch.Elapsed.TotalSeconds -lt 30) "nik test --timeout also ends a process the test started ($([int]$grandchildWatch.Elapsed.TotalSeconds) s)"

# A test that reports more than once (registered twice) is printed and streamed as failed once
$TwiceDir = New-NikTestFixture -Name 'nik-test-twice' -Units 'twice_test'
$twiceHuman = Invoke-Nik -NikHome $TestHome -Arguments @('test', '-m', $TwiceDir) -AllowFailure
$twiceLines = $twiceHuman.Output -split "`r?`n"
Assert-True ($twiceHuman.ExitCode -eq 1 -and @($twiceLines | Where-Object { $_ -match 'FAIL twice_test\.TTwice\.TestFails' }).Count -eq 1 -and @($twiceLines | Where-Object { $_ -match 'FAIL twice_test\.TTearDownFails\.TestFailsToo' }).Count -eq 1 -and $twiceHuman.Output -match 'Further failure: EAssertionFailedError: twice failure') 'nik test prints FAIL once per test and shows further failures in its output'
$twiceStream = Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $TwiceDir, '--json-stream') -AllowFailure
$twiceEvents = @($twiceStream.StdOut -split "`r?`n" | Where-Object { $_.Trim() -ne '' } | ForEach-Object { $_ | ConvertFrom-Json })
Assert-True (@($twiceEvents | Where-Object { $_.event -eq 'fail' -and $_.id -eq 'twice_test.TTwice.TestFails' }).Count -eq 1) 'nik test --json-stream emits one fail event per test'
$twiceJson = (Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('test', '-m', $TwiceDir, '--json') -AllowFailure).StdOut.Trim() | ConvertFrom-Json
$twiceItem = $twiceJson.tests | Where-Object { $_.id -eq 'twice_test.TTwice.TestFails' }
Assert-True ($twiceJson.summary.failed -eq 1 -and $twiceJson.summary.errors -eq 1 -and $twiceItem.failure.message -eq 'twice failure' -and $twiceItem.output -match 'Further failure') 'nik test --json keeps the first failure of a test and adds further ones to its output'
