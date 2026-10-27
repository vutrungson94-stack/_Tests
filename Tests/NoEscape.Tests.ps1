#Requires -Version 5.1
#Requires -Module Pester
# NoEscape.Tests.ps1 - the tool must never write outside its own system.
#
# Background: the generated test copies under _Tests/Tests anchored
# $global:ScriptRoot on the WORKSPACE root instead of the tool root. Every
# artifact resolver (logs, reports, state, cache) anchors on the tool root, so
# the build wrote into the workspace, and the version manifest - which climbs
# one level further - landed next to the workspace. Nothing may write outside
# the system except publish-output.
Set-StrictMode -Version 1.0

Import-Module (Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'Modules\ToolPaths.psm1') -Force -Global -DisableNameChecking -ErrorAction SilentlyContinue
if (-not (Get-ToolRoot -Tool '_Build')) {
    Write-Host '[SELFTEST] NoEscape: skipped (sibling tool _Build not present)'
    return
}

BeforeAll {
    $testsRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
    $workspace = Split-Path -Parent $testsRoot          # the folder holding _Build/_Sync/_Tests
    $workspaceParent = Split-Path -Parent $workspace    # one level above the workspace
    $systemDirs = @('_Build', '_Sync', '_Tests') | ForEach-Object { Join-Path $workspace $_ }

    function Get-OutsideSnapshot {
        param([string]$Root)
        if (-not $Root -or -not (Test-Path -LiteralPath $Root)) { return @() }
        $items = @()
        foreach ($f in (Get-ChildItem -LiteralPath $Root -Force -ErrorAction SilentlyContinue)) {
            if ($f.PSIsContainer) {
                $items += (Get-ChildItem -LiteralPath $f.FullName -Recurse -File -Force -ErrorAction SilentlyContinue |
                    ForEach-Object { $_.FullName })
            } else {
                $items += $f.FullName
            }
        }
        return @($items | Sort-Object -Unique)
    }
}

Describe 'Artifact roots stay inside the system' {
    It 'resolves the version manifest inside the tool root' {
        $versioning = Join-Path (Join-Path $workspace '_Build') 'Modules/Versioning.psm1'
        if (-not (Test-Path -LiteralPath $versioning)) { Set-ItResult -Skipped -Because 'sibling tool _Build not present'; return }
        Import-Module $versioning -Force -Global -DisableNameChecking -ErrorAction Stop
        $toolRoot = Join-Path $workspace '_Build'
        $state = [PSCustomObject]@{ ScriptRoot = $toolRoot }
        $resolved = Resolve-VersionFilePath -State $state
        $resolved | Should -Not -BeNullOrEmpty
        [System.IO.Path]::GetFullPath($resolved) | Should -Be ([System.IO.Path]::GetFullPath((Join-Path $toolRoot 'version.json')))
    }

    It 'never resolves the version manifest above the tool root' {
        $versioning = Join-Path (Join-Path $workspace '_Build') 'Modules/Versioning.psm1'
        Import-Module $versioning -Force -Global -DisableNameChecking -ErrorAction Stop
        foreach ($tool in @('_Build', '_Sync', '_Tests')) {
            $toolRoot = Join-Path $workspace $tool
            if (-not (Test-Path -LiteralPath $toolRoot)) { continue }
            $state = [PSCustomObject]@{ ScriptRoot = $toolRoot }
            $resolved = [System.IO.Path]::GetFullPath((Resolve-VersionFilePath -State $state))
            $resolved.StartsWith([System.IO.Path]::GetFullPath($toolRoot), [System.StringComparison]::OrdinalIgnoreCase) | Should -BeTrue
        }
    }

    It 'anchors every generated test file on a tool root, not the workspace' {
        $offenders = @()
        foreach ($f in (Get-ChildItem (Join-Path $testsRoot 'Tests') -Filter '*.Tests.ps1' -ErrorAction SilentlyContinue)) {
            $t = Get-Content -LiteralPath $f.FullName -Raw
            $m = [regex]::Match($t, '\$global:ScriptRoot\s*=\s*([^\r\n]+)')
            if (-not $m.Success) { continue }
            $expr = $m.Groups[1].Value.Trim()
            # A bare workspace-root expression (two levels up from the Files dir) is
            # the leak: the workspace is not a tool root.
            if ($expr -match '^\s*Split-Path\b.*\$PSScriptRoot\s*\)?\s*$' -and $expr -notmatch "'_") {
                $offenders += $f.Name
            }
        }
        $offenders | Should -BeNullOrEmpty
    }
}

Describe 'A test run leaves nothing outside the system' {
    It 'writes no new file outside the system directories' {
        $before = @((Get-OutsideSnapshot -Root $workspace) + (Get-OutsideSnapshot -Root $workspaceParent))
        # SharedContract.Tests.ps1 is a fast, self-contained test that exercises
        # the harness's own module contracts. Run it for real. Tester.ps1 appends
        # '.ps1' itself, so the name is passed WITHOUT the extension.
$tester = Join-Path $testsRoot 'Tester.ps1'
$out = (& pwsh -NoProfile -File $tester -TestName 'SharedContract.Tests' 2>&1 | Out-String)
        # Guard against a silently-skipped run: the whole assertion is
        # meaningless if the suite did not actually execute.
        ($out -match 'Tests Passed') | Should -BeTrue
        $after = @((Get-OutsideSnapshot -Root $workspace) + (Get-OutsideSnapshot -Root $workspaceParent))
        $new = @($after | Where-Object { $before -notcontains $_ })
        $escaped = @($new | Where-Object {
            $p = $_
            -not ($systemDirs | Where-Object { $p.StartsWith($_, [System.StringComparison]::OrdinalIgnoreCase) })
        })
        $escaped | Should -BeNullOrEmpty
    }

    It 'writes the version manifest inside the tool, not next to it' {
        $toolRoot = Join-Path $workspace '_Build'
        $manifest = Join-Path $toolRoot 'version.json'
        $before = Test-Path -LiteralPath $manifest
        $tester = Join-Path $testsRoot 'Tester.ps1'
        $null = (& pwsh -NoProfile -File $tester -TestName 'SharedContract.Tests' 2>&1 | Out-String)
        # The manifest must never appear one level above the tool.
        $outside = Join-Path $workspace 'version.json'
        Test-Path -LiteralPath $outside | Should -BeFalse
        $parentOutside = Join-Path (Split-Path -Parent $workspace) 'version.json'
        Test-Path -LiteralPath $parentOutside | Should -BeFalse
    }

    It 'keeps the tool artifacts (reports, state) inside the tool' {
        $toolRoot = Join-Path $workspace '_Build'
        $state = [PSCustomObject]@{ ScriptRoot = $toolRoot }
        $sharedUtils = Join-Path (Join-Path $workspace '_Build') 'Modules/SharedUtils.psm1'
        Import-Module $sharedUtils -Force -Global -DisableNameChecking -ErrorAction Stop
        $reportDir = Get-ReportDirectory -State $state
        [System.IO.Path]::GetFullPath($reportDir).StartsWith([System.IO.Path]::GetFullPath($toolRoot), [System.StringComparison]::OrdinalIgnoreCase) | Should -BeTrue

        $errorHandling = Join-Path (Join-Path $workspace '_Build') 'Modules/ErrorHandling.psm1'
        Import-Module $errorHandling -Force -Global -DisableNameChecking -ErrorAction Stop
        $stateFile = Get-StateFilePath -State $state
        $stateFile | Should -Not -BeNullOrEmpty
        [System.IO.Path]::GetFullPath($stateFile).StartsWith([System.IO.Path]::GetFullPath($toolRoot), [System.StringComparison]::OrdinalIgnoreCase) | Should -BeTrue
    }
}
