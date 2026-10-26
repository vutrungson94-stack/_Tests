#Requires -Version 5.1
<#
.SYNOPSIS
    Runs the generated Build.Tests.ps1 suite against the real _Build module.
.DESCRIPTION
    The harness used to import a vendored copy of _Build's Build.psm1 out of
    _Tests\Modules. That copy was a frozen snapshot and could not even be
    imported on its own. The real module is used now.
#>
param(
    [string]$TestName = 'Build.Tests'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$env:NON_INTERACTIVE = 'true'

$scriptRoot = Split-Path -Parent $PSScriptRoot          # the folder holding _Build/_Sync/_Tests
$toolPaths = Join-Path $PSScriptRoot 'Modules\ToolPaths.psm1'
Import-Module $toolPaths -Force -Global -DisableNameChecking -ErrorAction Stop

$buildModule = Get-ToolModulePath -Tool '_Build' -Module 'Build.psm1'
if (-not $buildModule) { Write-Host "Build.psm1 not found in the _Build tool." -ForegroundColor Red; exit 1 }
$testsFile = Join-Path $PSScriptRoot "Files\$TestName.ps1"
if (-not (Test-Path -LiteralPath $testsFile)) { Write-Host "Tests file not found: $testsFile" -ForegroundColor Red; exit 1 }

Write-Host "Importing Build module..." -ForegroundColor Cyan
Import-Module $buildModule -Force -DisableNameChecking

Write-Host "`nRunning $TestName..." -ForegroundColor Cyan
$result = Invoke-Pester -Path $testsFile -PassThru

Write-Host "`n=== RESULTS ===" -ForegroundColor Cyan
Write-Host ("Passed: " + $result.PassedCount + " / " + $result.TotalCount) -ForegroundColor $(if ($result.FailedCount -eq 0) { 'Green' } else { 'Red' })
Write-Host ("Failed: " + $result.FailedCount)

if ($result.FailedCount -gt 0) {
    foreach ($f in @($result.Failed)) { Write-Host ("  - " + $f.ExpandedPath) -ForegroundColor Red }
    exit 1
}
exit 0
