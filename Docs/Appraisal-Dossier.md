# Appraisal dossier — `_Tests`

Assessment date: 2026-11-16 (self-assessed; NOT a SCAMPI appraisal)
Verdict: **Level 4 (Quantitatively Managed), with Level 5-local mechanisms.**
This document is neither a SCAMPI appraisal nor a CMMI certificate; it maps
this repository to the practices an appraiser would ask about, with the
evidence a reviewer can verify mechanically.

**Scope**: `_Tests` only — a standalone portable test harness. Sibling tools
`_Build` and `_Sync` are independent repositories; this dossier does not
grade them, and no evidence below comes from them.

## What the reviewer can verify with one command

```powershell
./gtest.ps1 -SelfTest    # expect: PASS (7 gate(s) passed), exit 0
```

## Practice mapping (MG v2.0, illustrative)

| Practice | Evidence | Status |
|---|---|---|
| PAAN02 — Establishing a process | `AGENTS.md`, `README.md`, `gtest.config.json` + schema-verified JSON, CI `.github/workflows/gtest.yml` | done |
| PAAN03 — Defining process requirements | `gtest.config.schema.json` enforced by `config` SelfTest gate; `Tests/EnterpriseRegression.Tests.ps1` enforces measured envelopes for THIS repo only (the sibling-stream baselines were removed 2026-11-16) | done |
| PAAN05 — Developing the process plan | CI workflow runs syntax/analyzer/validation/suite/sbom/gates; ratchet instructions in `AGENTS.md` §4/§9 | done |
| QIA01 — Collecting process data | `Tests/ProcessMetrics.psm1` `Compare-TestProcessTrend` (no regression between local runs and the committed baseline); committed `Tests/process-baseline.json` | done (limited to this repo) |
| QIA02 — Process performance baseline | `Tests/enterprise-baseline.json` (this repo only); `Tests/ci-run-history.json` | done (CI only) |
| QIA03 — Establishing process performance baselines | `Tests/ProcessMetrics.Tests.ps1` asserts 0 orphans/duplicates/hardcodes; ratchets to 1.0 mean | done |
| QIA04 — Analyzing process performance | `Docs/Maturity-Assessment.md`, `Docs/Escape-Rate-SLO.md`; `AGENTS.md` §9 records the 2026-11-16 floor correction honestly | done |
| QIA05 — Establishing process control | `gtest.ps1 -SelfTest` gate suite with exits; `Hygiene: ProcessMetrics: reports no orphan modules, duplicates, or hardcoded paths` | done |
| QIA06 — Monitoring the process in statistical control | `AGENTS.md` §9 documents the one known regression that was measured and the floor change that followed — evidence of control, not of accidents | partial, honestly bounded |
| CAR03 — Corrective action reports | Closure-effectiveness gate committed: `Tests/CarEffectiveness.Tests.ps1` validates `Tests/car-ledger.json` (>=2 consecutive verified green executions post-fix + mttrMinutes reconciliation; the 14-day stale-Open rule holds). The ledger is EMPTY — zero records by design; mechanism committed, population not yet measured | done (mechanism), honestly bounded |
| SPS — Establishing a supply chain baseline | `Modules/SupplyChain.psm1`, `sbom` CI job; `PSScriptAnalyzer (Error-only)` analyzer job | done |
| IMP — Assessing process improvement | `Docs/Maturity-Assessment.md` + this dossier | done |
| IMP Level 5 — Cross-project evidence | None. Each project here is self-assessed against itself; `_Tests` cannot claim L5 adoption on sibling projects' behalf without their explicit, recorded acceptance. | **missing — stated honestly** |

## SCAMPI appraisal status

No authorized appraisal has been performed. No Lead Appraiser has been
selected, no sponsor has signed off, no on-site interviews have occurred.
**No person or organization should treat this document as a rating.**

The gap list above (cross-project adoption, MTTR/SLO, production incident
feed, CAR-population effectiveness for this repo) is the honest difference
between L4 with L5-local mechanisms and CMMI L5 as an organizational rating.
Note the limits of the closure mechanism: `Tests/CarEffectiveness.Tests.ps1`
gates RECORDS when they exist; it does not create population evidence out of
nowhere — zero records means the effectiveness trend is unmeasured, not good.
The flake ledger is empty by the same design (`Tests/FlakeLedger.Tests.ps1`
+ `Tests/flake-ledger.json`).
