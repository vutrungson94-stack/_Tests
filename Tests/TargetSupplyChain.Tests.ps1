#Requires -Version 5.1
#Requires -Module Pester

<#
.SYNOPSIS
    Tests for the offline target SBOM inventory.
.DESCRIPTION
    The generator must read lockfiles, not call a network audit service. These
    fixtures cover package-lock v3, requirements.txt and a .NET assets file,
    plus the explicit SKIP when no manifest exists.
#>

Set-StrictMode -Version 1.0

Describe 'Target supply chain - offline SBOM' {
    BeforeAll {
        $script:module = Join-Path (Split-Path -Parent $PSScriptRoot) 'Modules/TargetSupplyChain.psm1'
        Import-Module $script:module -Force -Global -DisableNameChecking -ErrorAction Stop
        $script:tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('gtest-sbom-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
        $null = New-Item -ItemType Directory -Path $script:tempRoot -Force
    }

    AfterAll {
        if (Test-Path -LiteralPath $script:tempRoot) {
            Remove-Item -LiteralPath $script:tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'reads a package-lock v3 inventory including scoped and dev packages' {
        $root = Join-Path $script:tempRoot 'node-lock'
        $null = New-Item -ItemType Directory -Path $root -Force
        Set-Content -LiteralPath (Join-Path $root 'package.json') -Encoding UTF8 -Value '{"name":"demo","private":true}'
        Set-Content -LiteralPath (Join-Path $root 'package-lock.json') -Encoding UTF8 -Value @'
{
  "name": "demo",
  "lockfileVersion": 3,
  "packages": {
    "": { "name": "demo" },
    "node_modules/left-pad": { "version": "1.3.0" },
    "node_modules/@scope/pkg": { "version": "2.0.0", "dev": true }
  }
}
'@
        $dependencies = @(Get-TargetDependencyInventory -ProjectRoot $root -Language node)
        $dependencies.Count | Should -Be 2
        @($dependencies | Where-Object Name -eq 'left-pad')[0].Version | Should -Be '1.3.0'
        @($dependencies | Where-Object Name -eq '@scope/pkg')[0].Scope | Should -Be 'dev'
    }

    It 'writes a CycloneDX SBOM with purls' {
        $root = Join-Path $script:tempRoot 'node-sbom'
        $null = New-Item -ItemType Directory -Path $root -Force
        Set-Content -LiteralPath (Join-Path $root 'package-lock.json') -Encoding UTF8 -Value @'
{
  "name": "demo",
  "lockfileVersion": 3,
  "packages": {
    "": { "name": "demo" },
    "node_modules/left-pad": { "version": "1.3.0" }
  }
}
'@
        $output = Join-Path $script:tempRoot 'sbom-out'
        $result = Invoke-TargetSupplyChainChecks -ProjectRoot $root -Language node -OutputDirectory $output
        $result.Passed | Should -BeTrue
        $result.Skipped | Should -BeFalse
        $result.ComponentCount | Should -Be 1
        Test-Path -LiteralPath $result.SbomPath -PathType Leaf | Should -BeTrue

        $sbom = Get-Content -LiteralPath $result.SbomPath -Raw | ConvertFrom-Json
        $sbom.bomFormat | Should -Be 'CycloneDX'
        $sbom.specVersion | Should -Be '1.5'
        $sbom.components.Count | Should -Be 1
        $sbom.components[0].purl | Should -Be 'pkg:npm/left-pad@1.3.0'
    }

    It 'reads requirements.txt pins' {
        $root = Join-Path $script:tempRoot 'python-req'
        $null = New-Item -ItemType Directory -Path $root -Force
        Set-Content -LiteralPath (Join-Path $root 'requirements.txt') -Encoding UTF8 -Value @'
# runtime
requests==2.31.0
pytest>=7.0
'@
        $dependencies = @(Get-TargetDependencyInventory -ProjectRoot $root -Language python)
        $dependencies.Count | Should -Be 2
        @($dependencies | Where-Object Name -eq 'requests')[0].Version | Should -Be '2.31.0'
    }

    It 'reads a .NET project.assets.json package inventory' {
        $root = Join-Path $script:tempRoot 'dotnet-assets'
        $null = New-Item -ItemType Directory -Path (Join-Path $root 'obj') -Force
        Set-Content -LiteralPath (Join-Path $root 'obj\project.assets.json') -Encoding UTF8 -Value @'
{
  "libraries": {
    "Newtonsoft.Json/13.0.3": { "type": "package" },
    "Demo/1.0.0": { "type": "project" }
  }
}
'@
        $dependencies = @(Get-TargetDependencyInventory -ProjectRoot $root -Language dotnet)
        $dependencies.Count | Should -Be 1
        $dependencies[0].Name | Should -Be 'Newtonsoft.Json'
        $dependencies[0].Version | Should -Be '13.0.3'
    }

    It 'skips a project with no readable manifest' {
        $root = Join-Path $script:tempRoot 'empty'
        $null = New-Item -ItemType Directory -Path $root -Force
        $result = Invoke-TargetSupplyChainChecks -ProjectRoot $root -Language node -OutputDirectory (Join-Path $script:tempRoot 'empty-out')
        $result.Passed | Should -BeTrue
        $result.Skipped | Should -BeTrue
        $result.Reason | Should -Match 'no readable dependency manifest'
    }
}
