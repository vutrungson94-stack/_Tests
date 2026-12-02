# AGENTS.md — instructions for humans and AI assistants (`_Tests`)

`_Tests/` is the shared test harness of the L5 toolchain. It runs the tests of
almost any target project (dotnet, node, python, go, rust, java, powershell) AND its own
self-test gates. It is a **tool**, not an application — a defect here breaks every project
that verifies through it, so the rules below are as strict as `_Build/AGENTS.md`'s.
When this file and `README.md` disagree, this file wins.

Read this file before changing anything under this directory.

## 1. Scope discipline

- Fix only what was asked. No drive-by rewrites, no reformatting untouched code.
- One owner per concept — search before you write:
  - the gates live in `gtest.ps1`
  - enterprise C# hygiene metrics and the baseline ratchet live in `Helpers/EnterpriseHygiene.psm1`
  - PowerShell hygiene metrics live in `Helpers/ProcessMetrics.psm1`
  - JavaScript/TypeScript/Python hygiene live in `Helpers/ScriptHygiene.psm1`
  - target SBOM inventory lives in `Modules/TargetSupplyChain.psm1`
  - mutation readiness lives in `Modules/MutationCheck.psm1`
  - skip budgets live in `Modules/SkipBudget.psm1`
  - workspace discovery/aggregation lives in `Modules/WorkspaceRunner.psm1`
  - git change selection lives in `Modules/ChangeDetector.psm1`
  - environment diagnostics live in `Modules/Doctor.psm1`
  - HTML dashboard lives in `Modules/HtmlReport.psm1`
  - SARIF 2.1.0 output lives in `Modules/SarifReport.psm1`
  - source discovery and the PowerShell checks live in `Helpers/ValidationHelpers.psm1`
  - language-specific static adapters (C#/JS/TS/Python/Go) live in `Helpers/ValidationAdapters.psm1`
  - project-type detection and test execution live in `Modules/TestRunner.psm1`
  - .NET SDK discovery (PATH, DOTNET_ROOT, user profile) live in `Helpers/DotnetLocator.psm1`
  - normalized result schema, output parsers, JSON/JUnit writers live in `Modules/TestReport.psm1`
  - the interactive multi-language menu runner lives in `Tools/Tester.ps1`
  - locale catalogs live in `Locales/`
  - config defaults/keys live in `gtest.config.json` + `gtest.config.schema.json` — every
    key must be consumed; a key nothing reads is a finding.
- The `-SelfTest` output shape is a contract: gate names, the `[SELFTEST]` tag,
  `[SELFTEST] RESULT: PASS (N gate(s) passed)` and the process exit code are consumed by
  docs, CI and other repositories. Never rename a gate or reword the verdict line without
  updating every consumer.
- **Never weaken a gate, floor, ceiling or baseline to get green.** If a gate is provably
  wrong: revert, analyze, document the reason in this file first, then adjust the gate with
  a commit message explaining why it was wrong.
- No fake test projects or skipped validation just to "un-red" a run. Skipping with a printed
  reason (e.g. `Skipping dotnet test`) is a PASS by design.
- Cross-platform: Windows / Linux / macOS / WSL. `Join-Path` / `Split-Path`; no machine
  paths in code; UTF-8 for every read/write; shipped scripts that contain non-ASCII bytes
  must start with a UTF-8 BOM (PS 5.1 decodes a BOM-less UTF-8 file as ANSI — the fork in
  the encoding eats the closing `}`).
- Comments in English. User-facing verdicts keep the existing message style.

## 2. The mandatory loop

1. **Analyse** — read the touched module and the failing log; write down which gates were
   red BEFORE your change (baseline).
2. **Design** — smallest safe change; reuse the single owner.
3. **Implement** — gates go green by fixing causes, never by editing numbers.
4. **Verify**, in order:
   ```powershell
   pwsh -NoProfile -NonInteractive -ExecutionPolicy Bypass -File ./gtest.ps1 -SelfTest
   pwsh -NoProfile -NonInteractive -ExecutionPolicy Bypass -File ./gtest.ps1 -Project "<project>" -NonInteractive
   ```
   - `-SelfTest` must exit 0 before anything else.
   - `-Project` for a compliant C# project prints `Summary: 6/6 passed, 0 failed`,
     `=== Exit code: 0 ===` and `[GTEST] enterprise hygiene: OK (within measured envelope)`.
   - **Do NOT run `gtest -Project .` against `_Build`.** Its suite is scope-isolated on
     purpose; one shared Pester session leaks module state and produces ~16 false failures.
     Use `<consumer>/_Build/Tests/Run-CoreTests.ps1 -Scope All -StrictSkips`.
5. **Consumer check** — after changing this harness, re-run `gtest -Project` for **every**
   known consumer (a consumer PowerShell project today) and re-sync it. The harness change is only "done"
   when all consumers still pass.
6. **Sync**:
   ```powershell
   pwsh -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "..\_Sync\gsync.ps1" -Project . -Yes -NonInteractive
   ```
   then verify with `git log --oneline -3` against the remote.

## 3. The gates

`-SelfTest` (exit 0 only when all 7 pass):

1. `parse` — every shipped file parses
2. `config` — `gtest.config.json` is valid + matches the schema; every key consumed
3. `imports` — harness modules import cleanly
4. `hygiene` — module hygiene metrics at parity
5. `locales` — tool catalogs at parity (no sibling catalogs → skip gate)
6. `validation` — source validation actually validates real sources: it takes a
   language inventory, runs only the adapters for languages that exist, fails
   when a detected language is inspected by zero files, and prints `SKIP` for a
   language whose toolchain is absent.
7. `suite` — the harness Pester suite (`Tests/*.Tests.ps1`) passes

`-Project <path>` additionally runs (and is what target projects use):
- project-type detection (dotnet / node / python / go / rust / java-maven / java-gradle / powershell / auto)
- `dotnet test` when a real `*.Tests.csproj` exists (name ending in `Tests.csproj`
  or referencing `Microsoft.NET.Test.Sdk`); a product named `*Tester.csproj` is
  not a test project. When the .NET SDK is absent, the project's Pester tests
  still run as a fallback. The runner finds a user-local SDK when PATH points
  at a runtime-only install, passes the xUnit adapter path when VSTest fails to
  load it, and treats "No test is available" with exit 0 as a failure.
- the project's Pester suite, if any, through the same session
- a normalized result report (JSON + JUnit XML) in `TestResults/`; counts are
  written as measured and `CountsParsed=false` when the toolchain output has no
  recognizable summary - counts are never invented
- `-Coverage` runs the project's own coverage command when it has one:
  Node `coverage` script, .NET `coverlet.collector` (Cobertura XML) and
  Python pytest-cov (XML). `coverage.command`, `coverage.exitCode`,
  `coverage.enforced`, line/branch rates and artifact are recorded; when an
  adapter is unavailable the report says `coverage.enforced=false` with the
  reason instead of inventing a percentage
- `-SupplyChain` writes an offline CycloneDX SBOM from the target's
  `package-lock.json`, `obj/project.assets.json` or Python requirements;
  no network audit is implied
- `-Mutation` runs Stryker.NET / StrykerJS / mutmut when the project config and
  binary are both present; otherwise it prints the exact SKIP reason and never
  invents a mutation score
- a project may commit `skip-budget.json` (`maxSkippedTests`, `owner`,
  `expires`); the runner fails when the skip count exceeds it or the budget
  has expired. No file means no enforcement, but the skip reason is reported
- `-List` discovers project roots under a workspace and prints name/type/path
  without running anything
- `-All` runs each discovered project in its own `pwsh` process with its own
  report directory, aggregates the JSON reports, and exits 1 when any project
  fails or times out. `-WorkspaceTimeoutSeconds` kills a hanging process tree;
  `-Parallel N` starts up to N projects at once
- `-Changed` filters `-All` to projects whose git worktree (or `-BaseRef`
  branch diff) has changes; projects without `.git` are unversioned and never
  treated as changed
- `-HtmlReport` writes a self-contained dashboard (`dashboard.html` for one
  project, `index.html` for `-All`)
- `-Sarif` writes SARIF 2.1.0 (`gtest.sarif` or workspace `index.sarif`) for
  CI code-scanning annotations
- `-Doctor` prints toolchain availability/version/path; it never changes files
  and never fails on a missing tool
- the **enterprise hygiene ratchet** for C# targets (see §4)

`-SyntaxCheck`, `-ValidateSyntax` and `-Help` are individual slices of the same logic.

## 4. Enterprise hygiene gate (C# Roslyn + PowerShell process metrics)

Owner: `Helpers/EnterpriseHygiene.psm1` — exports `Get-EnterpriseProjectLanguage`,
`Get-EnterpriseCSharpMetrics`, `Test-EnterpriseCSharpSyntax`, `New-EnterpriseBaseline`,
`Invoke-EnterpriseProjectGate`. PowerShell metrics live in `Helpers/ProcessMetrics.psm1`.

Ratchet model:

- Measurement runs **live against the current tree**, never against old reports.
- Committed baselines live in `Tests/enterprise-baselines/<ProjectFolderName>.json`, keyed
  by the **folder name only** (never a machine path). Per class of finding, the envelope =
  an adoption FLOOR (rounded DOWN) and a ceiling = the current offender count.
- The tool's **own** envelope lives in `Tests/enterprise-baseline.json`
  (`EnterpriseRegression.Tests.ps1` suite). This file measures the harness
  only — sibling tools are consumed as external processes and never
  baselined from inside this repository. Sibling baselines that briefly
  lived here were removed on 2026-11-16 per the independence rule.
- **Never raise a floor to make a run green.** Raise a floor only when measured findings
  have shrunk — that is the ratchet's direction. Record the measurement in the commit.
- A missing committed baseline for a declared-C# project is a **FAILURE**: the envelope must
  be measured before it can be enforced. Measure a new C# project with:
  ```powershell
  Import-Module ./Helpers/EnterpriseHygiene.psm1 -Force
  New-EnterpriseBaseline -ProjectRoot "<project path>"
  ```
  and commit `Tests/enterprise-baselines/<name>.json` in the same change.
- PowerShell projects are measured with `Get-TestProcessMetrics` (orphan modules,
  duplicate function names, hardcoded path separators). Their
  `process-baseline.json` lives at the **project root**. Without one the gate
  reports SKIP with the measured classes; with one the same floor/ceiling
  ratchet applies. Never invent a percentage when the baseline is absent.
- JavaScript/TypeScript/Python projects are measured by `ScriptHygiene.psm1`
  (`duplicateFunctions`, `hardcodedPaths`) against a project-root
  `script-baseline.json`. The scan is source-level and explained in the report;
  it does not replace the language's linter. No baseline means measured + SKIP.
- Unsupported language, missing Roslyn / missing .NET SDK → **SKIPPED** with a printed
  reason. Never a false red.
- C# analysis loads the local .NET SDK Roslyn through `Add-Type`; the SDK is
  resolved by `Helpers/DotnetLocator.psm1` (PATH, `DOTNET_ROOT`, then the
  per-user `.dotnet` folder), so a runtime-only PATH install does not hide a
  working SDK. Duplicate-method groups
  exclude interface implementations, overrides and static scaffolds (false-positive class);
  similarity is exact-code, not name-only.
- Hung gate? Inspect `RoslynAsm` assembly loading first (net10 SDK path changes under
  `C:\Program Files\dotnet\sdk\`) — do not "fix" by skipping.

## 5. Pester 5 rules (harness suite)

- All `Tests/*.Tests.ps1` run in **ONE session** — state leaks between files. Design
  stateful suites around file-level `BeforeAll`; keep discovery and execution strictly
  separated.
- Data-driven tests: `-ForEach $specs`; its names expand via `<_.Field>` over
  `PSCustomObject`. A bare `<_>` over a hashtable prints empty, and `$()` inside a test
  name expands at discovery time only — prefer `<_.Field>`.
- Skip flags must be computed at **script scope** (before any `Describe`) and bound through
  `-Skip` at discovery.
- `return ,@($x)` is not empty-safe (becomes a 1-element array). Do
  `$r = @($x); if ($r.Count -eq 0) { return @() }; return ,$r`.
- `Write-SubLog` is named-parameter only (`-Label -Value -Color`) — positional binding throws.
- Enterprise tests pass test data through `BeforeAll`, never recompute inside `It`s.

### Adding a new test file (checklist)

All `Tests/*.Tests.ps1` share ONE Pester session (state leaks between files), and
`run-suite.ps1` isolates per *tool folder*, not per file. When you add a test file:

1. **No cross-file state assumptions.** Do not rely on a module/alias another file
   imported. Import what you need in your own file-level `BeforeAll`.
2. **Discovery vs execution split.** Compute any `-Skip` flag at script scope
   (before the first `Describe`) and bind it through `-Skip` at discovery; never
   branch inside an `It` on environment state.
3. **Unique names.** Prefix fixtures/functions with the file's concern (e.g.
   `New-CoverageFixture`) so a same-named helper in another file cannot collide in
   the shared global namespace.
4. **Negative control.** Every new gate needs a planted-violation test that makes it
   red for the exact defect it claims to catch (§10.2). Positive-only tests are
   documentation, not evidence.
5. **Cleanup.** Remove temp roots in `AfterAll` so a leaked temp dir cannot affect the
   next file in the same session.

## 6. Output contract (do not change without updating every consumer)

- `[SELFTEST] parse|config|imports|hygiene|locales|validation|suite: OK` …
- `[SELFTEST] RESULT: PASS (7 gate(s) passed)` — exit 0.
- Projects: `Summary: 6/6 passed, 0 failed`, `=== Exit code: 0 ===`,
  `[GTEST] enterprise hygiene: OK (within measured envelope)`.
- Test reports: every project run writes `gtest-<project>-<timestamp>.json` and
  `.xml` under `TestResults/` (default) and prints
  `[GTEST] report: <json path>`.   `-ReportPath <dir>` moves the files,
  `-NoReport` disables them, `-Json` prints one compact JSON line for
  machines. A run whose console output had no recognizable summary has
  `counts.parsed=false`; its only verdict is the exit code. A skipped run has
  a non-empty `skipReason` and no fabricated counts. When `-Coverage` is set,
  `coverage.enforced` is true only when a real project coverage command ran;
  otherwise the report carries the reason it did not run.
- Supply chain: `[GTEST] sbom: <path> (N component(s))` on success;
  `[GTEST] sbom: SKIP (<reason>)` when no manifest, unsupported language or
  `-NoReport`. Mutation: `[GTEST] mutation: <score> (<reason>)` when a tool ran;
  `[GTEST] mutation: SKIP (<reason>)` when config/binary is absent. A skip is
  not a pass and is excluded from the pass total.
- Workspace: `Workspace summary: X passed, Y failed/timeout, Z skipped` and
  exit 1 when Y > 0. Doctor: `[v] <tool>: <version> (<path>)` or
  `[ ] <tool>: SKIP (<reason>)`; a missing tool is not a harness failure.
- HTML: `[GTEST] html: <path>` after a run; `-NoReport` makes it SKIP.
  SARIF: `[GTEST] sarif: <path>`; validation SARIF is produced by
  `run-validation.ps1 -SarifPath <file>` with tool name
  `gtest-source-validation`.
- Source validation: a project with no supported sources prints
  `Result  : SKIP - no supported source files found (nothing was validated)`
  and exits 0; it never prints `Summary: 6/6`. A skipped language prints
  `[~] <Check>: SKIP (<reason>)` and is excluded from the pass total. A
  language whose inventory count is non-zero but whose checker scanned zero
  files fails with a `SourceDiscovery` finding. When a detected language was
  not checked because its toolchain is missing, the report prints
  `Verdict : INCOMPLETE - not checked: <languages>`; the exit code stays 0
  (honest skip) but the run is never described as fully passed.
- Sibling-dependent gates print `SKIP: <reason>` when a sibling tool is absent — never fail.

## 7. Git and sync

- gsync stages every change in the tree (per repository convention); secrets, certificates and
  oversized files are blocked by `gsync.config.json`. Never bypass those lists to push;
  if they trip on something legitimate, ask before touching them.
- Report gate output verbatim; a gate that cannot pass is reported, not hidden.
- `_Build/AGENTS.md` and `_Sync/AGENTS.md` are the sibling contracts — when a decision here
  reverses or duplicates one of them, update the sibling file in the same change (or record
  the decision there).
- After push: `git log --oneline -3` against the remote.

## 8. Definition of done

- `-SelfTest` prints `PASS` and exits 0 (paste the output).
- `-Project` for every affected consumer prints `Summary: 6/6 passed` and exit 0 (paste the output).
- A project run writes both report files; the JSON has `counts.parsed=true`
  for the toolchains whose summary is supported, and `skipReason` for a skip.
- Every new or changed gate has a negative control that proves it can fail
  (§10.2); paste the red output too.
- Diff is the smallest one that fixes the problem; comments in English; no new TODO without a
  tracking reference; commit message explains **why**, not only what.
- If a consumer verifies through a different code path because of this change, the consumer's
  workflow file was updated in the same change.
- Reports may be in Vietnamese; this file, comments and test names are in English.

## 9. Recorded gate corrections

Only floors/gates that are provably wrong are ever adjusted — and never
to get a run green. Every entry below states the measured evidence.

- **2026-11-16 — `_Sync.duplicateFunctions` floor 0.996 → 0.9959.** The
  committed envelope violated this file's own rule that the baseline
  stores adoption FLOORS ROUNDED DOWN: `248/249 = 0.995984` was printed
  as "99.6%" and the floor was written as `0.996`, above its own measured
  minimum, so the gate went red without a single finding growing. On
  2026-11-16 four dead functions (`Initialize-Alerting`, `Send-Alert`,
  `Test-Alerting`, `Clear-Alerting`) were removed from `_Sync`, which
  shrank the function pool from 250 to 249; the intentional plugin-contract
  boilerplate (`Get-PluginInfo` in the four Plugins/*.psm1/.ps1 scaffold
  files) kept `maxOffenders = 1`. Findings did not grow; the denominator
  moved. Correct envelope = `Floor(248/249 * 10000)/10000 = 0.9959`,
  ceiling 1 unchanged, measured on the tree at the time of the edit.

## 10. Anti-fake-green rules (binding)

A green verdict is a claim about evidence. These rules make a green verdict
falsifiable; violating one is a defect, even when the build is "green".

1. **No vacuous pass.** A check that inspects zero files must return `SKIP`
   with a printed reason, never `PASS`. A language present in the inventory
   but inspected by zero files is a **failure** (`SourceDiscovery`).
2. **Every gate needs a negative control.** A gate is not done until a
   committed test (or a runtime fixture) makes it red for the exact defect it
   claims to catch. Positive-only tests are documentation, not evidence.
3. **Skips are not passes.** A skipped check is excluded from the pass total,
   prints its reason, and carries an owner and an expiry in its tracking
   reference. There is a skip budget; it may not grow silently.
4. **Never weaken a gate, floor, ceiling, or baseline to go green.** If the
   threshold is provably wrong, revert, document the measurement in §9, then
   change it in a separate commit that explains why it was wrong.
5. **Measure the current tree.** Baselines, coverage, and hygiene are computed
   from live sources during the run. Replaying an old report as evidence is a
   fake green.
6. **Generated tests are not evidence until reviewed.** `Tools/MkTest.ps1`
   output is a scaffold; it must be read, corrected, and committed with
   assertions that can fail. Generator output counted as coverage is a fake
   green.
7. **Exit code is the verdict.** Correctness gates may not be downgraded to
   warnings. Advisory output exists only for the two declared conventions
   (`ApprovedVerbs`, `StrictMode`); adding a new advisory category requires a
   change to this file.
8. **No test-only bypasses in product code.** A branch that skips work when
   `$env:CI`, a test path, or a special flag is set is a fake green unless the
   skip is the documented production behaviour and is tested as such.
9. **No machine paths, credentials, or live services in fixtures.** Tests must
   run on a clean checkout, offline, and on both Linux and Windows CI.
10. **Report contradictions.** If two gates disagree (e.g., hygiene says zero
    findings while the suite checks the same file), the run is not green until
    the contradiction is explained. Silence is not a resolution.
11. **A skip due to a missing toolchain must name the tool.** `SKIP (no .NET
    SDK)`, not `SKIP (environment)`. The reader must be able to reproduce the
    condition.
12. **Self-test output is a contract.** Changing a gate name, the verdict
    line, or the exit code requires updating every consumer in the same
    change; a silently changed contract is indistinguishable from a broken
    gate.
13. **Zero tests is not a pass.** A test command that exits 0 while reporting
    `No test is available`, `No tests found` or `no tests ran` is a failure.
    The runner must detect the message and flip the verdict; a green exit code
    with no executed tests is the same fake green as a vacuous source check.
14. **No machine-specific paths or environment assumptions in code.** A local
    SDK may be used to run tests, but it must be discovered through PATH,
    `DOTNET_ROOT`, the user profile, or another documented generic mechanism.
    `Tests/NoHardcodedPaths.Tests.ps1` scans executable lines and fails on
    drive-letter workspace paths; comments that explain a layout are allowed.
