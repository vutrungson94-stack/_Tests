#!/usr/bin/env pwsh
<#
.SYNOPSIS
Pro interactive test runner - Multi-Language Edition (Synced with MkTest & Helpers)
 .DESCRIPTION
- Auto-discover project root and _Tests/Tests directory.
- Supports running PowerShell (Pester), C# (xUnit), TypeScript/JS (Vitest), Python (pytest) tests.
- Auto-link C# source code for successful test compilation.
- Integrated shortcut [G] to call MkTest.ps1 to regenerate tests in menu.
- Synced with MkTest.ps1 (updated OutputPath parameter, set $global:ScriptRoot).
#>
[CmdletBinding()]
param(
     # Directory containing test files (default _Tests/Tests or $env:TESTS_ROOT)
    [Alias('OutputPath')]
    [string]$TestsRoot = "",

     # Regex filter by file name/language
    [string]$Filter = "",

    [switch]$Coverage
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# ============================================================================
# PESTER (synced with MkTest.ps1)
# ============================================================================
function Import-Pester {
    $pester = Get-Module -ListAvailable -Name Pester | Sort-Object Version -Descending | Select-Object -First 1
    if (-not $pester -or $pester.Version.Major -lt 5) {
        Write-Host "`nInstalling Pester 5+ (CurrentUser)..." -ForegroundColor Yellow
        if (-not (Get-PackageProvider -Name NuGet -ListAvailable -ErrorAction SilentlyContinue)) {
            Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Force -Scope CurrentUser -ErrorAction Stop | Out-Null
        }
        try { Set-PSRepository -Name 'PSGallery' -InstallationPolicy Trusted -ErrorAction SilentlyContinue } catch {}
        Install-Module -Name Pester -MinimumVersion 5.0.0 -Force -SkipPublisherCheck -AllowClobber -Scope CurrentUser -ErrorAction Stop | Out-Null
    }
    Import-Module Pester -MinimumVersion 5.0.0 -ErrorAction Stop
}

try {
    Import-Pester
} catch {
    Write-Error "Cannot load Pester 5+. Please run: Install-Module Pester -Force -Scope CurrentUser"
    exit 1
}

# ============================================================================
# EXTERNAL TOOLS CHECK (Synced with MkTest)
# ============================================================================
$script:DotnetAvailable = Get-Command dotnet -ErrorAction SilentlyContinue
$script:NodeAvailable   = Get-Command node -ErrorAction SilentlyContinue
$script:PythonAvailable = Get-Command python -ErrorAction SilentlyContinue

function Invoke-SafeClear {
    try {
        Microsoft.PowerShell.Core\Clear-Host
    } catch {
        try { [Console]::Write("`e[2J`e[H") } catch {}
    }
}

function Write-MenuFrame {
    param(
        [string[]]$Lines,
        [int]$LastHeight = 0
    )
    $useRawUi = $true
    $useConsole = $true
    try {
        $null = $Host.UI.RawUI.WindowSize.Width
        $null = $Host.UI.RawUI.CursorPosition
    } catch {
        $useRawUi = $false
    }
    try {
        $null = [Console]::WindowWidth
        $null = [Console]::CursorTop
    } catch {
        $useConsole = $false
    }

    if (-not $useRawUi -or -not $useConsole) {
        Invoke-SafeClear
        foreach ($line in $Lines) { Write-Host $line }
        return $Lines.Count
    }

    $winW = [Math]::Max(40, [Console]::WindowWidth)
    $targetW = $winW - 1
    $height = [Math]::Max($LastHeight, $Lines.Count)

    try {
        [Console]::SetCursorPosition(0, 0)
    } catch {
        Invoke-SafeClear
    }

    $sb = [System.Text.StringBuilder]::new()
    for ($i = 0; $i -lt $height; $i++) {
        $line = if ($i -lt $Lines.Count) { $Lines[$i] } else { "" }
        if ($line.Length -gt $targetW) { $line = $line.Substring(0, $targetW) }
        $pad = ' ' * [Math]::Max(0, $targetW - $line.Length)
        [void]$sb.Append($line).Append($pad)
        if ($i -lt ($height - 1)) { [void]$sb.Append("`n") }
    }
    [Console]::Write($sb.ToString())

    return $Lines.Count
}

# ============================================================================
# AUTO-DISCOVERY (Fully synced with MkTest.ps1)
# ============================================================================
. (Join-Path $PSScriptRoot 'ProjectRoot.ps1')

$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
$testsDir = Split-Path $scriptDir -Parent          # _Tests
if (-not $testsDir) {
    Write-Error "Cannot determine _Tests directory from script location."
    exit 1
}
$defaultTestOutputDir = Join-Path $testsDir "Tests"

if ($TestsRoot) { $testOutputDir = $TestsRoot } 
elseif ($env:TESTS_ROOT) { $testOutputDir = $env:TESTS_ROOT } 
else { $testOutputDir = $defaultTestOutputDir }

if (-not (Test-Path $testOutputDir -PathType Container)) {
    Write-Error "Test output directory not found: $testOutputDir"
    exit 1
}

# ============================================================================
# PESTER ANALYSIS FUNCTION
# ============================================================================
function Get-TestStructure {
    param([string]$FilePath)
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($FilePath, [ref]$null, [ref]$null)
    $describes = $ast.FindAll({
        $node = $args[0]
        $node -is [System.Management.Automation.Language.CommandAst] -and $node.GetCommandName() -eq 'Describe'
    }, $true)
    $structure = @()
    foreach ($describe in $describes) {
        $nameElem = $null
        if ($describe.CommandElements.Count -ge 2) { $nameElem = $describe.CommandElements[1] }
        $describeName = if ($nameElem -is [System.Management.Automation.Language.StringConstantExpressionAst]) {
            $nameElem.Value
        } elseif ($nameElem) {
            ($nameElem.Extent.Text).Trim("'","""")
        } else {
            "<Describe>"
        }

        $its = $describe.FindAll({
            $node = $args[0]
            $node -is [System.Management.Automation.Language.CommandAst] -and $node.GetCommandName() -eq 'It'
        }, $true)
        $contexts = $describe.FindAll({
            $node = $args[0]
            $node -is [System.Management.Automation.Language.CommandAst] -and $node.GetCommandName() -eq 'Context'
        }, $true)
        $structure += @{ Name = $describeName; ItCount = $its.Count; ContextCount = $contexts.Count }
    }
    return $structure
}

# ============================================================================
# FILE SELECTION INTERFACE (MULTI-LANGUAGE) - added Config support
# ============================================================================
function Select-TestFile {
    param($TestFiles, $Filter)

    $allItems = @()
    $groups = $TestFiles | Group-Object Language
    foreach ($grp in $groups | Sort-Object Name) {
        $allItems += @{ Type = "Header"; Name = $grp.Name; Count = $grp.Count }
        foreach ($file in $grp.Group) {
            $structure = if ($grp.Name -eq "PS") { Get-TestStructure -FilePath $file.FullName } else { @() }
            $itSum = 0
            foreach ($s in @($structure)) {
                if ($null -ne $s -and $s.ContainsKey('ItCount')) { $itSum += [int]$s.ItCount }
            }
            $allItems += @{
                Type          = "File"
                Name          = $file.Name
                Path          = $file.FullName
                Language      = $grp.Name
                DescribeCount = @($structure).Count
                ItCount       = $itSum
                Structure     = $structure
            }
        }
    }

    if ($Filter) {
        $allItems = $allItems | Where-Object {
            $_.Type -eq "Header" -or $_.Name -match $Filter -or $_.Language -match $Filter
        }
    }

    $selectedIndex = 0
    $lastHeight = 0
    try {
        try { [Console]::CursorVisible = $false } catch {}
        while ($true) {
            $lines = @()
            $lines += ""
            $lines += "  PRO TEST RUNNER (Multi-Language Synced)"
            $lines += ""
            $lines += "  Output: $testOutputDir"
            $lines += ""

            $visibleNumber = 0
            $indexByNumber = @{}
            for ($i = 0; $i -lt $allItems.Count; $i++) {
                $item = $allItems[$i]
                $isSelected = $i -eq $selectedIndex
                if ($item.Type -eq "Header") {
                    $lines += ""
                    $lines += "  📁 [$($item.Name)] $($item.Count) files"
                    continue
                }

                $visibleNumber++
                $indexByNumber[$visibleNumber] = $i
                $badge = switch ($item.Language) {
                    "PS"  { "[PS]" }
                    "CS"  { "[C#]" }
                    "TS"  { "[TS]" }
                    "PY"  { "[PY]" }
                    "CFG" { "[CFG]" }
                    default { "[?]" }
                }
                $descInfo = if ($item.DescribeCount -gt 0) { " [$($item.DescribeCount) Describes]" } else { "" }
                $numLabel = $visibleNumber.ToString().PadLeft(2)
                $lines += "$(if($isSelected){'  ▶'}else{'   '}) [$numLabel] $badge $($item.Name)$descInfo"
            }

            $lines += ""
            $lines += "  [↑/↓] Move  [1..9] Quick Select  [Enter] Select  [F] Filter  [G] Generate  [Q] Quit"
            $lastHeight = Write-MenuFrame -Lines $lines -LastHeight $lastHeight
            $keyInfo = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
            $key = $keyInfo.VirtualKeyCode

            if ($key -eq 38) { # Up
                do { $selectedIndex = ($selectedIndex - 1 + $allItems.Count) % $allItems.Count } while ($allItems[$selectedIndex].Type -eq "Header")
            } elseif ($key -eq 40) { # Down
                do { $selectedIndex = ($selectedIndex + 1) % $allItems.Count } while ($allItems[$selectedIndex].Type -eq "Header")
            } elseif ($key -ge 49 -and $key -le 57) { # 1..9
                $n = [int][char]$keyInfo.Character - 48
                if ($indexByNumber.ContainsKey($n)) {
                    $selectedIndex = $indexByNumber[$n]
                    return @{ Action = "SelectFile"; Item = $allItems[$selectedIndex] }
                }
            } elseif ($key -eq 13) { # Enter
                if ($allItems[$selectedIndex].Type -eq "File") {
                    return @{ Action = "SelectFile"; Item = $allItems[$selectedIndex] }
                }
            } elseif ($key -eq 70) { # F
                $newFilter = Read-Host "`n  Filter"
                return @{ Action = "Filter"; Filter = $newFilter }
            } elseif ($key -eq 71) { # G
                return @{ Action = "Generate" }
            } elseif ($key -eq 81) { # Q
                return @{ Action = "Quit" }
            }
        }
    } finally {
        try { [Console]::CursorVisible = $true } catch {}
    }
}

# ============================================================================
# DESCRIBE SELECTION INTERFACE (PS ONLY)
# ============================================================================
function Select-DescribeBlock {
    param($FileItem)
    $structure = @($FileItem.Structure)
    $selectedIndex = 0
    $lastHeight = 0
    try {
        try { [Console]::CursorVisible = $false } catch {}
        while ($true) {
            $lines = @()
            $lines += ""
            $lines += "  DESCRIBE BLOCKS: $($FileItem.Name)"
            $lines += ""
            $lines += "$(if($selectedIndex -eq 0){'  ▶'}else{'   '}) [0] Run All Describes"
            $indexByNumber = @{ 0 = 0 }
            for ($i = 0; $i -lt $structure.Count; $i++) {
                $isSelected = ($i + 1) -eq $selectedIndex
                $n = $i + 1
                $indexByNumber[$n] = $n
                $lines += "$(if($isSelected){'  ▶'}else{'   '}) [$n] $($structure[$i].Name) [$($structure[$i].ItCount) Its]"
            }
            $lines += ""
            $lines += "  [↑/↓] Move  [0..9] Quick Select  [Enter] Select  [Esc] Back  [Q] Quit"
            $lastHeight = Write-MenuFrame -Lines $lines -LastHeight $lastHeight
            $keyInfo = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
            $key = $keyInfo.VirtualKeyCode
            if ($key -eq 38) { $selectedIndex = [Math]::Max(0, $selectedIndex - 1) }
            elseif ($key -eq 40) { $selectedIndex = [Math]::Min($structure.Count, $selectedIndex + 1) }
            elseif ($key -ge 48 -and $key -le 57) {
                $n = [int][char]$keyInfo.Character - 48
                if ($indexByNumber.ContainsKey($n)) {
                    if ($n -eq 0) { return @{ Action = "RunAll" } }
                    return @{ Action = "SelectDescribe"; Item = $structure[$n - 1] }
                }
            }
            elseif ($key -eq 13) {
                if ($selectedIndex -eq 0) { return @{ Action = "RunAll" } }
                else { return @{ Action = "SelectDescribe"; Item = $structure[$selectedIndex - 1] } }
            }
            elseif ($key -eq 27) { return @{ Action = "Back" } }
            elseif ($key -eq 81) { return @{ Action = "Quit" } }
        }
    } finally {
        try { [Console]::CursorVisible = $true } catch {}
    }
}

# ============================================================================
# RUN TEST BY TYPE
# ============================================================================
function Invoke-PesterTest {
    param([string]$TestPath, [string]$DescribeName = $null, [switch]$Coverage)
    Invoke-SafeClear
    Write-Host "  🚀 Running: $(Split-Path $TestPath -Leaf) $(if($DescribeName){"- $DescribeName"})`n" -ForegroundColor Green

    # 🔥 SYNC: Ensure $global:ScriptRoot exists before Pester runs discovery
    $projRoot = Find-ProjectRoot -StartPath $testOutputDir
    if (-not $projRoot) { $projRoot = Split-Path $testOutputDir -Parent }

    # Ensure common log functions exist (strict mode + generated test may call Write-Log)
    if (-not (Get-Command Write-Log -ErrorAction SilentlyContinue)) {
        function global:Write-Log {
            param([Parameter(ValueFromRemainingArguments = $true)] $Args)
            # no-op
        }
    }
    
    # Ensure GState exists (for old tests without mock lines)
    $gStateVar = Get-Variable -Name GState -Scope Global -ErrorAction SilentlyContinue
    if ($null -eq $gStateVar -or $null -eq $gStateVar.Value) {
        $global:GState = [PSCustomObject]@{
            ScriptRoot = $projRoot
            Colors     = @{}
            OS         = 'Windows'
            DotnetCmd  = 'dotnet'
        }
    } else {
        $global:GState = $gStateVar.Value
        if (-not ($global:GState.PSObject.Properties.Name -contains 'ScriptRoot')) {
            $global:GState | Add-Member -MemberType NoteProperty -Name ScriptRoot -Value $projRoot -Force
        } else {
            $global:GState.ScriptRoot = $projRoot
        }
    }
    
    # Ensure ScriptRoot in all scopes
    $ScriptRoot = $projRoot
    $script:ScriptRoot = $projRoot
    $global:ScriptRoot = $projRoot
    Write-Host "     📂 ScriptRoot set to: $projRoot" -ForegroundColor DarkGray

    $config = [PesterConfiguration]::Default
    $config.Run.Path = $TestPath
    $config.Run.Exit = $false
    $config.Run.PassThru = $true
    if ($DescribeName) { $config.Filter.FullName = "*$DescribeName*" }
    
    if ($Coverage) {
        $config.CodeCoverage.Enabled = $true
        $projRootForCoverage = Find-ProjectRoot -StartPath (Split-Path $TestPath -Parent)
        if (-not $projRootForCoverage) { $projRootForCoverage = Split-Path (Split-Path $TestPath -Parent) -Parent }
        Write-Host "     🔍 Coverage for: $projRootForCoverage" -ForegroundColor DarkGray
        $runnerBlacklist = @('Tester.ps1', 'gbuild.ps1', 'MkTest.ps1', 'deploy.ps1')
        $coveragePaths = Get-ChildItem -Path $projRootForCoverage -Include "*.psm1", "*.ps1" -Recurse -ErrorAction SilentlyContinue |
            Where-Object { $_.FullName -notmatch '[\\/](node_modules|\.git|_Tests|Tests|obj|bin)[\\/]' -and $_.FullName -notmatch '\.Tests\.ps1$' -and $_.Name -notin $runnerBlacklist } |
            Select-Object -ExpandProperty FullName
        if ($coveragePaths) { $config.CodeCoverage.Path = @($coveragePaths) }
    }
    
    try {
        $result = Invoke-Pester -Configuration $config
    } catch {
        Write-Host "`n❌ Error in Discovery/Execution process:" -ForegroundColor Red
        Write-Host $_.Exception.Message -ForegroundColor Red
        Write-Host "`n📌 Stack Trace:" -ForegroundColor DarkGray
        Write-Host $_.ScriptStackTrace -ForegroundColor DarkGray
        Write-Host "`n  Press any key to continue..." -ForegroundColor DarkGray
        $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
        return
    }

    if ($result) {
        if ($result.FailedCount -gt 0) {
            Write-Host "`n  ❌ FAILED ($($result.FailedCount)/$($result.TotalCount))" -ForegroundColor Red
            Write-Host "`n  Chi tiết lỗi:" -ForegroundColor Yellow
            foreach ($container in $result.Containers) {
                $containerPath = $null
                if ($container -and $container.PSObject -and ($container.PSObject.Properties.Name -contains 'Item')) {
                    $containerPath = $container.Item
                } elseif ($container -and $container.PSObject -and ($container.PSObject.Properties.Name -contains 'Name')) {
                    $containerPath = $container.Name
                } else {
                    $containerPath = "<container>"
                }
                foreach ($block in $container.Blocks) {
                    foreach ($test in $block.Tests) {
                        if ($test.Result -eq 'Failed') {
                            Write-Host "    File: $containerPath" -ForegroundColor Yellow
                            Write-Host "    📍 Describe: $($block.Name)" -ForegroundColor DarkYellow
                            Write-Host "    🧪 It: $($test.Name)" -ForegroundColor Red
                            if ($test.ErrorRecord) {
                                Write-Host "    ❗ Error: $($test.ErrorRecord.Exception.Message)" -ForegroundColor Red
                                Write-Host "    📌 Stack Trace:" -ForegroundColor DarkGray
                                Write-Host $test.ErrorRecord.ScriptStackTrace -ForegroundColor DarkGray
                            }
                            Write-Host ""
                        }
                    }
                }
            }
        } else {
            Write-Host "`n  ✅ PASSED ($($result.PassedCount)/$($result.TotalCount))" -ForegroundColor Green
        }
    }
    Write-Host "`n  Press any key to continue..." -ForegroundColor DarkGray
    $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
}

function Invoke-NonPesterTest {
    param($FileItem, $ProjectRoot)
    $lang = $FileItem.Language
    Invoke-SafeClear
    Write-Host "`n  🚀 Running: $($FileItem.Name) ($lang)" -ForegroundColor Green
    
    try {
        switch ($lang) {
            "CS" {
                if (-not $script:DotnetAvailable) { throw "dotnet CLI not found." }
                $tempDir = Join-Path $testOutputDir ".csproj_temp"
                if (-not (Test-Path $tempDir)) { New-Item -ItemType Directory -Path $tempDir -Force | Out-Null }
                
                # Clean up old .cs files to avoid conflict
                Remove-Item -Path (Join-Path $tempDir "*.cs") -Force -ErrorAction SilentlyContinue
                
                $projFile = Join-Path $tempDir "test.csproj"
                if (-not (Test-Path $projFile)) {
                    @"
<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <TargetFramework>net8.0</TargetFramework>
    <ImplicitUsings>enable</ImplicitUsings>
    <Nullable>enable</Nullable>
    <IsPackable>false</IsPackable>
  </PropertyGroup>
  <ItemGroup>
    <PackageReference Include="Microsoft.NET.Test.Sdk" Version="17.8.0" />
    <PackageReference Include="xunit" Version="2.6.2" />
    <PackageReference Include="xunit.runner.visualstudio" Version="2.5.4" />
  </ItemGroup>
</Project>
"@ | Set-Content $projFile -Encoding UTF8
                }
                
                # Copy Test File
                Copy-Item $FileItem.Path -Destination $tempDir -Force
                
                # 🔥 AUTO-FIND AND COPY C# SOURCE FILE (Extremely important for compilation)
                $baseName = $FileItem.BaseName -replace '\.Tests$', ''
                $sourceFile = Get-ChildItem -Path $ProjectRoot -Recurse -Filter "$baseName.cs" -ErrorAction SilentlyContinue | 
                              Where-Object { $_.FullName -notmatch '[\\/](bin|obj|_Tests|node_modules)[\\/]' } | 
                              Select-Object -First 1
                if ($sourceFile) {
                    Copy-Item $sourceFile.FullName -Destination $tempDir -Force
                    Write-Host "     📄 Linked source: $($sourceFile.Name)" -ForegroundColor DarkGray
                } else {
                    Write-Host "     ⚠️ Source file '$baseName.cs' not found. Compilation might fail." -ForegroundColor Yellow
                }
                
                Push-Location $tempDir
                dotnet test --nologo -v q
                Pop-Location
            }
            "TS" {
                if (-not $script:NodeAvailable) { throw "Node.js not found." }
                # 🔥 Run from Project Root (where package.json is) so vitest understands import paths
                $pkgJson = Get-ChildItem -Path $ProjectRoot -Filter "package.json" -Depth 2 -ErrorAction SilentlyContinue | Select-Object -First 1
                if ($pkgJson) {
                    Push-Location $pkgJson.DirectoryName
                    Write-Host "     📂 Running from: $($pkgJson.DirectoryName)" -ForegroundColor DarkGray
                    npx vitest run $FileItem.FullName --reporter=verbose
                    Pop-Location
                } else {
                    npx vitest run $FileItem.FullName --reporter=verbose
                }
            }
            "PY" {
                if (-not $script:PythonAvailable) { throw "Python not found." }
                # 🔥 Use python -m pytest to ensure correct environment
                python -m pytest $FileItem.FullName -v
            }
            default { Write-Host "No runner for $lang" -ForegroundColor Red }
        }
    } catch {
        Write-Host "`n  ❌ Error: $_" -ForegroundColor Red
    }
    Write-Host "`n  Press any key to continue..." -ForegroundColor DarkGray
    $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
}

# ============================================================================
# MKTEST CALL FUNCTION (REGENERATE TEST) - Synced parameters with MkTest.ps1
# ============================================================================
function Invoke-GenerateTests {
    $mkTestPath = Join-Path $scriptDir "MkTest.ps1"
    if (-not (Test-Path $mkTestPath)) {
        $mkTestPath = Join-Path $scriptDir "Tools\MkTest.ps1"
    }
    
    $projRoot = Find-ProjectRoot -StartPath $testOutputDir
    if (-not $projRoot) { $projRoot = Split-Path $testOutputDir -Parent }
    
    if (Test-Path $mkTestPath) {
        Invoke-SafeClear
        Write-Host "`nGenerating tests for project root: $projRoot`n" -ForegroundColor Magenta
        # Synced with MkTest.ps1: output to the exact directory Tester reads.
        & $mkTestPath -InputPath $projRoot -OutputPath $testOutputDir
        Write-Host "`n✅ Generation complete. Press any key to return..." -ForegroundColor Green
        $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
    } else {
        Write-Host "❌ MkTest.ps1 not found in $scriptDir!" -ForegroundColor Red
        $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
    }
}

# ============================================================================
# MAIN LOOP (Integrated ScriptRoot fix)
# ============================================================================
$testPatterns = @(
    @{ Pattern = "*.Tests.ps1"; Language = "PS" }
    @{ Pattern = "*.Tests.cs";  Language = "CS" }
    @{ Pattern = "*.test.ts";   Language = "TS" }
    @{ Pattern = "*.test.js";   Language = "TS" }
    @{ Pattern = "test_*.py";   Language = "PY" }
)

while ($true) {
    $projRoot = Find-ProjectRoot -StartPath $testOutputDir
    if (-not $projRoot) { $projRoot = Split-Path $testOutputDir -Parent }

    # 🔥 SYNC & FIX: Ensure $global:ScriptRoot is always set before menu displays.
    # This helps all PS tests inherit this variable without fully depending on the test script.
    $existingScriptRootVar = Get-Variable -Name ScriptRoot -Scope Global -ErrorAction SilentlyContinue
    if ($null -eq $existingScriptRootVar -or [string]::IsNullOrWhiteSpace([string]$existingScriptRootVar.Value)) {
        $global:ScriptRoot = $projRoot
    } else {
        # Update if project root changes (rare case)
        if ([string]$existingScriptRootVar.Value -ne [string]$projRoot) {
            Write-Host "  🔄 ScriptRoot changed from $($existingScriptRootVar.Value) to $projRoot" -ForegroundColor DarkYellow
            $global:ScriptRoot = $projRoot
        }
    }

    $allTestFiles = @()
    foreach ($tp in $testPatterns) {
        $files = Get-ChildItem -Path $testOutputDir -Recurse -Filter $tp.Pattern -File -ErrorAction SilentlyContinue |
            Where-Object { $_.FullName -notmatch '[\\/](node_modules|bin|obj)[\\/]' }
        foreach ($f in $files) {
            $allTestFiles += [PSCustomObject]@{
                FullName = $f.FullName
                Name     = $f.Name
                BaseName = $f.BaseName
                Language = $tp.Language
            }
        }
    }

    if (-not $allTestFiles) {
        Write-Host "No test files found in $testOutputDir" -ForegroundColor Yellow
        Write-Host "Press [G] to generate or [Q] to quit." -ForegroundColor DarkGray
        $key = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown").VirtualKeyCode
        if ($key -eq 71) { Invoke-GenerateTests; continue }
        elseif ($key -eq 81) { exit 0 }
        else { continue }
    }

    $fileResult = Select-TestFile -TestFiles $allTestFiles -Filter $Filter
    if ($fileResult.Action -eq "Filter") { $Filter = $fileResult.Filter; continue }
    if ($fileResult.Action -eq "Quit") { Invoke-SafeClear; exit 0 }
    if ($fileResult.Action -eq "Generate") { Invoke-GenerateTests; continue }
    
    $selectedFile = $fileResult.Item
    
    if ($selectedFile.Language -eq "PS") {
        do {
            $descResult = Select-DescribeBlock -FileItem $selectedFile
            if ($descResult.Action -eq "RunAll") {
                Invoke-PesterTest -TestPath $selectedFile.Path -Coverage:$Coverage
            } elseif ($descResult.Action -eq "SelectDescribe") {
                Invoke-PesterTest -TestPath $selectedFile.Path -DescribeName $descResult.Item.Name -Coverage:$Coverage
            } elseif ($descResult.Action -eq "Back") {
                break
            } elseif ($descResult.Action -eq "Quit") {
                Invoke-SafeClear; exit 0
            }
        } while ($true)
    } else {
        Invoke-SafeClear
        Write-Host "`n  🔧 Run $($selectedFile.Language) test: $($selectedFile.Name)?" -ForegroundColor Yellow
        Write-Host "  [Enter] Run  [Esc] Back  [Q] Quit" -ForegroundColor DarkGray
        $key = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown").VirtualKeyCode
        if ($key -eq 13) {
            Invoke-NonPesterTest -FileItem $selectedFile -ProjectRoot $projRoot
        } elseif ($key -eq 27) {
            continue
        } elseif ($key -eq 81) {
            Invoke-SafeClear; exit 0
        }
    }
}




