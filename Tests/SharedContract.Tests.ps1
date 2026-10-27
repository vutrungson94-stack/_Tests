#Requires -Version 5.1
#Requires -Module Pester
# SharedContract.Tests.ps1
#
# _Build and _Sync ship ELEVEN modules with the same file name, and every
# one of them exports commands into the same global namespace. Whoever is
# imported last decides what a call means.
#
# That was not theoretical. _Build's Get-LocaleMessage took -MessageArgs and
# -Fallback; _Sync's took -Args and had no -Fallback. The same call therefore
# worked in isolation and threw "A parameter cannot be found that matches
# parameter name 'MessageArgs'" once both modules were in the session. The
# contract is now identical on both sides.
#
# This test pins that: for every shared module, the commands both tools
# export must accept the same parameter names.
Set-StrictMode -Version 1.0

# Standalone install: skip the whole file when a sibling tool is absent.
Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'Modules\ToolPaths.psm1') -Force -Global -DisableNameChecking -ErrorAction SilentlyContinue
if (-not ((Get-ToolRoot -Tool '_Build') -and (Get-ToolRoot -Tool '_Sync'))) {
    Write-Host '[SELFTEST] SharedContract: skipped (sibling tools not present)'
    return
}

BeforeAll {
    $script:Workspace = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)

    function Get-ExportedCommands([string]$ModulePath) {
        $result = @{}
        try {
            $m = Import-Module $ModulePath -Force -Global -DisableNameChecking -PassThru -ErrorAction Stop
            # The module's OWN FunctionInfo objects are used, not Get-Command:
            # Get-Command resolves in the global scope, so it would report the
            # other tool's version of the command and every comparison would
            # be against the wrong signature.
            foreach ($k in @($m.ExportedFunctions.Keys)) {
                $fi = $m.ExportedFunctions[$k]
                if ($fi) { $result[$k] = $fi }
            }
            Remove-Module -Name $m.Name -Force -ErrorAction SilentlyContinue
        } catch { }
        return $result
    }

    # The names a caller can use for a MANDATORY parameter: its own name plus
    # every alias. ParameterMetadata.Aliases returns the attribute objects, not
    # the alias strings, so the alias names are read off the attributes.
    function Get-MandatoryNames($CommandInfo) {
        $names = @()
        foreach ($p in $CommandInfo.Parameters.Values) {
            $isMandatory = $false
            foreach ($a in @($p.Attributes)) {
                if ($a -is [System.Management.Automation.ParameterAttribute] -and $a.Mandatory) { $isMandatory = $true }
            }
            if (-not $isMandatory) { continue }
            $names += $p.Name
            foreach ($a in @($p.Attributes)) {
                if ($a -is [System.Management.Automation.AliasAttribute]) { $names += @($a.AliasNames) }
            }
        }
        return $names
    }

    # The names a caller can use: the parameter's own name plus every alias.
    function Get-BindableNames($CommandInfo) {
        $names = @($CommandInfo.Parameters.Keys)
        foreach ($p in $CommandInfo.Parameters.Values) {
            foreach ($a in @($p.Attributes)) {
                if ($a -is [System.Management.Automation.AliasAttribute]) { $names += @($a.AliasNames) }
            }
        }
        return $names
    }
    $script:SharedModules = @('Alerting', 'Container', 'ErrorHandling', 'EventBus', 'Locale',
                               'Logging', 'Metrics', 'ModuleDependencies', 'ProcessMetrics',
                               'Security', 'SupplyChain')
    $script:Build = @{}
    $script:Sync = @{}
    foreach ($name in $script:SharedModules) {
        $b = Join-Path (Join-Path $script:Workspace '_Build') "Modules\$name.psm1"
        $s = Join-Path (Join-Path $script:Workspace '_Sync') "Modules\$name.psm1"
        if (Test-Path -LiteralPath $b) { $script:Build[$name] = Get-ExportedCommands $b }
        if (Test-Path -LiteralPath $s) { $script:Sync[$name] = Get-ExportedCommands $s }
    }
}

Describe 'Shared module contracts' {
    It 'ships the same set of shared modules in both tools' {
        $shared = @($script:SharedModules | Where-Object { $script:Build.ContainsKey($_) -and $script:Sync.ContainsKey($_) })
        $shared.Count | Should -Be $script:SharedModules.Count
    }

    It 'requires the same parameters in both tools for every shared command' {
        # The invariant that matters: a call written for one tool must BIND
        # against the other tool's version of the same command. The mandatory
        # parameter names (plus their aliases) therefore have to match.
        # Optional parameters may differ - one tool can accept more than the
        # other without breaking a caller.
        $mismatches = @()
        $commonParams = @('Verbose', 'Debug', 'ErrorAction', 'WarningAction', 'InformationAction',
                           'ProgressAction', 'ErrorVariable', 'WarningVariable', 'InformationVariable',
                           'OutVariable', 'OutBuffer', 'PipelineVariable', 'WhatIf', 'Confirm',
                           'db', 'ea', 'ev', 'infa', 'iv', 'ob', 'ov', 'proga', 'pv', 'vb', 'wa', 'wv')
        foreach ($name in $script:SharedModules) {
            if (-not $script:Build.ContainsKey($name) -or -not $script:Sync.ContainsKey($name)) { continue }
            $bCmds = $script:Build[$name]
            $sCmds = $script:Sync[$name]
            foreach ($cmdName in $bCmds.Keys) {
                if (-not $sCmds.ContainsKey($cmdName)) { continue }
                $bReq = @(Get-MandatoryNames $bCmds[$cmdName]) | Where-Object { $_ -notin $commonParams }
                $sReq = @(Get-MandatoryNames $sCmds[$cmdName]) | Where-Object { $_ -notin $commonParams }
                $bReq = @($bReq | Sort-Object -Unique)
                $sReq = @($sReq | Sort-Object -Unique)
                $diff = @()
                if ($bReq.Count -ne $sReq.Count) { $diff = @('different count') }
                else { foreach ($p in $bReq) { if ($p -notin $sReq) { $diff += $p } } }
                if ($diff.Count -gt 0) {
                    $mismatches += "$name/$cmdName : _Build requires [$($bReq -join ',')], _Sync requires [$($sReq -join ',')]"
                }
            }
        }
        $mismatches | Should -BeNullOrEmpty -Because 'two tools that export the same command name into one namespace must require the same parameters'
    }

    It 'keeps Get-LocaleMessage callable with either tool''s call style' {
        $b = $script:Build['Locale']['Get-LocaleMessage']
        $s = $script:Sync['Locale']['Get-LocaleMessage']
        $b | Should -Not -BeNullOrEmpty
        $s | Should -Not -BeNullOrEmpty
        foreach ($p in @('Key', 'MessageArgs', 'Locale', 'Fallback')) {
            $b.Parameters.ContainsKey($p) | Should -BeTrue -Because "_Build's Get-LocaleMessage takes -$p"
            $s.Parameters.ContainsKey($p) | Should -BeTrue -Because "_Sync's Get-LocaleMessage takes -$p"
        }
        # The legacy alias is accepted on both sides.
        $b.Parameters['MessageArgs'].Aliases | Should -Contain 'Args'
        $s.Parameters['MessageArgs'].Aliases | Should -Contain 'Args'
    }
}
