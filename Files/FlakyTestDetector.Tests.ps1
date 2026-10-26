BeforeAll {
    $global:ScriptRoot = Join-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) '_Tests'
    $tmp = Join-Path $env:TEMP "flaky-test-history.json"
    $history = @(
        @{ Name = "StableTest"; Passed = 5; Failed = 0; Skipped = 0; Duration = 1.0; Timestamp = "2026-01-01" }
        @{ Name = "StableTest"; Passed = 5; Failed = 0; Skipped = 0; Duration = 1.0; Timestamp = "2026-01-02" }
        @{ Name = "StableTest"; Passed = 5; Failed = 0; Skipped = 0; Duration = 1.0; Timestamp = "2026-01-03" }
        @{ Name = "FlakyTest"; Passed = 5; Failed = 0; Skipped = 0; Duration = 1.0; Timestamp = "2026-01-01" }
        @{ Name = "FlakyTest"; Passed = 0; Failed = 5; Skipped = 0; Duration = 1.0; Timestamp = "2026-01-02" }
        @{ Name = "FlakyTest"; Passed = 5; Failed = 0; Skipped = 0; Duration = 1.0; Timestamp = "2026-01-03" }
    )
    $history | ConvertTo-Json | Set-Content $tmp -Encoding UTF8 -Force
    Import-Module (Join-Path $global:ScriptRoot "Helpers\FlakyTestDetector.psm1") -Force -Global -DisableNameChecking -ErrorAction Stop
}
Describe "FlakyTestDetector" {
    It "Find-FlakyTests identifies flaky tests" {
        $flaky = Find-FlakyTests -HistoryPath $tmp
        $flaky | Should -Not -BeNullOrEmpty
        $flaky.Test | Should -Contain "FlakyTest"
    }
    It "Measure-TestStability returns 100 for stable" {
        $s = Measure-TestStability -TestName "StableTest" -HistoryPath $tmp
        $s | Should -Be 100.0
    }
    AfterAll { if (Test-Path $tmp) { Remove-Item $tmp -Force -EA SilentlyContinue } }
}
