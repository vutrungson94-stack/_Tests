# SarifReport.psm1 - SARIF 2.1.0 output for CI code-scanning annotations.
#
# The harness already has machine-readable JSON/JUnit results. SARIF is for
# source findings: each validation/hygiene detail becomes a result with a rule
# id, severity and a file/line when one exists. No finding is invented.
Set-StrictMode -Version 1.0

function New-SarifLog {
    <#
    .SYNOPSIS
        Build and optionally write a SARIF 2.1.0 document.
    .PARAMETER Findings
        Objects with RuleId, Level (error|warning|note), Message, File, Line.
    #>
    param(
        [Parameter(Mandatory)]$Findings,
        [string]$ToolName = 'gtest',
        [string]$OutputPath = ''
    )

    $findingList = @($Findings)
    $ruleIds = @($findingList | ForEach-Object { [string]$_.RuleId } | Sort-Object -Unique)
    $rules = @()
    foreach ($ruleId in $ruleIds) {
        if (-not $ruleId) { continue }
        $rules += [PSCustomObject]@{
            id = $ruleId
            shortDescription = [PSCustomObject]@{ text = $ruleId }
        }
    }

    $results = @()
    foreach ($finding in $findingList) {
        $level = [string]$finding.Level
        if ($level -notin @('error', 'warning', 'note')) { $level = 'warning' }
        $sarifResult = [PSCustomObject]@{
            ruleId = [string]$finding.RuleId
            level = $level
            message = [PSCustomObject]@{ text = [string]$finding.Message }
        }
        if ($finding.File) {
            $location = [PSCustomObject]@{
                physicalLocation = [PSCustomObject]@{
                    artifactLocation = [PSCustomObject]@{ uri = ([string]$finding.File -replace '\\', '/') }
                }
            }
            if ($finding.PSObject.Properties['Line'] -and [int]$finding.Line -gt 0) {
                $location.physicalLocation | Add-Member -NotePropertyName region -NotePropertyValue ([PSCustomObject]@{ startLine = [int]$finding.Line }) -Force
            }
            $sarifResult | Add-Member -NotePropertyName locations -NotePropertyValue @($location) -Force
        }
        $results += $sarifResult
    }

    $sarif = [PSCustomObject]@{
        '$schema' = 'https://json.schemastore.org/sarif-2.1.0.json'
        version = '2.1.0'
        runs = @(
            [PSCustomObject]@{
                tool = [PSCustomObject]@{
                    driver = [PSCustomObject]@{
                        name = $ToolName
                        version = '1.0.0'
                        rules = @($rules)
                    }
                }
                results = @($results)
            }
        )
    }

    if ($OutputPath) {
        $directory = Split-Path -Parent $OutputPath
        if ($directory -and -not (Test-Path -LiteralPath $directory -PathType Container)) {
            $null = New-Item -ItemType Directory -Path $directory -Force
        }
        $sarif | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $OutputPath -Encoding UTF8
    }
    return $sarif
}

function Convert-HygieneMetricsToFindings {
    <#
    .SYNOPSIS
        Convert process/script hygiene metrics into SARIF findings.
    .DESCRIPTION
        Each offender becomes a result with rule id '<Class>' and level
        'warning'. No finding is invented: classes at parity produce none.
    #>
    param(
        [Parameter(Mandatory)]$Metrics,
        [string]$RulePrefix = 'hygiene'
    )
    $findings = [System.Collections.Generic.List[object]]::new()
    foreach ($c in @($Metrics.Classes)) {
        foreach ($o in @($c.Offenders)) {
            $findings.Add([PSCustomObject]@{
                RuleId  = "$RulePrefix.$($c.Class)"
                Level   = 'warning'
                Message = "$($c.Class): $o"
                File    = ''
                Line    = 0
            })
        }
    }
    return @($findings)
}

Export-ModuleMember -Function @('New-SarifLog', 'Convert-HygieneMetricsToFindings')
