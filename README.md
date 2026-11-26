# gtest - Portable Test Runner

`_Tests/` is a standalone, portable test runner and harness. It can run tests for a target project and run its own self-test gates.

## Quick Start

```powershell
# Run the tests of a target project
.\_Tests\gtest.ps1 -Project "C:\path\to\project"

# Run the harness self-test
.\_Tests\gtest.ps1 -SelfTest

# Syntax check
.\_Tests\gtest.ps1 -SyntaxCheck

# Help
.\_Tests\gtest.ps1 -Help
```

## Running From a Parent Folder

```powershell
.\_Tests\gtest.ps1 -Project "C:\path\to\project" -NonInteractive
```

## Supported Test Types
dotnet, node, python, go, rust, java-maven, java-gradle, cpp-cmake, cpp-make, ruby, php, dart, swift, powershell, vb6, auto

## Source Validation
The validation runner takes a language inventory before it checks anything:

| Language | Check | Missing toolchain |
|---|---|---|
| PowerShell | approved verbs, braces, box-drawing, strict mode, exports, PS 5.1 syntax | not applicable |
| C# | Roslyn syntax diagnostics | `SKIP (Roslyn unavailable: ...)` |
| JavaScript | `node --check` | `SKIP (node is not installed)` |
| TypeScript | `tsc --noEmit` with the project `tsconfig.json` | `SKIP (tsc is not installed)` |
| Python | `ast.parse` | `SKIP (python is not installed)` |
| Go | `gofmt -e` | `SKIP (gofmt is not installed)` |
| Rust / Java / VB6 | adapter not implemented yet | explicit `SKIP` with reason |

A project with no supported sources prints `SKIP - no supported source files
found`; it never receives an empty `6/6`. A detected language inspected by zero
files is a failure (`SourceDiscovery`), not a pass. See `AGENTS.md` §10 for the
binding anti-fake-green rules.

## Test Reports
Every project run writes a normalized pair of reports:

```
TestResults/
  gtest-<project>-<timestamp>.json   # project, type, command, counts, skipReason, output tail
  gtest-<project>-<timestamp>.xml    # JUnit XML for CI dashboards
```

- `-ReportPath <dir>` writes somewhere else.
- `-NoReport` disables files.
- `-Json` prints one compact JSON result line for machine consumers.
- `-Coverage` runs the project's own coverage command when one exists: Node
  `coverage` script, .NET coverlet collector (Cobertura XML) and Python
  pytest-cov (XML). `coverage.enforced` is false unless a real command ran;
  line/branch rates and the artifact are recorded when available.

Counts come from the toolchain's own summary (`dotnet test`, Node TAP, pytest /
unittest, Pester, Cargo, Maven, Go verbose). When a summary cannot be parsed,
`counts.parsed` is `false` and the exit code remains the only verdict - the
writer never invents a pass.

## .NET SDK and xUnit
`dotnet` on PATH may be a runtime-only install. The harness locates an SDK
through PATH, `DOTNET_ROOT`, then `%USERPROFILE%\.dotnet` (or `$HOME/.dotnet`)
via `Helpers/DotnetLocator.psm1`; no machine path is embedded in the harness.
When VSTest fails to load the xUnit adapter from the output folder, the runner
passes `--test-adapter-path` from the NuGet cache. A command that exits 0 while
reporting `No test is available` is treated as a failure, never a pass.

## Script Hygiene (JS/TS/Python)
`gtest -Project` measures `duplicateFunctions` and `hardcodedPaths` for
`package.json`/`pyproject.toml` projects. A project-root `script-baseline.json`
(created with `New-ScriptBaseline`) turns the measurement into a ratchet;
without it the gate prints the classes and SKIPs.

## SBOM, Mutation and Skip Budget
- `-SupplyChain` writes an offline CycloneDX SBOM from lockfiles/manifests
  (`package-lock.json`, `obj/project.assets.json`, requirements).
- `-Mutation` runs Stryker.NET / StrykerJS / mutmut only when the config and
  binary exist; otherwise it prints the exact SKIP reason and no score.
- A project can commit `skip-budget.json` with `maxSkippedTests`, `owner` and
  `expires`; exceeding it or using an expired budget fails the run.

## Workspace Mode and Doctor
- `-List` discovers project roots under the workspace and prints name, type
  and path without executing anything.
- `-All` runs every discovered project in its own `pwsh` process, writes a
  report per project under `TestResults/workspace/<name>/`, and aggregates the
  results. `-Parallel N` starts up to N projects at once.
  `-WorkspaceTimeoutSeconds <n>` kills a hanging process tree and marks that
  project `TIMEOUT`.
- `-Changed` filters `-All` to projects with git working-tree changes;
  `-BaseRef <ref>` additionally checks `<ref>...HEAD`.
- `-HtmlReport` writes a self-contained dashboard (`dashboard.html` for one
  project, `index.html` for a workspace).
- `-Sarif` writes SARIF 2.1.0 for CI code scanning; validation findings can be
  exported directly with `run-validation.ps1 -SarifPath <file>`.
- `-Doctor` prints the toolchain matrix (PowerShell, Pester, .NET SDK, Node,
  Python, Go, Rust, Java, git) with version and path; missing tools are SKIP,
  not failures.
- `-Include`/`-Exclude` filter discovered project names; the default excludes
  `_Tests`, `build-reports` and `logs`.

## Notes
- The harness does not import sibling repositories; no sibling path is referenced in product code. The `locales` gate scans no sibling 7-locale catalogs (this repo intentionally does not carry them) and prints `no sibling catalogs to check`.
- Honest maturity record: [Docs/Maturity-Assessment.md](Docs/Maturity-Assessment.md) — **not certified**, not a SCAMPI result.
- Coverage matrix: [Docs/Test-Coverage-Matrix.md](Docs/Test-Coverage-Matrix.md).
<!-- cross-platform process metrics fix -->
