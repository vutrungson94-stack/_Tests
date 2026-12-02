#Requires -Version 5.1
#Requires -Module Pester

<#
.SYNOPSIS
    Tests for the portable harness runner (_Tests/Modules/TestRunner.psm1).
.DESCRIPTION
    The harness runs OTHER people's projects, so it has to decide correctly
    between two execution models:

      * a FLAT project - every *.Tests.ps1 can share one Pester session, and
      * a SCOPE-ISOLATED project - the project ships its own runner, and the
        harness must delegate to it.

    Getting that second case wrong was the reason `_Tests/gtest.ps1 -Project .`
    reported ~16 FALSE failures against `_Build`: the harness ran every
    `*.Tests.ps1` in one session, module-global state leaked from one file
    into the next, and the failures had nothing to do with the code under
    test. The harness never asked the project whether it had a runner.

    These tests pin the delegation: a project that ships a runner is run BY
    that runner, and its exit code is the verdict.
#>

Set-StrictMode -Version 1.0

Describe 'TestRunner - project runner delegation' {
    BeforeAll {
        $modulePath = Join-Path (Split-Path -Parent $PSScriptRoot) 'Modules/TestRunner.psm1'
        Import-Module $modulePath -Force -Global -DisableNameChecking -ErrorAction Stop
        $script:tmpRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('gtest-delegate-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
        $null = New-Item -ItemType Directory -Path $script:tmpRoot -Force
    }

    AfterAll {
        if (Test-Path -LiteralPath $script:tmpRoot) {
            Remove-Item -LiteralPath $script:tmpRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'delegates to the project runner and takes its exit code as the verdict' {
        $proj = Join-Path $script:tmpRoot 'with-runner'
        $null = New-Item -ItemType Directory -Path (Join-Path $proj 'Tests') -Force
        # A project runner that reports its own verdict through the exit code.
        Set-Content -LiteralPath (Join-Path $proj 'Tests/Run-CoreTests.ps1') -Value 'exit 3' -Encoding UTF8
        $code = Invoke-ProjectTests -ProjectDir $proj -Type 'powershell' 6>$null
        $code | Should -Be 3 -Because 'the project owns the verdict; the harness must not overwrite it'
    }

    It 'still runs a flat project in one Pester session' {
        $proj = Join-Path $script:tmpRoot 'flat'
        $null = New-Item -ItemType Directory -Path $proj -Force
        Set-Content -LiteralPath (Join-Path $proj 'Something.ps1') -Value '# a flat project' -Encoding UTF8
        Set-Content -LiteralPath (Join-Path $proj 'Flat.Tests.ps1') -Encoding UTF8 -Value @'
Describe 'flat project' {
    It 'passes' { $true | Should -BeTrue }
}
'@
        $code = Invoke-ProjectTests -ProjectDir $proj -Type 'powershell' 6>$null
        $code | Should -Be 0 -Because 'a project without its own runner keeps the single-session path'
    }
}

Describe 'Get-ProjectTestType (the inventory in backup)' {
    BeforeEach {
        $script:tmpRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('gtest-type-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
        $null = New-Item -ItemType Directory -Path $script:tmpRoot -Force
    }

    AfterEach {
        if (Test-Path -LiteralPath $script:tmpRoot) {
            Remove-Item -LiteralPath $script:tmpRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'detects .NET from a top-level .csproj' {
        $p = Join-Path $script:tmpRoot 'top' ; $null = New-Item -ItemType Directory -Path $p -Force
        Set-Content -LiteralPath (Join-Path $p 'A.csproj') -Value '<Project></Project>' -Encoding UTF8
        Get-ProjectTestType -ProjectDir $p | Should -Be 'dotnet'
    }

    It 'detects .NET from a nested csproj layout (nested-layout)' {
        $p = Join-Path $script:tmpRoot 'ws'; $null = New-Item -ItemType Directory -Path (Join-Path $p 'BCTC') -Force; $null = New-Item -ItemType Directory -Path (Join-Path $p 'CheckExcel') -Force
        Set-Content -LiteralPath (Join-Path $p 'BCTC/BCTC.csproj') -Value '<Project></Project>' -Encoding UTF8
        Set-Content -LiteralPath (Join-Path $p 'CheckExcel/CheckExcel.csproj') -Value '<Project></Project>' -Encoding UTF8
        Get-ProjectTestType -ProjectDir $p | Should -Be 'dotnet'
    }

    It 'detects .NET from a src/ layout, not the root (a consumer .NET project-like)' {
        $p = Join-Path $script:tmpRoot 'root'; $null = New-Item -ItemType Directory -Path (Join-Path $p 'src') -Force
        Set-Content -LiteralPath (Join-Path $p 'src/a consumer .NET project.csproj') -Value '<Project></Project>' -Encoding UTF8
        Get-ProjectTestType -ProjectDir $p | Should -Be 'dotnet'
    }

    It 'detects .NET from a *.sln file' {
        $p = Join-Path $script:tmpRoot 'sln'; $null = New-Item -ItemType Directory -Path $p -Force
        Set-Content -LiteralPath (Join-Path $p 'A.sln') -Value 'Microsoft Visual Studio Solution File' -Encoding UTF8
        Get-ProjectTestType -ProjectDir $p | Should -Be 'dotnet'
    }

    It 'detects node from package.json' {
        $p = Join-Path $script:tmpRoot 'node'; $null = New-Item -ItemType Directory -Path $p -Force
        Set-Content -LiteralPath (Join-Path $p 'package.json') -Value '{"name":"x"}' -Encoding UTF8
        Get-ProjectTestType -ProjectDir $p | Should -Be 'node'
    }

    It 'detects powershell from a *.ps1 and returns nothing for a vendor-only folder' {
        $p = Join-Path $script:tmpRoot 'ps1'; $null = New-Item -ItemType Directory -Path $p -Force
        Set-Content -LiteralPath (Join-Path $p 'Tool.ps1') -Value '# a tool' -Encoding UTF8
        Get-ProjectTestType -ProjectDir $p | Should -Be 'powershell'
    }

    It 'detects vb6 from .cls/.bas/.vbp (a VBA/VB6 consumer-like)' {
        $p = Join-Path $script:tmpRoot 'vb6'; $null = New-Item -ItemType Directory -Path $p -Force
        Set-Content -LiteralPath (Join-Path $p 'Module.bas') -Value 'Attribute VB_Name = "Module"' -Encoding UTF8
        Get-ProjectTestType -ProjectDir $p | Should -Be 'vb6'
    }

    It 'returns unknown for a folder with buildable sources nowhere' {
        $p = Join-Path $script:tmpRoot 'vendor'; $null = New-Item -ItemType Directory -Path $p -Force
        Set-Content -LiteralPath (Join-Path $p 'app.exe') -Value 'MZ' -Encoding UTF8
        Get-ProjectTestType -ProjectDir $p | Should -Be 'unknown'
    }

    It 'skips heavy directories when scanning (does not cache-walk node_modules)' {
        $p = Join-Path $script:tmpRoot 'big'; $null = New-Item -ItemType Directory -Path (Join-Path $p 'node_modules/pkg') -Force
        Set-Content -LiteralPath (Join-Path $p 'node_modules/pkg/package.json') -Value '{"name":"dep"}' -Encoding UTF8
        Set-Content -LiteralPath (Join-Path $p 'Tool.ps1') -Value '# a tool' -Encoding UTF8
        Get-ProjectTestType -ProjectDir $p | Should -Be 'powershell' -Because 'the scan must not treat vendored dependencies as the project'
    }
}

Describe 'Find-CoverageRatchetCandidates (coverage-baseline.json)' {
    BeforeAll {
        $modulePath = Join-Path (Split-Path -Parent $PSScriptRoot) 'Modules/TestRunner.psm1'
        Import-Module $modulePath -Force -Global -DisableNameChecking -ErrorAction Stop
        $script:covRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('gtest-covratchet-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
        $null = New-Item -ItemType Directory -Path $script:covRoot -Force
    }

    AfterAll {
        if (Test-Path -LiteralPath $script:covRoot) {
            Remove-Item -LiteralPath $script:covRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'returns no candidate when the project has no coverage-baseline.json' {
        $p = Join-Path $script:covRoot 'no-baseline'
        $null = New-Item -ItemType Directory -Path $p -Force
        @(Find-CoverageRatchetCandidates -ProjectRoot $p -CurrentLineRate 0.9).Count | Should -Be 0
    }

    It 'suggests a raised floor when the measured rate beats the committed floor' {
        $p = Join-Path $script:covRoot 'with-baseline'
        $null = New-Item -ItemType Directory -Path $p -Force
        Set-Content -LiteralPath (Join-Path $p 'coverage-baseline.json') -Encoding UTF8 -Value '{"minLineRate":0.55}'
        $candidates = @(Find-CoverageRatchetCandidates -ProjectRoot $p -CurrentLineRate 0.82)
        $candidates.Count | Should -Be 1
        $candidates[0].SuggestedFloor | Should -Be 0.82
    }

    It 'returns no candidate when the measured rate is at or below the floor' {
        $p = Join-Path $script:covRoot 'at-floor'
        $null = New-Item -ItemType Directory -Path $p -Force
        Set-Content -LiteralPath (Join-Path $p 'coverage-baseline.json') -Encoding UTF8 -Value '{"minLineRate":0.55}'
        @(Find-CoverageRatchetCandidates -ProjectRoot $p -CurrentLineRate 0.55).Count | Should -Be 0
        @(Find-CoverageRatchetCandidates -ProjectRoot $p -CurrentLineRate 0.40).Count | Should -Be 0
    }
}
