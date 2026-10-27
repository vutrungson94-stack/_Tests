#Requires -Version 5.1
#Requires -Module Pester
# VersionConsistency.Tests.ps1
#
# The platform carried three different version numbers for the same tool:
# version.json said one thing, the module manifest said another, and the
# suite itself rewrote the shipped manifest on every run (the version
# reached 58.0.0 after a handful of runs). Nothing compared them, so the
# drift was invisible.
#
# This test pins the invariants:
#   - a tool's module manifest declares the same version as its version.json
#   - version.json carries no leftover bump bookkeeping
#   - a test run does not change the shipped manifests
Set-StrictMode -Version 1.0

Import-Module (Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'Modules\ToolPaths.psm1') -Force -Global -DisableNameChecking -ErrorAction SilentlyContinue
if (-not ((Get-ToolRoot -Tool '_Build') -and (Get-ToolRoot -Tool '_Sync'))) {
    Write-Host '[SELFTEST] VersionConsistency: skipped (sibling tools not present)'
    return
}

BeforeAll {
    $script:Workspace = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
}

Describe 'Tool version manifests' {
    It 'declares a version in every tool version.json' {
        foreach ($tool in @('_Build', '_Sync')) {
            $f = Join-Path (Join-Path $script:Workspace $tool) 'version.json'
            Test-Path -LiteralPath $f | Should -BeTrue -Because "$tool ships a version manifest"
            $v = Get-Content -LiteralPath $f -Raw -Encoding UTF8 | ConvertFrom-Json
            $v.version | Should -Not -BeNullOrEmpty
            $v.version | Should -Match '^\d+\.\d+\.\d+'
        }
    }

    It 'carries no leftover bump bookkeeping' {
        foreach ($tool in @('_Build', '_Sync')) {
            $f = Join-Path (Join-Path $script:Workspace $tool) 'version.json'
            $v = Get-Content -LiteralPath $f -Raw -Encoding UTF8 | ConvertFrom-Json
            $v.PSObject.Properties['bumpedAt'] | Should -BeNullOrEmpty -Because 'a shipped manifest is not a bump record'
            $v.PSObject.Properties['bumpType'] | Should -BeNullOrEmpty
            $v.isDirty | Should -BeFalse
        }
    }

    It 'declares the same version in the module manifest and version.json' {
        $syncRoot = Join-Path $script:Workspace '_Sync'
        $manifest = Join-Path $syncRoot 'Sync.psd1'
        if (Test-Path -LiteralPath $manifest) {
            $declared = ([regex]::Match((Get-Content -LiteralPath $manifest -Raw), "(?m)^\s*ModuleVersion\s*=\s*'([^']+)'")).Groups[1].Value
            $declared | Should -Not -BeNullOrEmpty
            $v = Get-Content -LiteralPath (Join-Path $syncRoot 'version.json') -Raw -Encoding UTF8 | ConvertFrom-Json
            $declared | Should -Be $v.version -Because 'the module manifest and version.json must not drift apart'
        }
    }

    It 'keeps the shipped manifests untouched by a test run' {
        $before = @{}
        foreach ($tool in @('_Build', '_Sync')) {
            $f = Join-Path (Join-Path $script:Workspace $tool) 'version.json'
            if (Test-Path -LiteralPath $f) {
                # The CONTENT is compared, not the timestamp: a concurrent
                # run touching the file's mtime would make a timestamp
                # comparison flaky, while a content comparison is exact.
                $before[$f] = Get-Content -LiteralPath $f -Raw -Encoding UTF8
            }
        }
        # A bump against a throw-away project must not touch the shipped one.
        $throwaway = Join-Path $TestDrive 'version-drift-probe'
        New-Item -ItemType Directory -Path $throwaway -Force | Out-Null
        '{ "version": "1.2.3" }' | Set-Content -LiteralPath (Join-Path $throwaway 'version.json') -Encoding UTF8
        $state = [PSCustomObject]@{
            ScriptRoot = $throwaway
            ProjectRoot = $throwaway
            WorkingDir = $TestDrive
            Colors = [PSCustomObject]@{ Gray = 'DarkGray'; Warn = 'Yellow'; Err = 'Red'; Succ = 'Green'; Cyan = 'Cyan'; Header = 'Magenta' }
            OS = 'Windows'
            DotnetCmd = $null
            NonInteractive = $true
            TempFiles = [System.Collections.Generic.List[string]]::new()
        }
        $versioning = Join-Path (Join-Path $script:Workspace '_Build') 'Modules\Versioning.psm1'
        if (Test-Path -LiteralPath $versioning) {
            Import-Module $versioning -Force -Global -DisableNameChecking -ErrorAction SilentlyContinue
            if (Get-Command Invoke-VersionBump -ErrorAction SilentlyContinue) {
                $null = Invoke-VersionBump -State $state -BumpType 'major'
                $v = Get-Content -LiteralPath (Join-Path $throwaway 'version.json') -Raw | ConvertFrom-Json
                $v.version | Should -Be '2.0.0'
            }
        }
        foreach ($f in $before.Keys) {
            (Get-Content -LiteralPath $f -Raw -Encoding UTF8) | Should -Be $before[$f] -Because 'the shipped version manifest must not be rewritten'
        }
    }
}
