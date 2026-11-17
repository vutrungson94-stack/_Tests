#Requires -Version 5.1
#Requires -Module Pester

<#
.SYNOPSIS
    Integration tests for the project test adapters (Node and Python fixtures).
.DESCRIPTION
    These are the happy-path and failure-path controls the harness lacked:
    the old suite only exercised detection and skip paths. Each fixture is
    created in a temporary directory at run time, runs the real toolchain, and
    asserts both the exit code and the normalized JSON report.
#>

Set-StrictMode -Version 1.0

$nodeReady = [bool](Get-Command node -ErrorAction SilentlyContinue)
$npmReady = [bool](Get-Command npm -ErrorAction SilentlyContinue)
$pythonReady = [bool](Get-Command python -ErrorAction SilentlyContinue)

Describe 'TestRunner adapters - real toolchains' {
    BeforeAll {
        Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'Modules/TestRunner.psm1') -Force -Global -DisableNameChecking -ErrorAction Stop
        $script:tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('gtest-adapters-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
        $null = New-Item -ItemType Directory -Path $script:tempRoot -Force

        function New-NodeFixture {
            param(
                [Parameter(Mandatory)][string]$Root,
                [Parameter(Mandatory)][string]$Name,
                [switch]$Fail
            )
            $project = Join-Path $Root $Name
            $null = New-Item -ItemType Directory -Path $project -Force
            $package = [PSCustomObject]@{
                name    = $Name
                private = $true
                type    = 'module'
                scripts = [PSCustomObject]@{ test = 'node --test'; coverage = 'node --test' }
            }
            $package | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $project 'package.json') -Encoding UTF8
            $expected = if ($Fail) { 3 } else { 2 }
            $source = @"
import test from 'node:test';
import assert from 'node:assert/strict';

test('addition', () => {
  assert.equal(1 + 1, $expected);
});
"@
            Set-Content -LiteralPath (Join-Path $project 'math.test.js') -Value $source -Encoding UTF8
            return $project
        }

        function New-PythonFixture {
            param(
                [Parameter(Mandatory)][string]$Root,
                [Parameter(Mandatory)][string]$Name,
                [switch]$Fail
            )
            $project = Join-Path $Root $Name
            $null = New-Item -ItemType Directory -Path $project -Force
            $expected = if ($Fail) { 3 } else { 2 }
            $source = @"
import unittest

class MathTests(unittest.TestCase):
    def test_add(self):
        self.assertEqual(1 + 1, $expected)

if __name__ == '__main__':
    unittest.main()
"@
            Set-Content -LiteralPath (Join-Path $project 'test_math.py') -Value $source -Encoding UTF8
            return $project
        }

        function Get-LatestReportJson {
            param([Parameter(Mandatory)][string]$Directory)
            $file = Get-ChildItem -LiteralPath $Directory -Filter '*.json' -File -ErrorAction SilentlyContinue |
                Sort-Object LastWriteTime -Descending | Select-Object -First 1
            if (-not $file) { return $null }
            return Get-Content -LiteralPath $file.FullName -Raw | ConvertFrom-Json
        }
    }

    AfterAll {
        if (Test-Path -LiteralPath $script:tempRoot) {
            Remove-Item -LiteralPath $script:tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'runs a passing Node project and records parsed counts' -Skip:(-not ($nodeReady -and $npmReady)) {
        $project = New-NodeFixture -Root $script:tempRoot -Name 'node-pass'
        $report = Join-Path $script:tempRoot 'reports-node-pass'
        $code = Invoke-ProjectTests -ProjectDir $project -Type node -ReportPath $report 6>$null
        $code | Should -Be 0

        $json = Get-LatestReportJson -Directory $report
        $json | Should -Not -BeNullOrEmpty
        $json.type | Should -Be 'node'
        $json.exitCode | Should -Be 0
        $json.counts.parsed | Should -BeTrue
        $json.counts.passed | Should -BeGreaterThan 0
        $json.counts.failed | Should -Be 0
        @(Get-ChildItem -LiteralPath $report -Filter '*.xml' -File).Count | Should -BeGreaterThan 0
    }

    It 'runs the project coverage command when -Coverage is requested' -Skip:(-not ($nodeReady -and $npmReady)) {
        $project = New-NodeFixture -Root $script:tempRoot -Name 'node-coverage'
        $report = Join-Path $script:tempRoot 'reports-node-coverage'
        $code = Invoke-ProjectTests -ProjectDir $project -Type node -Coverage -ReportPath $report 6>$null
        $code | Should -Be 0

        $json = Get-LatestReportJson -Directory $report
        $json.command | Should -Be 'npm run coverage'
        $json.coverage.enforced | Should -BeTrue
        $json.coverage.command | Should -Be 'npm run coverage'
        $json.coverage.exitCode | Should -Be 0
        $json.counts.parsed | Should -BeTrue
    }

    It 'turns a failing Node test into exit 1 and a parsed failure count' -Skip:(-not ($nodeReady -and $npmReady)) {
        $project = New-NodeFixture -Root $script:tempRoot -Name 'node-fail' -Fail
        $report = Join-Path $script:tempRoot 'reports-node-fail'
        $code = Invoke-ProjectTests -ProjectDir $project -Type node -ReportPath $report 6>$null
        $code | Should -Be 1

        $json = Get-LatestReportJson -Directory $report
        $json.counts.parsed | Should -BeTrue
        $json.counts.failed | Should -BeGreaterThan 0
        $json.exitCode | Should -Be 1
    }

    It 'runs a passing Python project through pytest or unittest fallback' -Skip:(-not $pythonReady) {
        $project = New-PythonFixture -Root $script:tempRoot -Name 'python-pass'
        $report = Join-Path $script:tempRoot 'reports-python-pass'
        $code = Invoke-ProjectTests -ProjectDir $project -Type python -ReportPath $report 6>$null
        $code | Should -Be 0

        $json = Get-LatestReportJson -Directory $report
        $json.type | Should -Be 'python'
        $json.exitCode | Should -Be 0
        $json.counts.parsed | Should -BeTrue
        $json.counts.passed | Should -BeGreaterThan 0
        $json.counts.failed | Should -Be 0
    }

    It 'turns a failing Python test into exit 1 and a parsed failure count' -Skip:(-not $pythonReady) {
        $project = New-PythonFixture -Root $script:tempRoot -Name 'python-fail' -Fail
        $report = Join-Path $script:tempRoot 'reports-python-fail'
        $code = Invoke-ProjectTests -ProjectDir $project -Type python -ReportPath $report 6>$null
        $code | Should -Be 1

        $json = Get-LatestReportJson -Directory $report
        $json.counts.parsed | Should -BeTrue
        $json.counts.failed | Should -BeGreaterThan 0
        $json.exitCode | Should -Be 1
    }

    It 'runs a C# project PowerShell tests when the .NET SDK is unavailable' {
        $project = Join-Path $script:tempRoot 'dotnet-pester-fallback'
        $testsDir = Join-Path $project 'Tests'
        $null = New-Item -ItemType Directory -Path $testsDir -Force
        Set-Content -LiteralPath (Join-Path $project 'CapacityTester.csproj') -Encoding UTF8 -Value @'
<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup><TargetFramework>net8.0</TargetFramework></PropertyGroup>
</Project>
'@
        Set-Content -LiteralPath (Join-Path $testsDir 'Smoke.Tests.ps1') -Encoding UTF8 -Value @'
Describe 'smoke' {
    It 'adds' {
        (1 + 1) | Should -Be 2
    }
}
'@
        $report = Join-Path $script:tempRoot 'reports-dotnet-fallback'
        $code = Invoke-ProjectTests -ProjectDir $project -Type dotnet -ReportPath $report 6>$null
        $code | Should -Be 0

        $json = Get-LatestReportJson -Directory $report
        $json.type | Should -Be 'dotnet'
        $json.counts.parsed | Should -BeTrue
        $json.counts.passed | Should -Be 1
        $json.counts.failed | Should -Be 0
        $json.command | Should -Match 'Pester'
    }

    It 'records the Python coverage state when -Coverage is requested' -Skip:(-not $pythonReady) {
        $project = New-PythonFixture -Root $script:tempRoot -Name 'python-coverage'
        $report = Join-Path $script:tempRoot 'reports-python-coverage'
        $code = Invoke-ProjectTests -ProjectDir $project -Type python -Coverage -ReportPath $report 6>$null
        $code | Should -Be 0

        $json = Get-LatestReportJson -Directory $report
        $json.coverage | Should -Not -BeNullOrEmpty
        $json.coverage.enforced | Should -BeFalse
    }

    It 'writes the skip reason for a source-less project' {
        $project = Join-Path $script:tempRoot 'empty-project'
        $null = New-Item -ItemType Directory -Path $project -Force
        $report = Join-Path $script:tempRoot 'reports-skip'
        $code = Invoke-ProjectTests -ProjectDir $project -Type unknown -ReportPath $report 6>$null
        $code | Should -Be 0

        $json = Get-LatestReportJson -Directory $report
        $json.exitCode | Should -Be 0
        $json.skipReason | Should -Match 'unrecognized or source-less'
        $json.counts.parsed | Should -BeFalse
    }

    It 'keeps the last run result available for -Json consumers' {
        $project = Join-Path $script:tempRoot 'empty-last'
        $null = New-Item -ItemType Directory -Path $project -Force
        $null = Invoke-ProjectTests -ProjectDir $project -Type unknown 6>$null
        $last = Get-LastTestRunResult
        $last | Should -Not -BeNullOrEmpty
        $last.Type | Should -Be 'unknown'
        $last.ExitCode | Should -Be 0
    }
}
