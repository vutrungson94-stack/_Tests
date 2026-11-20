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

$testReportPath = Join-Path $PSScriptRoot 'TestReport.psm1'
if (Test-Path -LiteralPath $testReportPath) {
    Import-Module $testReportPath -Force -Global -DisableNameChecking -ErrorAction Stop
}

$dotnetLocatorPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'Helpers/DotnetLocator.psm1'
if (Test-Path -LiteralPath $dotnetLocatorPath -PathType Leaf) {
    Import-Module $dotnetLocatorPath -Force -Global -DisableNameChecking -ErrorAction SilentlyContinue
}

$skipBudgetPath = Join-Path $PSScriptRoot 'SkipBudget.psm1'
if (Test-Path -LiteralPath $skipBudgetPath -PathType Leaf) {
    Import-Module $skipBudgetPath -Force -Global -DisableNameChecking -ErrorAction SilentlyContinue
}

$script:LastTestRunResult = $null

function Get-XunitAdapterPath {
    <#
    .SYNOPSIS
        Locate the xUnit VSTest adapter in the NuGet cache.
    .DESCRIPTION
        `dotnet test` sometimes copies the adapter to the output directory but
        fails to load it from there ("Failed to load extensions"), then exits 0
        with "No test is available". Pointing --test-adapter-path at the
        package's build/<tfm> directory loads it correctly. Only xUnit projects
        are touched; other adapters are left to VSTest.
    #>
    param([Parameter(Mandatory)][string]$TestProjectPath)

    if (-not (Test-Path -LiteralPath $TestProjectPath -PathType Leaf)) { return '' }
    $projectText = Get-Content -LiteralPath $TestProjectPath -Raw -ErrorAction SilentlyContinue
    if (-not $projectText -or $projectText -notmatch 'xunit\.runner\.visualstudio') { return '' }

    $tfmMatch = [regex]::Match($projectText, '<TargetFramework[s]?>\s*([^<;]+)')
    $tfm = if ($tfmMatch.Success) { $tfmMatch.Groups[1].Value.Trim() } else { '' }
    $adapterTfm = if ($tfm -match '^net4') { 'net462' } else { 'net6.0' }

    $version = ''
    $packageBlock = [regex]::Match($projectText, '<PackageReference[^>]*xunit\.runner\.visualstudio[^>]*>')
    if ($packageBlock.Success) {
        $versionMatch = [regex]::Match($packageBlock.Value, 'Version="([^"]+)"')
        if ($versionMatch.Success) { $version = $versionMatch.Groups[1].Value }
    }

    $homeDir = ''
    if ($env:USERPROFILE) { $homeDir = $env:USERPROFILE }
    elseif ($env:HOME) { $homeDir = $env:HOME }
    $packageBase = if ($env:NUGET_PACKAGES) { $env:NUGET_PACKAGES } elseif ($homeDir) { Join-Path $homeDir '.nuget/packages' } else { '' }
    if (-not $packageBase) { return '' }
    $packageRoot = Join-Path $packageBase 'xunit.runner.visualstudio'
    if (-not (Test-Path -LiteralPath $packageRoot -PathType Container)) { return '' }

    $adapterFile = 'xunit.runner.visualstudio.testadapter.dll'
    if ($version) {
        $candidate = Join-Path (Join-Path (Join-Path $packageRoot $version) 'build') $adapterTfm
        if (Test-Path -LiteralPath (Join-Path $candidate $adapterFile) -PathType Leaf) { return $candidate }
    }
    foreach ($versionDir in @(Get-ChildItem -LiteralPath $packageRoot -Directory -ErrorAction SilentlyContinue | Sort-Object Name -Descending)) {
        $candidate = Join-Path (Join-Path $versionDir.FullName 'build') $adapterTfm
        if (Test-Path -LiteralPath (Join-Path $candidate $adapterFile) -PathType Leaf) { return $candidate }
    }
    return ''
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
    # Plugin hook: allow custom adapters to claim a project type.
    foreach ($cmd in @(Get-Command -Name 'Get-CustomProjectType' -ErrorAction SilentlyContinue)) {
        try {
            $t = & $cmd -ProjectDir $ProjectDir
            if ($t) { return [string]$t }
        } catch { }
    }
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

function Get-CoverageFloor {
    <#
    .SYNOPSIS
        Reads the project-owned coverage floor (coverage-baseline.json).
    .DESCRIPTION
        A project may commit `coverage-baseline.json` with `minLineRate`
        (0..1). Without one the run records coverage but does not enforce a
        target - an invented target is an aspiration, not a gate.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ProjectRoot)
    $p = Join-Path $ProjectRoot 'coverage-baseline.json'
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return $null }
    try {
        $j = Get-Content -LiteralPath $p -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($null -ne $j.minLineRate) { return [double]$j.minLineRate }
    } catch { }
    return $null
}

function Invoke-ProjectTests {
    [CmdletBinding()]
    param(
        [string]$ProjectDir = '',
        [string]$Type = '',
        [switch]$NonInteractive,
        [string]$ReportPath = '',
        [switch]$NoReport,
        [switch]$Coverage
    )
    if ([string]::IsNullOrWhiteSpace($ProjectDir)) { $ProjectDir = (Get-Location).Path }
    $ProjectDir = [System.IO.Path]::GetFullPath($ProjectDir)
    if (-not $Type) { $Type = Get-ProjectTestType -ProjectDir $ProjectDir }
    Write-Host "=== _Tests ==="
    Write-Host "Project: $ProjectDir"
    Write-Host "Type: $Type"

    $startedAt = Get-Date
    $exitCode = 0
    $commandText = ''
    $capturedOutput = ''
    $durationSeconds = 0.0
    $skipReason = ''
    $counts = $null
    $coverageInfo = $null

    try {
        switch ($Type) {
            'dotnet' {
                $dotnetReady = $false
                $dotnetExe = 'dotnet'
                if (Get-Command Get-DotnetSdkInstallation -ErrorAction SilentlyContinue) {
                    $dotnetInstallation = @(Get-DotnetSdkInstallation | Select-Object -First 1)
                    if ($dotnetInstallation.Count -gt 0) {
                        $dotnetReady = $true
                        $dotnetExe = $dotnetInstallation[0].Exe
                    }
                } else {
                    try {
                        $sdks = & dotnet --list-sdks 2>&1
                        if ($LASTEXITCODE -eq 0 -and @($sdks -split "`n" | Where-Object { $_ -match '\S' }).Count -gt 0) { $dotnetReady = $true }
                    } catch { }
                }

                if (-not $dotnetReady) {
                    # A C# repository may still ship Pester tests for its CLI
                    # contract. Before .NET was available here those tests were
                    # never reached because the branch returned at the SDK probe.
                    # Running them is honest evidence; skipping both is not.
                    $fallbackTests = @(Get-ChildItem -Path $ProjectDir -Recurse -Depth 3 -File -Include '*.Tests.ps1', '*.tests.ps1' -ErrorAction SilentlyContinue |
                        Where-Object { $_.FullName -notmatch $script:SkipRe })
                    if ($fallbackTests.Count -eq 0 -or -not (Get-Command Invoke-Pester -ErrorAction SilentlyContinue)) {
                        $reason = if ($fallbackTests.Count -eq 0) {
                            'no .NET SDK on this machine and no PowerShell tests to fall back to'
                        } else {
                            'no .NET SDK on this machine and Pester is not installed'
                        }
                        Write-Host "SKIP: dotnet ($reason)"
                        $skipReason = $reason
                        $exitCode = 0
                        break
                    }
                    Write-Host ("No .NET SDK; running {0} PowerShell test file(s) as a fallback." -f $fallbackTests.Count)
                    $pesterStarted = Get-Date
                    $result = Invoke-Pester -Path $fallbackTests.FullName -Output Minimal -PassThru
                    $durationSeconds = [math]::Round(((Get-Date) - $pesterStarted).TotalSeconds, 3)
                    $commandText = 'Invoke-Pester (no .NET SDK fallback)'
                    $exitCode = 0
                    if ($result.FailedCount -gt 0) { $exitCode = 1 }
                    $counts = [PSCustomObject]@{
                        Parsed  = $true
                        Passed  = $result.PassedCount
                        Failed  = $result.FailedCount
                        Skipped = $result.SkippedCount
                        Total   = $result.TotalCount
                    }
                    break
                }

                Push-Location $ProjectDir
                try {
                    $testProjects = @(Get-ChildItem -Path $ProjectDir -Recurse -Filter '*.csproj' -ErrorAction SilentlyContinue |
                        Where-Object {
                            $_.FullName -notmatch $script:SkipRe -and (
                                $_.Name -match '(?i)(^|[.\-_])Tests?\.csproj$' -or
                                (Select-String -LiteralPath $_.FullName -Pattern 'Microsoft\.NET\.Test\.Sdk' -Quiet -ErrorAction SilentlyContinue)
                            )
                        })
                    # A project with no test project is not broken; it simply has
                    # no .NET tests to run. Skipping is honest.
                    if (-not $testProjects) {
                        $harnessTests = Get-ChildItem -Path $ProjectDir -Recurse -Depth 3 -File -Include '*.Tests.ps1', '*.tests.ps1' -ErrorAction SilentlyContinue |
                            Where-Object { $_.FullName -notmatch $script:SkipRe }
                        if (-not $harnessTests) {
                            Write-Host "SKIP: no .NET test project (*Tests.csproj) or PowerShell tests found in $ProjectDir"
                            $skipReason = 'no .NET test project (*Tests.csproj) or PowerShell tests found'
                            $exitCode = 0
                        } else {
                            Write-Host ("No .NET test project, but {0} PowerShell test file(s) found - running them instead." -f $harnessTests.Count)
                            $pesterStarted = Get-Date
                            $result = Invoke-Pester -Path $harnessTests.FullName -Output Minimal -PassThru
                            $durationSeconds = [math]::Round(((Get-Date) - $pesterStarted).TotalSeconds, 3)
                            $commandText = 'Invoke-Pester (no .NET test project)'
                            $exitCode = 0
                            if ($result.FailedCount -gt 0) { $exitCode = 1 }
                            $counts = [PSCustomObject]@{
                                Parsed  = $true
                                Passed  = $result.PassedCount
                                Failed  = $result.FailedCount
                                Skipped = $result.SkippedCount
                                Total   = $result.TotalCount
                            }
                        }
                    } else {
                        $dotnetArgs = @('test')
                        $solutions = @(Get-ChildItem -LiteralPath $ProjectDir -File -ErrorAction SilentlyContinue |
                            Where-Object { $_.Extension -in @('.sln', '.slnx') })
                        if ($solutions.Count -gt 0) {
                            $dotnetArgs += $solutions[0].FullName
                        } elseif (@($testProjects).Count -gt 0) {
                            # No solution at the root: run the test project itself.
                            $dotnetArgs += @($testProjects)[0].FullName
                        }
                        $dotnetArgs += '--nologo'
                        $adapterPath = Get-XunitAdapterPath -TestProjectPath @($testProjects)[0].FullName
                        if ($adapterPath) { $dotnetArgs += "--test-adapter-path:$adapterPath" }

                        $hasCoverlet = $false
                        foreach ($testProject in @($testProjects)) {
                            $projectText = Get-Content -LiteralPath $testProject.FullName -Raw -ErrorAction SilentlyContinue
                            if ($projectText -match 'coverlet\.(collector|msbuild)') { $hasCoverlet = $true; break }
                        }
                        $coverageRoot = if ($ReportPath) { Join-Path $ReportPath 'coverage' } else { Join-Path $ProjectDir 'TestResults/coverage' }
                        if ($Coverage -and $hasCoverlet) {
                            $dotnetArgs += '--collect:XPlat Code Coverage'
                            $dotnetArgs += '--results-directory'
                            $dotnetArgs += $coverageRoot
                        }

                        $capture = Invoke-CapturedCommand -FilePath $dotnetExe -Arguments $dotnetArgs
                        $exitCode = $capture.ExitCode
                        $capturedOutput = $capture.Output
                        $durationSeconds = $capture.DurationSeconds
                        $commandText = if ($adapterPath) { 'dotnet test --nologo (xunit adapter)' } else { 'dotnet test --nologo' }
                        if ($Coverage -and $hasCoverlet) { $commandText += ' --collect:XPlat Code Coverage' }
                        $counts = Get-TestCountsFromOutput -Type 'dotnet' -Output $capturedOutput

                        if ($Coverage) {
                            if (-not $hasCoverlet) {
                                $coverageInfo = [PSCustomObject]@{
                                    Command = ''; ExitCode = $null; Enforced = $false
                                    Reason = 'coverlet.collector/msbuild is not referenced by the test project'
                                }
                            } else {
                                $coverageFile = Get-ChildItem -LiteralPath $coverageRoot -Recurse -Filter 'coverage.cobertura.xml' -File -ErrorAction SilentlyContinue |
                                    Sort-Object LastWriteTime -Descending | Select-Object -First 1
                                if ($coverageFile) {
                                    $coverageData = Get-CoverageFromArtifact -Path $coverageFile.FullName
                                    $coverageInfo = [PSCustomObject]@{
                                        Command = $commandText; ExitCode = $exitCode; Enforced = $false
                                        LineRate = $coverageData.LineRate; BranchRate = $coverageData.BranchRate
                                        Artifact = $coverageFile.FullName; Reason = ''
                                    }
                                } else {
                                    $coverageInfo = [PSCustomObject]@{
                                        Command = $commandText; ExitCode = $exitCode; Enforced = $false
                                        Reason = 'coverage collection produced no coverage.cobertura.xml'
                                    }
                                }
                            }
                        }
                    }
                } finally { Pop-Location }
            }
            'node' {
                if (-not (Test-ToolReady -Tool 'node' -SkipReason 'node is not installed' -Probe { param($t) & $t --version | Out-Null; $LASTEXITCODE -eq 0 })) {
                    $skipReason = 'node is not installed'
                    $exitCode = 0
                    break
                }
                Push-Location $ProjectDir
                try {
                    $pkgPath = Join-Path $ProjectDir 'package.json'
                    if (-not (Test-Path -LiteralPath $pkgPath -PathType Leaf)) {
                        Write-Host "SKIP: no package.json at $ProjectDir"
                        $skipReason = 'no package.json'
                        $exitCode = 0
                    } else {
                        $pkg = Get-Content $pkgPath -Raw | ConvertFrom-Json
                        $testScript = $null
                        if ($pkg.scripts -and $pkg.scripts.PSObject.Properties['test']) { $testScript = $pkg.scripts.test }
                        $coverageScript = $null
                        if ($pkg.scripts -and $pkg.scripts.PSObject.Properties['coverage']) { $coverageScript = $pkg.scripts.coverage }
                        $npmAvailable = [bool](Get-Command npm -ErrorAction SilentlyContinue)

                        if ($Coverage -and $coverageScript) {
                            if (-not $npmAvailable) {
                                Write-Host "SKIP: npm is not installed"
                                $skipReason = 'npm is not installed'
                                $exitCode = 0
                            } else {
                                $capture = Invoke-CapturedCommand -FilePath 'npm' -Arguments @('run', 'coverage')
                                $exitCode = $capture.ExitCode
                                $capturedOutput = $capture.Output
                                $durationSeconds = $capture.DurationSeconds
                                $commandText = 'npm run coverage'
                                $counts = Get-TestCountsFromOutput -Type 'node' -Output $capturedOutput
                                $coverageInfo = [PSCustomObject]@{
                                    Command = 'npm run coverage'; ExitCode = $capture.ExitCode
                                    Enforced = $true; Reason = ''
                                }
                            }
                        } elseif ($testScript) {
                            if (-not $npmAvailable) {
                                Write-Host "SKIP: npm is not installed"
                                $skipReason = 'npm is not installed'
                                $exitCode = 0
                            } else {
                                $capture = Invoke-CapturedCommand -FilePath 'npm' -Arguments @('test')
                                $exitCode = $capture.ExitCode
                                $capturedOutput = $capture.Output
                                $durationSeconds = $capture.DurationSeconds
                                $commandText = 'npm test'
                                $counts = Get-TestCountsFromOutput -Type 'node' -Output $capturedOutput
                                if ($Coverage) {
                                    $coverageInfo = [PSCustomObject]@{
                                        Command = ''; ExitCode = $null; Enforced = $false
                                        Reason = 'package.json has no coverage script'
                                    }
                                }
                            }
                        } elseif (Test-Path -LiteralPath (Join-Path $ProjectDir 'scripts/run-tests.mjs')) {
                            $capture = Invoke-CapturedCommand -FilePath 'node' -Arguments @('scripts/run-tests.mjs')
                            $exitCode = $capture.ExitCode
                            $capturedOutput = $capture.Output
                            $durationSeconds = $capture.DurationSeconds
                            $commandText = 'node scripts/run-tests.mjs'
                            $counts = Get-TestCountsFromOutput -Type 'node' -Output $capturedOutput
                            if ($Coverage) {
                                $coverageInfo = [PSCustomObject]@{
                                    Command = ''; ExitCode = $null; Enforced = $false
                                    Reason = 'scripts/run-tests.mjs is used directly; no coverage script in package.json'
                                }
                            }
                        } else {
                            Write-Host "SKIP: no test script in package.json and no scripts/run-tests.mjs"
                            $skipReason = 'no test script in package.json and no scripts/run-tests.mjs'
                            $exitCode = 0
                        }
                    }
                } finally { Pop-Location }
            }
            'python' {
                if (-not (Test-ToolReady -Tool 'python' -SkipReason 'python is not installed' -Probe { param($t) & $t --version | Out-Null; $LASTEXITCODE -eq 0 })) {
                    $skipReason = 'python is not installed'
                    $exitCode = 0
                    break
                }
                Push-Location $ProjectDir
                try {
                    $pytestReady = $false
                    try {
                        $null = & python -m pytest --version 2>&1
                        if ($LASTEXITCODE -eq 0) { $pytestReady = $true }
                    } catch { }
                    $pytestCovReady = $false
                    if ($Coverage -and $pytestReady) {
                        try {
                            $null = & python -c "import pytest_cov" 2>&1
                            if ($LASTEXITCODE -eq 0) { $pytestCovReady = $true }
                        } catch { }
                    }
                    $coverageRoot = if ($ReportPath) { Join-Path $ReportPath 'coverage' } else { Join-Path $ProjectDir 'TestResults/coverage' }
                    $coverageXml = Join-Path $coverageRoot 'python-coverage.xml'
                    $capture = $null
                    if ($pytestReady) {
                        $pytestArgs = @('-m', 'pytest')
                        if ($pytestCovReady) {
                            $pytestArgs += '--cov'
                            $pytestArgs += '--cov-branch'
                            $pytestArgs += "--cov-report=xml:$coverageXml"
                        }
                        $capture = Invoke-CapturedCommand -FilePath 'python' -Arguments $pytestArgs
                        $commandText = if ($pytestCovReady) { 'python -m pytest --cov' } else { 'python -m pytest' }
                    } else {
                        $testFiles = @(Get-ChildItem -Path $ProjectDir -Recurse -File -Include 'test_*.py', '*_test.py' -ErrorAction SilentlyContinue |
                            Where-Object { $_.FullName -notmatch $script:SkipRe })
                        if ($testFiles.Count -eq 0) {
                            Write-Host "SKIP: pytest is not installed and no unittest-compatible test_*.py files were found"
                            $skipReason = 'pytest is not installed and no unittest-compatible test_*.py files were found'
                            $exitCode = 0
                        } else {
                            $capture = Invoke-CapturedCommand -FilePath 'python' -Arguments @('-m', 'unittest', 'discover', '-s', '.', '-p', 'test_*.py')
                            $commandText = 'python -m unittest discover -s . -p test_*.py'
                        }
                    }
                    if ($null -ne $capture) {
                        $exitCode = $capture.ExitCode
                        $capturedOutput = $capture.Output
                        $durationSeconds = $capture.DurationSeconds
                        $counts = Get-TestCountsFromOutput -Type 'python' -Output $capturedOutput
                        if ($pytestReady -and $exitCode -eq 5 -and $counts.Parsed -and [int]$counts.Total -eq 0) {
                            $exitCode = 0
                            $skipReason = 'pytest collected no tests'
                        }
                        if ($Coverage) {
                            if ($pytestCovReady -and (Test-Path -LiteralPath $coverageXml -PathType Leaf)) {
                                $coverageData = Get-CoverageFromArtifact -Path $coverageXml
                                $coverageInfo = [PSCustomObject]@{
                                    Command = $commandText; ExitCode = $exitCode; Enforced = $false
                                    LineRate = $coverageData.LineRate; BranchRate = $coverageData.BranchRate
                                    Artifact = $coverageXml; Reason = ''
                                }
                            } elseif ($pytestCovReady) {
                                $coverageInfo = [PSCustomObject]@{
                                    Command = $commandText; ExitCode = $exitCode; Enforced = $false
                                    Reason = 'coverage collection produced no XML report'
                                }
                            } else {
                                $coverageInfo = [PSCustomObject]@{
                                    Command = ''; ExitCode = $null; Enforced = $false
                                    Reason = 'pytest-cov is not installed; unittest fallback has no coverage'
                                }
                            }
                        }
                    }
                } finally { Pop-Location }
            }
            'go' {
                if (-not (Test-ToolReady -Tool 'go' -SkipReason 'go toolchain is not installed' -Probe { param($t) & $t version | Out-Null; $LASTEXITCODE -eq 0 })) {
                    $skipReason = 'go toolchain is not installed'
                    $exitCode = 0
                    break
                }
                Push-Location $ProjectDir
                try {
                    if ($Coverage) {
                        $covProfile = if ($ReportPath) { Join-Path $ReportPath 'go-coverage.out' } else { Join-Path $ProjectDir 'TestResults/coverage/go-coverage.out' }
                        $covDir = Split-Path -Parent $covProfile
                        if (-not (Test-Path -LiteralPath $covDir -PathType Container)) { $null = New-Item -ItemType Directory -Path $covDir -Force }
                        $capture = Invoke-CapturedCommand -FilePath 'go' -Arguments @('test', '-coverprofile=' + $covProfile, './...')
                        $exitCode = $capture.ExitCode
                        $capturedOutput = $capture.Output
                        $durationSeconds = $capture.DurationSeconds
                        $commandText = 'go test -coverprofile=... ./...'
                        $counts = Get-TestCountsFromOutput -Type 'go' -Output $capturedOutput
                        # Go prints "coverage: 80.0% of statements" per package; take the last.
                        $lineRate = $null
                        foreach ($m in [regex]::Matches($capturedOutput, 'coverage:\s*([\d\.]+)%\s+of statements')) {
                            $lineRate = [double]$m.Groups[1].Value / 100.0
                        }
                        if ($null -ne $lineRate) {
                            $coverageInfo = [PSCustomObject]@{
                                Command = 'go test -coverprofile'; ExitCode = $exitCode; Enforced = $false
                                LineRate = [math]::Round($lineRate, 4); BranchRate = 0
                                Artifact = $covProfile; Reason = ''
                            }
                        } elseif (Test-Path -LiteralPath $covProfile -PathType Leaf) {
                            $coverageInfo = [PSCustomObject]@{
                                Command = 'go test -coverprofile'; ExitCode = $exitCode; Enforced = $false
                                LineRate = 0; BranchRate = 0; Artifact = $covProfile; Reason = 'could not parse coverage percentage'
                            }
                        }
                    } else {
                        $capture = Invoke-CapturedCommand -FilePath 'go' -Arguments @('test', '-v', './...')
                        $exitCode = $capture.ExitCode
                        $capturedOutput = $capture.Output
                        $durationSeconds = $capture.DurationSeconds
                        $commandText = 'go test -v ./...'
                        $counts = Get-TestCountsFromOutput -Type 'go' -Output $capturedOutput
                    }
                } finally { Pop-Location }
            }
            'rust' {
                if (-not (Test-ToolReady -Tool 'cargo' -SkipReason 'rust toolchain is not installed' -Probe { param($t) & $t --version | Out-Null; $LASTEXITCODE -eq 0 })) {
                    $skipReason = 'rust toolchain is not installed'
                    $exitCode = 0
                    break
                }
                Push-Location $ProjectDir
                try {
                    if ($Coverage) {
                        $tarpaulin = Get-Command cargo-tarpaulin -ErrorAction SilentlyContinue
                        if ($tarpaulin) {
                            $covProfile = if ($ReportPath) { Join-Path $ReportPath 'rust-coverage.json' } else { Join-Path $ProjectDir 'TestResults/coverage/rust-coverage.json' }
                            $covDir = Split-Path -Parent $covProfile
                            if (-not (Test-Path -LiteralPath $covDir -PathType Container)) { $null = New-Item -ItemType Directory -Path $covDir -Force }
                            $capture = Invoke-CapturedCommand -FilePath 'cargo' -Arguments @('tarpaulin', '--branch', '--out', 'Json', '--output-dir', $covDir)
                            $exitCode = $capture.ExitCode
                            $capturedOutput = $capture.Output
                            $durationSeconds = $capture.DurationSeconds
                            $commandText = 'cargo tarpaulin --out Json'
                            $counts = Get-TestCountsFromOutput -Type 'rust' -Output $capturedOutput
                            # tarpaulin writes tarpaulin-report.json
                            $reportFile = Get-ChildItem -LiteralPath $covDir -Filter 'tarpaulin-report.json' -File -ErrorAction SilentlyContinue | Select-Object -First 1
                            if ($reportFile) {
                                try {
                                    $rd = Get-Content -LiteralPath $reportFile.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
                                    $lineRate = [double]$rd.coverage
                                    $branchRate = 0.0
                                    # tarpaulin JSON may carry branch counts per file.
                                    $bMissed = 0; $bCovered = 0
                                    foreach ($f in @($rd.files)) {
                                        if ($f.PSObject.Properties['covered_branches']) { $bCovered += [int]$f.covered_branches }
                                        if ($f.PSObject.Properties['total_branches']) { $bMissed += ([int]$f.total_branches - [int]$f.covered_branches) }
                                    }
                                    if (($bMissed + $bCovered) -gt 0) { $branchRate = [math]::Round($bCovered / ($bMissed + $bCovered), 4) }
                                    $coverageInfo = [PSCustomObject]@{
                                        Command = 'cargo tarpaulin'; ExitCode = $exitCode; Enforced = $false
                                        LineRate = [math]::Round($lineRate, 4); BranchRate = $branchRate
                                        Artifact = $reportFile.FullName; Reason = ''
                                    }
                                } catch {
                                    $coverageInfo = [PSCustomObject]@{ Command='cargo tarpaulin'; ExitCode=$exitCode; Enforced=$false; Reason='could not parse tarpaulin report' }
                                }
                            } else {
                                $coverageInfo = [PSCustomObject]@{ Command='cargo tarpaulin'; ExitCode=$exitCode; Enforced=$false; Reason='tarpaulin produced no report' }
                            }
                        } else {
                            $capture = Invoke-CapturedCommand -FilePath 'cargo' -Arguments @('test')
                            $exitCode = $capture.ExitCode
                            $capturedOutput = $capture.Output
                            $durationSeconds = $capture.DurationSeconds
                            $commandText = 'cargo test'
                            $counts = Get-TestCountsFromOutput -Type 'rust' -Output $capturedOutput
                            $coverageInfo = [PSCustomObject]@{ Command=''; ExitCode=$null; Enforced=$false; Reason='cargo-tarpaulin not installed' }
                        }
                    } else {
                        $capture = Invoke-CapturedCommand -FilePath 'cargo' -Arguments @('test')
                        $exitCode = $capture.ExitCode
                        $capturedOutput = $capture.Output
                        $durationSeconds = $capture.DurationSeconds
                        $commandText = 'cargo test'
                        $counts = Get-TestCountsFromOutput -Type 'rust' -Output $capturedOutput
                    }
                } finally { Pop-Location }
            }
            'java-maven' {
                if (-not (Test-ToolReady -Tool 'mvn' -SkipReason 'maven is not installed' -Probe { param($t) & $t --version | Out-Null; $LASTEXITCODE -eq 0 })) {
                    $skipReason = 'maven is not installed'
                    $exitCode = 0
                    break
                }
                Push-Location $ProjectDir
                try {
                    if ($Coverage) {
                        $capture = Invoke-CapturedCommand -FilePath 'mvn' -Arguments @('test', 'jacoco:report')
                        $exitCode = $capture.ExitCode
                        $capturedOutput = $capture.Output
                        $durationSeconds = $capture.DurationSeconds
                        $commandText = 'mvn test jacoco:report'
                        $counts = Get-TestCountsFromOutput -Type 'java-maven' -Output $capturedOutput
                        $jacocoCsv = Get-ChildItem -Path $ProjectDir -Recurse -Filter 'jacoco.csv' -File -ErrorAction SilentlyContinue | Select-Object -First 1
                        if ($jacocoCsv) {
                            # jacoco.csv columns: GROUP,PACKAGE,CLASS,INSTRUCTION_MISSED,INSTRUCTION_COVERED,BRANCH_MISSED,BRANCH_COVERED,LINE_MISSED,LINE_COVERED,COMPLEXITY_MISSED,COMPLEXITY_COVERED,METHOD_MISSED,METHOD_COVERED
                            $lines = @(Get-Content -LiteralPath $jacocoCsv.FullName | Select-Object -Skip 1)
                            $lineMissed = 0; $lineCovered = 0; $branchMissed = 0; $branchCovered = 0
                            foreach ($l in $lines) {
                                if ([string]::IsNullOrWhiteSpace($l)) { continue }
                                $cols = $l -split ','
                                if ($cols.Count -ge 10) {
                                    $lineMissed += [int]$cols[7]
                                    $lineCovered += [int]$cols[8]
                                    $branchMissed += [int]$cols[5]
                                    $branchCovered += [int]$cols[6]
                                }
                            }
                            $total = $lineMissed + $lineCovered
                            $lineRate = if ($total -gt 0) { [math]::Round($lineCovered / $total, 4) } else { 0 }
                            $branchTotal = $branchMissed + $branchCovered
                            $branchRate = if ($branchTotal -gt 0) { [math]::Round($branchCovered / $branchTotal, 4) } else { 0 }
                            $coverageInfo = [PSCustomObject]@{
                                Command = 'mvn test jacoco:report'; ExitCode = $exitCode; Enforced = $false
                                LineRate = $lineRate; BranchRate = $branchRate
                                Artifact = $jacocoCsv.FullName; Reason = ''
                            }
                        } else {
                            $coverageInfo = [PSCustomObject]@{
                                Command = 'mvn test jacoco:report'; ExitCode = $exitCode; Enforced = $false
                                Reason = 'jacoco.csv not produced (jacoco plugin not configured?)'
                            }
                        }
                    } else {
                        $capture = Invoke-CapturedCommand -FilePath 'mvn' -Arguments @('test')
                        $exitCode = $capture.ExitCode
                        $capturedOutput = $capture.Output
                        $durationSeconds = $capture.DurationSeconds
                        $commandText = 'mvn test'
                        $counts = Get-TestCountsFromOutput -Type 'java-maven' -Output $capturedOutput
                    }
                } finally { Pop-Location }
            }
            'java-gradle' {
                if (-not (Test-ToolReady -Tool 'gradle' -SkipReason 'gradle is not installed' -Probe { param($t) & $t --version | Out-Null; $LASTEXITCODE -eq 0 })) {
                    $skipReason = 'gradle is not installed'
                    $exitCode = 0
                    break
                }
                Push-Location $ProjectDir
                try {
                    $capture = Invoke-CapturedCommand -FilePath 'gradle' -Arguments @('test')
                    $exitCode = $capture.ExitCode
                    $capturedOutput = $capture.Output
                    $durationSeconds = $capture.DurationSeconds
                    $commandText = 'gradle test'
                } finally { Pop-Location }
            }
            'vb6' {
                Write-Host "SKIP: VB6/VBA sources need a Windows VBA host to load; no VBA/VB6 runner exists on this machine, and shipping one that pretends to verify them is not an improvement."
                $skipReason = 'VB6/VBA sources need a Windows VBA host to load'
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
                    $capture = Invoke-CapturedCommand -FilePath $psExe -Arguments @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $projectRunner)
                    $exitCode = $capture.ExitCode
                    $capturedOutput = $capture.Output
                    $durationSeconds = $capture.DurationSeconds
                    $commandText = "$psExe -File $projectRunner"
                    $counts = Get-TestCountsFromOutput -Type 'powershell' -Output $capturedOutput
                } elseif (Get-Command Invoke-Pester -ErrorAction SilentlyContinue) {
                    $tests = Get-ChildItem -Path $ProjectDir -Recurse -Filter '*.Tests.ps1' -ErrorAction SilentlyContinue |
                        Where-Object { $_.FullName -notmatch $script:SkipRe }
                    if ($tests) {
                        # The exit code used to be forced to 0, so a Pester run
                        # with failing tests still reported success and every
                        # CI job that called this runner passed unconditionally.
                        # The real verdict now comes from Pester itself.
                        $pesterStarted = Get-Date
                        if ($Coverage) {
                            $covFiles = @(Get-ChildItem -Path $ProjectDir -Recurse -File -Include '*.ps1','*.psm1' -ErrorAction SilentlyContinue |
                                Where-Object { $_.FullName -notmatch $script:SkipRe -and $_.Name -notmatch '\.Tests\.ps1$' })
                            if ($covFiles.Count -gt 0) {
                                $result = Invoke-Pester -Path $tests.FullName -Output Minimal -PassThru -CodeCoverage $covFiles.FullName
                            } else {
                                $result = Invoke-Pester -Path $tests.FullName -Output Minimal -PassThru
                            }
                        } else {
                            $result = Invoke-Pester -Path $tests.FullName -Output Minimal -PassThru
                        }
                        $durationSeconds = [math]::Round(((Get-Date) - $pesterStarted).TotalSeconds, 3)
                        $commandText = 'Invoke-Pester'
                        $exitCode = 0
                        if ($result.FailedCount -gt 0) { $exitCode = 1 }
                        $counts = [PSCustomObject]@{
                            Parsed  = $true
                            Passed  = $result.PassedCount
                            Failed  = $result.FailedCount
                            Skipped = $result.SkippedCount
                            Total   = $result.TotalCount
                        }
                        $failedTestNames = @($result.Failed | ForEach-Object { [PSCustomObject]@{ Name = [string]$_.Name; Path = [string]$_.ExpandedPath } })
                        if (Get-Command New-TestContext -ErrorAction SilentlyContinue) {
                            $ctx = New-TestContext -ScriptRoot $ProjectDir
                            foreach ($t in @($result.Tests)) { $ctx.RecordResult($t.Result -eq 'Passed', $t.Name) }
                            $ctx.SkippedCount = $result.SkippedCount
                        }
                        if ($Coverage) {
                            if ($result.CodeCoverage) {
                                $cc = $result.CodeCoverage
                                $analyzed = [int]$cc.NumberOfCommandsAnalyzed
                                $executed = [int]$cc.NumberOfCommandsExecuted
                                $lineRate = if ($analyzed -gt 0) { [math]::Round($executed / $analyzed, 4) } else { 0 }
                                $coverageInfo = [PSCustomObject]@{
                                    Command = 'Invoke-Pester -CodeCoverage'; ExitCode = $exitCode; Enforced = $false
                                    LineRate = $lineRate; BranchRate = 0
                                    Artifact = ''; Reason = ''
                                }
                            } else {
                                $coverageInfo = [PSCustomObject]@{
                                    Command = ''; ExitCode = $null; Enforced = $false
                                    Reason = 'Pester code coverage produced no data'
                                }
                            }
                        }
                        if ($result.FailedCount -gt 0) {
                            foreach ($f in @($result.Failed)) { Write-Host ("  - " + $f.ExpandedPath) -ForegroundColor Red }
                        }
                    } else {
                        # No tests is not a red run; the project chips the parse
                        # check below instead, so a syntax-broken script is
                        # still caught if there is literally nothing to run.
                        $commandText = 'parse check'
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
                            $capturedOutput = "$parseCheck file(s) with parse errors"
                            $exitCode = 1
                        } else {
                            Write-Host ("SKIP: no *.Tests.ps1 found; {0} script(s) parsed clean." -f @($filesToParse).Count)
                            $skipReason = "no *.Tests.ps1 found; $(@($filesToParse).Count) script(s) parsed clean"
                            $exitCode = 0
                        }
                    }
                } else {
                    Write-Host "Pester not available"
                    $capturedOutput = 'Pester not available'
                    $exitCode = 1
                }
            }
            default {
                # Plugin hook: a loaded plugin may implement the type.
                $pluginCmd = Get-Command -Name 'Invoke-PluginProjectTests' -ErrorAction SilentlyContinue | Select-Object -First 1
                if ($pluginCmd) {
                    try {
                        $pluginResult = & $pluginCmd -ProjectDir $ProjectDir -Type $Type -Coverage:$Coverage
                        if ($null -ne $pluginResult) {
                            $exitCode = $pluginResult.ExitCode
                            $capturedOutput = $pluginResult.Output
                            $counts = $pluginResult.Counts
                            $coverageInfo = $pluginResult.Coverage
                            $commandText = $pluginResult.Command
                            break
                        }
                    } catch {
                        Write-Host "Plugin execution failed: $($_.Exception.Message)" -ForegroundColor Red
                        $exitCode = 1; break
                    }
                }
                Write-Host "SKIP: unrecognized or source-less project at $ProjectDir (no buildable sources; a vendor application, compiled artifact-only folder, or not a project)."
                $skipReason = 'unrecognized or source-less project'
                $exitCode = 0
            }
        }
    } catch {
        Write-Host ("ERROR: " + $_.Exception.Message) -ForegroundColor Red
        $capturedOutput = $_.Exception.Message
        $exitCode = 1
    } finally {
        # A zero exit code is not proof that tests ran. VSTest prints
        # "No test is available" for a project whose adapter failed to load
        # and still exits 0; recording that as a pass is the exact fake green
        # the report exists to prevent.
        if ($exitCode -eq 0 -and (Test-NoTestsRanOutput -Output $capturedOutput)) {
            Write-Host "FAILED: the test command exited 0 but reported that no tests ran." -ForegroundColor Red
            $exitCode = 1
        }
        if ($Coverage -and $null -eq $coverageInfo) {
            $coverageInfo = [PSCustomObject]@{
                Command = ''; ExitCode = $null; Enforced = $false
                Reason = "coverage adapter not implemented for type '$Type'"
            }
        }
        # Coverage floor: enforce only when the project commits its own
        # coverage-baseline.json. Never invent a target.
        if ($Coverage -and $null -ne $coverageInfo -and $coverageInfo.PSObject.Properties['LineRate'] -and $null -ne $coverageInfo.LineRate) {
            $floor = Get-CoverageFloor -ProjectRoot $ProjectDir
            if ($null -ne $floor) {
                $coverageInfo.Enforced = $true
                if ([double]$coverageInfo.LineRate -lt [double]$floor) {
                    Write-Host ("FAILED: coverage {0:P1} below floor {1:P1}" -f [double]$coverageInfo.LineRate, [double]$floor) -ForegroundColor Red
                    $exitCode = 1
                }
            }
        }
        $runResult = New-TestRunResult -Project $ProjectDir -Type $Type -Command $commandText `
            -ExitCode $exitCode -Output $capturedOutput -DurationSeconds $durationSeconds `
            -SkipReason $skipReason -Counts $counts -Coverage $coverageInfo -FailedTests $failedTestNames -StartedAt $startedAt

        if (Get-Command Get-SkipBudget -ErrorAction SilentlyContinue) {
            $skipBudget = Get-SkipBudget -ProjectRoot $ProjectDir
            if ($null -ne $skipBudget) {
                $skipBudgetResult = Test-SkipBudget -RunResult $runResult -Budget $skipBudget
                if (-not $skipBudgetResult.Passed) {
                    Write-Host "FAILED: skip budget: $($skipBudgetResult.Reason)" -ForegroundColor Red
                    $exitCode = 1
                    $runResult.ExitCode = 1
                }
            }
        }

        $script:LastTestRunResult = $runResult
        if ($ReportPath -and -not $NoReport) {
            try {
                $reportPaths = Write-TestRunReport -Result $runResult -Directory $ReportPath
                Write-Host ("[GTEST] report: {0}" -f $reportPaths.JsonPath)
            } catch {
                Write-Host ("[GTEST] report: FAILED - {0}" -f $_.Exception.Message) -ForegroundColor Yellow
            }
        }
        Write-Host "=== Exit code: $exitCode ==="
    }
    return $exitCode
}

function Get-LastTestRunResult {
    [CmdletBinding()]
    param()
    if ($null -eq $script:LastTestRunResult) { return $null }
    return $script:LastTestRunResult
}

function Start-GTest {
    [CmdletBinding()]
    param(
        [string]$Project = '',
        [string]$Type = '',
        [switch]$NonInteractive,
        [string]$ReportPath = '',
        [switch]$NoReport,
        [switch]$Coverage
    )
    $exitCode = 0
    try {
        $proj = $Project
        if ([string]::IsNullOrWhiteSpace($proj)) { $proj = (Get-Location).Path }
        $exitCode = Invoke-ProjectTests -ProjectDir $proj -Type $Type -NonInteractive:$NonInteractive -ReportPath $ReportPath -NoReport:$NoReport -Coverage:$Coverage
    } catch {
        Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red
        $exitCode = 1
    }
    return $exitCode
}

function Test-GTestPlugin {
    <#
    .SYNOPSIS
        Validate that a plugin module follows the gtest plugin contract.
    .DESCRIPTION
        A valid plugin may export any subset of: Get-CustomProjectType,
        Invoke-PluginProjectTests. At least one must be present. Returns
        $true when valid.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $false }
    try {
        $mod = Import-Module $Path -Force -PassThru -ErrorAction Stop
        $exports = @($mod.ExportedCommands.Keys)
        $valid = ($exports -contains 'Get-CustomProjectType') -or ($exports -contains 'Invoke-PluginProjectTests')
        Remove-Module $mod -ErrorAction SilentlyContinue
        return $valid
    } catch { return $false }
}

function Test-PluginManifest {
    <#
    .SYNOPSIS
        Validate a plugin directory's manifest (plugin.json) if present.
    .DESCRIPTION
        A plugin directory may contain plugin.json with name/version. If absent,
        the module file alone is validated via Test-GTestPlugin. Returns $true
        when valid (manifest optional but validated when present).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    if (Test-Path -LiteralPath $Path -PathType Container) {
        $manifest = Join-Path $Path 'plugin.json'
        if (Test-Path -LiteralPath $manifest -PathType Leaf) {
            try {
                $j = Get-Content -LiteralPath $manifest -Raw -Encoding UTF8 | ConvertFrom-Json
                if ([string]::IsNullOrWhiteSpace($j.name)) { return $false }
                if ($null -eq $j.version) { return $false }
                # semver: major.minor.patch (optional pre-release/build)
                if ([string]$j.version -notmatch '^\d+\.\d+\.\d+(-[0-9A-Za-z.-]+)?(\+[0-9A-Za-z.-]+)?$') { return $false }
            } catch { return $false }
        }
        $psm1 = Get-ChildItem -LiteralPath $Path -Filter '*.psm1' -File -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($psm1) { return (Test-GTestPlugin -Path $psm1.FullName) }
        return $true
    }
    if (Test-Path -LiteralPath $Path -PathType Leaf) { return (Test-GTestPlugin -Path $Path) }
    return $false
}

Export-ModuleMember -Function @('Get-ProjectTestType', 'Invoke-ProjectTests', 'Start-GTest', 'Test-ToolReady', 'Get-LastTestRunResult', 'Test-GTestPlugin', 'Test-PluginManifest')
