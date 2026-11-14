#Requires -Version 5.1
<#
.SYNOPSIS
    Runs the harness test suite with per-tool process isolation.
.DESCRIPTION
    The tools under test export the SAME command names into the global
    namespace - Write-Log, Write-SubLog, Write-Info, Write-Warn,
    Resolve-SafeColor, Show-Header and more than a dozen others. The harness
    ran every test file in one PowerShell session, so whichever tool imported
    its modules last decided what those commands meant. That made the suite
    order-dependent: Cleanup.Tests.ps1 passed on its own and failed in the
    full run, because another tool's Logging.psm1 had already replaced the
    logger instance the first bootstrap installed.

    Each tool is therefore exercised in its own child process, the same way
    the build tool's own runner isolates its state-sensitive scopes. Grouping
    follows the actual folder layout, not a hardcoded tool name.

    The exit code is the OR of every group: a single failing test in any
    group fails the whole suite. This is the gate the CI job asserts on.
.EXAMPLE
    .\run-suite.ps1
.EXAMPLE
    .\run-suite.ps1 -Group <ToolFolder>
#>
[CmdletBinding()]
param(
    [string[]]$Path,
    [string]$Group,
    [switch]$Quiet
)

Set-StrictMode -Version 1.0
$ErrorActionPreference = 'Stop'

$TestsRoot = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }

. (Join-Path $TestsRoot 'Helpers/Clear-TestArtifacts.ps1')
Clear-TestArtifacts -Root $TestsRoot
Clear-TestArtifacts -Root (Split-Path $TestsRoot -Parent)
if (-not $Path) { $Path = @((Join-Path $TestsRoot 'Tests')) }

# ── Collect the test files ────────────────────────────────────────────────
$files = @()
foreach ($p in $Path) {
    if (Test-Path -LiteralPath $p -PathType Container) {
        $files += @(Get-ChildItem -LiteralPath $p -Filter '*.Tests.ps1' -File -ErrorAction SilentlyContinue)
    } elseif (Test-Path -LiteralPath $p -PathType Leaf) {
        $files += @(Get-Item -LiteralPath $p)
    }
}
if ($files.Count -eq 0) { Write-Host "No test files found."; exit 1 }

# ── Group by the tool each file exercises ─────────────────────────────────
# Group by the folder that owns the Tests directory (the tool root). No tool
# name is hardcoded: a project can be renamed, embedded or moved and the
# isolation still follows the actual layout.
$groups = [ordered]@{}
foreach ($f in $files) {
    $probe = Split-Path $f.FullName -Parent
    $testsDir = $null
    while ($probe -and (Split-Path $probe -Leaf) -and $probe.Length -gt 3) {
        if ((Split-Path $probe -Leaf) -in @('Tests', 'tests')) { $testsDir = $probe; break }
        $probe = Split-Path $probe -Parent
    }
    $ownerRoot = if ($testsDir) { Split-Path $testsDir -Parent } else { Split-Path $f.FullName -Parent }
    $groupName = Split-Path $ownerRoot -Leaf
    if ([string]::IsNullOrWhiteSpace($groupName)) { $groupName = 'suite' }
    if (-not $groups.Contains($groupName)) { $groups[$groupName] = @() }
    $groups[$groupName] += $f.FullName
}

# ── Run each group in its own process ─────────────────────────────────────
$order = @($groups.Keys | Sort-Object)
$totalPassed = 0; $totalFailed = 0; $totalSkipped = 0; $failedGroups = @()

foreach ($g in $order) {
    if ($Group -and $g -ne $Group) { continue }
    $list = $groups[$g]
    if ($list.Count -eq 0) { continue }

    Write-Host ""
    Write-Host ("=== group: " + $g + " (" + $list.Count + " file(s)) ===") -ForegroundColor Cyan

    # The child runs one group and prints a machine-readable summary line.
    # The file list travels through a text file: "pwsh -File" binds only the
    # first value after a named parameter to it, so passing 20 paths on the
    # command line silently ran a single file.
    $child = @'
param([string]$ListFile)
$ProgressPreference = 'SilentlyContinue'
$files = @(Get-Content -LiteralPath $ListFile -Encoding UTF8 | Where-Object { $_ -and (Test-Path -LiteralPath $_) })
$r = Invoke-Pester -Path $files -Output Detailed -PassThru 2>&1
$r | Out-Host
"__SUITE__ files=$($files.Count) passed=$($r.PassedCount) failed=$($r.FailedCount) skipped=$($r.SkippedCount)"
exit $(if ($r.FailedCount -gt 0) { 1 } else { 0 })
'@
    $tempRoot = if ($env:TEMP) { $env:TEMP } elseif ($env:TMPDIR) { $env:TMPDIR } else { [System.IO.Path]::GetTempPath() }
    $childFile = Join-Path $tempRoot ("gtest-group-{0}.ps1" -f $g)
    $listFile = Join-Path $tempRoot ("gtest-group-{0}.files.txt" -f $g)
    Set-Content -LiteralPath $childFile -Value $child -Encoding UTF8
    Set-Content -LiteralPath $listFile -Value $list -Encoding UTF8

    $output = & (Get-Command pwsh).Source -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $childFile -ListFile $listFile 2>&1
    $exit = $LASTEXITCODE
    $output | ForEach-Object { Write-Host $_ }
    Remove-Item -LiteralPath $childFile -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $listFile -Force -ErrorAction SilentlyContinue

    $summary = ($output | Where-Object { "$_" -like '__SUITE__*' } | Select-Object -Last 1)
    if ($summary) {
        if ("$summary" -match 'passed=(\d+) failed=(\d+) skipped=(\d+)') {
            $totalPassed += [int]$Matches[1]; $totalFailed += [int]$Matches[2]; $totalSkipped += [int]$Matches[3]
        }
    } elseif ($exit -ne 0) {
        $totalFailed++
    }
    if ($exit -ne 0) { $failedGroups += $g }
}

Write-Host ""
Write-Host ("=" * 60) -ForegroundColor Cyan
Write-Host ("TOTAL: " + $totalPassed + " passed, " + $totalFailed + " failed, " + $totalSkipped + " skipped") -ForegroundColor $(if ($totalFailed -eq 0) { 'Green' } else { 'Red' })
if ($failedGroups.Count -gt 0) {
    Write-Host ("FAILED GROUPS: " + ($failedGroups -join ', ')) -ForegroundColor Red
    exit 1
}
Write-Host "ALL GROUPS PASSED" -ForegroundColor Green
exit 0
