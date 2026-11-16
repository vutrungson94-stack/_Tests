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
dotnet, node, python, go, rust, java-maven, java-gradle, powershell, auto

## Notes
- The harness does not import sibling repositories; no sibling path is referenced in product code. The `locales` gate scans no sibling 7-locale catalogs (this repo intentionally does not carry them) and prints `no sibling catalogs to check`.
- Honest maturity record: [Docs/Maturity-Assessment.md](Docs/Maturity-Assessment.md) — **not certified**, not a SCAMPI result.