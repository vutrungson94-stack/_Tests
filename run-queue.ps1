# run-queue.ps1 - resumable work queue for project runs (local workers).
# Usage: pwsh -File run-queue.ps1 -WorkspaceRoot <dir> -Workers 4
# Progress is persisted to TestResults/queue-state.json so a crashed run can resume.
param(
    [string]$WorkspaceRoot = '',
    [int]$Workers = 2,
    [int]$TimeoutSeconds = 300
)
Set-StrictMode -Version 1.0
$ErrorActionPreference = 'Stop'
$here = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
if (-not $WorkspaceRoot) { $WorkspaceRoot = Split-Path -Parent $here }
Import-Module (Join-Path $here 'Modules/WorkspaceRunner.psm1') -Force -DisableNameChecking

$statePath = Join-Path $here 'TestResults/queue-state.json'
$null = New-Item -ItemType Directory -Path (Split-Path $statePath) -Force
$candidates = @(Get-TestProjectCandidate -WorkspaceRoot $WorkspaceRoot)
if ($candidates.Count -eq 0) { Write-Host "No projects found."; exit 0 }

$state = if (Test-Path -LiteralPath $statePath -PathType Leaf) {
    Get-Content -LiteralPath $statePath -Raw -Encoding UTF8 | ConvertFrom-Json
} else { $null }

$pending = @()
if ($state -and $state.Pending) {
    $pending = @($state.Pending)
} else {
    $pending = @($candidates | ForEach-Object { $_.Name })
}

$results = @()
$queue = [System.Collections.Concurrent.ConcurrentQueue[string]]::new()
foreach ($n in $pending) { $queue.Enqueue($n) }
$nameToCandidate = @{}
foreach ($c in $candidates) { $nameToCandidate[$c.Name] = $c }

$workerScript = {
    param($Queue, $NameToCandidate, $GTestPath, $Pwsh, $ReportRoot, $TimeoutSeconds)
    $out = @()
    $item = $null
    while ($Queue.TryDequeue([ref]$item)) {
        $cand = $NameToCandidate[$item]
        if (-not $cand) { continue }
        $rd = Join-Path $ReportRoot ($cand.Name -replace '[^A-Za-z0-9._-]','_')
        $null = New-Item -ItemType Directory -Path $rd -Force
        $args = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{0}" -Project "{1}" -Type {2} -NonInteractive -ReportPath "{3}"' -f $GTestPath, $cand.Path, $cand.Type, $rd
        $proc = Start-Process -FilePath $Pwsh -ArgumentList $args -PassThru -NoNewWindow -RedirectStandardOutput (Join-Path $rd 'stdout.log') -RedirectStandardError (Join-Path $rd 'stderr.log')
        $timedOut = $false
        if (-not $proc.WaitForExit($TimeoutSeconds * 1000)) { $timedOut = $true; Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue }
        $out += [PSCustomObject]@{ Name = $cand.Name; ExitCode = $(if ($timedOut) { 124 } else { $proc.ExitCode }); TimedOut = $timedOut }
    }
    return $out
}

$pwsh = (Get-Command pwsh -ErrorAction SilentlyContinue).Source
if (-not $pwsh) { $pwsh = (Get-Command powershell -ErrorAction Stop).Source }
$gtestPath = Join-Path $here 'gtest.ps1'
$reportRoot = Join-Path $here 'TestResults/queue'
$null = New-Item -ItemType Directory -Path $reportRoot -Force

$jobs = @()
for ($w = 0; $w -lt $Workers; $w++) {
    $jobs += Start-Job -ScriptBlock $workerScript -ArgumentList $queue, $nameToCandidate, $gtestPath, $pwsh, $reportRoot, $TimeoutSeconds
}
$results = @()
foreach ($j in $jobs) {
    $results += Receive-Job -Job $j -Wait -AutoRemoveJob
}

$failed = @($results | Where-Object { $_.ExitCode -ne 0 }).Count
$stateOut = [PSCustomObject]@{
    Pending = @($results | Where-Object { $_.ExitCode -ne 0 } | ForEach-Object { $_.Name })
    Completed = @($results | Where-Object { $_.ExitCode -eq 0 } | ForEach-Object { $_.Name })
    LastRunUtc = (Get-Date).ToUniversalTime().ToString('o')
}
$stateOut | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $statePath -Encoding UTF8

Write-Host "Queue done: $($results.Count) projects, $failed failed."
exit $(if ($failed -gt 0) { 1 } else { 0 })
