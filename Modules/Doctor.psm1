# Doctor.psm1 - read-only environment diagnostics for the harness.
#
# `gtest -Doctor` answers "why did this project skip?" before a run: it lists
# every toolchain the runner can use, its version and path. It does not change
# files and does not fail when a tool is missing.
Set-StrictMode -Version 1.0

$dotnetLocatorPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'Helpers/DotnetLocator.psm1'
if (Test-Path -LiteralPath $dotnetLocatorPath -PathType Leaf) {
    Import-Module $dotnetLocatorPath -Force -Global -DisableNameChecking -ErrorAction SilentlyContinue
}

function Get-ToolDoctorEntry {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Command,
        [string[]]$VersionArgs = @()
    )

    $resolved = Get-Command $Command -ErrorAction SilentlyContinue
    if (-not $resolved) {
        return [PSCustomObject]@{ Name = $Name; Available = $false; Version = ''; Path = ''; Note = 'not on PATH' }
    }

    $version = ''
    $available = $true
    $note = ''
    try {
        $output = & $resolved.Source @VersionArgs 2>&1 | Out-String
        $probeExit = $LASTEXITCODE
        $lines = @($output -split "`r?`n" | Where-Object { $_.Trim() })
        if ($lines.Count -gt 0) { $version = $lines[0].Trim() }
        if ($null -ne $probeExit -and $probeExit -ne 0) {
            $available = $false
            $note = "version probe exited $probeExit"
        }
    } catch {
        $available = $false
        $note = 'version probe failed'
    }
    return [PSCustomObject]@{
        Name = $Name; Available = $available; Version = $version; Path = $resolved.Source; Note = $note
    }
}

function Get-HarnessDoctor {
    <#
    .SYNOPSIS
        Collect the harness toolchain status.
    #>
    [CmdletBinding()]
    param()

    $entries = @()
    $pwshPath = (Get-Command pwsh -ErrorAction SilentlyContinue).Source
    if (-not $pwshPath) { $pwshPath = $PSHOME }
    $entries += [PSCustomObject]@{
        Name = 'PowerShell'; Available = $true; Version = $PSVersionTable.PSVersion.ToString()
        Path = $pwshPath; Note = ''
    }

    $pester = Get-Module -ListAvailable Pester -ErrorAction SilentlyContinue |
        Sort-Object Version -Descending | Select-Object -First 1
    $entries += [PSCustomObject]@{
        Name = 'Pester'
        Available = ($null -ne $pester)
        Version = $(if ($pester) { $pester.Version.ToString() } else { '' })
        Path = $(if ($pester) { $pester.Path } else { '' })
        Note = $(if ($pester) { '' } else { 'module not installed' })
    }

    $dotnetInstallations = @()
    if (Get-Command Get-DotnetSdkInstallation -ErrorAction SilentlyContinue) {
        $dotnetInstallations = @(Get-DotnetSdkInstallation)
    }
    if ($dotnetInstallations.Count -gt 0) {
        $entries += [PSCustomObject]@{
            Name = 'dotnet SDK'; Available = $true; Version = $dotnetInstallations[0].Version
            Path = $dotnetInstallations[0].Exe; Note = "$($dotnetInstallations.Count) installation(s)"
        }
    } else {
        $entries += [PSCustomObject]@{ Name = 'dotnet SDK'; Available = $false; Version = ''; Path = ''; Note = 'no SDK found (PATH, DOTNET_ROOT, user profile)' }
    }

    $entries += Get-ToolDoctorEntry -Name 'node' -Command 'node' -VersionArgs @('--version')
    $entries += Get-ToolDoctorEntry -Name 'npm' -Command 'npm' -VersionArgs @('--version')
    $entries += Get-ToolDoctorEntry -Name 'python' -Command 'python' -VersionArgs @('--version')
    $entries += Get-ToolDoctorEntry -Name 'pytest' -Command 'python' -VersionArgs @('-m', 'pytest', '--version')
    $entries += Get-ToolDoctorEntry -Name 'go' -Command 'go' -VersionArgs @('version')
    $entries += Get-ToolDoctorEntry -Name 'cargo' -Command 'cargo' -VersionArgs @('--version')
    $entries += Get-ToolDoctorEntry -Name 'maven' -Command 'mvn' -VersionArgs @('--version')
    $entries += Get-ToolDoctorEntry -Name 'gradle' -Command 'gradle' -VersionArgs @('--version')
    $entries += Get-ToolDoctorEntry -Name 'git' -Command 'git' -VersionArgs @('--version')

    return @($entries)
}

function Format-HarnessDoctor {
    <#
    .SYNOPSIS
        Print the doctor entries as a compact table.
    #>
    param([Parameter(Mandatory)]$Entries)

    Write-Host ""
    Write-Host "  Harness Doctor" -ForegroundColor Cyan
    Write-Host "  ==============" -ForegroundColor Cyan
    foreach ($entry in @($Entries)) {
        $icon = if ($entry.Available) { '[v]' } else { '[ ]' }
        $color = if ($entry.Available) { 'Green' } else { 'Yellow' }
        $detail = if ($entry.Available) {
            "$($entry.Name): $($entry.Version) ($($entry.Path))"
        } else {
            "$($entry.Name): SKIP ($($entry.Note))"
        }
        Write-Host "  $icon $detail" -ForegroundColor $color
    }
    Write-Host ""
}

function Get-PluginDoctorEntries {
    <#
    .SYNOPSIS
        List plugin modules and their contract capabilities (read-only).
    .DESCRIPTION
        Scans the given plugin directories (default Modules/Plugins) and reports
        each module's capabilities via Get-PluginCapabilities when available.
    #>
    [CmdletBinding()]
    param([string[]]$PluginDirs = @())

    if (-not $PluginDirs -or $PluginDirs.Count -eq 0) {
        $PluginDirs = @((Join-Path (Split-Path -Parent $PSScriptRoot) 'Modules/Plugins'))
    }
    $entries = @()
    foreach ($dir in $PluginDirs) {
        if (-not (Test-Path -LiteralPath $dir -PathType Container)) { continue }
        foreach ($f in @(Get-ChildItem -LiteralPath $dir -File -Filter '*.psm1' -ErrorAction SilentlyContinue)) {
            $caps = @()
            if (Get-Command Get-PluginCapabilities -ErrorAction SilentlyContinue) {
                try { $caps = @(Get-PluginCapabilities -Path $f.FullName) } catch { $caps = @() }
            }
            $version = ''
            $manifestPath = Join-Path $f.DirectoryName 'plugin.json'
            if (Test-Path -LiteralPath $manifestPath -PathType Leaf) {
                try { $version = [string](Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json).version } catch { }
            }
            $entries += [PSCustomObject]@{
                Name      = $f.BaseName
                Available = $true
                Version   = $version
                Path      = $f.FullName
                Note      = $(if ($caps.Count -gt 0) { "capabilities: $($caps -join ', ')" } else { 'no capabilities' })
            }
        }
    }
    return @($entries)
}

Export-ModuleMember -Function @('Get-HarnessDoctor', 'Format-HarnessDoctor', 'Get-PluginDoctorEntries')
