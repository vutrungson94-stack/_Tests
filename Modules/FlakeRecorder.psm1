# FlakeRecorder.psm1 - append-only flake ledger helper.
Set-StrictMode -Version 1.0

function Add-FlakeEntry {
    <#
    .SYNOPSIS
        Append a flake record to the project's flake-ledger.json.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$LedgerPath,
        [Parameter(Mandatory)][string]$TestName,
        [string]$Scope = 'unknown',
        [string]$DetectedIn = 'CI',
        [int]$MaxOpenDays = 30,
        [int]$MaxNewPerRolling30Days = 4
    )
    if (-not (Test-Path -LiteralPath $LedgerPath -PathType Leaf)) {
        $ledger = [PSCustomObject]@{ description = 'flake ledger'; maxOpenDays = $MaxOpenDays; maxNewPerRolling30Days = $MaxNewPerRolling30Days; entries = @() }
    } else {
        $ledger = Get-Content -LiteralPath $LedgerPath -Raw -Encoding UTF8 | ConvertFrom-Json
    }
    $today = (Get-Date).ToUniversalTime().ToString('yyyy-MM-dd')
    $id = "f-$([guid]::NewGuid().ToString('N').Substring(0,8))"
    $entry = [PSCustomObject]@{
        id = $id; date = $today; scope = $Scope; test = $TestName
        detectedIn = $DetectedIn; firstOutcome = 'fail'; rerunOutcome = 'pass'
        rootCause = ''; fix = ''; status = 'open'
    }
    $entries = @($ledger.entries) + @($entry)
    $ledger.entries = $entries
    $ledger | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $LedgerPath -Encoding UTF8
    return $id
}

Export-ModuleMember -Function @('Add-FlakeEntry')