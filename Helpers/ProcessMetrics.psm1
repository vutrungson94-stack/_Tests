# ProcessMetrics.psm1 - lightweight adoption metrics for the _Tests harness.
Set-StrictMode -Version 1.0
function Get-TestProcessMetrics {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param([Parameter(Mandatory)][string]$ToolRoot)
$files = @(Get-ChildItem -LiteralPath $ToolRoot -Recurse -File -Force -ErrorAction SilentlyContinue |
    Where-Object { $_.Extension -in @('.ps1','.psm1','.psd1','.yml','.yaml','.json') -and $_.FullName -notmatch '[\\/]\.git[\\/]' })
    $classes = [System.Collections.Generic.List[object]]::new()

    # Class 1: orphanModules - helper/module files not referenced anywhere else.
    $modules = @(Get-ChildItem -LiteralPath $ToolRoot -Recurse -File -Filter *.psm1 -ErrorAction SilentlyContinue)
    $orphanCount = 0; $orphans = @()
    foreach ($m in $modules) {
        $base = $m.BaseName
        $refs = 0
        foreach ($f in $files) {
            if ($f.FullName -eq $m.FullName) { continue }
            $raw = Get-Content -LiteralPath $f.FullName -Raw -ErrorAction SilentlyContinue
            if ($raw -and $raw -match [regex]::Escape($base)) { $refs++ }
        }
        if ($refs -eq 0) { $orphanCount++; $orphans += $m.Name }
    }
    $modTotal = if ($modules.Count -gt 0) { $modules.Count } else { 1 }
    # No .psm1 files means no orphan modules: the class is vacuously at parity.
    # Dividing 0/1 made every single-file PowerShell tool look like a 0%
    # adoption failure and blocked it from ever committing a floor of 1.
    $modAdoption = if ($modules.Count -eq 0) { 1.0 } else { (($modules.Count - $orphanCount) / $modTotal) }
    [void]$classes.Add([PSCustomObject]@{
        Class = 'orphanModules'; Adopted = ($modules.Count - $orphanCount); Total = $modules.Count
        Adoption = $modAdoption; Offenders = $orphans
        Metric = 'psm1 files not referenced anywhere else'; Description = 'No orphan module files'
    })

    # Class 2: duplicateFunctions - function names defined in more than one file.
    $defs = @{}
    foreach ($f in $files) {
        if ($f.FullName -match '[\\/]Tests[\\/]') { continue }
        $raw = Get-Content -LiteralPath $f.FullName -Raw -ErrorAction SilentlyContinue
        if (-not $raw) { continue }
        foreach ($mm in [regex]::Matches($raw, '(?m)^\s*function\s+([A-Za-z][A-Za-z0-9_-]*)')) {
            $name = $mm.Groups[1].Value
            if (-not $defs.ContainsKey($name)) { $defs[$name] = @() }
            $defs[$name] += $f.Name
        }
    }
    $dupNames = @($defs.GetEnumerator() | Where-Object { $_.Value.Count -gt 1 -and $_.Key -ne 'global' })
    $totalNames = if ($defs.Count -gt 0) { $defs.Count } else { 1 }
    $dupAdoption = if ($defs.Count -eq 0) { 1.0 } else { (($totalNames - $dupNames.Count) / $totalNames) }
    [void]$classes.Add([PSCustomObject]@{
        Class = 'duplicateFunctions'; Adopted = ($totalNames - $dupNames.Count); Total = $totalNames
        Adoption = $dupAdoption; Offenders = @($dupNames | ForEach-Object { "$($_.Key) ($($_.Value.Count) files)" })
        Metric = 'function names defined in more than one file'; Description = 'No duplicate function definitions'
    })

    # Class 3: hardcodedPaths - files constructing a path with a backslash separator.
    $hardFiles = @()
    foreach ($f in $files) {
        if ($f.Name -eq 'ProcessMetrics.psm1') { continue }
        if ($f.FullName -match '[\\/]Tests[\\/]') { continue }
        if ($f.Name -eq 'process-baseline.json') { continue }
        $raw = Get-Content -LiteralPath $f.FullName -Raw -ErrorAction SilentlyContinue
        if ($raw -and ($raw -match "Join-Path[^`r`n]*\\\\[^`r`n]*'")) { $hardFiles += $f.Name }
    }
    $fileTotal = if ($files.Count -gt 0) { $files.Count } else { 1 }
    $pathAdoption = if ($files.Count -eq 0) { 1.0 } else { (($files.Count - $hardFiles.Count) / $fileTotal) }
    [void]$classes.Add([PSCustomObject]@{
        Class = 'hardcodedPaths'; Adopted = ($files.Count - $hardFiles.Count); Total = $files.Count
        Adoption = $pathAdoption; Offenders = $hardFiles
        Metric = 'files constructing a path with a backslash separator'; Description = 'No hardcoded Windows path separators'
    })

    # Class 4: dependencyGraph - local module imports must not form cycles.
    $moduleNames = @($modules | ForEach-Object { $_.BaseName })
    $nameSet = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($n in $moduleNames) { [void]$nameSet.Add($n) }
    $adj = @{}
    foreach ($m in $modules) { $adj[$m.BaseName] = [System.Collections.Generic.List[string]]::new() }
    foreach ($m in $modules) {
        $raw = Get-Content -LiteralPath $m.FullName -Raw -ErrorAction SilentlyContinue
        if (-not $raw) { continue }
        foreach ($mm in [regex]::Matches($raw, "Import-Module\s+(?:-Name\s+)?['""]?([A-Za-z0-9_.-]+)")) {
            $dep = $mm.Groups[1].Value
            if ($nameSet.Contains($dep) -and $dep -ne $m.BaseName) {
                if (-not $adj[$m.BaseName].Contains($dep)) { [void]$adj[$m.BaseName].Add($dep) }
            }
        }
    }
    $color = [System.Collections.Generic.Dictionary[string,int]]::new() # 0=unvisited,1=visiting,2=done
    foreach ($n in $moduleNames) { $color[$n] = 0 }
    $inCycle = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $dfs = {
        param($node, $path)
        $color[$node] = 1
        foreach ($dep in $adj[$node]) {
            if ($color[$dep] -eq 0) { & $dfs $dep ($path + @($dep)) }
            elseif ($color[$dep] -eq 1) {
                # back edge -> cycle
                $start = [Array]::IndexOf($path, $dep)
                if ($start -ge 0) {
                    foreach ($c in $path[$start..($path.Count-1)]) { [void]$inCycle.Add($c) }
                    [void]$inCycle.Add($dep)
                }
            }
        }
        $color[$node] = 2
    }
    foreach ($n in $moduleNames) {
        if ($color[$n] -eq 0) { & $dfs $n @($n) }
    }
    $cycleCount = $inCycle.Count
    $totalMods = if ($modules.Count -gt 0) { $modules.Count } else { 1 }
    $depAdoption = if ($modules.Count -eq 0) { 1.0 } else { (($modules.Count - $cycleCount) / $totalMods) }
    [void]$classes.Add([PSCustomObject]@{
        Class = 'dependencyGraph'; Adopted = ($modules.Count - $cycleCount); Total = $modules.Count
        Adoption = $depAdoption; Offenders = @($inCycle)
        Metric = 'local module imports must not form cycles'; Description = 'No circular module dependencies'
    })

    $parity = @($classes | Where-Object { $_.Adoption -ge 1.0 }).Count
    return [PSCustomObject]@{
        ToolRoot = $ToolRoot; ClassCount = $classes.Count; ClassesAtParity = $parity
        MeanAdoption = (($classes | Measure-Object -Property Adoption -Average).Average)
        Classes = $classes; TotalRemaining = ($classes | Measure-Object -Property Total -Sum).Sum - ($classes | Measure-Object -Property Adopted -Sum).Sum
    }
}

function Compare-TestProcessTrend {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param([Parameter(Mandatory)]$Metrics, [Parameter(Mandatory)][string]$ToolRoot)
    $baselinePath = Join-Path $ToolRoot 'process-baseline.json'
    $hasFloor = $false; $regressions = @()
    if (Test-Path -LiteralPath $baselinePath) {
        $base = Get-Content -LiteralPath $baselinePath -Raw | ConvertFrom-Json
        $hasFloor = $true
        foreach ($c in $Metrics.Classes) {
            $floor = $base.adoptionFloor.$($c.Class).minAdoption
            if ($null -ne $floor -and $c.Adoption -lt $floor) {
                $regressions += [PSCustomObject]@{ Class = $c.Class; Current = $c.Adoption; Floor = $floor }
            }
        }
    }
    return [PSCustomObject]@{ HasFloor = $hasFloor; Regressions = $regressions }
}

function Find-ProcessRatchetCandidates {
    <#
    .SYNOPSIS
        Suggest raise-only ratchet updates for process-baseline.json.
    .DESCRIPTION
        Compares the live metrics to the committed baseline. A class is a
        candidate only when its current adoption is strictly higher than the
        committed floor (or its offender count is strictly lower than the
        ceiling). Suggestions are advisory; the floor is never raised to make
        a run green (AGENTS.md §4).
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory)][string]$ToolRoot
    )
    $metrics = Get-TestProcessMetrics -ToolRoot $ToolRoot
    $baselinePath = Join-Path $ToolRoot 'process-baseline.json'
    if (-not (Test-Path -LiteralPath $baselinePath)) { return @() }
    $base = Get-Content -LiteralPath $baselinePath -Raw | ConvertFrom-Json
    $candidates = [System.Collections.Generic.List[object]]::new()
    foreach ($c in $metrics.Classes) {
        $spec = $base.adoptionFloor.$($c.Class)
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

Export-ModuleMember -Function @('Get-TestProcessMetrics','Compare-TestProcessTrend','Find-ProcessRatchetCandidates')