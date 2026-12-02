# Telemetry.psm1 - opt-in anonymous run metrics (offline JSON, no network).
#
# Consumes the `telemetry` section of gtest.config.json:
#   telemetry.enabled       - master switch (false -> no metrics, honest skip)
#   telemetry.anonymousOnly - when true, no project path / host info is recorded
#
# The exporter writes a local JSON array of run records; it never opens a socket.
# Prometheus / OTLP exporters remain reserved (they need a network endpoint).
Set-StrictMode -Version 1.0

function Get-GTestTelemetrySettings {
    <#
    .SYNOPSIS
        Read the telemetry section, applying defaults.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Root)

    $settings = [PSCustomObject]@{
        Enabled       = $true
        AnonymousOnly = $true
        RetentionDays = 30
    }
    $configPath = Join-Path $Root 'gtest.config.json'
    if (Test-Path -LiteralPath $configPath -PathType Leaf) {
        try {
            $cfg = Get-Content -LiteralPath $configPath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($cfg.PSObject.Properties['telemetry'] -and $cfg.telemetry) {
                $t = $cfg.telemetry
                if ($null -ne $t.enabled) { $settings.Enabled = [bool]$t.enabled }
                if ($null -ne $t.anonymousOnly) { $settings.AnonymousOnly = [bool]$t.anonymousOnly }
                if ($null -ne $t.retentionDays) { $settings.RetentionDays = [int]$t.retentionDays }
            }
        } catch { }
    }
    return $settings
}

function New-GTestTelemetryRecord {
    <#
    .SYNOPSIS
        Project a run result into an anonymous metrics record.
    .DESCRIPTION
        When AnonymousOnly is true the record carries no project path or host
        data - only the run shape (type, exit code, counts, duration).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$RunResult,
        [switch]$AnonymousOnly
    )

    $record = [ordered]@{
        timestampUtc    = (Get-Date).ToUniversalTime().ToString('o')
        type            = [string]$RunResult.Type
        exitCode        = [int]$RunResult.ExitCode
        durationSeconds = [double]$RunResult.DurationSeconds
        countsParsed    = [bool]$RunResult.CountsParsed
        skipped         = [bool]([string]$RunResult.SkipReason)
    }
    if ($RunResult.CountsParsed) {
        $record.passed  = $RunResult.Passed
        $record.failed  = $RunResult.Failed
        $record.skippedCount = $RunResult.Skipped
        $record.total   = $RunResult.Total
    }
    if (-not $AnonymousOnly -and $RunResult.Project) {
        $record.project = Split-Path -Leaf $RunResult.Project
    }
    return [PSCustomObject]$record
}

function Write-GTestTelemetry {
    <#
    .SYNOPSIS
        Append one anonymous run record to the local telemetry JSON file.
    .DESCRIPTION
        Returns the written path, or $null when telemetry is disabled. A write
        failure is reported but never fails the run.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)]$RunResult,
        [string]$OutputPath = ''
    )

    $settings = Get-GTestTelemetrySettings -Root $Root
    if (-not $settings.Enabled) { return $null }

    if (-not $OutputPath) {
        $dir = Join-Path $Root 'build-reports'
        if (-not (Test-Path -LiteralPath $dir -PathType Container)) { $null = New-Item -ItemType Directory -Path $dir -Force }
        # Rotate by day so a busy day cannot grow one file without bound.
        $OutputPath = Join-Path $dir ("telemetry-" + (Get-Date -Format 'yyyyMMdd') + ".json")
    }

    $records = @()
    if (Test-Path -LiteralPath $OutputPath -PathType Leaf) {
        try { $records = @(Get-Content -LiteralPath $OutputPath -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { $records = @() }
    }
    $record = New-GTestTelemetryRecord -RunResult $RunResult -AnonymousOnly:$settings.AnonymousOnly
    $records += $record
    # Keep the file bounded: last 100 records.
    if ($records.Count -gt 100) { $records = @($records[-100..-1]) }

    try {
        $json = $records | ConvertTo-Json -Depth 6
        [System.IO.File]::WriteAllText($OutputPath, $json, [System.Text.UTF8Encoding]::new($false))
        # Retention: remove per-day files older than retentionDays.
        if ($settings.RetentionDays -gt 0) {
            $dir = Split-Path -Parent $OutputPath
            $cutoff = (Get-Date).AddDays(-$settings.RetentionDays)
            Get-ChildItem -LiteralPath $dir -Filter 'telemetry-*.json' -File -ErrorAction SilentlyContinue |
                Where-Object { $_.LastWriteTime -lt $cutoff } |
                Remove-Item -Force -ErrorAction SilentlyContinue
        }
        return $OutputPath
    } catch {
        Write-Host ("[GTEST] telemetry: write failed - {0}" -f $_.Exception.Message) -ForegroundColor Yellow
        return $null
    }
}

Export-ModuleMember -Function @('Get-GTestTelemetrySettings', 'New-GTestTelemetryRecord', 'Write-GTestTelemetry')