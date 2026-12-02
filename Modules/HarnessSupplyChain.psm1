#Requires -Version 5.1
# HarnessSupplyChain.psm1 - SBOM and provenance for the _Tests harness itself.
# Complements TargetSupplyChain.psm1 (which describes target projects): this
# module describes the harness's own dependency set (Pester, etc.) so the
# platform's supply-chain posture is complete.

Set-StrictMode -Version 1.0

$script:TestSbomSchema = 'http://cyclonedx.org/schema/bom-1.5.schema.json'

function Get-TestSupplyChainConfig {
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [string]$Root = '',
        [PSCustomObject]$State = $null
    )
    if (-not $Root) { $Root = (Get-Location).Path }
    $cfg = @{
        enabled    = $true
        format     = 'cyclonedx'
        outputDir  = 'build-reports'
        sbomName   = 'gtest-sbom.json'
        policy     = @{ enabled = $true; allowList = @(); denyList = @(); enforcement = 'block' }
        provenance = @{ enabled = $true }
    }
    $configPath = Join-Path $Root 'gtest.config.json'
    if (Test-Path -LiteralPath $configPath -PathType Leaf) {
        try {
            $json = Get-Content -LiteralPath $configPath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($json.supplyChain) {
                $sc = $json.supplyChain
                if ($null -ne $sc.enabled) { $cfg.enabled = [bool]$sc.enabled }
                if ($sc.format) { $cfg.format = [string]$sc.format }
                if ($sc.outputDir) { $cfg.outputDir = [string]$sc.outputDir }
                if ($sc.sbomName) { $cfg.sbomName = [string]$sc.sbomName }
                if ($sc.policy) {
                    if ($null -ne $sc.policy.enabled) { $cfg.policy.enabled = [bool]$sc.policy.enabled }
                    if ($null -ne $sc.policy.allowList) { $cfg.policy.allowList = @($sc.policy.allowList) }
                    if ($null -ne $sc.policy.denyList) { $cfg.policy.denyList = @($sc.policy.denyList) }
                    if ($sc.policy.enforcement) { $cfg.policy.enforcement = [string]$sc.policy.enforcement }
                }
                if ($sc.provenance -and $null -ne $sc.provenance.enabled) { $cfg.provenance.enabled = [bool]$sc.provenance.enabled }
            }
        } catch { }
    }
    return $cfg
}

function Get-TestSupplyChainReportDir {
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Root = '')
    if (-not $Root) { $Root = (Get-Location).Path }
    $cfg = Get-TestSupplyChainConfig -Root $Root
    return (Join-Path $Root $cfg.outputDir)
}

function Get-TestSbomDependencyInventory {
    [CmdletBinding()]
    [OutputType([array])]
    param([string]$Root = '')
    if (-not $Root) { $Root = (Get-Location).Path }
    $items = @()
    $pester = Get-Module -ListAvailable -Name Pester | Sort-Object Version -Descending | Select-Object -First 1
    if ($pester) {
        $items += [PSCustomObject]@{
            Ecosystem = 'powershell'
            Name      = 'Pester'
            Version   = $pester.Version.ToString()
            Scope     = 'dev'
            Manifest  = 'installed module'
        }
    }
    return @($items)
}

function ConvertTo-TestSbomComponent {
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([PSCustomObject]$Dependency)
    $purl = "pkg:powershell/$($Dependency.Name)@$($Dependency.Version)"
    return @{
        type    = 'library'
        name    = $Dependency.Name
        version = $Dependency.Version
        purl    = $purl
        scope   = $Dependency.Scope
    }
}

function New-TestSbom {
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [string]$Root = '',
        [string]$ToolName = 'gtest',
        [string]$ToolVersion = '0.0.0'
    )
    if (-not $Root) { $Root = (Get-Location).Path }
    $deps = @(Get-TestSbomDependencyInventory -Root $Root)
    $components = @()
    foreach ($d in ($deps | Sort-Object Name -Unique)) {
        $components += ConvertTo-TestSbomComponent -Dependency $d
    }
    $rootComponent = @{
        type    = 'application'
        name    = $ToolName
        version = $ToolVersion
    }
    return @{
        bomFormat    = 'CycloneDX'
        specVersion  = '1.5'
        serialNumber = "urn:uuid:$([guid]::NewGuid().ToString())"
        version      = 1
        metadata     = @{
            timestamp = (Get-Date).ToString('o')
            tools     = @(@{ vendor = 'gtest'; name = 'gtest-sbom'; version = $ToolVersion })
            component = $rootComponent
        }
        components   = @($components)
    }
}

function Write-TestSbom {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [string]$Root = '',
        [string]$OutputPath = '',
        [string]$ToolName = 'gtest',
        [string]$ToolVersion = '0.0.0'
    )
    if (-not $Root) { $Root = (Get-Location).Path }
    $sbom = New-TestSbom -Root $Root -ToolName $ToolName -ToolVersion $ToolVersion
    $cfg = Get-TestSupplyChainConfig -Root $Root
    if (-not $OutputPath) {
        $dir = Get-TestSupplyChainReportDir -Root $Root
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        $OutputPath = Join-Path $dir $cfg.sbomName
    } else {
        $parent = Split-Path -Parent $OutputPath
        if ($parent -and -not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    }
    $json = $sbom | ConvertTo-Json -Depth 12
    [System.IO.File]::WriteAllText($OutputPath, $json, [System.Text.UTF8Encoding]::new($false))
    return $OutputPath
}

function New-TestProvenance {
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [string]$Root = '',
        [string]$ToolName = 'gtest',
        [string]$ToolVersion = '0.0.0'
    )
    if (-not $Root) { $Root = (Get-Location).Path }
    $commit = $null; $branch = $null; $dirty = $null
    try {
        $commit = (& git -C $Root rev-parse HEAD 2>$null | Out-String).Trim()
        $branch = (& git -C $Root rev-parse --abbrev-ref HEAD 2>$null | Out-String).Trim()
        $dirty = [bool](& git -C $Root status --porcelain 2>$null)
    } catch { }
    return @{
        subject = @(@{ name = $ToolName; version = $ToolVersion; digest = @{ algorithm = 'sha256'; value = '' } })
        predicateType = 'https://slsa.dev/provenance/v1'
        buildDefinition = @{ buildType = 'https://github.com/vutrungson/gtest/actions/runs'; externalParameters = @{ source = @{ uri = "file://$Root" } }; internalParameters = @{ branch = $branch; commit = $commit; dirty = $dirty } }
        runDetails = @{ builder = @{ id = "gtest/$ToolName" }; metadata = @{ invocationId = [guid]::NewGuid().ToString(); startedOn = (Get-Date).ToString('o') } }
    }
}

function Invoke-TestSbomPolicyGate {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [object]$Sbom = $null,
        [string]$SbomPath = '',
        [string]$Root = '',
        [string[]]$AllowList = @(),
        [string[]]$DenyList = @(),
        [string]$Enforcement = 'block'
    )
    if (-not $Sbom -and $SbomPath) {
        if (-not (Test-Path -LiteralPath $SbomPath -PathType Leaf)) { throw "SBOM not found: $SbomPath" }
        $Sbom = Get-Content -LiteralPath $SbomPath -Raw -Encoding UTF8 | ConvertFrom-Json
    }
    if (-not $Sbom) { $Sbom = New-TestSbom -Root $Root }
    $cfg = Get-TestSupplyChainConfig -Root $Root
    if (-not $AllowList -or $AllowList.Count -eq 0) { $AllowList = @($cfg.policy.allowList) }
    if (-not $DenyList -or $DenyList.Count -eq 0) { $DenyList = @($cfg.policy.denyList) }
    if (-not $Enforcement) { $Enforcement = $cfg.policy.enforcement }
    $violations = @()
    foreach ($c in @($Sbom.components)) {
        $key = "powershell:$($c.name):$($c.version)"
        $key2 = "powershell:$($c.name)"
        if ($AllowList -contains $key -or $AllowList -contains $key2) { continue }
        foreach ($deny in $DenyList) {
            if (-not $deny) { continue }
            if ($deny -eq $key -or $deny -eq $key2) {
                $violations += [PSCustomObject]@{ Component = $c.name; Version = $c.version; Rule = $deny }
                break
            }
        }
    }
    $blocking = ($Enforcement -eq 'block' -and $violations.Count -gt 0)
    return [PSCustomObject]@{
        Passed      = (-not $blocking)
        Violations  = @($violations)
        Enforcement = $Enforcement
        Components  = @($Sbom.components).Count
    }
}

function Invoke-TestSupplyChainChecks {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param([string]$Root = '')
    if (-not $Root) { $Root = (Get-Location).Path }
    $cfg = Get-TestSupplyChainConfig -Root $Root
    if (-not $cfg.enabled) { return [PSCustomObject]@{ Passed = $true; Status = 'Skipped' } }
    $sbomPath = Write-TestSbom -Root $Root -ToolName 'gtest'
    $gate = Invoke-TestSbomPolicyGate -SbomPath $sbomPath -Root $Root
    return [PSCustomObject]@{ Passed = $gate.Passed; Status = 'Passed'; SbomPath = $sbomPath; Components = $gate.Components }
}

Export-ModuleMember -Function @('Get-TestSupplyChainConfig','Get-TestSupplyChainReportDir','Get-TestSbomDependencyInventory','ConvertTo-TestSbomComponent','New-TestSbom','Write-TestSbom','New-TestProvenance','Invoke-TestSbomPolicyGate','Invoke-TestSupplyChainChecks')