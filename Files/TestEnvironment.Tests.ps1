BeforeAll {
    Import-Module (Join-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) "_Tests\Helpers\TestEnvironment.psm1") -Force -Global -DisableNameChecking -ErrorAction Stop
}
Describe "TestEnvironment module" {
    It "Save and Restore environment" {
        $orig = $env:TEST_VAR
        Save-TestEnvironment
        $env:TEST_VAR = "test_value"
        $env:TEST_VAR | Should -Be "test_value"
        Restore-TestEnvironment
        $env:TEST_VAR | Should -Be $orig
    }
    It "Enter and Exit environment" {
        Enter-TestEnvironment @{ "MY_VAR" = "hello" }
        $env:MY_VAR | Should -Be "hello"
        Exit-TestEnvironment
        $env:MY_VAR | Should -BeNullOrEmpty
    }
}
