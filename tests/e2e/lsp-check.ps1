# nik lsp: running, stopping and queueing the checks of files and of the whole project
$compiler = Get-CompilerHome
if ($null -eq $compiler) {
    Write-Skip 'nik lsp check sessions need a real Free Pascal SDK'
    return
}
$CompilerHome = $compiler.Home
$CompilerVersion = $compiler.FpcVersion

# Shutdown must not wait for a running check. VS Code gives the server 2 s, so a check still
# compiling is stopped. The "compiler" of a mock SDK is a program that hangs on every check (-Cn) of a
# file named main.pas and ends at once for other files.
$LspSleeperDir = Join-Path $WorkDir 'lsp-sleeper'
New-Item -ItemType Directory -Force -Path $LspSleeperDir | Out-Null
@"
program:
  name: sleeper
  entry: sleeper.pas
  toolchain:
    fpc: $CompilerVersion
"@ | Set-Content -Path (Join-Path $LspSleeperDir 'nik.yaml') -Encoding UTF8
Copy-Fixture 'lsp/sleeper.pas' (Join-Path $LspSleeperDir 'sleeper.pas')
$sleeperBuild = Invoke-Nik -NikHome $CompilerHome -Arguments @('build', '--manifest', (Join-Path $LspSleeperDir 'nik.yaml'))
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
$slowCompilers = {
    Get-Process -Name 'ppcslow' -ErrorAction SilentlyContinue | Where-Object { $procPath = $null; try { $procPath = $_.Path } catch { }; $procPath -and ($procPath -eq $slowPpc) }
}
$countSlowCompilers = { @(& $slowCompilers).Count }
# nik lsp also calls the compiler for its version, which ends at once: only a process with a marker file hangs
$slowCompilerHangs = {
    @(& $slowCompilers | Where-Object { Test-Path ([System.IO.Path]::Combine($LspSlowSdkDir, 'bin', "hanging-$($_.Id)")) }).Count -gt 0
}
$sessSlow = Invoke-LspSession -NikHomeDir $LspSlowHome -ProjectPath $LspSlowProj -LogPath '' -Messages @(
    @{ jsonrpc = '2.0'; id = 90; method = 'initialize'; params = @{ processId = $PID; rootUri = (ConvertTo-FileUri $LspSlowProj) } },
    @{ jsonrpc = '2.0'; method = 'initialized'; params = @{} },
    @{ jsonrpc = '2.0'; method = 'textDocument/didOpen'; params = @{ textDocument = @{ uri = (ConvertTo-FileUri $slowMainPas); languageId = 'objectpascal'; version = 1; text = [System.IO.File]::ReadAllText($slowMainPas) } } },
    @{ __waitUntil = $slowCompilerHangs },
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
    @{ __waitUntil = $slowCompilerHangs },
    # Time for a second compiler to appear next to the first one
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
    @(& $slowCompilers | ForEach-Object { $_.Id }) -join ','
}
$sessSlowYield = Invoke-LspSession -NikHomeDir $LspSlowHome -ProjectPath $LspSlowProj -LogPath '' -Messages @(
    @{ jsonrpc = '2.0'; id = 94; method = 'initialize'; params = @{ processId = $PID; rootUri = (ConvertTo-FileUri $LspSlowProj) } },
    @{ jsonrpc = '2.0'; method = 'initialized'; params = @{} },
    @{ jsonrpc = '2.0'; method = 'textDocument/didOpen'; params = @{ textDocument = @{ uri = $slowOtherUri; languageId = 'objectpascal'; version = 1; text = $slowOtherText } } },
    @{ __waitDiagCount = @{ uri = $slowOtherUri; count = 1 } },
    @{ jsonrpc = '2.0'; method = 'textDocument/didSave'; params = @{ textDocument = @{ uri = $slowOtherUri } } },
    @{ __waitDiagCount = @{ uri = $slowOtherUri; count = 2 } },
    @{ __waitUntil = $slowCompilerHangs },
    @{ __run = $slowCompilerIds },
    @{ jsonrpc = '2.0'; method = 'textDocument/didChange'; params = @{ textDocument = @{ uri = $slowOtherUri; version = 2 }; contentChanges = @( @{ text = $slowOtherText + "`n" } ) } },
    @{ __waitDiagCount = @{ uri = $slowOtherUri; count = 3 } },
    @{ __waitUntil = $slowCompilerHangs },
    @{ __run = $slowCompilerIds },
    @{ jsonrpc = '2.0'; id = 95; method = 'shutdown' },
    @{ jsonrpc = '2.0'; method = 'exit' }
)
Assert-True ($sessSlowYield.Exited -and $sessSlowYield.ExitCode -eq 0) 'nik lsp exits cleanly when shut down during a project check'
$yieldBefore = [string]$sessSlowYield.Probes[0]
$yieldAfter = [string]$sessSlowYield.Probes[1]
Assert-True (($yieldBefore -match '^\d+$') -and ($yieldAfter -match '^\d+$') -and ($yieldBefore -ne $yieldAfter)) "nik lsp stops the project check for the check of an edited file and runs it again afterwards (compiler before: $yieldBefore, after: $yieldAfter)"
Assert-True ((& $countSlowCompilers) -eq 0) 'nik lsp stops the project check on shutdown'

# Check on save. Unit B is reached only through the entry (app -> B -> A) and only A is open:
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
    fpc: $CompilerVersion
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

$sessProjOff = Invoke-LspSession -NikHomeDir $CompilerHome -ProjectPath $LspProjDir -LogPath '' -ExtraArgs '--no-project-check' -Messages @(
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
$sessProj = Invoke-LspSession -NikHomeDir $CompilerHome -ProjectPath $LspProjDir -LogPath '' -Messages @(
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

# The compiler reports a unit only when it compiles it. Unit W has a note and is reached only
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
    fpc: $CompilerVersion
"@ | Set-Content -Path (Join-Path $LspKeepDir 'nik.yaml') -Encoding UTF8
@"
program app;
{`$mode objfpc}{`$H+}
uses unitw, unito;
begin
  WriteLn(Seven + Eight);
end.
"@ | Set-Content -Path (Join-Path $LspKeepSrc 'app.pas') -Encoding UTF8
Copy-Fixture 'lsp/unitw.pas' (Join-Path $LspKeepSrc 'unitw.pas')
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
$sessKeep = Invoke-LspSession -NikHomeDir $CompilerHome -ProjectPath $LspKeepDir -LogPath '' -Messages @(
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
    fpc: $CompilerVersion
  build:
    unitPaths: [src]
"@ | Set-Content -Path (Join-Path $LspProjPkgDir 'nik.yaml') -Encoding UTF8
$projPkgA = Join-Path $LspProjPkgSrc 'pkga.pas'
$projUnitAText.Replace('unit unita;', 'unit pkga;') | Set-Content -Path $projPkgA -Encoding UTF8
$projUnitBFixed.Replace('unit unitb;', 'unit pkgb;').Replace('uses unita;', 'uses pkga;').Replace('+ Base;', '+ Base + MissingInPkgB;') | Set-Content -Path (Join-Path $LspProjPkgSrc 'pkgb.pas') -Encoding UTF8
Copy-Fixture 'lsp/pkgb.test.pas' (Join-Path $LspProjPkgSrc 'pkgb.test.pas')
$projPkgAUri = ConvertTo-FileUri $projPkgA
$sessProjPkg = Invoke-LspSession -NikHomeDir $CompilerHome -ProjectPath $LspProjPkgDir -LogPath '' -Messages @(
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
