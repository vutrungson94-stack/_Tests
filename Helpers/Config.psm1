# Config.psm1 - single owner for reading gtest.config.json.
#
# AGENTS.md §1 rule: "every key must be consumed; a key nothing reads is a
# finding." This module makes that rule falsifiable: it reads the config once,
# exposes typed accessors, and `Test-GTestConfigConsumed` walks every leaf key
# and fails when a key is neither read by code (ConsumedKeys) nor explicitly
# reserved with a documented reason (ReservedKeys). The self-test config gate
# calls it, so adding a config key without wiring a reader turns the gate red.
Set-StrictMode -Version 1.0

# Leaf key paths the harness actually reads. Keep this list in sync with the
# code that reads each key; the config gate fails when a config leaf is missing
# from either this list or ReservedKeys.
$script:ConsumedKeys = @(
    'project.gitignorePatterns'          # gtest.ps1 (auto .gitignore append)
    'supplyChain.enabled'                # HarnessSupplyChain.psm1
    'supplyChain.format'                 # HarnessSupplyChain.psm1
    'supplyChain.outputDir'              # HarnessSupplyChain.psm1
    'supplyChain.sbomName'               # HarnessSupplyChain.psm1
    'supplyChain.policy.enabled'         # HarnessSupplyChain.psm1
    'supplyChain.policy.allowList'       # HarnessSupplyChain.psm1
    'supplyChain.policy.denyList'        # HarnessSupplyChain.psm1
    'supplyChain.policy.enforcement'     # HarnessSupplyChain.psm1
    'supplyChain.provenance.enabled'     # HarnessSupplyChain.psm1
    'plugins.enabled'                    # gtest.ps1 (plugin loader)
    'plugins.enabledPlugins'             # gtest.ps1 (plugin loader)
    'plugins.disabledPlugins'            # gtest.ps1 (plugin loader)
    'security.enabled'                   # SecretScanner.psm1
    'security.blockOnMatch'              # SecretScanner.psm1
    'security.secretPatterns'            # SecretScanner.psm1
    'security.sensitivePatterns'         # SecretScanner.psm1
    'security.ignorePatterns'            # SecretScanner.psm1
    'security.ignoreFiles'               # SecretScanner.psm1
    'security.entropyCheck'              # SecretScanner.psm1
    'security.entropyThreshold'          # SecretScanner.psm1
    'security.entropyAllow'              # SecretScanner.psm1
    'telemetry.enabled'                  # Telemetry.psm1
    'telemetry.anonymousOnly'            # Telemetry.psm1
    'telemetry.retentionDays'            # Telemetry.psm1
    'telemetry.prometheus.enabled'       # TelemetryExporters.psm1
    'telemetry.prometheus.port'          # TelemetryExporters.psm1
    'telemetry.prometheus.bindAddress'   # TelemetryExporters.psm1
    'telemetry.prometheus.altPorts'      # TelemetryExporters.psm1
    'telemetry.prometheus.metricsPath'   # TelemetryExporters.psm1
    'telemetry.otel.enabled'             # TelemetryExporters.psm1
    'telemetry.otel.endpoint'            # TelemetryExporters.psm1
    'telemetry.otel.metricsPath'         # TelemetryExporters.psm1
    'telemetry.otel.tracesPath'          # TelemetryExporters.psm1
    'telemetry.otel.jsonDepth'           # TelemetryExporters.psm1
    'telemetry.otel.export'              # TelemetryExporters.psm1
    'plugins.minVersion'                 # gtest.ps1 (plugin loader)
)

# Leaf key paths that are deliberately not read yet, each with the reason.
# A reserved key is "consumed by reservation": the gate treats it as accounted
# for, but the reason is printed so the reservation is never silent. Empty when
# every config key has a real reader.
$script:ReservedKeys = @{}

function Get-GTestConfig {
    <#
    .SYNOPSIS
        Read and parse gtest.config.json under a root, or return $null.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Root)

    $path = Join-Path $Root 'gtest.config.json'
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    try {
        return (Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop)
    } catch {
        return $null
    }
}

function Get-GTestConfigSection {
    <#
    .SYNOPSIS
        Return one top-level section of the config, or $null.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Config,
        [Parameter(Mandatory)][string]$Name
    )
    if ($null -eq $Config) { return $null }
    $prop = $Config.PSObject.Properties[$Name]
    if ($prop -and $null -ne $prop.Value) { return $prop.Value }
    return $null
}

function Get-GTestConfigLeafPaths {
    <#
    .SYNOPSIS
        Walk the config tree and return every leaf key path (arrays are leaves).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Config)

    $leaves = New-Object System.Collections.Generic.List[string]

    function Add-GTestConfigLeaf {
        param($Node, [string]$Prefix)
        if ($null -eq $Node) { return }
        if ($Node -is [System.Array]) {
            if ($Prefix) { $leaves.Add($Prefix) }
            return
        }
        if ($Node -is [PSCustomObject]) {
            foreach ($p in $Node.PSObject.Properties) {
                $child = if ($Prefix) { "$Prefix.$($p.Name)" } else { [string]$p.Name }
                Add-GTestConfigLeaf -Node $p.Value -Prefix $child
            }
            return
        }
        # scalar leaf
        if ($Prefix) { $leaves.Add($Prefix) }
    }

    Add-GTestConfigLeaf -Node $Config -Prefix ''
    return @($leaves)
}

function Test-GTestConfigConsumed {
    <#
    .SYNOPSIS
        Verify every config leaf key is read by code or explicitly reserved.
    .DESCRIPTION
        Returns an object with:
          - Passed: $true when every leaf is consumed or reserved.
          - Unconsumed: leaf paths that are neither read nor reserved.
          - Reserved: reserved leaf paths that were present (with reasons).
        This is the evidence behind AGENTS.md §1 "a key nothing reads is a
        finding": a new config key without a reader fails the config gate.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Config)

    $consumed = @{}
    foreach ($k in $script:ConsumedKeys) { $consumed[$k] = $true }

    $unconsumed = New-Object System.Collections.Generic.List[string]
    $reservedSeen = New-Object System.Collections.Generic.List[object]

    foreach ($leaf in @(Get-GTestConfigLeafPaths -Config $Config)) {
        if ($consumed.ContainsKey($leaf)) { continue }
        if ($script:ReservedKeys.ContainsKey($leaf)) {
            $reservedSeen.Add([PSCustomObject]@{ Key = $leaf; Reason = $script:ReservedKeys[$leaf] })
            continue
        }
        $unconsumed.Add($leaf)
    }

    return [PSCustomObject]@{
        Passed     = ($unconsumed.Count -eq 0)
        Unconsumed = $unconsumed.ToArray()
        Reserved   = $reservedSeen.ToArray()
    }
}

function Get-GTestReservedConfigKeys {
    <#
    .SYNOPSIS
        Return the reserved config keys and their reasons (for docs / gates).
    #>
    [CmdletBinding()]
    param()
    $out = @()
    foreach ($k in ($script:ReservedKeys.Keys | Sort-Object)) {
        $out += [PSCustomObject]@{ Key = $k; Reason = $script:ReservedKeys[$k] }
    }
    return @($out)
}

function Test-GTestConfigSchema {
    <#
    .SYNOPSIS
        Deep-validate config against the schema, including nested required keys.
    .DESCRIPTION
        The self-test config gate checks top-level sections; this walks nested
        objects (supplyChain.policy, telemetry.prometheus, telemetry.otel, ...)
        and fails when a required key is missing at any depth. Returns
        { Passed, Errors }.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Config,
        [Parameter(Mandatory)]$Schema
    )
    $errors = New-Object System.Collections.Generic.List[string]

    function Add-GTestSchemaCheck {
        param($SchemaNode, $ConfigNode, [string]$Path)
        if ($null -eq $SchemaNode) { return }
        if ($SchemaNode.PSObject.Properties['required'] -and $SchemaNode.required) {
            foreach ($req in @($SchemaNode.required)) {
                $has = ($null -ne $ConfigNode -and $null -ne $ConfigNode.PSObject.Properties[$req])
                if (-not $has) { $errors.Add("missing required key: $Path$req") }
            }
        }
        if ($SchemaNode.PSObject.Properties['properties'] -and $SchemaNode.properties) {
            foreach ($p in $SchemaNode.properties.PSObject.Properties) {
                $childSchema = $p.Value
                if (-not ($childSchema -and $childSchema.PSObject.Properties['properties'])) { continue }
                $childConfig = $null
                if ($ConfigNode -and $ConfigNode.PSObject.Properties[$p.Name]) { $childConfig = $ConfigNode.PSObject.Properties[$p.Name].Value }
                $childPath = if ($Path) { "$Path$($p.Name)." } else { "$($p.Name)." }
                Add-GTestSchemaCheck -SchemaNode $childSchema -ConfigNode $childConfig -Path $childPath
            }
        }
    }

    $meta = @('$schema', 'title', 'description', 'type', 'required', 'properties', 'additionalProperties', 'default')
    foreach ($p in $Schema.PSObject.Properties) {
        if ($p.Name -in $meta) { continue }
        $sectionConfig = $null
        if ($Config.PSObject.Properties[$p.Name]) { $sectionConfig = $Config.PSObject.Properties[$p.Name].Value }
        Add-GTestSchemaCheck -SchemaNode $p.Value -ConfigNode $sectionConfig -Path "$($p.Name)."
    }

    return [PSCustomObject]@{
        Passed = ($errors.Count -eq 0)
        Errors = $errors.ToArray()
    }
}

Export-ModuleMember -Function @(
    'Get-GTestConfig',
    'Get-GTestConfigSection',
    'Get-GTestConfigLeafPaths',
    'Test-GTestConfigConsumed',
    'Test-GTestConfigSchema',
    'Get-GTestReservedConfigKeys'
)