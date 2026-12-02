#Requires -Version 5.1
#Requires -Module Pester
#
# ReferencePlugin.Tests.ps1 - positive control for the reference plugin template.
# The plugin is inert (claims a type only when the marker file exists); these
# tests pin that contract so a copy of the template starts from green.
Set-StrictMode -Version 1.0

Describe 'ReferencePlugin (Modules/Plugins/ReferencePlugin.psm1)' {
    BeforeAll {
        $script:pluginPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'Modules/Plugins/ReferencePlugin.psm1'
        Import-Module $script:pluginPath -Force -Global -DisableNameChecking -ErrorAction Stop
        $script:tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('gtest-refplugin-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
        $null = New-Item -ItemType Directory -Path $script:tempRoot -Force
    }

    AfterAll {
        if (Test-Path -LiteralPath $script:tempRoot) {
            Remove-Item -LiteralPath $script:tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'declines a project without the marker file' {
        $plain = Join-Path $script:tempRoot 'plain'
        $null = New-Item -ItemType Directory -Path $plain -Force
        Get-CustomProjectType -ProjectDir $plain | Should -BeNullOrEmpty
    }

    It 'claims the reference type when the marker file is present' {
        $marked = Join-Path $script:tempRoot 'marked'
        $null = New-Item -ItemType Directory -Path $marked -Force
        Set-Content -LiteralPath (Join-Path $marked '.gtest-reference-plugin') -Encoding UTF8 -Value 'demo'
        Get-CustomProjectType -ProjectDir $marked | Should -Be 'reference'
    }

    It 'returns an honest result object with no fabricated counts' {
        $marked = Join-Path $script:tempRoot 'marked-run'
        $null = New-Item -ItemType Directory -Path $marked -Force
        Set-Content -LiteralPath (Join-Path $marked '.gtest-reference-plugin') -Encoding UTF8 -Value 'demo'
        $result = Invoke-PluginProjectTests -ProjectDir $marked -Type 'reference'
        $result.ExitCode | Should -Be 0
        $result.Counts | Should -BeNullOrEmpty
        $result.Command | Should -Be 'reference-plugin'
    }

    It 'declines a type it does not own' {
        $marked = Join-Path $script:tempRoot 'marked-decline'
        $null = New-Item -ItemType Directory -Path $marked -Force
        Invoke-PluginProjectTests -ProjectDir $marked -Type 'node' | Should -BeNullOrEmpty
    }
}

Describe 'ReferencePlugin end-to-end (plugin hook through the runner)' {
    BeforeAll {
        $runner = Join-Path (Split-Path -Parent $PSScriptRoot) 'Modules/TestRunner.psm1'
        Import-Module $runner -Force -Global -DisableNameChecking -ErrorAction Stop
        $plugin = Join-Path (Split-Path -Parent $PSScriptRoot) 'Modules/Plugins/ReferencePlugin.psm1'
        Import-Module $plugin -Force -Global -DisableNameChecking -ErrorAction Stop
        $script:e2eRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('gtest-refplugin-e2e-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
        $null = New-Item -ItemType Directory -Path $script:e2eRoot -Force
    }

    AfterAll {
        if (Test-Path -LiteralPath $script:e2eRoot) { Remove-Item -LiteralPath $script:e2eRoot -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'claims the reference type through Get-ProjectTestType' {
        Set-Content -LiteralPath (Join-Path $script:e2eRoot '.gtest-reference-plugin') -Encoding UTF8 -Value 'demo'
        Get-ProjectTestType -ProjectDir $script:e2eRoot | Should -Be 'reference'
    }

    It 'runs the reference type through Invoke-ProjectTests with exit 0' {
        $exit = Invoke-ProjectTests -ProjectDir $script:e2eRoot -Type 'reference' -NonInteractive
        $exit | Should -Be 0
    }

    It 'does not claim a project without the marker' {
        $plain = Join-Path $script:e2eRoot 'plain'
        $null = New-Item -ItemType Directory -Path $plain -Force
        Get-ProjectTestType -ProjectDir $plain | Should -Not -Be 'reference'
    }
}