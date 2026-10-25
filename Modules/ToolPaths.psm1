#Requires -Version 5.1
# ToolPaths.psm1 - single source for locating the sibling tools (_Build, _Sync)
# that this test harness exercises.
#
# _Tests used to carry a vendored copy of ten modules from _Build and _Sync
# plus a copy of all seven locale catalogs - 1.09 MB of code that was
# byte-identical or 98% identical to the originals, never updated, and whose
# four largest copies could not even be imported (their sibling modules were
# not vendored with them). Meanwhile the test files in Files/ already
# imported the real modules straight out of _Build and _Sync.
#
# The harness now consumes the real modules. This module is the one place
# that knows where they live, so a relocation is a one-line change.

$script:ToolRoot = Split-Path -Parent $PSScriptRoot   # .../backup
$script:RepoRoot = Split-Path -Parent $script:ToolRoot  # .../  (parent of backup)

function Get-ToolRoot {
    <#
    .SYNOPSIS
        Returns the absolute path of a sibling tool (_Build, _Sync).
    .DESCRIPTION
        Returns $null when the tool is not present next to this harness, so
        callers can degrade with a clear message instead of failing with a
        path error.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Tool)

Set-StrictMode -Version 1.0
    # Search a few plausible roots so the harness works whether it lives
    # inside the backup folder or next to the tools at the workspace root.
    $roots = @($script:ToolRoot, $script:RepoRoot, (Split-Path -Parent $script:RepoRoot))
    foreach ($root in $roots) {
        if ([string]::IsNullOrWhiteSpace($root)) { continue }
        $candidate = Join-Path $root $Tool
        if (Test-Path -LiteralPath $candidate -PathType Container) {
            return (Resolve-Path -LiteralPath $candidate).Path
        }
    }
    return $null
}

function Get-ToolModulePath {
    <#
    .SYNOPSIS
        Returns the absolute path of a module inside a sibling tool.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Tool,
        [Parameter(Mandatory)][string]$Module
    )
    $root = Get-ToolRoot -Tool $Tool
    if (-not $root) { return $null }
    $path = Join-Path (Join-Path $root 'Modules') $Module
    if (Test-Path -LiteralPath $path -PathType Leaf) { return $path }
    return $null
}

function Import-ToolModule {
    <#
    .SYNOPSIS
        Imports a module from a sibling tool into the global scope.
    .DESCRIPTION
        Returns $true on success. A missing tool or module is reported, not
        thrown: a harness that exercises two tools must still be able to run
        the checks for the tool it does have.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Tool,
        [Parameter(Mandatory)][string]$Module,
        [switch]$Quiet
    )
    $path = Get-ToolModulePath -Tool $Tool -Module $Module
    if (-not $path) {
        if (-not $Quiet) { Write-Warning "Module '$Module' not found in tool '$Tool'." }
        return $false
    }
    try {
        Import-Module $path -Force -Global -DisableNameChecking -ErrorAction Stop
        return $true
    } catch {
        if (-not $Quiet) { Write-Warning "Failed to import '$path': $($_.Exception.Message)" }
        return $false
    }
}

function Get-ToolLocalePath {
    <#
    .SYNOPSIS
        Returns the absolute path of a locale catalog inside a sibling tool.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Tool,
        [Parameter(Mandatory)][string]$Locale
    )
    $root = Get-ToolRoot -Tool $Tool
    if (-not $root) { return $null }
    $path = Join-Path (Join-Path $root 'Locales') "$Locale.json"
    if (Test-Path -LiteralPath $path -PathType Leaf) { return $path }
    return $null
}

Export-ModuleMember -Function @('Get-ToolRoot','Get-ToolModulePath','Import-ToolModule','Get-ToolLocalePath')
