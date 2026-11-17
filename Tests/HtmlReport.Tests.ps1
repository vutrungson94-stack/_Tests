#Requires -Version 5.1
#Requires -Module Pester

<#
.SYNOPSIS
    Tests for the self-contained HTML dashboard.
#>

Set-StrictMode -Version 1.0

Describe 'HTML dashboard' {
    BeforeAll {
        $script:module = Join-Path (Split-Path -Parent $PSScriptRoot) 'Modules/HtmlReport.psm1'
        Import-Module $script:module -Force -Global -DisableNameChecking -ErrorAction Stop
        $script:outDir = Join-Path ([System.IO.Path]::GetTempPath()) ('gtest-html-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
        $null = New-Item -ItemType Directory -Path $script:outDir -Force
    }

    AfterAll {
        if (Test-Path -LiteralPath $script:outDir) {
            Remove-Item -LiteralPath $script:outDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'writes a dashboard with summary cards and one row per project' {
        $results = @(
            [PSCustomObject]@{ Name = 'alpha'; Type = 'node'; Status = 'PASS'; Passed = 10; Failed = 0; Skipped = 0; ExitCode = 0; SkipReason = ''; ReportPath = ''; TimedOut = $false },
            [PSCustomObject]@{ Name = 'beta'; Type = 'dotnet'; Status = 'FAIL'; Passed = 2; Failed = 1; Skipped = 0; ExitCode = 1; SkipReason = ''; ReportPath = ''; TimedOut = $false }
        )
        $path = New-HtmlDashboard -Results $results -OutputPath (Join-Path $script:outDir 'index.html') -Title 'demo'
        Test-Path -LiteralPath $path -PathType Leaf | Should -BeTrue
        $html = Get-Content -LiteralPath $path -Raw
        $html | Should -Match '<!doctype html>'
        $html | Should -Match 'alpha'
        $html | Should -Match 'beta'
        $html | Should -Match 'badge pass'
        $html | Should -Match 'badge fail'
        $html | Should -Match '1</strong>failed/timeout'
    }

    It 'escapes HTML from project names and skip reasons' {
        $results = @(
            [PSCustomObject]@{
                Name = '<script>alert(1)</script>'; Type = 'node'; Status = 'SKIP'
                Passed = $null; Failed = $null; Skipped = 1; ExitCode = 0
                SkipReason = '<img src=x onerror=alert(1)>'; ReportPath = ''; TimedOut = $false
            }
        )
        $path = New-HtmlDashboard -Results $results -OutputPath (Join-Path $script:outDir 'escaped.html')
        $html = Get-Content -LiteralPath $path -Raw
        $html | Should -Not -Match '<script>alert'
        $html | Should -Match '&lt;script&gt;'
        $html | Should -Match '&lt;img'
    }
}
