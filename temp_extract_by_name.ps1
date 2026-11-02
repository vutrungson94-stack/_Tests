param(
    [string]$FunctionNames,
    [string]$SubFileName,
    [string]$HeaderTitle
)
$FunctionNames = $FunctionNames -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ }
$src = 'C:\Users\dvlproeng-02\Desktop\TRUNG SON\backup\_Build\Modules\Orchestrator.psm1'
$lines = [System.IO.File]::ReadAllLines($src)
# Find top-level construct start lines (1-based)
$constructs = @()  # array of @{ Line; Type; Name }
for ($i = 0; $i -lt $lines.Count; $i++) {
    if ($lines[$i] -match '^\s*function\s+([A-Za-z][A-Za-z0-9_-]*)') {
        $constructs += @{ Line = $i+1; Type='function'; Name=$Matches[1] }
    } elseif ($lines[$i] -match '^\s*Export-ModuleMember') {
        $constructs += @{ Line = $i+1; Type='export'; Name='Export-ModuleMember' }
    }
}
# Determine ranges for requested functions
$ranges = @()
foreach ($fn in $FunctionNames) {
    $c = $constructs | Where-Object { $_.Type -eq 'function' -and $_.Name -eq $fn } | Select-Object -First 1
    if (-not $c) { throw "Function not found: $fn" }
    $start = $c.Line
    # find next construct after this one
    $next = $constructs | Where-Object { $_.Line -gt $start } | Sort-Object Line | Select-Object -First 1
    $end = if ($next) { $next.Line - 1 } else { $lines.Count }
    # trim trailing blank lines
    while ($end -gt $start -and [string]::IsNullOrWhiteSpace($lines[$end-1])) { $end-- }
    $ranges += @{ Start=$start; End=$end; Name=$fn }
    Write-Host "Range $fn : $start-$end"
}
# Build extracted content
$extracted = New-Object System.Collections.Generic.List[string]
$extracted.Add('# ============================================================================') | Out-Null
$extracted.Add("# $HeaderTitle") | Out-Null
$extracted.Add('# Dot-sourced by Orchestrator.psm1; shares module scope.') | Out-Null
$extracted.Add('# ============================================================================') | Out-Null
$extracted.Add('') | Out-Null
foreach ($r in $ranges) {
    for ($i = $r.Start; $i -le $r.End; $i++) { $extracted.Add($lines[$i-1]) }
    $extracted.Add('')
}
$subPath = "C:\Users\dvlproeng-02\Desktop\TRUNG SON\backup\_Build\Modules\$SubFileName"
[System.IO.File]::WriteAllLines($subPath, $extracted)
# Remove ranges from original
$skip = New-Object 'System.Collections.Generic.HashSet[int]'
foreach ($r in $ranges) { for ($i = $r.Start; $i -le $r.End; $i++) { [void]$skip.Add($i) } }
# Also remove one blank line after each removed block? We already trimmed; leave blanks.
$newLines = New-Object System.Collections.Generic.List[string]
for ($i = 1; $i -le $lines.Count; $i++) { if ($skip.Contains($i)) { continue }; $newLines.Add($lines[$i-1]) }
# Insert dot-source before '# Lazy module loader'
$markerIdx = -1
for ($i = 0; $i -lt $newLines.Count; $i++) { if ($newLines[$i] -match '^# Lazy module loader') { $markerIdx = $i; break } }
if ($markerIdx -lt 0) { throw 'marker not found' }
$dot = "if (Test-Path -LiteralPath (Join-Path `$PSScriptRoot '$SubFileName')) { . `"$(Join-Path `$PSScriptRoot '$SubFileName')`" }"
$newLines.Insert($markerIdx, $dot)
[System.IO.File]::WriteAllLines($src, $newLines)
# Fix BOM on both files
foreach ($f in @($src, $subPath)) {
    $text = [System.IO.File]::ReadAllText($f)
    $utf8Bom = New-Object System.Text.UTF8Encoding($true)
    [System.IO.File]::WriteAllText($f, $text, $utf8Bom)
}
Write-Host "Extracted $($FunctionNames -join ', ') into $SubFileName"
Remove-Item -LiteralPath $PSCommandPath -Force
