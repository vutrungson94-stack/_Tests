#Requires -Version 5.1
#Requires -Module Pester

<#
.SYNOPSIS
    Tests for workspace discovery and the multi-project runner.
.DESCRIPTION
    A temporary workspace with passing, failing and hanging Node projects pins
    discovery, aggregation, exit-code propagation and the per-project timeout.
#>

Set-StrictMode -Version 1.0

$npmReady = [bool](Get-Command npm -ErrorAction SilentlyContinue)

Describe 'WorkspaceRunner - discovery and aggregation' {
    BeforeAll {
        $script:harnessRoot = Split-Path -Parent $PSScriptRoot
        Import-Module (Join-Path $script:harnessRoot 'Modules/WorkspaceRunner.psm1') -Force -Global -DisableNameChecking -ErrorAction Stop
        $script:tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('gtest-workspace-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
        $null = New-Item -ItemType Directory -Path $script:tempRoot -Force

        function New-NodeProject {
            param(
                [Parameter(Mandatory)][string]$Root,
                [Parameter(Mandatory)][string]$Name,
                [switch]$Fail,
                [switch]$Slow
            )
            $project = Join-Path $Root $Name
            $null = New-Item -ItemType Directory -Path $project -Force
            $testCommand = if ($Slow) { 'node -e "setTimeout(()=>{}, 60000)"' } else { 'node --test' }
            $package = [PSCustomObject]@{
                name    = $Name
                private = $true
                type    = 'module'
                scripts = [PSCustomObject]@{ test = $testCommand }
            }
            $package | ConvertTo-Json -Depth 3 | Set-Content -LiteralPath (Join-Path $project 'package.json') -Encoding UTF8
            if (-not $Slow) {
                $expected = if ($Fail) { 3 } else { 2 }
                $source = @"
import test from 'node:test';
import assert from 'node:assert/strict';

test('addition', () => {
  assert.equal(1 + 1, $expected);
});
"@
                Set-Content -LiteralPath (Join-Path $project 'math.test.js') -Encoding UTF8 -Value $source
            }
            return $project
        }
    }

    AfterAll {
        if (Test-Path -LiteralPath $script:tempRoot) {
            Remove-Item -LiteralPath $script:tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'discovers top-level project roots and filters by include' -Skip:(-not $npmReady) {
        $null = New-NodeProject -Root $script:tempRoot -Name 'pass-node'
        $null = New-NodeProject -Root $script:tempRoot -Name 'fail-node' -Fail
        $candidates = @(Get-TestProjectCandidate -WorkspaceRoot $script:tempRoot)
        $candidates.Count | Should -Be 2
        @($candidates | Where-Object Name -eq 'pass-node')[0].Type | Should -Be 'node'

        $filtered = @(Get-TestProjectCandidate -WorkspaceRoot $script:tempRoot -Include @('pass-*'))
        $filtered.Count | Should -Be 1
        $filtered[0].Name | Should -Be 'pass-node'
    }

    It 'aggregates one pass and one failure into exit 1' -Skip:(-not $npmReady) {
        $summary = Invoke-WorkspaceRun -WorkspaceRoot $script:tempRoot -TimeoutSeconds 120 6>$null
        $summary.Passed | Should -Be 1
        $summary.Failed | Should -Be 1
        $summary.Skipped | Should -Be 0
        $summary.ExitCode | Should -Be 1
        @($summary.Projects | Where-Object Name -eq 'pass-node')[0].Status | Should -Be 'PASS'
        @($summary.Projects | Where-Object Name -eq 'fail-node')[0].Status | Should -Be 'FAIL'
    }

    It 'runs two projects in parallel with the same aggregate' -Skip:(-not $npmReady) {
        $summary = Invoke-WorkspaceRun -WorkspaceRoot $script:tempRoot -TimeoutSeconds 120 -Parallel 2 6>$null
        $summary.Projects.Count | Should -Be 2
        $summary.Passed | Should -Be 1
        $summary.Failed | Should -Be 1
        $summary.ExitCode | Should -Be 1
    }

    It 'kills a hanging project after the timeout' -Skip:(-not $npmReady) {
        $slowRoot = Join-Path $script:tempRoot 'timeout-workspace'
        $null = New-Item -ItemType Directory -Path $slowRoot -Force
        $null = New-NodeProject -Root $slowRoot -Name 'slow-node' -Slow
        $summary = Invoke-WorkspaceRun -WorkspaceRoot $slowRoot -TimeoutSeconds 3 6>$null
        $summary.ExitCode | Should -Be 1
        $summary.Failed | Should -Be 1
        $summary.Projects[0].TimedOut | Should -BeTrue
        $summary.Projects[0].Status | Should -Be 'TIMEOUT'
    }
}
