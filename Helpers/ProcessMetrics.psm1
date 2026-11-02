# ProcessMetrics.psm1 - lightweight adoption metrics for the _Tests harness.
Set-StrictMode -Version 1.0
function Get-TestProcessMetrics {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param([Parameter(Mandatory)][string]$ToolRoot)
    $files = @(Get-ChildItem -LiteralPath $ToolRoot -Recurse -File -Force -ErrorAction SilentlyContinue |
        Where-Object { $_.Extension -in @('.ps1','.psm1','.psd1','.yml','.yaml','.json') -and $_.FullName -notmatch '\\\.git\\' })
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
    [void]$classes.Add([PSCustomObject]@{
        Class = 'orphanModules'; Adopted = ($modules.Count - $orphanCount); Total = $modules.Count
        Adoption = (($modules.Count - $orphanCount) / $modTotal); Offenders = $orphans
        Metric = 'psm1 files not referenced anywhere else'; Description = 'No orphan module files'
    })

    # Class 2: duplicateFunctions - function names defined in more than one file.
    $defs = @{}
    foreach ($f in $files) {
        if ($f.FullName -match '\\Tests\\') { continue }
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
    [void]$classes.Add([PSCustomObject]@{
        Class = 'duplicateFunctions'; Adopted = ($totalNames - $dupNames.Count); Total = $totalNames
        Adoption = (($totalNames - $dupNames.Count) / $totalNames); Offenders = @($dupNames | ForEach-Object { "$($_.Key) ($($_.Value.Count) files)" })
        Metric = 'function names defined in more than one file'; Description = 'No duplicate function definitions'
    })

    # Class 3: hardcodedPaths - files constructing a path with a backslash separator.
    $hardFiles = @()
    foreach ($f in $files) {
        if ($f.Name -eq 'ProcessMetrics.psm1') { continue }
        if ($f.FullName -match '\\Tests\\') { continue }
        if ($f.Name -eq 'process-baseline.json') { continue }
        $raw = Get-Content -LiteralPath $f.FullName -Raw -ErrorAction SilentlyContinue
        if ($raw -and ($raw -match "Join-Path[^`r`n]*\\\\[^`r`n]*'")) { $hardFiles += $f.Name }
    }
    $fileTotal = if ($files.Count -gt 0) { $files.Count } else { 1 }
    [void]$classes.Add([PSCustomObject]@{
        Class = 'hardcodedPaths'; Adopted = ($files.Count - $hardFiles.Count); Total = $files.Count
        Adoption = (($files.Count - $hardFiles.Count) / $fileTotal); Offenders = $hardFiles
        Metric = 'files constructing a path with a backslash separator'; Description = 'No hardcoded Windows path separators'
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

Export-ModuleMember -Function @('Get-TestProcessMetrics','Compare-TestProcessTrend')