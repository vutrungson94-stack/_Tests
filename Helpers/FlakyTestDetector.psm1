
function Find-FlakyTests {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$HistoryPath,
        [double]$Threshold = 0.3
    )

Set-StrictMode -Version 1.0
    if (-not (Test-Path $HistoryPath)) { return @() }
    $history = Get-Content $HistoryPath -Raw | ConvertFrom-Json
    $testGroups = $history | Group-Object Name
    $flaky = @()
    foreach ($group in $testGroups) {
        $total = ($group.Group | Measure-Object -Property Passed -Sum).Sum
        $failed = ($group.Group | Measure-Object -Property Failed -Sum).Sum
        $grandTotal = $total + $failed
        if ($grandTotal -gt 0 -and ($failed / $grandTotal) -gt $Threshold) {
            $flaky += [PSCustomObject]@{ Test = $group.Name; FailRate = $failed / $grandTotal }
        }
    }
    return $flaky
}

function Measure-TestStability {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$TestName,
        [Parameter(Mandatory)][string]$HistoryPath
    )
    if (-not (Test-Path $HistoryPath)) { return 100.0 }
    $history = Get-Content $HistoryPath -Raw | ConvertFrom-Json
    $entries = $history | Where-Object { $_.Name -eq $TestName }
    if (-not $entries) { return 100.0 }
    $total = ($entries | Measure-Object -Property Passed -Sum).Sum
    $failed = ($entries | Measure-Object -Property Failed -Sum).Sum
    $grandTotal = $total + $failed
    if ($grandTotal -eq 0) { return 100.0 }
    return [math]::Round(($total / $grandTotal) * 100, 2)
}

export-modulemember -Function @('Find-FlakyTests', 'Measure-TestStability')
