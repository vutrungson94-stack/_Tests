#Requires -Version 5.1
#Requires -Module Pester

<#
.SYNOPSIS
    Tests for the normalized test-result schema and report writers.
.DESCRIPTION
    Pins the parsers and the anti-fabrication rule: when a toolchain's output
    has no recognizable summary, CountsParsed must be false. The JUnit/JSON
    writers must still emit the run's exit code and skip reason.
#>

Set-StrictMode -Version 1.0

Describe 'TestReport - output parsers' {
    BeforeAll {
        $reportModule = Join-Path (Split-Path -Parent $PSScriptRoot) 'Modules/TestReport.psm1'
        Import-Module $reportModule -Force -Global -DisableNameChecking -ErrorAction Stop
        $script:tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('gtest-report-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
        $null = New-Item -ItemType Directory -Path $script:tempRoot -Force
    }

    AfterAll {
        if (Test-Path -LiteralPath $script:tempRoot) {
            Remove-Item -LiteralPath $script:tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'parses the dotnet test summary and sums multiple projects' {
        $output = @'
Passed!  - Failed:     0, Passed:     3, Skipped:     1, Total:     4, Duration: 12 ms
Passed!  - Failed:     1, Passed:     2, Skipped:     0, Total:     3, Duration: 9 ms
'@
        $counts = ConvertFrom-DotnetTestOutput -Output $output
        $counts.Parsed | Should -BeTrue
        $counts.Passed | Should -Be 5
        $counts.Failed | Should -Be 1
        $counts.Skipped | Should -Be 1
        $counts.Total | Should -Be 7
    }

    It 'parses Node TAP counts' {
        $output = @'
# tests 3
# pass 2
# fail 1
# skipped 0
'@
        $counts = ConvertFrom-NodeTestOutput -Output $output
        $counts.Parsed | Should -BeTrue
        $counts.Passed | Should -Be 2
        $counts.Failed | Should -Be 1
        $counts.Total | Should -Be 3
    }

    It 'parses the Node spec reporter symbols' {
        $info = [char]0x2139
        $counts = ConvertFrom-NodeTestOutput -Output "$info pass 4`n$info fail 0`n$info tests 4"
        $counts.Parsed | Should -BeTrue
        $counts.Passed | Should -Be 4
        $counts.Total | Should -Be 4
    }

    It 'parses pytest counts and treats errors as failures' {
        $counts = ConvertFrom-PytestOutput -Output '2 passed, 1 failed, 1 skipped, 1 error in 0.12s'
        $counts.Parsed | Should -BeTrue
        $counts.Passed | Should -Be 2
        $counts.Failed | Should -Be 2
        $counts.Skipped | Should -Be 1
        $counts.Total | Should -Be 5
    }

    It 'parses unittest counts' {
        $counts = ConvertFrom-UnittestOutput -Output @'
Ran 3 tests in 0.001s

FAILED (failures=1, errors=1)
'@
        $counts.Parsed | Should -BeTrue
        $counts.Passed | Should -Be 1
        $counts.Failed | Should -Be 2
        $counts.Total | Should -Be 3
    }

    It 'parses the Pester suite total' {
        $counts = ConvertFrom-PesterOutput -Output 'TOTAL: 52 passed, 0 failed, 1 skipped'
        $counts.Parsed | Should -BeTrue
        $counts.Passed | Should -Be 52
        $counts.Failed | Should -Be 0
        $counts.Skipped | Should -Be 1
        $counts.Total | Should -Be 53
    }

    It 'parses Go verbose results' {
        $output = @'
--- PASS: TestAdd (0.00s)
--- PASS: TestSub (0.00s)
--- FAIL: TestDiv (0.00s)
--- SKIP: TestSlow (0.00s)
'@
        $counts = ConvertFrom-GoTestOutput -Output $output
        $counts.Parsed | Should -BeTrue
        $counts.Passed | Should -Be 2
        $counts.Failed | Should -Be 1
        $counts.Skipped | Should -Be 1
        $counts.Total | Should -Be 4
    }

    It 'parses Cargo and Maven summaries' {
        $cargo = ConvertFrom-CargoTestOutput -Output 'test result: ok. 3 passed; 0 failed; 1 ignored; 0 measured'
        $cargo.Passed | Should -Be 3
        $cargo.Skipped | Should -Be 1

        $maven = ConvertFrom-MavenTestOutput -Output 'Tests run: 4, Failures: 0, Errors: 1, Skipped: 1, Time elapsed: 0.1 s'
        $maven.Passed | Should -Be 2
        $maven.Failed | Should -Be 1
        $maven.Skipped | Should -Be 1
        $maven.Total | Should -Be 4
    }

    It 'does not invent counts when the summary is absent' {
        $counts = ConvertFrom-DotnetTestOutput -Output 'Build succeeded. 0 Warning(s)'
        $counts.Parsed | Should -BeFalse
        $counts.Passed | Should -BeNullOrEmpty

        $result = New-TestRunResult -Project 'x' -Type 'dotnet' -ExitCode 0 -Counts $counts
        $result.CountsParsed | Should -BeFalse
        $result.Passed | Should -BeNullOrEmpty
    }

    It 'detects a toolchain that exits 0 without running tests' {
        Test-NoTestsRanOutput -Output 'No test is available in C:\x\Tests.dll' | Should -BeTrue
        Test-NoTestsRanOutput -Output 'no tests ran in 0.01s' | Should -BeTrue
        Test-NoTestsRanOutput -Output 'All 3 tests passed' | Should -BeFalse
        Test-NoTestsRanOutput -Output '' | Should -BeFalse
    }

    It 'parses Cobertura and Python coverage artifacts' {
        $coberturaPath = Join-Path $script:tempRoot 'coverage.cobertura.xml'
        Set-Content -LiteralPath $coberturaPath -Encoding UTF8 -Value '<coverage line-rate="0.85" branch-rate="0.70" lines-covered="85" lines-valid="100" />'
        $cobertura = ConvertFrom-CoberturaCoverage -Path $coberturaPath
        $cobertura.Parsed | Should -BeTrue
        $cobertura.LineRate | Should -Be 0.85
        $cobertura.BranchRate | Should -Be 0.70
        $cobertura.LinesCovered | Should -Be 85

        $pythonPath = Join-Path $script:tempRoot 'coverage.json'
        Set-Content -LiteralPath $pythonPath -Encoding UTF8 -Value '{"totals":{"percent_covered":82.5,"covered_lines":66,"num_statements":80}}'
        $python = ConvertFrom-PythonCoverageJson -Path $pythonPath
        $python.Parsed | Should -BeTrue
        $python.LineRate | Should -Be 0.825
        $python.LinesCovered | Should -Be 66

        $coverletPath = Join-Path $script:tempRoot 'coverlet.json'
        Set-Content -LiteralPath $coverletPath -Encoding UTF8 -Value '{"summary":{"line":0.9,"branch":0.8}}'
        $coverlet = Get-CoverageFromArtifact -Path $coverletPath
        $coverlet.Parsed | Should -BeTrue
        $coverlet.LineRate | Should -Be 0.9
        $coverlet.BranchRate | Should -Be 0.8
    }

    It 'routes python parsing through pytest first, then unittest' {
        $pytest = Get-TestCountsFromOutput -Type python -Output '1 passed in 0.01s'
        $pytest.Parsed | Should -BeTrue
        $pytest.Passed | Should -Be 1

        $unittest = Get-TestCountsFromOutput -Type python -Output "Ran 2 tests in 0.001s`n`nOK"
        $unittest.Parsed | Should -BeTrue
        $unittest.Passed | Should -Be 2
    }
}

Describe 'TestReport - JSON and JUnit writers' {
    BeforeAll {
        $reportModule = Join-Path (Split-Path -Parent $PSScriptRoot) 'Modules/TestReport.psm1'
        Import-Module $reportModule -Force -Global -DisableNameChecking -ErrorAction Stop
        $script:outDir = Join-Path ([System.IO.Path]::GetTempPath()) ('gtest-junit-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
        $null = New-Item -ItemType Directory -Path $script:outDir -Force
    }

    AfterAll {
        if (Test-Path -LiteralPath $script:outDir) {
            Remove-Item -LiteralPath $script:outDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'writes a JSON summary and a JUnit failure element for a red run' {
        $counts = [PSCustomObject]@{ Parsed = $true; Passed = 5; Failed = 1; Skipped = 0; Total = 6 }
        $result = New-TestRunResult -Project (Join-Path $script:outDir 'sample-project') -Type 'node' `
            -Command 'npm test' -ExitCode 1 -Output 'AssertionError: expected 1 to equal 2' `
            -DurationSeconds 1.25 -Counts $counts
        $paths = Write-TestRunReport -Result $result -Directory $script:outDir

        Test-Path -LiteralPath $paths.JsonPath | Should -BeTrue
        Test-Path -LiteralPath $paths.XmlPath | Should -BeTrue

        $json = Get-Content -LiteralPath $paths.JsonPath -Raw | ConvertFrom-Json
        $json.counts.passed | Should -Be 5
        $json.counts.failed | Should -Be 1
        $json.counts.parsed | Should -BeTrue
        $json.exitCode | Should -Be 1

        [xml]$xml = Get-Content -LiteralPath $paths.XmlPath -Raw
        $xml.testsuites.testsuite.tests | Should -Be '6'
        $xml.testsuites.testsuite.failures | Should -Be '1'
        $xml.testsuites.testsuite.testcase.failure | Should -Not -BeNullOrEmpty
        $xml.testsuites.testsuite.testcase.failure.message | Should -Match 'exit code 1'
    }

    It 'records a skip reason instead of a failure' {
        $result = New-TestRunResult -Project (Join-Path $script:outDir 'skipped-project') -Type 'dotnet' `
            -ExitCode 0 -SkipReason 'no .NET SDK on this machine'
        $paths = Write-TestRunReport -Result $result -Directory $script:outDir

        $json = Get-Content -LiteralPath $paths.JsonPath -Raw | ConvertFrom-Json
        $json.skipReason | Should -Match 'no .NET SDK'
        $json.counts.parsed | Should -BeFalse

        [xml]$xml = Get-Content -LiteralPath $paths.XmlPath -Raw
        $xml.testsuites.testsuite.skipped | Should -Be '1'
        $xml.testsuites.testsuite.testcase.skipped | Should -Not -BeNullOrEmpty
    }

    It 'records coverage metadata in the JSON report' {
        $coverage = [PSCustomObject]@{ Command = 'npm run coverage'; ExitCode = 0; Enforced = $true; Reason = '' }
        $result = New-TestRunResult -Project (Join-Path $script:outDir 'coverage-project') -Type 'node' `
            -ExitCode 0 -Counts ([PSCustomObject]@{ Parsed = $true; Passed = 2; Failed = 0; Skipped = 0; Total = 2 }) `
            -Coverage $coverage
        $paths = Write-TestRunReport -Result $result -Directory $script:outDir

        $json = Get-Content -LiteralPath $paths.JsonPath -Raw | ConvertFrom-Json
        $json.coverage.enforced | Should -BeTrue
        $json.coverage.command | Should -Be 'npm run coverage'
        $json.coverage.exitCode | Should -Be 0
    }

    It 'uses the exit code as the verdict when counts are unknown' {
        $result = New-TestRunResult -Project (Join-Path $script:outDir 'unknown-project') -Type 'go' -ExitCode 1 -Output 'build failed'
        $paths = Write-TestRunReport -Result $result -Directory $script:outDir

        [xml]$xml = Get-Content -LiteralPath $paths.XmlPath -Raw
        $xml.testsuites.testsuite.failures | Should -Be '1'
        $xml.testsuites.testsuite.testcase.failure | Should -Not -BeNullOrEmpty
    }

    It 'invokes registered custom report writers with the result and directory' {
        $script:writerRan = $false
        $writerName = 'demo-writer-' + [guid]::NewGuid().ToString('N').Substring(0, 8)
        $null = Register-GTestReportWriter -Name $writerName -Writer {
            param($r, $p)
            $script:writerRan = $true
            $outPath = Join-Path $p 'custom-report.txt'
            "custom: $($r.Type) exit=$($r.ExitCode)" | Set-Content -LiteralPath $outPath -Encoding UTF8
            return $outPath
        }
        $result = New-TestRunResult -Project (Join-Path $script:outDir 'writer-project') -Type 'node' -ExitCode 0
        $written = @(Invoke-GTestReportWriters -Result $result -Directory $script:outDir)
        $script:writerRan | Should -BeTrue
        $written.Count | Should -BeGreaterThan 0
        Test-Path -LiteralPath $written[0] -PathType Leaf | Should -BeTrue
    }
}
