# ScriptHygiene.psm1 - enterprise hygiene metrics for JavaScript/TypeScript and Python.
#
# The C# gate uses Roslyn and the PowerShell gate uses ProcessMetrics. This
# module owns the same two questions for script languages:
#   duplicateFunctions - the same top-level function name defined in more than
#                        one file.
#   hardcodedPaths     - a file containing a machine-specific literal (drive
#                        letter, UNC share, /home or /Users path).
#
# This is deliberately a source scan, not a type-aware analysis. It measures a
# stable, explainable signal and ratchets it against a project-owned
# `script-baseline.json`; it never claims to replace the language's linter.
Set-StrictMode -Version 1.0

function Get-ScriptSourceFiles {
    <#
    .SYNOPSIS
        List the script sources for one language, excluding build/vendor noise.
    #>
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [Parameter(Mandatory)][ValidateSet('node', 'typescript', 'python')][string]$Language
    )

    $excludeSegments = @('.git', 'node_modules', 'dist', 'build', 'coverage', '.next', 'vendor',
        '.venv', 'venv', 'env', '__pycache__', '.pytest_cache', 'site-packages', 'obj', 'bin')
    $patterns = if ($Language -eq 'python') { @('*.py') } else { @('*.js', '*.mjs', '*.cjs', '*.ts', '*.tsx', '*.jsx') }
    $rootPath = (Get-Item -LiteralPath $ProjectRoot).FullName

    $files = @()
    foreach ($pattern in $patterns) {
        $files += @(Get-ChildItem -LiteralPath $rootPath -Recurse -File -Filter $pattern -ErrorAction SilentlyContinue |
            Where-Object {
                $relative = $_.FullName.Substring($rootPath.Length) -replace '^[\\/]+', ''
                $segments = $relative -split '[\\/]'
                $excluded = $false
                foreach ($segment in $segments) {
                    if ($segment -in $excludeSegments) { $excluded = $true; break }
                }
                if ($excluded) { return $false }
                if ($_.Name -match '\.d\.ts$') { return $false }
                return $true
            })
    }
    return @($files | Sort-Object FullName -Unique)
}

function Get-ScriptHygieneMetrics {
    <#
    .SYNOPSIS
        Measure duplicate top-level functions and hardcoded machine paths.
    #>
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [Parameter(Mandatory)][ValidateSet('node', 'typescript', 'python')][string]$Language
    )

    $files = @(Get-ScriptSourceFiles -ProjectRoot $ProjectRoot -Language $Language)
    $rootPath = (Get-Item -LiteralPath $ProjectRoot).FullName

    # ---- class 1: duplicateFunctions -----------------------------------------
    $definitions = @{}
    foreach ($file in $files) {
        $text = Get-Content -LiteralPath $file.FullName -Raw -ErrorAction SilentlyContinue
        if (-not $text) { continue }
        $names = @()
        if ($Language -eq 'python') {
            foreach ($match in [regex]::Matches($text, '(?m)^(?:async\s+)?def\s+([A-Za-z_]\w*)\s*\(')) {
                $names += $match.Groups[1].Value
            }
        } else {
            foreach ($match in [regex]::Matches($text, '(?m)^\s*(?:export\s+)?(?:async\s+)?function\s+([A-Za-z_$][\w$]*)\s*\(')) {
                $names += $match.Groups[1].Value
            }
            foreach ($match in [regex]::Matches($text, '(?m)^\s*(?:export\s+)?(?:const|let|var)\s+([A-Za-z_$][\w$]*)\s*=\s*(?:async\s*)?(?:\([^)]*\)|[A-Za-z_$][\w$]*)\s*=>')) {
                $names += $match.Groups[1].Value
            }
        }
        foreach ($name in $names) {
            if (-not $definitions.ContainsKey($name)) { $definitions[$name] = @() }
            if ($definitions[$name] -notcontains $file.Name) { $definitions[$name] += $file.Name }
        }
    }
    $duplicates = @($definitions.GetEnumerator() | Where-Object { $_.Value.Count -gt 1 })
    $totalNames = $definitions.Count
    $dupAdoption = if ($totalNames -eq 0) { 1.0 } else { (($totalNames - $duplicates.Count) / $totalNames) }
    $duplicateClass = [PSCustomObject]@{
        Class     = 'duplicateFunctions'
        Adopted   = ($totalNames - $duplicates.Count)
        Total     = $totalNames
        Adoption  = $dupAdoption
        Offenders = @($duplicates | ForEach-Object { "$($_.Key) ($($_.Value.Count) files)" })
        Metric    = 'top-level function names defined in more than one file'
        Description = 'No duplicate top-level function definitions'
    }

    # ---- class 2: hardcodedPaths ---------------------------------------------
    $hardPattern = '([A-Za-z]:\\|\\\\[A-Za-z0-9_.-]+\\|/(?:home|Users)/[^/\s''"]+/|file:///)'
    $hardFiles = @()
    foreach ($file in $files) {
        if ($file.Name -eq 'script-baseline.json') { continue }
        $text = Get-Content -LiteralPath $file.FullName -Raw -ErrorAction SilentlyContinue
        if ($text -and $text -match $hardPattern) {
            $hardFiles += $file.FullName.Substring($rootPath.Length) -replace '^[\\/]+', ''
        }
    }
    $fileCount = $files.Count
    $pathAdoption = if ($fileCount -eq 0) { 1.0 } else { (($fileCount - $hardFiles.Count) / $fileCount) }
    $hardcodedClass = [PSCustomObject]@{
        Class     = 'hardcodedPaths'
        Adopted   = ($fileCount - $hardFiles.Count)
        Total     = $fileCount
        Adoption  = $pathAdoption
        Offenders = @($hardFiles)
        Metric    = 'files containing a drive-letter, UNC, /home or /Users literal'
        Description = 'No machine-specific paths in source'
    }

    $classes = @($duplicateClass, $hardcodedClass)
    $parity = @($classes | Where-Object { $_.Adoption -ge 1.0 }).Count
    return [PSCustomObject]@{
        ProjectRoot  = $rootPath
        Language     = $Language
        FileCount    = $fileCount
        ClassCount   = $classes.Count
        ClassesAtParity = $parity
        MeanAdoption = (($classes | Measure-Object -Property Adoption -Average).Average)
        Classes      = $classes
    }
}

function New-ScriptBaseline {
    <#
    .SYNOPSIS
        Measure the current tree and write a project-owned script-baseline.json.
    #>
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [Parameter(Mandatory)][ValidateSet('node', 'typescript', 'python')][string]$Language
    )

    $metrics = Get-ScriptHygieneMetrics -ProjectRoot $ProjectRoot -Language $Language
    $classes = @{}
    foreach ($c in $metrics.Classes) {
        $classes[$c.Class] = [PSCustomObject]@{
            minAdoption  = [math]::Floor($c.Adoption * 10000) / 10000
            maxOffenders = @($c.Offenders).Count
        }
    }
    $baseline = [PSCustomObject]@{
        description   = 'Measured script-language hygiene envelope. Raise floors only as findings shrink.'
        generatedAtUtc = (Get-Date).ToUniversalTime().ToString('o')
        project       = (Split-Path -Leaf $ProjectRoot)
        language      = $Language
        fileCount     = $metrics.FileCount
        classes       = [PSCustomObject]$classes
    }
    $path = Join-Path $ProjectRoot 'script-baseline.json'
    $baseline | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $path -Encoding UTF8
    return $path
}

function Invoke-ScriptHygieneGate {
    <#
    .SYNOPSIS
        Ratchet the script metrics against the project's script-baseline.json.
    .DESCRIPTION
        Without a baseline the project is measured but SKIPPED, with the
        measured classes printed. With a baseline, floors are rounded down and
        ceilings are the current offender counts; a regression is a failure.
    #>
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [Parameter(Mandatory)][ValidateSet('node', 'typescript', 'python')][string]$Language
    )

    try {
        $metrics = Get-ScriptHygieneMetrics -ProjectRoot $ProjectRoot -Language $Language
    } catch {
        return [PSCustomObject]@{ Pass = $false; Skipped = $false; Reason = "measurement failed: $($_.Exception.Message)"; Metrics = $null }
    }

    $baselinePath = Join-Path $ProjectRoot 'script-baseline.json'
    if (-not (Test-Path -LiteralPath $baselinePath -PathType Leaf)) {
        foreach ($c in $metrics.Classes) {
            Write-Host ("    " + $c.Class + ": " + [math]::Round($c.Adoption * 100, 2) + "% (" + $c.Adopted + "/" + $c.Total + ")")
        }
        return [PSCustomObject]@{
            Pass = $true; Skipped = $true
            Reason = 'script project has no script-baseline.json (measured only, not enforced)'
            Metrics = $metrics
        }
    }

    $baseline = Get-Content -LiteralPath $baselinePath -Raw -Encoding UTF8 | ConvertFrom-Json
    $violations = [System.Collections.Generic.List[string]]::new()
    Write-Host "  [enterprise] $(Split-Path -Leaf $ProjectRoot) ($($metrics.FileCount) script file(s), language=$Language)"
    foreach ($c in $metrics.Classes) {
        Write-Host ("    " + $c.Class + ": " + [math]::Round($c.Adoption * 100, 2) + "% (" + $c.Adopted + "/" + $c.Total + ")")
        foreach ($o in @($c.Offenders)) { Write-Host ("      - " + $o) }
        $spec = $baseline.classes.$($c.Class)
        if (-not $spec) {
            $violations.Add("$($c.Class): no baseline entry")
            continue
        }
        $floor = [double]$spec.minAdoption
        $maxOffenders = [int]$spec.maxOffenders
        $offenderCount = @($c.Offenders).Count
        if ($c.Adoption -lt $floor) { $violations.Add("$($c.Class): adoption $([math]::Round($c.Adoption,4)) below floor $floor") }
        if ($offenderCount -gt $maxOffenders) { $violations.Add("$($c.Class): $offenderCount offenders above ceiling $maxOffenders") }
    }
    if ($violations.Count -gt 0) {
        Write-Host "  [enterprise] RATCHET VIOLATIONS:" -ForegroundColor Red
        foreach ($v in $violations) { Write-Host ("    ! " + $v) -ForegroundColor Red }
    }
    return [PSCustomObject]@{
        Pass = ($violations.Count -eq 0)
        Skipped = $false
        Reason = $(if ($violations.Count -gt 0) { 'ratchet violation' } else { 'within measured envelope' })
        Metrics = $metrics
    }
}

function Find-ScriptRatchetCandidates {
    <#
    .SYNOPSIS
        Suggest raise-only ratchet updates for script-baseline.json.
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [Parameter(Mandatory)][ValidateSet('node', 'typescript', 'python')][string]$Language
    )
    $metrics = Get-ScriptHygieneMetrics -ProjectRoot $ProjectRoot -Language $Language
    $baselinePath = Join-Path $ProjectRoot 'script-baseline.json'
    if (-not (Test-Path -LiteralPath $baselinePath -PathType Leaf)) { return @() }
    $base = Get-Content -LiteralPath $baselinePath -Raw -Encoding UTF8 | ConvertFrom-Json
    $candidates = [System.Collections.Generic.List[object]]::new()
    foreach ($c in $metrics.Classes) {
        $spec = $base.classes.$($c.Class)
        if (-not $spec) { continue }
        $floor = [double]$spec.minAdoption
        if ($c.Adoption -gt $floor + 0.00001) {
            [void]$candidates.Add([PSCustomObject]@{
                Class = $c.Class; Current = $c.Adoption; Floor = $floor
                SuggestedFloor = [math]::Floor($c.Adoption * 10000) / 10000
                Reason = 'adoption improved'
            })
        }
    }
    return @($candidates)
}

Export-ModuleMember -Function @(
    'Get-ScriptSourceFiles',
    'Get-ScriptHygieneMetrics',
    'New-ScriptBaseline',
    'Invoke-ScriptHygieneGate',
    'Find-ScriptRatchetCandidates'
)
