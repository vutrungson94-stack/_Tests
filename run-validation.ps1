
<#
.SYNOPSIS
    Run all source validation checks on the project.

.DESCRIPTION
    Portable validation runner. Detects project root dynamically, imports
    ValidationHelpers module, runs approved-verb, brace-balance, and
    box-drawing checks, then reports results.
    
    Exit code: 0 = all passed, 1 = any check failed.

.PARAMETER ProjectRoot
    Explicit project root. Auto-detected if omitted.

.PARAMETER Check
    Filter: ApprovedVerbs, BraceBalance, BoxDrawing, or * (all). Default: *.

.PARAMETER Strict
    When set, box-drawing check flags ALL U+2500-U+25FF (not just the
    horizontal subset U+2500-U+257F that actually breaks Import-Module).
#>
param(
    [string]$ProjectRoot = "",
    [string]$Check = "*",
    [switch]$Strict
)

Set-StrictMode -Version 1.0

$ErrorActionPreference = 'Stop'

# --- Resolve paths dynamically ---
$ScriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$ModulePath = Join-Path $ScriptDir 'Helpers/ValidationHelpers.psm1'

if (-not (Test-Path -LiteralPath $ModulePath)) {
    Write-Error "ValidationHelpers module not found at: $ModulePath"
    exit 2
}

# --- Import module ---
Remove-Module ValidationHelpers -Force -ErrorAction SilentlyContinue
Import-Module -Name $ModulePath -Force -ErrorAction Stop

# --- Resolve project root ---
if (-not $ProjectRoot) {
    $ProjectRoot = Get-ProjectRoot -Path $ScriptDir
}
if (-not $ProjectRoot) {
    $ProjectRoot = Split-Path -Parent $ScriptDir
}
if (-not (Test-Path -LiteralPath $ProjectRoot)) {
    Write-Error "Cannot resolve project root from: $ScriptDir"
    exit 2
}

# --- Map check filter ---
$includeVerb   = ($Check -eq '*') -or ($Check -eq 'ApprovedVerbs')
$includeBrace  = ($Check -eq '*') -or ($Check -eq 'BraceBalance')
$includeBox    = ($Check -eq '*') -or ($Check -eq 'BoxDrawing')

# --- Run validation ---
$result = Invoke-SourceValidation -ProjectRoot $ProjectRoot `
    -IncludeApprovedVerb:$includeVerb `
    -IncludeBraceBalance:$includeBrace `
    -IncludeBoxDrawing:$includeBox

# --- Display ---
$result | Format-ValidationResult

# --- Exit code ---
if ($result.Summary.Fail -gt 0) { exit 1 }
exit 0
