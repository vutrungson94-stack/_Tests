#Requires -Version 5.1
#Requires -Module Pester

<#
.SYNOPSIS
    Tests for SARIF 2.1.0 output and the validation integration.
#>

Set-StrictMode -Version 1.0

Describe 'SARIF report' {
    BeforeAll {
        $script:harnessRoot = Split-Path -Parent $PSScriptRoot
        $script:module = Join-Path $script:harnessRoot 'Modules/SarifReport.psm1'
        Import-Module $script:module -Force -Global -DisableNameChecking -ErrorAction Stop
        $script:tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('gtest-sarif-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
        $null = New-Item -ItemType Directory -Path $script:tempRoot -Force
    }

    AfterAll {
        if (Test-Path -LiteralPath $script:tempRoot) {
            Remove-Item -LiteralPath $script:tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'writes a valid SARIF 2.1.0 document with rules and locations' {
        $findings = @(
            [PSCustomObject]@{ RuleId = 'BraceBalance'; Level = 'error'; Message = 'missing closing brace'; File = 'C:\repo\Bad.ps1'; Line = 12 },
            [PSCustomObject]@{ RuleId = 'ApprovedVerbs'; Level = 'warning'; Message = 'unapproved verb'; File = ''; Line = 0 }
        )
        $path = Join-Path $script:tempRoot 'sample.sarif'
        $null = New-SarifLog -Findings $findings -ToolName 'gtest-test' -OutputPath $path
        Test-Path -LiteralPath $path -PathType Leaf | Should -BeTrue

        $sarif = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
        $sarif.version | Should -Be '2.1.0'
        $sarif.PSObject.Properties['$schema'].Value | Should -Match 'sarif-2.1.0'
        $sarif.runs[0].tool.driver.name | Should -Be 'gtest-test'
        $sarif.runs[0].results.Count | Should -Be 2
        $sarif.runs[0].results[0].level | Should -Be 'error'
        $sarif.runs[0].results[0].locations[0].physicalLocation.region.startLine | Should -Be 12
        $sarif.runs[0].results[0].locations[0].physicalLocation.artifactLocation.uri | Should -Be 'C:/repo/Bad.ps1'
        $sarif.runs[0].results[1].level | Should -Be 'warning'
        @($sarif.runs[0].tool.driver.rules).Count | Should -Be 2
    }

    It 'turns validation findings into SARIF results' {
        $project = Join-Path $script:tempRoot 'broken-project'
        $null = New-Item -ItemType Directory -Path $project -Force
        Set-Content -LiteralPath (Join-Path $project 'Broken.ps1') -Encoding UTF8 -Value @'
function Get-Broken {
    if ($true) {
        Write-Output 'missing closing brace'
}
'@
        $sarifPath = Join-Path $script:tempRoot 'validation.sarif'
        $runner = Join-Path $script:harnessRoot 'run-validation.ps1'
        $pwsh = (Get-Command pwsh -ErrorAction Stop).Source
        $output = & $pwsh -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $runner -ProjectRoot $project -SarifPath $sarifPath 2>&1 | Out-String
        $LASTEXITCODE | Should -Be 1
        $output | Should -Match 'BraceBalance'
        Test-Path -LiteralPath $sarifPath -PathType Leaf | Should -BeTrue

        $sarif = Get-Content -LiteralPath $sarifPath -Raw | ConvertFrom-Json
        $sarif.runs[0].tool.driver.name | Should -Be 'gtest-source-validation'
        @($sarif.runs[0].results).Count | Should -BeGreaterThan 0
        @($sarif.runs[0].results | Where-Object ruleId -eq 'BraceBalance').Count | Should -BeGreaterThan 0
    }
}
