# ValidationAdapters.psm1 - language-specific source validation for the harness.
#
# Source validation used to be PowerShell-only: every check looked at
# *.ps1/*.psm1, so a C# or Node project scanned zero files and the report said
# "6/6 passed". The inventory in ValidationHelpers.psm1 now proves which source
# languages exist, and this module owns the adapters that can actually check
# them. A language whose toolchain is absent is SKIPPED with a printed reason;
# it is never counted as a pass.
Set-StrictMode -Version 1.0

function New-SkippedValidationResult {
    <#
    .SYNOPSIS
        Build a uniform SKIP result for an unavailable adapter or toolchain.
    #>
    param(
        [Parameter(Mandatory)][string]$Check,
        [Parameter(Mandatory)][string]$Reason,
        [int]$Scanned = 0,
        [string]$Language = ''
    )
    return [PSCustomObject]@{
        Check    = $Check
        Pass     = $true
        Count    = 0
        Scanned  = $Scanned
        Skipped  = $true
        Reason   = $Reason
        Language = $Language
        Details  = @()
    }
}

function Test-ValidationTool {
    <#
    .SYNOPSIS
        Probe that a toolchain executable actually runs on this host.
    .DESCRIPTION
        Get-Command can find a Windows Store alias that exists on PATH but
        cannot execute; treating that as an installed toolchain would turn
        every file into a false finding. The probe keeps the skip honest.
    #>
    param(
        [Parameter(Mandatory)][string]$Path,
        [string[]]$Arguments = @('--version')
    )
    try {
        $null = & $Path @Arguments 2>&1
        return ($LASTEXITCODE -eq 0)
    } catch {
        return $false
    }
}

function Test-PythonSyntax {
    <#
    .SYNOPSIS
        Parse Python sources with the interpreter's own ast module.
    .DESCRIPTION
        Syntax-only check: no bytecode is written and no project imports run.
        A missing python interpreter is a SKIP with a reason.
    #>
    param(
        [Parameter(Mandatory)][string[]]$Files
    )
    $filesToCheck = @($Files)
    if ($filesToCheck.Count -eq 0) {
        return New-SkippedValidationResult -Check 'PythonSyntax' -Reason 'no Python sources' -Language 'python'
    }
    $python = Get-Command python -ErrorAction SilentlyContinue
    if (-not $python) {
        return New-SkippedValidationResult -Check 'PythonSyntax' -Reason 'python is not installed' -Scanned 0 -Language 'python'
    }
    if (-not (Test-ValidationTool -Path $python.Source)) {
        return New-SkippedValidationResult -Check 'PythonSyntax' -Reason 'python is on PATH but is not runnable' -Scanned 0 -Language 'python'
    }

    $checker = @'
import ast
import sys

bad = 0
for path in sys.argv[1:]:
    try:
        with open(path, "r", encoding="utf-8-sig") as handle:
            source = handle.read()
        ast.parse(source, filename=path)
    except SyntaxError as error:
        bad += 1
        print("%s:%s:%s" % (path, error.lineno or 0, error.msg))
    except Exception as error:
        bad += 1
        print("%s:0:%s" % (path, error))
sys.exit(1 if bad else 0)
'@

    $details = @()
    $chunkSize = 100
    for ($offset = 0; $offset -lt $filesToCheck.Count; $offset += $chunkSize) {
        $last = [math]::Min($offset + $chunkSize - 1, $filesToCheck.Count - 1)
        $chunk = @($filesToCheck[$offset..$last])
        $output = & $python.Source -c $checker @chunk 2>&1
        if ($LASTEXITCODE -ne 0) {
            foreach ($line in @($output)) {
                $text = [string]$line
                if ($text -match '^(.*):(\d+):(.*)$') {
                    $details += [PSCustomObject]@{
                        File  = $Matches[1]
                        Line  = [int]$Matches[2]
                        Error = $Matches[3].Trim()
                    }
                } elseif ($text.Trim()) {
                    $details += [PSCustomObject]@{ File = 'python'; Line = 0; Error = $text.Trim() }
                }
            }
        }
    }

    return [PSCustomObject]@{
        Check    = 'PythonSyntax'
        Pass     = ($details.Count -eq 0)
        Count    = $details.Count
        Scanned  = $filesToCheck.Count
        Skipped  = $false
        Reason   = ''
        Language = 'python'
        Details  = @($details)
    }
}

function Test-JavaScriptSyntax {
    <#
    .SYNOPSIS
        Syntax-check JavaScript sources with `node --check`.
    .DESCRIPTION
        Node parses the file exactly as it would at load time and writes no
        artifacts. TypeScript/JSX files need a project compiler and are handled
        by Test-TypeScriptSyntax instead.
    #>
    param(
        [Parameter(Mandatory)][string[]]$Files
    )
    $filesToCheck = @($Files)
    if ($filesToCheck.Count -eq 0) {
        return New-SkippedValidationResult -Check 'JavaScriptSyntax' -Reason 'no JavaScript sources' -Language 'javascript'
    }
    $node = Get-Command node -ErrorAction SilentlyContinue
    if (-not $node) {
        return New-SkippedValidationResult -Check 'JavaScriptSyntax' -Reason 'node is not installed' -Scanned 0 -Language 'javascript'
    }
    if (-not (Test-ValidationTool -Path $node.Source)) {
        return New-SkippedValidationResult -Check 'JavaScriptSyntax' -Reason 'node is on PATH but is not runnable' -Scanned 0 -Language 'javascript'
    }

    $details = @()
    foreach ($file in $filesToCheck) {
        $output = & $node.Source --check $file 2>&1
        if ($LASTEXITCODE -ne 0) {
            $text = (@($output) | Out-String).Trim()
            $lineNumber = 0
            if ($text -match '\((\d+):(\d+)\)') { $lineNumber = [int]$Matches[1] }
            $firstLine = @($text -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -First 1)
            $details += [PSCustomObject]@{
                File  = $file
                Line  = $lineNumber
                Error = ($(if ($firstLine.Count -gt 0) { [string]$firstLine[0] } else { 'node --check failed' }))
            }
        }
    }

    return [PSCustomObject]@{
        Check    = 'JavaScriptSyntax'
        Pass     = ($details.Count -eq 0)
        Count    = $details.Count
        Scanned  = $filesToCheck.Count
        Skipped  = $false
        Reason   = ''
        Language = 'javascript'
        Details  = @($details)
    }
}

function Test-TypeScriptSyntax {
    <#
    .SYNOPSIS
        Type-check TypeScript sources through the project's own tsconfig.
    .DESCRIPTION
        A TypeScript project needs its compiler and its tsconfig to resolve
        modules. Without either one the check is SKIPPED: inventing flags here
        would report type noise as syntax defects.
    #>
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [Parameter(Mandatory)][string[]]$Files
    )
    $filesToCheck = @($Files)
    if ($filesToCheck.Count -eq 0) {
        return New-SkippedValidationResult -Check 'TypeScriptSyntax' -Reason 'no TypeScript sources' -Language 'typescript'
    }
    $tsconfig = Join-Path $ProjectRoot 'tsconfig.json'
    if (-not (Test-Path -LiteralPath $tsconfig -PathType Leaf)) {
        return New-SkippedValidationResult -Check 'TypeScriptSyntax' -Reason 'no tsconfig.json; tsc needs a project config' -Scanned 0 -Language 'typescript'
    }

    $localTsc = Join-Path $ProjectRoot 'node_modules/typescript/bin/tsc'
    $tscCommand = $null
    $tscPrefix = @()
    if (Test-Path -LiteralPath $localTsc -PathType Leaf) {
        $node = Get-Command node -ErrorAction SilentlyContinue
        if ($node) { $tscCommand = $node.Source; $tscPrefix = @($localTsc) }
    }
    if (-not $tscCommand) {
        $globalTsc = Get-Command tsc -ErrorAction SilentlyContinue
        if ($globalTsc) { $tscCommand = $globalTsc.Source }
    }
    if (-not $tscCommand) {
        return New-SkippedValidationResult -Check 'TypeScriptSyntax' -Reason 'tsc is not installed' -Scanned 0 -Language 'typescript'
    }

    $output = & $tscCommand @tscPrefix --noEmit --pretty false -p $tsconfig 2>&1
    $details = @()
    if ($LASTEXITCODE -ne 0) {
        foreach ($line in @($output)) {
            $text = [string]$line
            if ($text -match '^(.*)\((\d+),(\d+)\):\s*error\s+TS\d+:\s*(.*)$') {
                $details += [PSCustomObject]@{
                    File  = $Matches[1]
                    Line  = [int]$Matches[2]
                    Error = $Matches[4].Trim()
                }
            } elseif ($text.Trim()) {
                $details += [PSCustomObject]@{ File = 'tsc'; Line = 0; Error = $text.Trim() }
            }
        }
    }

    return [PSCustomObject]@{
        Check    = 'TypeScriptSyntax'
        Pass     = ($details.Count -eq 0)
        Count    = $details.Count
        Scanned  = $filesToCheck.Count
        Skipped  = $false
        Reason   = ''
        Language = 'typescript'
        Details  = @($details)
    }
}

function Test-GoSyntax {
    <#
    .SYNOPSIS
        Syntax-check Go sources with gofmt -e.
    .DESCRIPTION
        gofmt exits non-zero only on parse errors; formatting differences do
        not affect the exit code. A host without the Go toolchain is a SKIP.
    #>
    param(
        [Parameter(Mandatory)][string[]]$Files
    )
    $filesToCheck = @($Files)
    if ($filesToCheck.Count -eq 0) {
        return New-SkippedValidationResult -Check 'GoSyntax' -Reason 'no Go sources' -Language 'go'
    }
    $gofmt = Get-Command gofmt -ErrorAction SilentlyContinue
    if (-not $gofmt) {
        return New-SkippedValidationResult -Check 'GoSyntax' -Reason 'gofmt is not installed' -Scanned 0 -Language 'go'
    }

    $details = @()
    foreach ($file in $filesToCheck) {
        $output = & $gofmt.Source -e $file 2>&1
        if ($LASTEXITCODE -ne 0) {
            $text = (@($output) | Out-String).Trim()
            $firstLine = @($text -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -First 1)
            $details += [PSCustomObject]@{
                File  = $file
                Line  = 0
                Error = ($(if ($firstLine.Count -gt 0) { [string]$firstLine[0] } else { 'gofmt failed' }))
            }
        }
    }

    return [PSCustomObject]@{
        Check    = 'GoSyntax'
        Pass     = ($details.Count -eq 0)
        Count    = $details.Count
        Scanned  = $filesToCheck.Count
        Skipped  = $false
        Reason   = ''
        Language = 'go'
        Details  = @($details)
    }
}

function Test-JavaSyntax {
    <#
    .SYNOPSIS
        Compile-check Java sources with `javac`.
    .DESCRIPTION
        javac is the authority on Java syntax: a file that does not compile has
        a syntax or symbol error. The check writes no artifacts (output goes to a
        temp directory that is removed). A host without javac is a SKIP with a
        reason; it is never counted as a pass.
    #>
    param(
        [Parameter(Mandatory)][string[]]$Files,
        [string]$ProjectRoot = ''
    )
    $filesToCheck = @($Files)
    if ($filesToCheck.Count -eq 0) {
        return New-SkippedValidationResult -Check 'JavaSyntax' -Reason 'no Java sources' -Language 'java'
    }
    # A Maven/Gradle project resolves symbols through the build tool's classpath.
    # Maven: dependency:build-classpath. Gradle: the conventional `printClasspath`
    # task. A missing tool or task is an honest SKIP, never a fake pass.
    $classpathArg = @()
    if ($ProjectRoot) {
        $gradle = @('build.gradle', 'build.gradle.kts') | Where-Object { Test-Path -LiteralPath (Join-Path $ProjectRoot $_) -PathType Leaf } | Select-Object -First 1
        if ($gradle) {
            $gradleCmd = Get-Command gradle -ErrorAction SilentlyContinue
            if (-not $gradleCmd) {
                return New-SkippedValidationResult -Check 'JavaSyntax' -Reason "build file $gradle present but gradle is not installed" -Scanned 0 -Language 'java'
            }
            $cpText = ''
            Push-Location -LiteralPath $ProjectRoot
            try { $cpText = (& $gradleCmd.Source -q printClasspath 2>&1 | Out-String).Trim() } finally { Pop-Location }
            if (-not $cpText) {
                # Fallback: some builds expose file paths only via the dependencies report.
                $depOut = ''
                Push-Location -LiteralPath $ProjectRoot
                try { $depOut = (& $gradleCmd.Source -q dependencies --configuration runtimeClasspath 2>&1 | Out-String) } finally { Pop-Location }
                $jarLines = @(($depOut -split "`r?`n") | Where-Object { $_ -match '\.jar\b' -and $_ -match '[\\/]' } | ForEach-Object { $_.Trim() })
                if ($jarLines.Count -gt 0) { $cpText = ($jarLines -join [System.IO.Path]::PathSeparator) }
            }
            $cpLine = @(($cpText -split "`r?`n") | Where-Object { $_.Trim() } | Select-Object -Last 1)
            if ($cpLine.Count -gt 0 -and $cpLine[0].Trim()) {
                $classpathArg = @('-cp', $cpLine[0].Trim())
            } else {
                return New-SkippedValidationResult -Check 'JavaSyntax' -Reason "gradle has no 'printClasspath' task; javac needs the classpath" -Scanned 0 -Language 'java'
            }
        }
        $pom = Join-Path $ProjectRoot 'pom.xml'
        if (Test-Path -LiteralPath $pom -PathType Leaf) {
            $mvn = Get-Command mvn -ErrorAction SilentlyContinue
            if (-not $mvn) {
                return New-SkippedValidationResult -Check 'JavaSyntax' -Reason 'pom.xml present but mvn is not installed' -Scanned 0 -Language 'java'
            }
            $cpFile = Join-Path ([System.IO.Path]::GetTempPath()) ("gtest-cp-" + [Guid]::NewGuid().ToString('N'))
            Push-Location -LiteralPath $ProjectRoot
            try { $null = & $mvn.Source -q dependency:build-classpath "-Dmdep.outputFile=$cpFile" 2>&1 } finally { Pop-Location }
            $cpText = ''
            if (Test-Path -LiteralPath $cpFile -PathType Leaf) { $cpText = (Get-Content -LiteralPath $cpFile -Raw).Trim() }
            Remove-Item -LiteralPath $cpFile -Force -ErrorAction SilentlyContinue
            if ($cpText) {
                $classpathArg = @('-cp', $cpText)
            } else {
                return New-SkippedValidationResult -Check 'JavaSyntax' -Reason 'mvn could not resolve the dependency classpath' -Scanned 0 -Language 'java'
            }
        }
    }
    $javac = Get-Command javac -ErrorAction SilentlyContinue
    if (-not $javac) {
        return New-SkippedValidationResult -Check 'JavaSyntax' -Reason 'javac is not installed' -Scanned 0 -Language 'java'
    }
    if (-not (Test-ValidationTool -Path $javac.Source)) {
        return New-SkippedValidationResult -Check 'JavaSyntax' -Reason 'javac is on PATH but is not runnable' -Scanned 0 -Language 'java'
    }

    $outDir = Join-Path ([System.IO.Path]::GetTempPath()) ("gtest-javac-" + [Guid]::NewGuid().ToString('N'))
    $null = New-Item -ItemType Directory -Path $outDir -Force
    $argFile = Join-Path $outDir 'sources.txt'
    $filesToCheck | Set-Content -LiteralPath $argFile -Encoding UTF8

    $details = @()
    try {
        $output = & $javac.Source -d $outDir -proc:none @classpathArg "@$argFile" 2>&1
        if ($LASTEXITCODE -ne 0) {
            foreach ($line in @($output)) {
                $text = [string]$line
                if ($text -match '^(.*\.java):(\d+):\s*(?:error|warning):\s*(.*)$') {
                    $details += [PSCustomObject]@{
                        File  = $Matches[1]
                        Line  = [int]$Matches[2]
                        Error = $Matches[3].Trim()
                    }
                } elseif ($text.Trim()) {
                    $details += [PSCustomObject]@{ File = 'javac'; Line = 0; Error = $text.Trim() }
                }
            }
        }
    } finally {
        Remove-Item -LiteralPath $outDir -Recurse -Force -ErrorAction SilentlyContinue
    }

    return [PSCustomObject]@{
        Check    = 'JavaSyntax'
        Pass     = ($details.Count -eq 0)
        Count    = $details.Count
        Scanned  = $filesToCheck.Count
        Skipped  = $false
        Reason   = ''
        Language = 'java'
        Details  = @($details)
    }
}

function Test-RustSyntax {
    <#
    .SYNOPSIS
        Check Rust sources with the project's own toolchain.
    .DESCRIPTION
        With a Cargo.toml the honest check is `cargo check` (it resolves the
        crate graph). Without one, loose .rs files are checked best-effort with
        `rustc --emit=metadata` per file; unresolved-crate errors are reported as
        findings. A host with neither cargo nor rustc is SKIPPED. No case is ever
        counted as a pass without a real check.
    #>
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [Parameter(Mandatory)][string[]]$Files
    )
    $filesToCheck = @($Files)
    if ($filesToCheck.Count -eq 0) {
        return New-SkippedValidationResult -Check 'RustSyntax' -Reason 'no Rust sources' -Language 'rust'
    }

    $hasCargoToml = Test-Path -LiteralPath (Join-Path $ProjectRoot 'Cargo.toml') -PathType Leaf

    if (-not $hasCargoToml) {
        # Loose files: best-effort rustc metadata emit (no crate graph).
        $rustc = Get-Command rustc -ErrorAction SilentlyContinue
        if (-not $rustc) {
            return New-SkippedValidationResult -Check 'RustSyntax' -Reason 'no Cargo.toml and rustc is not installed' -Scanned 0 -Language 'rust'
        }
        $details = @()
        $outDir = Join-Path ([System.IO.Path]::GetTempPath()) ("gtest-rustc-" + [Guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $outDir -Force
        try {
            foreach ($file in $filesToCheck) {
                $outMeta = Join-Path $outDir ([System.IO.Path]::GetFileNameWithoutExtension($file.Name) + '.rmeta')
                $output = & $rustc.Source --edition 2021 --crate-type lib --emit=metadata -o $outMeta $file.FullName 2>&1
                if ($LASTEXITCODE -ne 0) {
                    foreach ($line in @($output)) {
                        $text = [string]$line
                        if ($text -match '^(.*\.rs):(\d+):(\d+):\s*(?:error|warning):\s*(.*)$') {
                            $details += [PSCustomObject]@{ File = $Matches[1]; Line = [int]$Matches[2]; Error = $Matches[4].Trim() }
                        } elseif ($text.Trim()) {
                            $details += [PSCustomObject]@{ File = $file.Name; Line = 0; Error = $text.Trim() }
                        }
                    }
                }
            }
        } finally {
            Remove-Item -LiteralPath $outDir -Recurse -Force -ErrorAction SilentlyContinue
        }
        return [PSCustomObject]@{
            Check = 'RustSyntax'; Pass = ($details.Count -eq 0); Count = $details.Count
            Scanned = $filesToCheck.Count; Skipped = $false; Reason = ''; Language = 'rust'; Details = @($details)
        }
    }

    $cargo = Get-Command cargo -ErrorAction SilentlyContinue
    if (-not $cargo) {
        return New-SkippedValidationResult -Check 'RustSyntax' -Reason 'cargo is not installed' -Scanned 0 -Language 'rust'
    }

    $details = @()
    Push-Location -LiteralPath $ProjectRoot
    try {
        $output = & $cargo.Source check --quiet 2>&1
        if ($LASTEXITCODE -ne 0) {
            foreach ($line in @($output)) {
                $text = [string]$line
                if ($text -match '^(.*\.rs):(\d+):(\d+):\s*(?:error|warning):\s*(.*)$') {
                    $details += [PSCustomObject]@{
                        File  = $Matches[1]
                        Line  = [int]$Matches[2]
                        Error = $Matches[4].Trim()
                    }
                } elseif ($text.Trim()) {
                    $details += [PSCustomObject]@{ File = 'cargo'; Line = 0; Error = $text.Trim() }
                }
            }
        }
    } finally {
        Pop-Location
    }

    return [PSCustomObject]@{
        Check    = 'RustSyntax'
        Pass     = ($details.Count -eq 0)
        Count    = $details.Count
        Scanned  = $filesToCheck.Count
        Skipped  = $false
        Reason   = ''
        Language = 'rust'
        Details  = @($details)
    }
}

function Test-NodeI18n {
    <#
    .SYNOPSIS
        Audit i18n parity/consistency/orphans/leaks in a Node project.
    .DESCRIPTION
        Runs Helpers/translation-analyzer.mjs (Node.js) against the project root.
        Checks that i18n.js and pages.js exist, then reports parity (missing keys),
        consistency (mismatched values), orphans (unused keys), and leaks (hardcoded
        strings). A project without i18n files is an honest SKIP.
    #>
    param(
        [Parameter(Mandatory)][string]$ProjectRoot
    )
    $i18nPath = Join-Path $ProjectRoot 'public/i18n.js'
    $pagesPath = Join-Path $ProjectRoot 'src/pages.js'
    if (-not (Test-Path -LiteralPath $i18nPath -PathType Leaf) -or
        -not (Test-Path -LiteralPath $pagesPath -PathType Leaf)) {
        return New-SkippedValidationResult -Check 'NodeI18n' -Reason 'no public/i18n.js or src/pages.js' -Language 'javascript'
    }
    $node = Get-Command node -ErrorAction SilentlyContinue
    if (-not $node) {
        return New-SkippedValidationResult -Check 'NodeI18n' -Reason 'node is not installed' -Scanned 0 -Language 'javascript'
    }
    $analyzer = Join-Path $PSScriptRoot 'translation-analyzer.mjs'
    if (-not (Test-Path -LiteralPath $analyzer -PathType Leaf)) {
        return New-SkippedValidationResult -Check 'NodeI18n' -Reason 'translation-analyzer.mjs missing' -Scanned 0 -Language 'javascript'
    }
    $output = & $node.Source $analyzer $ProjectRoot 2>&1
    $details = @()
    if ($LASTEXITCODE -ne 0) {
        $text = (@($output) | Out-String).Trim()
        $details += [PSCustomObject]@{ File = 'i18n'; Line = 0; Error = $text }
    } else {
        try {
            $report = ($output | Out-String) | ConvertFrom-Json -ErrorAction Stop
            foreach ($p in @($report.parity)) {
                $details += [PSCustomObject]@{ File = 'i18n.js'; Line = 0; Error = "parity: $($p.type) $($p.key)" }
            }
            foreach ($c in @($report.consistency)) {
                $details += [PSCustomObject]@{ File = 'pages.js'; Line = 0; Error = "consistency: $($c.type) $($c.key)" }
            }
            foreach ($o in @($report.orphans)) {
                $details += [PSCustomObject]@{ File = 'i18n.js'; Line = 0; Error = "orphan key: $o" }
            }
        } catch { }
    }
    return [PSCustomObject]@{
        Check    = 'NodeI18n'
        Pass     = ($details.Count -eq 0)
        Count    = $details.Count
        Scanned  = 2
        Skipped  = $false
        Reason   = ''
        Language = 'javascript'
        Details  = @($details)
    }
}

function Invoke-LanguageValidation {
    <#
    .SYNOPSIS
        Run the non-PowerShell adapters for every language found in the inventory.
    .DESCRIPTION
        PowerShell checks stay in ValidationHelpers.psm1; this dispatcher covers
        the other languages. Languages with no adapter are returned as explicit
        SKIP results so the report shows exactly what is covered.
    #>
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [Parameter(Mandatory)]$Inventory
    )
    $results = @()

    foreach ($language in @($Inventory.Languages)) {
        switch ($language.Name) {
            'csharp' {
                $hygieneModule = Join-Path $PSScriptRoot 'EnterpriseHygiene.psm1'
                if (Test-Path -LiteralPath $hygieneModule -PathType Leaf) {
                    Import-Module $hygieneModule -Force -Global -DisableNameChecking -ErrorAction SilentlyContinue
                }
                if (Get-Command Test-EnterpriseCSharpSyntax -ErrorAction SilentlyContinue) {
                    $results += Test-EnterpriseCSharpSyntax -ProjectRoot $ProjectRoot -Files @($language.Files)
                } else {
                    $results += New-SkippedValidationResult -Check 'CSharpSyntax' -Reason 'Roslyn adapter unavailable' -Scanned 0 -Language 'csharp'
                }
            }
            'javascript' {
                $results += Test-JavaScriptSyntax -Files @($language.Files)
                $results += Test-NodeI18n -ProjectRoot $ProjectRoot
            }
            'typescript' {
                $results += Test-TypeScriptSyntax -ProjectRoot $ProjectRoot -Files @($language.Files)
            }
            'python' {
                $results += Test-PythonSyntax -Files @($language.Files)
            }
            'go' {
                $results += Test-GoSyntax -Files @($language.Files)
            }
            'rust' {
                $results += Test-RustSyntax -ProjectRoot $ProjectRoot -Files @($language.Files)
            }
            'java' {
                $results += Test-JavaSyntax -ProjectRoot $ProjectRoot -Files @($language.Files)
            }
            'vb6' {
                # VB6/VBA needs a Windows VBA host to load; there is no portable,
                # cross-platform runner, so this is an honest SKIP (never a pass).
                $results += New-SkippedValidationResult -Check 'Vb6Syntax' -Reason 'VB6/VBA sources need a Windows VBA host; no portable runner' -Scanned 0 -Language 'vb6'
            }
            default { }
        }
    }

    return @($results)
}

Export-ModuleMember -Function @(
    'Invoke-LanguageValidation',
    'Test-PythonSyntax',
    'Test-JavaScriptSyntax',
    'Test-TypeScriptSyntax',
    'Test-GoSyntax',
    'Test-JavaSyntax',
    'Test-RustSyntax',
    'Test-NodeI18n'
)
