#Requires -Version 5.1
#Requires -Module Pester

<#
.SYNOPSIS
    Tests for the .NET SDK locator.
.DESCRIPTION
    The machine may have a runtime-only dotnet on PATH while the SDK lives in
    %USERPROFILE%\.dotnet. The locator must return a root that actually has
    sdk/ and a runnable dotnet executable. These tests skip when no SDK is
    installed anywhere; CI installs .NET 8 so they run there.
#>

Set-StrictMode -Version 1.0

$locatorModule = Join-Path (Split-Path -Parent $PSScriptRoot) 'Helpers/DotnetLocator.psm1'
Import-Module $locatorModule -Force -Global -DisableNameChecking -ErrorAction Stop
$discoveredInstallations = @(Get-DotnetSdkInstallation)
$hasSdk = ($discoveredInstallations.Count -gt 0)

Describe 'DotnetLocator - SDK discovery' {
    BeforeAll {
        $locatorModule = Join-Path (Split-Path -Parent $PSScriptRoot) 'Helpers/DotnetLocator.psm1'
        Import-Module $locatorModule -Force -Global -DisableNameChecking -ErrorAction Stop
        $script:installations = @(Get-DotnetSdkInstallation)
    }

    It 'finds at least one installation with an sdk folder' -Skip:(-not $hasSdk) {
        $script:installations.Count | Should -BeGreaterThan 0
    }

    It 'returns a runnable executable and a real SDK directory' -Skip:(-not $hasSdk) {
        $first = $script:installations[0]
        Test-Path -LiteralPath $first.Exe -PathType Leaf | Should -BeTrue
        Test-Path -LiteralPath $first.SdkDir -PathType Container | Should -BeTrue
        $first.Version | Should -Not -BeNullOrEmpty
        $first.Root | Should -Not -BeNullOrEmpty
        $versionOutput = & $first.Exe --version 2>&1 | Out-String
        $LASTEXITCODE | Should -Be 0
        $versionOutput.Trim() | Should -Not -BeNullOrEmpty
    }
}
