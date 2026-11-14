#!/usr/bin/env pwsh
<#
.SYNOPSIS
    Run Pester tests from the _Tests/Tests directory.

.DESCRIPTION
    All paths are dynamically calculated from $PSScriptRoot (= _Tests/), NO hardcode.
    - TestsPath  : _Tests/Tests
    - ProjectRoot: parent directory of _Tests/ (= WebUI/)

.PARAMETER TestName
    Optional filename filter (e.g. -TestName SDK.Tests).
    When omitted, runs all .Tests.ps1 files in _Tests/Tests.
#>

param(
    [string]$TestName = "",
    [switch]$Coverage
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Dynamic paths from this file's location
$TestsRoot   = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
$ProjectRoot = Split-Path $TestsRoot -Parent

. (Join-Path $PSScriptRoot 'Helpers/Clear-TestArtifacts.ps1')
Clear-TestArtifacts -Root $TestsRoot
Clear-TestArtifacts -Root $ProjectRoot
$TestsPath   = Join-Path $TestsRoot "Tests"
# The harness' own gate tests live in _Tests/Tests (same directory).

# Ensure $global:ScriptRoot exists (needed by generated tests)
$global:ScriptRoot = $ProjectRoot

# Import Pester 5+
$pester = Get-Module -ListAvailable -Name Pester | Sort-Object Version -Descending | Select-Object -First 1
if (-not $pester -or $pester.Version.Major -lt 5) {
    Write-Host "Installing Pester 5+ (CurrentUser)..." -ForegroundColor Yellow
    if (-not (Get-PackageProvider -Name NuGet -ListAvailable -ErrorAction SilentlyContinue)) {
        Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Force -Scope CurrentUser -ErrorAction Stop | Out-Null
    }
    try { Set-PSRepository -Name 'PSGallery' -InstallationPolicy Trusted -ErrorAction SilentlyContinue } catch {}
    Install-Module -Name Pester -MinimumVersion 5.0.0 -Force -SkipPublisherCheck -AllowClobber -Scope CurrentUser -ErrorAction Stop | Out-Null
}
Import-Module Pester -MinimumVersion 5.0.0 -ErrorAction Stop

# Build test path
$testScript = $TestsPath
if ($TestName) {
    $testScript = Join-Path $TestsPath "$TestName.ps1"
    if (-not (Test-Path $testScript)) {
        Write-Error "Test file not found: $testScript"
        exit 4
    }
} else {
    # Run the test suite from _Tests/Tests.
    $testScript = @($TestsPath)
}

# The tools under test export the SAME command names into the global namespace
# (Write-Log, Write-SubLog, Write-Info, ...). Running every test file in one
# session made the suite order-dependent: Cleanup.Tests.ps1 passed on its own
# and failed in the full run because another tool's Logging.psm1 had already
# replaced the logger instance. The suite runner therefore executes each tool
# in its own child process and reports the OR of the results.
$suiteRunner = Join-Path $TestsRoot 'run-suite.ps1'
if (-not $TestName -and (Test-Path -LiteralPath $suiteRunner)) {
    & $suiteRunner -Path $testScript
    exit $LASTEXITCODE
}

$config = [PesterConfiguration]::Default
$config.Run.Path = $testScript
$config.Run.Exit = $true
# Discover coverage roots from the project layout. No tool folder is named here.
$coveragePaths = @(Get-ChildItem -LiteralPath $ProjectRoot -Directory -ErrorAction SilentlyContinue | Where-Object {
    Test-Path -LiteralPath (Join-Path $_.FullName 'Modules') -PathType Container
} | ForEach-Object { Join-Path $_.FullName 'Modules' })
if ($Coverage -and $coveragePaths.Count -gt 0) {
    $config.CodeCoverage.Enabled = $true
    $config.CodeCoverage.OutputPath = Join-Path $TestsRoot 'coverage.xml'
    $config.CodeCoverage.CoveragePercentTarget = 55
    $config.CodeCoverage.Path = $coveragePaths
    Write-Host ("[COVERAGE] Enabled for: " + (($coveragePaths | ForEach-Object { Split-Path (Split-Path $_ -Parent) -Leaf }) -join ', ')) -ForegroundColor Cyan
} elseif ($Coverage) {
    Write-Host "Coverage skipped: no Modules directory found under $ProjectRoot." -ForegroundColor Yellow
}
Invoke-Pester -Configuration $config

