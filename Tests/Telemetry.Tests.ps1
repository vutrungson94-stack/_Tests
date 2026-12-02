#Requires -Version 5.1
#Requires -Module Pester
#
# Telemetry.Tests.ps1 - opt-in anonymous metrics must be offline and path-free.
Set-StrictMode -Version 1.0

Describe 'Telemetry (telemetry section)' {
    BeforeAll {
        $modulePath = Join-Path (Split-Path -Parent $PSScriptRoot) 'Modules/Telemetry.psm1'
        Import-Module $modulePath -Force -Global -DisableNameChecking -ErrorAction Stop
        $script:root = Join-Path ([System.IO.Path]::GetTempPath()) ('gtest-telemetry-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
        $null = New-Item -ItemType Directory -Path $script:root -Force
        $script:runResult = [PSCustomObject]@{
            Project = 'C:\some\host\path\demo'; Type = 'node'; Command = 'node --test'
            ExitCode = 0; Output = ''; DurationSeconds = 1.5
            CountsParsed = $true; Passed = 3; Failed = 0; Skipped = 0; Total = 3; SkipReason = ''
        }
    }

    AfterAll {
        if (Test-Path -LiteralPath $script:root) { Remove-Item -LiteralPath $script:root -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'returns null when telemetry.enabled is false' {
        Set-Content -LiteralPath (Join-Path $script:root 'gtest.config.json') -Encoding UTF8 -Value '{"telemetry":{"enabled":false,"anonymousOnly":true}}'
        $path = Write-GTestTelemetry -Root $script:root -RunResult $script:runResult
        $path | Should -BeNullOrEmpty
    }

    It 'writes an anonymous record with no project path' {
        Set-Content -LiteralPath (Join-Path $script:root 'gtest.config.json') -Encoding UTF8 -Value '{"telemetry":{"enabled":true,"anonymousOnly":true}}'
        $out = Join-Path $script:root 't.json'
        $path = Write-GTestTelemetry -Root $script:root -RunResult $script:runResult -OutputPath $out
        $path | Should -Not -BeNullOrEmpty
        $records = @(Get-Content -LiteralPath $out -Raw -Encoding UTF8 | ConvertFrom-Json)
        $records.Count | Should -Be 1
        $records[0].PSObject.Properties['project'] | Should -BeNullOrEmpty
        $records[0].type | Should -Be 'node'
        $records[0].exitCode | Should -Be 0
    }

    It 'includes the project leaf only when anonymousOnly is false' {
        $anon = New-GTestTelemetryRecord -RunResult $script:runResult -AnonymousOnly
        $anon.PSObject.Properties['project'] | Should -BeNullOrEmpty
        $named = New-GTestTelemetryRecord -RunResult $script:runResult -AnonymousOnly:$false
        $named.project | Should -Be 'demo'
    }

    It 'removes per-day telemetry files older than retentionDays' {
        Set-Content -LiteralPath (Join-Path $script:root 'gtest.config.json') -Encoding UTF8 -Value '{"telemetry":{"enabled":true,"anonymousOnly":true,"retentionDays":1}}'
        $reportDir = Join-Path $script:root 'build-reports'
        $null = New-Item -ItemType Directory -Path $reportDir -Force
        $oldFile = Join-Path $reportDir 'telemetry-20200101.json'
        Set-Content -LiteralPath $oldFile -Encoding UTF8 -Value '[]'
        (Get-Item -LiteralPath $oldFile).LastWriteTime = (Get-Date).AddDays(-10)
        $null = Write-GTestTelemetry -Root $script:root -RunResult $script:runResult
        Test-Path -LiteralPath $oldFile -PathType Leaf | Should -BeFalse
    }
}