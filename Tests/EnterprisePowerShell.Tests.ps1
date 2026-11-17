#Requires -Version 5.1
#Requires -Module Pester

<#
.SYNOPSIS
    Enterprise hygiene gate for PowerShell tools.
.DESCRIPTION
    PowerShell projects were reported as "language not measured" even though
    the harness already owned process metrics for its own tree. These tests pin
    the new route: a PowerShell project with a `process-baseline.json` is
    measured and ratcheted, a project without a baseline is measured but
    skipped, and a duplicate function turns the gate red.
#>

Set-StrictMode -Version 1.0

Describe 'Enterprise hygiene - PowerShell projects' {
    BeforeAll {
        $script:hygieneModule = Join-Path (Split-Path -Parent $PSScriptRoot) 'Helpers/EnterpriseHygiene.psm1'
        Import-Module $script:hygieneModule -Force -Global -DisableNameChecking -ErrorAction Stop
        $script:tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('gtest-pshygiene-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
        $null = New-Item -ItemType Directory -Path $script:tempRoot -Force

        function New-PowerShellProject {
            param(
                [Parameter(Mandatory)][string]$Name,
                [switch]$Duplicate,
                [switch]$NoBaseline
            )
            $root = Join-Path $script:tempRoot $Name
            $null = New-Item -ItemType Directory -Path $root -Force
            Set-Content -LiteralPath (Join-Path $root 'Module.psm1') -Encoding UTF8 -Value @'
Set-StrictMode -Version 1.0
function Get-Thing {
    return 1
}
Export-ModuleMember -Function Get-Thing
'@
            $runLines = @(
                '$modulePath = Join-Path $PSScriptRoot ''Module.psm1''',
                'Import-Module $modulePath -Force',
                'Get-Thing'
            )
            if ($Duplicate) {
                Set-Content -LiteralPath (Join-Path $root 'Other.psm1') -Encoding UTF8 -Value @'
Set-StrictMode -Version 1.0
function Get-Thing {
    return 2
}
Export-ModuleMember -Function Get-Thing
'@
                $runLines += 'Import-Module (Join-Path $PSScriptRoot ''Other.psm1'') -Force'
            }
            Set-Content -LiteralPath (Join-Path $root 'run.ps1') -Encoding UTF8 -Value ($runLines -join [Environment]::NewLine)

            if (-not $NoBaseline) {
                $baseline = [PSCustomObject]@{
                    adoptionFloor = [PSCustomObject]@{
                        orphanModules      = [PSCustomObject]@{ minAdoption = 1.0 }
                        duplicateFunctions = [PSCustomObject]@{ minAdoption = 1.0 }
                        hardcodedPaths     = [PSCustomObject]@{ minAdoption = 1.0 }
                    }
                }
                $baseline | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $root 'process-baseline.json') -Encoding UTF8
            }
            return $root
        }

        function New-MinimalPowerShellProject {
            param([Parameter(Mandatory)][string]$Name)
            $root = Join-Path $script:tempRoot $Name
            $null = New-Item -ItemType Directory -Path $root -Force
            Set-Content -LiteralPath (Join-Path $root 'run.ps1') -Encoding UTF8 -Value 'Write-Output "hello"'
            $baseline = [PSCustomObject]@{
                adoptionFloor = [PSCustomObject]@{
                    orphanModules      = [PSCustomObject]@{ minAdoption = 1.0 }
                    duplicateFunctions = [PSCustomObject]@{ minAdoption = 1.0 }
                    hardcodedPaths     = [PSCustomObject]@{ minAdoption = 1.0 }
                }
            }
            $baseline | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $root 'process-baseline.json') -Encoding UTF8
            return $root
        }
    }

    AfterAll {
        if (Test-Path -LiteralPath $script:tempRoot) {
            Remove-Item -LiteralPath $script:tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'detects a PowerShell project as its own language' {
        $root = New-PowerShellProject -Name 'detect'
        Get-EnterpriseProjectLanguage -ProjectRoot $root | Should -Be 'powershell'
    }

    It 'does not route a Node project with a build script through PowerShell hygiene' {
        $root = Join-Path $script:tempRoot 'node-with-ps'
        $null = New-Item -ItemType Directory -Path $root -Force
        Set-Content -LiteralPath (Join-Path $root 'package.json') -Encoding UTF8 -Value '{"name":"node-project","private":true}'
        Set-Content -LiteralPath (Join-Path $root 'build.ps1') -Encoding UTF8 -Value 'Write-Output "build"'
        Get-EnterpriseProjectLanguage -ProjectRoot $root | Should -Be 'node'
    }

    It 'passes a clean PowerShell project inside its committed envelope' {
        $root = New-PowerShellProject -Name 'clean'
        $result = Invoke-EnterpriseProjectGate -ProjectRoot $root
        $result.Skipped | Should -BeFalse
        $result.Pass | Should -BeTrue
        $result.Metrics.ClassCount | Should -Be 3
        $result.Reason | Should -Match 'within measured envelope'
    }

    It 'treats a project with no modules or functions as at parity' {
        $root = New-MinimalPowerShellProject -Name 'minimal'
        $result = Invoke-EnterpriseProjectGate -ProjectRoot $root
        $result.Skipped | Should -BeFalse
        $result.Pass | Should -BeTrue
        $orphan = @($result.Metrics.Classes | Where-Object { $_.Class -eq 'orphanModules' })[0]
        $duplicate = @($result.Metrics.Classes | Where-Object { $_.Class -eq 'duplicateFunctions' })[0]
        $orphan.Adoption | Should -Be 1
        $duplicate.Adoption | Should -Be 1
    }

    It 'measures but skips a PowerShell project without a baseline' {
        $root = New-PowerShellProject -Name 'no-baseline' -NoBaseline
        $result = Invoke-EnterpriseProjectGate -ProjectRoot $root
        $result.Skipped | Should -BeTrue
        $result.Pass | Should -BeTrue
        $result.Reason | Should -Match 'no process-baseline.json'
        $result.Metrics.ClassCount | Should -Be 3
    }

    It 'fails on a duplicate function beyond the envelope' {
        $root = New-PowerShellProject -Name 'duplicate' -Duplicate
        $result = Invoke-EnterpriseProjectGate -ProjectRoot $root
        $result.Skipped | Should -BeFalse
        $result.Pass | Should -BeFalse
        $result.Reason | Should -Match 'ratchet violation'
    }
}
