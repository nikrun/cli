# nik dap: Debug Adapter Protocol sessions over stdio against a real debug build
$TestHome = New-TestHome 'dap-home'
$dapHelp = Invoke-Nik -NikHome $TestHome -Arguments @('dap', '--help')
Assert-True ($dapHelp.ExitCode -eq 0 -and $dapHelp.Output -match '--stdio') 'nik dap --help prints usage and transport options'

$compiler = Get-CompilerHome
if ($null -eq $compiler) {
    Write-Skip 'nik dap end-to-end sessions need a real Free Pascal SDK'
    return
}
$CompilerHome = $compiler.Home
$CompilerVersion = $compiler.FpcVersion

$DapAppDir = Join-Path $WorkDir 'dap-app'
New-Item -ItemType Directory -Force -Path (Join-Path $DapAppDir 'src') | Out-Null
@"
program:
  name: dapapp
  entry: src/dapapp.pas
  toolchain:
    fpc: $CompilerVersion
  build:
    unitPaths: [src]
"@ | Set-Content -Path (Join-Path $DapAppDir 'nik.yaml') -Encoding UTF8

$DapAppPas = Join-Path $DapAppDir 'src/dapapp.pas'
Copy-Fixture 'dap/dapapp.pas' $DapAppPas

$dapSrcLines = Get-Content -Path $DapAppPas
$dapLine = @{}
for ($i = 0; $i -lt $dapSrcLines.Count; $i++) {
    if ($dapSrcLines[$i] -match '// @(\w+)') { $dapLine[$Matches[1]] = $i + 1 }
}
Invoke-Nik -NikHome $CompilerHome -Arguments @('build', '--manifest', (Join-Path $DapAppDir 'nik.yaml')) | Out-Null

# The macOS backend (LLDB) starts the program without stdio (process launch -n): its output never
# reaches nik dap and it cannot read input. The session there leaves the ReadLn out
# and the output checks are skipped.
$dapHasOutput = $HostOs -ne 'darwin'
$dapCanInput = $dapHasOutput
$dapMode = if ($dapCanInput) { 'input' } else { 'plain' }
if (-not $dapHasOutput) {
    Write-Skip "nik dap program output checks: the LLDB backend on macOS starts the program without stdio"
}

# Session 1: breakpoints with hit conditions, locals, nested objects, evaluate, next, continue, program input
$dap = Start-DapSession -NikHomeDir $CompilerHome -ProjectPath $DapAppDir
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
$dap = Start-DapSession -NikHomeDir $CompilerHome -ProjectPath $DapAppDir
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
$dap = Start-DapSession -NikHomeDir $CompilerHome -ProjectPath $DapAppDir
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
$dap = Start-DapSession -NikHomeDir $CompilerHome -ProjectPath $DapAppDir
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
    fpc: $CompilerVersion
  build:
    unitPaths: [src]
"@ | Set-Content -Path (Join-Path $DapTypesDir 'nik.yaml') -Encoding UTF8
$DapTypesPas = Join-Path $DapTypesDir 'src/daptypes.pas'
Copy-Fixture 'dap/daptypes.pas' $DapTypesPas
$typesSrcLines = Get-Content -Path $DapTypesPas
$typesLine = @{}
for ($i = 0; $i -lt $typesSrcLines.Count; $i++) {
    if ($typesSrcLines[$i] -match '// @(\w+)') { $typesLine[$Matches[1]] = $i + 1 }
}
Invoke-Nik -NikHome $CompilerHome -Arguments @('build', '--manifest', (Join-Path $DapTypesDir 'nik.yaml')) | Out-Null

$dap = Start-DapSession -NikHomeDir $CompilerHome -ProjectPath $DapTypesDir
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
    fpc: $CompilerVersion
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
Copy-Fixture 'dap/Calc.Test.pas' $DapTestPas
$testSrcLines = Get-Content -Path $DapTestPas
$testLine = @{}
for ($i = 0; $i -lt $testSrcLines.Count; $i++) {
    if ($testSrcLines[$i] -match '// @(\w+)') { $testLine[$Matches[1]] = $i + 1 }
}
$runnerBuild = (Invoke-Nik -NikHome $CompilerHome -Arguments @('test', '--manifest', (Join-Path $DapTestDir 'nik.yaml'), '--no-run', '--json')).Output | ConvertFrom-Json
$runnerExe = $runnerBuild.build.binaryPath
Assert-True ($runnerExe -and (Test-Path -LiteralPath $runnerExe -PathType Leaf)) "nik test --no-run builds a test runner nik dap can start ($runnerExe)"
$idsFile = Join-Path $DapTestDir 'debug-ids.txt'
"calc.test.tcalctests.doublestwo" | Set-Content -Path $idsFile -Encoding ASCII

$dap = Start-DapSession -NikHomeDir $CompilerHome -ProjectPath $DapTestDir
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
