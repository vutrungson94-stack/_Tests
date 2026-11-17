#Requires -Version 5.1
#Requires -Module Pester

<#
.SYNOPSIS
    Enterprise hygiene gate for JavaScript/TypeScript and Python projects.
.DESCRIPTION
    These tests pin the two script metrics (duplicate top-level functions and
    hardcoded machine paths), the project-owned baseline ratchet, and the
    language detection that routes a package.json/pyproject.toml project to
    the script gate instead of the C# gate.
#>

Set-StrictMode -Version 1.0

Describe 'Script hygiene - JavaScript and Python' {
    BeforeAll {
        $script:hygieneModule = Join-Path (Split-Path -Parent $PSScriptRoot) 'Helpers/EnterpriseHygiene.psm1'
        $script:scriptModule = Join-Path (Split-Path -Parent $PSScriptRoot) 'Helpers/ScriptHygiene.psm1'
        Import-Module $script:hygieneModule -Force -Global -DisableNameChecking -ErrorAction Stop
        Import-Module $script:scriptModule -Force -Global -DisableNameChecking -ErrorAction Stop
        $script:tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('gtest-scripthyg-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
        $null = New-Item -ItemType Directory -Path $script:tempRoot -Force

        function New-JavaScriptProject {
            param([Parameter(Mandatory)][string]$Name)
            $root = Join-Path $script:tempRoot $Name
            $null = New-Item -ItemType Directory -Path $root -Force
            Set-Content -LiteralPath (Join-Path $root 'package.json') -Encoding UTF8 -Value '{"name":"script-demo","private":true}'
            Set-Content -LiteralPath (Join-Path $root 'a.js') -Encoding UTF8 -Value @'
export function alpha() {
  return 1;
}
'@
            Set-Content -LiteralPath (Join-Path $root 'b.js') -Encoding UTF8 -Value @'
export const beta = () => 2;
'@
            return $root
        }

        function New-PythonProject {
            param([Parameter(Mandatory)][string]$Name)
            $root = Join-Path $script:tempRoot $Name
            $null = New-Item -ItemType Directory -Path $root -Force
            Set-Content -LiteralPath (Join-Path $root 'pyproject.toml') -Encoding UTF8 -Value ("[project]`nname = `"script-demo`"")
            Set-Content -LiteralPath (Join-Path $root 'a.py') -Encoding UTF8 -Value @'
def alpha():
    return 1
'@
            Set-Content -LiteralPath (Join-Path $root 'b.py') -Encoding UTF8 -Value @'
def beta():
    return 2
'@
            return $root
        }
    }

    AfterAll {
        if (Test-Path -LiteralPath $script:tempRoot) {
            Remove-Item -LiteralPath $script:tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'detects package.json and pyproject.toml as their own languages' {
        $js = New-JavaScriptProject -Name 'detect-js'
        Get-EnterpriseProjectLanguage -ProjectRoot $js | Should -Be 'node'
        $py = New-PythonProject -Name 'detect-py'
        Get-EnterpriseProjectLanguage -ProjectRoot $py | Should -Be 'python'
    }

    It 'passes a clean JavaScript project inside its baseline' {
        $root = New-JavaScriptProject -Name 'clean-js'
        $null = New-ScriptBaseline -ProjectRoot $root -Language node
        $result = Invoke-EnterpriseProjectGate -ProjectRoot $root
        $result.Skipped | Should -BeFalse
        $result.Pass | Should -BeTrue
        $result.Metrics.ClassCount | Should -Be 2
    }

    It 'fails on a duplicate JavaScript function beyond the envelope' {
        $root = New-JavaScriptProject -Name 'duplicate-js'
        $null = New-ScriptBaseline -ProjectRoot $root -Language node
        Add-Content -LiteralPath (Join-Path $root 'b.js') -Encoding UTF8 -Value @'
export function alpha() {
  return 3;
}
'@
        $result = Invoke-EnterpriseProjectGate -ProjectRoot $root
        $result.Skipped | Should -BeFalse
        $result.Pass | Should -BeFalse
        $result.Reason | Should -Match 'ratchet violation'
    }

    It 'fails on a hardcoded drive path in JavaScript' {
        $root = New-JavaScriptProject -Name 'hardcoded-js'
        $null = New-ScriptBaseline -ProjectRoot $root -Language node
        Add-Content -LiteralPath (Join-Path $root 'b.js') -Encoding UTF8 -Value "const localPath = 'C:\\temp\\x';"
        $result = Invoke-EnterpriseProjectGate -ProjectRoot $root
        $result.Pass | Should -BeFalse
    }

    It 'fails on a duplicate Python top-level function' {
        $root = New-PythonProject -Name 'duplicate-py'
        $null = New-ScriptBaseline -ProjectRoot $root -Language python
        Add-Content -LiteralPath (Join-Path $root 'b.py') -Encoding UTF8 -Value @'
def alpha():
    return 3
'@
        $result = Invoke-EnterpriseProjectGate -ProjectRoot $root
        $result.Pass | Should -BeFalse
    }

    It 'measures but skips a script project without a baseline' {
        $root = New-JavaScriptProject -Name 'no-baseline'
        $result = Invoke-EnterpriseProjectGate -ProjectRoot $root
        $result.Skipped | Should -BeTrue
        $result.Pass | Should -BeTrue
        $result.Reason | Should -Match 'no script-baseline.json'
        $result.Metrics.ClassCount | Should -Be 2
    }
}
