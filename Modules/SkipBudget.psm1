# SkipBudget.psm1 - explicit skip budgets for target projects.
#
# A skip is honest only while it is small, owned and temporary. A project may
# commit `skip-budget.json` with the maximum number of skipped tests and an
# expiry date. The runner fails the run when the budget is exceeded or stale;
# without the file nothing is enforced (and the report still carries the skip
# reason).
Set-StrictMode -Version 1.0

function Get-SkipBudget {
    <#
    .SYNOPSIS
        Read the project-owned skip-budget.json, or return $null.
    #>
    param([Parameter(Mandatory)][string]$ProjectRoot)

    $path = Join-Path $ProjectRoot 'skip-budget.json'
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    return (Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json)
}

function Test-SkipBudget {
    <#
    .SYNOPSIS
        Check one normalized run result against the project's skip budget.
    #>
    param(
        [Parameter(Mandatory)]$RunResult,
        [Parameter(Mandatory)]$Budget
    )

    if ($Budget.PSObject.Properties['expires'] -and $Budget.expires) {
        $expires = [datetime]::MinValue
        if ([datetime]::TryParse([string]$Budget.expires, [ref]$expires) -and $expires.Date -lt (Get-Date).Date) {
            return [PSCustomObject]@{
                Passed = $false; Enforced = $true
                Reason = "skip budget expired on $($Budget.expires)"
            }
        }
    }

    $skipped = 0
    if ($RunResult.PSObject.Properties['SkipReason'] -and $RunResult.SkipReason) {
        $skipped = 1
    } elseif ($RunResult.PSObject.Properties['CountsParsed'] -and $RunResult.CountsParsed -and
        $RunResult.PSObject.Properties['Skipped'] -and $null -ne $RunResult.Skipped) {
        $skipped = [int]$RunResult.Skipped
    }

    $maxSkipped = 0
    if ($Budget.PSObject.Properties['maxSkippedTests']) { $maxSkipped = [int]$Budget.maxSkippedTests }
    if ($skipped -gt $maxSkipped) {
        return [PSCustomObject]@{
            Passed = $false; Enforced = $true
            Reason = "$skipped skipped test(s) exceed the budget of $maxSkipped"
        }
    }
    return [PSCustomObject]@{ Passed = $true; Enforced = $true; Reason = 'within skip budget' }
}

Export-ModuleMember -Function @('Get-SkipBudget', 'Test-SkipBudget')
