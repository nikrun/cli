# The command line itself: version, help, export, global options and errors as JSON (without any SDK)
$TestHome = New-TestHome 'cli-home'

# Version & Help
$rawCleanVer = ((Get-Content -Path (Join-Path $RepoRoot 'version.txt') -Raw).Trim() -replace '^v', '')
$expectedCleanVer = [regex]::Escape($rawCleanVer)
$expectedVerPattern = "^nik v$expectedCleanVer-build\.\d+-channel\.(dev|insider|stable)\b"
$ver = Invoke-Nik -NikHome $TestHome -Arguments @('self', 'version')
if ($ver.Output -notmatch $expectedVerPattern) {
    # nik.yaml has no version (version.txt is the only source): a plain 'nik build' reports 0.1.0.
    Write-Host " [HINT] '$($ver.Output)' does not match 'v$rawCleanVer-build.<N>-channel.<dev|insider|stable>'; build with build.ps1 or 'nik build --build-version `"v$rawCleanVer-build.0-channel.dev`"'." -ForegroundColor Yellow
}
Assert-True ($ver.Output -match $expectedVerPattern) 'nik self version prints CLI version tag'
if ($IsWin) {
    Initialize-ResourceProbe
    $embeddedIcons = [NikTest.ResourceProbe]::ExtractIconEx($NikExe, -1, $null, $null, 0)
    Assert-True ($embeddedIcons -ge 1) 'nik.exe embeds the Nikrun icon resource (windows.icon in nik.yaml)'
}

$help = Invoke-Nik -NikHome $TestHome -Arguments @('--help')
Assert-True ($help.Output -match 'COMMANDS' -and $help.Output -match 'init' -and $help.Output -match 'sdk') 'nik --help lists init and sdk commands'

$sdkHelp = Invoke-Nik -NikHome $TestHome -Arguments @('sdk', '--help')
Assert-True ($sdkHelp.Output -match 'install' -and $sdkHelp.Output -match 'update' -and $sdkHelp.Output -notmatch '(?m)^\s+default\s' -and $sdkHelp.Output -match 'uninstall' -and $sdkHelp.Output -match 'info') 'nik sdk --help lists subcommands including update without removed default command'

$cliHelpJsonRes = Invoke-Nik -NikHome $TestHome -Arguments @('help', '--json')
$cliHelpJson = $cliHelpJsonRes.Output | ConvertFrom-Json
$rootCommandNames = @($cliHelpJson.command.commands | ForEach-Object { $_.name })
$expectedCommands = @('init', 'build', 'run', 'test', 'clean', 'inspect', 'pkg', 'sdk', 'lsp', 'dap', 'mcp', 'export', 'help')
$hasAllCommands = (@($expectedCommands | Where-Object { $rootCommandNames -notcontains $_ }).Count -eq 0) -and ($rootCommandNames -notcontains 'completion')
$rootTopicNames = @($cliHelpJson.command.topics | ForEach-Object { $_.name })
$rootFlagsByName = @{}
foreach ($f in @($cliHelpJson.command.flags)) { $rootFlagsByName[$f.name] = $f }
$hasRootFlags = ($rootFlagsByName.ContainsKey('nikrun-home') -and [bool]$rootFlagsByName['nikrun-home'].persistent) -and
                ($rootFlagsByName.ContainsKey('no-color') -and [bool]$rootFlagsByName['no-color'].persistent) -and
                ($rootFlagsByName.ContainsKey('help') -and [bool]$rootFlagsByName['help'].builtIn) -and
                (-not $rootFlagsByName.ContainsKey('version'))
Assert-True ($cliHelpJsonRes.ExitCode -eq 0 -and $cliHelpJson.schemaVersion -eq 1 -and $cliHelpJson.command.name -eq 'nik' -and $hasAllCommands -and ($rootTopicNames -contains 'manifest') -and $hasRootFlags) 'nik help --json exports complete root command tree (with export instead of root completion), help topics, persistent flags, and built-in flags (without version)'

$manifestTopicJsonRes = Invoke-Nik -NikHome $TestHome -Arguments @('help', 'manifest', 'build', '--json')
$manifestTopicJson = $manifestTopicJsonRes.Output | ConvertFrom-Json
Assert-True ($manifestTopicJsonRes.ExitCode -eq 0 -and $manifestTopicJson.success -eq $true -and @($manifestTopicJson.sections).Count -eq 1 -and $manifestTopicJson.sections[0].name -eq 'build') 'nik help manifest build --json returns structured build section reference'

$exportSchemaRes = Invoke-Nik -NikHome $TestHome -Arguments @('export', 'manifest-schema')
$exportSchemaJson = $exportSchemaRes.Output | ConvertFrom-Json
Assert-True ($exportSchemaRes.ExitCode -eq 0 -and $exportSchemaJson.'$id' -eq 'https://nikrun.dev/schemas/nik-v1.schema.json') 'nik export manifest-schema outputs canonical Draft-07 JSON Schema'

$exportCompRes = Invoke-Nik -NikHome $TestHome -Arguments @('export', 'completion', 'bash')
Assert-True ($exportCompRes.ExitCode -eq 0 -and $exportCompRes.Output -match 'complete -F _nik nik') 'nik export completion bash outputs shell completion script'

$sdkInstallHelpJsonRes = Invoke-Nik -NikHome $TestHome -Arguments @('help', 'sdk', 'install', '--json')
$sdkInstallHelpJson = $sdkInstallHelpJsonRes.Output | ConvertFrom-Json
$inheritedFlagNames = @($sdkInstallHelpJson.command.inheritedFlags | ForEach-Object { $_.name })
Assert-True ($sdkInstallHelpJsonRes.ExitCode -eq 0 -and $sdkInstallHelpJson.command.path -eq 'nik sdk install' -and @($sdkInstallHelpJson.command.arguments).Count -ge 1 -and ($inheritedFlagNames -contains 'nikrun-home') -and ($inheritedFlagNames -contains 'no-color')) 'nik help sdk install --json exports subcommand path, arguments, and inherited global flags'

$verJsonRaw = Invoke-Nik -NikHome $TestHome -Arguments @('self', 'version', '--json')
$verJson = $verJsonRaw.Output | ConvertFrom-Json
Assert-True (($verJson.PSObject.Properties.Name -contains 'success') -and $verJson.success -eq $true -and $verJson.name -eq 'nik') 'nik self version --json reports success: true'

# With --json even errors raised outside the command-specific JSON paths stay machine readable:
# one JSON object on stdout, empty stderr, non-zero exit code.
foreach ($jsonErrCase in @(
    @{ Name = 'unknown option'; Args = @('build', '--json', '--bogus'); Pattern = 'unknown flag: --bogus' },
    @{ Name = 'option not supported by the subcommand'; Args = @('run', '--json'); Pattern = 'unknown flag: --json' },
    @{ Name = 'unknown command'; Args = @('frobnicate', '--json'); Pattern = 'unknown command "frobnicate"' }
)) {
    $jsonErrRaw = Invoke-NikSplitStreams -NikHome $TestHome -Arguments $jsonErrCase.Args -AllowFailure
    $jsonErrObj = $null
    try { $jsonErrObj = $jsonErrRaw.StdOut.Trim() | ConvertFrom-Json } catch { }
    Assert-True ($jsonErrRaw.ExitCode -ne 0 -and [string]::IsNullOrWhiteSpace($jsonErrRaw.StdErr) -and $null -ne $jsonErrObj -and $jsonErrObj.success -eq $false -and $jsonErrObj.exitCode -eq $jsonErrRaw.ExitCode -and $jsonErrObj.error -match $jsonErrCase.Pattern) "nik --json reports an $($jsonErrCase.Name) as a JSON object on stdout with empty stderr"
}

# Global options: '--no-color=<bool>' is honored, an empty '--nikrun-home=' is an error, and a '--json'
# after '--' belongs to the program (nik run) and does not switch nik's own errors to JSON.
$colorEnv = @{ FORCE_COLOR = '1'; NO_COLOR = ''; CLICOLOR = '' }
$esc = [string][char]27
$colorOn = Invoke-NikSplitStreams -NikHome $TestHome -NoGlobalArgs -EnvVars $colorEnv -Arguments @('--nikrun-home', $TestHome, 'sdk', 'list')
Assert-True ($colorOn.StdOut.Contains($esc)) 'Test setup: FORCE_COLOR=1 colors the output of nik sdk list'
$colorOffEq = Invoke-NikSplitStreams -NikHome $TestHome -NoGlobalArgs -EnvVars $colorEnv -Arguments @('--nikrun-home', $TestHome, '--no-color=true', 'sdk', 'list') -AllowFailure
Assert-True ($colorOffEq.ExitCode -eq 0 -and -not $colorOffEq.StdOut.Contains($esc) -and $colorOffEq.StdOut -match 'No SDK components installed') 'nik --no-color=true turns colors off like --no-color'
$colorOnEq = Invoke-NikSplitStreams -NikHome $TestHome -NoGlobalArgs -EnvVars $colorEnv -Arguments @('--nikrun-home', $TestHome, '--no-color=false', 'sdk', 'list') -AllowFailure
Assert-True ($colorOnEq.ExitCode -eq 0 -and $colorOnEq.StdOut.Contains($esc)) 'nik --no-color=false keeps colors on'
$colorBad = Invoke-NikSplitStreams -NikHome $TestHome -NoGlobalArgs -EnvVars $colorEnv -Arguments @('--nikrun-home', $TestHome, '--no-color=maybe', 'sdk', 'list') -AllowFailure
Assert-True ($colorBad.ExitCode -eq 2 -and $colorBad.StdErr -match 'invalid value maybe for flag --no-color') 'nik --no-color=maybe is rejected as a usage error'

$emptyHome = Invoke-NikSplitStreams -NikHome $TestHome -NoGlobalArgs -Arguments @('--nikrun-home=', 'sdk', 'list', '--json') -AllowFailure
$emptyHomeObj = $null
try { $emptyHomeObj = $emptyHome.StdOut.Trim() | ConvertFrom-Json } catch { }
Assert-True ($emptyHome.ExitCode -eq 2 -and $null -ne $emptyHomeObj -and $emptyHomeObj.success -eq $false -and $emptyHomeObj.error -match '--nikrun-home requires a directory') 'nik --nikrun-home= (empty) is rejected instead of falling back to ~/.nikrun'

$jsonAfterDash = Invoke-NikSplitStreams -NikHome $TestHome -Arguments @('frobnicate', '--', '--json') -AllowFailure
Assert-True ($jsonAfterDash.ExitCode -ne 0 -and [string]::IsNullOrWhiteSpace($jsonAfterDash.StdOut) -and $jsonAfterDash.StdErr -match 'unknown command "frobnicate"') 'A --json after -- does not turn nik''s own error into JSON'
