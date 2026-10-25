#!/usr/bin/env pwsh
param([int]$MaxJobs = 4, [string]$TestName = "")
Set-StrictMode -Version 1.0

$TestsRoot = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
$ProjectRoot = Split-Path $TestsRoot -Parent

. (Join-Path $PSScriptRoot 'Helpers/Clear-TestArtifacts.ps1')
Clear-TestArtifacts -Root $TestsRoot
Clear-TestArtifacts -Root $ProjectRoot
$ProjectRoot = Split-Path $TestsRoot -Parent
$TestDir = Join-Path $TestsRoot "Tests"
if ($TestName) { $TestDir = Join-Path $TestsRoot "Tests\$TestName.ps1" }
$tests = @(Get-ChildItem $TestDir -Filter "*.Tests.ps1" | Select-Object -ExpandProperty FullName)
if ($tests.Count -eq 0) { Write-Host "[PARALLEL] No test files found" -ForegroundColor Yellow; return }
$jobResults = @()
$running = @()
$completed = @()
$queue = @($tests)
$total = $queue.Count
$nextId = 0
while ($queue.Count -gt 0 -or $running.Count -gt 0) {
    while ($running.Count -lt $MaxJobs -and $queue.Count -gt 0) {
        $test = $queue[0]; $queue = $queue[1..$queue.Count]
        $id = $nextId++; $testName = Split-Path $test -Leaf
        Write-Host "[JOB $id] Start: $testName" -ForegroundColor Cyan
        $job = Start-Job -ScriptBlock { param($p,$t,$root) $global:ScriptRoot = $root; Import-Module Pester -MinimumVersion 5.0.0 -EA Stop -PassThru | Out-Null; $c = [PesterConfiguration]::Default; $c.Run.Path = $t; $c.Run.Exit = $true; $c.Run.PassThru = $true; $r = Invoke-Pester -Configuration $c; $r } -ArgumentList $ProjectRoot, $test, $ProjectRoot
        $running += @{ Job = $job; Id = $id; Name = $testName; Start = Get-Date }
    }
    if ($running.Count -eq 0) { break }
    $completedJobs = $running | Where-Object { $_.Job.State -ne 'Running' }
    foreach ($cj in $completedJobs) {
        $result = Receive-Job $cj.Job -EA SilentlyContinue
        Remove-Job $cj.Job -Force -EA SilentlyContinue
        $duration = [math]::Round(((Get-Date) - $cj.Start).TotalSeconds, 1)
        $passCount = 0; $failCount = 0
        if ($result) { $passCount = @($result | Where-Object { $_.Passed }).Count; $failCount = @($result | Where-Object { -not $_.Passed }).Count }
        $status = if ($failCount -gt 0) { "FAIL ($failCount)" } else { "PASS" }
        Write-Host "[JOB $($cj.Id)] $status | $($cj.Name) | ${duration}s (P:$passCount F:$failCount)" -ForegroundColor $(if($failCount -gt0){'Red'}else{'Green'})
        $jobResults += [PSCustomObject]@{ Name = $cj.Name; Passed = $failCount -eq 0; Duration = $duration; PassCount = $passCount; FailCount = $failCount }
        $completed += $cj
    }
    $running = $running | Where-Object { $_.Job.State -eq 'Running' }
    if ($running.Count -gt 0) { Start-Sleep -Milliseconds 500 }
}
$totalPass = ($jobResults | Where-Object { $_.Passed }).Count
$totalFail = ($jobResults | Where-Object { -not $_.Passed }).Count
Write-Host "`n[PARALLEL] Results: $totalPass passed, $totalFail failed (of $total)" -ForegroundColor $(if($totalFail -gt0){'Red'}else{'Green'})
return $jobResults
