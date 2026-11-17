#Requires -Version 5.1
#Requires -Module Pester

<#
.SYNOPSIS
    Mutation-testing readiness gate.
.DESCRIPTION
    Mutation tools are not part of the harness. The gate must SKIP with the
    exact missing piece (config or binary) instead of reporting a score it did
    not measure.
#>

Set-StrictMode -Version 1.0

Describe 'MutationCheck - readiness' {
    BeforeAll {
        $script:module = Join-Path (Split-Path -Parent $PSScriptRoot) 'Modules/MutationCheck.psm1'
        Import-Module $script:module -Force -Global -DisableNameChecking -ErrorAction Stop
        $script:tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('gtest-mutation-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
        $null = New-Item -ItemType Directory -Path $script:tempRoot -Force
    }

    AfterAll {
        if (Test-Path -LiteralPath $script:tempRoot) {
            Remove-Item -LiteralPath $script:tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'skips a dotnet project without a Stryker config' {
        $root = Join-Path $script:tempRoot 'dotnet-no-config'
        $null = New-Item -ItemType Directory -Path $root -Force
        $status = Get-MutationToolStatus -ProjectRoot $root -Type dotnet
        $status.Available | Should -BeFalse
        $status.Reason | Should -Match 'no stryker-config.json'
    }

    It 'skips a dotnet project with a config but no dotnet-stryker tool' {
        $root = Join-Path $script:tempRoot 'dotnet-config'
        $null = New-Item -ItemType Directory -Path $root -Force
        Set-Content -LiteralPath (Join-Path $root 'stryker-config.json') -Encoding UTF8 -Value '{"stryker-config":{}}'
        $status = Get-MutationToolStatus -ProjectRoot $root -Type dotnet
        $status.Available | Should -BeFalse
        $status.Reason | Should -Match 'not installed'
    }

    It 'skips a Node project whose StrykerJS binary is absent' {
        $root = Join-Path $script:tempRoot 'node-config'
        $null = New-Item -ItemType Directory -Path $root -Force
        Set-Content -LiteralPath (Join-Path $root 'package.json') -Encoding UTF8 -Value '{"name":"demo","stryker":{}}'
        $status = Get-MutationToolStatus -ProjectRoot $root -Type node
        $status.Available | Should -BeFalse
        $status.Reason | Should -Match 'StrykerJS binary'
    }

    It 'skips a Python project with a config but no mutmut' {
        $root = Join-Path $script:tempRoot 'python-config'
        $null = New-Item -ItemType Directory -Path $root -Force
        Set-Content -LiteralPath (Join-Path $root 'pyproject.toml') -Encoding UTF8 -Value "[tool.mutmut]`npaths_to_mutate = 'src/'"
        $status = Get-MutationToolStatus -ProjectRoot $root -Type python
        $status.Available | Should -BeFalse
        $status.Reason | Should -Match 'mutmut is not installed'
    }

    It 'returns a SKIP result without inventing a score' {
        $root = Join-Path $script:tempRoot 'no-tool'
        $null = New-Item -ItemType Directory -Path $root -Force
        $result = Invoke-TargetMutationCheck -ProjectRoot $root -Type dotnet
        $result.Skipped | Should -BeTrue
        $result.Passed | Should -BeTrue
        $result.Score | Should -BeNullOrEmpty
        $result.Reason | Should -Match 'no stryker-config.json'
    }
}
