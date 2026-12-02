#Requires -Version 5.1
#Requires -Module Pester

<#
.SYNOPSIS
    Tests for the read-only harness doctor.
#>

Set-StrictMode -Version 1.0

Describe 'Harness doctor' {
    BeforeAll {
        $script:harnessRoot = Split-Path -Parent $PSScriptRoot
        Import-Module (Join-Path $script:harnessRoot 'Helpers/DotnetLocator.psm1') -Force -Global -DisableNameChecking -ErrorAction SilentlyContinue
        Import-Module (Join-Path $script:harnessRoot 'Modules/Doctor.psm1') -Force -Global -DisableNameChecking -ErrorAction Stop
        $script:entries = @(Get-HarnessDoctor)
    }

    It 'reports the running PowerShell and Pester' {
        $script:entries.Count | Should -BeGreaterThan 5
        $powershell = @($script:entries | Where-Object { $_.Name -eq 'PowerShell' })
        $powershell.Count | Should -Be 1
        $powershell[0].Available | Should -BeTrue
        $powershell[0].Version | Should -Not -BeNullOrEmpty

        $pester = @($script:entries | Where-Object { $_.Name -eq 'Pester' })
        $pester.Count | Should -Be 1
    }

    It 'prints a non-empty doctor table' {
        $output = Format-HarnessDoctor -Entries $script:entries 6>&1 | Out-String
        $output | Should -Match 'Harness Doctor'
        $output | Should -Match 'PowerShell'
    }

    It 'lists plugin capabilities from Modules/Plugins' {
        $pluginDir = Join-Path $script:harnessRoot 'Modules/Plugins'
        $plugins = @(Get-PluginDoctorEntries -PluginDirs @($pluginDir))
        $plugins.Count | Should -BeGreaterThan 0
        $plugins[0].Note | Should -Match 'capabilit'
    }
}
