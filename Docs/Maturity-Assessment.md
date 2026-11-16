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
| Verification & validation | **L4** | 26 harness Pester tests, flat single session, Pester 5.7.1, CI on ubuntu-24.04; GitHub run green on `main` |
| Supply chain | **L4** | SBOM policy gate (CycloneDX), `Modules/SupplyChain.psm1` |
| Hygiene (orphan/duplicate/hardcoded-path) | **L5-local** | `Helpers/EnterpriseHygiene.psm1` + `Tests/ProcessMetrics.Tests.ps1` + `Tests/EnterpriseRegression.Tests.ps1`; measured 100% for this repo |
| i18n | **not applicable by scope** | tiny 7-locale catalog (3 keys, wired, parity); user-prose burden is low by design |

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

## What is missing for a full L5 rating

1. **No independent appraisal.** This verdict was reached by the author.
2. **No escape-rate / MTTR SLO.** There is no production incident feed;
   inventing a target would be an aspiration, not an SLO.
3. **No cross-project evidence.** The envelope covers this repo plus its
   sibling streams as _measurements_; orchestration of a second full
   project on the same process, with trending, is not evidenced.
4. **No CAR closure-effectiveness audit.** Failing tests open CARs locally;
   no committed ledger proves closure effectiveness, and the flake ledger
   has no entries at all.
5. **No live consumer re-verification on this machine.** The harness contract
   says consumers must be re-run after harness changes; none was available
   in this workspace, so that check was not performed — stated here, not
   implied.
6. **Committed runtime/generated artifacts were removed in this pass.**
   `distributed-report/` (a 2026-10-19 demo report) was tracked in git;
   it is now untracked and gitignored. `app.log` (external tool log with
   machine paths) is not and never was tracked.

## Prioritised remediation

1. Route incidents/support tickets here to make an escape-rate/MTTR
   objective measurable, then set it.
2. Add a CAR closure-effectiveness ledger with the same falsifiability
   pattern used elsewhere in this tree, starting from real failures.
3. Add a flake ledger (small, falsifiable) even if empty — zero entries
   is not proof, but a missing mechanism is worse.
4. Invite an independent reviewer before any certification claim.

## Hard honesty clause

This document is not a SCAMPI appraisal, not a certification, and must
never be cited as either. ADR-0003-style no-self-certification applies
to this repository too.
