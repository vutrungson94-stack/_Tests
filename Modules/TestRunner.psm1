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

$script:SkipRe = '(^|[\\/])(node_modules|\.git|deps|third-party|vendor|packages|bin|obj|dist|publish-output|build-output|\.vs|\.idea|\.vscode|\.gbuildbot|\.gbuildcache|build-reports)([\\/]|$)'

function Test-HasToolchainMarker {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string[]]$Name
    )
    $hit = Get-ChildItem -LiteralPath $Root -Recurse -Depth 5 -File -Include $Name -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -notmatch $script:SkipRe } |
        Select-Object -First 1
    return ($null -ne $hit)
}

function Get-ProjectTestType {
    [CmdletBinding()]
    param([string]$ProjectDir)

    Set-StrictMode -Version 1.0
    if (-not $ProjectDir) { $ProjectDir = (Get-Location).Path }
    if (-not (Test-Path -LiteralPath $ProjectDir -PathType Container)) { return 'unknown' }

    # Toolchain markers at the top level win; otherwise scan recursively, but
    # skip the directories a project never builds from (deps, caches, IDE and
    # tool output). Sibling projects in a multi-project tree (BAOS \BCTC,
    # BAOS \CheckExcel) are found this way without asking the caller for the
    # inner layout.

    if ((Test-Path (Join-Path $ProjectDir '*.csproj')) -or (Test-Path (Join-Path $ProjectDir '*.fsproj')) -or (Test-Path (Join-Path $ProjectDir '*.vbproj'))) { return 'dotnet' }
    if (Test-Path (Join-Path $ProjectDir '*.sln')) { return 'dotnet' }
    if (Test-HasToolchainMarker -Root $ProjectDir -Name '*.csproj', '*.sln', '*.fsproj', '*.vbproj') { return 'dotnet' }
    if (Test-Path (Join-Path $ProjectDir 'package.json')) { return 'node' }
    if (Test-Path (Join-Path $ProjectDir 'pyproject.toml')) { return 'python' }
    if (Test-Path (Join-Path $ProjectDir 'setup.py')) { return 'python' }
    if (Test-Path (Join-Path $ProjectDir 'pytest.ini')) { return 'python' }
    if (Test-HasToolchainMarker -Root $ProjectDir -Name 'requirements*.txt', 'test_*.py') { return 'python' }
    if (Test-Path (Join-Path $ProjectDir 'go.mod')) { return 'go' }
    if (Test-Path (Join-Path $ProjectDir 'Cargo.toml')) { return 'rust' }
    if (Test-Path (Join-Path $ProjectDir 'pom.xml')) { return 'java-maven' }
    if ((Test-Path (Join-Path $ProjectDir 'build.gradle')) -or (Test-Path (Join-Path $ProjectDir 'build.gradle.kts'))) { return 'java-gradle' }
    if (Test-Path (Join-Path $ProjectDir '*.vbp')) { return 'vb6' }
    if (Test-HasToolchainMarker -Root $ProjectDir -Name '*.vbp', '*.cls', '*.bas') { return 'vb6' }
    if (Test-Path (Join-Path $ProjectDir '*.ps1')) { return 'powershell' }
    if (Test-HasToolchainMarker -Root $ProjectDir -Name '*.ps1', '*.psm1') { return 'powershell' }
    return 'unknown'
}

function Test-ToolReady {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Tool,
        [Parameter(Mandatory)][string]$SkipReason,
        [scriptblock]$Probe = { param($t) & $t --version | Out-Null; $LASTEXITCODE -eq 0 }
    )
    # A missing toolchain is a SKIP, not a red run: this harness is used on
    # machines that cannot build every project they are pointed at. Red is
    # reserved for tests that genuinely failed.
    try {
        $ok = (& $Probe $Tool)
        if ($ok) { return $true }
    } catch { }
    Write-Host ("SKIP: {0} ({1})" -f $Tool, $SkipReason)
    return $false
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
            if (-not (Test-ToolReady -Tool 'dotnet' -SkipReason 'no .NET SDK on this machine; the projects that pin global.json cannot build here' `
                    -Probe { param($t) $out = & $t --list-sdks 2>&1; $LASTEXITCODE -eq 0 -and @($out -split "`n" | Where-Object { $_ -match '\S' }).Count -gt 0 })) {
                return 0
            }
            Push-Location $ProjectDir
            try {
                $testProjects = Get-ChildItem -Path $ProjectDir -Recurse -Filter '*.csproj' -ErrorAction SilentlyContinue |
                    Where-Object { $_.Name -match 'Test|Spec' -and $_.FullName -notmatch $script:SkipRe }
                # A project with no test project is not broken; it simply has
                # no .NET tests to run. Skipping is honest.
                if (-not $testProjects) {
                    $harnessTests = Get-ChildItem -Path $ProjectDir -Recurse -Depth 3 -File -Include '*.Tests.ps1', '*.tests.ps1' -ErrorAction SilentlyContinue |
                        Where-Object { $_.FullName -notmatch $script:SkipRe }
                    if (-not $harnessTests) {
                        Write-Host "SKIP: no .NET test project (*Tests.csproj) or PowerShell tests found in $ProjectDir"
                        $exitCode = 0
                    } else {
                        Write-Host ("No .NET test project, but {0} PowerShell test file(s) found - running them instead." -f $harnessTests.Count)
                        $result = Invoke-Pester -Path $harnessTests.FullName -Output Minimal -PassThru
                        $exitCode = 0
                        if ($result.FailedCount -gt 0) { $exitCode = 1 }
                    }
                } else {
                    & dotnet test --nologo -v q 2>&1
                    $exitCode = $LASTEXITCODE
                }
            } finally { Pop-Location }
        }
        'node' {
            if (-not (Test-ToolReady -Tool 'node' -SkipReason 'node is not installed' -Probe { param($t) & $t --version | Out-Null; $LASTEXITCODE -eq 0 })) {
                return 0
            }
            Push-Location $ProjectDir
            try {
                $pkgPath = Join-Path $ProjectDir 'package.json'
                if (Test-Path -LiteralPath $pkgPath -PathType Leaf) {
                    $pkg = Get-Content $pkgPath -Raw | ConvertFrom-Json
                    $script = $null
                    if ($pkg.scripts -and $pkg.scripts.PSObject.Properties['test']) { $script = $pkg.scripts.test }
                    if ($script) {
                        & npm test 2>&1
                        $exitCode = $LASTEXITCODE
                    } elseif (Test-Path -LiteralPath (Join-Path $ProjectDir 'scripts/run-tests.mjs')) {
                        & node scripts/run-tests.mjs 2>&1
                        $exitCode = $LASTEXITCODE
                    } else {
                        Write-Host "SKIP: no test script in package.json and no scripts/run-tests.mjs"
                        $exitCode = 0
                    }
                } else {
                    Write-Host "SKIP: no package.json at $ProjectDir"
                    $exitCode = 0
                }
            } finally { Pop-Location }
        }
        'python' {
            if (-not (Test-ToolReady -Tool 'python' -SkipReason 'python is not installed' -Probe { param($t) & $t --version | Out-Null; $LASTEXITCODE -eq 0 })) {
                return 0
            }
            Push-Location $ProjectDir
            try { & python -m pytest 2>&1; $exitCode = $LASTEXITCODE } finally { Pop-Location }
        }
        'go' {
            if (-not (Test-ToolReady -Tool 'go' -SkipReason 'go toolchain is not installed' -Probe { param($t) & $t version | Out-Null; $LASTEXITCODE -eq 0 })) {
                return 0
            }
            Push-Location $ProjectDir
            try { & go test ./... 2>&1; $exitCode = $LASTEXITCODE } finally { Pop-Location }
        }
        'rust' {
            if (-not (Test-ToolReady -Tool 'cargo' -SkipReason 'rust toolchain is not installed' -Probe { param($t) & $t --version | Out-Null; $LASTEXITCODE -eq 0 })) {
                return 0
            }
            Push-Location $ProjectDir
            try { & cargo test 2>&1; $exitCode = $LASTEXITCODE } finally { Pop-Location }
        }
        'java-maven' {
            if (-not (Test-ToolReady -Tool 'mvn' -SkipReason 'maven is not installed' -Probe { param($t) & $t --version | Out-Null; $LASTEXITCODE -eq 0 })) {
                return 0
            }
            Push-Location $ProjectDir
            try { & mvn test 2>&1; $exitCode = $LASTEXITCODE } finally { Pop-Location }
        }
        'java-gradle' {
            if (-not (Test-ToolReady -Tool 'gradle' -SkipReason 'gradle is not installed' -Probe { param($t) & $t --version | Out-Null; $LASTEXITCODE -eq 0 })) {
                return 0
            }
            Push-Location $ProjectDir
            try { & gradle test 2>&1; $exitCode = $LASTEXITCODE } finally { Pop-Location }
        }
        'vb6' {
            Write-Host "SKIP: VB6/VBA sources need a Windows VBA host to load; no VBA/VB6 runner exists on this machine, and shipping one that pretends to verify them is not an improvement."
            $exitCode = 0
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
                  $tests = Get-ChildItem -Path $ProjectDir -Recurse -Filter '*.Tests.ps1' -ErrorAction SilentlyContinue |
                      Where-Object { $_.FullName -notmatch $script:SkipRe }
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
                  } else {
                      # No tests is not a red run; the project chips the parse
                      # check below instead, so a syntax-broken script is
                      # still caught if there is literally nothing to run.
                      $parseCheck = 0
                      $filesToParse = Get-ChildItem -LiteralPath $ProjectDir -Recurse -File -Include '*.ps1', '*.psm1', '*.psd1' -ErrorAction SilentlyContinue |
                          Where-Object { $_.FullName -notmatch $script:SkipRe }
                      foreach ($f in $filesToParse) {
                          $tk = $null; $er = $null
                          try { [System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$tk, [ref]$er) | Out-Null }
                          catch { $er = @($_.Exception) }
                          if ($er -and $er.Count -gt 0) {
                              Write-Host ("PARSE ERROR: " + $f.FullName)
                              foreach ($e in $er) { Write-Host ("    " + $e.Message) }
                              $parseCheck++
                          }
                      }
                      if ($parseCheck -gt 0) {
                          Write-Host ("FAILED: {0} file(s) with parse errors" -f $parseCheck) -ForegroundColor Red
                          $exitCode = 1
                      } else {
                          Write-Host ("SKIP: no *.Tests.ps1 found; {0} script(s) parsed clean." -f @($filesToParse).Count)
                          $exitCode = 0
                      }
                  }
              } else { Write-Host "Pester not available"; $exitCode = 1 }
          }
        default {
            Write-Host "SKIP: unrecognized or source-less project at $ProjectDir (no buildable sources; a vendor application, compiled artifact-only folder, or not a project)."
            $exitCode = 0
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

Export-ModuleMember -Function @('Get-ProjectTestType','Invoke-ProjectTests','Start-GTest','Test-ToolReady')
