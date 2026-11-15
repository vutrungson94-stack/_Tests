#Requires -Version 5.1
#Requires -Module Pester
# EnterpriseRegression.Tests.ps1
#
# Enterprise Level 5 regression gate. Walks every BUILD STREAM that sits next to
# this harness (discovered by layout: a folder that owns a Modules/ tree, not by
# a hardcoded name) and measures, on the CURRENT code, the three hygiene classes
# the platform claims to keep empty:
#
#   orphanModules      - .psm1 files referenced nowhere else
#   duplicateFunctions - function names defined in more than one file
#   hardcodedPaths     - files building a path with a backslash literal
#
# The envelope is a RATCHET, not a fresh ideal: floors are measured from the
# committed baseline (Tests/enterprise-baseline.json), never from prose in an
# assessment document. A stream may not drop below its measured adoption and may
# not grow its offender count. To go green again after a real regression, the
# offending code is fixed and the floor is raised - never lowered.
#
# Pester runs DISCOVERY and RUN as separate passes: the script body only
# generates the Its and binds -Skip; every value the It bodies read is
# recomputed in the file-level BeforeAll (the same shape Translation.Tests.ps1
# uses), and the data-driven Its get their stream/class through -ForEach.
Set-StrictMode -Version 1.0

Import-Module (Join-Path (Join-Path $PSScriptRoot '..') 'Helpers/ProcessMetrics.psm1') `
    -Force -Global -DisableNameChecking -ErrorAction Stop

# ---- discovery pass: stream list, skip flag, per-It specs --------------------
$script:EraTestsRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$script:EraParent = Split-Path $script:EraTestsRoot -Parent

$discoveryStreams = @(
    Get-ChildItem -LiteralPath $script:EraParent -Directory -Force -ErrorAction SilentlyContinue |
        Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'Modules') -PathType Container } |
        Sort-Object Name
)
$script:EraSkipAll = ($discoveryStreams.Count -lt 2)

$script:EraItSpecs = @()
foreach ($s in $discoveryStreams) {
    foreach ($class in @('orphanModules', 'duplicateFunctions', 'hardcodedPaths')) {
        $script:EraItSpecs += [PSCustomObject]@{ Stream = $s.Name; Class = $class }
    }
}

# ---- run pass (file level) --------------------------------------------------
BeforeAll {
    $script:EraTestsRoot = Split-Path -Parent $PSScriptRoot
    $script:EraParent = Split-Path -Parent $script:EraTestsRoot
    $baselinePath = Join-Path $PSScriptRoot 'enterprise-baseline.json'

    $script:EraStreams = @(
        Get-ChildItem -LiteralPath $script:EraParent -Directory -Force -ErrorAction SilentlyContinue |
            Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'Modules') -PathType Container } |
            Sort-Object Name
    )
    $script:EraBaseline = $null
    if (Test-Path -LiteralPath $baselinePath -PathType Leaf) {
        $script:EraBaseline = Get-Content -LiteralPath $baselinePath -Raw -Encoding UTF8 | ConvertFrom-Json
    }
    $script:EraFindings = @{}
    foreach ($s in $script:EraStreams) {
        $script:EraFindings[$s.Name] = Get-TestProcessMetrics -ToolRoot $s.FullName
    }
}

Describe 'Enterprise L5 regression - one pass per build stream' {
    It 'discovers the sibling build streams by layout (no hardcoded tool names)' -Skip:$script:EraSkipAll {
        Write-Host ("  streams: " + (($script:EraStreams | ForEach-Object { $_.Name }) -join ', '))
        $script:EraStreams.Count | Should -BeGreaterOrEqual 2
    }

    It 'has a measured baseline entry for every discovered stream' -Skip:$script:EraSkipAll {
        $missing = @()
        if (-not $script:EraBaseline) {
            $missing += '<baseline file missing: Tests/enterprise-baseline.json>'
        } else {
            foreach ($s in $script:EraStreams) {
                $entry = $script:EraBaseline.streams.($s.Name)
                if (-not $entry) { $missing += $s.Name }
            }
        }
        if ($missing.Count -gt 0) {
            Write-Host ("  no measured envelope for: " + ($missing -join ', ')) -ForegroundColor Yellow
        }
        $missing.Count | Should -Be 0
    }

    It 'prints the evidence table (adoption, counts, offenders)' -Skip:$script:EraSkipAll {
        foreach ($s in $script:EraStreams) {
            $m = $script:EraFindings[$s.Name]
            Write-Host ("  [" + $s.Name + "]")
            foreach ($c in $m.Classes) {
                Write-Host ("    " + $c.Class + ": " + [math]::Round($c.Adoption * 100, 2) + "% (" + $c.Adopted + "/" + $c.Total + ")")
                foreach ($o in @($c.Offenders)) { Write-Host ("      - " + $o) }
            }
        }
        $true | Should -BeTrue
    }

    # Pester 5 expands data-driven names with <_.Field> (dot path off $_);
    # bare <Field> only resolves against hashtable keys, and $() is empty at
    # discovery time when the title string is built.
    It "[<_.Stream>] <_.Class> stays inside the measured envelope" `
        -ForEach $script:EraItSpecs -Skip:$script:EraSkipAll {
        $streamName = $_.Stream
        $className = $_.Class
        $m = $script:EraFindings[$streamName]
        $c = @($m.Classes | Where-Object { $_.Class -eq $className })[0]
        $spec = $script:EraBaseline.streams.($streamName).$className
        $floor = $spec.minAdoption
        $maxOffenders = $spec.maxOffenders

        $offenderCount = @($c.Offenders).Count
        Write-Host ("    " + $streamName + "/" + $className + ": " + [math]::Round($c.Adoption * 100, 2) + "% vs floor " + $floor + "; offenders " + $offenderCount + " vs ceiling " + $maxOffenders)

        $c.Adoption | Should -BeGreaterOrEqual $floor -Because "$className adoption dropped below the measured floor"
        $offenderCount | Should -BeLessOrEqual $maxOffenders -Because "$className grew past the measured offender ceiling"
    }
}
