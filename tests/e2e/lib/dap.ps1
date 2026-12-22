# A client for 'nik dap': starts a session over stdio, sends requests and waits for responses and events.

function Start-DapSession([string]$NikHomeDir, [string]$ProjectPath) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $NikExe
    $psi.Arguments = "--no-color --nikrun-home `"$NikHomeDir`" dap --stdio"
    $psi.WorkingDirectory = $ProjectPath
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $proc = [System.Diagnostics.Process]::Start($psi)
    $dap = @{
        Proc    = $proc
        Stderr  = $proc.StandardError.ReadToEndAsync()
        Buf     = New-Object byte[] 8192
        Accum   = [System.Collections.Generic.List[byte]]::new()
        Queue   = [System.Collections.Generic.List[object]]::new()
        Output  = [System.Text.StringBuilder]::new()
        Seq     = 0
        Arrived = 0
        Pending = $null
    }
    $dap.Pending = $proc.StandardOutput.BaseStream.ReadAsync($dap.Buf, 0, $dap.Buf.Length)
    return $dap
}

# Reads what nik dap has written so far; output events are collected apart from the queue.
function Read-DapFrames($Dap, [int]$WaitMs) {
    while ($null -ne $Dap.Pending) {
        if (-not $Dap.Pending.Wait($WaitMs)) { break }
        $n = $Dap.Pending.Result
        if ($n -le 0) {
            $Dap.Pending = $null
        } else {
            for ($k = 0; $k -lt $n; $k++) { $Dap.Accum.Add($Dap.Buf[$k]) }
            $Dap.Pending = $Dap.Proc.StandardOutput.BaseStream.ReadAsync($Dap.Buf, 0, $Dap.Buf.Length)
        }
        for (;;) {
            $sep = -1
            for ($i = 0; $i -le ($Dap.Accum.Count - 4); $i++) {
                if ($Dap.Accum[$i] -eq 13 -and $Dap.Accum[$i + 1] -eq 10 -and $Dap.Accum[$i + 2] -eq 13 -and $Dap.Accum[$i + 3] -eq 10) { $sep = $i; break }
            }
            if ($sep -lt 0) { break }
            $hdr = [System.Text.Encoding]::ASCII.GetString($Dap.Accum.GetRange(0, $sep).ToArray())
            if ($hdr -notmatch 'Content-Length:\s*(\d+)') { throw "Invalid DAP frame header: $hdr" }
            $len = [int]$Matches[1]
            if (($sep + 4 + $len) -gt $Dap.Accum.Count) { break }
            $body = [System.Text.Encoding]::UTF8.GetString($Dap.Accum.GetRange($sep + 4, $len).ToArray())
            $Dap.Accum.RemoveRange(0, $sep + 4 + $len)
            $msg = $body | ConvertFrom-Json
            $Dap.Arrived++
            $msg | Add-Member -NotePropertyName Arrival -NotePropertyValue $Dap.Arrived
            if ($msg.type -eq 'event' -and $msg.event -eq 'output') {
                [void]$Dap.Output.Append([string]$msg.body.output)
            } else {
                $Dap.Queue.Add($msg)
            }
        }
        $WaitMs = 0
    }
}

function Send-DapRequest($Dap, [string]$Command, [hashtable]$Arguments) {
    $Dap.Seq++
    $json = ConvertTo-Json -InputObject @{ seq = $Dap.Seq; type = 'request'; command = $Command; arguments = $Arguments } -Depth 8 -Compress
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
    $header = [System.Text.Encoding]::ASCII.GetBytes("Content-Length: $($bytes.Length)`r`n`r`n")
    $Dap.Proc.StandardInput.BaseStream.Write($header, 0, $header.Length)
    $Dap.Proc.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
    $Dap.Proc.StandardInput.BaseStream.Flush()
    return $Dap.Seq
}

# lldb (macOS) starts and loads the program much more slowly on the CI runners, x86_64 most of all.
$dapWaitMs = if ($HostOs -eq 'darwin') { 90000 } else { 30000 }

# Removes and returns the first queued message that matches, waiting for it up to TimeoutMs.
function Wait-DapMessage($Dap, [scriptblock]$Match, [int]$TimeoutMs = $dapWaitMs) {
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    for (;;) {
        for ($i = 0; $i -lt $Dap.Queue.Count; $i++) {
            if (& $Match $Dap.Queue[$i]) {
                $found = $Dap.Queue[$i]
                $Dap.Queue.RemoveAt($i)
                return $found
            }
        }
        if ($sw.ElapsedMilliseconds -ge $TimeoutMs) { return $null }
        if ($null -eq $Dap.Pending) { return $null }
        Read-DapFrames $Dap 50
    }
}

function Wait-DapEvent($Dap, [string]$Name, [int]$TimeoutMs = $dapWaitMs) {
    $isEvent = { param($m) $m.type -eq 'event' -and $m.event -eq $Name }.GetNewClosure()
    return Wait-DapMessage $Dap $isEvent $TimeoutMs
}

function Invoke-DapRequest($Dap, [string]$Command, [hashtable]$Arguments = @{}) {
    $seq = Send-DapRequest $Dap $Command $Arguments
    $isResponse = { param($m) $m.type -eq 'response' -and $m.request_seq -eq $seq }.GetNewClosure()
    return Wait-DapMessage $Dap $isResponse
}

function Wait-DapOutput($Dap, [string]$Pattern, [int]$TimeoutMs = 15000) {
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while (($Dap.Output.ToString() -notmatch $Pattern) -and ($sw.ElapsedMilliseconds -lt $TimeoutMs) -and ($null -ne $Dap.Pending)) {
        Read-DapFrames $Dap 50
    }
    return ($Dap.Output.ToString() -match $Pattern)
}

function Stop-DapSession($Dap) {
    $Dap.Proc.StandardInput.Close()
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ((-not $Dap.Proc.HasExited) -and ($sw.ElapsedMilliseconds -lt 20000)) { Read-DapFrames $Dap 50 }
    if (-not $Dap.Proc.WaitForExit(1000)) {
        $Dap.Proc.Kill()
        return -1
    }
    $Dap.Stderr.Wait(5000) | Out-Null
    return $Dap.Proc.ExitCode
}

# The top frame and its locals of the thread that stopped.
function Get-DapStop($Dap) {
    $threads = Invoke-DapRequest $Dap 'threads'
    $tid = $threads.body.threads[0].id
    $stack = Invoke-DapRequest $Dap 'stackTrace' @{ threadId = $tid; startFrame = 0; levels = 20 }
    $top = $stack.body.stackFrames[0]
    $scopes = Invoke-DapRequest $Dap 'scopes' @{ frameId = $top.id }
    $locals = Invoke-DapRequest $Dap 'variables' @{ variablesReference = $scopes.body.scopes[0].variablesReference }
    return [PSCustomObject]@{ ThreadId = $tid; Frame = $top; Locals = @($locals.body.variables) }
}

function Get-DapChild($Dap, $Variable, [string]$Name) {
    if ($null -eq $Variable -or [int]$Variable.variablesReference -le 0) { return $null }
    $children = Invoke-DapRequest $Dap 'variables' @{ variablesReference = [int]$Variable.variablesReference }
    return @($children.body.variables | Where-Object { $_.name -eq $Name })[0]
}
