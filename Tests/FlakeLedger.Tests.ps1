#Requires -Version 5.1
#Requires -Module Pester
# FlakeLedger.Tests.ps1 - the flake ledger, falsifiability harness.
#
# A flake is a test that FAILED and then PASSED on re-run: an escape that
# reached green. Tests/flake-ledger.json is append-only. A harness that hides
# intermittent failures behind "re-ran and it passed" loses the signal that
# protects every project it serves, so the ledger makes the signal visible.
#
# THE GATE (deterministic, small, falsifiable):
#   1. The committed ledger must validate: every entry carries the fields the
#      diagnostic depends on.
#   2. No entry may stay status=open longer than maxOpenDays (from the ledger).
#   3. At most maxNewPerRolling30Days entries may appear in any rolling 30-day
#      window ending today. A spike means tests are flaking faster than they
#      are fixed.
#   4. The gate itself must fail: the fixtures below prove each rule detects
#      the violation it exists for.
#
# The committed ledger is empty as of 2026-11-16 - zero entries is a true
# statement about this harness, not a missing mechanism.
Set-StrictMode -Version 1.0

Describe 'Flake ledger (Tests/flake-ledger.json)' {
    BeforeAll {
        $script:LedgerPath = Join-Path $PSScriptRoot 'flake-ledger.json'
        $script:FixedFields = @('id', 'date', 'scope', 'test', 'detectedIn', 'firstOutcome', 'rerunOutcome', 'rootCause', 'fix', 'status')
        $script:StatusSet   = @('fixed', 'accepted', 'open')
        $script:OutcomeSet  = @('pass', 'fail', 'killed', 'unknown')

        function Get-FlakeLedgerFindings {
            [CmdletBinding()]
            param(
                [Parameter(Mandatory)][string]$Path,
                [DateTime]$Now = [DateTime]::UtcNow
            )
            $findings = New-Object System.Collections.Generic.List[string]
            $raw = $null
            try { $raw = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop }
            catch { return @('ledger file is not valid JSON: ' + $_.Exception.Message) }
            if ($null -eq $raw) { return @('ledger file parsed to nothing') }

            foreach ($key in @('maxOpenDays', 'maxNewPerRolling30Days', 'entries')) {
                if ($raw.PSObject.Properties.Name -notcontains $key) { $findings.Add("ledger root is missing '$key'") }
            }
            if ($findings.Count -gt 0) { return @($findings) }

            $maxOpenDays = 30
            if (-not [int]::TryParse([string]$raw.maxOpenDays, [ref]$maxOpenDays) -or $maxOpenDays -le 0) {
                $findings.Add("maxOpenDays must be a positive integer (got '$($raw.maxOpenDays)')")
                $maxOpenDays = 30
            }
            $maxNew = 4
            if (-not [int]::TryParse([string]$raw.maxNewPerRolling30Days, [ref]$maxNew) -or $maxNew -le 0) {
                $findings.Add("maxNewPerRolling30Days must be a positive integer (got '$($raw.maxNewPerRolling30Days)')")
                $maxNew = 4
            }

            $entries = @($raw.entries)
            $i = 0
            foreach ($e in $entries) {
                $i++
                $props = @{}
                foreach ($p in $e.PSObject.Properties) { $props[$p.Name] = $p.Value }
                $label = if ($props.ContainsKey('id') -and $props['id']) { [string]$props['id'] } else { "entry #$i" }
                foreach ($f in $script:FixedFields) {
                    if (-not $props.ContainsKey($f)) { $findings.Add("${label}: missing required field '$f'"); continue }
                    $v = $props[$f]
                    if ($null -eq $v) { $findings.Add("${label}: field '$f' is null") }
                    elseif ($v -isnot [System.Array] -and [string]::IsNullOrWhiteSpace([string]$v)) { $findings.Add("${label}: field '$f' is empty") }
                }
                if ($props.status -and $script:StatusSet -notcontains [string]$props.status) {
                    $findings.Add("${label}: status '$($props.status)' not in $($script:StatusSet -join '/')")
                }
                foreach ($of in @('firstOutcome', 'rerunOutcome')) {
                    if ($props[$of] -and $script:OutcomeSet -notcontains [string]$props[$of]) {
                        $findings.Add("${label}: $of '$($props[$of])' not in $($script:OutcomeSet -join '/')")
                    }
                }
                $d = $null
                if ($props.ContainsKey('date')) {
                    $d = [DateTime]::MinValue
                    $ok = [DateTime]::TryParse([string]$props.date, [ref]$d)
                    if (-not $ok) { $findings.Add("${label}: date '$($props.date)' is not a date"); $d = $null }
                }
                if ($d -and ([string]$props.status) -eq 'open' -and ($Now - $d).TotalDays -gt $maxOpenDays) {
                    $findings.Add("${label}: open longer than $maxOpenDays days")
                }
            }

            $windowStart = $Now.AddDays(-30)
            $recent = 0
            foreach ($e in $entries) {
                $d = [DateTime]::MinValue
                if ([DateTime]::TryParse([string]$e.date, [ref]$d) -and $d -ge $windowStart) { $recent++ }
            }
            if ($recent -gt $maxNew) { $findings.Add("$recent entries in the rolling 30-day window, budget is $maxNew") }

            return @($findings)
        }
    }

    It 'the committed ledger validates (empty as of 2026-11-16)' {
        @(Get-FlakeLedgerFindings -Path $script:LedgerPath) | Should -BeNullOrEmpty
    }

    It 'the committed ledger is append-only shaped: maxOpenDays and maxNewPerRolling30Days are positive' {
        $raw = Get-Content -LiteralPath $script:LedgerPath -Raw -Encoding UTF8 | ConvertFrom-Json
        [int]$raw.maxOpenDays | Should -BeGreaterThan 0
        [int]$raw.maxNewPerRolling30Days | Should -BeGreaterThan 0
        @($raw.entries).Count | Should -BeGreaterOrEqual 0
    }

    It 'fails loudly on an open entry older than the budget (falsifiability)' {
        $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('gtest-flake-' + [guid]::NewGuid().ToString('N') + '.json')
        try {
            $stale = @{
                maxOpenDays = 30; maxNewPerRolling30Days = 4
                entries = @(
                    @{ id = 'f-1'; date = '2026-01-01'; scope = 'Scope'; test = 'Tests x'; detectedIn = 'CI'; firstOutcome = 'fail'; rerunOutcome = 'pass'; rootCause = 'r'; fix = 'f'; status = 'open' }
                )
            } | ConvertTo-Json -Depth 5
            Set-Content -LiteralPath $tmp -Value $stale -Encoding UTF8
            ((Get-FlakeLedgerFindings -Path $tmp) -join "`n") | Should -Match 'open longer than 30 days'
        } finally { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
    }

    It 'fails loudly on a rolling 30-day window spike (falsifiability)' {
        $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('gtest-flake-' + [guid]::NewGuid().ToString('N') + '.json')
        try {
            $today = (Get-Date).ToUniversalTime().ToString('yyyy-MM-dd')
            $entries = @()
            for ($n = 1; $n -le 5; $n++) {
                $entries += @{ id = "f-spike-$n"; date = $today; scope = 'Scope'; test = "Tests x $n"; detectedIn = 'CI'; firstOutcome = 'fail'; rerunOutcome = 'pass'; rootCause = 'r'; fix = 'f'; status = 'fixed' }
            }
            $spike = @{ maxOpenDays = 30; maxNewPerRolling30Days = 4; entries = $entries } | ConvertTo-Json -Depth 5
            Set-Content -LiteralPath $tmp -Value $spike -Encoding UTF8
            ((Get-FlakeLedgerFindings -Path $tmp) -join "`n") | Should -Match 'budget is 4'
        } finally { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
    }

    It 'fails loudly on an entry missing required fields (falsifiability)' {
        $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('gtest-flake-' + [guid]::NewGuid().ToString('N') + '.json')
        try {
            $broken = @{
                maxOpenDays = 30; maxNewPerRolling30Days = 4
                entries = @(@{ id = 'f-2'; date = (Get-Date).ToUniversalTime().ToString('yyyy-MM-dd'); scope = 'Scope' ; status = 'open' })
            } | ConvertTo-Json -Depth 5
            Set-Content -LiteralPath $tmp -Value $broken -Encoding UTF8
            ((Get-FlakeLedgerFindings -Path $tmp) -join "`n") | Should -Match "missing required field"
        } finally { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
    }
}
