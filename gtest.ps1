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
    [switch]$SyntaxCheck
)

Set-StrictMode -Version 1.0
$scriptRoot = $PSScriptRoot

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
    Write-Host "Types: dotnet, node, python, go, rust, java-maven, java-gradle, powershell, auto"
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

# ── Tool resolution ──────────────────────────────────────────────────────────
# _Tests exercises the _Build and _Sync tools. It used to carry a vendored
# copy of ten of their modules plus all seven locale catalogs - 1.09 MB of
# frozen code whose four largest copies could not even be imported. The real
# modules are consumed now, through a single resolver.
$toolPathsPath = Join-Path $scriptRoot 'Modules\ToolPaths.psm1'
if (-not (Test-Path -LiteralPath $toolPathsPath)) { Write-Host "ToolPaths module missing" -ForegroundColor Red; exit 1 }
Import-Module $toolPathsPath -Force -Global -DisableNameChecking -ErrorAction Stop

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
                if (-not $schemaOk) { $failures += 'config' }
                else { Write-Host "[SELFTEST] config: OK (JSON + schema)"; $ok++ }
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
    if (Get-ToolRoot -Tool '_Build') {
        foreach ($m in @('PathUtils.psm1', 'Locale.psm1', 'LanguageDetector.psm1', 'Loader.psm1')) {
            if (Import-ToolModule -Tool '_Build' -Module $m -Quiet) { $imported += $m } else { $importFail++; Write-Host "  import failed: _Build/$m" -ForegroundColor Red }
        }
    }
    if (Get-ToolRoot -Tool '_Sync') {
        foreach ($m in @('Security.psm1', 'PluginRegistry.psm1', 'Metrics.psm1', 'SupplyChain.psm1', 'ProcessMetrics.psm1')) {
            if (Import-ToolModule -Tool '_Sync' -Module $m -Quiet) { $imported += $m } else { $importFail++; Write-Host "  import failed: _Sync/$m" -ForegroundColor Red }
        }
    }
    try { Import-Module (Join-Path $scriptRoot 'Modules\TestRunner.psm1') -Force -Global -DisableNameChecking -ErrorAction Stop; $imported += 'TestRunner.psm1' }
    catch { $importFail++; Write-Host "  import failed: _Tests/Modules/TestRunner.psm1 - $($_.Exception.Message)" -ForegroundColor Red }
    if ($importFail -eq 0) { Write-Host "[SELFTEST] imports: OK ($($imported.Count) module(s))"; $ok++ }
    else { Write-Host "[SELFTEST] imports: FAILED ($importFail)" -ForegroundColor Red; $failures += 'imports' }

    # Gate: sibling tools must pass their own self-test before this harness
    # passes. Otherwise a change in _Build or _Sync ships even though its own
    # internal gates are red.
    $siblingSelfTestFail = 0
    $pwsh = if (Get-Command pwsh -ErrorAction SilentlyContinue) { 'pwsh' } else { 'powershell' }
    foreach ($tool in @('_Build', '_Sync')) {
        $toolRoot = Get-ToolRoot -Tool $tool
        if (-not $toolRoot) { continue }
        $entry = if ($tool -eq '_Build') { 'gbuild.ps1' } else { 'gsync.ps1' }
        $scriptPath = Join-Path $toolRoot $entry
        if (-not (Test-Path -LiteralPath $scriptPath)) { continue }
        Write-Host "  -- self-test: $tool"
        $siblingLog = Join-Path ([System.IO.Path]::GetTempPath()) "$tool-selftest.log"
        # Run the tool's self-test WITH ITS OWN ROOT AS CWD. Start-Process
        # inherits the harness CWD, so running gtest from a workspace that
        # merely holds _Build/_Sync/_Tests made the tool's self-test (which
        # skips the interactive workspace guard by design) write its project
        # .gitignore and a bootstrap gsync.config.json into that workspace.
        $proc = Start-Process -FilePath $pwsh -ArgumentList "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$scriptPath`" -SelfTest" -WorkingDirectory $toolRoot -RedirectStandardOutput $siblingLog -RedirectStandardError "$siblingLog.err" -Wait -PassThru -NoNewWindow
        if ($proc.ExitCode -ne 0) {
            Write-Host "  [FAIL] $tool self-test exited $($proc.ExitCode)" -ForegroundColor Red
            if (Test-Path -LiteralPath $siblingLog) { Get-Content -LiteralPath $siblingLog -Tail 20 | ForEach-Object { Write-Host "    $_" -ForegroundColor Red } }
            if (Test-Path -LiteralPath "$siblingLog.err") { Get-Content -LiteralPath "$siblingLog.err" -Tail 20 | ForEach-Object { Write-Host "    $_" -ForegroundColor Red } }
            $siblingSelfTestFail++
        } else {
            Write-Host "  [OK] $tool self-test"
            $ok++
        }
    }
    if ($siblingSelfTestFail -gt 0) { $failures += 'sibling-selftest' }

    # Gate: process metrics (orphan / duplicate / hardcoded paths) must not regress.
    try {
        Import-Module (Join-Path $scriptRoot 'Helpers\ProcessMetrics.psm1') -Force -Global -DisableNameChecking -ErrorAction Stop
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

    # ── Gate 4: the tool locale catalogs are in parity ────────────────────────
    $localeFail = 0
    foreach ($tool in @('_Build', '_Sync')) {
        if (-not (Get-ToolRoot -Tool $tool)) { continue }   # standalone install: sibling tool not present
        $locales = @('en', 'vi', 'zh', 'ja', 'fr', 'es', 'de')
        $ref = $null
        foreach ($l in $locales) {
            $p = Get-ToolLocalePath -Tool $tool -Locale $l
            if (-not $p) { Write-Host "  locale missing: $tool/Locales/$l.json" -ForegroundColor Red; $localeFail++; continue }
            $keys = @((Get-Content -LiteralPath $p -Raw -Encoding UTF8 | ConvertFrom-Json).PSObject.Properties.Name) | Sort-Object
            if ($null -eq $ref) { $ref = $keys }
            elseif ((Compare-Object $ref $keys)) {
                Write-Host "  locale key drift: $tool/Locales/$l.json" -ForegroundColor Red
                $localeFail++
            }
        }
    }
    if ($localeFail -eq 0) { Write-Host "[SELFTEST] locales: OK (7 catalogs per tool, key sets identical)"; $ok++ }
    else { Write-Host "[SELFTEST] locales: FAILED ($localeFail)" -ForegroundColor Red; $failures += 'locales' }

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
        foreach ($root in @($sr, (Join-Path (Split-Path -Parent $sr) '_Build'), (Join-Path (Split-Path -Parent $sr) '_Sync'))) {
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
    # The suite runs per tool in its own process, because _Build and _Sync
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
$tr = Join-Path $scriptRoot 'Modules\TestRunner.psm1'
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
        # The project patterns include the platform tool folders (_Build/, _Sync/,
    # _Tests/). Writing them into a TOOL's own .gitignore makes the tool
    # ignore its own source, and the repository then commits none of the
    # code. The auto-add therefore only runs for a real project directory.
    $toolFolderNames = @('_Build', '_Sync', '_Tests')
    $resolvedProj = $null
    try { $resolvedProj = (Resolve-Path -LiteralPath $proj -ErrorAction Stop).Path } catch { }
    $projSegments = @()
    if ($resolvedProj) { $projSegments = @(($resolvedProj -replace '\\', '/') -split '/') }
    $insideToolFolder = @($projSegments | Where-Object { $_ -in $toolFolderNames }).Count -gt 0
    $holdsPlatformFolders = @($toolFolderNames | Where-Object { Test-Path -LiteralPath (Join-Path $proj $_) -PathType Container }).Count -gt 0
    if ($holdsPlatformFolders -and -not $insideToolFolder) {
        $patterns = @($patterns | Where-Object { ([string]$_).Trim().TrimEnd('/') -notin $toolFolderNames })
    }
    if ($patterns.Count -gt 0 -and -not $insideToolFolder -and (Test-Path -LiteralPath $proj -PathType Container)) {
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
# running its tests. This is not limited to _Build/_Sync.
$validationRoot = if ([string]::IsNullOrWhiteSpace($Project)) { (Get-Location).Path } else { $Project }
$validationRunner = Join-Path $scriptRoot 'run-validation.ps1'
if ((Test-Path -LiteralPath $validationRunner -PathType Leaf) -and (Test-Path -LiteralPath $validationRoot -PathType Container)) {
    & $validationRunner -ProjectRoot $validationRoot
    if ($LASTEXITCODE -ne 0) {
        Write-Host "[GTEST] validation: FAILED" -ForegroundColor Red
        exit 1
    }
}

$exitCode = 0
try {
    $exitCode = Start-GTest -Project $Project -Type $Type -NonInteractive:$NonInteractive
} catch {
    Write-Host "FATAL: $($_.Exception.Message)" -ForegroundColor Red
    $exitCode = 1
}
exit $exitCode
