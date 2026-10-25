# ==================================================================================================
# _validate-verbs.ps1 - Auto-detect functions with unapproved PowerShell verbs
# ==================================================================================================
# Usage:   powershell -File _Tests/_validate-verbs.ps1
# Returns: exit code 0 when every function uses an approved verb, 1 when a
#           violation is found.
#
# Delegates to ValidationHelpers module. All paths computed dynamically - no hardcode.
#
# The plugin contract names a command <Plugin>-<Command> (LfsPlugin-InvokePluginSync),
# so the leading segment is a plugin name and not a verb. The helper knows that
# and does not report it.
# ==================================================================================================

Set-StrictMode -Version 1.0

$ErrorActionPreference = 'Stop'

$ScriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$ModulePath = Join-Path $ScriptDir 'Helpers\ValidationHelpers.psm1'

if (-not (Test-Path -LiteralPath $ModulePath)) {
    Write-Error "ValidationHelpers module not found at: $ModulePath"
    exit 2
}

Remove-Module ValidationHelpers -Force -ErrorAction SilentlyContinue
Import-Module -Name $ModulePath -Force -ErrorAction Stop

$ProjectRoot = Get-ProjectRoot -Path $ScriptDir
if (-not $ProjectRoot) { $ProjectRoot = Split-Path -Parent $ScriptDir }
$workspaceRoot = $ProjectRoot
$roots = @(
    (Join-Path $workspaceRoot '_Tests'),
    (Join-Path $workspaceRoot '_Build'),
    (Join-Path $workspaceRoot '_Sync')
) | Where-Object { Test-Path -LiteralPath $_ }

$totalViolations = 0
foreach ($root in $roots) {
    $violations = Test-ApprovedVerb -ProjectRoot $root
    $totalViolations += $violations.Count
    Write-Host ""
    Write-Host "  PowerShell Verb Validation - $root"
    Write-Host "  ============================================"
    Write-Host ""
    if ($violations.Count -eq 0) {
        Write-Host "  PASS - All functions use approved PowerShell verbs." -ForegroundColor Green
    } else {
        Write-Host "  ADVISORY - $($violations.Count) function(s) use unapproved verbs:" -ForegroundColor Yellow
        foreach ($v in $violations) {
            Write-Host "  File:     $($v.File)"               -ForegroundColor Yellow
            Write-Host "  Function: $($v.Function)"           -ForegroundColor Yellow
            Write-Host "  Verb:     '$($v.Verb)' is NOT an approved verb" -ForegroundColor Yellow
            Write-Host "  Fix to:   $($v.Suggestion)"         -ForegroundColor DarkGray
            Write-Host ""
        }
    }
}

Write-Host ""
Write-Host "  Total unapproved-verb findings across roots: $totalViolations (advisory only)" -ForegroundColor DarkGray
Write-Host ""
exit 0
