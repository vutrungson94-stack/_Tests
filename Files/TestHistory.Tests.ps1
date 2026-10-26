BeforeAll {
    Import-Module (Join-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) "_Tests\Helpers\TestHistory.psm1") -Force -Global -DisableNameChecking -ErrorAction Stop
    Clear-TestHistory
}
Describe "TestHistory module" {
    It "Add-TestHistoryEntry adds entry" {
        Add-TestHistoryEntry -Name "Test1" -Passed 10 -Failed 0 -Skipped 0 -Duration 5.0
        $h = Get-TestHistory
        $h | Should -Not -BeNullOrEmpty
    }
    It "Get-TestHistory returns entries" {
        $h = Get-TestHistory
        $h.Count | Should -BeGreaterOrEqual 1
    }
    It "Clear-TestHistory clears file" {
        Clear-TestHistory
        $h = Get-TestHistory
        $h.Count | Should -Be 0
    }
}
