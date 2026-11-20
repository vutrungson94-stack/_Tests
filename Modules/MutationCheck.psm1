# MutationCheck.psm1 - mutation-testing readiness and execution for target projects.
#
# Mutation testing needs a per-language tool (Stryker.NET, StrykerJS, mutmut).
# None of them ships with the harness, so the honest default is SKIP with the
# exact missing piece. When a tool and its config are present, the runner
# executes it and reports the mutation score. It never invents a score.
Set-StrictMode -Version 1.0

function Get-MutationToolStatus {
    <#
    .SYNOPSIS
        Report whether the project has a mutation config and a runnable tool.
    #>
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [Parameter(Mandatory)][ValidateSet('dotnet', 'node', 'python')][string]$Type
    )

    switch ($Type) {
        'dotnet' {
            $configCandidates = @('stryker-config.json', 'stryker-config.jsonc')
            $configPath = $null
            foreach ($candidate in $configCandidates) {
                $probe = Join-Path $ProjectRoot $candidate
                if (Test-Path -LiteralPath $probe -PathType Leaf) { $configPath = $probe; break }
            }
            if (-not $configPath) {
                return [PSCustomObject]@{ Available = $false; ConfigPath = ''; Command = ''; CommandArgs = @(); Reason = 'no stryker-config.json (dotnet-stryker)' }
            }
            $tool = Get-Command dotnet-stryker -ErrorAction SilentlyContinue
            if ($tool) {
                return [PSCustomObject]@{ Available = $true; ConfigPath = $configPath; Command = $tool.Source; CommandArgs = @(); Reason = '' }
            }
            $toolManifest = Join-Path $ProjectRoot '.config/dotnet-tools.json'
            if (Test-Path -LiteralPath $toolManifest -PathType Leaf) {
                $manifestText = Get-Content -LiteralPath $toolManifest -Raw -Encoding UTF8
                if ($manifestText -match 'dotnet-stryker') {
                    $dotnet = Get-Command dotnet -ErrorAction SilentlyContinue
                    if ($dotnet) {
                        return [PSCustomObject]@{ Available = $true; ConfigPath = $configPath; Command = $dotnet.Source; CommandArgs = @('stryker'); Reason = '' }
                    }
                }
            }
            return [PSCustomObject]@{ Available = $false; ConfigPath = $configPath; Command = ''; CommandArgs = @(); Reason = 'dotnet-stryker is not installed as a global/local tool' }
        }
        'node' {
            $configCandidates = @('stryker.conf.json', '.stryker.conf.json', 'stryker.config.mjs', 'stryker.config.js')
            $configPath = $null
            foreach ($candidate in $configCandidates) {
                $probe = Join-Path $ProjectRoot $candidate
                if (Test-Path -LiteralPath $probe -PathType Leaf) { $configPath = $probe; break }
            }
            if (-not $configPath) {
                $packagePath = Join-Path $ProjectRoot 'package.json'
                if (Test-Path -LiteralPath $packagePath -PathType Leaf) {
                    $package = Get-Content -LiteralPath $packagePath -Raw -Encoding UTF8 | ConvertFrom-Json
                    if ($package.PSObject.Properties['stryker']) { $configPath = $packagePath }
                }
            }
            if (-not $configPath) {
                return [PSCustomObject]@{ Available = $false; ConfigPath = ''; Command = ''; CommandArgs = @(); Reason = 'no StrykerJS config (stryker.conf.json or package.json stryker)' }
            }
            $stryker = Join-Path $ProjectRoot 'node_modules/.bin/stryker'
            if (-not (Test-Path -LiteralPath $stryker -PathType Leaf)) {
                $strykerCmd = Join-Path $ProjectRoot 'node_modules/.bin/stryker.cmd'
                if (Test-Path -LiteralPath $strykerCmd -PathType Leaf) { $stryker = $strykerCmd } else { $stryker = '' }
            }
            if (-not $stryker) {
                return [PSCustomObject]@{ Available = $false; ConfigPath = $configPath; Command = ''; CommandArgs = @(); Reason = 'StrykerJS binary is not installed in node_modules' }
            }
            return [PSCustomObject]@{ Available = $true; ConfigPath = $configPath; Command = $stryker; CommandArgs = @('run'); Reason = '' }
        }
        'python' {
            $configFound = $false
            foreach ($candidate in @('setup.cfg', 'pyproject.toml')) {
                $probe = Join-Path $ProjectRoot $candidate
                if (-not (Test-Path -LiteralPath $probe -PathType Leaf)) { continue }
                $text = Get-Content -LiteralPath $probe -Raw -Encoding UTF8
                if ($text -match '\[(tool\.)?mutmut\]') { $configFound = $true; break }
            }
            if (-not $configFound) {
                return [PSCustomObject]@{ Available = $false; ConfigPath = ''; Command = ''; CommandArgs = @(); Reason = 'no mutmut configuration ([mutmut] or [tool.mutmut])' }
            }
            $tool = Get-Command mutmut -ErrorAction SilentlyContinue
            if (-not $tool) {
                return [PSCustomObject]@{ Available = $false; ConfigPath = ''; Command = ''; CommandArgs = @(); Reason = 'mutmut is not installed' }
            }
            return [PSCustomObject]@{ Available = $true; ConfigPath = ''; Command = $tool.Source; CommandArgs = @('run'); Reason = '' }
        }
    }
}

function Invoke-TargetMutationCheck {
    <#
    .SYNOPSIS
        Run mutation testing when the project and host provide a tool.
    .DESCRIPTION
        Unavailable tool/config is a SKIP with the exact reason. When available,
        the command runs in the project root and the score is parsed from the
        tool output. No score is fabricated.
    #>
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [Parameter(Mandatory)][ValidateSet('dotnet', 'node', 'python')][string]$Type
    )

    $status = Get-MutationToolStatus -ProjectRoot $ProjectRoot -Type $Type
    if (-not $status.Available) {
        return [PSCustomObject]@{ Passed = $true; Skipped = $true; Reason = $status.Reason; Score = $null; Output = '' }
    }

    Push-Location $ProjectRoot
    try {
        $arguments = @($status.CommandArgs)
        $output = & $status.Command @arguments 2>&1 | Out-String
        $exitCode = [int]$LASTEXITCODE
    } catch {
        return [PSCustomObject]@{ Passed = $false; Skipped = $false; Reason = "mutation command failed: $($_.Exception.Message)"; Score = $null; Output = '' }
    } finally {
        Pop-Location
    }

    $score = $null
    $scoreMatch = [regex]::Match([string]$output, '(?i)(?:mutation score|mutation-score)[^0-9]*([0-9]+(?:\.[0-9]+)?)\s*%')
    if ($scoreMatch.Success) { $score = [double]$scoreMatch.Groups[1].Value }

    return [PSCustomObject]@{
        Passed = ($exitCode -eq 0)
        Skipped = $false
        Reason = $(if ($exitCode -eq 0) { 'mutation run completed' } else { "mutation run exited $exitCode" })
        Score = $score
        Output = [string]$output
    }
}

function Get-MutationFloor {
    <#
    .SYNOPSIS
        Read the project-owned mutation floor (mutation-baseline.json).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ProjectRoot)
    $p = Join-Path $ProjectRoot 'mutation-baseline.json'
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return $null }
    try {
        $j = Get-Content -LiteralPath $p -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($null -ne $j.minScore) { return [double]$j.minScore }
    } catch { }
    return $null
}

Export-ModuleMember -Function @('Get-MutationToolStatus', 'Invoke-TargetMutationCheck', 'Get-MutationFloor')
