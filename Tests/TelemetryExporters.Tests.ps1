#Requires -Version 5.1
#Requires -Module Pester
#
# TelemetryExporters.Tests.ps1 - offline Prometheus + OTLP exporters.
Set-StrictMode -Version 1.0

Describe 'TelemetryExporters (telemetry.prometheus / telemetry.otel)' {
    BeforeAll {
        $modulePath = Join-Path (Split-Path -Parent $PSScriptRoot) 'Modules/TelemetryExporters.psm1'
        Import-Module $modulePath -Force -Global -DisableNameChecking -ErrorAction Stop
        $script:root = Join-Path ([System.IO.Path]::GetTempPath()) ('gtest-exporters-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
        $null = New-Item -ItemType Directory -Path $script:root -Force
        $script:runResult = [PSCustomObject]@{
            Project = 'C:\host\demo'; Type = 'node'; Command = 'node --test'
            ExitCode = 0; Output = ''; DurationSeconds = 2.5
            CountsParsed = $true; Passed = 4; Failed = 0; Skipped = 1; Total = 5; SkipReason = ''
        }
    }

    AfterAll {
        if (Test-Path -LiteralPath $script:root) { Remove-Item -LiteralPath $script:root -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'writes a Prometheus exposition file when enabled' {
        Set-Content -LiteralPath (Join-Path $script:root 'gtest.config.json') -Encoding UTF8 -Value '{"telemetry":{"enabled":true,"anonymousOnly":true,"prometheus":{"enabled":true,"port":9091,"bindAddress":"127.0.0.1","altPorts":[9092],"metricsPath":"/metrics/"},"otel":{"enabled":false}}}'
        $written = @(Export-GTestTelemetry -Root $script:root -RunResult $script:runResult)
        $written.Count | Should -Be 1
        $content = Get-Content -LiteralPath $written[0] -Raw -Encoding UTF8
        $content | Should -Match 'gtest_runs_total'
        $content | Should -Match 'gtest_run_duration_seconds'
    }

    It 'writes an OTLP JSON document when enabled' {
        Set-Content -LiteralPath (Join-Path $script:root 'gtest.config.json') -Encoding UTF8 -Value '{"telemetry":{"enabled":true,"anonymousOnly":true,"prometheus":{"enabled":false},"otel":{"enabled":true,"endpoint":"http://localhost:4318","metricsPath":"/v1/metrics","tracesPath":"/v1/traces","jsonDepth":8}}}'
        $written = @(Export-GTestTelemetry -Root $script:root -RunResult $script:runResult)
        $written.Count | Should -Be 1
        $doc = Get-Content -LiteralPath $written[0] -Raw -Encoding UTF8 | ConvertFrom-Json
        $doc.resourceMetrics.Count | Should -BeGreaterThan 0
    }

    It 'writes nothing when telemetry is disabled' {
        Set-Content -LiteralPath (Join-Path $script:root 'gtest.config.json') -Encoding UTF8 -Value '{"telemetry":{"enabled":false,"prometheus":{"enabled":true},"otel":{"enabled":true}}}'
        $written = @(Export-GTestTelemetry -Root $script:root -RunResult $script:runResult)
        $written.Count | Should -Be 0
    }

    It 'writes nothing when both exporters are off' {
        Set-Content -LiteralPath (Join-Path $script:root 'gtest.config.json') -Encoding UTF8 -Value '{"telemetry":{"enabled":true,"prometheus":{"enabled":false},"otel":{"enabled":false}}}'
        $written = @(Export-GTestTelemetry -Root $script:root -RunResult $script:runResult)
        $written.Count | Should -Be 0
    }

    It 'does not send OTLP over HTTP when export is false' {
        Set-Content -LiteralPath (Join-Path $script:root 'gtest.config.json') -Encoding UTF8 -Value '{"telemetry":{"enabled":true,"otel":{"enabled":true,"export":false,"endpoint":"http://localhost:4318","metricsPath":"/v1/metrics"}}}'
        $otel = (Get-GTestExporterSettings -Root $script:root).Otel
        Export-GTestOtelHttp -RunResult $script:runResult -OtelSettings $otel | Should -BeFalse
    }

    It 'does not send OTLP over HTTP without an endpoint' {
        Set-Content -LiteralPath (Join-Path $script:root 'gtest.config.json') -Encoding UTF8 -Value '{"telemetry":{"enabled":true,"otel":{"enabled":true,"export":true,"endpoint":"","metricsPath":"/v1/metrics"}}}'
        $otel = (Get-GTestExporterSettings -Root $script:root).Otel
        Export-GTestOtelHttp -RunResult $script:runResult -OtelSettings $otel | Should -BeFalse
    }
}