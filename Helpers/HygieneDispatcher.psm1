# HygieneDispatcher.psm1 - route a target project to its hygiene engine.
Set-StrictMode -Version 1.0

$hygieneAdaptersPath = Join-Path $PSScriptRoot 'HygieneAdapters.psm1'
if (Test-Path -LiteralPath $hygieneAdaptersPath -PathType Leaf) {
    Import-Module $hygieneAdaptersPath -Force -Global -DisableNameChecking -ErrorAction SilentlyContinue
}

function Get-HygieneEngine {
    param([Parameter(Mandatory)][string]$Language)
    switch ($Language.ToLowerInvariant()) {
        'csharp'      { return 'enterprise' }
        'powershell'  { return 'process' }
        'node'        { return 'script' }
        'javascript'  { return 'script' }
        'typescript'  { return 'script' }
        'python'      { return 'script' }
        'go'          { return 'go' }
        'rust'        { return 'rust' }
        'java'        { return 'java' }
        'java-maven'  { return 'java' }
        'java-gradle' { return 'java' }
        default       { return '' }
    }
}

function Invoke-HygieneCheck {
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [Parameter(Mandatory)][string]$Language
    )
    $engine = Get-HygieneEngine -Language $Language
    if (-not $engine) {
        return [PSCustomObject]@{ Language=$Language; Engine=''; Status='SKIP'; Reason="no hygiene engine for language '$Language' yet"; Metrics=$null }
    }
    switch ($engine) {
        'go'   { if (Get-Command Invoke-GoHygiene -ErrorAction SilentlyContinue) { return (Invoke-GoHygiene -ProjectRoot $ProjectRoot) } }
        'rust' { if (Get-Command Invoke-RustHygiene -ErrorAction SilentlyContinue) { return (Invoke-RustHygiene -ProjectRoot $ProjectRoot) } }
        'java' { if (Get-Command Invoke-JavaHygiene -ErrorAction SilentlyContinue) { return (Invoke-JavaHygiene -ProjectRoot $ProjectRoot) } }
    }
    return [PSCustomObject]@{ Language=$Language; Engine=$engine; Status='SKIP'; Reason="hygiene engine '$engine' is not available"; Metrics=$null }
}

Export-ModuleMember -Function @('Get-HygieneEngine', 'Invoke-HygieneCheck')
