#Requires -Version 5.1
#Requires -Module Pester

<#
.SYNOPSIS
    Tests for git-based project change detection.
#>

Set-StrictMode -Version 1.0

$gitReady = [bool](Get-Command git -ErrorAction SilentlyContinue)

Describe 'ChangeDetector - git worktrees' {
    BeforeAll {
        $script:module = Join-Path (Split-Path -Parent $PSScriptRoot) 'Modules/ChangeDetector.psm1'
        Import-Module $script:module -Force -Global -DisableNameChecking -ErrorAction Stop
        $script:tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('gtest-changed-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
        $null = New-Item -ItemType Directory -Path $script:tempRoot -Force

        function New-GitProject {
            param([Parameter(Mandatory)][string]$Name)
            $path = Join-Path $script:tempRoot $Name
            $null = New-Item -ItemType Directory -Path $path -Force
            Set-Content -LiteralPath (Join-Path $path 'file.txt') -Encoding UTF8 -Value 'initial'
            & git -C $path init -q 2>$null | Out-Null
            & git -C $path config user.email 'gtest@example.invalid' 2>$null | Out-Null
            & git -C $path config user.name 'gtest' 2>$null | Out-Null
            & git -C $path add . 2>$null | Out-Null
            & git -C $path commit -m 'initial' -q 2>$null | Out-Null
            return $path
        }
    }

    AfterAll {
        if (Test-Path -LiteralPath $script:tempRoot) {
            Remove-Item -LiteralPath $script:tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'reports a clean repository as unchanged' -Skip:(-not $gitReady) {
        $repo = New-GitProject -Name 'clean'
        Test-ProjectChanged -ProjectPath $repo | Should -BeFalse
    }

    It 'reports a modified working tree as changed' -Skip:(-not $gitReady) {
        $repo = New-GitProject -Name 'modified'
        Add-Content -LiteralPath (Join-Path $repo 'file.txt') -Encoding UTF8 -Value 'changed'
        Test-ProjectChanged -ProjectPath $repo | Should -BeTrue
    }

    It 'reports an untracked file as changed' -Skip:(-not $gitReady) {
        $repo = New-GitProject -Name 'untracked'
        Set-Content -LiteralPath (Join-Path $repo 'new.txt') -Encoding UTF8 -Value 'new'
        Test-ProjectChanged -ProjectPath $repo | Should -BeTrue
    }

    It 'never treats a non-git folder as changed' {
        $plain = Join-Path $script:tempRoot 'plain'
        $null = New-Item -ItemType Directory -Path $plain -Force
        Test-ProjectChanged -ProjectPath $plain | Should -BeFalse
    }

    It 'filters candidates into changed, unchanged and unversioned' -Skip:(-not $gitReady) {
        $clean = New-GitProject -Name 'filter-clean'
        $dirty = New-GitProject -Name 'filter-dirty'
        Add-Content -LiteralPath (Join-Path $dirty 'file.txt') -Encoding UTF8 -Value 'dirty'
        $plain = Join-Path $script:tempRoot 'filter-plain'
        $null = New-Item -ItemType Directory -Path $plain -Force
        $candidates = @(
            [PSCustomObject]@{ Name = 'clean'; Path = $clean },
            [PSCustomObject]@{ Name = 'dirty'; Path = $dirty },
            [PSCustomObject]@{ Name = 'plain'; Path = $plain }
        )
        $state = Get-ChangedTestProject -Candidates $candidates
        $state.Candidates.Count | Should -Be 1
        $state.Candidates[0].Name | Should -Be 'dirty'
        $state.Unchanged | Should -Contain 'clean'
        $state.Unversioned | Should -Contain 'plain'
    }
}
