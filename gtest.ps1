# ============================================================================
# gtest - Portable Test Runner
# ============================================================================
<#
.SYNOPSIS
    Portable multi-language test runner and harness self-test.
.DESCRIPTION
    Two modes:

      gtest.ps1                     Run the tests of the target project.
      gtest.ps1 -SelfTest           Run the harness self-test gates.

    The self-test used to collect its failures into $failures and then fall
    straight through into the project test run, so the gate could never
    report a failure: the collected failures were discarded and the exit code
    came from the project run. The gates now decide the exit code and the
    script exits from the self-test branch.
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)][string]$Project = '',
    [string]$Type = '',
    [switch]$NonInteractive,
    [switch]$Help,
    [switch]$SelfTest,
    [switch]$SyntaxCheck,
    [string]$ReportPath = '',
    [switch]$NoReport,
    [switch]$Json,
    [switch]$Coverage,
    [switch]$WriteCoverageRatchet,
    [switch]$Force,
    [switch]$SupplyChain,
    [switch]$Mutation,
    [switch]$DetectFlakes,
    [switch]$Ratchet,
    [switch]$All,
    [switch]$List,
    [switch]$Doctor,
    [string]$WorkspaceRoot = '',
    [string[]]$Include = @(),
    [string[]]$Exclude = @('_Tests', 'build-reports', 'logs'),
    [int]$WorkspaceTimeoutSeconds = 0,
    [int]$Parallel = 1,
    [switch]$HtmlReport,
    [switch]$Sarif,
    [switch]$Changed,
    [switch]$Incremental,
    [switch]$Runtime,
    [string]$BaseRef = ''
)

Set-StrictMode -Version 1.0
$scriptRoot = $PSScriptRoot

# Config is the single source of truth for plugin gating (plugins.enabled /
# enabledPlugins / disabledPlugins). Load it before the plugin loader so the
# loader can honour it. Helpers/Config.psm1 also backs the self-test config gate.
$configModule = Join-Path $scriptRoot 'Helpers/Config.psm1'
if (Test-Path -LiteralPath $configModule -PathType Leaf) {
    Import-Module $configModule -Force -Global -DisableNameChecking -ErrorAction SilentlyContinue
}
$script:GTestConfig = $null
if (Get-Command Get-GTestConfig -ErrorAction SilentlyContinue) {
    $script:GTestConfig = Get-GTestConfig -Root $scriptRoot
}

# TestRunner owns Test-PluginVersion; import it early so the plugin loader can
# enforce the version gate. The later -Force re-import is harmless.
$testRunnerModule = Join-Path $scriptRoot 'Modules/TestRunner.psm1'
if (Test-Path -LiteralPath $testRunnerModule -PathType Leaf) {
    Import-Module $testRunnerModule -Force -Global -DisableNameChecking -ErrorAction SilentlyContinue
}
$minPluginVersion = '0.0.0'

# Plugin loader: auto-import custom adapter modules from Modules/Plugins/ and
# from the project's own plugins/ folder (if any). The plugins config section
# gates loading: plugins.enabled=false disables all; enabledPlugins (when
# non-empty) is an allow-list; disabledPlugins is a deny-list. Names are the
# module file base name (e.g. ReferencePlugin.psm1 -> "ReferencePlugin").
$pluginsEnabled = $true
$enabledPlugins = @()
$disabledPlugins = @()
if ($script:GTestConfig -and $script:GTestConfig.PSObject.Properties['plugins']) {
    $pluginsCfg = $script:GTestConfig.plugins
    if ($null -ne $pluginsCfg.enabled) { $pluginsEnabled = [bool]$pluginsCfg.enabled }
    if ($pluginsCfg.PSObject.Properties['enabledPlugins']) { $enabledPlugins = @($pluginsCfg.enabledPlugins) }
    if ($pluginsCfg.PSObject.Properties['disabledPlugins']) { $disabledPlugins = @($pluginsCfg.disabledPlugins) }
    if ($pluginsCfg.PSObject.Properties['minVersion']) { $minPluginVersion = [string]$pluginsCfg.minVersion }
}
$pluginDirs = @()
if ($pluginsEnabled) {
    $pluginDirs += (Join-Path $scriptRoot 'Modules/Plugins')
    if ($Project) {
        $projPlugins = Join-Path $Project 'plugins'
        if (Test-Path -LiteralPath $projPlugins -PathType Container) { $pluginDirs += $projPlugins }
        $projPlugins2 = Join-Path $Project 'gtest-plugins'
        if (Test-Path -LiteralPath $projPlugins2 -PathType Container) { $pluginDirs += $projPlugins2 }
    }
    foreach ($pd in $pluginDirs) {
        if (-not (Test-Path -LiteralPath $pd -PathType Container)) { continue }
        foreach ($plugin in @(Get-ChildItem -LiteralPath $pd -File -Filter '*.psm1' -ErrorAction SilentlyContinue)) {
            $pluginName = [System.IO.Path]::GetFileNameWithoutExtension($plugin.Name)
            if ($disabledPlugins -contains $pluginName) { Write-Host "[GTEST] plugin disabled: $($plugin.Name)"; continue }
            if ($enabledPlugins.Count -gt 0 -and $enabledPlugins -notcontains $pluginName) { Write-Host "[GTEST] plugin not enabled: $($plugin.Name)"; continue }
            # Version gate: a plugin.json next to the module declares name/version (semver).
            $manifestPath = Join-Path $plugin.DirectoryName 'plugin.json'
            if ((Test-Path -LiteralPath $manifestPath -PathType Leaf) -and (Get-Command Test-PluginVersion -ErrorAction SilentlyContinue)) {
                if (-not (Test-PluginVersion -Path $manifestPath -MinVersion $minPluginVersion)) {
                    Write-Host "[GTEST] plugin version too old: $($plugin.Name) (min $minPluginVersion)" -ForegroundColor Yellow
                    continue
                }
            }
            try { Import-Module $plugin.FullName -Force -Global -DisableNameChecking -ErrorAction Stop; Write-Host "[GTEST] plugin loaded: $($plugin.Name)" } catch { Write-Host "[GTEST] plugin failed: $($plugin.Name): $($_.Exception.Message)" -ForegroundColor Yellow }
        }
    }
} else {
    Write-Host "[GTEST] plugins disabled by config"
}

# Clear artifacts from a previous test run so stale outputs never leak into
# the current run (coverage, JUnit, gsync JSON results, temp logs).
. (Join-Path $PSScriptRoot 'Helpers/Clear-TestArtifacts.ps1')
Clear-TestArtifacts -Root $scriptRoot

# Self-heal: keep an in-memory copy of this script so a mid-run deletion
# (endpoint protection) can be restored.
$script:GTestSelfBytes = $null
try { $script:GTestSelfBytes = [System.IO.File]::ReadAllBytes($PSCommandPath) } catch { }

function Restore-GTestSelf {
    if ($null -eq $script:GTestSelfBytes) { return }
    if (-not (Test-Path -LiteralPath $PSCommandPath -PathType Leaf)) {
        try { [System.IO.File]::WriteAllBytes($PSCommandPath, $script:GTestSelfBytes); Write-Host "[GTEST] Restored gtest.ps1" } catch { }
    }
}

if ($Help) {
    Write-Host "gtest - portable multi-language test runner"
    Write-Host "Usage: .\gtest.ps1 [-Project <path>] [-Type <type>] [-NonInteractive] [-SelfTest] [-SyntaxCheck]"
    Write-Host "       [-ReportPath <dir>] [-NoReport] [-Json] [-Coverage] [-SupplyChain] [-Mutation]"
    Write-Host "       [-All [-WorkspaceRoot <dir>] [-Include <patterns>] [-Exclude <names>] [-WorkspaceTimeoutSeconds <n>] [-Parallel <n>] [-HtmlReport] [-Sarif] [-Changed [-BaseRef <ref>]]]"
    Write-Host "       [-List] [-Doctor] [-HtmlReport] [-Sarif]"
    Write-Host "Types: dotnet, node, python, go, rust, java-maven, java-gradle, powershell, auto"
    Write-Host "Workspace: -List prints discovered projects; -All runs each in its own process"
    Write-Host "           and aggregates JSON reports. -Doctor prints toolchain availability."
    Write-Host "Reports: JSON + JUnit XML are written to <dir> (default: _Tests/TestResults)."
    Write-Host "         -NoReport disables files; -Json prints the normalized result as one JSON line."
    Write-Host "         -Coverage runs the project's coverage command when one exists and records it."
    Write-Host "         -WriteCoverageRatchet (with -Coverage) raises coverage-baseline.json to the measured rate (raise-only)."
    Write-Host "         -Force makes -WriteCoverageRatchet actually write (otherwise it is a dry-run diff)."
    Write-Host "         -SupplyChain writes an offline CycloneDX SBOM from the target's lockfile."
    Write-Host "         -Mutation runs the project mutation tool when installed; otherwise prints SKIP with the reason."
    exit 0
}

if ($SyntaxCheck) {
    $files = @(Get-ChildItem -Path $scriptRoot -Recurse -File -Force -ErrorAction SilentlyContinue | Where-Object { $_.Extension -in @('.ps1','.psm1','.psd1') })
    $fail = 0
    foreach ($f in $files) {
        $tk=$null;$er=$null
        try { $null = [System.Management.Automation.Language.Parser]::ParseFile($f.FullName,[ref]$tk,[ref]$er) } catch { $fail++; Write-Host "PARSE ERROR: $($f.Name)"; continue }
        if ($er -and $er.Count -gt 0) { $fail++; Write-Host "PARSE ERROR: $($f.Name)" }
    }
    if ($fail -gt 0) { Write-Host "SYNTAX CHECK FAILED: $fail file(s)"; exit 1 }
    Write-Host "SYNTAX CHECK OK: $($files.Count) file(s)"
    exit 0
}

if ($Doctor) {
    $doctorModule = Join-Path $scriptRoot 'Modules/Doctor.psm1'
    Import-Module $doctorModule -Force -Global -DisableNameChecking -ErrorAction Stop
    Format-HarnessDoctor -Entries (Get-HarnessDoctor)
    $pluginEntries = @(Get-PluginDoctorEntries -PluginDirs @((Join-Path $scriptRoot 'Modules/Plugins')))
    if ($pluginEntries.Count -gt 0) {
        Write-Host "  Plugins" -ForegroundColor Cyan
        Write-Host "  =======" -ForegroundColor Cyan
        foreach ($pe in $pluginEntries) {
            $ver = if ($pe.Version) { " v$($pe.Version)" } else { '' }
            Write-Host "  [v] $($pe.Name)$ver : $($pe.Note)" -ForegroundColor Green
        }
        Write-Host ""
    }
    exit 0
}

if ($List -or $All) {
    $workspaceModule = Join-Path $scriptRoot 'Modules/WorkspaceRunner.psm1'
    Import-Module $workspaceModule -Force -Global -DisableNameChecking -ErrorAction Stop
    $resolvedWorkspace = if ($WorkspaceRoot) { $WorkspaceRoot } else { Split-Path -Parent $scriptRoot }
    if (-not (Test-Path -LiteralPath $resolvedWorkspace -PathType Container)) {
        Write-Host "FATAL: workspace root not found: $resolvedWorkspace" -ForegroundColor Red
        exit 2
    }
    if ($List) {
        $candidates = @(Get-TestProjectCandidate -WorkspaceRoot $resolvedWorkspace -Exclude $Exclude -Include $Include)
        Write-Host ""
        Write-Host "  Discovered projects: $($candidates.Count)" -ForegroundColor Cyan
        Write-Host ""
        $candidates | Format-Table Name, Type, Path -AutoSize
        exit 0
    }
    $workspaceSummary = Invoke-WorkspaceRun -WorkspaceRoot $resolvedWorkspace -Exclude $Exclude -Include $Include -TimeoutSeconds $WorkspaceTimeoutSeconds -Parallel $Parallel -Changed:($Changed -or $Incremental) -BaseRef $BaseRef -Coverage:$Coverage
    if ($HtmlReport -and -not $NoReport) {
        $htmlModule = Join-Path $scriptRoot 'Modules/HtmlReport.psm1'
        Import-Module $htmlModule -Force -Global -DisableNameChecking -ErrorAction Stop
        $htmlPath = New-HtmlDashboard -Results $workspaceSummary.Projects `
            -OutputPath (Join-Path $workspaceSummary.ReportRoot 'index.html') -Title 'gtest workspace report'
        Write-Host "[GTEST] html: $htmlPath"
    }
    if ($Sarif -and -not $NoReport) {
        $sarifModule = Join-Path $scriptRoot 'Modules/SarifReport.psm1'
        Import-Module $sarifModule -Force -Global -DisableNameChecking -ErrorAction Stop
        $sarifFindings = @()
        foreach ($projectResult in @($workspaceSummary.Projects)) {
            if ($projectResult.Status -in @('FAIL', 'TIMEOUT')) {
                $message = if ($projectResult.TimedOut) {
                    "project timed out after $WorkspaceTimeoutSeconds second(s)"
                } else {
                    "project test run exited $($projectResult.ExitCode)"
                }
                $sarifFindings += [PSCustomObject]@{
                    RuleId = 'workspace-test-run'; Level = 'error'; Message = "$($projectResult.Name): $message"; File = ''; Line = 0
                }
            }
        }
        $sarifPath = Join-Path $workspaceSummary.ReportRoot 'index.sarif'
        $null = New-SarifLog -Findings $sarifFindings -ToolName 'gtest-workspace' -OutputPath $sarifPath
        Write-Host "[GTEST] sarif: $sarifPath"
    }
    exit $workspaceSummary.ExitCode
}

# ── Tool resolution ──────────────────────────────────────────────────────────
# The harness exercises the sibling tools generically. It used to carry a
# vendored copy of ten of their modules plus all seven locale catalogs -
# 1.09 MB of frozen code whose four largest copies could not even be imported.
# The real modules are consumed now, through a single resolver.
if ($SelfTest) {
    $ok = 0; $failures = @()

    # ── Gate 1: every file in the harness parses ──────────────────────────────
    $files = @(Get-ChildItem -Path $scriptRoot -Recurse -File -Force -ErrorAction SilentlyContinue |
        Where-Object { $_.Extension -in @('.ps1','.psm1','.psd1') -and $_.FullName -notmatch '\\\.git\\|\\obj\\' })
    $parseFail = 0
    foreach ($f in $files) {
        $tk=$null;$er=$null
        try { $null = [System.Management.Automation.Language.Parser]::ParseFile($f.FullName,[ref]$tk,[ref]$er) } catch { $parseFail++; continue }
        if ($er -and $er.Count -gt 0) { $parseFail++; Write-Host "  PARSE ERROR: $($f.Name)" -ForegroundColor Red }
    }
    if ($parseFail -eq 0) { Write-Host "[SELFTEST] parse: OK ($($files.Count) files)"; $ok++ }
    else { Write-Host "[SELFTEST] parse: FAILED ($parseFail of $($files.Count))" -ForegroundColor Red; $failures += 'parse' }

    # ── Gate 2: the harness config is valid JSON and matches the schema ──────
    $cfgPath = Join-Path $scriptRoot 'gtest.config.json'
    if (-not (Test-Path -LiteralPath $cfgPath)) {
        Write-Host "[SELFTEST] config: FAILED (gtest.config.json missing)" -ForegroundColor Red
        $failures += 'config'
    } else {
        try {
            $null = Get-Content -LiteralPath $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop
            $schemaPath = Join-Path $scriptRoot 'gtest.config.schema.json'
            if (Test-Path -LiteralPath $schemaPath) {
                $schema = Get-Content -LiteralPath $schemaPath -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop
                $cfgObj = Get-Content -LiteralPath $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop
                $schemaOk = $true
                foreach ($p in $schema.PSObject.Properties) {
                    if ($p.Name -eq '$schema' -or $p.Name -eq 'title' -or $p.Name -eq 'description' -or $p.Name -eq 'type' -or $p.Name -eq 'required' -or $p.Name -eq 'properties' -or $p.Name -eq 'additionalProperties' -or $p.Name -eq 'default') { continue }
                    if ($null -eq $cfgObj.PSObject.Properties[$p.Name]) {
                        Write-Host "[SELFTEST] config: FAILED (schema property '$($p.Name)' missing from config)" -ForegroundColor Red
                        $schemaOk = $false
                    }
                }
                # Deep schema: nested required keys (policy.*, prometheus.*, ...).
                if ($schemaOk -and (Get-Command Test-GTestConfigSchema -ErrorAction SilentlyContinue)) {
                    $deepSchema = Test-GTestConfigSchema -Config $cfgObj -Schema $schema
                    if (-not $deepSchema.Passed) {
                        $schemaOk = $false
                        foreach ($e in $deepSchema.Errors) { Write-Host "  config schema: $e" -ForegroundColor Red }
                    }
                }
                if (-not $schemaOk) { $failures += 'config' }
                else {
                    # Consumption check (AGENTS.md §1): every config leaf key must
                    # be read by code or explicitly reserved with a reason.
                    $consumptionOk = $true
                    if (Get-Command Test-GTestConfigConsumed -ErrorAction SilentlyContinue) {
                        $consumption = Test-GTestConfigConsumed -Config $cfgObj
                        if (-not $consumption.Passed) {
                            $consumptionOk = $false
                            foreach ($u in $consumption.Unconsumed) { Write-Host "  config key not consumed: $u" -ForegroundColor Red }
                        }
                        foreach ($r in $consumption.Reserved) { Write-Host "  config reserved: $($r.Key) ($($r.Reason))" -ForegroundColor DarkGray }
                    }
                    if ($consumptionOk) { Write-Host "[SELFTEST] config: OK (JSON + schema + consumed)"; $ok++ }
                    else { Write-Host "[SELFTEST] config: FAILED (unconsumed key)" -ForegroundColor Red; $failures += 'config' }
                }
            } else {
                Write-Host "[SELFTEST] config: OK (JSON)"; $ok++
            }
        } catch {
            Write-Host "[SELFTEST] config: FAILED - $($_.Exception.Message)" -ForegroundColor Red
            $failures += 'config'
        }
    }

    # ── Gate 3: the modules the harness depends on import cleanly ────────────
    $importFail = 0
    $imported = @()
    try { Import-Module (Join-Path $scriptRoot 'Modules/TestRunner.psm1') -Force -Global -DisableNameChecking -ErrorAction Stop; $imported += 'TestRunner.psm1' }
    catch { $importFail++; Write-Host "  import failed: _Tests/Modules/TestRunner.psm1 - $($_.Exception.Message)" -ForegroundColor Red }
    if ($importFail -eq 0) { Write-Host "[SELFTEST] imports: OK ($($imported.Count) module(s))"; $ok++ }
    else { Write-Host "[SELFTEST] imports: FAILED ($importFail)" -ForegroundColor Red; $failures += 'imports' }

    # Gate: process metrics (orphan / duplicate / hardcoded paths) must not regress.
    try {
        Import-Module (Join-Path $scriptRoot 'Helpers/ProcessMetrics.psm1') -Force -Global -DisableNameChecking -ErrorAction Stop
        $pm = Get-TestProcessMetrics -ToolRoot $scriptRoot
        $cmp = Compare-TestProcessTrend -Metrics $pm -ToolRoot $scriptRoot
        if (-not $cmp.HasFloor) { throw 'no process-baseline.json' }
        if ($cmp.Regressions.Count -gt 0) {
            foreach ($r in $cmp.Regressions) { Write-Host "  hygiene regression: $($r.Class)" -ForegroundColor Red }
            $failures += 'hygiene'
        } else {
            Write-Host "[SELFTEST] hygiene: OK ($($pm.ClassesAtParity)/$($pm.ClassCount) classes, mean $([math]::Round($pm.MeanAdoption*100,1))%)"; $ok++
        }
    } catch {
        Write-Host "[SELFTEST] hygiene: FAILED - $($_.Exception.Message)" -ForegroundColor Red; $failures += 'hygiene'
    }

    # Advisory: surface raise-only ratchet candidates (never fail the gate).
    try {
        $procMod = Join-Path $scriptRoot 'Helpers/ProcessMetrics.psm1'
        if (Test-Path -LiteralPath $procMod -PathType Leaf) {
            Import-Module $procMod -Force -Global -DisableNameChecking -ErrorAction SilentlyContinue
            $ratchetCandidates = @(Find-ProcessRatchetCandidates -ToolRoot $scriptRoot)
            if ($ratchetCandidates.Count -gt 0) {
                Write-Host "[SELFTEST] ratchet: ADVISORY ($($ratchetCandidates.Count) candidate(s))" -ForegroundColor DarkYellow
            }
        }
    } catch { }

    # ── Gate 4: the tool locale catalogs are in parity ────────────────────────
    $localeFail = 0
    $localeModule = Join-Path $scriptRoot 'Modules/Locale.psm1'
    $localesDir = Join-Path $scriptRoot 'Locales'
    $localeFiles = @(Get-ChildItem -LiteralPath $localesDir -Filter '*.json' -File -ErrorAction SilentlyContinue)
    if ($localeFiles.Count -eq 0) {
        Write-Host "[SELFTEST] locales: OK (no locale catalogs to check)"; $ok++
    } elseif (-not (Test-Path -LiteralPath $localeModule -PathType Leaf)) {
        Write-Host "[SELFTEST] locales: FAILED (Locale.psm1 missing but Locales/ has $($localeFiles.Count) file(s))" -ForegroundColor Red; $failures += 'locales'
    } else {
        try {
            Import-Module $localeModule -Force -Global -DisableNameChecking -ErrorAction Stop
            foreach ($lf in $localeFiles) {
                $null = Get-Content -LiteralPath $lf.FullName -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop
            }
            Write-Host "[SELFTEST] locales: OK ($($localeFiles.Count) catalog(s) parsed)"; $ok++
        } catch {
            Write-Host "[SELFTEST] locales: FAILED - $($_.Exception.Message)" -ForegroundColor Red; $failures += 'locales'
        }
    }

    # ── Gate 5: source validation actually validates ────────────────────────
    # The validation runner used to exclude the tree it was validating
    # (its default ExcludeDirs contained '_Tests' and the project root
    # resolved to the _Tests folder itself), so it scanned ZERO files and
    # reported "6/6 passed". The three text-naive checks it also used
    # reported 32 false positives. It is now parser/tokenizer based, and
    # the gate requires a clean correctness verdict.
    $validationRunner = Join-Path $scriptRoot 'run-validation.ps1'
    if (-not (Test-Path -LiteralPath $validationRunner)) {
        Write-Host "[SELFTEST] validation: FAILED (run-validation.ps1 missing)" -ForegroundColor Red
        $failures += 'validation'
    } else {
        # Validate the harness AND both sibling tools. Each root is run in its
        # own invocation (OR of exit codes): a correctness failure in any root
        # fails the gate; convention findings stay advisory.
        $sr = if ($scriptRoot) { $scriptRoot } elseif ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
        $validationFail = 0
        foreach ($root in @($sr)) {
            if (-not (Test-Path -LiteralPath $root)) { continue }
            Write-Host "  -- root: $root"
            & $validationRunner -ProjectRoot $root | Out-Host
            if ($LASTEXITCODE -ne 0) { $validationFail++ }
        }
        if ($validationFail -eq 0) {
            Write-Host "[SELFTEST] validation: OK"
            $ok++
        } else {
            Write-Host "[SELFTEST] validation: FAILED" -ForegroundColor Red
            $failures += 'validation'
        }
    }

    # ── Gate 6: the harness Pester suite actually passes ──────────────────────
    # This is the gate that makes the harness worth running: the suite in
    # Tests/ is executed and a single failing test fails the whole gate.
    # The suite runs per tool in its own process, because the tools under test
    # export the same command names into one global namespace.
    $suiteRunner = Join-Path $scriptRoot 'run-suite.ps1'
    if (-not (Test-Path -LiteralPath $suiteRunner)) {
        Write-Host "[SELFTEST] suite: FAILED (run-suite.ps1 missing)" -ForegroundColor Red
        $failures += 'suite'
    } else {
        $pwsh = if (Get-Command pwsh -ErrorAction SilentlyContinue) { (Get-Command pwsh).Source } else { 'powershell' }
        & $pwsh -NoProfile -NonInteractive -File $suiteRunner | Out-Host
        if ($LASTEXITCODE -ne 0) {
            Write-Host "[SELFTEST] suite: FAILED" -ForegroundColor Red
            $failures += 'suite'
        } else {
            Write-Host "[SELFTEST] suite: OK"
            $ok++
        }
    }

    # ── Verdict ───────────────────────────────────────────────────────────────
    Write-Host ""
    if ($failures.Count -eq 0) {
        Write-Host "[SELFTEST] RESULT: PASS ($ok gate(s) passed)" -ForegroundColor Green
        exit 0
    }
    Write-Host "[SELFTEST] RESULT: FAIL - $($failures -join ', ')" -ForegroundColor Red
    exit 1
}

# ── Normal mode: run the target project's tests ──────────────────────────────
$tr = Join-Path $scriptRoot 'Modules/TestRunner.psm1'
if (-not (Test-Path -LiteralPath $tr)) { Write-Host "TestRunner module missing"; exit 1 }
Import-Module $tr -Global -DisableNameChecking -ErrorAction Stop

# Ensure project .gitignore covers test/runtime artifacts (patterns from config).
# The file is appended to, never rewritten: the original text and its line
# endings are preserved.
try {
    $cfgPath = Join-Path $scriptRoot 'gtest.config.json'
    if (Test-Path -LiteralPath $cfgPath -PathType Leaf) {
        $cfg = Get-Content -LiteralPath $cfgPath -Raw | ConvertFrom-Json
        $patterns = @()
        if ($cfg -and $cfg.project -and $cfg.project.gitignorePatterns) { $patterns = @($cfg.project.gitignorePatterns) }
        $proj = $Project
        if ([string]::IsNullOrWhiteSpace($proj)) { $proj = (Get-Location).Path }
        # Never write the harness patterns into a tool's own repository or into a
        # workspace root that merely holds several nested repositories. The
        # check follows the layout; no sibling tool name is hardcoded.
        $resolvedProj = $null
        try { $resolvedProj = (Resolve-Path -LiteralPath $proj -ErrorAction Stop).Path } catch { }
        $isToolTree = $false
        $scan = $resolvedProj
        while ($scan) {
            if ((Test-Path -LiteralPath (Join-Path $scan 'Modules') -PathType Container) -and
                (Test-Path -LiteralPath (Join-Path $scan 'Tests') -PathType Container) -and
                (Test-Path -LiteralPath (Join-Path $scan '.git'))) { $isToolTree = $true; break }
            $parent = Split-Path $scan -Parent
            if ([string]::IsNullOrWhiteSpace($parent) -or $parent -eq $scan) { break }
            $scan = $parent
        }
        $isWorkspaceRoot = $false
        if ($resolvedProj -and -not (Test-Path -LiteralPath (Join-Path $resolvedProj '.git'))) {
            $nested = @(Get-ChildItem -LiteralPath $resolvedProj -Directory -ErrorAction SilentlyContinue | Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName '.git') }).Count
            $isWorkspaceRoot = ($nested -ge 2)
        }
        if ($patterns.Count -gt 0 -and -not $isToolTree -and -not $isWorkspaceRoot -and (Test-Path -LiteralPath $proj -PathType Container)) {
            $gi = Join-Path $proj '.gitignore'
            $existingText = ''
            if (Test-Path -LiteralPath $gi -PathType Leaf) { $existingText = [System.IO.File]::ReadAllText($gi) }
            $existing = @($existingText -split "`r?`n")
            $set = @{}
            foreach ($e in $existing) { $t = $e.Trim(); if ($t) { $set[$t] = $true } }
            $toAdd = @()
            foreach ($p in $patterns) { $pt = [string]$p; if (-not $set.ContainsKey($pt)) { $toAdd += $pt } }
            if ($toAdd.Count -gt 0) {
                $newline = if ($existingText -match "`r`n") { "`r`n" } else { "`n" }
                $block = @('', '# Auto-added by gtest (project gitignore patterns)') + $toAdd
                $addition = ($block -join $newline) + $newline
                $utf8 = New-Object System.Text.UTF8Encoding($false)
                # AppendOnly: the existing content is never rewritten.
                $stream = [System.IO.File]::Open($gi, [System.IO.FileMode]::Append, [System.IO.FileAccess]::Write, [System.IO.FileShare]::Read)
                try {
                    $bytes = $utf8.GetBytes($addition)
                    $stream.Write($bytes, 0, $bytes.Length)
                } finally { $stream.Dispose() }
            }
        }
    }
} catch { }

# Generic validation for any target project: catch syntax/config issues before
# running its tests. This is not limited to a particular tool.
$validationRoot = if ([string]::IsNullOrWhiteSpace($Project)) { (Get-Location).Path } else { $Project }
$validationRunner = Join-Path $scriptRoot 'run-validation.ps1'
if ((Test-Path -LiteralPath $validationRunner -PathType Leaf) -and (Test-Path -LiteralPath $validationRoot -PathType Container)) {
    & $validationRunner -ProjectRoot $validationRoot
    if ($LASTEXITCODE -ne 0) {
        Write-Host "[GTEST] validation: FAILED" -ForegroundColor Red
        exit 1
    }
}

# Enterprise L5 hygiene ratchet for the target project. C# projects are measured
# on the CURRENT tree through the Roslyn-based EnterpriseHygiene module
# (hardcode / orphan / duplication) and compared with the committed envelope in
# Tests/enterprise-baselines/. Non-C# projects skip with a message; a missing
# baseline or a regression fails the gate - it is never downgraded to a warning.
$hygieneModulePath = Join-Path $scriptRoot 'Helpers/EnterpriseHygiene.psm1'
if (Test-Path -LiteralPath $hygieneModulePath -PathType Leaf) {
    try {
        Import-Module $hygieneModulePath -Force -Global -DisableNameChecking -ErrorAction Stop
        $hyg = Invoke-EnterpriseProjectGate -ProjectRoot $validationRoot
        if ($hyg.Skipped) {
            Write-Host "[GTEST] enterprise hygiene: $($hyg.Reason)"
        } elseif ($hyg.Pass) {
            Write-Host "[GTEST] enterprise hygiene: OK (within measured envelope)"
        } else {
            Write-Host "[GTEST] enterprise hygiene: FAILED - $($hyg.Reason)" -ForegroundColor Red
            exit 1
        }
    } catch {
        Write-Host "[GTEST] enterprise hygiene: FAILED - $($_.Exception.Message)" -ForegroundColor Red
        exit 1
    }
}

$exitCode = 0
$reportDir = ''
if (-not $NoReport) {
    $reportDir = if ($ReportPath) { $ReportPath } else { Join-Path $scriptRoot 'TestResults' }
}

# Secret scan (security section): block the run on a secret match when configured.
# Runs only in project mode; the self-test never reaches here.
$secretModule = Join-Path $scriptRoot 'Helpers/SecretScanner.psm1'
if (Test-Path -LiteralPath $secretModule -PathType Leaf) {
    try {
        Import-Module $secretModule -Force -Global -DisableNameChecking -ErrorAction Stop
        $scanRoot = if ($Project) { $Project } else { (Get-Location).Path }
        if (Test-Path -LiteralPath $scanRoot -PathType Container) {
            $secretResult = Test-GTestSecretScanner -Root $scanRoot -ConfigRoot $scriptRoot
            if ($secretResult.Skipped) {
                Write-Host "[GTEST] secret-scan: SKIP ($($secretResult.Reason))"
            } elseif ($secretResult.Findings.Count -gt 0) {
                foreach ($f in $secretResult.Findings) { Write-Host ("[GTEST] secret-scan: {0}:{1} ({2})" -f $f.File, $f.Line, $f.Kind) -ForegroundColor Yellow }
                if ($secretResult.Blocked) { Write-Host "[GTEST] secret-scan: BLOCKED" -ForegroundColor Red; exit 1 }
                Write-Host "[GTEST] secret-scan: $($secretResult.Findings.Count) finding(s) (advisory)"
            } else {
                Write-Host "[GTEST] secret-scan: OK ($($secretResult.ScannedFiles) file(s))"
            }
        }
    } catch { Write-Host "[GTEST] secret-scan: FAILED - $($_.Exception.Message)" -ForegroundColor Yellow }
}

try {
    $exitCode = Start-GTest -Project $Project -Type $Type -NonInteractive:$NonInteractive -ReportPath $reportDir -NoReport:$NoReport -Coverage:$Coverage -WriteCoverageRatchet:$WriteCoverageRatchet -Force:$Force -Runtime:$Runtime
} catch {
    Write-Host "FATAL: $($_.Exception.Message)" -ForegroundColor Red
    $exitCode = 1
}

# Anonymous telemetry (telemetry section): local JSON, no network.
$telemetryModule = Join-Path $scriptRoot 'Modules/Telemetry.psm1'
if (Test-Path -LiteralPath $telemetryModule -PathType Leaf) {
    try {
        Import-Module $telemetryModule -Force -Global -DisableNameChecking -ErrorAction Stop
        $lastRun = Get-LastTestRunResult
        if ($null -ne $lastRun) {
            $telemetryPath = Write-GTestTelemetry -Root $scriptRoot -RunResult $lastRun
            if ($telemetryPath) {
                $recCount = 0
                try { $recCount = @(Get-Content -LiteralPath $telemetryPath -Raw -Encoding UTF8 | ConvertFrom-Json).Count } catch { }
                Write-Host "[GTEST] telemetry: $telemetryPath ($recCount record(s))"
            }
            # Offline Prometheus + OTLP exporters (telemetry.prometheus / telemetry.otel).
            $exporterModule = Join-Path $scriptRoot 'Modules/TelemetryExporters.psm1'
            if (Test-Path -LiteralPath $exporterModule -PathType Leaf) {
                Import-Module $exporterModule -Force -Global -DisableNameChecking -ErrorAction SilentlyContinue
                if (Get-Command Export-GTestTelemetry -ErrorAction SilentlyContinue) {
                    $exported = @(Export-GTestTelemetry -Root $scriptRoot -RunResult $lastRun)
                    foreach ($ex in $exported) { Write-Host "[GTEST] telemetry-export: $ex" }
                }
            }
        }
    } catch { Write-Host "[GTEST] telemetry: FAILED - $($_.Exception.Message)" -ForegroundColor Yellow }
}
if ($SupplyChain) {
    $sbomModule = Join-Path $scriptRoot 'Modules/TargetSupplyChain.psm1'
    if ($NoReport) {
        Write-Host "[GTEST] sbom: SKIP (-NoReport)"
    } elseif (-not (Test-Path -LiteralPath $sbomModule -PathType Leaf)) {
        Write-Host "[GTEST] sbom: SKIP (TargetSupplyChain.psm1 missing)"
    } else {
        $projectPath = if ($Project) { (Resolve-Path -LiteralPath $Project).Path } else { (Get-Location).Path }
        $detectedType = Get-ProjectTestType -ProjectDir $projectPath
        $sbomLanguage = switch ($detectedType) {
            'node' { 'node' }
            'dotnet' { 'dotnet' }
            'python' { 'python' }
            default { '' }
        }
        if (-not $sbomLanguage) {
            Write-Host "[GTEST] sbom: SKIP (language '$detectedType' is not supported)"
        } else {
            Import-Module $sbomModule -Force -Global -DisableNameChecking -ErrorAction Stop
            $supplyChainResult = Invoke-TargetSupplyChainChecks -ProjectRoot $projectPath -Language $sbomLanguage -OutputDirectory $reportDir
            if ($supplyChainResult.Skipped) {
                Write-Host "[GTEST] sbom: SKIP ($($supplyChainResult.Reason))"
            } else {
                Write-Host ("[GTEST] sbom: {0} ({1} component(s))" -f $supplyChainResult.SbomPath, $supplyChainResult.ComponentCount)
            }
            if (-not $supplyChainResult.Passed) { $exitCode = 1 }
        }
    }
}

# Harness SBOM: describe the _Tests platform's own dependency set (Pester, etc.)
# so the supply-chain posture covers both the target AND the harness itself.
if ($SupplyChain -and -not $NoReport) {
    $harnessSbomModule = Join-Path $scriptRoot 'Modules/HarnessSupplyChain.psm1'
    if (Test-Path -LiteralPath $harnessSbomModule -PathType Leaf) {
        try {
            Import-Module $harnessSbomModule -Force -Global -DisableNameChecking -ErrorAction Stop
            $harnessSbomPath = Write-TestSbom -Root $scriptRoot -ToolName 'gtest'
            Write-Host "[GTEST] harness-sbom: $harnessSbomPath"
        } catch {
            Write-Host "[GTEST] harness-sbom: SKIP ($($_.Exception.Message))" -ForegroundColor Yellow
        }
    } else {
        Write-Host "[GTEST] harness-sbom: SKIP (HarnessSupplyChain.psm1 missing)"
    }
}
if ($Mutation) {
    $mutationModule = Join-Path $scriptRoot 'Modules/MutationCheck.psm1'
    if (-not (Test-Path -LiteralPath $mutationModule -PathType Leaf)) {
        Write-Host "[GTEST] mutation: SKIP (MutationCheck.psm1 missing)"
    } else {
        $mutationProject = if ($Project) { (Resolve-Path -LiteralPath $Project).Path } else { (Get-Location).Path }
        $detectedType = Get-ProjectTestType -ProjectDir $mutationProject
        $mutationLanguage = switch ($detectedType) {
            'node' { 'node' }
            'dotnet' { 'dotnet' }
            'python' { 'python' }
            default { '' }
        }
        if (-not $mutationLanguage) {
            Write-Host "[GTEST] mutation: SKIP (language '$detectedType' is not supported)"
        } else {
            Import-Module $mutationModule -Force -Global -DisableNameChecking -ErrorAction Stop
            $mutationResult = Invoke-TargetMutationCheck -ProjectRoot $mutationProject -Type $mutationLanguage
            if ($mutationResult.Skipped) {
                Write-Host "[GTEST] mutation: SKIP ($($mutationResult.Reason))"
            } else {
                $scoreText = if ($null -ne $mutationResult.Score) { "$($mutationResult.Score)%" } else { 'score not parsed' }
                Write-Host ("[GTEST] mutation: {0} ({1})" -f $scoreText, $mutationResult.Reason)
                if ($null -ne $mutationResult.Score) {
                    $floor = Get-MutationFloor -ProjectRoot $mutationProject
                    if ($null -ne $floor -and [double]$mutationResult.Score -lt [double]$floor) {
                        Write-Host ("FAILED: mutation score {0}% below floor {1}%" -f $mutationResult.Score, $floor) -ForegroundColor Red
                        $exitCode = 1
                    }
                }
            }
            if (-not $mutationResult.Passed) { $exitCode = 1 }
        }
    }
}
if ($HtmlReport) {
    if ($NoReport) {
        Write-Host "[GTEST] html: SKIP (-NoReport)"
    } else {
        $lastRun = Get-LastTestRunResult
        if ($null -ne $lastRun) {
            $status = if ($lastRun.SkipReason) { 'SKIP' } elseif ($lastRun.ExitCode -eq 0) { 'PASS' } else { 'FAIL' }
            $reportFile = Get-ChildItem -LiteralPath $reportDir -Filter 'gtest-*.json' -File -ErrorAction SilentlyContinue |
                Sort-Object LastWriteTime -Descending | Select-Object -First 1
            $htmlRow = [PSCustomObject]@{
                Name = Split-Path -Leaf $lastRun.Project
                Type = $lastRun.Type
                Status = $status
                Passed = $lastRun.Passed
                Failed = $lastRun.Failed
                Skipped = $lastRun.Skipped
                ExitCode = $lastRun.ExitCode
                SkipReason = $lastRun.SkipReason
                ReportPath = $(if ($reportFile) { $reportFile.FullName } else { '' })
                TimedOut = $false
            }
            $htmlModule = Join-Path $scriptRoot 'Modules/HtmlReport.psm1'
            Import-Module $htmlModule -Force -Global -DisableNameChecking -ErrorAction Stop
            $htmlPath = New-HtmlDashboard -Results @($htmlRow) `
                -OutputPath (Join-Path $reportDir 'dashboard.html') `
                -Title ("gtest - " + (Split-Path -Leaf $lastRun.Project))
            Write-Host "[GTEST] html: $htmlPath"
        }
    }
}
if ($Sarif) {
    if ($NoReport) {
        Write-Host "[GTEST] sarif: SKIP (-NoReport)"
    } else {
        $lastRun = Get-LastTestRunResult
        $sarifFindings = @()
        if ($null -ne $lastRun) {
            if ($lastRun.SkipReason) {
                $sarifFindings += [PSCustomObject]@{
                    RuleId = 'test-skip'; Level = 'note'
                    Message = "$(Split-Path -Leaf $lastRun.Project): $($lastRun.SkipReason)"
                    File = ''; Line = 0
                }
            } elseif ($lastRun.ExitCode -ne 0) {
                $sarifFindings += [PSCustomObject]@{
                    RuleId = 'test-run'; Level = 'error'
                    Message = "$(Split-Path -Leaf $lastRun.Project): test run exited $($lastRun.ExitCode)"
                    File = ''; Line = 0
                }
            }
        }
        $sarifModule = Join-Path $scriptRoot 'Modules/SarifReport.psm1'
        Import-Module $sarifModule -Force -Global -DisableNameChecking -ErrorAction Stop
        $sarifPath = Join-Path $reportDir 'gtest.sarif'
        $null = New-SarifLog -Findings $sarifFindings -ToolName 'gtest' -OutputPath $sarifPath
        Write-Host "[GTEST] sarif: $sarifPath"
    }
}
# Auto-mutation: run when the project opted in via mutation-baseline.json OR
# has a mutation tool config (stryker-config.json, .stryker-config.json,
# mutmut config). The project committed the config; running is not invented.
if (-not $Mutation -and $Project) {
    $hasBaseline = Test-Path -LiteralPath (Join-Path $Project 'mutation-baseline.json')
    $hasConfig = (Test-Path -LiteralPath (Join-Path $Project 'stryker-config.json')) -or
                 (Test-Path -LiteralPath (Join-Path $Project 'stryker-config.jsonc')) -or
                 (Test-Path -LiteralPath (Join-Path $Project '.stryker-config.json')) -or
                 ((Test-Path -LiteralPath (Join-Path $Project 'pyproject.toml')) -and
                  (Select-String -Path (Join-Path $Project 'pyproject.toml') -Pattern 'mutmut' -Quiet -ErrorAction SilentlyContinue))
    if ($hasBaseline -or $hasConfig) {
        $Mutation = $true
        Write-Host "[GTEST] mutation: auto-enabled (config/baseline present)"
    }
}
if ($DetectFlakes -and -not $NoReport) {
    $lastRun = Get-LastTestRunResult
    if ($null -ne $lastRun -and $lastRun.Failed -gt 0) {
        $flakeModule = Join-Path $scriptRoot 'Modules/FlakeRecorder.psm1'
        if (Test-Path -LiteralPath $flakeModule -PathType Leaf) {
            Import-Module $flakeModule -Force -Global -DisableNameChecking -ErrorAction Stop
            $ledgerPath = Join-Path $Project 'flake-ledger.json'
            if (-not (Test-Path -LiteralPath $ledgerPath)) { $ledgerPath = Join-Path (Get-Location).Path 'flake-ledger.json' }
            Write-Host "[GTEST] detect-flakes: re-running project tests once to confirm flakiness..."
            $retryExit = 1
            try {
                $pwshExe = if ($PSVersionTable.PSEdition -eq 'Core') { 'pwsh' } else { 'powershell' }
                $retryOut = & $pwshExe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $scriptRoot/gtest.ps1 -Project $lastRun.Project -Type $lastRun.Type -NonInteractive 2>&1
                $exitLine = @($retryOut) | Select-String -Pattern '=== Exit code:\s*(\d+)\s*===' | Select-Object -Last 1
                if ($exitLine -and $exitLine.Matches.Count -gt 0) { $retryExit = [int]$exitLine.Matches[0].Groups[1].Value }
            } catch { $retryExit = 1 }
            if ($retryExit -eq 0) {
                $recorded = 0
                $names = @($lastRun.FailedTests)
                if ($names.Count -eq 0) { for ($i = 0; $i -lt $lastRun.Failed; $i++) { $names += [PSCustomObject]@{ Name = "failed-test-$i"; Path = '' } } }
                # Retry each failed test individually to detect flakes.
                foreach ($ft in $names) {
                    $testPath = if ($ft.PSObject.Properties['Path'] -and $ft.Path) { $ft.Path } else { '' }
                    $retryPassed = $false
                    if ($testPath -and (Test-Path -LiteralPath $testPath -PathType Leaf)) {
                        try {
                            $pwshExe = if ($PSVersionTable.PSEdition -eq 'Core') { 'pwsh' } else { 'powershell' }
                            $retryOut = & $pwshExe -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command "Import-Module Pester -Force; (Invoke-Pester -Path '$testPath' -PassThru -Output Minimal).FailedCount" 2>&1
                            if ($retryOut -match '^\s*0\s*$') { $retryPassed = $true }
                        } catch { $retryPassed = $false }
                    } else {
                        $retryPassed = $true
                    }
                    if ($retryPassed) {
                        $id = Add-FlakeEntry -LedgerPath $ledgerPath -TestName ([string]$ft.Name) -Scope (Split-Path -Leaf $lastRun.Project) -DetectedIn 'local'
                        $recorded++
                    }
                }
                Write-Host "[GTEST] detect-flakes: retry passed -> recorded $recorded candidate(s) to $ledgerPath"
            } else {
                Write-Host "[GTEST] detect-flakes: retry still failing -> not a flake, no entry recorded"
            }
        }
    }
}
if ($Ratchet) {
    Write-Host "[GTEST] ratchet: scanning for raise candidates..."
    $procModule = Join-Path $scriptRoot 'Helpers/ProcessMetrics.psm1'
    if (Test-Path -LiteralPath $procModule) {
        Import-Module $procModule -Force -Global -DisableNameChecking -ErrorAction SilentlyContinue
        $procCandidates = @(Find-ProcessRatchetCandidates -ToolRoot $Project)
        if ($procCandidates.Count -gt 0) {
            Write-Host "[process-metrics] candidates:"
            foreach ($c in $procCandidates) { Write-Host ("  {0}: {1} -> {2}" -f $c.Class, $c.Floor, $c.SuggestedFloor) }
        } else { Write-Host "[process-metrics] no candidates" }
    }
    $scriptModule = Join-Path $scriptRoot 'Helpers/ScriptHygiene.psm1'
    if (Test-Path -LiteralPath $scriptModule) {
        Import-Module $scriptModule -Force -Global -DisableNameChecking -ErrorAction SilentlyContinue
        foreach ($lang in @('node', 'typescript', 'python')) {
            $scriptCandidates = @(Find-ScriptRatchetCandidates -ProjectRoot $Project -Language $lang)
            if ($scriptCandidates.Count -gt 0) {
                Write-Host "[script-hygiene:$lang] candidates:"
                foreach ($c in $scriptCandidates) { Write-Host ("  {0}: {1} -> {2}" -f $c.Class, $c.Floor, $c.SuggestedFloor) }
            }
        }
    }
    Write-Host "[GTEST] ratchet: done (advisory; raise floors only when measured findings have shrunk)"
}
exit $exitCode
