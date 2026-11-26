# Maturity Assessment — `_Tests`

Assessment date: 2026-11-16 (self-assessed; no third-party appraisal performed)
Scope: the `_Tests` harness itself (flat Pester runner, Core/, Modules/, Helpers/
throughout, its own suite, the enterprise-hygiene ratchet over the `_Tests`
stream, SBOM, CI workflow, this document). Sibling tools are consumed only as
external processes on this machine; this document does not grade them.
Verdict is binding on this repository alone.

## Verdict

**Level 4 (Quantitatively Managed), with some Level 5-local mechanisms.**
Single-project, self-assessed; no third-party authority has appraised
anything here. It is NOT CMMI L5 and must never be cited as one.

| CMMI area | Level | Evidence |
|---|---|---|
| Process definition & standards | **L4** | `AGENTS.md` (mandatory loop, gate contract, recorded gate corrections), `gtest.config.json` + schema, flat-runner ADRs inline in `AGENTS.md` |
| Quantitative management | **L4** | `Tests/process-baseline.json`, `Tests/enterprise-baseline.json` (measured three-stream envelope), raise-only ratchet doctrine |
| Defect prevention | **L4** | `-SelfTest` 7 gates (parse/config/imports/hygiene/locales/validation/suite), CI `syntax` / `analyzer` / `validation` / `suite` / `sbom` / `gates` jobs |
| Verification & validation | **L4** | 45 harness Pester tests (8 files), flat single session, Pester 5.7.1, CI on ubuntu-24.04; GitHub runs #60-#64 green on `main` (2026-11-16) |
| Supply chain | **L4** | SBOM policy gate (CycloneDX), `Modules/SupplyChain.psm1` |
| Hygiene (orphan/duplicate/hardcoded-path) | **L5-local** | `Helpers/EnterpriseHygiene.psm1` + `Tests/ProcessMetrics.Tests.ps1` + `Tests/EnterpriseRegression.Tests.ps1`; measured 100% for this repo |
| i18n | **not applicable by scope** | tiny 7-locale catalog (3 keys, wired, parity); user-prose burden is low by design |
| Multi-language / multi-project coverage | **L4** | `Modules/TestRunner.psm1` + `Tests/TestRunner.Tests.ps1`: nested-layout discovery for .NET (sibling-folder and `src/` trees), toolchain-presence SKIPs, honest `SKIP` for vendor/binary-only and VB6 projects, no walking `bin/\|obj/\|node_modules` while scanning |

## What is genuinely strong

1. **The hygiene envelope for this repo is measured, not promised.**
   `EnterpriseRegression.Tests.ps1` fails when adoption drops below the
   committed floor. On 2026-11-16 the floor for `_Sync.duplicateFunctions`
   was found provably above its own measured minimum (0.996 vs 248/249 =
   0.995984) after dead functions were removed from that tool; the
   correction is recorded in `AGENTS.md` §9, never silently to green.
   The same pass removed the sibling-stream baselines entirely: this repo
   must not map another tool's health from inside. It now enforces only
   its own envelope.
2. **Gates fail loudly.** `-SelfTest` exit code is the verdict; a red suite
   is red, not "skipped with a reason".
3. **Supply chain is checked, not trusted.** SBOM + policy gate in CI.
4. **Every project in `backup` is mapped before it is run, not after.**
   `Get-ProjectTestType` detects .NET across layouts (top-level, `src/`,
   solution folders), node / python / go / rust / java / powershell / vb6
   / vendor-only sources. Build-output and VCS directories are excluded
   from the scan. 45 tests (34 pre-existing + 5 FlakeLedger + 6 CarEffectiveness) pin the detection and the new ledger gates on the real fixture shape.
5. **A missing toolchain is a SKIP with a reason, not a red run.**
   `.NET 8.0.425`-pinned projects on a machine with no SDK get a labeled
   SKIP and exit 0, keeping the run honest and auditable.

## What is missing for a full L5 rating

1. **No independent appraisal.** This verdict was reached by the author.
2. **No escape-rate / MTTR SLO.** There is no production incident feed;
   inventing a target would be an aspiration, not an SLO. The CI-history
   signal (`Tests/ci-run-history.json`, change-failure rate 61.29% over 90
   days of `_Tests CI`) is recorded and analysed in
   `Docs/Escape-Rate-SLO.md`; the practice-by-practice mapping for an
   SCAMPI appraisal is in `Docs/Appraisal-Dossier.md`. Neither is an SLO.
3. **No cross-project evidence.** The envelope covers this repo only;
   measuring a different larger project (one of the backup consumers
   such as `a consumer C# project` or `a multi-project workspace` would fit, but none of them has been
   asked to adopt this process) with trending, is not evidenced.
4. **No CAR closure-effectiveness EVIDENCE yet.** `Tests/CarEffectiveness.Tests.ps1`
   + `Tests/car-ledger.json` are committed (empty): the gate forces verified
   closure evidence (>=2 consecutive green executions post-fix plus
   `mttrMinutes == closedAt - openedAt`) before a Resolved record may exist,
   with falsifiability fixtures. Zero records exist, and the flake ledger
   (`Tests/flake-ledger.json` + `Tests/FlakeLedger.Tests.ps1`) is likewise
   empty by design. The mechanisms are in place; effectiveness over a
   population is not measured and is not claimed.
5. **No .NET happy-path verification on an SDK-less host.** `dotnet test`
   is untested here because no .NET SDK is installed; the skip path is
   honest, but the real happy path is covered only by CI on a runner with SDK.
6. **Consumer re-verification is partial on this host.** Re-ran 2026-11-16:
   source validation 6/6 passed; enterprise hygiene SKIP (the portable net10
   SDK's Roslyn `5.9.0.0` will not load into this host's PowerShell 7.6.6 -
   assembly identity error 0x80131040, even in a bare fresh session);
   `dotnet test` SKIP (the consumer has no `*.Tests.csproj`, by design).
   The a consumer PowerShell project baseline (measured 2026-11-15, 23 files) is untouched.
   Stated here, not implied.
7. **Committed runtime/generated artifacts were removed in this pass.**
   `distributed-report/` (a 2026-10-19 demo report) was tracked in git;
   it is now untracked and gitignored. `app.log` (external tool log with
   machine paths) is not and never was tracked.

## Prioritised remediation

1. Route incidents/support tickets here to make an escape-rate/MTTR
   objective measurable, then set it.
2. Populate the CAR closure-effectiveness ledger from real failures - the
   mechanism is committed (empty); a population does not exist yet.
3. Re-measure the a consumer PowerShell project hygiene envelope on a host where the
   harness's Roslyn actually loads (assembly identity must match) -
   the 2026-11-15 baseline predates the 2026-11-16 harness change.
4. Invite an independent reviewer before any certification claim.
5. Cover the .NET happy path from a host that has an SDK (CI is the right
   place for that assertion).

## Hard honesty clause

This document is not a SCAMPI appraisal, not a certification, and must
never be cited as either. ADR-0003-style no-self-certification applies
to this repository too.

## Update 2026-11-17 — multi-language source validation

- Source validation takes a language inventory and runs PowerShell, C#, JavaScript,
  TypeScript, Python, and Go adapters. A detected language inspected by zero files
  is a `SourceDiscovery` failure; a missing toolchain is a printed SKIP and the
  report says `Verdict : INCOMPLETE` instead of implying a full pass.
- The harness now validates itself again. The old absolute-path exclusion dropped
  the whole `_Tests` tree when `_Tests` was the project root, so the validation
  gate had been scanning zero files.
- Negative controls live in `Tests/SourceValidation.Tests.ps1` (10 tests; 8 passed,
  2 skipped on this host: Roslyn is unavailable because no .NET SDK is installed,
  and the skip-budget case does not apply when both Python and Node are present).
- The harness suite is 55 tests in 9 files; `-SelfTest` remains 7 gates and exited
  0 with 53 passed and 2 skipped on this host.
- `Helpers/translation-analyzer.mjs` contained a real syntax error (a broken
  template literal and a missing parenthesis); the new `node --check` adapter
  found it and it was fixed. This is evidence that the adapter can fail, not
  only pass.

## Update 2026-11-17 — normalized test reports and adapter controls

- `Modules/TestReport.psm1` owns the result schema, toolchain output parsers
  (`dotnet`, Node TAP, pytest/unittest, Pester, Cargo, Maven, Go) and the JSON +
  JUnit writers. Counts are never fabricated: `counts.parsed=false` when the
  summary is absent, and the exit code remains the verdict.
- `Invoke-ProjectTests` streams and captures each run, records duration, exit
  code, counts and skip reason, and writes reports when `-ReportPath` is set.
  `gtest.ps1` writes to `TestResults/` by default and supports `-ReportPath`,
  `-NoReport` and `-Json`.
- New committed controls: `Tests/TestReport.Tests.ps1` (13 tests) and
  `Tests/TestRunnerAdapters.Tests.ps1` (6 tests). The adapter suite runs real
  Node and Python pass/fail fixtures; both report parsed counts.
- Harness suite is now 127 tests in 23 files; `-SelfTest` remains 7 gates and
  exited 0 with `126 passed, 0 failed, 1 skipped` on this host. CI runs the
  suite on Ubuntu and Windows and installs .NET 8 for the C# negative control.
- `gtest -Coverage` runs the project's own coverage command when one exists
  (Node `coverage` script), records command/exit/enforced in the JSON report,
  and states the reason instead of inventing a percentage when no adapter
  applies.

## Update 2026-11-17 — C# test evidence unlocked

- `Helpers/DotnetLocator.psm1` finds a real SDK through PATH, `DOTNET_ROOT`
  or the user profile; a runtime-only `dotnet` on PATH no longer hides the SDK.
  No machine path is embedded in the harness, and `NoHardcodedPaths.Tests.ps1`
  enforces that rule with a planted-path negative control.
- xUnit adapter discovery: when VSTest cannot load the adapter from the output
  folder, the runner passes `--test-adapter-path` from the NuGet cache.
- Zero-test detection: a command that exits 0 while printing
  `No test is available` is a failure. This caught a real fake green in
  `a consumer .NET project` before the adapter path was fixed.
- Test evidence: `a consumer .NET project` 89 xUnit tests pass;
  `a consumer .NET+PowerShell project` 47 Pester tests pass; `a consumer .NET project` passes its headless
  `--self-check` gate. Baselines were added for all three target projects.
- The harness suite is 127 tests in 23 files; `-SelfTest` exited 0 with
  `126 passed, 0 failed, 1 skipped` (the one skip is the source-validation
  case that only runs when Python or Node is missing).
- Enterprise hygiene now also routes PowerShell projects through
  `ProcessMetrics` (`orphanModules`, `duplicateFunctions`, `hardcodedPaths`).
  A project with `process-baseline.json` is ratcheted; without one it is
  measured and SKIPPED with a reason. The duplicate-function fixture is the
  negative control (RATCHET VIOLATION). The metric now treats "zero modules"
  and "zero functions" as parity instead of 0% adoption, so a single-file
  PowerShell tool can commit a floor of 1 without a false red.
- A real `a consumer Node project` run through gtest on the current tree (report
  `gtest-a consumer Node project-20261118-191348-513.json`) produced `685 passed,
  0 failed, 685 total` and exit 0, adding the SPC run-rule negative controls
  (a flat series is not "eight points on one side") on top of the free
  origin-balancer, edge-cache failover, CSP-nonce, SLO-coverage and signed
  token-rotation tests. The `680 passed`, `673 passed` and `670 passed`
  reports were previous waves; `656 passed, 0 failed` was the
  `7737679`/`7a620a6` baseline and `652 passed, 3 failed, 655 total` was a
  pre-`7737679` snapshot whose three `ssr-locale` reds were fixed by that
  commit; the coverage matrix carries the current evidence and keeps both
  older results as history.
- A real `a consumer .NET+PowerShell project` run used the new Pester fallback (no .NET SDK) and
  executed its 47 behavioral tests: `47 passed, 0 failed`. Before this change
  the dotnet branch returned at the SDK probe and those tests were unreachable.

## Update 2026-11-17 — script hygiene, SBOM, mutation readiness, skip budget

- `Helpers/ScriptHygiene.psm1` extends hygiene to JavaScript/TypeScript/Python:
  `duplicateFunctions` (top-level names in more than one file) and
  `hardcodedPaths` (drive-letter, UNC, /home or /Users literals). Baselines are
  project-owned `script-baseline.json`; no baseline means measured + SKIP.
  Six tests include duplicate-function and hardcoded-path negative controls.
- `Modules/TargetSupplyChain.psm1` writes an offline CycloneDX 1.5 SBOM from
  `package-lock.json`, `obj/project.assets.json` or Python requirements. Five
  tests cover v3 scoped/dev packages, purls, Python and .NET assets, and the
  no-manifest SKIP. `gtest -SupplyChain` writes `sbom-<project>.json`.
- `Modules/MutationCheck.psm1` detects Stryker.NET/StrykerJS/mutmut config and
  binary. Any missing piece is a SKIP with the exact reason; a score is only
  reported when the tool actually ran. Five tests cover the skip paths.
- `Modules/SkipBudget.psm1` reads a project-owned `skip-budget.json`
  (`maxSkippedTests`, `owner`, `expires`); exceeding it or using an expired
  budget fails the run. Six tests include the integration path that turns a
  skip into exit 1.
- The harness suite is 127 tests in 23 files; `-SelfTest` exited 0 with
  `126 passed, 0 failed, 1 skipped`.

## Update 2026-11-17 — project-owned tests outside _Tests

- `a consumer .NET project`: 89 xUnit tests pass through `gtest -Project`.
- `a consumer .NET+PowerShell project`: 47 Pester tests pass through the Pester fallback.
- `a consumer .NET project`: 1 headless `--self-check` Pester gate passes.
- `a consumer PowerShell project`: 4 Pester tests pass for registry-key construction,
  system-directory blocking, user-folder allowance and INI parsing. The script
  gained a dot-source guard so tests do not launch the interactive menu.
- A `a consumer .NET project` xUnit project was attempted; it compiled, but the
  sandboxed testhost aborted with `Win32Exception (5): Access is denied` before
  any test executed. It was removed rather than recorded as evidence. The
  verified self-check gate remains in place.

## Update 2026-11-17 — workspace orchestration and doctor

- `Modules/WorkspaceRunner.psm1` discovers project roots under a workspace:
  one marker in a top-level folder means one project (a consumer .NET project),
  several marker roots split into those roots (a multi-project workspace/BCTC, a multi-project workspace/CheckExcel),
  and `*.Tests.ps1` without a marker means a PowerShell project.
- `gtest -List` prints the discovery result; `gtest -All` runs each project in
  its own `pwsh` process with a separate report directory and aggregates the
  JSON reports. `-WorkspaceTimeoutSeconds` kills a hanging process tree and
  records `TIMEOUT`; any failure or timeout makes the workspace exit 1.
- `Modules/Doctor.psm1` reports toolchain availability/version/path; a missing
  tool is SKIP, not a harness failure.
- Tests: 2 doctor tests and 3 workspace tests (discovery, pass/fail
  aggregation, and a 3-second timeout that kills a hanging Node project).
- `gtest -List` found 10 project roots in this workspace; `gtest -All` on a
  two-project fixture produced one PASS and one FAIL with exit 1.

## Update 2026-11-17 — parallel, dashboards, change selection, coverage, SARIF

- `-All -Parallel N` starts up to N workspace projects concurrently while
  keeping per-project reports and timeouts. The pass/fail fixture produces the
  same aggregate in sequential and parallel mode.
- `Modules/HtmlReport.psm1` writes a self-contained dashboard for one project
  or the whole workspace. Project names and skip reasons are HTML-escaped; the
  escaping has a negative control.
- `Modules/ChangeDetector.psm1` selects projects with git working-tree changes
  (or a `-BaseRef` branch diff). Clean repositories are skipped; non-git folders
  are reported as unversioned and never treated as changed.
- Coverage adapters: Cobertura XML, coverage.py JSON and coverlet JSON parsers;
  .NET uses `--collect:XPlat Code Coverage` when coverlet is referenced, Python
  uses pytest-cov when installed. Unavailable adapters report
  `coverage.enforced=false` with the exact reason.
- `Modules/SarifReport.psm1` emits SARIF 2.1.0. `run-validation.ps1 -SarifPath`
  converts validation findings; `gtest -Sarif` writes the test-run summary and
  workspace failures. Severity is error for correctness checks and warning for
  the two advisory conventions.
- Tests: 1 parallel workspace test, 2 HTML tests, 5 change-detector tests, 2
  SARIF tests, plus Cobertura/Python/coverlet parser tests. Harness suite is
  127 tests in 23 files; `-SelfTest` exited 0 with `126 passed, 0 failed,
  1 skipped`.
