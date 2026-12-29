# Helpers of all end-to-end areas: checks, running nik, test homes and files. test.ps1 loads the scripts of this
# folder before the areas. They only define functions; the functions read the variables test.ps1 sets ($NikExe,
# $RepoRoot, $WorkDir, $IsWin, $HostOs, $HostCpu, ...).

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) {
        throw "Assertion failed: $Message"
    }
    Write-Host " [PASS] $Message" -ForegroundColor Green
}

function Invoke-Nik {
    param(
        [string]$NikHome,
        [string[]]$Arguments,
        [switch]$AllowFailure
    )

    $allArgs = @('--no-color', '--nikrun-home', $NikHome) + $Arguments
    $prevErr = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $outLines = & $NikExe @allArgs 2>&1
    $code = $LASTEXITCODE
    if ($AllowFailure) {
        $global:LASTEXITCODE = 0
    }
    $ErrorActionPreference = $prevErr

    $outText = ($outLines | ForEach-Object { "$_" }) -join "`n"
    if ((-not $AllowFailure) -and ($code -ne 0)) {
        throw "Command failed (exit $code): nik $($Arguments -join ' ')`nOutput:`n$outText"
    }

    return [PSCustomObject]@{
        ExitCode = $code
        Output   = $outText
    }
}

function Invoke-NikSplitStreams {
    param(
        [string]$NikHome,
        [string[]]$Arguments,
        [hashtable]$EnvVars = @{},
        [switch]$AllowFailure,
        # > 0: kill nik and its child processes after this many seconds and fail
        [int]$TimeoutSeconds = 0,
        # Where nik starts; Push-Location does not reach a process started here
        [string]$WorkingDirectory = '',
        # Pass only $Arguments (no --no-color / --nikrun-home in front)
        [switch]$NoGlobalArgs
    )

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $NikExe
    $allArgs = if ($NoGlobalArgs) { @($Arguments) } else { @('--no-color', '--nikrun-home', $NikHome) + $Arguments }
    $escapedArgs = $allArgs | ForEach-Object {
        if ($_ -match '[\s"]') {
            '"' + ($_.Replace('"', '\"')) + '"'
        } else {
            $_
        }
    }
    $psi.Arguments = ($escapedArgs -join ' ')
    $psi.WorkingDirectory = $WorkingDirectory
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true

    foreach ($kv in $EnvVars.GetEnumerator()) {
        $psi.EnvironmentVariables[$kv.Key] = [string]$kv.Value
    }

    $proc = [System.Diagnostics.Process]::Start($psi)
    $stdoutTask = $proc.StandardOutput.ReadToEndAsync()
    $stderrTask = $proc.StandardError.ReadToEndAsync()
    if ($TimeoutSeconds -gt 0) {
        if (-not $proc.WaitForExit($TimeoutSeconds * 1000)) {
            $proc.Kill($true)
            $proc.WaitForExit()
            throw "Command did not finish within $TimeoutSeconds s: nik $($Arguments -join ' ')"
        }
    } else {
        $proc.WaitForExit()
    }
    $stdoutText = $stdoutTask.GetAwaiter().GetResult()
    $stderrText = $stderrTask.GetAwaiter().GetResult()
    $code = $proc.ExitCode

    if ((-not $AllowFailure) -and ($code -ne 0)) {
        throw "Command failed (exit $code): nik $($Arguments -join ' ')`nSTDOUT:`n$stdoutText`nSTDERR:`n$stderrText"
    }

    return [PSCustomObject]@{
        ExitCode = $code
        StdOut   = $stdoutText
        StdErr   = $stderrText
    }
}

function Write-Skip([string]$Message) {
    Write-Host " [SKIP] $Message" -ForegroundColor Yellow
}

# An empty NIKRUN_HOME below the work folder.
function New-TestHome([string]$Name) {
    $path = Join-Path $WorkDir $Name
    New-Item -ItemType Directory -Path $path | Out-Null
    return $path
}

# Copies a sample source from tests/e2e/fixtures (for example 'lsp/AppMain.pas') to a file of the test project.
function Copy-Fixture([string]$Name, [string]$Destination) {
    Copy-Item -LiteralPath ([System.IO.Path]::Combine($RepoRoot, 'tests', 'e2e', 'fixtures', $Name)) -Destination $Destination
}

# The tar of Windows by its full path: Git Bash puts GNU tar first in PATH, which takes 'C:\...' for a remote host and
# writes no ZIP. $null on other systems and without it.
function Get-WindowsTar {
    if (-not $IsWin) { return $null }
    $tar = [System.IO.Path]::Combine($env:SystemRoot, 'System32', 'tar.exe')
    if (Test-Path $tar) { return $tar }
    return $null
}

# Windows only: defines [NikTest.ResourceProbe], which reads the icons and resources of an executable.
function Initialize-ResourceProbe {
    if ('NikTest.ResourceProbe' -as [type]) { return }
    Add-Type -Namespace NikTest -Name ResourceProbe -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("shell32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)] public static extern uint ExtractIconEx(string file, int index, System.IntPtr[] large, System.IntPtr[] small, uint count);
[System.Runtime.InteropServices.DllImport("kernel32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)] public static extern System.IntPtr LoadLibraryEx(string file, System.IntPtr reserved, uint flags);
[System.Runtime.InteropServices.DllImport("kernel32.dll")] public static extern System.IntPtr FindResource(System.IntPtr module, System.IntPtr name, System.IntPtr type);
'@
}
