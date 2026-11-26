# Test Coverage Matrix — `backup` workspace

Date: 2026-11-17
Scope: every folder under the workspace root, measured from the current tree.
This is an inventory, not a certification. A `RED` row means the project has
source code and either no tests or no enforced gate for them.

## Legend

- **Static**: source validation adapters that apply (`PS`, `C#`, `JS`, `TS`, `PY`, `Go`).
- **Tests**: committed test assets (Pester / xUnit / node:test / pytest).
- **Gate**: whether `_Tests` or the project's own CI turns a failure into a red run.
- **Status**: `GREEN` (tests + gate), `PARTIAL` (tests or static checks exist, gate missing), `RED` (no tests), `SKIP` (no supported source), `EXCLUDED` (build/runtime artifacts).

## Matrix

| Folder | Type | Tests | Static | Gate | Status | Next action (roadmap) |
|---|---|---|---|---|---|---|
| `_Tests` | PowerShell harness | 23 Pester files; 7 self-test gates; JSON/JUnit/HTML/SARIF | PS, C#, JS, TS, PY, Go | `gtest -SelfTest` + CI matrix + workspace mode | GREEN | `-List`, `-All -Parallel`, `-Changed`, timeout, dashboards, SARIF, hygiene, SBOM, mutation readiness, skip budget |
| `_Build` | PowerShell build tool | 132 Pester files; scope-isolated runner | PS | own CI + `Run-CoreTests.ps1 -Scope All -StrictSkips` | GREEN | P5 cross-contract tests |
| `_Sync` | PowerShell sync tool | 39 Pester files; own suite | PS | own CI + suite runner | GREEN | P5 cross-contract tests |
| `a multi-project workspace\BCTC` | C# `net8.0-windows` | none | C# | none | RED | P3 xUnit + baseline |
| `a multi-project workspace\CheckExcel` | C# `net10.0` | none | C# | none | RED | P3 xUnit + baseline |
| `a consumer .NET project` | C# `net48` | xUnit project, 89 tests pass | C# | `dotnet test` + xUnit adapter + baseline | GREEN | P3 coverlet + coverage floor |
| `a consumer C# project` | C# `net10.0` | none | C# | none | RED | P3 xUnit + baseline |
| `a consumer .NET+PowerShell project` | C# `net40;net8.0` + PS | Pester `Tests\a consumer .NET+PowerShell project.Tests.ps1` (47 tests pass) | C#, PS | `gtest` Pester + baseline | GREEN | P3 xUnit for net8 logic if needed |
| `a consumer .NET project` | C# `net10.0-windows` | headless `--self-check` smoke test (1 test) | C# | `gtest` Pester + baseline | GREEN | P3 expand self-check cases |
| `a consumer Node project` | Node ESM | `npm test` (`scripts/run-tests.mjs`), 685 tests pass; `coverage` script with 70/60/70 floors | JS, TS | `_Tests` runs the suite and supports `-Coverage` | GREEN | P3 run `-Coverage` in CI |
| `a VBA/VB6 consumer` | VBA/xlsm + PS/PY `deliver/` | `deliver\RunTests.ps1` | PS, PY | none | PARTIAL | P3 golden workbook + script tests |
| `File Copy Accelerator` | packaged Windows app (binary/vendor) | none | JS | none | SKIP | keep out of test scope; packaged artifact |
| `a consumer PowerShell project` | PowerShell | Pester `Tests\TrustedLocations.Tests.ps1` (4 tests pass) | PS | `gtest` Pester + static checks | GREEN | expand registry-write tests only with a disposable hive |
| `Flash Drive Capacity Tester` | binary/vendor | none | none | none | SKIP | explicit skip with owner/expiry |
| `USB Format Utility` | binary/vendor | none | none | none | SKIP | explicit skip with owner/expiry |
| `a secrets/vendor folder` | secrets/vendor | none | none | none | SKIP | keep out of test scope |
| `build-reports`, `logs` | artifacts | none | excluded | none | EXCLUDED | never test generated output |

## How to reproduce

```powershell
# Source inventory for any folder
Import-Module .\_Tests\Helpers\ValidationHelpers.psm1 -Force
Get-SourceInventory -ProjectRoot "<folder>" | Format-List

# Static validation for any folder
.\_Tests\run-validation.ps1 -ProjectRoot "<folder>"

# Test execution through the harness
.\_Tests\gtest.ps1 -Project "<folder>" -NonInteractive
```

## Exit criteria for a row to become GREEN

1. A committed test suite owned by the project, runnable offline.
2. `gtest -Project` (or the project's own CI) returns exit 0 and prints the real
   pass/fail counts, not a vacuous `6/6`.
3. Static validation covers every language present, with a negative-control
   test proving each checker can fail (`AGENTS.md` §10.2).
4. A measured coverage floor and hygiene baseline are committed; missing
   baselines for a declared language are a failure.
5. Every skip has a printed reason, an owner, and an expiry.

## Latest evidence (2026-11-17)

- `_Tests` self-test: `PASS (7 gates)`, suite `126 passed, 0 failed, 1 skipped`
  (the one skip is the source-validation case that only runs when Python or
  Node is missing; the C# negative control runs against the located SDK).
- `_Tests` native adapter controls: Node pass/fail and Python pass/fail through
  `Invoke-ProjectTests`; JSON reports show `counts.parsed=true`. Node
  `-Coverage` runs the fixture's `coverage` script and records
  `coverage.enforced=true`.
- PowerShell enterprise hygiene: 6 tests cover language detection, a clean
  project inside its `process-baseline.json`, a project with no modules or
  functions (0/0 is parity, not 0%), a Node project with a build script
  (routed to node, not PowerShell), a project with no baseline (measured,
  SKIP) and a duplicate function (RATCHET VIOLATION). The duplicate fixture is
  the negative control.
- Real `a consumer Node project` run through `gtest -Project` on the current tree
  (2026-11-17, report `gtest-a consumer Node project-20261117-185251-712.json`):
  `685 passed, 0 failed, 685 total`, exit 0 (gtest re-run after the SPC gate fix;
  report `gtest-a consumer Node project-20261118-191348-513.json`). The tree adds the
  SPC run-rule negative controls on top of the CSP nonce, real Cloudflare SLO,
  signed token rotation, edge cache/failover and free origin balancer;
  `npm test` reports 99 files, all green. The earlier `680 passed`,
  `673 passed` and `670 passed` reports are from previous waves. The earlier
  `656 passed, 0 failed` was the `7737679`/`7a620a6` baseline, and
  `652 passed, 3 failed, 655 total` was a pre-`7737679` snapshot whose three
  reds were exactly the defects that commit fixed (inline locale registry
  instead of the `/locale-registry.js` route, and the missing `zh-CN` metadata
  row). Both old counts are history, not the current verdict.
- Real `a consumer .NET+PowerShell project` run: the .NET SDK is absent, so the runner used the Pester
  fallback and executed `Tests/a consumer .NET+PowerShell project.Tests.ps1`: `47 passed, 0 failed`.
  This path used to be unreachable because the dotnet branch returned at the
  SDK probe.
- `a consumer .NET project`: 89 xUnit tests pass. The runner found a local
  .NET SDK through PATH/DOTNET_ROOT/user profile, passed the xUnit adapter path
  from the NuGet cache, and parsed `Passed: 89, Failed: 0, Total: 89`.
- `a consumer .NET+PowerShell project`: 47 Pester tests pass; C# source validation and the hygiene
  baseline (all four classes 100%) pass with the located SDK.
- `a consumer .NET project`: the headless `--self-check` runs as a Pester gate and
  passes; the hygiene baseline is 100% in all four classes.
- `a consumer .NET project` used to exit 0 with `No test is available` because
  VSTest could not load the adapter. The runner now treats that message as a
  failure and retries with the package adapter path; this is a negative control
  for "zero exit code is not a pass".
- The hardcoded-path guard scans executable lines for drive-letter workspace
  and user-profile paths; it has a planted-path negative control and found no
  violations in the harness. The local SDK is discovered, never embedded.

- Script hygiene: 6 tests cover clean JS, duplicate JS function, hardcoded
  drive path, duplicate Python function, no-baseline SKIP and language
  detection. The duplicate/hardcoded fixtures are negative controls.
- Target SBOM: 5 tests cover package-lock v3 (including scoped/dev packages),
  CycloneDX purls, requirements.txt, `project.assets.json` and the no-manifest
  SKIP. The CLI produced a 1-component SBOM for a fixture.
- Mutation readiness: 5 tests cover missing config, missing dotnet-stryker,
  missing StrykerJS binary, missing mutmut and a SKIP result with no invented
  score.
- Skip budget: 6 tests cover file parsing, exceeding the budget, an expired
  budget and the integration path that turns a skip into exit 1.

- Real `a consumer Node project` script hygiene: `duplicateFunctions` 65.82%
  (2299/3493), `hardcodedPaths` 81.22% (679/836), reported as measured-only
  SKIP because the project has no `script-baseline.json` yet.
- Real `a consumer Node project` SBOM: 128 components generated offline from
  `package-lock.json` (`sbom-a consumer Node project.json`, CycloneDX 1.5).
- Mutation readiness: no Stryker.NET/StrykerJS/mutmut on this host, so
  `-Mutation` prints the exact SKIP reason; no score is fabricated.
- Skip budget: implemented and tested, but no target currently commits
  `skip-budget.json`, so enforcement is opt-in by the project.

- `a consumer PowerShell project`: 4 Pester tests pass (registry key construction,
  system-directory blocking, user-folder allowance, INI parsing). The script
  gained a dot-source guard so tests do not launch the interactive menu.
- Target tests now live outside `_Tests`: `a consumer .NET project` owns 89
  xUnit tests, `a consumer .NET+PowerShell project` 47 Pester tests, `a consumer .NET project` 1 headless
  self-check, and `a consumer PowerShell project` 4 Pester tests.

- Workspace features: `gtest -List` discovered 10 project roots in `backup`
  (a multi-project workspace split into BCTC/CheckExcel, a consumer .NET project resolved through src/).
  `gtest -All` on a two-project fixture aggregated one pass and one failure
  with exit 1. A hanging Node project was killed by
  `-WorkspaceTimeoutSeconds 3` and reported `TIMEOUT`.
- `gtest -Doctor` reports PowerShell, Pester, .NET SDK (10.0.404 found through
  the locator), Node/npm, Python and git; missing go/cargo/maven/gradle/pytest
  are printed as SKIP.

- Parallel workspace: `-All -Parallel 2` on the pass/fail fixture produced the
  same aggregate (1 pass, 1 fail, exit 1) as sequential mode.
- Change detection: a clean git repository was skipped, a dirty repository ran;
  a non-git folder was reported as unversioned and never selected.
- HTML dashboard: self-contained `index.html`/`dashboard.html` with summary
  cards, per-project rows and HTML escaping for project names/reasons.
- SARIF: validation findings produce SARIF 2.1.0 results with rule ids,
  severity, file and line; `gtest -Sarif` writes the test-run summary.
- Coverage adapters: Cobertura XML, coverage.py JSON and coverlet JSON parsers
  are tested. .NET uses `--collect:XPlat Code Coverage` when the test project
  references coverlet; Python uses pytest-cov when installed and records the
  explicit reason when it is not.

## Known gaps (honest)

- No independent appraisal; this matrix is self-measured.
- Rust/Java static adapters are not implemented yet; they print explicit SKIP
  results. Script hygiene now covers JavaScript/TypeScript/Python, but its
  metrics are source-level and need a project-owned baseline to ratchet.
- Mutation testing is readiness-only on this host: no Stryker.NET, StrykerJS
  or mutmut is installed, so the gate cannot produce a score.
- The target SBOM is an offline inventory; it is not a vulnerability audit.
- `a multi-project workspace\BCTC`, `a multi-project workspace\CheckExcel` and `a consumer C# project` still have no test project;
  `a consumer Node project` still has three real `ssr-locale` failures.
