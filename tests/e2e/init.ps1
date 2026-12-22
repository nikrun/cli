# nik init: starter projects, template.yaml and rejected names and flags. No program is compiled here.
$TestHome = New-TestHome 'init-home'

# nik init without installed SDK and without --fpc / template.yaml fails cleanly
$EmptyInitDir = Join-Path $WorkDir 'init-no-sdk'
$initNoSdkRes = Invoke-Nik -NikHome $TestHome -Arguments @('init', $EmptyInitDir) -AllowFailure
Assert-True ($initNoSdkRes.ExitCode -ne 0 -and $initNoSdkRes.Output -match 'Cannot determine Free Pascal version') 'nik init fails cleanly when no SDK is installed and no --fpc or template.yaml is given'

# nik init rejects an unsafe project name before it touches the SDK lookup or the file system
$UnsafeInitDir = Join-Path $WorkDir 'init-unsafe-name'
$initBadName = Invoke-Nik -NikHome $TestHome -Arguments @('init', $UnsafeInitDir, '--name', '../../escape') -AllowFailure
Assert-True ($initBadName.ExitCode -ne 0 -and $initBadName.Output -match 'Invalid project name') 'nik init rejects a project name with path traversal (even without an installed SDK)'
Assert-True (-not (Test-Path $UnsafeInitDir)) 'nik init leaves no directory behind when the project name is invalid'

# The projects below need installed SDKs: without --fpc and a template, nik init takes the newest one
foreach ($mock in @($Mock322, $Mock331)) {
    $null = Invoke-Nik -NikHome $TestHome -Arguments @('sdk', 'install', $mock.ZipPath)
}

# nik init & ~/.nikrun/template.yaml tests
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

# ~/.nikrun/template.yaml applied by nik init (--lib and --pkg) + typo validation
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

# nik init: the starter source follows the template's build.mode, --force replaces an existing nik.yml
# instead of adding a second manifest, and the alias flags of one kind can be combined.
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
$initTpManifest = Get-Content -Raw -Path (Join-Path $InitTpDir 'nik.yaml')
Assert-True ($initTpManifest -match '(?m)^\s+mode: tp\s*$' -and $initTpSource -notmatch '\{\$mode') 'nik init leaves the mode of a program (tp from the template) to nik.yaml'

$IsoTemplatePath = Join-Path $WorkDir 'template-iso.yaml'
"schemaVersion: 1`ntemplate:`n  build:`n    mode: iso`n" | Set-Content -Path $IsoTemplatePath -Encoding UTF8
foreach ($isoKind in @('--lib', '--pkg')) {
    $InitIsoDir = Join-Path $WorkDir ('init-iso' + $isoKind)
    $initIso = Invoke-Nik -NikHome $TestHome -Arguments @('init', $InitIsoDir, $isoKind, '--template', $IsoTemplatePath, '--fpc', '3.3.1') -AllowFailure
    Assert-True ($initIso.ExitCode -eq 2 -and $initIso.Output -match "Mode iso.*cannot be used with $isoKind" -and -not (Test-Path $InitIsoDir)) "nik init $isoKind rejects a template with mode iso (exit 2, nothing created)"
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
