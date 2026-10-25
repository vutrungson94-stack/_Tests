#!/usr/bin/env pwsh
<#
.SYNOPSIS
    Static analysis gateway.
.DESCRIPTION
    Detects the languages present under a project root and runs each
    language's linter through the _Build plugin SDK.

    Like the multi-language runner, this used a frozen vendored copy of
    _Build's LanguageDetector/Loader, which registered no plugins and
    therefore linted nothing. The real modules are used now.
.EXAMPLE
    .\run-lint.ps1 -ListLinters
.EXAMPLE
    .\run-lint.ps1 -ProjectRoot C:\src\myrepo
#>
[CmdletBinding()]
param(
    [string]$Language = "",
    [string]$ProjectRoot = '',
    [switch]$ListLinters,
    [switch]$Fix
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$TestsRoot = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
$RepoRoot = Split-Path -Parent $TestsRoot
if ([string]::IsNullOrWhiteSpace($ProjectRoot)) { $ProjectRoot = $RepoRoot }

$toolPaths = Join-Path $TestsRoot 'Modules\ToolPaths.psm1'
if (-not (Test-Path -LiteralPath $toolPaths)) { throw "ToolPaths module missing: $toolPaths" }
Import-Module $toolPaths -Force -Global -DisableNameChecking -ErrorAction Stop

$buildRoot = Get-ToolRoot -Tool '_Build'
if (-not $buildRoot) {
    Write-Host "  The _Build tool was not found next to this harness." -ForegroundColor Red
    Write-Host "  Expected: $RepoRoot\_Build" -ForegroundColor Red
    exit 1
}

foreach ($m in @('LanguageDetector.psm1', 'Loader.psm1')) {
    if (-not (Import-ToolModule -Tool '_Build' -Module $m)) {
        Write-Host "  Required module '$m' could not be imported from _Build." -ForegroundColor Red
        exit 1
    }
}

$state = [PSCustomObject]@{ ScriptRoot = $buildRoot; ProjectRoot = $ProjectRoot }
Register-Plugins -State $state
$global:ScriptRoot = $buildRoot

Write-Host "  Static Analysis Gateway" -ForegroundColor Cyan
Write-Host "  =======================" -ForegroundColor Cyan
Write-Host "  Project : $ProjectRoot"
Write-Host ""

$langs = @(Get-DetectedLanguages -SearchRoot $ProjectRoot -State $state)
if ($Language) { $langs = @($langs | Where-Object { $_.Language -eq $Language }) }

if ($ListLinters) {
    Write-Host "  Available linters:" -ForegroundColor Green
    foreach ($l in $langs) {
        $tool = if ($l.LintTool) { $l.LintTool } else { '(none)' }
        Write-Host "    $($l.Language) -> $tool" -ForegroundColor DarkGray
    }
    exit 0
}

$allPassed = $true
$ran = 0
foreach ($lang in $langs) {
    Write-Host "`n  [$($lang.Language)] Linting..." -ForegroundColor Cyan
    $plugin = Resolve-PluginForLanguage -Language $lang.Language
    if ($plugin) {
        $ran++
        $ok = Invoke-PluginLintFor -State $state -Language $lang.Language -ProjectDir $lang.ProjectDir
        if (-not $ok) { $allPassed = $false }
    } elseif ($lang.LintTool) {
        $ran++
        $params = if ($Fix) { @($lang.LintTool.Split(' ') + '--fix') } else { $lang.LintTool.Split(' ') }
        Push-Location $lang.ProjectDir
        try {
            & $params[0] $params[1..$params.Length] 2>&1 | Out-Host
            if ($LASTEXITCODE -ne 0) { $allPassed = $false }
        } finally { Pop-Location }
    } else {
        Write-Host "    No linter for $($lang.Language); skipped." -ForegroundColor Yellow
    }
}

if ($ran -eq 0) {
    Write-Host "`n  No language with a runnable linter was found." -ForegroundColor Yellow
    exit 1
}
if ($allPassed) { Write-Host "`n  All linters passed!" -ForegroundColor Green; exit 0 }
else { Write-Host "`n  Some linters failed." -ForegroundColor Red; exit 1 }
