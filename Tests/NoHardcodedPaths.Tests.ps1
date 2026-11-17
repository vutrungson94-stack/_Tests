#Requires -Version 5.1
#Requires -Module Pester

<#
.SYNOPSIS
    Guard against machine-specific paths in the harness.
.DESCRIPTION
    The harness may use a local SDK to run tests, but it must discover it
    through PATH, DOTNET_ROOT or the user profile. A drive-letter SDK path
    works on one machine and breaks every other checkout. The first test scans
    the harness; the second plants a bad path and proves the scanner can fail.
#>

Set-StrictMode -Version 1.0

Describe 'Harness has no machine-specific paths' {
    BeforeAll {
        $script:harnessRoot = Split-Path -Parent $PSScriptRoot

        function Test-NoHardcodedPaths {
            param([Parameter(Mandatory)][string]$Root)

            # Build the fragments at runtime so this file does not flag itself.
            $patterns = @(
                ([string][char]71 + ':\\' + 'TRUNG SON'),
                ([string][char]67 + ':\\Users\\[^\\]+\\'),
                ([string][char]67 + ':\\Program Files\\dotnet')
            )
            $files = @(Get-ChildItem -LiteralPath $Root -Recurse -File -Include '*.ps1', '*.psm1', '*.psd1', '*.mjs', '*.py', '*.cs', '*.json', '*.yml', '*.yaml' -ErrorAction SilentlyContinue |
                Where-Object { $_.FullName -notmatch '\\\.git\\|\\TestResults\\|\\node_modules\\' })

            $violations = @()
            foreach ($file in $files) {
                $text = Get-Content -LiteralPath $file.FullName -Raw -ErrorAction SilentlyContinue
                if (-not $text) { continue }
                # A comment that explains the Windows layout is documentation,
                # not a hardcoded path. Only executable lines are scanned.
                $codeText = (@($text -split "`r?`n" | Where-Object { $_ -notmatch '^\s*(#|//)' }) -join "`n")
                foreach ($pattern in $patterns) {
                    if ($codeText -match $pattern) {
                        $violations += [PSCustomObject]@{ File = $file.FullName; Pattern = $pattern }
                        break
                    }
                }
            }
            return @($violations)
        }
    }

    It 'contains no hardcoded dotnet or user-profile path' {
        $violations = @(Test-NoHardcodedPaths -Root $script:harnessRoot)
        $violations.Count | Should -Be 0 -Because ("hardcoded paths found: " + (($violations | ForEach-Object { $_.File }) -join ', '))
    }

    It 'detects a planted machine-specific path' {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('gtest-pathguard-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
        $null = New-Item -ItemType Directory -Path $tempRoot -Force
        try {
            $plantedPath = ([string][char]71) + ':\' + 'TRUNG SON\Common\.sdk\dotnet.exe'
            Set-Content -LiteralPath (Join-Path $tempRoot 'bad.ps1') -Encoding UTF8 -Value ("`$dotnet = '" + $plantedPath + "'")
            $violations = @(Test-NoHardcodedPaths -Root $tempRoot)
            $violations.Count | Should -BeGreaterThan 0
        } finally {
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}
