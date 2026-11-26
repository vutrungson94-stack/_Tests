# PathFilters.psm1 - single source of truth for directories that must never be
# scanned for sources, tests or project markers. Both TestRunner.psm1 and
# WorkspaceRunner.psm1 consume this instead of keeping their own copies, so a
# new excluded directory is added in one place.
Set-StrictMode -Version 1.0

$script:StandardSkipPattern = '(^|[\\/])(node_modules|\.git|deps|third-party|vendor|packages|bin|obj|dist|publish-output|build-output|\.vs|\.idea|\.vscode|\.gbuildbot|\.gbuildcache|build-reports|\.venv|venv|__pycache__|\.pytest_cache|target|\.gradle|\.mvn|\.cargo)([\\/]|$)'

function Test-IsSkippedPath {
    <#
    .SYNOPSIS
        Return $true when a path falls inside a standard build/vendor/cache directory.
    #>
    param([Parameter(Mandatory)][string]$Path)
    return [bool]($Path -match $script:StandardSkipPattern)
}

function Get-StandardSkipPattern {
    return $script:StandardSkipPattern
}

Export-ModuleMember -Function @('Test-IsSkippedPath', 'Get-StandardSkipPattern')
