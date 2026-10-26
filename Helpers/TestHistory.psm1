
function Get-HistoryPath {
    if ($PSScriptRoot) {
        $moduleDir = Split-Path $PSScriptRoot -Parent
        return Join-Path $moduleDir '.test-history.json'
    }
    $testRoot = (Get-Location).Path
    return Join-Path $testRoot '.test-history.json'
}

function Add-TestHistoryEntry {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Name,
        [int]$Passed = 0,
        [int]$Failed = 0,
        [int]$Skipped = 0,
        [double]$Duration = 0.0,
        [string]$Timestamp
    )

Set-StrictMode -Version 1.0
    if (-not $Timestamp) { $Timestamp = (Get-Date -Format 'o') }
    $path = Get-HistoryPath
    $history = @()
    if (Test-Path $path) {
        try {
            $parsed = Get-Content $path -Raw | ConvertFrom-Json
            if ($parsed -is [array]) { $history = $parsed } elseif ($parsed) { $history = @($parsed) }
        } catch {}
    }
    $history += [PSCustomObject]@{
        Name = $Name
        Passed = $Passed
        Failed = $Failed
        Skipped = $Skipped
        Duration = $Duration
        Timestamp = $Timestamp
    }
    $history | ConvertTo-Json -Depth 5 | Set-Content -Path $path -Encoding UTF8 -Force
}

function Get-TestHistory {
    [CmdletBinding()]
    param()
    $path = Get-HistoryPath
    if (-not (Test-Path $path)) { return @() }
    try {
        $content = Get-Content $path -Raw -ErrorAction Stop
        $parsed = $content | ConvertFrom-Json -ErrorAction Stop
        if ($parsed -is [array]) { Write-Output -NoEnumerate $parsed; return }
        if ($parsed) { Write-Output -NoEnumerate @($parsed); return }
        Write-Output -NoEnumerate @(); return
    } catch { Write-Output -NoEnumerate @(); return }
}

function Clear-TestHistory {
    [CmdletBinding()]
    param()
    $path = Get-HistoryPath
    if (Test-Path $path) { Remove-Item $path -Force -ErrorAction SilentlyContinue }
}

export-modulemember -Function @('Add-TestHistoryEntry', 'Get-TestHistory', 'Clear-TestHistory')
