# HtmlReport.psm1 - a self-contained HTML dashboard for gtest results.
#
# The dashboard is generated from the normalized result objects only. It has no
# external CSS/JS, so it can be opened from an artifact directory or attached
# to a CI run without a network.
Set-StrictMode -Version 1.0

function New-HtmlDashboard {
    <#
    .SYNOPSIS
        Write a self-contained HTML dashboard for one or more project results.
    #>
    param(
        [Parameter(Mandatory)]$Results,
        [Parameter(Mandatory)][string]$OutputPath,
        [string]$Title = 'gtest report'
    )

    $rows = @()
    foreach ($result in @($Results)) {
        $name = [System.Net.WebUtility]::HtmlEncode([string]$result.Name)
        $type = [System.Net.WebUtility]::HtmlEncode([string]$result.Type)
        $status = [System.Net.WebUtility]::HtmlEncode([string]$result.Status)
        $passed = if ($null -ne $result.Passed) { [string]$result.Passed } else { '-' }
        $failed = if ($null -ne $result.Failed) { [string]$result.Failed } else { '-' }
        $skipped = if ($null -ne $result.Skipped) { [string]$result.Skipped } else { '-' }
        $exit = [System.Net.WebUtility]::HtmlEncode([string]$result.ExitCode)
        $reason = [System.Net.WebUtility]::HtmlEncode([string]$result.SkipReason)
        $report = ''
        if ($result.ReportPath) {
            try {
                $uri = if ($result.ReportPath -match '^[A-Za-z]:') {
                    'file:///' + ($result.ReportPath -replace '\\', '/')
                } else {
                    'file://' + $result.ReportPath
                }
                $report = "<a href=`"$([System.Net.WebUtility]::HtmlEncode($uri))`">json</a>"
            } catch {
                $report = ''
            }
        }
        $statusClass = switch ($status) {
            'PASS' { 'pass' }
            'SKIP' { 'skip' }
            default { 'fail' }
        }
        $rows += "<tr class=`"$statusClass`"><td>$name</td><td>$type</td><td><span class=`"badge $statusClass`">$status</span></td><td>$passed</td><td>$failed</td><td>$skipped</td><td>$exit</td><td>$reason</td><td>$report</td></tr>"
    }

    $passCount = @($Results | Where-Object { $_.Status -eq 'PASS' }).Count
    $failCount = @($Results | Where-Object { $_.Status -in @('FAIL', 'TIMEOUT') }).Count
    $skipCount = @($Results | Where-Object { $_.Status -eq 'SKIP' }).Count
    $generated = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')

    $html = @"
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<title>$([System.Net.WebUtility]::HtmlEncode($Title))</title>
<style>
body { font-family: Segoe UI, Arial, sans-serif; margin: 2rem; color: #1f2937; background: #f8fafc; }
h1 { margin-bottom: .25rem; }
.meta { color: #64748b; margin-bottom: 1.5rem; }
.cards { display: flex; gap: 1rem; margin-bottom: 1.5rem; }
.card { background: #fff; border: 1px solid #e2e8f0; border-radius: 8px; padding: 1rem 1.5rem; min-width: 8rem; }
.card strong { display: block; font-size: 1.75rem; }
table { width: 100%; border-collapse: collapse; background: #fff; border: 1px solid #e2e8f0; }
th, td { text-align: left; padding: .55rem .7rem; border-bottom: 1px solid #e2e8f0; }
th { background: #f1f5f9; }
.badge { padding: .15rem .45rem; border-radius: 4px; color: #fff; font-weight: 600; }
.badge.pass { background: #15803d; }
.badge.fail { background: #b91c1c; }
.badge.skip { background: #a16207; }
tr.fail td { background: #fef2f2; }
tr.skip td { background: #fefce8; }
a { color: #1d4ed8; }
</style>
</head>
<body>
<h1>$([System.Net.WebUtility]::HtmlEncode($Title))</h1>
<div class="meta">Generated $generated</div>
<div class="cards">
  <div class="card"><strong>$passCount</strong>passed</div>
  <div class="card"><strong>$failCount</strong>failed/timeout</div>
  <div class="card"><strong>$skipCount</strong>skipped</div>
</div>
<table>
<thead><tr><th>Project</th><th>Type</th><th>Status</th><th>Passed</th><th>Failed</th><th>Skipped</th><th>Exit</th><th>Skip reason</th><th>Report</th></tr></thead>
<tbody>
$($rows -join [Environment]::NewLine)
</tbody>
</table>
</body>
</html>
"@

    $directory = Split-Path -Parent $OutputPath
    if ($directory -and -not (Test-Path -LiteralPath $directory -PathType Container)) {
        $null = New-Item -ItemType Directory -Path $directory -Force
    }
    [System.IO.File]::WriteAllText($OutputPath, $html, [System.Text.UTF8Encoding]::new($false))
    return $OutputPath
}

Export-ModuleMember -Function @('New-HtmlDashboard')
