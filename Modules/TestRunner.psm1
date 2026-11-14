# ============================================================================
# _Tests - Portable Test Runner
# ============================================================================

# The typed run context was an orphan module: nothing imported it and the
# runner tracked its counters in loose variables. It is the run's state
# object, so it is wired in here.
$testContextPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'Core/TestContext.psm1'
if (Test-Path -LiteralPath $testContextPath) {
    Import-Module $testContextPath -Force -Global -DisableNameChecking -ErrorAction SilentlyContinue
}

function Get-ProjectTestType {
    [CmdletBinding()]
    param([string]$ProjectDir)

Set-StrictMode -Version 1.0
    if (-not $ProjectDir) { $ProjectDir = (Get-Location).Path }
    if (Test-Path (Join-Path $ProjectDir '*.csproj')) { return 'dotnet' }
    if (Test-Path (Join-Path $ProjectDir '*.sln')) { return 'dotnet' }
    if (Test-Path (Join-Path $ProjectDir 'package.json')) { return 'node' }
    if (Test-Path (Join-Path $ProjectDir 'pyproject.toml')) { return 'python' }
    if (Test-Path (Join-Path $ProjectDir 'setup.py')) { return 'python' }
    if (Test-Path (Join-Path $ProjectDir 'go.mod')) { return 'go' }
    if (Test-Path (Join-Path $ProjectDir 'Cargo.toml')) { return 'rust' }
    if (Test-Path (Join-Path $ProjectDir 'pom.xml')) { return 'java-maven' }
    if (Test-Path (Join-Path $ProjectDir 'build.gradle')) { return 'java-gradle' }
    if (Test-Path (Join-Path $ProjectDir '*.ps1')) { return 'powershell' }
    return 'unknown'
}

function Invoke-ProjectTests {
    [CmdletBinding()]
    param(
        [string]$ProjectDir = '',
        [string]$Type = '',
        [switch]$NonInteractive
    )
    if ([string]::IsNullOrWhiteSpace($ProjectDir)) { $ProjectDir = (Get-Location).Path }
    $ProjectDir = [System.IO.Path]::GetFullPath($ProjectDir)
    if (-not $Type) { $Type = Get-ProjectTestType -ProjectDir $ProjectDir }
    Write-Host "=== _Tests ==="
    Write-Host "Project: $ProjectDir"
    Write-Host "Type: $Type"
    $exitCode = 0
    switch ($Type) {
        'dotnet' {
            Push-Location $ProjectDir
            try {
                $testProjects = Get-ChildItem -Path $ProjectDir -Recurse -Filter '*.csproj' -ErrorAction SilentlyContinue | Where-Object { $_.Name -match 'Test' }
                if (-not $testProjects) {
                    Write-Host "No test project found (*.Tests.csproj). Skipping dotnet test."
                    $exitCode = 0
                } else {
                    & dotnet test 2>&1; $exitCode = $LASTEXITCODE
                }
            } finally { Pop-Location }
        }
        'node' {
            Push-Location $ProjectDir
            try {
                if (Test-Path (Join-Path $ProjectDir 'package.json')) {
                    $pkg = Get-Content (Join-Path $ProjectDir 'package.json') -Raw | ConvertFrom-Json
                    if ($pkg.scripts -and $pkg.scripts.test) {
                        # Run the test runner directly via node to avoid npm's
                        # exit-code wrapping on Windows, which can report a
                        # non-zero code even when every test passes.
                        & node scripts/run-tests.mjs 2>&1
                        $exitCode = $LASTEXITCODE
                    }
                    else { Write-Host "No test script in package.json"; $exitCode = 0 }
                }
            } finally { Pop-Location }
        }
        'python' {
            Push-Location $ProjectDir
            try { & python -m pytest 2>&1; $exitCode = $LASTEXITCODE } finally { Pop-Location }
        }
        'go' {
            Push-Location $ProjectDir
            try { & go test ./... 2>&1; $exitCode = $LASTEXITCODE } finally { Pop-Location }
        }
        'rust' {
            Push-Location $ProjectDir
            try { & cargo test 2>&1; $exitCode = $LASTEXITCODE } finally { Pop-Location }
        }
        'java-maven' {
            Push-Location $ProjectDir
            try { & mvn test 2>&1; $exitCode = $LASTEXITCODE } finally { Pop-Location }
        }
        'java-gradle' {
            Push-Location $ProjectDir
            try { & gradle test 2>&1; $exitCode = $LASTEXITCODE } finally { Pop-Location }
        }
          'powershell' {
            # A PROJECT THAT SHIPS ITS OWN RUNNER owns its test execution: it
            # knows how its scopes are isolated and which gates it enforces
            # (skip budget, coverage floor, ...). Running every *.Tests.ps1 in
            # ONE Pester session is only correct for a FLAT project. For a
            # scope-isolated project it produced false failures - module-global
            # state leaking from one file into the next - and the harness had no
            # way to know that, because it never asked the project.
            #
            # The project runner is therefore detected and DELEGATED to, and its
            # exit code is the verdict. The harness adds no arguments: the
            # project owns its own gates.
            $projectRunner = $null
            foreach ($candidate in @('Tests/Run-CoreTests.ps1', 'Tests/Run-Tests.ps1', 'run-tests.ps1', 'Tests/Run-Tests.psm1')) {
                $probe = Join-Path $ProjectDir $candidate
                if (Test-Path -LiteralPath $probe -PathType Leaf) { $projectRunner = $probe; break }
            }
            if ($projectRunner) {
                Write-Host ("Project runner detected: {0}" -f $projectRunner)
                Write-Host 'Delegating the run to it - the project owns its scopes and its gates.'
                $psExe = if ($PSVersionTable.PSEdition -eq 'Core') { 'pwsh' } else { 'powershell' }
                & $psExe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $projectRunner 2>&1 | Out-Host
                $exitCode = [int]$LASTEXITCODE
            } elseif (Get-Command Invoke-Pester -ErrorAction SilentlyContinue) {
                  $tests = Get-ChildItem -Path $ProjectDir -Recurse -Filter '*.Tests.ps1' -ErrorAction SilentlyContinue
                  if ($tests) {
                      # The exit code used to be forced to 0, so a Pester run
                      # with failing tests still reported success and every
                      # CI job that called this runner passed unconditionally.
                      # The real verdict now comes from Pester itself.
                      $result = Invoke-Pester -Path $tests.FullName -Output Minimal -PassThru
                      $exitCode = 0
                      if ($result.FailedCount -gt 0) { $exitCode = 1 }
                      if (Get-Command New-TestContext -ErrorAction SilentlyContinue) {
                          $ctx = New-TestContext -ScriptRoot $ProjectDir
                          foreach ($t in @($result.Tests)) { $ctx.RecordResult($t.Result -eq 'Passed', $t.Name) }
                          $ctx.SkippedCount = $result.SkippedCount
                      }
                      if ($result.FailedCount -gt 0) {
                          Write-Host ("FAILED: " + $result.FailedCount + " of " + $result.TotalCount + " test(s) failed") -ForegroundColor Red
                          foreach ($f in @($result.Failed)) { Write-Host ("  - " + $f.ExpandedPath) -ForegroundColor Red }
                      }
                  } else { Write-Host "No *.Tests.ps1 found"; $exitCode = 0 }
              } else { Write-Host "Pester not available"; $exitCode = 1 }
          }
        default {
            Write-Host "Unknown project type: $Type"
            $exitCode = 1
        }
    }
    Write-Host "=== Exit code: $exitCode ==="
    return $exitCode
}

function Start-GTest {
    [CmdletBinding()]
    param(
        [string]$Project = '',
        [string]$Type = '',
        [switch]$NonInteractive
    )
    $exitCode = 0
    try {
        $proj = $Project
        if ([string]::IsNullOrWhiteSpace($proj)) { $proj = (Get-Location).Path }
        $exitCode = Invoke-ProjectTests -ProjectDir $proj -Type $Type -NonInteractive:$NonInteractive
    } catch {
        Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red
        $exitCode = 1
    }
    return $exitCode
}

Export-ModuleMember -Function @('Get-ProjectTestType','Invoke-ProjectTests','Start-GTest')
