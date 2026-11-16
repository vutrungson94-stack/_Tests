#Requires -Version 5.1
#Requires -Module Pester
# EnterpriseRegression.Tests.ps1
#
# Enterprise Level 5 regression gate for THIS repository - only this one.
# Siblings are consumed as external processes and never measured from inside
# here, so no sibling baseline lives in this file (2026-11-16: the
# sibling-stream baselines that used to sit in Tests/enterprise-baseline.json
# were removed; each tool owns its own envelope).
#
# The envelope is a RATCHET, not a fresh ideal: floors come from the committed
# baseline, never from prose in an assessment document. This repo may not
# drop below its measured adoption and may not grow its offender count. To go
# green again after a real regression, the offending code is fixed and the
# floor is raised - never lowered.
#
# Pester runs DISCOVERY and RUN as separate passes: the script body only
# generates the Its; every value the It bodies read is recomputed in the
# file-level BeforeAll (the same shape Translation.Tests.ps1 uses).
Set-StrictMode -Version 1.0

Import-Module (Join-Path (Join-Path $PSScriptRoot '..') 'Helpers/ProcessMetrics.psm1') `
    -Force -Global -DisableNameChecking -ErrorAction Stop

BeforeAll {
    $script:Root = Split-Path -Parent $PSScriptRoot
    $script:Repo = (Split-Path -Leaf $script:Root)
    $script:BaselinePath = Join-Path $PSScriptRoot 'enterprise-baseline.json'
    $script:Metrics = Get-TestProcessMetrics -ToolRoot $script:Root
    $script:Baseline = $null
    if (Test-Path -LiteralPath $script:BaselinePath -PathType Leaf) {
        $script:Baseline = Get-Content -LiteralPath $script:BaselinePath -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop
    }

    # One owner for the envelope verdict: the same function is used by the
    # live asserts and by the planted-violation fixture.
    $script:CheckEnvelope = {
        param([object]$Metrics, [object]$Baseline, [string]$RepoName)
        $violations = New-Object System.Collections.Generic.List[string]
        if ($null -eq $Baseline) { $violations.Add('baseline file missing') | Out-Null; return @($violations) }
        $entry = $Baseline.streams.$RepoName
        if ($null -eq $entry) { $violations.Add("no measured envelope for stream '$RepoName'") | Out-Null; return @($violations) }
        foreach ($c in $Metrics.Classes) {
            $spec = $entry.($c.Class)
            if ($null -eq $spec) { $violations.Add("no baseline spec for $($c.Class)") | Out-Null; continue }
            if ($c.Adoption -lt [double]$spec.minAdoption) { $violations.Add("$($c.Class): adoption below floor $($spec.minAdoption)") | Out-Null }
            $offenders = @($c.Offenders).Count
            if ($offenders -gt [int]$spec.maxOffenders) { $violations.Add("$($c.Class): $offenders offenders above ceiling $($spec.maxOffenders)") | Out-Null }
        }
        return @($violations)
    }
}

Describe 'Enterprise L5 regression - this repo' {
    It 'measures the three hygiene classes for this repo' {
        @($script:Metrics.Classes).Count | Should -Be 3
        @($script:Metrics.Classes | ForEach-Object { $_.Class }) | Should -Contain 'orphanModules'
        @($script:Metrics.Classes | ForEach-Object { $_.Class }) | Should -Contain 'duplicateFunctions'
        @($script:Metrics.Classes | ForEach-Object { $_.Class }) | Should -Contain 'hardcodedPaths'
    }

    It 'has a measured baseline entry for this repo' {
        $script:Baseline | Should -Not -BeNullOrEmpty
        $script:Baseline.streams.($script:Repo) | Should -Not -BeNullOrEmpty
    }

    It 'prints the evidence table (adoption, counts, offenders)' {
        Write-Host ("  [" + $script:Repo + "]")
        foreach ($c in $script:Metrics.Classes) {
            Write-Host ("    " + $c.Class + ": " + [math]::Round($c.Adoption * 100, 2) + "% (" + $c.Adopted + "/" + $c.Total + ")")
            foreach ($o in @($c.Offenders)) { Write-Host ("      - " + $o) }
        }
        $true | Should -BeTrue
    }

    # Pester 5 expands data-driven names with <_.Field> (dot path off $_).
    It "<_.Class> stays inside the measured envelope" -ForEach @(
        @{ Class = 'orphanModules' },
        @{ Class = 'duplicateFunctions' },
        @{ Class = 'hardcodedPaths' }
    ) {
        $className = $_.Class
        $c = @($script:Metrics.Classes | Where-Object { $_.Class -eq $className })[0]
        $spec = $script:Baseline.streams.($script:Repo).$className
        $floor = $spec.minAdoption
        $maxOffenders = $spec.maxOffenders

        $offenderCount = @($c.Offenders).Count
        Write-Host ("    " + $script:Repo + "/" + $className + ": " + [math]::Round($c.Adoption * 100, 2) + "% vs floor " + $floor + "; offenders " + $offenderCount + " vs ceiling " + $maxOffenders)

        $violations = @(& $script:CheckEnvelope $script:Metrics $script:Baseline $script:Repo)
        $violations | Should -BeNullOrEmpty -Because "envelope violated: $($violations -join '; ')"
        $c.Adoption | Should -BeGreaterOrEqual $floor -Because "$className adoption dropped below the measured floor"
        $offenderCount | Should -BeLessOrEqual $maxOffenders -Because "$className grew past the measured offender ceiling"
    }

    It 'fails loudly on a planted violation (falsifiability)' {
        $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('gsync-envelope-' + [guid]::NewGuid().ToString('N') + '.json')
        try {
            $doc = $script:Baseline | ConvertTo-Json -Depth 10 | ConvertFrom-Json
            $doc.streams.($script:Repo).orphanModules.minAdoption = 1.1   # a floor above 1.0 can never hold
            $doc | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $tmp -Encoding UTF8
            $planted = Get-Content -LiteralPath $tmp -Raw | ConvertFrom-Json
            $violations = @(& $script:CheckEnvelope $script:Metrics $planted $script:Repo)
            $violations.Count | Should -BeGreaterThan 0
            ($violations -join "`n") | Should -Match 'orphanModules: adoption below floor'
        } finally {
            Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        }
    }
}
