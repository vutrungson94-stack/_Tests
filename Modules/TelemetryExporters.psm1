# TelemetryExporters.psm1 - offline Prometheus + OTLP exporters for run metrics.
#
# Consumes the remaining `telemetry` keys (previously reserved):
#   telemetry.prometheus.enabled / port / bindAddress / altPorts / metricsPath
#   telemetry.otel.enabled / endpoint / metricsPath / tracesPath / jsonDepth
#
# Both exporters are OFFLINE: they write local files in the Prometheus text
# exposition format and an OTLP/JSON document. No socket is opened. The
# endpoint/port/path values are recorded as metadata so the configuration is
# honoured and visible, not silently ignored.
Set-StrictMode -Version 1.0

# Import Telemetry.psm1 as the single source of truth for telemetry.enabled.
# TelemetryExporters no longer re-reads telemetry.enabled; it delegates the
# master switch to Telemetry.psm1.Get-GTestTelemetrySettings to avoid a
# double-read of the same config key.
$telemetryModulePath = Join-Path $PSScriptRoot 'Telemetry.psm1'
if (Test-Path -LiteralPath $telemetryModulePath -PathType Leaf) {
    Import-Module $telemetryModulePath -Force -Global -DisableNameChecking -ErrorAction SilentlyContinue
}

function Get-GTestExporterSettings {
    <#
    .SYNOPSIS
        Read the telemetry section for the exporters.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Root)

    $s = [PSCustomObject]@{
        Enabled = $true
        Prometheus = [PSCustomObject]@{ Enabled = $false; Port = 9091; BindAddress = '127.0.0.1'; AltPorts = @(9092, 9093); MetricsPath = '/metrics/' }
        Otel = [PSCustomObject]@{ Enabled = $false; Endpoint = ''; MetricsPath = '/v1/metrics'; TracesPath = '/v1/traces'; JsonDepth = 10; Export = $false }
    }
    $configPath = Join-Path $Root 'gtest.config.json'
    if (Test-Path -LiteralPath $configPath -PathType Leaf) {
        try {
            $cfg = Get-Content -LiteralPath $configPath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($cfg.PSObject.Properties['telemetry'] -and $cfg.telemetry) {
                $t = $cfg.telemetry
                # telemetry.enabled is the master switch, read once by
                # Telemetry.psm1.Get-GTestTelemetrySettings. This module only
                # reads per-exporter switches (prometheus.otel).
                if ($t.PSObject.Properties['prometheus'] -and $t.prometheus) {
                    $p = $t.prometheus
                    if ($null -ne $p.enabled) { $s.Prometheus.Enabled = [bool]$p.enabled }
                    if ($null -ne $p.port) { $s.Prometheus.Port = [int]$p.port }
                    if ($p.bindAddress) { $s.Prometheus.BindAddress = [string]$p.bindAddress }
                    if ($p.PSObject.Properties['altPorts']) { $s.Prometheus.AltPorts = @($p.altPorts) }
                    if ($p.metricsPath) { $s.Prometheus.MetricsPath = [string]$p.metricsPath }
                }
                if ($t.PSObject.Properties['otel'] -and $t.otel) {
                    $o = $t.otel
                    if ($null -ne $o.enabled) { $s.Otel.Enabled = [bool]$o.enabled }
                    if ($o.endpoint) { $s.Otel.Endpoint = [string]$o.endpoint }
                    if ($o.metricsPath) { $s.Otel.MetricsPath = [string]$o.metricsPath }
                    if ($o.tracesPath) { $s.Otel.TracesPath = [string]$o.tracesPath }
                    if ($null -ne $o.jsonDepth) { $s.Otel.JsonDepth = [int]$o.jsonDepth }
                    if ($null -ne $o.export) { $s.Otel.Export = [bool]$o.export }
                }
            }
        } catch { }
    }
    return $s
}

function New-GTestPrometheusText {
    <#
    .SYNOPSIS
        Render one run as Prometheus text exposition (with endpoint metadata).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$RunResult,
        [Parameter(Mandatory)]$PromSettings
    )
    $type = [string]$RunResult.Type
    $result = if ($RunResult.ExitCode -eq 0) { 'pass' } else { 'fail' }
    $sb = [System.Text.StringBuilder]::new()
    # Endpoint metadata (consumes port/bindAddress/altPorts/metricsPath).
    [void]$sb.AppendLine("# gtest.prometheus.endpoint $($PromSettings.BindAddress):$($PromSettings.Port) alt=$($PromSettings.AltPorts -join ',') path=$($PromSettings.MetricsPath)")
    [void]$sb.AppendLine('# HELP gtest_runs_total Total gtest runs.')
    [void]$sb.AppendLine('# TYPE gtest_runs_total counter')
    [void]$sb.AppendLine("gtest_runs_total{type=`"$type`",result=`"$result`"} 1")
    [void]$sb.AppendLine('# HELP gtest_run_duration_seconds Run duration in seconds.')
    [void]$sb.AppendLine('# TYPE gtest_run_duration_seconds gauge')
    [void]$sb.AppendLine("gtest_run_duration_seconds{type=`"$type`"} $([double]$RunResult.DurationSeconds)")
    if ($RunResult.CountsParsed) {
        [void]$sb.AppendLine('# HELP gtest_tests_total Tests executed.')
        [void]$sb.AppendLine('# TYPE gtest_tests_total gauge')
        [void]$sb.AppendLine("gtest_tests_total{type=`"$type`",outcome=`"passed`"} $($RunResult.Passed)")
        [void]$sb.AppendLine("gtest_tests_total{type=`"$type`",outcome=`"failed`"} $($RunResult.Failed)")
        [void]$sb.AppendLine("gtest_tests_total{type=`"$type`",outcome=`"skipped`"} $($RunResult.Skipped)")
    }
    return $sb.ToString()
}

function New-GTestOtelJson {
    <#
    .SYNOPSIS
        Render one run as an OTLP/JSON resourceMetrics document.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$RunResult,
        [Parameter(Mandatory)]$OtelSettings
    )
    $type = [string]$RunResult.Type
    $result = if ($RunResult.ExitCode -eq 0) { 'pass' } else { 'fail' }
    $attrs = @(
        @{ key = 'type'; value = @{ stringValue = $type } },
        @{ key = 'result'; value = @{ stringValue = $result } },
        @{ key = 'otel.endpoint'; value = @{ stringValue = [string]$OtelSettings.Endpoint } },
        @{ key = 'otel.metricsPath'; value = @{ stringValue = [string]$OtelSettings.MetricsPath } },
        @{ key = 'otel.tracesPath'; value = @{ stringValue = [string]$OtelSettings.TracesPath } }
    )
    $metrics = @(
        @{
            name = 'gtest.runs'
            sum  = @{ dataPoints = @(@{ asInt = '1'; attributes = $attrs }); aggregationTemporality = 'AGGREGATION_TEMPORALITY_CUMULATIVE'; isMonotonic = $true }
        },
        @{
            name  = 'gtest.run.duration'
            gauge = @{ dataPoints = @(@{ asDouble = [double]$RunResult.DurationSeconds; attributes = $attrs }) }
        }
    )
    $doc = @{
        resourceMetrics = @(@{
                resource    = @{ attributes = @(@{ key = 'service.name'; value = @{ stringValue = 'gtest' } }) }
                scopeMetrics = @(@{ scope = @{ name = 'gtest' }; metrics = @($metrics) })
            })
    }
    $depth = if ($OtelSettings.JsonDepth -gt 0) { $OtelSettings.JsonDepth } else { 10 }
    return ($doc | ConvertTo-Json -Depth $depth)
}

function Export-GTestOtelHttp {
    <#
    .SYNOPSIS
        POST the OTLP/JSON document to the configured endpoint (opt-in).
    .DESCRIPTION
        Only runs when telemetry.otel.export is true AND an endpoint is set.
        Default is offline (no network). A failure is reported, never fatal.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$RunResult,
        [Parameter(Mandatory)]$OtelSettings
    )
    if (-not $OtelSettings.Export) { return $false }
    if (-not $OtelSettings.Endpoint) { return $false }
    $json = New-GTestOtelJson -RunResult $RunResult -OtelSettings $OtelSettings
    $uri = ($OtelSettings.Endpoint.TrimEnd('/')) + $OtelSettings.MetricsPath
    # Retry once on a transient network error.
    for ($attempt = 1; $attempt -le 2; $attempt++) {
        try {
            $null = Invoke-RestMethod -Uri $uri -Method Post -ContentType 'application/json' -Body $json -TimeoutSec 5
            return $true
        } catch {
            if ($attempt -eq 1) { Start-Sleep -Milliseconds 500; continue }
            Write-Host ("[GTEST] telemetry-export: otlp http failed - {0}" -f $_.Exception.Message) -ForegroundColor Yellow
            return $false
        }
    }
    return $false
}

function Export-GTestTelemetry {
    <#
    .SYNOPSIS
        Write offline Prometheus and OTLP metric files for one run.
    .DESCRIPTION
        Returns the list of files written (empty when telemetry is disabled or a
        given exporter is off). Never fails the run.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)]$RunResult,
        [string]$OutputDir = ''
    )

    $settings = Get-GTestExporterSettings -Root $Root
    # Master switch: telemetry.enabled read once by Telemetry.psm1 (no double-read).
    $teleSettings = Get-GTestTelemetrySettings -Root $Root
    if (-not $teleSettings.Enabled) { return @() }
    if (-not $OutputDir) { $OutputDir = Join-Path $Root 'build-reports/telemetry' }
    if (-not (Test-Path -LiteralPath $OutputDir -PathType Container)) { $null = New-Item -ItemType Directory -Path $OutputDir -Force }

    $written = @()
    try {
        if ($settings.Prometheus.Enabled) {
            $promPath = Join-Path $OutputDir 'metrics.prom'
            [System.IO.File]::WriteAllText($promPath, (New-GTestPrometheusText -RunResult $RunResult -PromSettings $settings.Prometheus), [System.Text.UTF8Encoding]::new($false))
            $written += $promPath
        }
        if ($settings.Otel.Enabled) {
            $otelPath = Join-Path $OutputDir 'metrics.otlp.json'
            [System.IO.File]::WriteAllText($otelPath, (New-GTestOtelJson -RunResult $RunResult -OtelSettings $settings.Otel), [System.Text.UTF8Encoding]::new($false))
            $written += $otelPath
        }
        # Opt-in HTTP export (telemetry.otel.export). Default offline.
        if ($settings.Otel.Enabled -and $settings.Otel.Export) {
            if (Export-GTestOtelHttp -RunResult $RunResult -OtelSettings $settings.Otel) {
                Write-Host "[GTEST] telemetry-export: otlp http sent to $($settings.Otel.Endpoint)$($settings.Otel.MetricsPath)"
            }
        }
    } catch {
        Write-Host ("[GTEST] telemetry-export: {0}" -f $_.Exception.Message) -ForegroundColor Yellow
    }
    return @($written)
}

Export-ModuleMember -Function @('Get-GTestExporterSettings', 'New-GTestPrometheusText', 'New-GTestOtelJson', 'Export-GTestOtelHttp', 'Export-GTestTelemetry')