# The repository itself: workflows, source files and the defaults of build.ps1

# The release workflow can write to the repository: an action from outside it runs at a fixed commit, since a
# tag can be moved to other code
$unpinnedActions = @(Get-ChildItem -Path (Join-Path $RepoRoot '.github') -Recurse -File -Include '*.yml', '*.yaml' |
    Select-String -Pattern '^\s*(-\s*)?uses:\s*([^\s#]+)' |
    Where-Object { $_.Matches[0].Groups[2].Value -notmatch '^\./' -and $_.Matches[0].Groups[2].Value -notmatch '@[0-9a-f]{40}$' } |
    ForEach-Object { "$($_.Path):$($_.LineNumber) $($_.Matches[0].Groups[2].Value)" })
Assert-True ($unpinnedActions.Count -eq 0) ("Every action from outside the repository is pinned to a commit SHA" +
    $(if ($unpinnedActions.Count -gt 0) { ': ' + ($unpinnedActions -join '; ') } else { '' }))

# A UTF-8 byte order mark switches Free Pascal to {$codepage utf8} for that one unit.
$bomUnits = @(Get-ChildItem -Path ([System.IO.Path]::Combine($RepoRoot, 'src')) -Filter '*.pas' -File -Recurse | Where-Object {
    $head = [System.IO.File]::ReadAllBytes($_.FullName) | Select-Object -First 3
    $head.Count -eq 3 -and $head[0] -eq 0xEF -and $head[1] -eq 0xBB -and $head[2] -eq 0xBF
} | ForEach-Object { $_.Name })
Assert-True ($bomUnits.Count -eq 0) "Pascal units under src/ have no UTF-8 byte order mark (found: $($bomUnits -join ', '))"

& (Join-Path $RepoRoot 'scripts/check-layers.ps1'); Assert-True ($LASTEXITCODE -eq 0) 'The units in src/ keep their layers (scripts/check-layers.ps1)'

$buildPs1Ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $RepoRoot 'build.ps1'), [ref]$null, [ref]$null)
$outDirParam = @($buildPs1Ast.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'OutDir' })[0]
Assert-True ($null -ne $outDirParam -and $outDirParam.DefaultValue.Value -eq '.out') 'build.ps1 stages ZIP, release-notes.md and manifest.json in .out/ by default (separate from .nik/bin/)'

# CI builds with the checked-in nik.lock, runs nik test --locked, and checks the oldest supported compiler
# (AGENTS.md: Free Pascal 3.2.2 and 3.3.1).
$crossTargetsParam = @($buildPs1Ast.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'CrossTargets' })[0]
Assert-True ($null -ne $crossTargetsParam) 'build.ps1 accepts -CrossTargets for cross-compiling additional CLI binaries'
$stageFn = $buildPs1Ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-NikBuildStage' }, $true)
$stageStrings = @(if ($null -ne $stageFn) { $stageFn.FindAll({ param($n) $n -is [System.Management.Automation.Language.StringConstantExpressionAst] }, $true) | ForEach-Object { $_.Value } })
Assert-True ($stageStrings -contains 'build' -and $stageStrings -contains '--locked' -and $stageStrings -contains '--target') 'build.ps1 compiles the CLI with nik build --locked and supports --target'
$unitTestCmd = @($buildPs1Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and (@($n.CommandElements | ForEach-Object { $_.Extent.Text }) -contains 'test') }, $true))
Assert-True ($unitTestCmd.Count -eq 1 -and (@($unitTestCmd[0].CommandElements | ForEach-Object { $_.Extent.Text }) -contains '--locked')) 'build.ps1 runs nik test --locked'
$buildPs1Text = Get-Content -Path (Join-Path $RepoRoot 'build.ps1') -Raw
Assert-True ($buildPs1Text -notmatch '(nik\.protocol\.rpc(\.\w+)?|lsp-protocol)[\\/]test\.ps1') 'build.ps1 runs unit tests via nik test --locked without separate protocol test scripts'
Assert-True ($buildPs1Text -match '\$ProductKey\s*=\s*["'']nikrun-cli["'']') 'build.ps1 uses nikrun-cli as ProductKey'
$zipCall = @($buildPs1Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and (@($n.CommandElements | ForEach-Object { $_.Extent.Text }) -contains 'New-ZipArchive') }, $true))
Assert-True ($zipCall.Count -eq 1 -and ($zipCall[0].Extent.Text -notmatch 'LicenseFile|LICENSE')) 'build.ps1 packages only the CLI binary in the ZIP without LICENSE'

$buildActionText = Get-Content -Path ([System.IO.Path]::Combine($RepoRoot, '.github', 'actions', 'build', 'action.yml')) -Raw
$releaseYmlText  = Get-Content -Path ([System.IO.Path]::Combine($RepoRoot, '.github', 'workflows', 'release.yml')) -Raw
Assert-True ($buildActionText -match 'nikrun-cli-\$\(\$env:VERSION_TAG\)-\*\.zip' -and $buildActionText -match 'name:\s*nikrun-cli-') 'CI build action uses nikrun-cli-* artifact naming'
Assert-True ($releaseYmlText -match 'pattern:\s*nikrun-cli-\*' -and $releaseYmlText -match 'nikrun-cli-\$\{VERSION_TAG\}-release-notes\.md') 'Release workflow downloads nikrun-cli-* artifacts and reads nikrun-cli-*-release-notes.md'

$manifestStagingDir = Join-Path $WorkDir 'build-manifest-only'
New-Item -ItemType Directory -Force -Path $manifestStagingDir | Out-Null
try {
    $dummyZipName = 'nikrun-cli-v0.0.0-test-x86_64-win64.zip'
    [System.IO.File]::WriteAllBytes((Join-Path $manifestStagingDir $dummyZipName), [byte[]]@(80, 75, 5, 6, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
    $null = & (Join-Path $RepoRoot 'build.ps1') -OutDir $manifestStagingDir -Version 'v0.0.0-test' -ManifestOnly -NikPath $NikExe
    Assert-True ($LASTEXITCODE -eq 0 -or $null -eq $LASTEXITCODE) 'build.ps1 -ManifestOnly completes cleanly'
    $stagingManifestPath = Join-Path $manifestStagingDir 'manifest.json'
    $stagingNotesPath = Join-Path $manifestStagingDir 'nikrun-cli-v0.0.0-test-release-notes.md'
    $stagingSchemaPath = Join-Path $manifestStagingDir 'nikrun-cli-v0.0.0-test-nik-yaml-schema.json'
    $stagingCliRefPath = Join-Path $manifestStagingDir 'nikrun-cli-v0.0.0-test-cli-reference.json'
    Assert-True ((Test-Path $stagingManifestPath) -and (Test-Path $stagingNotesPath) -and (Test-Path $stagingSchemaPath) -and (Test-Path $stagingCliRefPath)) 'build.ps1 -ManifestOnly writes manifest.json, release-notes.md, nik-yaml-schema.json, and cli-reference.json into -OutDir'
    $stagingManifest = Get-Content -Path $stagingManifestPath -Raw | ConvertFrom-Json
    Assert-True (
        ($null -ne $stagingManifest.PSObject.Properties['nikrun-cli']) -and
        ($null -eq $stagingManifest.PSObject.Properties['nik']) -and
        ($stagingManifest.'nikrun-cli'.downloads.'x86_64-win64'.url -eq $dummyZipName) -and
        ($stagingManifest.'nikrun-cli'.specs.'release-notes' -eq 'nikrun-cli-v0.0.0-test-release-notes.md') -and
        ($stagingManifest.'nikrun-cli'.specs.'nik-yaml-schema' -eq 'nikrun-cli-v0.0.0-test-nik-yaml-schema.json') -and
        ($stagingManifest.'nikrun-cli'.specs.'cli-reference' -eq 'nikrun-cli-v0.0.0-test-cli-reference.json')
    ) 'build.ps1 -ManifestOnly writes nikrun-cli product key, download entry, release-notes, nik-yaml-schema, and cli-reference specs'
} finally {
    Remove-Item -Path $manifestStagingDir -Recurse -Force -ErrorAction SilentlyContinue
}

$buildYmlText = Get-Content -Path ([System.IO.Path]::Combine($RepoRoot, '.github', 'workflows', 'build.yml')) -Raw
Assert-True ($buildYmlText -match "(?m)^\s+two-stage:\s*'false'\s*$") 'CI builds in single stage for fast feedback'
Assert-True ($releaseYmlText -match "(?m)^\s+two-stage:\s*'true'\s*$") 'Release workflow builds in two stages'
Assert-True ($releaseYmlText -match '(?m)^\s+submodules:\s*recursive\s*$' -and $releaseYmlText -notmatch 'Initialize build-lib Submodule') 'Release publish job checks out submodules recursively via actions/checkout'
Assert-True ($buildYmlText -notmatch 'macos-15-intel' -and $releaseYmlText -notmatch 'macos-15-intel') 'Workflows no longer depend on the slow macos-15-intel runner'
Assert-True ($buildYmlText -match '(?m)^\s+cross_targets:\s*x86_64-darwin\s*$' -and $releaseYmlText -match '(?m)^\s+cross_targets:\s*x86_64-darwin\s*$') 'Workflows cross-compile x86_64-darwin on macos-latest'
Assert-True ($buildYmlText -match '(?m)--profile fpc322\b') 'CI builds and tests the CLI with the fpc322 profile'

$compatHome = Join-Path $WorkDir 'compat-profile-home'
New-Item -ItemType Directory -Force -Path $compatHome | Out-Null
# An empty NIKRUN_HOME and --offline stop before compiling; the error names the SDK version the profile selects.
foreach ($compatRun in @(@('build', $RepoRoot), @('test', $RepoRoot))) {
    $compatRes = Invoke-Nik -NikHome $compatHome -Arguments @($compatRun[0], '-m', $compatRun[1], '--profile', 'fpc322', '--offline', '--json') -AllowFailure
    $compatJson = $compatRes.Output | ConvertFrom-Json
    Assert-True ($compatRes.ExitCode -ne 0 -and $compatJson.error -match 'Compiler `3\.2\.2` not found') "nik $($compatRun[0]) --profile fpc322 selects Free Pascal 3.2.2 ($(Split-Path -Leaf $compatRun[1]))"
}
