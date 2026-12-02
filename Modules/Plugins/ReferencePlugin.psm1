# ReferencePlugin.psm1 - canonical example of the gtest plugin contract.
#
# This plugin is INTENTIONALLY INERT: it only claims a project type when a
# project contains the marker file `.gtest-reference-plugin`, so loading it
# never changes the behaviour of real projects. Copy this file to implement a
# real custom adapter, then drop it in Modules/Plugins/ (or a project's
# plugins/ or gtest-plugins/ folder) and gtest auto-imports it.
#
# Contract (see AGENTS.md §1 and Tests/PluginContract.Tests.ps1):
#   Get-CustomProjectType     - claim a project type for a directory, or $null.
#   Invoke-PluginProjectTests - run tests for a claimed type; return a result
#                               object (ExitCode/Output/Counts/Coverage/Command)
#                               or $null to decline.
#
# A plugin may export either or both commands. `Test-GTestPlugin` accepts a
# module that exports at least one of them; `plugin.json` (name + semver) is an
# optional manifest validated by `Test-PluginManifest`.
Set-StrictMode -Version 1.0

function Get-CustomProjectType {
    <#
    .SYNOPSIS
        Claim the 'reference' project type when the marker file is present.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ProjectDir)

    $marker = Join-Path $ProjectDir '.gtest-reference-plugin'
    if (Test-Path -LiteralPath $marker -PathType Leaf) { return 'reference' }
    return $null
}

function Invoke-PluginProjectTests {
    <#
    .SYNOPSIS
        Run tests for a 'reference' project.
    .DESCRIPTION
        A reference adapter ships no real toolchain, so it reports an honest
        result with no fabricated counts instead of pretending to verify code.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ProjectDir,
        [Parameter(Mandatory)][string]$Type,
        [switch]$Coverage
    )

    if ($Type -ne 'reference') { return $null }
    return [PSCustomObject]@{
        ExitCode = 0
        Output   = 'reference plugin: example adapter, no toolchain (copy this file to implement a real one)'
        Counts   = $null
        Coverage = $null
        Command  = 'reference-plugin'
    }
}

Export-ModuleMember -Function @('Get-CustomProjectType', 'Invoke-PluginProjectTests')