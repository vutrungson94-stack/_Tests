#!/usr/bin/env pwsh
# Thin wrapper that runs the harness suite in _Tests/Tests against the sibling
# _Build/_Sync tools. Modes: sequential | parallel | incremental | quality | all.
#
# The self-test gates live elsewhere: run  .\gtest.ps1 -SelfTest  for the seven
# gates (parse / config / imports / hygiene / locales / validation / suite).
# The interactive multi-language menu runner is Tools/Tester.ps1.
param(
    [ValidateSet('sequential','parallel','incremental','quality','all')]
    [string]$Mode = 'sequential',
    [string]$TestName = '',
    [switch]$Coverage,
    [switch]$ExportJUnit
)
Set-StrictMode -Version 1.0

$TestsRoot = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
$ProjectRoot = Split-Path $TestsRoot -Parent
# The project root is the WORKSPACE (the folder that holds _Build/_Sync/_Tests).
# It is published as $global:ProjectRoot for source lookups only. It must NOT
# be published as $global:ScriptRoot: that name means "tool root" to every
# artifact resolver (logs, reports, state, cache, version manifest), so a
# workspace root there makes the tool write outside its own directory.
$global:ProjectRoot = $ProjectRoot
$pester = Get-Module -ListAvailable -Name Pester | Sort-Object Version -Descending | Select-Object -First 1
if (-not $pester -or $pester.Version.Major -lt 5) {
    if (-not (Get-PackageProvider -Name NuGet -ListAvailable -EA SilentlyContinue)) { Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Force -Scope CurrentUser -EA Stop | Out-Null }
    try { Set-PSRepository -Name PSGallery -InstallationPolicy Trusted -EA SilentlyContinue } catch {}
    Install-Module -Name Pester -MinimumVersion 5.0.0 -Force -SkipPublisherCheck -AllowClobber -Scope CurrentUser -EA Stop | Out-Null
}
Import-Module Pester -MinimumVersion 5.0.0 -EA Stop
$testDir = Join-Path $TestsRoot "Tests"
if ($TestName) { $testDir = Join-Path $TestsRoot "Tests\$TestName.ps1" }
if (-not (Test-Path $testDir)) { Write-Error "Test path not found: $testDir"; exit 1 }
$config = [PesterConfiguration]::Default
$config.Run.Path = $testDir
$config.Run.Exit = if ($TestName) { $false } else { $true }
if ($Coverage) {
    $config.CodeCoverage.Enabled = $true
    $config.CodeCoverage.OutputPath = Join-Path $TestsRoot "coverage.xml"
    $config.CodeCoverage.CoveragePercentTarget = 85
    $config.CodeCoverage.InputFiles = @{ Path = Join-Path $ProjectRoot "_Build\Modules"; Items = @() }
}
switch ($Mode) {
    'sequential' {
        if ($TestName) {
            $config.Run.PassThru = $true
            $results = Invoke-Pester -Configuration $config
            Write-Host ("Tests Passed: {0}, Failed: {1}, Skipped: {2}" -f $results.PassedCount, $results.FailedCount, $results.SkippedCount)
        } else {
            $config.Run.PassThru = $true
            $results = Invoke-Pester -Configuration $config
        }
    }
    'parallel' { & (Join-Path $TestsRoot "run-parallel.ps1") }
    'incremental' { $config.Filter.Tag = @('Incremental'); $results = Invoke-Pester -Configuration $config }
    'quality' { $config.CodeCoverage.Enabled = $true; $config.CodeCoverage.CoveragePercentTarget = 85; $config.Run.PassThru = $true; $results = Invoke-Pester -Configuration $config }
    'all' { $config.Run.PassThru = $true; $results = Invoke-Pester -Configuration $config }
}
if ($ExportJUnit -and (Get-Command Convert-PesterToJUnit -EA SilentlyContinue)) {
    $junitPath = Join-Path $TestsRoot "results-junit.xml"
    Convert-PesterToJUnit -PesterResults $results -OutputPath $junitPath
    Write-Host "[JUNIT] Exported to $junitPath" -ForegroundColor Cyan
}
if ($results) { return $results }
