<#
.SYNOPSIS
    Regenerate process-baseline.json from the live tree (raise-only ratchet).
#>
param(
    [Parameter(Mandatory)][string]$ToolRoot,
    [switch]$DryRun
)
Set-StrictMode -Version 1.0
$modulePath = Join-Path $PSScriptRoot '..\Helpers\ProcessMetrics.psm1'
Import-Module $modulePath -Force -DisableNameChecking -ErrorAction Stop
$metrics = Get-TestProcessMetrics -ToolRoot $ToolRoot
$floor = [ordered]@{}
foreach ($c in $metrics.Classes) {
    $floor[$c.Class] = [ordered]@{
        minAdoption = [math]::Floor($c.Adoption * 10000) / 10000
        metric = $c.Metric
    }
}
$doc = [ordered]@{
    description = 'Tests process baseline (regenerated)'
    generatedAtUtc = (Get-Date).ToUniversalTime().ToString('o')
    adoptionFloor = $floor
}
$json = $doc | ConvertTo-Json -Depth 10
if ($DryRun) { Write-Host $json; return }
$out = Join-Path $ToolRoot 'process-baseline.json'
Set-Content -LiteralPath $out -Value $json -Encoding UTF8
Write-Host "Regenerated: $out"