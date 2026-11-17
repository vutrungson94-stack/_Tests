# TargetSupplyChain.psm1 - offline SBOM inventory for target projects.
#
# The harness SBOM in SupplyChain.psm1 describes the harness itself. This
# module reads a TARGET project's own lockfiles/manifests and emits a
# CycloneDX JSON document. It is offline by design: no audit API, no network,
# no invented vulnerability status. A project with no readable manifest is a
# SKIP with a reason.
Set-StrictMode -Version 1.0

function Add-TargetComponent {
    param(
        [hashtable]$Components,
        [string]$Ecosystem,
        [string]$Name,
        [string]$Version,
        [string]$Scope = 'runtime'
    )
    if (-not $Name) { return }
    if (-not $Version) { $Version = 'unknown' }
    $key = "$Ecosystem|$Name|$Version"
    if (-not $Components.ContainsKey($key)) {
        $Components[$key] = [PSCustomObject]@{
            Ecosystem = $Ecosystem
            Name      = $Name
            Version   = $Version
            Scope     = $Scope
        }
    }
}

function Get-TargetDependencyInventory {
    <#
    .SYNOPSIS
        Read dependencies from a target project's lockfile or manifest.
    .DESCRIPTION
        Node: package-lock.json (v1 recursive dependencies, or v2/v3 packages),
        falling back to package.json ranges. .NET: obj/project.assets.json.
        Python: requirements.txt and simple pyproject.toml pins.
    #>
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [Parameter(Mandatory)][ValidateSet('node', 'dotnet', 'python')][string]$Language
    )

    $components = @{}
    switch ($Language) {
        'node' {
            $lockPath = Join-Path $ProjectRoot 'package-lock.json'
            if (Test-Path -LiteralPath $lockPath -PathType Leaf) {
                $rawLock = Get-Content -LiteralPath $lockPath -Raw -Encoding UTF8
                # PS 5.1 ConvertFrom-Json rejects the "" root key used by
                # npm lockfile v3. Rename it; the root package is not a
                # dependency and is ignored below.
                $rawLock = $rawLock -replace '""\s*:', '"__root__":'
                $lock = $rawLock | ConvertFrom-Json
                if ($lock.PSObject.Properties['packages'] -and $lock.packages) {
                    foreach ($property in $lock.packages.PSObject.Properties) {
                        $match = [regex]::Match([string]$property.Name, '^node_modules/(?<name>.+)$')
                        if (-not $match.Success) { continue }
                        $version = ''
                        if ($property.Value.PSObject.Properties['version']) { $version = [string]$property.Value.version }
                        $scope = 'runtime'
                        if ($property.Value.PSObject.Properties['dev'] -and $property.Value.dev) { $scope = 'dev' }
                        Add-TargetComponent -Components $components -Ecosystem 'npm' -Name $match.Groups['name'].Value -Version $version -Scope $scope
                    }
                } elseif ($lock.PSObject.Properties['dependencies'] -and $lock.dependencies) {
                    $stack = New-Object System.Collections.Stack
                    $stack.Push($lock.dependencies)
                    while ($stack.Count -gt 0) {
                        $dependencies = $stack.Pop()
                        foreach ($property in $dependencies.PSObject.Properties) {
                            $version = ''
                            $scope = 'runtime'
                            if ($property.Value.PSObject.Properties['version']) { $version = [string]$property.Value.version }
                            if ($property.Value.PSObject.Properties['dev'] -and $property.Value.dev) { $scope = 'dev' }
                            Add-TargetComponent -Components $components -Ecosystem 'npm' -Name $property.Name -Version $version -Scope $scope
                            if ($property.Value.PSObject.Properties['dependencies'] -and $property.Value.dependencies) {
                                $stack.Push($property.Value.dependencies)
                            }
                        }
                    }
                }
            } else {
                $packagePath = Join-Path $ProjectRoot 'package.json'
                if (Test-Path -LiteralPath $packagePath -PathType Leaf) {
                    $package = Get-Content -LiteralPath $packagePath -Raw -Encoding UTF8 | ConvertFrom-Json
                    foreach ($section in @('dependencies', 'devDependencies')) {
                        if (-not $package.PSObject.Properties[$section]) { continue }
                        $scope = if ($section -eq 'devDependencies') { 'dev' } else { 'runtime' }
                        foreach ($property in $package.$section.PSObject.Properties) {
                            Add-TargetComponent -Components $components -Ecosystem 'npm' -Name $property.Name -Version ([string]$property.Value) -Scope $scope
                        }
                    }
                }
            }
        }
        'dotnet' {
            $assetsPath = Join-Path $ProjectRoot 'obj/project.assets.json'
            if (-not (Test-Path -LiteralPath $assetsPath -PathType Leaf)) {
                $assetsPath = Join-Path $ProjectRoot 'packages.lock.json'
            }
            if (Test-Path -LiteralPath $assetsPath -PathType Leaf) {
                $assets = Get-Content -LiteralPath $assetsPath -Raw -Encoding UTF8 | ConvertFrom-Json
                if ($assets.PSObject.Properties['libraries'] -and $assets.libraries) {
                    foreach ($property in $assets.libraries.PSObject.Properties) {
                        if ($property.Value.PSObject.Properties['type'] -and $property.Value.type -ne 'package') { continue }
                        $parts = ([string]$property.Name) -split '/', 2
                        if ($parts.Count -eq 2) {
                            Add-TargetComponent -Components $components -Ecosystem 'nuget' -Name $parts[0] -Version $parts[1]
                        }
                    }
                }
            }
        }
        'python' {
            $requirementsPath = Join-Path $ProjectRoot 'requirements.txt'
            if (Test-Path -LiteralPath $requirementsPath -PathType Leaf) {
                foreach ($line in (Get-Content -LiteralPath $requirementsPath -Encoding UTF8)) {
                    $trimmed = $line.Trim()
                    if (-not $trimmed -or $trimmed.StartsWith('#')) { continue }
                    if ($trimmed -match '^([A-Za-z0-9_.-]+)\s*(?:==|>=|~=|<=|>|<)\s*([^;\s]+)') {
                        Add-TargetComponent -Components $components -Ecosystem 'pypi' -Name $Matches[1] -Version $Matches[2]
                    } elseif ($trimmed -match '^([A-Za-z0-9_.-]+)$') {
                        Add-TargetComponent -Components $components -Ecosystem 'pypi' -Name $Matches[1] -Version 'unknown'
                    }
                }
            }
            $pyprojectPath = Join-Path $ProjectRoot 'pyproject.toml'
            if (Test-Path -LiteralPath $pyprojectPath -PathType Leaf) {
                $text = Get-Content -LiteralPath $pyprojectPath -Raw -Encoding UTF8
                foreach ($match in [regex]::Matches($text, '"([A-Za-z0-9_.-]+)\s*(?:==|>=|~=|<=|>|<)\s*([^"\s]+)"')) {
                    Add-TargetComponent -Components $components -Ecosystem 'pypi' -Name $match.Groups[1].Value -Version $match.Groups[2].Value
                }
            }
        }
    }
    return @($components.Values | Sort-Object Ecosystem, Name, Version)
}

function New-TargetSbom {
    <#
    .SYNOPSIS
        Build a CycloneDX 1.5 document from the target dependency inventory.
    #>
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [Parameter(Mandatory)][ValidateSet('node', 'dotnet', 'python')][string]$Language
    )

    $dependencies = @(Get-TargetDependencyInventory -ProjectRoot $ProjectRoot -Language $Language)
    $components = @()
    foreach ($dependency in $dependencies) {
        $purlPrefix = switch ($dependency.Ecosystem) {
            'npm' { 'pkg:npm' }
            'nuget' { 'pkg:nuget' }
            'pypi' { 'pkg:pypi' }
            default { 'pkg:generic' }
        }
        $components += [PSCustomObject]@{
            type    = 'library'
            name    = $dependency.Name
            version = $dependency.Version
            purl    = "$purlPrefix/$($dependency.Name)@$($dependency.Version)"
            scope   = $dependency.Scope
        }
    }

    return [PSCustomObject]@{
        bomFormat    = 'CycloneDX'
        specVersion  = '1.5'
        serialNumber = "urn:uuid:$([guid]::NewGuid().ToString())"
        version      = 1
        metadata     = [PSCustomObject]@{
            timestamp = (Get-Date).ToUniversalTime().ToString('o')
            tools     = @([PSCustomObject]@{ vendor = 'gtest'; name = 'gtest-target-sbom'; version = '1.0.0' })
            component = [PSCustomObject]@{
                type = 'application'
                name = (Split-Path -Leaf $ProjectRoot)
            }
        }
        components   = @($components)
    }
}

function Write-TargetSbom {
    <#
    .SYNOPSIS
        Write the SBOM as UTF-8 JSON and return its path.
    #>
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [Parameter(Mandatory)][ValidateSet('node', 'dotnet', 'python')][string]$Language,
        [Parameter(Mandatory)][string]$OutputDirectory
    )

    if (-not (Test-Path -LiteralPath $OutputDirectory -PathType Container)) {
        $null = New-Item -ItemType Directory -Path $OutputDirectory -Force
    }
    $leaf = (Split-Path -Leaf $ProjectRoot) -replace '[^A-Za-z0-9._-]', '_'
    $path = Join-Path $OutputDirectory "sbom-$leaf.json"
    $sbom = New-TargetSbom -ProjectRoot $ProjectRoot -Language $Language
    $json = $sbom | ConvertTo-Json -Depth 10
    [System.IO.File]::WriteAllText($path, $json, [System.Text.UTF8Encoding]::new($false))
    return $path
}

function Invoke-TargetSupplyChainChecks {
    <#
    .SYNOPSIS
        Generate the target SBOM or report an explicit SKIP.
    #>
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [Parameter(Mandatory)][ValidateSet('node', 'dotnet', 'python')][string]$Language,
        [Parameter(Mandatory)][string]$OutputDirectory
    )

    try {
        $dependencies = @(Get-TargetDependencyInventory -ProjectRoot $ProjectRoot -Language $Language)
    } catch {
        return [PSCustomObject]@{ Passed = $false; Skipped = $false; Reason = "inventory failed: $($_.Exception.Message)"; ComponentCount = 0; SbomPath = '' }
    }
    if ($dependencies.Count -eq 0) {
        return [PSCustomObject]@{
            Passed = $true; Skipped = $true
            Reason = 'no readable dependency manifest or lockfile'
            ComponentCount = 0; SbomPath = ''
        }
    }
    try {
        $path = Write-TargetSbom -ProjectRoot $ProjectRoot -Language $Language -OutputDirectory $OutputDirectory
    } catch {
        return [PSCustomObject]@{ Passed = $false; Skipped = $false; Reason = "SBOM write failed: $($_.Exception.Message)"; ComponentCount = $dependencies.Count; SbomPath = '' }
    }
    return [PSCustomObject]@{
        Passed = $true; Skipped = $false; Reason = ''
        ComponentCount = $dependencies.Count; SbomPath = $path
    }
}

Export-ModuleMember -Function @(
    'Get-TargetDependencyInventory',
    'New-TargetSbom',
    'Write-TargetSbom',
    'Invoke-TargetSupplyChainChecks'
)
