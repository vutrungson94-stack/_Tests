#Requires -Version 5.1
#Requires -Module Pester

<#
.SYNOPSIS
    Tests for the project skip budget.
.DESCRIPTION
    A skip budget turns "temporarily skipped" into an owned, expiring number.
    Exceeding it or leaving it expired is a failure; no budget file means no
    enforcement, but the run report still carries the skip reason.
#>

Set-StrictMode -Version 1.0

Describe 'SkipBudget - enforcement' {
    BeforeAll {
        $script:harnessRoot = Split-Path -Parent $PSScriptRoot
        Import-Module (Join-Path $script:harnessRoot 'Modules/SkipBudget.psm1') -Force -Global -DisableNameChecking -ErrorAction Stop
        Import-Module (Join-Path $script:harnessRoot 'Modules/TestReport.psm1') -Force -Global -DisableNameChecking -ErrorAction Stop
        Import-Module (Join-Path $script:harnessRoot 'Modules/TestRunner.psm1') -Force -Global -DisableNameChecking -ErrorAction Stop
        $script:tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('gtest-skipbudget-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
        $null = New-Item -ItemType Directory -Path $script:tempRoot -Force
    }

    AfterAll {
        if (Test-Path -LiteralPath $script:tempRoot) {
            Remove-Item -LiteralPath $script:tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'reads a project-owned budget file' {
        $root = Join-Path $script:tempRoot 'read'
        $null = New-Item -ItemType Directory -Path $root -Force
        Set-Content -LiteralPath (Join-Path $root 'skip-budget.json') -Encoding UTF8 -Value '{"maxSkippedTests":2,"owner":"team","expires":"2099-01-01"}'
        $budget = Get-SkipBudget -ProjectRoot $root
        $budget.maxSkippedTests | Should -Be 2
        $budget.owner | Should -Be 'team'
    }

    It 'returns null when the project has no budget file' {
        $root = Join-Path $script:tempRoot 'none'
        $null = New-Item -ItemType Directory -Path $root -Force
        Get-SkipBudget -ProjectRoot $root | Should -BeNullOrEmpty
    }

    It 'fails when a skipped run exceeds the budget' {
        $budget = [PSCustomObject]@{ maxSkippedTests = 0 }
        $result = New-TestRunResult -Project 'x' -Type 'node' -ExitCode 0 -SkipReason 'no test script'
        $check = Test-SkipBudget -RunResult $result -Budget $budget
        $check.Passed | Should -BeFalse
        $check.Reason | Should -Match 'exceed the budget'
    }

    It 'passes when skipped test counts stay inside the budget' {
        $budget = [PSCustomObject]@{ maxSkippedTests = 2 }
        $counts = [PSCustomObject]@{ Parsed = $true; Passed = 1; Failed = 0; Skipped = 2; Total = 3 }
        $result = New-TestRunResult -Project 'x' -Type 'node' -ExitCode 0 -Counts $counts
        $check = Test-SkipBudget -RunResult $result -Budget $budget
        $check | Should -Not -BeNullOrEmpty
        $check.Passed | Should -BeTrue
    }

    It 'fails an expired budget even when the counts fit' {
        $budget = [PSCustomObject]@{ maxSkippedTests = 10; expires = '2000-01-01' }
        $result = New-TestRunResult -Project 'x' -Type 'node' -ExitCode 0 -SkipReason 'still skipped'
        $check = Test-SkipBudget -RunResult $result -Budget $budget
        $check.Passed | Should -BeFalse
        $check.Reason | Should -Match 'expired'
    }

    It 'turns a skip beyond the budget into a failing project run' {
        $project = Join-Path $script:tempRoot 'project'
        $null = New-Item -ItemType Directory -Path $project -Force
        Set-Content -LiteralPath (Join-Path $project 'package.json') -Encoding UTF8 -Value '{"name":"budget-demo","private":true}'
        Set-Content -LiteralPath (Join-Path $project 'skip-budget.json') -Encoding UTF8 -Value '{"maxSkippedTests":0,"owner":"team","expires":"2099-01-01"}'
        $code = Invoke-ProjectTests -ProjectDir $project -Type node -NoReport 6>$null
        $code | Should -Be 1
    }
}
