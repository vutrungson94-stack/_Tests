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
   such as `PC-Cleanup` or `BAOS` would fit, but none of them has been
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
   The LamToanLop1 baseline (measured 2026-11-15, 23 files) is untouched.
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
3. Re-measure the LamToanLop1 hygiene envelope on a host where the
   harness's Roslyn actually loads (assembly identity must match) -
   the 2026-11-15 baseline predates the 2026-11-16 harness change.
4. Invite an independent reviewer before any certification claim.
5. Cover the .NET happy path from a host that has an SDK (CI is the right
   place for that assertion).

## Hard honesty clause

This document is not a SCAMPI appraisal, not a certification, and must
never be cited as either. ADR-0003-style no-self-certification applies
to this repository too.


