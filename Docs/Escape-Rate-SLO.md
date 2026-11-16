# Escape-rate / change-failure SLO memo — `_Tests`

Date: 2026-11-16
ADR-0003 applies: this repository does not self-certify L5.

## What this is, and what it is NOT

This memo records the *only* escape-adjacent signal this repository can
honestly produce today from its own CI pipeline, and states plainly what it
cannot produce.

**Produced here (committed, reproducible, gated):**
`Tests/ci-run-history.json` — 90 days of runs of the primary `_Tests CI`
workflow. Result and rate:

```
_Tests CI, last 90d (history snapshot generated 2026-11-16):
  runs in window: 62
  success 24, failure 38, cancelled 0
  change-failure rate (success+failure denominator): 61.29%
  (failure here means THIS CI pipeline went red; not user-visible defects)
```

**NOT produced here (not enough real production data):**

- no production deployment / release feed exists for `_Tests`; an
  "escape rate" is by definition a defect that reached production. There is
  no such production to escape into, so any escape-rate value fabricated
  here would be fiction.
- MTTR is defined by durations of actual incidents. There are no recorded
  production incidents, so MTTR cannot be honestly estimated.
- no SLO target (escape-rate < X%, MTTR < Y minutes) is set. Setting one
  without data would be an aspiration, not an SLO.

## What an escape-rate measurement WOULD require

1. A production deployment feed (releases of this tool) and a way to know
   which builds reached production.
2. An incident feed with severity, timestamps and root cause
   (`openedAt`, `resolvedAt`, `escaped`, `mttrMinutes`).
3. A gate comparing that feed against an escape-rate target derived from the
   project objective — the same pattern as `Tests/IncidentLedger.Tests.ps1`
   in the sibling tool, which validates the schema but deliberately sets no
   target until real incidents exist.
4. Third-party review of the definition and the data.

## What the CI history signal DOES tell a reviewer

- that the pipeline fails and that the failure is visible (not hidden by
  green-washing): 38 of 62 recent main-workflow runs were red, 0 cancelled.
- that every recent red run was a push to `main` during remediation or
  development, not an undetected regression in a released build.
- that the repository has no production incident feed wired anywhere.

## The honest label

Use this document's figures as "current CI change-failure rate" and nothing
else. Do not quote an escape rate, an MTTR, an availability number, or any
production SLI/SLO from this repository. Those numbers do not exist yet.
ADR-0003 stands; an SCAMPI appraisal does not self-derive from this file.
