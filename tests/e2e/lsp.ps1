# nik lsp: sessions over binary stdio (diagnostics, navigation, completion, unsaved buffers, broken workspaces)
$TestHome = New-TestHome 'lsp-home'
$lspHelp = Invoke-Nik -NikHome $TestHome -Arguments @('lsp', '--help')
Assert-True ($lspHelp.ExitCode -eq 0 -and $lspHelp.Output -match '--stdio' -and $lspHelp.Output -match '--socket') 'nik lsp --help prints usage and transport options'

$compiler = Get-CompilerHome
if ($null -eq $compiler) {
    Write-Skip 'nik lsp end-to-end sessions need a real Free Pascal SDK'
    return
}
$CompilerHome = $compiler.Home
$CompilerVersion = $compiler.FpcVersion

New-LspSampleApp -Root $WorkDir -FpcVersion $CompilerVersion
$LspAppDir  = Join-Path $WorkDir 'lsp-app'
$AppMainPas = [System.IO.Path]::Combine($LspAppDir, 'src', 'AppMain.pas')
$GreeterPas = [System.IO.Path]::Combine($WorkDir, 'lsp-dep-pkg', 'src', 'GreeterUnit.pas')

$LspErrDir = Join-Path $WorkDir 'lsp-broken'
New-Item -ItemType Directory -Force -Path $LspErrDir | Out-Null
@"
program:
  name: lsp-broken
  entry: broken_lsp.pas
  toolchain:
    fpc: $CompilerVersion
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

$sess1 = Invoke-LspSession -NikHomeDir $CompilerHome -ProjectPath $LspErrDir -LogPath $lspLogFile -Messages @(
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
    fpc: $CompilerVersion
  build:
    warnings:
      suppress: [5025]
"@ | Set-Content -Path (Join-Path $LspSuppressDir 'nik.yaml') -Encoding UTF8
$SuppressLspPas = Join-Path $LspSuppressDir 'suppress_lsp.pas'
Copy-Fixture 'lsp/suppress_lsp.pas' $SuppressLspPas
$suppressUri = ConvertTo-FileUri $SuppressLspPas
$sess1b = Invoke-LspSession -NikHomeDir $CompilerHome -ProjectPath $LspSuppressDir -LogPath '' -Messages @(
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
    $sess1c = Invoke-LspSession -NikHomeDir $CompilerHome -ProjectPath $LspErrDir -LogPath '' -Messages @(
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
$sess2 = Invoke-LspSession -NikHomeDir $CompilerHome -ProjectPath $LspAppDir -LogPath '' -Messages @(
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

$sess3 = Invoke-LspSession -NikHomeDir $CompilerHome -ProjectPath $LspBadYmlDir -LogPath '' -Messages @(
    @{ jsonrpc = '2.0'; id = 30; method = 'initialize'; params = @{ processId = $PID; rootUri = $badRootUri } },
    @{ jsonrpc = '2.0'; method = 'initialized'; params = @{} },
    @{ jsonrpc = '2.0'; method = 'textDocument/didOpen'; params = @{ textDocument = @{ uri = $legacyUri; languageId = 'objectpascal'; version = 1; text = $legacyText } } },
    @{ jsonrpc = '2.0'; id = 31; method = 'textDocument/documentSymbol'; params = @{ textDocument = @{ uri = $legacyUri } } },
    @{ jsonrpc = '2.0'; id = 32; method = 'shutdown' },
    @{ jsonrpc = '2.0'; method = 'exit' }
)

Assert-True ($sess3.Exited -and $sess3.ExitCode -eq 0) 'nik lsp stays alive and exits cleanly with 0 even when workspace nik.yaml is invalid'
$ymlDiagNotif = @($sess3.Frames | Where-Object { $_.PSObject.Properties['method'] -and $_.method -eq 'textDocument/publishDiagnostics' -and $_.params.uri -match 'nik\.yaml$' })[0]
Assert-True ($null -ne $ymlDiagNotif -and $ymlDiagNotif.params.diagnostics[0].source -eq 'nik.yaml' -and $ymlDiagNotif.params.diagnostics[0].message -match 'use `program`') 'nik lsp publishes helpful error diagnostic directly onto broken nik.yaml'
$fallbackSymResp = @($sess3.Frames | Where-Object { $_.PSObject.Properties['id'] -and $_.id -eq 31 })[0]
Assert-True ($null -ne $fallbackSymResp -and $fallbackSymResp.result[0].name -eq 'LegacyAnswer') 'nik lsp still provides Pascal symbol intelligence via fallback SDK when nik.yaml is broken'

# Session 3a: queued re-checks must not spin the server loop while the workspace is not ready.
# Changing an .inc file queues every open Pascal document; without a usable nik.yaml none of them can start.
$LspIncFile = Join-Path $LspBadYmlSrc 'Shared.inc'
'const SharedValue = 1;' | Set-Content -Path $LspIncFile -Encoding UTF8
$incUri  = ConvertTo-FileUri $LspIncFile
$incText = [System.IO.File]::ReadAllText($LspIncFile)
$sess3a = Invoke-LspSession -NikHomeDir $CompilerHome -ProjectPath $LspBadYmlDir -LogPath '' -Messages @(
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
    Assert-True ($null -ne $noAutoYmlDiag -and $noAutoYmlDiag.params.diagnostics[0].message -match 'Installed Free Pascal Compiler `3\.2\.2` not found' -and $noAutoYmlDiag.params.diagnostics[0].range.start.line -eq 4) 'nik lsp reports missing Compiler diagnostic on toolchain.fpc line of nik.yaml instead of blocking on network download'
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
    Assert-True (($noAutoYmlFrames.Count -ge 3) -and @($noAutoYmlFrames | Where-Object { @($_.params.diagnostics | Where-Object { $_.message -match 'Installed Free Pascal Compiler `3\.2\.2` not found' }).Count -ne 1 }).Count -eq 0) "nik lsp keeps the workspace error on nik.yaml when it is opened and edited (published: $($noAutoYmlMessages -join ' ; '))"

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
    Assert-True ((@($noAutoBadLast | Where-Object { $_ -match 'use `program`' }).Count -eq 1) -and (@($noAutoBadLast | Where-Object { $_ -match 'not found' }).Count -eq 1)) "nik lsp reports an error of the unsaved nik.yaml together with the workspace error (published: $($noAutoBadLast -join ' | '))"
} finally {
    $env:NIKRUN_SDK_INDEX_URL = $prevIdxEnv
}

# Session 4: Live debounced didChange overlay (unsaved buffers), exact %3A client URI preservation, and cross-unit didClose re-validation
$greeterRawUri = (ConvertTo-FileUri $GreeterPas) -replace '^file:///([a-z]):/', 'file:///$1%3A/'
$appEncodedUri = (ConvertTo-FileUri $AppMainPas) -replace '^file:///([a-z]):/', 'file:///$1%3A/'
$greeterDiskText = [System.IO.File]::ReadAllText($GreeterPas)
$brokenInMemoryApp = $appMainText.Replace("WriteLn(BuildGreeting('Nikrun'));", "BrokenUnsavedIdent := 99;")
$brokenInMemoryGreeter = $greeterDiskText.Replace('BuildGreeting', 'BuildGreetingRenamed')

$sess4 = Invoke-LspSession -NikHomeDir $CompilerHome -ProjectPath $LspAppDir -LogPath '' -Messages @(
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
    fpc: $CompilerVersion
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

Copy-Fixture 'lsp/FeatureUnit.pas' (Join-Path $LspCtSrc 'FeatureUnit.pas')

$CtAppPas = Join-Path $LspCtSrc 'CtApp.pas'
Copy-Fixture 'lsp/CtApp.pas' $CtAppPas

$FeaturePas = Join-Path $LspCtSrc 'FeatureUnit.pas'
$ctRootUri = ConvertTo-FileUri $LspCtDir
$ctAppUri  = ConvertTo-FileUri $CtAppPas
$featureUri = ConvertTo-FileUri $FeaturePas
$ctAppText = [System.IO.File]::ReadAllText($CtAppPas)
$featureText = [System.IO.File]::ReadAllText($FeaturePas)
$ctIncompleteDotText = $ctAppText.Replace('  Worker.RunTask;', '  Worker.')

$sess5 = Invoke-LspSession -NikHomeDir $CompilerHome -ProjectPath $LspCtDir -LogPath '' -Messages @(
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
$buildAlpha = Invoke-Nik -NikHome $CompilerHome -Arguments @('build', '--manifest', $ctManifestPath)
Assert-True ($buildAlpha.ExitCode -eq 0) 'nik build compiles CtApp cleanly when FEATURE_ALPHA is defined in nik.yaml'

$ctManifestRaw = [System.IO.File]::ReadAllText($ctManifestPath)
$ctManifestRaw.Replace('FEATURE_ALPHA', 'FEATURE_TYPO') | Set-Content -Path $ctManifestPath -Encoding UTF8

$buildTypo = Invoke-Nik -NikHome $CompilerHome -Arguments @('build', '--manifest', $ctManifestPath) -AllowFailure
Assert-True (($buildTypo.ExitCode -ne 0) -and ($buildTypo.Output -match 'ActiveFeatureValue')) 'nik build invalidates cached .ppu files automatically when nik.yaml defines change without requiring --clean'

$sess6 = Invoke-LspSession -NikHomeDir $CompilerHome -ProjectPath $LspCtDir -LogPath '' -Messages @(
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
