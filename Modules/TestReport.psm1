# TestReport.psm1 - normalized test-run results and machine-readable reports.
#
# The runner used to expose only an exit code and console text. A green run had
# no counts, a skip had no machine-readable reason, and CI could not tell a
# 200-test pass from a skipped toolchain. This module owns the result schema,
# the output parsers for each toolchain, and the JSON/JUnit writers.
#
# Parsers never invent counts. When a runner's output does not contain a
# recognizable summary, CountsParsed is false and the exit code remains the
# only verdict. That is deliberate: a fabricated "1 passed" is the same class
# of defect as a vacuous source-validation pass.
Set-StrictMode -Version 1.0

function New-TestRunResult {
    <#
    .SYNOPSIS
        Build the normalized result object for one project test run.
    #>
    param(
        [string]$Project = '',
        [string]$Type = '',
        [string]$Command = '',
        [int]$ExitCode = 0,
        [string]$Output = '',
        [double]$DurationSeconds = 0,
        [string]$SkipReason = '',
        $Counts = $null,
        $Coverage = $null,
        [string[]]$FailedTests = @(),
        [datetime]$StartedAt = (Get-Date)
    )

    $parsed = $false
    $passed = $null; $failed = $null; $skipped = $null; $total = $null
    if ($null -ne $Counts) {
        if ($Counts.PSObject.Properties['Parsed'] -and $Counts.Parsed) { $parsed = $true }
        if ($Counts.PSObject.Properties['Passed']) { $passed = $Counts.Passed }
        if ($Counts.PSObject.Properties['Failed']) { $failed = $Counts.Failed }
        if ($Counts.PSObject.Properties['Skipped']) { $skipped = $Counts.Skipped }
        if ($Counts.PSObject.Properties['Total']) { $total = $Counts.Total }
    }

    return [PSCustomObject]@{
        SchemaVersion   = 1
        Project         = $Project
        Type            = $Type
        Command         = $Command
        StartedAt       = $StartedAt.ToString('o')
        DurationSeconds = [math]::Round([double]$DurationSeconds, 3)
        ExitCode        = [int]$ExitCode
        Passed          = $passed
        Failed          = $failed
        Skipped         = $skipped
        Total           = $total
        CountsParsed    = $parsed
        FailedTests     = @($FailedTests)
        SkipReason      = $SkipReason
        Output          = $Output
        Coverage        = $Coverage
    }
}

function Get-LastRegexNumber {
    <#
    .SYNOPSIS
        Return the last integer captured by a regex, or $null when absent.
    #>
    param(
        [string]$Text = '',
        [Parameter(Mandatory)][string]$Pattern
    )
    $matches = [regex]::Matches($Text, $Pattern)
    if ($matches.Count -eq 0) { return $null }
    return [int]$matches[$matches.Count - 1].Groups[1].Value
}

function Test-NoTestsRanOutput {
    <#
    .SYNOPSIS
        Detect a toolchain message that says it discovered zero tests.
    .DESCRIPTION
        A zero exit code from a test command is not evidence that tests ran.
        VSTest prints "No test is available" and exits 0; pytest prints
        "no tests ran" and exits 5. The runner must never record the first
        case as a pass.
    #>
    param([string]$Output = '')
    if (-not $Output) { return $false }
    return [bool]($Output -match '(?im)(No test is available|No tests found|No test matches|no tests ran|Total tests:\s*0\b)')
}

function ConvertFrom-DotnetTestOutput {
    param([string]$Output = '')
    $matches = [regex]::Matches($Output, 'Failed:\s*(\d+),\s*Passed:\s*(\d+),\s*Skipped:\s*(\d+),\s*Total:\s*(\d+)')
    if ($matches.Count -eq 0) {
        return [PSCustomObject]@{ Parsed = $false; Passed = $null; Failed = $null; Skipped = $null; Total = $null }
    }
    $failed = 0; $passed = 0; $skipped = 0; $total = 0
    foreach ($match in $matches) {
        $failed += [int]$match.Groups[1].Value
        $passed += [int]$match.Groups[2].Value
        $skipped += [int]$match.Groups[3].Value
        $total += [int]$match.Groups[4].Value
    }
    return [PSCustomObject]@{ Parsed = $true; Passed = $passed; Failed = $failed; Skipped = $skipped; Total = $total }
}

function ConvertFrom-NodeTestOutput {
    param([string]$Output = '')
    $passed = Get-LastRegexNumber -Text $Output -Pattern '(?m)^[#\u2139]\s*pass\s+(\d+)'
    $failed = Get-LastRegexNumber -Text $Output -Pattern '(?m)^[#\u2139]\s*fail\s+(\d+)'
    $skipped = Get-LastRegexNumber -Text $Output -Pattern '(?m)^[#\u2139]\s*skipped\s+(\d+)'
    $total = Get-LastRegexNumber -Text $Output -Pattern '(?m)^[#\u2139]\s*tests\s+(\d+)'
    $parsed = ($null -ne $passed -or $null -ne $failed -or $null -ne $total)
    if (-not $parsed) {
        return [PSCustomObject]@{ Parsed = $false; Passed = $null; Failed = $null; Skipped = $null; Total = $null }
    }
    if ($null -eq $total) { $total = [int](([int]$passed) + ([int]$failed) + ([int]$skipped)) }
    return [PSCustomObject]@{ Parsed = $true; Passed = $passed; Failed = $failed; Skipped = $skipped; Total = $total }
}

function ConvertFrom-PytestOutput {
    param([string]$Output = '')
    $passed = Get-LastRegexNumber -Text $Output -Pattern '(\d+)\s+passed'
    $failed = Get-LastRegexNumber -Text $Output -Pattern '(\d+)\s+failed'
    $skipped = Get-LastRegexNumber -Text $Output -Pattern '(\d+)\s+skipped'
    $errors = Get-LastRegexNumber -Text $Output -Pattern '(\d+)\s+errors?'
    $noTests = $Output -match 'no tests ran'

    if ($null -eq $passed -and $null -eq $failed -and $null -eq $skipped -and $null -eq $errors -and -not $noTests) {
        return [PSCustomObject]@{ Parsed = $false; Passed = $null; Failed = $null; Skipped = $null; Total = $null }
    }

    $passedCount = if ($null -ne $passed) { [int]$passed } else { 0 }
    $failedCount = if ($null -ne $failed) { [int]$failed } else { 0 }
    if ($null -ne $errors) { $failedCount += [int]$errors }
    $skippedCount = if ($null -ne $skipped) { [int]$skipped } else { 0 }
    $total = $passedCount + $failedCount + $skippedCount
    return [PSCustomObject]@{ Parsed = $true; Passed = $passedCount; Failed = $failedCount; Skipped = $skippedCount; Total = $total }
}

function ConvertFrom-UnittestOutput {
    param([string]$Output = '')
    $run = Get-LastRegexNumber -Text $Output -Pattern 'Ran\s+(\d+)\s+tests?'
    if ($null -eq $run) {
        return [PSCustomObject]@{ Parsed = $false; Passed = $null; Failed = $null; Skipped = $null; Total = $null }
    }
    $failed = 0
    $failureMatch = [regex]::Match($Output, 'FAILED\s+\(failures=(\d+)(?:,\s*errors=(\d+))?\)')
    if ($failureMatch.Success) {
        $failed += [int]$failureMatch.Groups[1].Value
        if ($failureMatch.Groups[2].Success) { $failed += [int]$failureMatch.Groups[2].Value }
    }
    $passed = [math]::Max(0, ([int]$run - $failed))
    return [PSCustomObject]@{ Parsed = $true; Passed = $passed; Failed = $failed; Skipped = 0; Total = [int]$run }
}

function ConvertFrom-PesterOutput {
    param([string]$Output = '')
    $summary = [regex]::Matches($Output, 'TOTAL:\s*(\d+)\s+passed,\s*(\d+)\s+failed,\s*(\d+)\s+skipped')
    if ($summary.Count -gt 0) {
        $last = $summary[$summary.Count - 1]
        $passed = [int]$last.Groups[1].Value
        $failed = [int]$last.Groups[2].Value
        $skipped = [int]$last.Groups[3].Value
        return [PSCustomObject]@{ Parsed = $true; Passed = $passed; Failed = $failed; Skipped = $skipped; Total = ($passed + $failed + $skipped) }
    }
    $groups = [regex]::Matches($Output, '__SUITE__\s+files=\d+\s+passed=(\d+)\s+failed=(\d+)\s+skipped=(\d+)')
    if ($groups.Count -gt 0) {
        $passed = 0; $failed = 0; $skipped = 0
        foreach ($match in $groups) {
            $passed += [int]$match.Groups[1].Value
            $failed += [int]$match.Groups[2].Value
            $skipped += [int]$match.Groups[3].Value
        }
        return [PSCustomObject]@{ Parsed = $true; Passed = $passed; Failed = $failed; Skipped = $skipped; Total = ($passed + $failed + $skipped) }
    }
    return [PSCustomObject]@{ Parsed = $false; Passed = $null; Failed = $null; Skipped = $null; Total = $null }
}

function ConvertFrom-CargoTestOutput {
    param([string]$Output = '')
    $matches = [regex]::Matches($Output, 'test result:.*?(\d+) passed;\s*(\d+) failed;\s*(\d+) ignored')
    if ($matches.Count -eq 0) {
        return [PSCustomObject]@{ Parsed = $false; Passed = $null; Failed = $null; Skipped = $null; Total = $null }
    }
    $passed = 0; $failed = 0; $skipped = 0
    foreach ($match in $matches) {
        $passed += [int]$match.Groups[1].Value
        $failed += [int]$match.Groups[2].Value
        $skipped += [int]$match.Groups[3].Value
    }
    return [PSCustomObject]@{ Parsed = $true; Passed = $passed; Failed = $failed; Skipped = $skipped; Total = ($passed + $failed + $skipped) }
}

function ConvertFrom-MavenTestOutput {
    param([string]$Output = '')
    $matches = [regex]::Matches($Output, 'Tests run:\s*(\d+),\s*Failures:\s*(\d+),\s*Errors:\s*(\d+),\s*Skipped:\s*(\d+)')
    if ($matches.Count -eq 0) {
        return [PSCustomObject]@{ Parsed = $false; Passed = $null; Failed = $null; Skipped = $null; Total = $null }
    }
    $total = 0; $failed = 0; $skipped = 0
    foreach ($match in $matches) {
        $total += [int]$match.Groups[1].Value
        $failed += [int]$match.Groups[2].Value + [int]$match.Groups[3].Value
        $skipped += [int]$match.Groups[4].Value
    }
    $passed = [math]::Max(0, ($total - $failed - $skipped))
    return [PSCustomObject]@{ Parsed = $true; Passed = $passed; Failed = $failed; Skipped = $skipped; Total = $total }
}

function ConvertFrom-GoTestOutput {
    param([string]$Output = '')
    $passed = ([regex]::Matches($Output, '(?m)^\s*--- PASS:')).Count
    $failed = ([regex]::Matches($Output, '(?m)^\s*--- FAIL:')).Count
    $skipped = ([regex]::Matches($Output, '(?m)^\s*--- SKIP:')).Count
    $parsed = (($passed + $failed + $skipped) -gt 0)
    if (-not $parsed) {
        return [PSCustomObject]@{ Parsed = $false; Passed = $null; Failed = $null; Skipped = $null; Total = $null }
    }
    return [PSCustomObject]@{ Parsed = $true; Passed = $passed; Failed = $failed; Skipped = $skipped; Total = ($passed + $failed + $skipped) }
}

function Get-TestCountsFromOutput {
    <#
    .SYNOPSIS
        Parse a toolchain's console summary into normalized counts.
    #>
    param(
        [Parameter(Mandatory)][string]$Type,
        [string]$Output = ''
    )
    switch ($Type) {
        'dotnet' { return ConvertFrom-DotnetTestOutput -Output $Output }
        'node' { return ConvertFrom-NodeTestOutput -Output $Output }
        'python' {
            $pytest = ConvertFrom-PytestOutput -Output $Output
            if ($pytest.Parsed) { return $pytest }
            return ConvertFrom-UnittestOutput -Output $Output
        }
        'powershell' { return ConvertFrom-PesterOutput -Output $Output }
        'go' { return ConvertFrom-GoTestOutput -Output $Output }
        'rust' { return ConvertFrom-CargoTestOutput -Output $Output }
        'java-maven' { return ConvertFrom-MavenTestOutput -Output $Output }
        default {
            return [PSCustomObject]@{ Parsed = $false; Passed = $null; Failed = $null; Skipped = $null; Total = $null }
        }
    }
}

function ConvertFrom-CoberturaCoverage {
    <#
    .SYNOPSIS
        Parse line/branch rates from a Cobertura XML coverage file.
    #>
    param([Parameter(Mandatory)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        return [PSCustomObject]@{ Parsed = $false; LineRate = $null; BranchRate = $null; LinesCovered = $null; LinesValid = $null }
    }
    try {
        [xml]$document = Get-Content -LiteralPath $Path -Raw -Encoding UTF8
        $coverage = $document.coverage
        if ($null -eq $coverage) { return [PSCustomObject]@{ Parsed = $false; LineRate = $null; BranchRate = $null; LinesCovered = $null; LinesValid = $null } }
        return [PSCustomObject]@{
            Parsed = $true
            LineRate = [double]$coverage.'line-rate'
            BranchRate = [double]$coverage.'branch-rate'
            LinesCovered = $(if ($coverage.'lines-covered') { [int]$coverage.'lines-covered' } else { $null })
            LinesValid = $(if ($coverage.'lines-valid') { [int]$coverage.'lines-valid' } else { $null })
        }
    } catch {
        return [PSCustomObject]@{ Parsed = $false; LineRate = $null; BranchRate = $null; LinesCovered = $null; LinesValid = $null }
    }
}

function ConvertFrom-PythonCoverageJson {
    <#
    .SYNOPSIS
        Parse coverage.py JSON totals or a coverlet JSON summary.
    #>
    param([Parameter(Mandatory)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        return [PSCustomObject]@{ Parsed = $false; LineRate = $null; BranchRate = $null; LinesCovered = $null; LinesValid = $null }
    }
    try {
        $json = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($json.PSObject.Properties['totals'] -and $json.totals) {
            $percent = [double]$json.totals.percent_covered / 100.0
            return [PSCustomObject]@{
                Parsed = $true; LineRate = $percent; BranchRate = $null
                LinesCovered = $(if ($json.totals.PSObject.Properties['covered_lines']) { [int]$json.totals.covered_lines } else { $null })
                LinesValid = $(if ($json.totals.PSObject.Properties['num_statements']) { [int]$json.totals.num_statements } else { $null })
            }
        }
        if ($json.PSObject.Properties['summary'] -and $json.summary) {
            return [PSCustomObject]@{
                Parsed = $true
                LineRate = $(if ($json.summary.PSObject.Properties['line']) { [double]$json.summary.line } else { $null })
                BranchRate = $(if ($json.summary.PSObject.Properties['branch']) { [double]$json.summary.branch } else { $null })
                LinesCovered = $null; LinesValid = $null
            }
        }
    } catch { }
    return [PSCustomObject]@{ Parsed = $false; LineRate = $null; BranchRate = $null; LinesCovered = $null; LinesValid = $null }
}

function Get-CoverageFromArtifact {
    <#
    .SYNOPSIS
        Pick a coverage parser from the artifact extension/content.
    #>
    param([Parameter(Mandatory)][string]$Path)

    if ($Path -match '\.xml$') { return ConvertFrom-CoberturaCoverage -Path $Path }
    if ($Path -match '\.json$') { return ConvertFrom-PythonCoverageJson -Path $Path }
    return [PSCustomObject]@{ Parsed = $false; LineRate = $null; BranchRate = $null; LinesCovered = $null; LinesValid = $null }
}

function Invoke-CapturedCommand {
    <#
    .SYNOPSIS
        Run a native command, stream its output, and return the output plus exit code.
    #>
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [string[]]$Arguments = @(),
        [string]$WorkingDirectory = '',
        [switch]$Quiet
    )
    $started = Get-Date
    $lines = New-Object System.Collections.Generic.List[string]
    $exitCode = 1
    $pushed = $false
    try {
        if ($WorkingDirectory) {
            Push-Location -LiteralPath $WorkingDirectory
            $pushed = $true
        }
        & $FilePath @Arguments 2>&1 | ForEach-Object {
            $line = [string]$_
            $lines.Add($line)
            if (-not $Quiet) { Write-Host $line }
        }
        $exitCode = [int]$LASTEXITCODE
    } catch {
        $message = $_.Exception.Message
        $lines.Add($message)
        if (-not $Quiet) { Write-Host $message -ForegroundColor Red }
        $exitCode = 1
    } finally {
        if ($pushed) { Pop-Location }
    }
    return [PSCustomObject]@{
        ExitCode        = $exitCode
        Output          = ($lines -join [Environment]::NewLine)
        DurationSeconds = [math]::Round(((Get-Date) - $started).TotalSeconds, 3)
    }
}

function ConvertTo-TestRunJson {
    <#
    .SYNOPSIS
        Project a run result into the stable JSON schema used by reports and -Json.
    #>
    param([Parameter(Mandatory)]$Result)

    $outputText = [string]$Result.Output
    if ($outputText.Length -gt 20000) {
        $outputText = $outputText.Substring($outputText.Length - 20000)
    }

    return [PSCustomObject]@{
        schemaVersion   = 1
        project         = $Result.Project
        type            = $Result.Type
        command         = $Result.Command
        startedAt       = $Result.StartedAt
        durationSeconds = $Result.DurationSeconds
        exitCode        = $Result.ExitCode
        counts          = [PSCustomObject]@{
            passed  = $Result.Passed
            failed  = $Result.Failed
            skipped = $Result.Skipped
            total   = $Result.Total
            parsed  = $Result.CountsParsed
        }
        skipReason      = $Result.SkipReason
        coverage        = $Result.Coverage
        output          = $outputText
    }
}

function Write-TestRunReport {
    <#
    .SYNOPSIS
        Write one JSON summary and one JUnit XML file for a test run.
    .DESCRIPTION
        Counts are written as measured. When the runner's output could not be
        parsed, CountsParsed is false and the JUnit file carries one aggregate
        testcase whose verdict is the process exit code.
    #>
    param(
        [Parameter(Mandatory)]$Result,
        [Parameter(Mandatory)][string]$Directory
    )

    if (-not (Test-Path -LiteralPath $Directory -PathType Container)) {
        $null = New-Item -ItemType Directory -Path $Directory -Force
    }

    $leaf = if ($Result.Project) { Split-Path -Leaf $Result.Project } else { 'project' }
    $leaf = ($leaf -replace '[^A-Za-z0-9._-]', '_')
    if (-not $leaf) { $leaf = 'project' }
    $stamp = (Get-Date).ToString('yyyyMMdd-HHmmss-fff')
    $baseName = "gtest-$leaf-$stamp"
    $jsonPath = Join-Path $Directory "$baseName.json"
    $xmlPath = Join-Path $Directory "$baseName.xml"

    $jsonObject = ConvertTo-TestRunJson -Result $Result
    $outputText = [string]$jsonObject.output
    $jsonObject | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $jsonPath -Encoding UTF8

    $tests = 1
    if ($Result.CountsParsed -and $null -ne $Result.Total -and [int]$Result.Total -gt 0) {
        $tests = [int]$Result.Total
    }
    $failures = 0
    if ($Result.CountsParsed -and $null -ne $Result.Failed) {
        $failures = [int]$Result.Failed
    } elseif ($Result.ExitCode -ne 0) {
        $failures = 1
    }
    $skippedCount = 0
    if ($Result.CountsParsed -and $null -ne $Result.Skipped) {
        $skippedCount = [int]$Result.Skipped
    } elseif ($Result.SkipReason) {
        $skippedCount = 1
    }

    $settings = New-Object System.Xml.XmlWriterSettings
    $settings.Indent = $true
    $settings.Encoding = New-Object System.Text.UTF8Encoding($false)
    $writer = [System.Xml.XmlWriter]::Create($xmlPath, $settings)
    try {
        $writer.WriteStartDocument()
        $writer.WriteStartElement('testsuites')
        $writer.WriteStartElement('testsuite')
        $writer.WriteAttributeString('name', "gtest $($Result.Type)")
        $writer.WriteAttributeString('tests', [string]$tests)
        $writer.WriteAttributeString('failures', [string]$failures)
        $writer.WriteAttributeString('errors', '0')
        $writer.WriteAttributeString('skipped', [string]$skippedCount)
        $writer.WriteAttributeString('time', [string]$Result.DurationSeconds)

        $writer.WriteStartElement('properties')
        foreach ($pair in @(
                @('project', [string]$Result.Project),
                @('command', [string]$Result.Command),
                @('exitCode', [string]$Result.ExitCode),
                @('countsParsed', [string]$Result.CountsParsed))) {
            $writer.WriteStartElement('property')
            $writer.WriteAttributeString('name', $pair[0])
            $writer.WriteAttributeString('value', $pair[1])
            $writer.WriteEndElement()
        }
        if ($null -ne $Result.Coverage) {
            foreach ($pair in @(
                    @('coverageEnforced', [string]$Result.Coverage.Enforced),
                    @('coverageCommand', [string]$Result.Coverage.Command))) {
                $writer.WriteStartElement('property')
                $writer.WriteAttributeString('name', $pair[0])
                $writer.WriteAttributeString('value', $pair[1])
                $writer.WriteEndElement()
            }
        }
        $writer.WriteEndElement()

        $writer.WriteStartElement('testcase')
        $writer.WriteAttributeString('name', "$($Result.Type) run")
        $writer.WriteAttributeString('classname', $leaf)
        $writer.WriteAttributeString('time', [string]$Result.DurationSeconds)
        if ($Result.SkipReason) {
            $writer.WriteStartElement('skipped')
            $writer.WriteAttributeString('message', $Result.SkipReason)
            $writer.WriteEndElement()
        } elseif ($Result.ExitCode -ne 0) {
            $writer.WriteStartElement('failure')
            $writer.WriteAttributeString('message', "exit code $($Result.ExitCode)")
            $failureText = $outputText
            if ($failureText.Length -gt 4000) { $failureText = $failureText.Substring($failureText.Length - 4000) }
            $writer.WriteString($failureText)
            $writer.WriteEndElement()
        }
        $writer.WriteEndElement()

        $writer.WriteEndElement()
        $writer.WriteEndElement()
        $writer.WriteEndDocument()
    } finally {
        $writer.Dispose()
    }

    return [PSCustomObject]@{ JsonPath = $jsonPath; XmlPath = $xmlPath; BaseName = $baseName }
}


$script:GTestReportWriters = [System.Collections.Generic.List[object]]::new()

function Register-GTestReportWriter {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][scriptblock]$Writer
    )
    $entry = New-Object -TypeName PSObject
    Add-Member -InputObject $entry -NotePropertyName Name -NotePropertyValue $Name
    Add-Member -InputObject $entry -NotePropertyName Writer -NotePropertyValue $Writer
    $script:GTestReportWriters.Add($entry)
    return $Name
}

function Get-GTestReportWriters {
    return @($script:GTestReportWriters)
}

function Invoke-GTestReportWriters {
    <#
    .SYNOPSIS
        Run every registered custom report writer for one run result.
    .DESCRIPTION
        Writers are registered with Register-GTestReportWriter and receive
        (Result, Directory). A writer that throws is reported and skipped; it
        never fails the run. Returns the list of writer outputs (paths/strings)
        so the caller can print them.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Result,
        [Parameter(Mandatory)][string]$Directory
    )
    $written = @()
    foreach ($w in @(Get-GTestReportWriters)) {
        try {
            $out = & $w.Writer $Result $Directory
            if ($null -ne $out -and "$out".Trim()) { $written += [string]$out }
        } catch {
            Write-Host ("[GTEST] report-writer '{0}' failed: {1}" -f $w.Name, $_.Exception.Message) -ForegroundColor Yellow
        }
    }
    return @($written)
}

Export-ModuleMember -Function @(
    'New-TestRunResult',
    'Get-TestCountsFromOutput',
    'Test-NoTestsRanOutput',
    'ConvertFrom-DotnetTestOutput',
    'ConvertFrom-NodeTestOutput',
    'ConvertFrom-PytestOutput',
    'ConvertFrom-UnittestOutput',
    'ConvertFrom-PesterOutput',
    'ConvertFrom-CargoTestOutput',
    'ConvertFrom-MavenTestOutput',
    'ConvertFrom-GoTestOutput',
    'ConvertTo-TestRunJson',
    'ConvertFrom-CoberturaCoverage',
    'ConvertFrom-PythonCoverageJson',
    'Get-CoverageFromArtifact',
    'Invoke-CapturedCommand',
    'Write-TestRunReport',
    'Register-GTestReportWriter',
    'Get-GTestReportWriters',
    'Invoke-GTestReportWriters'
)
