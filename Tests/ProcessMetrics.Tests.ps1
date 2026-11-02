#Requires -Version 5.1
#Requires -Module Pester
# ProcessMetrics.Tests.ps1 - behavioral guards for the process-metrics helper.
Set-StrictMode -Version 1.0

BeforeAll {
    $script:PmTestsRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
    $script:PmHelper = Join-Path $script:PmTestsRoot 'Helpers\ProcessMetrics.psm1'
    Import-Module $script:PmHelper -Force -Global -DisableNameChecking -ErrorAction Stop
}

Describe 'ProcessMetrics: Get-TestProcessMetrics' {
    It 'reports three hygiene classes for the harness root' {
        $m = Get-TestProcessMetrics -ToolRoot $script:PmTestsRoot
        $m.ClassCount | Should -Be 3
        $m.Classes.Class | Should -Contain 'orphanModules'
        $m.Classes.Class | Should -Contain 'duplicateFunctions'
        $m.Classes.Class | Should -Contain 'hardcodedPaths'
    }

    It 'keeps every hygiene class at full adoption for the harness root' {
        $m = Get-TestProcessMetrics -ToolRoot $script:PmTestsRoot
        foreach ($c in $m.Classes) {
            $c.Adoption | Should -Be 1.0 -Because "$($c.Class) must stay at full adoption"
        }
        $m.ClassesAtParity | Should -Be $m.ClassCount
    }

    It 'reports no orphan modules, duplicates, or hardcoded paths' {
        $m = Get-TestProcessMetrics -ToolRoot $script:PmTestsRoot
        foreach ($c in $m.Classes) {
            $c.Offenders.Count | Should -Be 0 -Because "$($c.Class) must have no offenders"
        }
    }
}

Describe 'ProcessMetrics: Compare-TestProcessTrend' {
    It 'finds the baseline floor and reports no regression' {
        $m = Get-TestProcessMetrics -ToolRoot $script:PmTestsRoot
        $cmp = Compare-TestProcessTrend -Metrics $m -ToolRoot $script:PmTestsRoot
        $cmp.HasFloor | Should -BeTrue
        $cmp.Regressions | Should -BeNullOrEmpty
    }
}
