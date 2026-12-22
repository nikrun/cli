# A client for 'nik lsp': sends a list of messages over stdio and collects what the server answers.

function Format-LspFrame([hashtable]$Msg) {
    $json = ConvertTo-Json -InputObject $Msg -Depth 6 -Compress
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
    $header = [System.Text.Encoding]::ASCII.GetBytes("Content-Length: $($bytes.Length)`r`n`r`n")
    $combined = New-Object byte[] ($header.Length + $bytes.Length)
    [System.Buffer]::BlockCopy($header, 0, $combined, 0, $header.Length)
    [System.Buffer]::BlockCopy($bytes, 0, $combined, $header.Length, $bytes.Length)
    return ,$combined
}

function ConvertTo-FileUri([string]$LocalFile) {
    $norm = ([System.IO.Path]::GetFullPath($LocalFile)).Replace('\', '/')
    if ($norm -match '^([A-Za-z]):(.*)$') {
        return "file:///$($Matches[1].ToLowerInvariant()):$($Matches[2])"
    }
    return "file://$norm"
}

function Invoke-LspSession([string]$NikHomeDir, [string]$ProjectPath, [string]$LogPath, [array]$Messages, [string]$ExtraArgs = '') {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $NikExe
    $logArg = if ($LogPath) { " --log-file `"$LogPath`"" } else { '' }
    $extraArg = if ($ExtraArgs) { " $ExtraArgs" } else { '' }
    $psi.Arguments = "--no-color --nikrun-home `"$NikHomeDir`" lsp --stdio -m `"$ProjectPath`"$logArg$extraArg"
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true

    $proc = [System.Diagnostics.Process]::Start($psi)
    $stderrTask = $proc.StandardError.ReadToEndAsync()

    $accum = [System.Collections.Generic.List[byte]]::new()
    $parsedFrames = [System.Collections.Generic.List[object]]::new()
    # Milliseconds between sending a request and parsing its response, by request id
    $sessionSw = [System.Diagnostics.Stopwatch]::StartNew()
    $sentAtMs = @{}
    $responseMs = @{}
    $probeResults = [System.Collections.Generic.List[object]]::new()
    $readBuf = New-Object byte[] 8192
    $state = @{
        ParsePos    = 0
        PendingRead = $proc.StandardOutput.BaseStream.ReadAsync($readBuf, 0, $readBuf.Length)
    }

    $pumpOutput = {
        param([int]$WaitMs)
        while ($null -ne $state.PendingRead) {
            if (-not $state.PendingRead.Wait($WaitMs)) {
                break
            }
            $n = $state.PendingRead.Result
            if ($n -le 0) {
                $state.PendingRead = $null
            } else {
                for ($k = 0; $k -lt $n; $k++) {
                    $accum.Add($readBuf[$k])
                }
                $state.PendingRead = $proc.StandardOutput.BaseStream.ReadAsync($readBuf, 0, $readBuf.Length)
            }

            while ($state.ParsePos -lt $accum.Count) {
                $sep = -1
                for ($i = $state.ParsePos; $i -le ($accum.Count - 4); $i++) {
                    if ($accum[$i] -eq 13 -and $accum[$i + 1] -eq 10 -and $accum[$i + 2] -eq 13 -and $accum[$i + 3] -eq 10) {
                        $sep = $i
                        break
                    }
                }
                if ($sep -lt 0) { break }
                $hdrBytes = $accum.GetRange($state.ParsePos, $sep - $state.ParsePos).ToArray()
                $hdr = [System.Text.Encoding]::ASCII.GetString($hdrBytes)
                if ($hdr -notmatch 'Content-Length:\s*(\d+)') {
                    throw "Invalid LSP frame header: $hdr"
                }
                $len = [int]$Matches[1]
                $bodyStart = $sep + 4
                if (($bodyStart + $len) -gt $accum.Count) { break }
                $bodyBytes = $accum.GetRange($bodyStart, $len).ToArray()
                $jsonBody = [System.Text.Encoding]::UTF8.GetString($bodyBytes)
                $frameObj = $jsonBody | ConvertFrom-Json
                $parsedFrames.Add($frameObj)
                if (($frameObj.PSObject.Properties.Name -contains 'id') -and ($frameObj.PSObject.Properties.Name -notcontains 'method') -and $sentAtMs.ContainsKey([string]$frameObj.id)) {
                    $responseMs[[string]$frameObj.id] = $sessionSw.ElapsedMilliseconds - $sentAtMs[[string]$frameObj.id]
                }
                $state.ParsePos = $bodyStart + $len
            }
            # Drain any immediately buffered bytes without blocking again
            $WaitMs = 0
        }
    }

    # Read the CPU time while the process is still alive (reading it after exit fails on Linux and macOS):
    # just before shutdown is sent, because a fast runner has ended nik lsp by the time the loop is done.
    $cpuSeconds = -1.0
    foreach ($m in $Messages) {
        if ($m -is [hashtable] -and $m['method'] -eq 'shutdown' -and $cpuSeconds -lt 0) {
            try { $cpuSeconds = $proc.TotalProcessorTime.TotalSeconds } catch { }
        }
        if ($m -is [hashtable] -and $m.ContainsKey('__sleepMs')) {
            $proc.StandardInput.BaseStream.Flush()
            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            $targetMs = [int]$m['__sleepMs']
            while ($sw.ElapsedMilliseconds -lt $targetMs) {
                $rem = [Math]::Max(1, [int]($targetMs - $sw.ElapsedMilliseconds))
                & $pumpOutput ([Math]::Min(25, $rem))
            }
        } elseif ($m -is [hashtable] -and $m.ContainsKey('__waitDiagCount')) {
            $proc.StandardInput.BaseStream.Flush()
            $waitCfg   = $m['__waitDiagCount']
            $targetUri = [string]$waitCfg['uri']
            # A file no client opened gets the URI the server builds from the compiler's path: match its end
            $uriPattern = if ($waitCfg.ContainsKey('uriPattern')) { [string]$waitCfg['uriPattern'] } else { '' }
            $minCount  = [int]$waitCfg['count']
            $timeoutMs = if ($waitCfg.ContainsKey('timeoutMs')) { [int]$waitCfg['timeoutMs'] } else { 15000 }
            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            while ($sw.ElapsedMilliseconds -lt $timeoutMs) {
                $matched = @($parsedFrames | Where-Object {
                    $_.PSObject.Properties['method'] -and
                    $_.method -eq 'textDocument/publishDiagnostics' -and
                    ($(if ($uriPattern) { $_.params.uri -match $uriPattern } else { $_.params.uri -eq $targetUri }))
                }).Count
                if ($matched -ge $minCount) {
                    break
                }
                if ($proc.HasExited -and $null -eq $state.PendingRead) {
                    break
                }
                & $pumpOutput 50
            }
        } elseif ($m -is [hashtable] -and $m.ContainsKey('__waitUntil')) {
            # Waits until a check returns true, at most 15 s: how long nik lsp takes to start a compiler depends on the load
            $proc.StandardInput.BaseStream.Flush()
            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            while ((-not (& $m['__waitUntil'])) -and ($sw.ElapsedMilliseconds -lt 15000)) {
                if ($proc.HasExited -and $null -eq $state.PendingRead) {
                    break
                }
                & $pumpOutput 25
            }
        } elseif ($m -is [hashtable] -and $m.ContainsKey('__run')) {
            # Runs a check while the session is open; its result is returned in Probes
            $proc.StandardInput.BaseStream.Flush()
            $probeResults.Add((& $m['__run']))
        } elseif ($m -is [hashtable] -and $m.ContainsKey('__waitPath')) {
            $proc.StandardInput.BaseStream.Flush()
            $targetPath = [string]$m['__waitPath']
            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            while ((-not (Test-Path $targetPath)) -and ($sw.ElapsedMilliseconds -lt 10000)) {
                if ($proc.HasExited -and $null -eq $state.PendingRead) {
                    break
                }
                & $pumpOutput 25
            }
        } else {
            $frm = Format-LspFrame $m
            $proc.StandardInput.BaseStream.Write($frm, 0, $frm.Length)
            if ($m.ContainsKey('id') -and $m.ContainsKey('method')) {
                $proc.StandardInput.BaseStream.Flush()
                $sentAtMs[[string]$m['id']] = $sessionSw.ElapsedMilliseconds
            }
            & $pumpOutput 0
        }
    }

    if ($cpuSeconds -lt 0) {
        try { $cpuSeconds = $proc.TotalProcessorTime.TotalSeconds } catch { }
    }

    $proc.StandardInput.BaseStream.Flush()
    $proc.StandardInput.Close()

    $exitSw = [System.Diagnostics.Stopwatch]::StartNew()
    while ((-not $proc.HasExited) -and ($exitSw.ElapsedMilliseconds -lt 20000)) {
        & $pumpOutput 50
    }
    $exited = $proc.WaitForExit(1000)

    $drainSw = [System.Diagnostics.Stopwatch]::StartNew()
    while (($null -ne $state.PendingRead) -and ($drainSw.ElapsedMilliseconds -lt 5000)) {
        & $pumpOutput 50
    }
    $stderrTask.Wait(5000) | Out-Null
    $stderrText = $stderrTask.Result

    return [PSCustomObject]@{
        Exited     = $exited
        ExitCode   = $proc.ExitCode
        Frames     = $parsedFrames.ToArray()
        Stderr     = $stderrText
        CpuSeconds = $cpuSeconds
        ResponseMs = $responseMs
        Probes     = $probeResults.ToArray()
    }
}

# The program lsp-app (src/AppMain.pas), which uses the package lsp-dep-pkg (src/GreeterUnit.pas) next to it, below
# Root.
function New-LspSampleApp([string]$Root, [string]$FpcVersion) {
    $pkgDir = Join-Path $Root 'lsp-dep-pkg'
    $pkgSrc = Join-Path $pkgDir 'src'
    $appDir = Join-Path $Root 'lsp-app'
    $appSrc = Join-Path $appDir 'src'
    New-Item -ItemType Directory -Force -Path $pkgSrc, $appSrc | Out-Null

    @"
package:
  name: lsp-dep-pkg
  version: 0.1.0
  toolchain:
    fpc: $FpcVersion
  build:
    unitPaths: [src]
"@ | Set-Content -Path (Join-Path $pkgDir 'nik.yaml') -Encoding UTF8

    Copy-Fixture 'lsp/GreeterUnit.pas' (Join-Path $pkgSrc 'GreeterUnit.pas')

    @"
program:
  name: lsp-app
  entry: src/AppMain.pas
  toolchain:
    fpc: $FpcVersion
  build:
    unitPaths: [src]
  dependencies:
    lsp-dep-pkg:
      path: ../lsp-dep-pkg
"@ | Set-Content -Path (Join-Path $appDir 'nik.yaml') -Encoding UTF8

    Copy-Fixture 'lsp/AppMain.pas' (Join-Path $appSrc 'AppMain.pas')
}
