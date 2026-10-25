#Requires -Version 5.1
<#
.SYNOPSIS
    Runs the harness test suite with per-tool process isolation.
.DESCRIPTION
    The _Build and _Sync tools export the SAME command names into the
    global namespace - Write-Log, Write-SubLog, Write-Info, Write-Warn,
    Resolve-SafeColor, Show-Header and more than a dozen others. The harness
    ran every test file in one PowerShell session, so whichever tool imported
    its modules last decided what those commands meant. That made the suite
    order-dependent: Cleanup.Tests.ps1 passed on its own and failed in the
    full run, because Build.Tests.ps1 had already imported _Build's
    Logging.psm1 and its -Force import removed the instance the _Sync
    bootstrap had installed.

    Each tool is therefore exercised in its own child process, the same way
    _Build's own runner isolates its state-sensitive scopes. The harness
    tests (which touch no tool module) run in a third process.

    The exit code is the OR of every group: a single failing test in any
    group fails the whole suite. This is the gate the CI job asserts on.
.EXAMPLE
    .\run-suite.ps1
.EXAMPLE
    .\run-suite.ps1 -Group _Sync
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
# A file belongs to a tool when it imports that tool's modules. The harness
# own tests (no tool module) form their own group.
$groups = @{ '_Build' = @(); '_Sync' = @(); 'harness' = @() }
foreach ($f in $files) {
    $text = [System.IO.File]::ReadAllText($f.FullName)
    $isBuild = $text -match '_Build'
    $isSync = $text -match '_Sync'
    if ($isBuild -and -not $isSync) { $groups['_Build'] += $f.FullName }
    elseif ($isSync -and -not $isBuild) { $groups['_Sync'] += $f.FullName }
    else { $groups['harness'] += $f.FullName }
}

# ── Run each group in its own process ─────────────────────────────────────
$order = @('_Build', '_Sync', 'harness')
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
