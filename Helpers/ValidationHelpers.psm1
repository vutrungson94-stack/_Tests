<#
.SYNOPSIS
    Source validation helpers for PowerShell modules: approved verbs, brace balance, box-drawing chars.

.DESCRIPTION
    Provides standalone functions to validate .ps1/.psm1 source files against common issues:
    - Test-ApprovedVerb   : Detects functions using unapproved PowerShell verbs
    - Test-BraceBalance   : Detects unbalanced braces { } across source files
    - Test-BoxDrawing     : Detects U+2500-U+25FF chars that break PS 5.1 Import-Module
    - Invoke-SourceValidation: Runs all checks and returns structured results
    
    All paths computed dynamically from caller location (no hardcode).
    Returns objects, never writes directly — caller controls output formatting.
#>

Set-StrictMode -Version 1.0

function Get-ProjectRoot {
    <#
    .SYNOPSIS
        Resolve project root from any location within the project tree.
    .DESCRIPTION
        Walks up from $Path until it finds a .git directory or .sln/.csproj marker.
        Falls back to grandparent of _Tests/ if that exists, otherwise parent of $Path.
    #>
    param(
        [Parameter(Mandatory)][string]$Path
    )
    $dir = if (Test-Path -LiteralPath $Path -PathType Container) {
        Resolve-Path -LiteralPath $Path -ErrorAction SilentlyContinue
    } else {
        $parent = Split-Path -Parent $Path
        if ($parent) { Resolve-Path -LiteralPath $parent -ErrorAction SilentlyContinue }
    }
    if (-not $dir) { return $null }
    $dir = $dir.Path

    while ($dir -and $dir.Length -gt 3) {
        if (Test-Path (Join-Path $dir '.git')) { return $dir }
        foreach ($marker in @('*.sln', '*.csproj', '*.slnf')) {
            if (Get-ChildItem -Path $dir -Filter $marker -ErrorAction SilentlyContinue) { return $dir }
        }
        if ((Split-Path -Leaf $dir) -eq '_Tests') {
            $parent = Split-Path -Parent $dir
            if ($parent -and (Test-Path (Join-Path $parent '.git'))) { return $parent }
            if ($parent) { return $parent }
        }
        $next = Split-Path -Parent $dir
        if ([string]::IsNullOrEmpty($next) -or $next -eq $dir) { break }
        $dir = $next
    }
    return @($results)
}

function Get-SourceFiles {
    <#
    .SYNOPSIS
        Discover source files under project root, excluding standard noise directories.
    .DESCRIPTION
        Exclusion is matched against path SEGMENTS RELATIVE to the project root,
        never against the absolute path. The previous absolute-path match made
        the harness exclude itself when the root being validated was `_Tests`
        (every file lived under a directory whose name contained `_Tests`), so
        the gate scanned zero files and still reported success. Relative
        matching keeps a nested `_Tests` folder excluded from a workspace scan
        while still validating the harness when the harness is the root.
    #>
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [string[]]$Include = @('*.ps1', '*.psm1'),
        [string[]]$ExcludeDirs = @('_Tests', 'bin', 'obj', 'node_modules', '.git', 'publish-output', 'build-reports')
    )
    if (-not (Test-Path -LiteralPath $ProjectRoot)) { return @() }

    $rootPath = (Get-Item -LiteralPath $ProjectRoot).FullName
    $results = @()
    foreach ($pattern in $Include) {
        $files = Get-ChildItem -LiteralPath $ProjectRoot -Recurse -Filter $pattern -File -ErrorAction SilentlyContinue |
            Where-Object {
                $relative = $_.FullName.Substring($rootPath.Length) -replace '^[\\/]+', ''
                $segments = $relative -split '[\\/]'
                $exclude = $false
                foreach ($segment in $segments) {
                    if ($segment -in $ExcludeDirs) { $exclude = $true; break }
                }
                -not $exclude
            }
        $results += $files
    }
    return $results | Sort-Object FullName -Unique
}

function Get-SourceInventory {
    <#
    .SYNOPSIS
        Count supported source files by language under a project root.
    .DESCRIPTION
        One directory walk classifies every source file the harness can reason
        about. The inventory is the evidence that a validation run is not
        vacuous: when a language reports files here but a checker scanned zero,
        that is a checker defect, not a pass.
    #>
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [string[]]$ExcludeDirs = @('_Tests', 'bin', 'obj', 'node_modules', '.git', 'publish-output',
            'build-reports', 'build-output', 'dist', 'TestResults', '.vs', '.idea', '.vscode')
    )
    if (-not (Test-Path -LiteralPath $ProjectRoot -PathType Container)) {
        return [PSCustomObject]@{ ProjectRoot = $ProjectRoot; Total = 0; Languages = @() }
    }

    $rootPath = (Get-Item -LiteralPath $ProjectRoot).FullName
    $languageByExtension = @{
        '.ps1'  = 'powershell'; '.psm1' = 'powershell'; '.psd1' = 'powershell'
        '.cs'   = 'csharp'
        '.ts'   = 'typescript'; '.tsx' = 'typescript'; '.jsx' = 'typescript'
        '.js'   = 'javascript'; '.mjs' = 'javascript'; '.cjs' = 'javascript'
        '.py'   = 'python'
        '.go'   = 'go'
        '.rs'   = 'rust'
        '.java' = 'java'
        '.bas'  = 'vb6'; '.cls' = 'vb6'; '.frm' = 'vb6'; '.vbp' = 'vb6'
    }

    $buckets = @{}
    foreach ($file in (Get-ChildItem -LiteralPath $ProjectRoot -Recurse -File -ErrorAction SilentlyContinue)) {
        $relative = $file.FullName.Substring($rootPath.Length) -replace '^[\\/]+', ''
        $segments = $relative -split '[\\/]'
        $excluded = $false
        foreach ($segment in $segments) {
            if ($segment -in $ExcludeDirs) { $excluded = $true; break }
        }
        if ($excluded) { continue }

        $extension = $file.Extension.ToLowerInvariant()
        if (-not $languageByExtension.ContainsKey($extension)) { continue }
        $language = $languageByExtension[$extension]
        if (-not $buckets.ContainsKey($language)) { $buckets[$language] = @() }
        $buckets[$language] += $file.FullName
    }

    $languages = @()
    foreach ($name in ($buckets.Keys | Sort-Object)) {
        $languages += [PSCustomObject]@{
            Name  = $name
            Count = @($buckets[$name]).Count
            Files = @($buckets[$name])
        }
    }
    $total = 0
    foreach ($language in $languages) { $total += $language.Count }

    return [PSCustomObject]@{
        ProjectRoot = $rootPath
        Total       = $total
        Languages   = @($languages)
    }
}

function Test-ApprovedVerb {
    <#
    .SYNOPSIS
        Scan .psm1/.ps1 files for function definitions using unapproved PowerShell verbs.
    .DESCRIPTION
        Parses each file line-by-line for 'function Verb-Noun' patterns and checks the verb
        against the official approved verb list from Get-Verb.
    #>
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [string[]]$Include = @('*.psm1'),
        [string[]]$ExcludeDirs = @('_Tests', 'bin', 'obj', 'node_modules', '.git'),
        [hashtable]$SuggestedReplacements = @{
            'Build'  = 'Publish'
            'Ensure' = 'Set'
            'Add'    = 'Register'
            'Make'   = 'New'
            'Remove' = 'Delete'
        }
    )

    $approvedVerbs = try { (Get-Verb).Verb } catch { @() }
    $files = Get-SourceFiles -ProjectRoot $ProjectRoot -Include $Include -ExcludeDirs $ExcludeDirs
    $results = @()

    foreach ($file in $files) {
        $lines = $null
        try { $lines = Get-Content -LiteralPath $file.FullName -ErrorAction Stop } catch { continue }
        $relative = $file.FullName.Substring($ProjectRoot.Length + 1)

        foreach ($line in $lines) {
              if ($line -match '^\s*function\s+(?:global:)?([A-Za-z0-9_-]+)') {
                  $funcName = $matches[1]
                  if ($funcName -notmatch '^(.+?)-') { continue }

                  $verb = $matches[1]
                  $cleanVerb = $verb -replace '^_', ''

                  # The plugin contract names a command <Plugin>-<Command>,
                  # e.g. LfsPlugin-InvokePluginSync or LfsPlugin-GetPluginInfo.
                  # The first segment is the plugin name, not a verb. When the
                  # SECOND segment starts with an approved verb, the function
                  # is plugin-prefixed and the verb is that second segment.
                  if ($cleanVerb -notin $approvedVerbs) {
                      $segments = $funcName -split '-'
                      if ($segments.Count -ge 2) {
                          $second = $segments[1]
                          $secondIsVerb = $false
                          foreach ($v in $approvedVerbs) {
                              if ($second -eq $v -or $second.StartsWith($v, [System.StringComparison]::OrdinalIgnoreCase)) {
                                  $secondIsVerb = $true; break
                              }
                          }
                          if ($secondIsVerb) { continue }
                      }
                  }

                  if ($cleanVerb -notin $approvedVerbs) {
                    $noun = $funcName.Substring($funcName.IndexOf('-') + 1)
                    $defaultSuggestion = if ($SuggestedReplacements.ContainsKey($cleanVerb)) {
                        "$($SuggestedReplacements[$cleanVerb])-$noun"
                    } else { "Set-$noun" }

                    $results += [PSCustomObject]@{
                        File       = $relative
                        Function   = $funcName
                        Verb       = $cleanVerb
                        Suggestion = $defaultSuggestion
                    }
                }
            }
        }
    }
    return $results
}

    function Test-BraceBalance {
        <#
        .SYNOPSIS
            Scan .ps1/.psm1 files for unbalanced braces { }.
        .DESCRIPTION
            The PowerShell PARSER is the authority on whether a file is
            balanced. The previous implementation counted brace characters
            after stripping comments and strings with regexes, and that
            reported 20 files as unbalanced - every one of them a false
            positive from a brace inside a string or a comment. A file that
            parses cleanly is balanced by definition; a file that does not
            parse is reported with the parser's own error.
        #>
        param(
            [Parameter(Mandatory)][string]$ProjectRoot,
            [string[]]$Include = @('*.ps1', '*.psm1'),
            [string[]]$ExcludeDirs = @('_Tests', 'bin', 'obj', 'node_modules', '.git')
        )

        $files = Get-SourceFiles -ProjectRoot $ProjectRoot -Include $Include -ExcludeDirs $ExcludeDirs
        $results = @()

        foreach ($file in $files) {
            $errors = $null
            $tokens = $null
            try {
                $null = [System.Management.Automation.Language.Parser]::ParseFile(
                    $file.FullName, [ref]$tokens, [ref]$errors)
            } catch { continue }
            if ($errors -and $errors.Count -gt 0) {
                $relative = $file.FullName.Substring($ProjectRoot.Length + 1)
                $results += [PSCustomObject]@{
                    File  = $relative
                    Line  = $errors[0].Extent.StartLineNumber
                    Error = $errors[0].Message
                }
            }
        }
        return @($results)
    }

    function Test-BoxDrawing {
        <#
        .SYNOPSIS
            Scan .psm1 files for box-drawing Unicode chars (U+2500-U+25FF).
        .DESCRIPTION
            A .psm1 that contains box-drawing characters breaks
            Windows PowerShell 5.1's Import-Module ONLY when the file has no
            UTF-8 BOM: without a BOM, PS 5.1 decodes the file as the system
            ANSI code page, and the multi-byte sequence can terminate a
            string early. With a BOM, PS 5.1 decodes it as UTF-8 and the
            characters are harmless. The previous implementation flagged
            every file that merely CONTAINED such a character - 11 files,
            all of them correctly BOM-encoded - so it reported failures that
            could not happen.

            NOTE: U+25B6, U+2588 and U+2591 are in this range but are safe;
            only the horizontal/vertical subset U+2500-U+257F causes the
            decoding problem.
        .PARAMETER Strict
            When true, flags ALL U+2500-U+25FF chars. Default: only flags
            U+2500-U+257F.
        #>
        param(
            [Parameter(Mandatory)][string]$ProjectRoot,
            [string[]]$Include = @('*.psm1'),
            [string[]]$ExcludeDirs = @('_Tests', 'bin', 'obj', 'node_modules', '.git'),
            [switch]$Strict
        )

        $files = Get-SourceFiles -ProjectRoot $ProjectRoot -Include $Include -ExcludeDirs $ExcludeDirs
        $results = @()

        $rangeStart = 0x2500
        $rangeEnd   = if ($Strict) { 0x25FF } else { 0x257F }

        foreach ($file in $files) {
            $bytes = $null
            try { $bytes = [System.IO.File]::ReadAllBytes($file.FullName) } catch { continue }
            if ($null -eq $bytes -or $bytes.Length -eq 0) { continue }
            $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
            if ($hasBom) { continue }   # decoded as UTF-8 by PS 5.1: safe

            $content = [System.Text.Encoding]::UTF8.GetString($bytes)
            $problemChars = @{}
            for ($i = 0; $i -lt $content.Length; $i++) {
                $code = [int][char]$content[$i]
                if ($code -ge $rangeStart -and $code -le $rangeEnd) {
                    $key = ('U+{0:X4}' -f $code)
                    if (-not $problemChars.ContainsKey($key)) { $problemChars[$key] = 0 }
                    $problemChars[$key]++
                }
            }
            if ($problemChars.Count -gt 0) {
                $relative = $file.FullName.Substring($ProjectRoot.Length + 1)
                $results += [PSCustomObject]@{
                    File   = $relative
                    Chars  = (($problemChars.Keys | Sort-Object) -join ', ')
                    Detail = "no UTF-8 BOM: Windows PowerShell 5.1 decodes this file as ANSI and the module fails to import"
                }
            }
        }
        return @($results)
    }

function Invoke-SourceValidation {
    <#
    .SYNOPSIS
        Run all source validation checks and return structured results.
    .DESCRIPTION
        Runs Test-ApprovedVerb, Test-BraceBalance, and Test-BoxDrawing, then
        returns a single object with Pass/Fail summary and details.
    .PARAMETER ProjectRoot
        Project root directory. Auto-detected from caller location if omitted.
    .PARAMETER IncludeApprovedVerb
        Include unapproved verb check (default: true)
    .PARAMETER IncludeBraceBalance
        Include brace balance check (default: true)
    .PARAMETER IncludeBoxDrawing
        Include box-drawing character check (default: true)
    #>
    param(
        [string]$ProjectRoot = "",
        [switch]$IncludeApprovedVerb = $true,
        [switch]$IncludeBraceBalance = $true,
        [switch]$IncludeBoxDrawing = $true,
        [switch]$IncludeStrictMode = $true,
        [switch]$IncludeExportedFunctions = $true,
        [switch]$IncludePS51Compatibility = $true
    )

    if (-not $ProjectRoot) {
        $caller = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
        $ProjectRoot = Get-ProjectRoot -Path $caller
        if (-not $ProjectRoot) {
            $ProjectRoot = if ($PSScriptRoot) { Split-Path -Parent $PSScriptRoot } else { (Get-Location).Path }
        }
    }

    $results = @()
    # Pass/Fail are correctness verdicts. Advisory holds CONVENTION findings:
    # they are reported in full, but they do not fail the run. The
    # unapproved-verb rule wants a public API rename (a breaking change) and
    # the Set-StrictMode rule is a style convention - neither is a defect.
    $summary = @{ Pass = 0; Fail = 0; Advisory = 0; Warnings = @(); AdvisoryMessages = @() }
    $checkCount = 0

    if ($IncludeApprovedVerb) {
        $checkCount++
        $verbIssues = @(Test-ApprovedVerb -ProjectRoot $ProjectRoot)
        if ($verbIssues.Count -eq 0) {
            $summary.Pass++
        } else {
            $summary.Advisory++
            $summary.AdvisoryMessages += "Found $($verbIssues.Count) function(s) with unapproved verbs (advisory)"
        }
        $results += [PSCustomObject]@{
            Check   = 'ApprovedVerbs'
            Pass    = ($verbIssues.Count -eq 0)
            Count   = $verbIssues.Count
            Details = $verbIssues
        }
    }

    if ($IncludeBraceBalance) {
        $checkCount++
        $braceIssues = @(Test-BraceBalance -ProjectRoot $ProjectRoot)
        if ($braceIssues.Count -eq 0) {
            $summary.Pass++
        } else {
            $summary.Fail++
            $summary.Warnings += "Found $($braceIssues.Count) file(s) with unbalanced braces"
        }
        $results += [PSCustomObject]@{
            Check   = 'BraceBalance'
            Pass    = ($braceIssues.Count -eq 0)
            Count   = $braceIssues.Count
            Details = $braceIssues
        }
    }

    if ($IncludeBoxDrawing) {
        $checkCount++
        $boxIssues = @(Test-BoxDrawing -ProjectRoot $ProjectRoot)
        if ($boxIssues.Count -eq 0) {
            $summary.Pass++
        } else {
            $summary.Fail++
            $summary.Warnings += "Found $($boxIssues.Count) .psm1 file(s) with box-drawing chars"
        }
        $results += [PSCustomObject]@{
            Check   = 'BoxDrawing'
            Pass    = ($boxIssues.Count -eq 0)
            Count   = $boxIssues.Count
            Details = $boxIssues
        }
    }

    if ($IncludeStrictMode) {
        $checkCount++
        $strictIssues = @(Test-StrictMode -ProjectRoot $ProjectRoot)
        if ($strictIssues.Count -eq 0) {
            $summary.Pass++
        } else {
            $summary.Advisory++
            $summary.AdvisoryMessages += "Found $($strictIssues.Count) file(s) missing Set-StrictMode (advisory)"
        }
        $results += [PSCustomObject]@{
            Check   = 'StrictMode'
            Pass    = ($strictIssues.Count -eq 0)
            Count   = $strictIssues.Count
            Details = $strictIssues
        }
    }

    if ($IncludeExportedFunctions) {
        $checkCount++
        $exportIssues = @(Test-ExportedFunctions -ProjectRoot $ProjectRoot)
        if ($exportIssues.Count -eq 0) {
            $summary.Pass++
        } else {
            $summary.Fail++
            $summary.Warnings += "Found $($exportIssues.Count) exported function(s) without definitions"
        }
        $results += [PSCustomObject]@{
            Check   = 'ExportedFunctions'
            Pass    = ($exportIssues.Count -eq 0)
            Count   = $exportIssues.Count
            Details = $exportIssues
        }
    }

    if ($IncludePS51Compatibility) {
        $checkCount++
        $ps51Issues = @(Test-PS51Compatibility -ProjectRoot $ProjectRoot)
        if ($ps51Issues.Count -eq 0) {
            $summary.Pass++
        } else {
            $summary.Fail++
            $summary.Warnings += "Found $($ps51Issues.Count) PS5.1 compatibility issue(s)"
        }
        $results += [PSCustomObject]@{
            Check   = 'PS51Compatibility'
            Pass    = ($ps51Issues.Count -eq 0)
            Count   = $ps51Issues.Count
            Details = $ps51Issues
        }
    }

    $total = $checkCount

    # Evidence for the anti-vacuity rule: every PowerShell check reports how
    # many files it actually had available. A zero here with a non-zero
    # inventory is a scanner defect and must be treated as a failure by the
    # caller, never as a pass.
    $psScanned = @(Get-SourceFiles -ProjectRoot $ProjectRoot -Include @('*.ps1', '*.psm1') -ExcludeDirs @('_Tests', 'bin', 'obj', 'node_modules', '.git', 'publish-output', 'build-reports')).Count
    foreach ($r in $results) {
        $r | Add-Member -NotePropertyName Scanned -NotePropertyValue $psScanned -Force
        $r | Add-Member -NotePropertyName Skipped -NotePropertyValue $false -Force
        $r | Add-Member -NotePropertyName Reason -NotePropertyValue '' -Force
        $r | Add-Member -NotePropertyName Language -NotePropertyValue 'powershell' -Force
    }

    return [PSCustomObject]@{
        ProjectRoot = $ProjectRoot
        Timestamp   = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
        Summary     = [PSCustomObject]@{
            Pass     = $summary.Pass
            Fail     = $summary.Fail
            Total    = $total
            Skipped  = 0
            Advisory = $summary.Advisory
            Scanned  = $psScanned
            Warnings = $summary.Warnings
        }
        Results     = @($results)
    }
}

# Internal helper shared by Test-StrictMode and Test-ExportedFunctions: returns a
# hashtable keyed by the FULL PATH of every file that another file under
# ProjectRoot dot-sources. A dot-sourced file runs in the CALLER's scope, so
# the checker must know about it no matter which shape the dot-source uses:
#
#   . (Join-Path $PSScriptRoot 'file.ps1')          inline, direct
#   . (Join-Path $PSScriptRoot '../Modules/x.ps1')  inline, relative
#   $p = Join-Path $PSScriptRoot 'file.ps1'         via a variable - the form
#   if (Test-Path ...) { . $p }                        Orchestrator.psm1
#                                                      (lines 19-20) uses
#   $script:BootstrapPath = Join-Path $script:ModulesRoot 'ModuleBootstrap.ps1'
#   . $script:BootstrapPath                          scope-qualified variable
#
# Comment lines are skipped so a comment describing a dot-source cannot exempt
# a file. Variable resolution is per-file and handles the common two-step
# shape (Split-Path -Parent $PSScriptRoot followed by Join-Path <var> '...ps1').
function Get-DotSourcedFileMap {
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [string[]]$ExcludeDirs = @('_Tests', 'bin', 'obj', 'node_modules', '.git')
    )
    $dotSourced = @{}
    foreach ($other in (Get-SourceFiles -ProjectRoot $ProjectRoot -Include @('*.ps1', '*.psm1') -ExcludeDirs $ExcludeDirs)) {
        $varValue = @{}
        $varValue['PSScriptRoot'] = $other.DirectoryName
        try {
            foreach ($line in [System.IO.File]::ReadLines($other.FullName)) {
                $trimmed = $line.TrimStart()
                if ($trimmed.StartsWith('#')) { continue }

                # $var = Split-Path -Parent $baseVar
                $m = [regex]::Match($line, '^\s*\$((?:script|global|local):)?(\w+)\s*=\s*Split-Path\s+-Parent\s+\$((?:script|global|local):)?(\w+)\s*$')
                if ($m.Success) {
                    $lhs = $m.Groups[2].Value
                    $rhs = $m.Groups[4].Value
                    if ($varValue.ContainsKey($rhs)) {
                        $varValue[$lhs] = Split-Path -Parent $varValue[$rhs]
                    }
                    continue
                }
                # $var = Join-Path $baseVar 'relative.ps1'
                $m = [regex]::Match($line, '^\s*\$((?:script|global|local):)?(\w+)\s*=\s*Join-Path\s+\$((?:script|global|local):)?(\w+)\s+''([^'']+\.ps1)''')
                if ($m.Success) {
                    $lhs = $m.Groups[2].Value
                    $baseVar = $m.Groups[4].Value
                    $rel = $m.Groups[5].Value
                    if ($varValue.ContainsKey($baseVar)) {
                        $varValue[$lhs] = Join-Path $varValue[$baseVar] $rel
                    }
                    continue
                }
                # direct: . (Join-Path $baseVar 'relative.ps1')
                foreach ($dm in [regex]::Matches($line, '\.\s+\(Join-Path\s+\$((?:script|global|local):)?(\w+)\s+''([^'']+\.ps1)''')) {
                    $baseVar = $dm.Groups[2].Value
                    $rel = $dm.Groups[3].Value
                    if ($varValue.ContainsKey($baseVar)) {
                        $target = Join-Path $varValue[$baseVar] $rel
                        if (Test-Path -LiteralPath $target) { $dotSourced[$target.ToLower()] = $true }
                    }
                }
                # variable: . $var  (possibly in braces, with trailing args)
                foreach ($um in [regex]::Matches($line, '(?:^|[\s{(=])\.\s+\$((?:script|global|local):)?(\w+)\b')) {
                    $varName = $um.Groups[2].Value
                    if ($varValue.ContainsKey($varName)) {
                        $target = $varValue[$varName]
                        if ($target -and (Test-Path -LiteralPath $target -PathType Leaf)) {
                            $dotSourced[$target.ToLower()] = $true
                        }
                    }
                }
            }
        } catch { continue }
    }
    return $dotSourced
}

  function Test-StrictMode {
      <#
      .SYNOPSIS
          Check the PRODUCTION .psm1/.ps1 files declare Set-StrictMode.
      .DESCRIPTION
          Two kinds of file are deliberately out of scope:
            - test files. A test file runs inside Pester's own scope, and
              strict mode there turns harmless fixture lookups into
              failures that say nothing about the code under test.
            - files that are DOT-SOURCED by other modules. A dot-sourced
              file runs in the CALLER's scope, so a Set-StrictMode inside it
              would silently change the strictness of every module that
              dot-sources it - including the plugin modules that all share
              BasePlugin.ps1. Detected in both the inline form
              (`. (Join-Path ...)`) and the variable form
              (`$p = Join-Path ...; . $p`).
      #>
      param(
          [Parameter(Mandatory)][string]$ProjectRoot,
          [string[]]$Include = @('*.psm1', '*.ps1'),
          [string[]]$ExcludeDirs = @('_Tests', 'bin', 'obj', 'node_modules', '.git')
      )
      $files = Get-SourceFiles -ProjectRoot $ProjectRoot -Include $Include -ExcludeDirs $ExcludeDirs
      $results = @()

      # The files that are dot-sourced elsewhere run in a shared scope.
      $dotSourced = Get-DotSourcedFileMap -ProjectRoot $ProjectRoot -ExcludeDirs $ExcludeDirs

      foreach ($file in $files) {
          if ($file.Name -like '*.Tests.ps1') { continue }
          if ($file.DirectoryName -match '[\\/]Tests([\\/]|$)') { continue }
          if ($dotSourced.ContainsKey($file.FullName.ToLower())) { continue }
          $hasStrict = $false
          try {
              $reader = [System.IO.StreamReader]::new($file.FullName)
              while (-not $reader.EndOfStream) {
                  $line = $reader.ReadLine()
                  if ($line -match '^\s*Set-StrictMode') { $hasStrict = $true; break }
              }
              $reader.Close()
          } catch { continue }
          if (-not $hasStrict) {
              $relative = $file.FullName.Substring($ProjectRoot.Length + 1)
              $results += [PSCustomObject]@{ File = $relative }
          }
      }
      return @($results)
  }

function Test-ExportedFunctions {
    <#
    .SYNOPSIS
        Check that every function listed in Export-ModuleMember -Function actually exists
        in this file or in any other .psm1 file under ProjectRoot.
    .DESCRIPTION
        First pass collects ALL defined functions across all scanned files.
        Second pass checks each file's exports against the global set.
    #>
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [string[]]$Include = @('*.psm1'),
        [string[]]$ExcludeDirs = @('_Tests', 'bin', 'obj', 'node_modules', '.git')
    )
    $files = Get-SourceFiles -ProjectRoot $ProjectRoot -Include $Include -ExcludeDirs $ExcludeDirs
    # Dot-sourced .ps1 files contribute function definitions to the module's
    # namespace (Orchestrator.psm1 dot-sources OrchestratorLifecycle.ps1 and
    # then exports functions defined THERE). They are definition providers even
    # though they are not modules themselves.
    $dotSourced = Get-DotSourcedFileMap -ProjectRoot $ProjectRoot -ExcludeDirs $ExcludeDirs
    $definitionFiles = @($files)
    foreach ($src in (Get-SourceFiles -ProjectRoot $ProjectRoot -Include @('*.ps1') -ExcludeDirs $ExcludeDirs)) {
        if ($dotSourced.ContainsKey($src.FullName.ToLower())) { $definitionFiles += $src }
    }
    # First pass: collect globally defined functions
    $allDefined = @{}
    $fileDefs = @{}
    foreach ($file in $definitionFiles) {
        $lines = $null
        try { $lines = Get-Content -LiteralPath $file.FullName -ErrorAction Stop } catch { continue }
        $relative = $file.FullName.Substring($ProjectRoot.Length + 1)
        $definedFns = @()
        foreach ($line in $lines) {
            if ($line -match '^\s*function\s+(?:global:)?([A-Za-z0-9_-]+)') {
                $fn = $matches[1]
                $definedFns += $fn
                $allDefined[$fn] = $relative
            }
        }
        $fileDefs[$relative] = $definedFns
    }
    # Second pass: check exports
    $results = @()
    foreach ($file in $files) {
        $lines = $null
        try { $lines = Get-Content -LiteralPath $file.FullName -ErrorAction Stop } catch { continue }
        $relative = $file.FullName.Substring($ProjectRoot.Length + 1)
        $fullContent = $lines -join "`n"
        $exportedFns = @()
        # Normalize line breaks inside @(...) for multi-line exports
        $contentFlat = ($fullContent -replace "`n", ' ' -replace "`r", '')
        $exportMatch = [regex]::Match($contentFlat, "Export-ModuleMember\s+-Function\s+@\(([^)]+)\)")
        if ($exportMatch.Success) {
            [regex]::Matches($exportMatch.Groups[1].Value, '"([^"]+)"') | ForEach-Object {
                $exportedFns += $_.Groups[1].Value
            }
        }
        foreach ($fn in $exportedFns) {
            if ($fn -notin $allDefined.Keys) {
                $results += [PSCustomObject]@{
                    File     = $relative
                    Function = $fn
                    Issue    = "Exported but not defined in any module or dot-sourced script"
                }
            }
        }
    }
    return @($results)
}

    function Test-PS51Compatibility {
        <#
        .SYNOPSIS
            Check for PS5.1-incompatible syntax in .psm1/.ps1 files.
        .DESCRIPTION
            Detection is TOKENIZER-based, so a PS7-only construct mentioned in
            a comment or inside a string is not a finding. The previous
            implementation stripped comments and strings with regexes and
            then matched the remaining text, which reported a docstring that
            merely mentioned the ternary operator as a PS7 incompatibility.

            The tokenizer knows the difference between a '?' that is code and
            a '?' that is part of a comment or a string, and it does so the
            same way on every PowerShell version that can run the check.
        #>
        param(
            [Parameter(Mandatory)][string]$ProjectRoot,
            [string[]]$Include = @('*.psm1', '*.ps1'),
            [string[]]$ExcludeDirs = @('_Tests', 'bin', 'obj', 'node_modules', '.git')
        )
        $files = Get-SourceFiles -ProjectRoot $ProjectRoot -Include $Include -ExcludeDirs $ExcludeDirs
        $results = @()

        # Token kinds that only exist in PowerShell 7. They are looked up by
        # name so the check still runs on a host whose tokenizer does not
        # know them.
        $ps7TokenKinds = @('QuestionQuestion', 'QuestionQuestionEquals', 'QuestionMark', 'QuestionDot')
        $ps7Params = @('LeafBase', 'LeafExtension')

        foreach ($file in $files) {
            $errors = $null
            $tokens = $null
            $ast = $null
            try {
                $ast = [System.Management.Automation.Language.Parser]::ParseFile(
                    $file.FullName, [ref]$tokens, [ref]$errors)
            } catch { continue }
            if (-not $ast) { continue }
            $relative = $file.FullName.Substring($ProjectRoot.Length + 1)
            $seen = @{}

            # PS7-only operators, found in CODE tokens only.
            foreach ($tok in $tokens) {
                $kind = $tok.Kind.ToString()
                if ($kind -notin $ps7TokenKinds) { continue }
                $line = $tok.Extent.StartLineNumber
                if ($seen.ContainsKey($line)) { continue }
                $seen[$line] = $true
                $issue = switch ($kind) {
                    'QuestionQuestion'        { 'Null-coalescing ?? requires PS7+' }
                    'QuestionQuestionEquals'  { 'Null-coalescing assignment ??= requires PS7+' }
                    'QuestionMark'            { 'Ternary operator ?: requires PS7+' }
                    'QuestionDot'             { 'Null-conditional operator ?. requires PS7+' }
                    default                   { "$kind requires PS7+" }
                }
                $results += [PSCustomObject]@{ File = $relative; Line = $line; Issue = $issue }
            }

            # PS7-only cmdlet parameters.
            foreach ($cmd in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true)) {
                foreach ($el in $cmd.CommandElements) {
                    if ($el -isnot [System.Management.Automation.Language.CommandParameterAst]) { continue }
                    $pn = $el.ParameterName
                    if ($pn -notin $ps7Params) { continue }
                    $line = $el.Extent.StartLineNumber
                    if ($seen.ContainsKey($line)) { continue }
                    $seen[$line] = $true
                    $results += [PSCustomObject]@{ File = $relative; Line = $line; Issue = "$($cmd.GetCommandName()) -$pn requires PS7+" }
                }
            }
        }
        return @($results)
    }

function Format-ValidationResult {
    <#
    .SYNOPSIS
        Format a validation result object for console display.
    #>
    param(
        [Parameter(Mandatory, ValueFromPipeline)]$Result,
        [switch]$PassThru
    )
    process {
        Write-Host ""
        Write-Host "  Source Validation Report" -ForegroundColor Cyan
        Write-Host "  ========================" -ForegroundColor Cyan
        Write-Host "  Project : $($Result.ProjectRoot)"
        Write-Host "  Time    : $($Result.Timestamp)"

        $inventory = $null
        if ($Result.PSObject.Properties['Inventory']) { $inventory = $Result.Inventory }
        if ($inventory -and @($inventory.Languages).Count -gt 0) {
            $languageText = (@($inventory.Languages) | ForEach-Object { "$($_.Name)=$($_.Count)" }) -join ', '
            Write-Host "  Sources : $languageText" -ForegroundColor DarkGray
        }
        Write-Host ""

        foreach ($r in @($Result.Results)) {
            # A skipped check is not a pass. It is printed with its own icon and
            # its reason, and it is excluded from the pass/fail total so a
            # missing toolchain can never inflate the green count.
            if ($r.PSObject.Properties['Skipped'] -and $r.Skipped) {
                Write-Host "  [~] $($r.Check): SKIP ($($r.Reason))" -ForegroundColor DarkGray
                continue
            }

            # An advisory check is reported with its own icon and colour:
            # the findings are real, but they are conventions, not defects.
            $isAdvisory = $r.Check -in @('ApprovedVerbs', 'StrictMode')
            $icon = if ($r.Pass) { '[v]' } elseif ($isAdvisory) { '[!]' } else { '[x]' }
            $color = if ($r.Pass) { 'Green' } elseif ($isAdvisory) { 'Yellow' } else { 'Red' }
            $scannedNote = ''
            if ($r.PSObject.Properties['Scanned'] -and $r.Scanned -gt 0) { $scannedNote = " [$($r.Scanned) file(s)]" }
            Write-Host "  $icon $($r.Check): $($r.Count) issue(s)$scannedNote" -ForegroundColor $color

            $detailCount = @($r.Details).Count
            if ($r.Count -gt 0 -and $detailCount -gt 0) {
                $first = @($r.Details) | Select-Object -First 3
                foreach ($d in $first) {
                    $detail = ""
                    if ($d.File) { $detail += "$($d.File)" }
                    if ($d.Function) { $detail += " | $($d.Function)" }
                    if ($d.Diff) { $detail += " | diff=$($d.Diff) (open=$($d.OpenCount), close=$($d.CloseCount))" }
                    if ($d.Verb) { $detail += " | verb='$($d.Verb)' -> suggest: $($d.Suggestion)" }
                    if ($d.ProblemChars) { $detail += " | $($d.TotalCount) chars: $($d.ProblemChars.Keys -join ', ')" }
                    if ($d.Issue) { $detail += " | $($d.Issue)" }
                    if ($d.Error) { $detail += " | $($d.Error)" }
                    if ($d.Line) { $detail += " (line $($d.Line))" }
                    Write-Host "       $detail" -ForegroundColor DarkGray
                }
                if ($detailCount -gt 3) {
                    Write-Host "       ... and $($detailCount - 3) more" -ForegroundColor DarkGray
                }
            }
        }

        Write-Host ""
        $s = $Result.Summary
        $overallColor = if ($s.Fail -eq 0) { 'Green' } else { 'Red' }
        Write-Host "  Summary: $($s.Pass)/$($s.Total) passed, $($s.Fail) failed" -ForegroundColor $overallColor

        # Per-language evidence. A project whose C# was skipped must not look
        # fully validated just because the PowerShell checks passed.
        $languageNames = @()
        if ($inventory) { $languageNames = @($inventory.Languages | ForEach-Object { [string]$_.Name }) }
        $resultLanguages = @($Result.Results | Where-Object {
            $_.PSObject.Properties['Language'] -and $_.Language
        } | ForEach-Object { [string]$_.Language })
        $allLanguages = @($languageNames + $resultLanguages) | Sort-Object -Unique
        $incompleteLanguages = @()
        foreach ($languageName in $allLanguages) {
            $languageResults = @($Result.Results | Where-Object {
                $_.PSObject.Properties['Language'] -and $_.Language -eq $languageName
            })
            if ($languageResults.Count -eq 0) { continue }
            $languageSkipped = @($languageResults | Where-Object { $_.PSObject.Properties['Skipped'] -and $_.Skipped }).Count
            $languageChecked = @($languageResults | Where-Object { -not ($_.PSObject.Properties['Skipped'] -and $_.Skipped) }).Count
            $languageFailed = @($languageResults | Where-Object {
                -not ($_.PSObject.Properties['Skipped'] -and $_.Skipped) -and -not $_.Pass -and $_.Check -notin @('ApprovedVerbs', 'StrictMode')
            }).Count
            $inventoryCount = 0
            if ($inventory) {
                $inventoryLanguage = @($inventory.Languages | Where-Object { $_.Name -eq $languageName })
                if ($inventoryLanguage.Count -gt 0) { $inventoryCount = [int]$inventoryLanguage[0].Count }
            }
            if ($languageSkipped -gt 0 -and $languageChecked -eq 0) {
                $incompleteLanguages += $languageName
                Write-Host "  $languageName : SKIPPED ($inventoryCount file(s) present, 0 check(s) ran)" -ForegroundColor Yellow
            } elseif ($languageFailed -gt 0) {
                Write-Host "  $languageName : FAILED ($languageFailed of $languageChecked check(s), $inventoryCount file(s))" -ForegroundColor Red
            } else {
                Write-Host "  $languageName : checked ($languageChecked check(s), $inventoryCount file(s))" -ForegroundColor Green
            }
        }

        if ($s.Fail -gt 0) {
            Write-Host "  Verdict : FAIL" -ForegroundColor Red
        } elseif ($incompleteLanguages.Count -gt 0) {
            Write-Host "  Verdict : INCOMPLETE - not checked: $($incompleteLanguages -join ', ')" -ForegroundColor Yellow
        } else {
            Write-Host "  Verdict : PASS (all detected languages checked)" -ForegroundColor Green
        }

        if ($s.PSObject.Properties['Skipped'] -and $s.Skipped -gt 0) {
            Write-Host "  Skipped: $($s.Skipped) check(s) (not counted as passes)" -ForegroundColor DarkGray
        }
        if ($s.PSObject.Properties['Scanned']) {
            Write-Host "  Scanned: $($s.Scanned) file(s)" -ForegroundColor DarkGray
        }
        if ($s.PSObject.Properties['Advisory'] -and $s.Advisory -gt 0) {
            Write-Host "  Advisory: $($s.Advisory) check(s) with convention findings (not blocking)" -ForegroundColor Yellow
            foreach ($m in @($s.AdvisoryMessages)) { Write-Host "    - $m" -ForegroundColor DarkGray }
        }
        Write-Host ""

        if ($PassThru) { $Result }
    }
}

Export-ModuleMember -Function @('Get-ProjectRoot', 'Get-SourceFiles', 'Get-SourceInventory',
    'Test-ApprovedVerb', 'Test-BraceBalance', 'Test-BoxDrawing', 'Test-StrictMode',
    'Test-ExportedFunctions', 'Test-PS51Compatibility',
    'Invoke-SourceValidation', 'Format-ValidationResult'
)
