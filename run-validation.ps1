
<#
.SYNOPSIS
    Run source validation against every supported language present in a project.

.DESCRIPTION
    Portable validation runner. It first takes an inventory of the source
    languages under the project root, then runs only the checks that can
    actually inspect those files:

      PowerShell  approved verbs, brace balance, box-drawing, strict mode,
                  exported functions, PS 5.1 compatibility
      C#          Roslyn syntax diagnostics
      JavaScript  node --check
      TypeScript  tsc --noEmit through the project's tsconfig
      Python      ast.parse
      Go          gofmt -e
      Rust/Java/VB6  explicit SKIP until an adapter exists

    Anti-vacuity contract: a language that exists but is inspected by zero
    files is a FAILURE, not a pass. A language whose toolchain is missing is
    a SKIP with a printed reason and is never counted in the pass total. A
    project with no supported sources prints a SKIP verdict instead of an
    empty 6/6 report.

    Exit code: 0 = all applicable checks passed (skips allowed), 1 = a real
    failure, 2 = invalid invocation.

.PARAMETER ProjectRoot
    Explicit project root. Auto-detected if omitted.

.PARAMETER Check
    PowerShell check filter: ApprovedVerbs, BraceBalance, BoxDrawing, or * (all).
    Default: *. Other languages always run their own full check.

.PARAMETER Strict
    When set, box-drawing check flags ALL U+2500-U+25FF (not just the
    horizontal subset U+2500-U+257F that actually breaks Import-Module).
#>
param(
    [string]$ProjectRoot = "",
    [string]$Check = "*",
    [switch]$Strict,
    [string]$SarifPath = ""
)

Set-StrictMode -Version 1.0

$ErrorActionPreference = 'Stop'

# --- Resolve paths dynamically ---
$ScriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$ModulePath = Join-Path $ScriptDir 'Helpers/ValidationHelpers.psm1'
$AdapterPath = Join-Path $ScriptDir 'Helpers/ValidationAdapters.psm1'

if (-not (Test-Path -LiteralPath $ModulePath)) {
    Write-Error "ValidationHelpers module not found at: $ModulePath"
    exit 2
}
if (-not (Test-Path -LiteralPath $AdapterPath)) {
    Write-Error "ValidationAdapters module not found at: $AdapterPath"
    exit 2
}

# --- Import modules ---
Remove-Module ValidationHelpers -Force -ErrorAction SilentlyContinue
Import-Module -Name $ModulePath -Force -ErrorAction Stop
Remove-Module ValidationAdapters -Force -ErrorAction SilentlyContinue
Import-Module -Name $AdapterPath -Force -ErrorAction Stop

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
$ProjectRoot = (Resolve-Path -LiteralPath $ProjectRoot).Path

# --- Inventory: which languages exist here? ---
$inventory = Get-SourceInventory -ProjectRoot $ProjectRoot
if ($inventory.Total -eq 0) {
    Write-Host ""
    Write-Host "  Source Validation Report" -ForegroundColor Cyan
    Write-Host "  ========================" -ForegroundColor Cyan
    Write-Host "  Project : $ProjectRoot"
    Write-Host "  Time    : $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"
    Write-Host ""
    Write-Host "  Result  : SKIP - no supported source files found (nothing was validated)" -ForegroundColor Yellow
    Write-Host ""
    exit 0
}

# --- Map PowerShell check filter ---
$includeVerb  = ($Check -eq '*') -or ($Check -eq 'ApprovedVerbs')
$includeBrace = ($Check -eq '*') -or ($Check -eq 'BraceBalance')
$includeBox   = ($Check -eq '*') -or ($Check -eq 'BoxDrawing')

$results = @()

# --- PowerShell checks only when PowerShell sources exist ---
$powershellLanguage = @($inventory.Languages | Where-Object { $_.Name -eq 'powershell' })
if ($powershellLanguage.Count -gt 0) {
    $psResult = Invoke-SourceValidation -ProjectRoot $ProjectRoot `
        -IncludeApprovedVerb:$includeVerb `
        -IncludeBraceBalance:$includeBrace `
        -IncludeBoxDrawing:$includeBox
    $results += @($psResult.Results)
}

# --- Non-PowerShell adapters ---
$results += @(Invoke-LanguageValidation -ProjectRoot $ProjectRoot -Inventory $inventory)

# --- Anti-vacuity: a detected language inspected by zero files is a defect ---
$vacuityFailures = @()
$reported = @{}
foreach ($r in @($results)) {
    if ($r.PSObject.Properties['Skipped'] -and $r.Skipped) { continue }
    if (-not $r.PSObject.Properties['Language']) { continue }
    $language = [string]$r.Language
    if ($reported.ContainsKey($language)) { continue }
    $inventoryLanguage = @($inventory.Languages | Where-Object { $_.Name -eq $language })
    if ($inventoryLanguage.Count -eq 0) { continue }
    if ([int]$r.Scanned -le 0) {
        $reported[$language] = $true
        $vacuityFailures += [PSCustomObject]@{
            File  = $language
            Issue = "inventory found $($inventoryLanguage[0].Count) file(s) but the checker scanned 0"
        }
    }
}
if ($vacuityFailures.Count -gt 0) {
    $results += [PSCustomObject]@{
        Check    = 'SourceDiscovery'
        Pass     = $false
        Count    = $vacuityFailures.Count
        Scanned  = 0
        Skipped  = $false
        Reason   = ''
        Language = ''
        Details  = @($vacuityFailures)
    }
}

# --- Build the combined verdict ---
$advisoryChecks = @('ApprovedVerbs', 'StrictMode')
$pass = 0; $fail = 0; $advisory = 0; $skipped = 0
$warnings = @(); $advisoryMessages = @()
$scannedLanguages = @{}
foreach ($r in @($results)) {
    if ($r.PSObject.Properties['Skipped'] -and $r.Skipped) { $skipped++; continue }
    if ($r.PSObject.Properties['Language'] -and $r.Language) { $scannedLanguages[[string]$r.Language] = $true }
    if ($r.Count -gt 0 -and $r.Check -in $advisoryChecks) {
        $advisory++
        $advisoryMessages += "Found $($r.Count) $($r.Check) finding(s) (advisory)"
        continue
    }
    if ($r.Pass) { $pass++ } else { $fail++; $warnings += "$($r.Check): $($r.Count) issue(s)" }
}
$scannedTotal = 0
foreach ($language in @($inventory.Languages)) {
    if ($scannedLanguages.ContainsKey([string]$language.Name)) { $scannedTotal += [int]$language.Count }
}

$report = [PSCustomObject]@{
    ProjectRoot = $ProjectRoot
    Timestamp   = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
    Inventory   = $inventory
    Summary     = [PSCustomObject]@{
        Pass             = $pass
        Fail             = $fail
        Total            = ($pass + $fail + $advisory)
        Skipped          = $skipped
        Advisory         = $advisory
        Scanned          = $scannedTotal
        Warnings         = @($warnings)
        AdvisoryMessages = @($advisoryMessages)
    }
    Results     = @($results)
}

if ($SarifPath) {
    $sarifModule = Join-Path $ScriptDir 'Modules/SarifReport.psm1'
    Import-Module $sarifModule -Force -Global -DisableNameChecking -ErrorAction Stop
    $findings = @()
    foreach ($r in @($results)) {
        if ($r.PSObject.Properties['Skipped'] -and $r.Skipped) { continue }
        if ($r.Count -le 0) { continue }
        $level = if ($r.Check -in @('ApprovedVerbs', 'StrictMode')) { 'warning' } else { 'error' }
        foreach ($d in @($r.Details)) {
            $message = "$($r.Check) finding"
            if ($d.PSObject.Properties['Error'] -and $d.Error) { $message = [string]$d.Error }
            elseif ($d.PSObject.Properties['Issue'] -and $d.Issue) { $message = [string]$d.Issue }
            elseif ($d.PSObject.Properties['Verb'] -and $d.Verb) { $message = "Unapproved verb '$($d.Verb)' -> $($d.Suggestion)" }
            elseif ($d.PSObject.Properties['ProblemChars'] -and $d.ProblemChars) { $message = "Box-drawing characters: $($d.ProblemChars.Keys -join ', ')" }
            $line = 0
            if ($d.PSObject.Properties['Line'] -and $d.Line) { $line = [int]$d.Line }
            $file = if ($d.PSObject.Properties['File']) { [string]$d.File } else { '' }
            $findings += [PSCustomObject]@{
                RuleId = [string]$r.Check; Level = $level; Message = $message; File = $file; Line = $line
            }
        }
    }
    $null = New-SarifLog -Findings $findings -ToolName 'gtest-source-validation' -OutputPath $SarifPath
    Write-Host "  SARIF   : $SarifPath" -ForegroundColor DarkGray
}

$report | Format-ValidationResult

if ($fail -gt 0) { exit 1 }
exit 0
