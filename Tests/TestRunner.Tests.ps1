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
