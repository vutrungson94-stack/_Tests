#Requires -Version 5.1
#Requires -Module Pester

<#
.SYNOPSIS
    Anti-vacuity tests for source validation.

.DESCRIPTION
    Source validation once reported "6/6 passed" while scanning ZERO files:
    the PowerShell checks only look at *.ps1/*.psm1, and the exclude list
    dropped the harness tree when the harness itself was the root. A green
    verdict with no evidence is worse than a red one, so these tests pin the
    contract:

      * the inventory must see the sources that exist;
      * the harness must not exclude itself from its own validation;
      * a folder with no supported sources must print SKIP, never 6/6;
      * every checker must have a negative control that makes it red;
      * clean Python/JavaScript sources must pass through the real adapters.

    Broken fixtures are created in a temporary directory at run time. They are
    never committed as .ps1 files because the harness parse gate would - quite
    correctly - refuse to load them.
#>

Set-StrictMode -Version 1.0

$hasPython = [bool](Get-Command python -ErrorAction SilentlyContinue)
$hasNode = [bool](Get-Command node -ErrorAction SilentlyContinue)
$hasJavac = [bool](Get-Command javac -ErrorAction SilentlyContinue)
$hasCargo = [bool](Get-Command cargo -ErrorAction SilentlyContinue)

# Probe Roslyn once at discovery time so the C# negative control is skipped
# with a reason on hosts that cannot load it. The probe uses the same adapter
# the validation runner uses; a broken fixture must produce a finding.
$hasRoslyn = $false
$probeRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('gtest-roslyn-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
try {
    $null = New-Item -ItemType Directory -Path $probeRoot -Force
    Set-Content -LiteralPath (Join-Path $probeRoot 'Broken.cs') -Encoding UTF8 -Value 'class Broken { void M( }'
    $hygieneModule = Join-Path (Split-Path -Parent $PSScriptRoot) 'Helpers/EnterpriseHygiene.psm1'
    Import-Module $hygieneModule -Force -Global -DisableNameChecking -ErrorAction SilentlyContinue
    if (Get-Command Test-EnterpriseCSharpSyntax -ErrorAction SilentlyContinue) {
        $probe = Test-EnterpriseCSharpSyntax -ProjectRoot $probeRoot
        if (-not $probe.Skipped -and $probe.Count -gt 0) { $hasRoslyn = $true }
    }
} catch {
    $hasRoslyn = $false
} finally {
    if (Test-Path -LiteralPath $probeRoot) {
        Remove-Item -LiteralPath $probeRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Describe 'Source validation anti-vacuity' {
    BeforeAll {
        $script:harnessRoot = Split-Path -Parent $PSScriptRoot
        $script:validationRunner = Join-Path $script:harnessRoot 'run-validation.ps1'
        $script:pwshPath = (Get-Command pwsh -ErrorAction SilentlyContinue).Source
        if (-not $script:pwshPath) {
            $script:pwshPath = (Get-Command powershell -ErrorAction Stop).Source
        }

        Import-Module (Join-Path $script:harnessRoot 'Helpers/ValidationHelpers.psm1') -Force -Global -DisableNameChecking
        Import-Module (Join-Path $script:harnessRoot 'Helpers/ValidationAdapters.psm1') -Force -Global -DisableNameChecking

        $script:tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('gtest-validation-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
        $null = New-Item -ItemType Directory -Path $script:tempRoot -Force

        function Invoke-ValidationChild {
            param([Parameter(Mandatory)][string]$Root)
            $output = & $script:pwshPath -NoProfile -NonInteractive -ExecutionPolicy Bypass `
                -File $script:validationRunner -ProjectRoot $Root 2>&1 | Out-String
            return [PSCustomObject]@{ ExitCode = $LASTEXITCODE; Output = $output }
        }
    }

    AfterAll {
        if (Test-Path -LiteralPath $script:tempRoot) {
            Remove-Item -LiteralPath $script:tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'inventories the harness root instead of excluding it' {
        $inventory = Get-SourceInventory -ProjectRoot $script:harnessRoot
        $inventory.Total | Should -BeGreaterThan 0
        $powershell = @($inventory.Languages | Where-Object { $_.Name -eq 'powershell' })
        $powershell.Count | Should -Be 1
        $powershell[0].Count | Should -BeGreaterThan 0
    }

    It 'reports a real scanned count for the harness PowerShell checks' {
        $result = Invoke-SourceValidation -ProjectRoot $script:harnessRoot
        $result.Summary.Scanned | Should -BeGreaterThan 0 -Because 'the harness must never exclude itself from its own validation'
    }

    It 'excludes a nested tool folder but validates it when it is the root' {
        $workspace = Join-Path $script:tempRoot 'workspace'
        $tool = Join-Path $workspace '_Tests'
        $null = New-Item -ItemType Directory -Path $tool -Force
        Set-Content -LiteralPath (Join-Path $workspace 'root.ps1') -Encoding UTF8 -Value '# root source'
        Set-Content -LiteralPath (Join-Path $tool 'tool.ps1') -Encoding UTF8 -Value '# tool source'

        $fromWorkspace = @(Get-SourceFiles -ProjectRoot $workspace -Include '*.ps1' -ExcludeDirs @('_Tests'))
        $fromWorkspace.Count | Should -Be 1
        $fromWorkspace[0].FullName | Should -Match 'root\.ps1$'

        $fromTool = @(Get-SourceFiles -ProjectRoot $tool -Include '*.ps1' -ExcludeDirs @('_Tests'))
        $fromTool.Count | Should -Be 1
        $fromTool[0].FullName | Should -Match 'tool\.ps1$'
    }

    It 'prints SKIP instead of 6/6 for a folder with no supported sources' {
        $empty = Join-Path $script:tempRoot 'empty'
        $null = New-Item -ItemType Directory -Path $empty -Force
        $run = Invoke-ValidationChild -Root $empty
        $run.ExitCode | Should -Be 0
        $run.Output | Should -Match 'SKIP - no supported source files'
        $run.Output | Should -Not -Match 'Summary: 6/6'
    }

    It 'fails on a broken PowerShell source (negative control)' {
        $project = Join-Path $script:tempRoot 'broken-ps'
        $null = New-Item -ItemType Directory -Path $project -Force
        Set-Content -LiteralPath (Join-Path $project 'Broken.ps1') -Encoding UTF8 -Value @'
function Get-Broken {
    if ($true) {
        Write-Output 'missing closing brace'
}
'@
        $run = Invoke-ValidationChild -Root $project
        $run.ExitCode | Should -Be 1
        $run.Output | Should -Match 'BraceBalance'
        $run.Output | Should -Match '1 issue'
    }

    It 'fails on a broken Python source when python is available' -Skip:(-not $hasPython) {
        $project = Join-Path $script:tempRoot 'broken-py'
        $null = New-Item -ItemType Directory -Path $project -Force
        Set-Content -LiteralPath (Join-Path $project 'broken.py') -Encoding UTF8 -Value @'
def broken(:
    return 1
'@
        $run = Invoke-ValidationChild -Root $project
        $run.ExitCode | Should -Be 1
        $run.Output | Should -Match 'PythonSyntax'
    }

    It 'passes clean Python and JavaScript sources' -Skip:(-not ($hasPython -and $hasNode)) {
        $project = Join-Path $script:tempRoot 'clean-mixed'
        $null = New-Item -ItemType Directory -Path $project -Force
        Set-Content -LiteralPath (Join-Path $project 'good.py') -Encoding UTF8 -Value @'
def add(a, b):
    return a + b
'@
        Set-Content -LiteralPath (Join-Path $project 'good.js') -Encoding UTF8 -Value 'const answer = 42;'
        $run = Invoke-ValidationChild -Root $project
        $run.ExitCode | Should -Be 0
        $run.Output | Should -Match 'PythonSyntax'
        $run.Output | Should -Match 'JavaScriptSyntax'
        $run.Output | Should -Match 'Scanned: 2 file'
    }

    It 'fails on a broken JavaScript source when node is available' -Skip:(-not $hasNode) {
        $project = Join-Path $script:tempRoot 'broken-js'
        $null = New-Item -ItemType Directory -Path $project -Force
        Set-Content -LiteralPath (Join-Path $project 'broken.js') -Encoding UTF8 -Value 'const = ;'
        $run = Invoke-ValidationChild -Root $project
        $run.ExitCode | Should -Be 1
        $run.Output | Should -Match 'JavaScriptSyntax'
    }

    It 'fails on a broken C# source when Roslyn is available' -Skip:(-not $hasRoslyn) {
        $project = Join-Path $script:tempRoot 'broken-cs'
        $null = New-Item -ItemType Directory -Path $project -Force
        Set-Content -LiteralPath (Join-Path $project 'Broken.cs') -Encoding UTF8 -Value 'class Broken { void M( }'
        $run = Invoke-ValidationChild -Root $project
        $run.ExitCode | Should -Be 1
        $run.Output | Should -Match 'CSharpSyntax'
    }

    It 'fails on a broken Java source when javac is available' -Skip:(-not $hasJavac) {
        $project = Join-Path $script:tempRoot 'broken-java'
        $null = New-Item -ItemType Directory -Path $project -Force
        Set-Content -LiteralPath (Join-Path $project 'Broken.java') -Encoding UTF8 -Value 'class Broken { void M( }'
        $run = Invoke-ValidationChild -Root $project
        $run.ExitCode | Should -Be 1
        $run.Output | Should -Match 'JavaSyntax'
    }

    It 'passes a clean Java source when javac is available' -Skip:(-not $hasJavac) {
        $project = Join-Path $script:tempRoot 'clean-java'
        $null = New-Item -ItemType Directory -Path $project -Force
        Set-Content -LiteralPath (Join-Path $project 'Good.java') -Encoding UTF8 -Value 'class Good { }'
        $run = Invoke-ValidationChild -Root $project
        $run.ExitCode | Should -Be 0
        $run.Output | Should -Match 'JavaSyntax'
    }

    It 'skips Java sources when a Gradle build file is present (honest, not a pass)' -Skip:(Get-Command gradle -ErrorAction SilentlyContinue) {
        $project = Join-Path $script:tempRoot 'gradle-java'
        $null = New-Item -ItemType Directory -Path $project -Force
        Set-Content -LiteralPath (Join-Path $project 'build.gradle') -Encoding UTF8 -Value 'plugins { id "java" }'
        Set-Content -LiteralPath (Join-Path $project 'Good.java') -Encoding UTF8 -Value 'class Good { }'
        $run = Invoke-ValidationChild -Root $project
        $run.ExitCode | Should -Be 0
        $run.Output | Should -Match 'JavaSyntax'
        $run.Output | Should -Match 'SKIP'
    }

    It 'skips Rust sources without a Cargo.toml (honest, not a pass)' -Skip:(-not $hasCargo -or (Get-Command rustc -ErrorAction SilentlyContinue)) {
        $project = Join-Path $script:tempRoot 'loose-rust'
        $null = New-Item -ItemType Directory -Path $project -Force
        Set-Content -LiteralPath (Join-Path $project 'lib.rs') -Encoding UTF8 -Value 'fn main() {}'
        $run = Invoke-ValidationChild -Root $project
        $run.ExitCode | Should -Be 0
        $run.Output | Should -Match 'RustSyntax'
        $run.Output | Should -Match 'SKIP'
    }

    It 'fails on a broken Rust source when cargo and Cargo.toml are available' -Skip:(-not $hasCargo) {
        $project = Join-Path $script:tempRoot 'broken-rust'
        $null = New-Item -ItemType Directory -Path $project -Force
        Set-Content -LiteralPath (Join-Path $project 'Cargo.toml') -Encoding UTF8 -Value "[package]`nname = `"broken`"`nversion = `"0.1.0`"`n[lib]`npath = `"lib.rs`""
        Set-Content -LiteralPath (Join-Path $project 'lib.rs') -Encoding UTF8 -Value 'fn broken( { }'
        $run = Invoke-ValidationChild -Root $project
        $run.ExitCode | Should -Be 1
        $run.Output | Should -Match 'RustSyntax'
    }

    It 'does not count a skipped toolchain as a pass' -Skip:($hasPython -and $hasNode) {
        $project = Join-Path $script:tempRoot 'skip-check'
        $null = New-Item -ItemType Directory -Path $project -Force
        Set-Content -LiteralPath (Join-Path $project 'good.py') -Encoding UTF8 -Value 'value = 1'
        $run = Invoke-ValidationChild -Root $project
        $run.ExitCode | Should -Be 0
        $run.Output | Should -Match 'SKIP'
    }
}
