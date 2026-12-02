#Requires -Version 5.1
#Requires -Module Pester
#
# Config.Tests.ps1 - the config gate's evidence: every key consumed, schema deep-valid.
Set-StrictMode -Version 1.0

Describe 'Config consumption and deep schema' {
    BeforeAll {
        $modulePath = Join-Path (Split-Path -Parent $PSScriptRoot) 'Helpers/Config.psm1'
        Import-Module $modulePath -Force -Global -DisableNameChecking -ErrorAction Stop
        $script:harnessRoot = Split-Path -Parent $PSScriptRoot
        $script:cfg = Get-GTestConfig -Root $script:harnessRoot
        $script:schema = Get-Content -LiteralPath (Join-Path $script:harnessRoot 'gtest.config.schema.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    }

    It 'reads the harness config' {
        $script:cfg | Should -Not -BeNullOrEmpty
        $script:cfg.PSObject.Properties['security'] | Should -Not -BeNullOrEmpty
    }

    It 'reports every config leaf as consumed or reserved' {
        $r = Test-GTestConfigConsumed -Config $script:cfg
        $r.Passed | Should -BeTrue -Because ($r.Unconsumed -join ', ')
        $r.Unconsumed.Count | Should -Be 0
    }

    It 'fails when a config leaf has no reader and no reservation' {
        $extra = $script:cfg | ConvertTo-Json -Depth 8 | ConvertFrom-Json
        $extra | Add-Member -NotePropertyName 'mystery' -NotePropertyValue ([PSCustomObject]@{ unused = $true })
        $r = Test-GTestConfigConsumed -Config $extra
        $r.Passed | Should -BeFalse
        $r.Unconsumed | Should -Contain 'mystery.unused'
    }

    It 'passes deep schema validation on the real config' {
        $r = Test-GTestConfigSchema -Config $script:cfg -Schema $script:schema
        $r.Passed | Should -BeTrue -Because ($r.Errors -join ', ')
    }

    It 'fails deep schema validation when a nested required key is missing' {
        $broken = $script:cfg | ConvertTo-Json -Depth 8 | ConvertFrom-Json
        $broken.supplyChain.policy.PSObject.Properties.Remove('enforcement')
        $r = Test-GTestConfigSchema -Config $broken -Schema $script:schema
        $r.Passed | Should -BeFalse
        $r.Errors | Should -Contain 'missing required key: supplyChain.policy.enforcement'
    }
}