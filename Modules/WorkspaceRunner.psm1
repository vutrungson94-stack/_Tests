# WorkspaceRunner.psm1 - discover projects and run gtest across a workspace.
#
# `gtest -All` is the workspace entry point. Discovery is deliberately
# conservative: a top-level folder with exactly one project marker is one
# project (even when the marker is under src/); a folder with several marker
# roots is split into those roots (a multi-project workspace has BCTC and CheckExcel); a folder with
# no marker but with *.Tests.ps1 is a PowerShell project. Vendor/binary folders
# without any marker are ignored.
Set-StrictMode -Version 1.0

$pathFiltersPath = Join-Path (Split-Path -Parent $PSScriptRoot) '..\Helpers\PathFilters.psm1'
if (Test-Path -LiteralPath $pathFiltersPath -PathType Leaf) {
    Import-Module $pathFiltersPath -Force -Global -DisableNameChecking -ErrorAction SilentlyContinue
}

$testRunnerPath = Join-Path $PSScriptRoot 'TestRunner.psm1'
if (Test-Path -LiteralPath $testRunnerPath -PathType Leaf) {
    Import-Module $testRunnerPath -Force -Global -DisableNameChecking -ErrorAction Stop
}

$changeDetectorPath = Join-Path $PSScriptRoot 'ChangeDetector.psm1'
if (Test-Path -LiteralPath $changeDetectorPath -PathType Leaf) {
    Import-Module $changeDetectorPath -Force -Global -DisableNameChecking -ErrorAction SilentlyContinue
}

function Get-TestProjectMarker {
    param([Parameter(Mandatory)][string]$Directory)

    $markerPatterns = @('*.csproj', '*.sln', '*.slnx', 'package.json', 'pyproject.toml',
        'requirements.txt', 'go.mod', 'Cargo.toml', 'pom.xml', 'build.gradle')
    $files = @(Get-ChildItem -LiteralPath $Directory -File -ErrorAction SilentlyContinue)
    $markers = @()
    foreach ($file in $files) {
        foreach ($pattern in $markerPatterns) {
            if ($file.Name -like $pattern) { $markers += $file.Name; break }
        }
    }
    return @($markers)
}

function Get-TestProjectCandidate {
    <#
    .SYNOPSIS
        Discover project roots under a workspace.
    #>
    param(
        [Parameter(Mandatory)][string]$WorkspaceRoot,
        [string[]]$Exclude = @('_Tests', 'build-reports', 'logs'),
        [string[]]$Include = @()
    )

    $root = (Get-Item -LiteralPath $WorkspaceRoot).FullName
    $excludeSegments = @($Exclude)
    $candidates = @()

    foreach ($top in @(Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue)) {
        if ($top.Name -in $Exclude) { continue }
        $markerDirs = @()
        $queue = New-Object System.Collections.Queue
        $queue.Enqueue([PSCustomObject]@{ Path = $top.FullName; Depth = 0 })
        while ($queue.Count -gt 0) {
            $item = $queue.Dequeue()
            $markers = @(Get-TestProjectMarker -Directory $item.Path)
            if ($markers.Count -gt 0) {
                $markerDirs += $item.Path
                continue
            }
            if ($item.Depth -ge 3) { continue }
            foreach ($child in @(Get-ChildItem -LiteralPath $item.Path -Directory -ErrorAction SilentlyContinue)) {
                if ($child.Name -in $excludeSegments) { continue }
                if (Get-Command Test-IsSkippedPath -ErrorAction SilentlyContinue) {
                    if (Test-IsSkippedPath -Path $child.FullName) { continue }
                }
                $queue.Enqueue([PSCustomObject]@{ Path = $child.FullName; Depth = ($item.Depth + 1) })
            }
        }

        $roots = @()
        if ($markerDirs.Count -eq 1) {
            $roots = @($top.FullName)
        } elseif ($markerDirs.Count -gt 1) {
            $roots = @($markerDirs)
        } else {
            $psTests = @(Get-ChildItem -LiteralPath $top.FullName -Recurse -File -Filter '*.Tests.ps1' -ErrorAction SilentlyContinue)
            if ($psTests.Count -gt 0) { $roots = @($top.FullName) }
        }

        foreach ($projectPath in $roots) {
            $relative = $projectPath.Substring($root.Length) -replace '^[\\/]+', ''
            $name = ($relative -replace '[\\/]', '_')
            $type = Get-ProjectTestType -ProjectDir $projectPath
            if (-not $type -or $type -eq 'unknown') { $type = 'powershell' }
            $candidates += [PSCustomObject]@{
                Name   = $name
                Path   = $projectPath
                Type   = $type
            }
        }
    }

    if ($Include.Count -gt 0) {
        $candidates = @($candidates | Where-Object {
            $name = $_.Name
            $matched = $false
            foreach ($pattern in $Include) { if ($name -like $pattern) { $matched = $true; break } }
            $matched
        })
    }
    return @($candidates | Sort-Object Name)
}

function Stop-TestProcessTree {
    param([Parameter(Mandatory)][int]$ProcessId)

    if ($env:OS -eq 'Windows_NT') {
        & taskkill.exe /PID $ProcessId /T /F 2>$null | Out-Null
    } else {
        # Kill the whole process tree on POSIX: children first, then the parent.
        $childIds = @()
        if (Get-Command pgrep -ErrorAction SilentlyContinue) {
            $childIds = @(& pgrep -P $ProcessId 2>$null)
        }
        foreach ($cid in $childIds) {
            if ($cid -match '^\d+$') { Stop-TestProcessTree -ProcessId ([int]$cid) }
        }
        try { Stop-Process -Id $ProcessId -Force -ErrorAction SilentlyContinue } catch { }
        if (Get-Command pkill -ErrorAction SilentlyContinue) {
            & pkill -P $ProcessId 2>$null | Out-Null
        }
    }
}

function Start-WorkspaceProject {
    param(
        [Parameter(Mandatory)]$Candidate,
        [Parameter(Mandatory)][string]$ReportRoot,
        [Parameter(Mandatory)][string]$GTestPath,
        [Parameter(Mandatory)][string]$Pwsh,
        [switch]$Coverage
    )

    $safeName = $Candidate.Name -replace '[^A-Za-z0-9._-]', '_'
    $reportDir = Join-Path $ReportRoot $safeName
    $null = New-Item -ItemType Directory -Path $reportDir -Force
    Get-ChildItem -LiteralPath $reportDir -Filter 'gtest-*.*' -File -ErrorAction SilentlyContinue |
        Remove-Item -Force -ErrorAction SilentlyContinue
    $stdoutPath = Join-Path $reportDir 'stdout.log'
    $stderrPath = Join-Path $reportDir 'stderr.log'

    $coverageFlag = if ($Coverage) { ' -Coverage' } else { '' }
    $arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{0}" -Project "{1}" -Type {2} -NonInteractive -ReportPath "{3}"{4}' -f `
        $GTestPath, $Candidate.Path, $Candidate.Type, $reportDir, $coverageFlag
    $process = Start-Process -FilePath $Pwsh -ArgumentList $arguments -PassThru -NoNewWindow `
        -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath
    return [PSCustomObject]@{
        Candidate  = $Candidate
        Process    = $process
        ReportDir  = $reportDir
        StdoutPath = $stdoutPath
        StderrPath = $stderrPath
        Started    = Get-Date
    }
}

function Complete-WorkspaceProject {
    param(
        [Parameter(Mandatory)]$Job,
        [int]$TimeoutSeconds = 0
    )

    $timedOut = $false
    if ($TimeoutSeconds -gt 0) {
        $elapsedMs = ((Get-Date) - $Job.Started).TotalMilliseconds
        $remainingMs = [int][math]::Max(0, ($TimeoutSeconds * 1000) - $elapsedMs)
        if (-not $Job.Process.WaitForExit($remainingMs)) {
            $timedOut = $true
            Stop-TestProcessTree -ProcessId $Job.Process.Id
            $null = $Job.Process.WaitForExit(5000)
        }
    } else {
        $Job.Process.WaitForExit()
    }
    $Job.Process.Refresh()
    $exitCode = if ($timedOut) { 124 } else { [int]$Job.Process.ExitCode }

    $report = $null
    $reportFile = Get-ChildItem -LiteralPath $Job.ReportDir -Filter 'gtest-*.json' -File -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if ($reportFile) {
        try { $report = Get-Content -LiteralPath $reportFile.FullName -Raw -Encoding UTF8 | ConvertFrom-Json } catch { $report = $null }
    }
    $passed = $null; $failed = $null; $skipped = $null; $skipReason = ''
    if ($report) {
        $passed = $report.counts.passed
        $failed = $report.counts.failed
        $skipped = $report.counts.skipped
        $skipReason = [string]$report.skipReason
    }
    $status = if ($timedOut) { 'TIMEOUT' } elseif ($exitCode -eq 0) {
        if ($skipReason) { 'SKIP' } else { 'PASS' }
    } else { 'FAIL' }

    $result = [PSCustomObject]@{
        Name          = $Job.Candidate.Name
        Type          = $Job.Candidate.Type
        ExitCode      = $exitCode
        Passed        = $passed
        Failed        = $failed
        Skipped       = $skipped
        Status        = $status
        TimedOut      = $timedOut
        SkipReason    = $skipReason
        ReportPath    = $(if ($reportFile) { $reportFile.FullName } else { '' })
        StdoutPath    = $Job.StdoutPath
        StderrPath    = $Job.StderrPath
    }

    $passText = if ($null -ne $passed) { [string]$passed } else { '-' }
    $failText = if ($null -ne $failed) { [string]$failed } else { '-' }
    $skipText = if ($null -ne $skipped) { [string]$skipped } else { '-' }
    $color = if ($status -eq 'PASS') { 'Green' } elseif ($status -eq 'SKIP') { 'Yellow' } else { 'Red' }
    Write-Host ("  {0,-30} {1,-10} {2,4}  {3,5} {4,5} {5,5}  {6}" -f `
        $Job.Candidate.Name, $Job.Candidate.Type, $exitCode, $passText, $failText, $skipText, $status) -ForegroundColor $color
    if ($status -in @('FAIL', 'TIMEOUT')) {
        $tail = @(Get-Content -LiteralPath $Job.StdoutPath -Tail 5 -ErrorAction SilentlyContinue)
        foreach ($line in $tail) { Write-Host ("      " + $line) -ForegroundColor DarkGray }
        if ($timedOut) { Write-Host ("      timeout after $TimeoutSeconds second(s); process tree killed") -ForegroundColor Red }
    }
    return $result
}

function Invoke-WorkspaceRun {
    <#
    .SYNOPSIS
        Run gtest for every discovered project and aggregate the results.
    .DESCRIPTION
        Each project runs in its own pwsh process with its own report directory.
        -Parallel N starts up to N projects at once; a batch is finalized in
        order, so each project still gets its own timeout and report. A timeout
        kills the process tree and records TIMEOUT instead of hanging the
        workspace. The parent aggregates the JSON reports and exits 1 when any
        project fails or times out.
    #>
    param(
        [Parameter(Mandatory)][string]$WorkspaceRoot,
        [string[]]$Exclude = @('_Tests', 'build-reports', 'logs'),
        [string[]]$Include = @(),
        [int]$TimeoutSeconds = 0,
        [int]$Parallel = 1,
        [switch]$Changed,
        [string]$BaseRef = '',
        [string]$ReportRoot = '',
        [switch]$Coverage
    )

    $scriptRoot = Split-Path -Parent $PSScriptRoot
    $gtestPath = Join-Path $scriptRoot 'gtest.ps1'
    $pwsh = (Get-Command pwsh -ErrorAction SilentlyContinue).Source
    if (-not $pwsh) { $pwsh = (Get-Command powershell -ErrorAction Stop).Source }
    if (-not $ReportRoot) { $ReportRoot = Join-Path $scriptRoot 'TestResults/workspace' }
    if (-not (Test-Path -LiteralPath $ReportRoot -PathType Container)) {
        $null = New-Item -ItemType Directory -Path $ReportRoot -Force
    }
    if ($Parallel -lt 1) { $Parallel = 1 }

    $candidates = @(Get-TestProjectCandidate -WorkspaceRoot $WorkspaceRoot -Exclude $Exclude -Include $Include)
    if ($Changed) {
        if (-not (Get-Command Get-ChangedTestProject -ErrorAction SilentlyContinue)) {
            throw 'ChangeDetector.psm1 is unavailable'
        }
        $changeState = Get-ChangedTestProject -Candidates $candidates -BaseRef $BaseRef
        foreach ($name in @($changeState.Unversioned)) { Write-Host "  SKIP (unversioned): $name" -ForegroundColor Yellow }
        foreach ($name in @($changeState.Unchanged)) { Write-Host "  SKIP (no changes): $name" -ForegroundColor DarkGray }
        $candidates = @($changeState.Candidates)
    }
    Write-Host ""
    Write-Host "  Workspace: $((Get-Item -LiteralPath $WorkspaceRoot).FullName)" -ForegroundColor Cyan
    Write-Host "  Projects : $($candidates.Count) (parallel=$Parallel)" -ForegroundColor Cyan
    Write-Host ""

    $queue = New-Object System.Collections.Queue
    foreach ($candidate in $candidates) { $queue.Enqueue($candidate) }
    $results = @()
    while ($queue.Count -gt 0) {
        $batch = @()
        while ($batch.Count -lt $Parallel -and $queue.Count -gt 0) { $batch += $queue.Dequeue() }
        $jobs = @()
        foreach ($candidate in $batch) {
            try {
                $jobs += Start-WorkspaceProject -Candidate $candidate -ReportRoot $ReportRoot -GTestPath $gtestPath -Pwsh $pwsh -Coverage:$Coverage
            } catch {
                $results += [PSCustomObject]@{
                    Name = $candidate.Name; Type = $candidate.Type; ExitCode = 1
                    Passed = $null; Failed = $null; Skipped = $null; Status = 'FAIL'
                    TimedOut = $false; SkipReason = "start failed: $($_.Exception.Message)"
                    ReportPath = ''; StdoutPath = ''; StderrPath = ''
                }
            }
        }
        foreach ($job in $jobs) {
            $results += Complete-WorkspaceProject -Job $job -TimeoutSeconds $TimeoutSeconds
        }
    }

    $failedCount = @($results | Where-Object { $_.Status -in @('FAIL', 'TIMEOUT') }).Count
    $passedCount = @($results | Where-Object { $_.Status -eq 'PASS' }).Count
    $skippedCount = @($results | Where-Object { $_.Status -eq 'SKIP' }).Count
    Write-Host ""
    Write-Host ("  Workspace summary: {0} passed, {1} failed/timeout, {2} skipped" -f $passedCount, $failedCount, $skippedCount) -ForegroundColor $(if ($failedCount -gt 0) { 'Red' } else { 'Green' })
    if ($Coverage) {
        $covRows = @()
        foreach ($r in $results) {
            if ($r.ReportPath -and (Test-Path -LiteralPath $r.ReportPath -PathType Leaf)) {
                try {
                    $rep = Get-Content -LiteralPath $r.ReportPath -Raw -Encoding UTF8 | ConvertFrom-Json
                    if ($rep.coverage -and $null -ne $rep.coverage.LineRate) {
                        $covRows += [PSCustomObject]@{ Name = $r.Name; LineRate = [double]$rep.coverage.LineRate }
                    }
                } catch { }
            }
        }
        if ($covRows.Count -gt 0) {
            $avg = ($covRows | Measure-Object -Property LineRate -Average).Average
            Write-Host ("  Coverage: {0} project(s), mean line rate {1:P1}" -f $covRows.Count, $avg) -ForegroundColor Cyan
            foreach ($cr in $covRows) { Write-Host ("    {0}: {1:P1}" -f $cr.Name, $cr.LineRate) }
        } else {
            Write-Host "  Coverage: no project reported a line rate" -ForegroundColor Yellow
        }
    }
    Write-Host ""

    return [PSCustomObject]@{
        Projects = @($results)
        Passed   = $passedCount
        Failed   = $failedCount
        Skipped  = $skippedCount
        ExitCode = $(if ($failedCount -gt 0) { 1 } else { 0 })
        ReportRoot = $ReportRoot
    }
}

Export-ModuleMember -Function @('Get-TestProjectCandidate', 'Invoke-WorkspaceRun')
