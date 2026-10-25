# ============================================================================
# _Tests - Portable Test Runner
# ============================================================================

# PathUtils lives in the _Build tool. The harness used to carry a vendored
# copy; the copy has been removed and the real module is imported here.
$toolPaths = Join-Path $PSScriptRoot 'ToolPaths.psm1'
if (Test-Path -LiteralPath $toolPaths) {
    Import-Module $toolPaths -Force -Global -DisableNameChecking -ErrorAction SilentlyContinue
    if (Get-Command Import-ToolModule -ErrorAction SilentlyContinue) {
        Import-ToolModule -Tool '_Build' -Module 'PathUtils.psm1' -Quiet
    }
}

# The typed run context was an orphan module: nothing imported it and the
# runner tracked its counters in loose variables. It is the run's state
# object, so it is wired in here.
$testContextPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'Core\TestContext.psm1'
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
                    if ($pkg.scripts -and $pkg.scripts.test) { & npm test 2>&1; $exitCode = $LASTEXITCODE }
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
              if (Get-Command Invoke-Pester -ErrorAction SilentlyContinue) {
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
