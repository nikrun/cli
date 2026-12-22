<#
.SYNOPSIS
    Checks the structure of the units in src/: where they lie and which units they may use.

.DESCRIPTION
    Reads the uses clauses of the interface and the implementation of every unit, without tests, testkits and
    src/runner. An area is a folder src/nik.<area>/ with the units nik.<area> and nik.<area>.<part>; a basic
    unit lies directly in src/. The rules:

    - A unit lies in the folder of its area. A basic unit uses only basic units and nik.process.
    - Units do not use each other in a circle, and neither do areas.
    - nik.protocol.* uses nothing of nik but nik.json and nik.types.
    - Only commands and the units they share write to the terminal or use nik.cmd; commands do not use
      each other.
    - No unit uses a testkit.

    A use that breaks a rule and stays for now is listed in $AllowedUses with the reason. Exits with code 1 on
    violations.

.EXAMPLE
    .\scripts\check-layers.ps1
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$SrcRoot = Join-Path (Split-Path -Parent $PSScriptRoot) 'src'

# '<unit> -> <used unit>' = why it stays. Not counted in the search for circles.
$AllowedUses = [ordered]@{
    'nik.test.coverage -> nik.lsp.index'     = 'coverage finds the units of a project through the index of the language server, which finds tests through nik.test'
    'nik.test.coverage -> nik.lsp.workspace' = 'see nik.lsp.index'
}

# What writes to the terminal or belongs to the commands; units that only commands may use.
$PresentationUnits = @('nik.cli', 'nik.logo', 'nik.stream', 'nik.term')
# The units below nik.cmd that commands share.
$SharedCommandUnits = @('nik.cmd', 'nik.cmd.pipeline', 'nik.cmd.server')

$violations = New-Object System.Collections.Generic.List[string]

function Get-UsedUnits([string]$Path) {
    $source = [IO.File]::ReadAllText($Path)
    # String literals and comments in one pass: each may contain what starts the other
    $source = [regex]::Replace($source, "(?s)'[^'\r\n]*'|\{.*?\}|\(\*.*?\*\)|//[^\r\n]*", ' ')
    foreach ($clause in [regex]::Matches($source, '(?is)\buses\b(.*?);')) {
        foreach ($name in $clause.Groups[1].Value.Split(',')) {
            ($name.Trim() -split '\s')[0].ToLowerInvariant()
        }
    }
}

# Reports each circle found in $Graph (node -> used nodes) as a path.
function Find-Circles($Graph, [string]$What) {
    $state = @{}
    $path = New-Object System.Collections.Generic.List[string]
    function Visit([string]$Node) {
        $state[$Node] = 'open'
        $path.Add($Node)
        foreach ($next in $Graph[$Node]) {
            if (-not $state.ContainsKey($next)) {
                Visit $next
            } elseif ($state[$next] -eq 'open') {
                $circle = @($path.GetRange($path.IndexOf($next), $path.Count - $path.IndexOf($next))) + $next
                $violations.Add("$What use each other: $($circle -join ' -> ')")
            }
        }
        $path.RemoveAt($path.Count - 1)
        $state[$Node] = 'done'
    }
    foreach ($node in $Graph.Keys) {
        if (-not $state.ContainsKey($node)) { Visit $node }
    }
}

function Test-CommandUnit([string]$Unit) {
    return $Unit.StartsWith('nik.cmd.') -and ($SharedCommandUnits -notcontains $Unit)
}

function Test-PresentationUnit([string]$Unit) {
    return ($PresentationUnits -contains $Unit) -or ($SharedCommandUnits -contains $Unit) -or (Test-CommandUnit $Unit)
}

# 1. The units, their area ('' for a basic unit) and what they use
$areas = @(Get-ChildItem $SrcRoot -Directory | Where-Object { ($_.Name -ne 'runner') -and (Test-Path (Join-Path $_.FullName '*.pas')) } |
    ForEach-Object { $_.Name })
$areaOf = @{}
$uses = [ordered]@{}
foreach ($file in Get-ChildItem $SrcRoot -Recurse -Filter '*.pas' | Sort-Object FullName) {
    $folder = $file.DirectoryName.Substring($SrcRoot.Length).TrimStart('\', '/')
    if (($folder -eq 'runner') -or ($file.Name -match '\.test\.pas$|testkit\.pas$')) { continue }
    $unit = $file.BaseName
    # The area with the longest name counts: nik.protocol.rpc.lsp.types belongs to nik.protocol.rpc.lsp
    $area = @($areas | Where-Object { ($unit -eq $_) -or $unit.StartsWith("$_.") } | Sort-Object Length)
    $area = if ($area.Count -gt 0) { $area[-1] } else { '' }
    if ($folder -ne $area) {
        $violations.Add("$($file.Name): expected in src/$area, found in src/$folder")
    }
    $areaOf[$unit] = $area
    $uses[$unit] = @(Get-UsedUnits $file.FullName | Where-Object { $_.StartsWith('nik.') } | Sort-Object -Unique)
}

# 2. Single uses
$usedExceptions = @{}
$unitGraph = [ordered]@{}
$areaGraph = [ordered]@{}
foreach ($unit in $uses.Keys) {
    $area = $areaOf[$unit]
    $areaNode = if ($area) { $area } else { $unit }
    $unitGraph[$unit] = New-Object System.Collections.Generic.List[string]
    if (-not $areaGraph.Contains($areaNode)) {
        $areaGraph[$areaNode] = New-Object System.Collections.Generic.List[string]
    }
    foreach ($used in $uses[$unit]) {
        if ($used.EndsWith('testkit')) {
            $violations.Add("${unit}: must not use the testkit $used")
            continue
        }
        if (-not $areaOf.ContainsKey($used)) {
            $violations.Add("${unit}: uses $used, which is not in src/")
            continue
        }
        if ($AllowedUses.Contains("$unit -> $used")) {
            $usedExceptions["$unit -> $used"] = $true
            continue
        }
        $usedArea = $areaOf[$used]
        if ((-not $area) -and ($unit -ne 'nik') -and $usedArea -and ($usedArea -ne 'nik.process')) {
            $violations.Add("${unit}: a basic unit in src/ must not use $used (move it into the folder of an area)")
        }
        if ($unit.StartsWith('nik.protocol.') -and (-not $used.StartsWith('nik.protocol.')) -and
            (@('nik.json', 'nik.types') -notcontains $used)) {
            $violations.Add("${unit}: a protocol unit must not use $used")
        }
        if ((Test-PresentationUnit $used) -and ($unit -ne 'nik') -and (-not (Test-PresentationUnit $unit))) {
            $violations.Add("${unit}: only commands may use $used")
        }
        if ((Test-CommandUnit $used) -and $unit.StartsWith('nik.cmd')) {
            $violations.Add("${unit}: commands must not use each other ($used)")
        }

        $unitGraph[$unit].Add($used)
        $usedNode = if ($usedArea) { $usedArea } else { $used }
        if (($usedNode -ne $areaNode) -and (-not $areaGraph[$areaNode].Contains($usedNode))) {
            $areaGraph[$areaNode].Add($usedNode)
        }
    }
}

# 3. Circles
Find-Circles $unitGraph 'units'
Find-Circles $areaGraph 'areas'

foreach ($exception in $AllowedUses.Keys) {
    if (-not $usedExceptions.ContainsKey($exception)) {
        $violations.Add("'$exception' is no longer needed in `$AllowedUses of scripts/check-layers.ps1")
    }
}

if ($uses.Count -eq 0) {
    $violations.Add("no units found in $SrcRoot")
}
if ($violations.Count -gt 0) {
    $violations | ForEach-Object { Write-Error $_ -ErrorAction Continue }
    exit 1
}
Write-Host "Layering OK ($($uses.Count) units)"
exit 0
