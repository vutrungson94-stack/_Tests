#!/usr/bin/env pwsh
<#
.SYNOPSIS
    Multi-language test runner.
.DESCRIPTION
    Detects the languages present under a project root and runs each
    language's tests through the _Build plugin SDK.

    The harness used to import a vendored copy of _Build's
    LanguageDetector.psm1 and Loader.psm1 out of _Tests\Modules. Those copies
    were frozen snapshots: the Loader copy could not find the plugin
    directory (the plugins live in _Build\Modules\Plugins, not next to the
    copy), so Register-Plugins registered nothing and the runner silently
    reported "no plugin" for every language. The real modules are used now.
.EXAMPLE
    .\run-multi-lang.ps1 -ListLanguages
.EXAMPLE
    .\run-multi-lang.ps1 -ProjectRoot C:\src\myrepo
#>
[CmdletBinding()]
param(
    [string]$TestName = "",
    [string]$ProjectRoot = '',
    [switch]$ListLanguages,
    [switch]$Coverage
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

Write-Host "  Multi-Language Test Runner" -ForegroundColor Cyan
Write-Host "  ===========================" -ForegroundColor Cyan
Write-Host "  Project : $ProjectRoot"
Write-Host "  Plugins : $buildRoot\Modules\Plugins"
Write-Host ""

$langs = @(Get-DetectedLanguages -SearchRoot $ProjectRoot -State $state)

if ($ListLanguages) {
    Write-Host "  Detected languages:" -ForegroundColor Green
    foreach ($l in $langs) {
        $tool = if ($l.TestTool) { $l.TestTool } else { '(no test tool)' }
        Write-Host "    $($l.Language) -> $tool" -ForegroundColor DarkGray
        if ($l.BuildFile) { Write-Host "        BuildFile: $($l.BuildFile)" -ForegroundColor DarkGray }
    }
    exit 0
}

if ($langs.Count -eq 0) {
    Write-Host "  No supported languages detected." -ForegroundColor Yellow
    exit 0
}

$failures = @()
$ran = 0

foreach ($lang in $langs) {
    if ($TestName -and $lang.Language -notlike "*$TestName*") { continue }
    Write-Host "`n  [$($lang.Language)] Running tests..." -ForegroundColor Cyan
    Write-Host "  " ("-" * 50) -ForegroundColor DarkGray

    $plugin = Resolve-PluginForLanguage -Language $lang.Language
    if ($plugin) {
        $ran++
        $ok = Invoke-PluginTestFor -State $state -Language $lang.Language -ProjectDir $lang.ProjectDir
        if (-not $ok) { $failures += $lang.Language }
    } elseif ($lang.TestTool) {
        # No plugin for this language: fall back to the declared CLI tool.
        $ran++
        Push-Location $lang.ProjectDir
        try {
            Invoke-Expression "$($lang.TestTool)" 2>&1 | Out-Host
            if ($LASTEXITCODE -ne 0) { $failures += $lang.Language }
        } finally { Pop-Location }
    } else {
        Write-Host "    No test tool for $($lang.Language); skipped." -ForegroundColor Yellow
    }
}

Write-Host "`n  ===========================" -ForegroundColor Cyan
if ($ran -eq 0) {
    Write-Host "  No language with a runnable test tool was found." -ForegroundColor Yellow
    exit 1
}
if ($failures.Count -eq 0) {
    Write-Host "  All tests passed ($ran language(s) run)!" -ForegroundColor Green
    exit 0
}
Write-Host "  Failures: $($failures -join ', ') ($ran language(s) run)" -ForegroundColor Red
exit 1
