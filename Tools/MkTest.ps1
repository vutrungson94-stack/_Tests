<#
.SYNOPSIS
    Multi-language test generator (PowerShell/C#/TS/JS/Python/Config).
.DESCRIPTION
    Scan source code from InputPath and generate corresponding test file to OutputPath (or _Tests/Tests).
    - PowerShell: Pester 5+ (tạo skeleton theo function/parameter AST)
    - C#: xUnit (based on Helpers/csharp-analyzer.exe if available)
    - TypeScript/JS: Vitest (based on Helpers/analyzer-ts.mjs if available)
    - Python: pytest (based on Helpers/analyzer-py.py if available)
    - JSON/XML/YAML: basic parse validation (Pester)
.PARAMETER InputPath
    File or folder to scan.
.PARAMETER OutputPath
    Output directory. If empty: use $env:TESTS_ROOT or _Tests/Tests.
.PARAMETER SkipExisting
    Skip if test file already exists.
.PARAMETER IncludeConfig
    Include JSON/XML/YAML/YML.
.PARAMETER PreserveStructure
    (Backup) Preserve directory structure when exporting test.
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$InputPath,

    [string]$OutputPath = "",

    [switch]$SkipExisting,

    [switch]$IncludeConfig,

    [switch]$PreserveStructure
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# ============================================================================
# 0. PESTER (PowerShell tests)
# ============================================================================
function Ensure-Pester {
    $pester = Get-Module -ListAvailable -Name Pester | Sort-Object Version -Descending | Select-Object -First 1
    if (-not $pester -or $pester.Version.Major -lt 5) {
        Write-Host "`nInstalling Pester 5+ (CurrentUser)..." -ForegroundColor Yellow
        if (-not (Get-PackageProvider -Name NuGet -ListAvailable -ErrorAction SilentlyContinue)) {
            Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Force -Scope CurrentUser | Out-Null
        }
        try { Set-PSRepository -Name 'PSGallery' -InstallationPolicy Trusted -ErrorAction SilentlyContinue } catch {}
        Install-Module -Name Pester -MinimumVersion 5.0.0 -Force -SkipPublisherCheck -AllowClobber -Scope CurrentUser | Out-Null
    }
    Import-Module Pester -MinimumVersion 5.0.0 -ErrorAction Stop
}

try {
    Ensure-Pester
} catch {
    Write-Error "Cannot load Pester 5+. Please run: Install-Module Pester -Force -Scope CurrentUser"
    exit 1
}

# ============================================================================
# 1. GLOBAL CONFIG / EXTENSIONS / BLACKLIST
# ============================================================================
$script:DotnetAvailable = Get-Command dotnet -ErrorAction SilentlyContinue
$script:NodeAvailable   = Get-Command node -ErrorAction SilentlyContinue
$script:PythonAvailable = Get-Command python -ErrorAction SilentlyContinue

$script:KnownExternalCLIs = @(
    'adb','keytool','dotnet','git','npm','yarn','pnpm','gradle','java','python','node','xcrun','xcodebuild','pod'
)

$script:CommonCommandNames = @(
    'Out-Null','Write-Host','Write-Output','Write-Warning','Write-Error','Write-Verbose','Write-Debug','Write-Information',
    'Get-Item','Get-ChildItem','New-Item','Remove-Item','Copy-Item','Move-Item','Test-Path','Join-Path','Split-Path','Resolve-Path',
    'Get-Content','Set-Content','Add-Content','Out-File','Select-Object','Where-Object','ForEach-Object','Sort-Object','Group-Object','Measure-Object',
    'Get-Date','Get-Location','Set-Location','Get-Command','Import-Module','Remove-Module','Get-Module','Add-Member','Start-Sleep','Read-Host','Tee-Object',
    'ConvertFrom-Json','ConvertTo-Json'
)

if ($PSScriptRoot) {
    $script:HelpersDir = Join-Path (Split-Path $PSScriptRoot -Parent) "Helpers"
} else {
    $script:HelpersDir = Join-Path (Get-Location).Path "Helpers"
}

$script:BlacklistPatterns = @(
    '*.cache','*.lock','*.tmp','*.temp','*.bak','*.backup','*.swp',
    '*.log','*.logs','*.trace','*.dll','*.exe','*.pdb','*.nupkg',
    'package-lock.json','yarn.lock','pnpm-lock.yaml','settings.json',
    'Tester.ps1','gbuild.ps1','MkTest.ps1'
)

$script:BlacklistFolders = @(
    'bin','obj','node_modules','.git','.vs','.idea','.vscode',
    'logs','cache','temp','tmp','dist','build','publish','_Tests'
)

$script:BlacklistFoldersPattern = '[\\/](\.git|\.vs|\.vscode|\.idea|node_modules|bin|obj|logs|cache|temp|tmp|dist|build|publish|_Tests)[\\/]'

$PowerShellExtensions = @('.ps1', '.psm1')
$SourceCodeExtensions = @('.cs', '.ts', '.js', '.py')
$ConfigExtensions     = @('.json', '.xml', '.yaml', '.yml')

# Optional helper module (if exists)
$script:PSAnalyzerHelper = Join-Path (Split-Path $PSScriptRoot -Parent) "Helpers/analyzer-ps.psm1"
if (Test-Path $script:PSAnalyzerHelper) {
    try { Import-Module $script:PSAnalyzerHelper -Force -ErrorAction SilentlyContinue } catch {}
}

# ============================================================================
# 2. UTILITIES
# ============================================================================
function Test-IsBlacklisted {
    param([Parameter(Mandatory)] [string]$Path)

    $fileName = Split-Path $Path -Leaf
    foreach ($pattern in $script:BlacklistPatterns) {
        if ($fileName -like $pattern) { return $true }
    }

    if ($Path -match $script:BlacklistFoldersPattern) { return $true }
    return $false
}

function Get-RelativePath {
    param(
        [Parameter(Mandatory)] [string]$BasePath,
        [Parameter(Mandatory)] [string]$TargetPath
    )

    if ([System.IO.Path].GetMethod('GetRelativePath')) {
        return [System.IO.Path]::GetRelativePath($BasePath, $TargetPath)
    }

    $sep = [System.IO.Path]::DirectorySeparatorChar
    $baseAbs = (Resolve-Path $BasePath -ErrorAction Stop).Path
    $targetAbs = (Resolve-Path $TargetPath -ErrorAction Stop).Path

    $baseUri = [System.Uri]::new(($baseAbs.TrimEnd($sep) + $sep), [System.UriKind]::Absolute)
    $targetUri = [System.Uri]::new($targetAbs, [System.UriKind]::Absolute)
    return [System.Uri]::UnescapeDataString($baseUri.MakeRelativeUri($targetUri).ToString()) -replace '/', $sep
}

. (Join-Path $PSScriptRoot 'ProjectRoot.ps1')

function Get-SourceFilesClean {
    param(
        [Parameter(Mandatory)] [string]$Path,
        [Parameter(Mandatory)] [string[]]$AllowedExtensions
    )

    if (-not (Test-Path $Path)) { return @() }

    if (Test-Path $Path -PathType Leaf) {
        $it = Get-Item $Path
        if ($it.Extension.ToLower() -in $AllowedExtensions -and -not (Test-IsBlacklisted -Path $it.FullName)) {
            return @($it)
        }
        return @()
    }

    Get-ChildItem -Path $Path -Recurse -File -ErrorAction SilentlyContinue |
        Where-Object {
            $_.Extension.ToLower() -in $AllowedExtensions -and
            -not (Test-IsBlacklisted -Path $_.FullName)
        }
}

# ============================================================================
# 3. POWERSHELL ANALYZER / GENERATOR (Pester)
# ============================================================================
function Get-PSFunctionMetas {
    param([Parameter(Mandatory)] [string]$FilePath)

    $tokens = $null; $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($FilePath, [ref]$tokens, [ref]$errors)
    if ($errors -and $errors.Count -gt 0) {
        throw "Syntax errors in PowerShell file: $FilePath`n$($errors | Out-String)"
    }

    $funcAsts = $ast.FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)
    $out = @()
    foreach ($f in $funcAsts) {
        $pMetas = @()
        $paramNodes = @()
        if ($null -ne $f.Body -and $null -ne $f.Body.ParamBlock -and $null -ne $f.Body.ParamBlock.Parameters) {
            $paramNodes = @($f.Body.ParamBlock.Parameters | Where-Object { $_ -ne $null })
        }
        foreach ($p in $paramNodes) {
            $pName = $p.Name.VariablePath.UserPath

            $typeName = "object"
            if ($p.StaticType) { $typeName = $p.StaticType.FullName }
            elseif ($p.Attributes.TypeName) { $typeName = $p.Attributes.TypeName.FullName }

            $mandatory = $false
            foreach ($attr in $p.Attributes) {
                if ($attr -is [System.Management.Automation.Language.AttributeAst] -and $attr.TypeName.Name -eq 'Parameter') {
                    foreach ($na in $attr.NamedArguments) {
                        if ($na.ArgumentName -eq 'Mandatory' -and $na.Argument -and $na.Argument.Value -eq $true) {
                            $mandatory = $true
                        }
                    }
                }
            }

            $validateSet = @()
            foreach ($attr in $p.Attributes) {
                if ($attr -is [System.Management.Automation.Language.AttributeAst] -and $attr.TypeName.Name -eq 'ValidateSet') {
                    foreach ($a in $attr.PositionalArguments) {
                        if ($a -is [System.Management.Automation.Language.StringConstantExpressionAst]) { $validateSet += $a.Value }
                    }
                }
            }

            $pMetas += [PSCustomObject]@{
                Name       = $pName
                Type       = $typeName
                Mandatory  = $mandatory
                ValidateSet = $validateSet
            }
        }

        $out += [PSCustomObject]@{
            Name       = $f.Name
            Parameters = $pMetas
        }
    }
    return $out
}

function New-PSArgValue {
    param(
        [Parameter(Mandatory)] [pscustomobject]$ParamMeta,
        [Parameter(Mandatory)] [string]$Indent
    )

    $n = $ParamMeta.Name
    $t = "object"
    if ($null -ne $ParamMeta.Type -and -not [string]::IsNullOrWhiteSpace([string]$ParamMeta.Type)) {
        $t = [string]$ParamMeta.Type
    }
    $t = $t.ToLower()
    $vs = $ParamMeta.ValidateSet

    if ($vs -and $vs.Count -gt 0) {
        return @{ Setup = "$Indent`$$n = '$($vs[0])'"; Call = "-$n `$$n" }
    }

    if ($t -match 'switchparameter') {
        # SwitchParameter: only pass -Name (do not pass :$true to avoid parse error in PS5.1)
        return @{ Setup = "$Indent`$$n = `$true"; Call = "-$n" }
    }
    if ($t -match 'bool') {
        return @{ Setup = "$Indent`$$n = `$true"; Call = "-$n `$$n" }
    }
    if ($t -match 'int|long|double|single|float|decimal') {
        $val = if ($n -match 'Timeout|Delay|Wait|Interval') { 5000 }
        elseif ($n -match 'Port') { 8080 }
        elseif ($n -match 'Count|Max|Limit|Size') { 10 }
        elseif ($n -match 'Level|Depth|Retry') { 2 }
        else { 1 }
        return @{ Setup = "$Indent`$$n = $val"; Call = "-$n `$$n" }
    }

    # Heuristic by name
    if ($n -match '(?i)Path|Dir|Folder|File|Root|Output') {
        return @{
            Setup = @(
                "$Indent`$$n = Join-Path `$TestDrive 'test-$n'"
                "$Indent New-Item -ItemType Directory -Path `$$n -Force | Out-Null"
            ) -join "`n"
            Call  = "-$n `$$n"
        }
    }

    if ($t -match '\[\]$') {
        return @{ Setup = "$Indent`$$n = @('test')"; Call = "-$n `$$n" }
    }

    if ($t -match 'hashtable') {
        return @{ Setup = "$Indent`$$n = @{}"; Call = "-$n `$$n" }
    }
    if ($t -match 'scriptblock') {
        return @{ Setup = "$Indent`$$n = { `$true }"; Call = "-$n `$$n" }
    }

    return @{ Setup = "$Indent`$$n = 'test-value'"; Call = "-$n `$$n" }
}

function New-PowerShellTest {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string]$SourceFilePath,
        [Parameter(Mandatory)] [string]$ProjectRoot,
        [Parameter(Mandatory)] [string]$SourceRelativePathFromTestsDir
    )

    # Always use internal analyzer for stability (avoid depending on helper module output shape).
    $funcs = Get-PSFunctionMetas -FilePath $SourceFilePath

    $sourceAbs = (Resolve-Path $SourceFilePath).Path
    $projectRootAbs = (Resolve-Path $ProjectRoot).Path
    $relFromRoot = Get-RelativePath -BasePath $projectRootAbs -TargetPath $sourceAbs
    $relFromRootNorm = ($relFromRoot -replace '\\', '/')

    # The tool root is the FIRST segment of the source path. The generated test
    # needs TWO roots and conflating them is what let the build write outside
    # the system: $global:ScriptRoot was the PROJECT (workspace) root, so every
    # artifact resolver that anchors on the tool root (logs, reports, state,
    # cache) wrote into the workspace, and the version manifest - which climbs
    # one level further - landed next to it. ScriptRoot must be the TOOL root;
    # the project root stays available for source lookup only. The segment is
    # derived from the supplied path, never from a hardcoded tool name.
    $toolDirName = ''
    $relRest = $relFromRootNorm
    if ($relFromRootNorm -match '^([^/]+)/(.+)$') {
        $toolDirName = $Matches[1]
        $relRest = $Matches[2]
    }
    $toolRootExpr = if ($toolDirName) { "Join-Path `$global:ProjectRoot '$toolDirName'" } else { '$global:ProjectRoot' }

    $loadBlock = @"
`$ErrorActionPreference = 'Stop'
`$global:ProjectRoot = '$projectRootAbs'
`$global:ScriptRoot = $toolRootExpr
`$sourcePath = Join-Path `$global:ScriptRoot '$relRest'
if (-not (Test-Path `$sourcePath)) { throw "Source file not found: `$sourcePath" }
if (`$sourcePath -match '\.psm1$') {
    Import-Module `$sourcePath -Force -Global -ErrorAction Stop
} else {
    . `$sourcePath
}
"@

    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine("# Auto-generated Pester tests for $SourceRelativePathFromTestsDir")
    [void]$sb.AppendLine($loadBlock)
    [void]$sb.AppendLine("BeforeAll { `$env:NON_INTERACTIVE = 'true' }")

    if (-not $funcs -or $funcs.Count -eq 0) {
        [void]$sb.AppendLine("Describe 'No functions found' { It 'Has nothing to test' { `$true | Should -Be `$true } }")
        return $sb.ToString()
    }

    foreach ($f in $funcs) {
        $setupLines = @()
        $callParts  = @()
        $params = @()
        if ($null -ne $f -and $f.PSObject -and ($f.PSObject.Properties.Name -contains 'Parameters')) {
            if ($null -ne $f.Parameters) { $params = @($f.Parameters) }
        } elseif ($null -ne $f -and $f.PSObject -and ($f.PSObject.Properties.Name -contains 'Params')) {
            if ($null -ne $f.Params) { $params = @($f.Params) }
        } else {
            $params = @()
        }
        foreach ($p in $params) {
            $arg = New-PSArgValue -ParamMeta $p -Indent "            "
            if ($arg.Setup) { $setupLines += $arg.Setup }
            if ($arg.Call) { $callParts += $arg.Call }
        }
        $setupText = if ($setupLines.Count -gt 0) { ($setupLines -join "`n") } else { "            # No parameters" }
        $callText  = $callParts -join " "

        [void]$sb.AppendLine("")
        [void]$sb.AppendLine("Describe '$($f.Name)' {")
        [void]$sb.AppendLine("    It 'Should not throw' {")
        [void]$sb.AppendLine("        # Arrange")
        [void]$sb.AppendLine($setupText)
        [void]$sb.AppendLine("        # Act & Assert")
        [void]$sb.AppendLine("        { $($f.Name) $callText } | Should -Not -Throw")
        [void]$sb.AppendLine("    }")
        [void]$sb.AppendLine("}")
    }

    return $sb.ToString()
}

# ============================================================================
# 4. C# ANALYZER (xUnit)
# ============================================================================
function Get-CSharpAnalysis {
    param([Parameter(Mandatory)] [string]$FilePath)
    # The analyzer used to be a checked-in 80 MB single-file binary built on
    # another machine (its restore artifacts still carried that machine's
    # paths). It is not reproducible from the source, and it only ever ran
    # on win-x64. The source IS in the tree, so the analyzer is built from
    # it on demand; the exe is only used when it happens to be present.
    $analyzerExe = Join-Path $script:HelpersDir "csharp-analyzer.exe"
    if (Test-Path -LiteralPath $analyzerExe) {
        try {
            $json = & $analyzerExe $FilePath 2>$null
            return $json | ConvertFrom-Json -ErrorAction SilentlyContinue
        } catch { return $null }
    }

    $project = Join-Path $script:HelpersDir 'Analyzer.CSharp/Analyzer.CSharp.csproj'
    if (-not (Test-Path -LiteralPath $project)) { return $null }
    $dotnet = Get-Command dotnet -ErrorAction SilentlyContinue
    if (-not $dotnet) { return $null }
    try {
        $json = & $dotnet.Source run --project $project -c Release --nologo -- $FilePath 2>$null
        $text = ($json | Out-String).Trim()
        if (-not $text) { return $null }
        return $text | ConvertFrom-Json -ErrorAction SilentlyContinue
    } catch { return $null }
}

function New-CSharpTest {
    param($Analysis)
    if (-not $Analysis -or -not $Analysis.items -or $Analysis.items.Count -eq 0) { return "// No C# types to test." }

    $all = @()
    foreach ($item in $Analysis.items) {
        $className = $item.name
        $t = @"
using Xunit;

public class ${className}Tests
{
    [Fact]
    public void CanCreate()
    {
        var instance = new $className();
        Assert.NotNull(instance);
    }
}
"@
        $all += $t
    }
    return ($all -join "`n")
}

# ============================================================================
# 5. TS/JS ANALYZER (Vitest)
# ============================================================================
function Get-TypeScriptAnalysis {
    param([Parameter(Mandatory)] [string]$FilePath)
    if (-not $script:NodeAvailable) { return $null }
    $analyzerPath = Join-Path $script:HelpersDir "analyzer-ts.mjs"
    if (-not (Test-Path $analyzerPath)) { return $null }
    try {
        $json = node $analyzerPath $FilePath 2>$null
        return $json | ConvertFrom-Json -ErrorAction SilentlyContinue
    } catch { return $null }
}

function New-TypeScriptTest {
    param(
        $Analysis,
        [Parameter(Mandatory)] [string]$ImportPath
    )

    if (-not $Analysis -or -not $Analysis.items -or $Analysis.items.Count -eq 0) { return "// No TypeScript exports to test." }

    $tests = @()
    foreach ($item in $Analysis.items) {
        $name = $item.name
        if ($item.kind -in @("function", "custom_hook", "react_component")) {
            $tests += "  it('$name is callable', () => { expect(target.$name).toBeDefined(); });"
        }
    }

    return @"
import { describe, it, expect } from 'vitest';
import * as target from '$ImportPath';

describe('$ImportPath', () => {
$($tests -join "`n")
});
"@
}

# ============================================================================
# 6. PYTHON ANALYZER (pytest)
# ============================================================================
function Get-PythonAnalysis {
    param([Parameter(Mandatory)] [string]$FilePath)
    if (-not $script:PythonAvailable) { return $null }
    $analyzerPath = Join-Path $script:HelpersDir "analyzer-py.py"
    if (-not (Test-Path $analyzerPath)) { return $null }
    try {
        $json = python $analyzerPath $FilePath 2>$null
        return $json | ConvertFrom-Json -ErrorAction SilentlyContinue
    } catch { return $null }
}

function New-PythonTest {
    param(
        $Analysis,
        [Parameter(Mandatory)] [string]$ModuleName
    )
    if (-not $Analysis -or -not $Analysis.items -or $Analysis.items.Count -eq 0) { return "# No Python functions to test." }

    $tests = @()
    foreach ($item in $Analysis.items) {
        $funcName = $item.name
        $tests += @"
def test_$funcName():
    assert callable($funcName)
"@
    }

    return @"
import sys, os
sys.path.insert(0, os.path.join(os.path.dirname(__file__), '..'))
from $ModuleName import *

$($tests -join "`n")
"@
}

# ============================================================================
# 7. CONFIG TEST (Pester JSON/XML/YAML basic parsing)
# ============================================================================
function New-ConfigTest {
    param(
        [Parameter(Mandatory)] [string]$FileName,
        [Parameter(Mandatory)] [string]$SourceRelativePath
    )

    return @"
Describe '$FileName' {
    It 'Should be valid format' {
        `$path = Join-Path `$PSScriptRoot '$SourceRelativePath'
        if (`$path -match '\.json$') {
            { Get-Content `$path -Raw | ConvertFrom-Json } | Should -Not -Throw
        } elseif (`$path -match '\.xml$') {
            { [xml](Get-Content `$path -Raw) } | Should -Not -Throw
        } else {
            # yaml/yml: real structural sanity when a shared validator is
            # reachable from the project; existence-only otherwise.
            # An existence check validated nothing and every editor knew it -
            # a broken workflow passed here for months before it failed CI.
            `$probe = `$PSScriptRoot
            `$sanityModule = `$null
            for (`$i = 0; `$i -lt 4 -and -not `$sanityModule; `$i++) {
                `$probe = Split-Path -Parent `$probe
                if (-not `$probe) { break }
                `$candidates = @((Join-Path `$probe 'Modules/YamlSanity.psm1'))
                `$candidates += @(Get-ChildItem -LiteralPath `$probe -Directory -ErrorAction SilentlyContinue | ForEach-Object { Join-Path `$_.FullName 'Modules/YamlSanity.psm1' })
                foreach (`$candidate in `$candidates) {
                    if (Test-Path -LiteralPath `$candidate -PathType Leaf) { `$sanityModule = `$candidate; break }
                }
            }
            if (Test-Path `$sanityModule) {
                Import-Module `$sanityModule -Force -DisableNameChecking -ErrorAction SilentlyContinue
                `$fatal = @(
                    @(Find-TextSanityIssue -Path `$path -ErrorAction SilentlyContinue) +
                    @(Find-YamlSanityIssue -Path `$path -ErrorAction SilentlyContinue)
                ) | Where-Object { `$_.Severity -eq 'Error' }
                if (`$fatal.Count -gt 0) {
                    `$fatal | ForEach-Object { Write-Host ('   yaml sanity [{0}]{1}: {2}' -f `$_.Code, `$_.Line, `$_.Message) }
                }
                `$fatal | Should -Be @( ) -Because 'YAML must be parseable: duplicate keys, tab indentation and NUL bytes make GitHub reject the file'
            } else {
                # Validators unavailable (the project lives away from _Sync):
                # keep the old lowest bar rather than fail on absence.
                (Test-Path `$path) | Should -BeTrue
            }
        }
    }
}
"@
}

# ============================================================================
# 8. DISPATCH
# ============================================================================
function Get-TestFileName {
    param([Parameter(Mandatory)] [string]$SourcePath)
    $ext = [System.IO.Path]::GetExtension($SourcePath).ToLower()
    $baseName = [System.IO.Path]::GetFileNameWithoutExtension($SourcePath)
    switch ($ext) {
        '.ps1'  { return "$baseName.Tests.ps1" }
        '.psm1' { return "$baseName.Tests.ps1" }
        '.cs'   { return "$baseName.Tests.cs" }
        '.ts'   { return "$baseName.test.ts" }
        '.js'   { return "$baseName.test.js" }
        '.py'   { return "test_$baseName.py" }
        default { return "$baseName.Tests.ps1" }
    }
}

function New-TestFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] $FileInfo,
        [Parameter(Mandatory)] [string]$TestOutputDir,
        [Parameter(Mandatory)] [string]$ProjectRoot,
        [switch]$SkipExisting,
        [switch]$PreserveStructure
    )

    $fullPath = $FileInfo.FullName
    $ext      = [System.IO.Path]::GetExtension($fullPath).ToLower()
    $baseName = [System.IO.Path]::GetFileNameWithoutExtension($fullPath)

    $testFileName = Get-TestFileName -SourcePath $fullPath
    $targetDir = $TestOutputDir

    if ($PreserveStructure) {
        $rel = Get-RelativePath -BasePath $ProjectRoot -TargetPath $fullPath
        $relDir = Split-Path $rel -Parent
        if ($relDir) { $targetDir = Join-Path $TestOutputDir $relDir }
    }

    if (-not (Test-Path $targetDir)) { New-Item -ItemType Directory -Path $targetDir -Force | Out-Null }
    $testPath = Join-Path $targetDir $testFileName

    if ((Test-Path $testPath) -and $SkipExisting) { return 'Skipped' }

    $sourceRelFromTests = Get-RelativePath -BasePath $targetDir -TargetPath $fullPath

    try {
        $content = $null
        if ($ext -in $PowerShellExtensions) {
            $content = New-PowerShellTest -SourceFilePath $fullPath -ProjectRoot $ProjectRoot -SourceRelativePathFromTestsDir $sourceRelFromTests
        } else {
            switch ($ext) {
                '.cs' {
                    $analysis = Get-CSharpAnalysis -FilePath $fullPath
                    $content = if ($analysis) { New-CSharpTest -Analysis $analysis } else { "// No analysis available for C#." }
                }
                { $_ -in '.ts', '.js' } {
                    $analysis = Get-TypeScriptAnalysis -FilePath $fullPath
                    $importPath = "./$($sourceRelFromTests -replace '\\','/')"
                    $content = if ($analysis) { New-TypeScriptTest -Analysis $analysis -ImportPath $importPath } else { "// No analysis available for TypeScript/JavaScript." }
                }
                '.py' {
                    $analysis = Get-PythonAnalysis -FilePath $fullPath
                    $content = if ($analysis) { New-PythonTest -Analysis $analysis -ModuleName $baseName } else { "# No analysis available for Python." }
                }
                { $_ -in $ConfigExtensions } {
                    $content = New-ConfigTest -FileName $baseName -SourceRelativePath $sourceRelFromTests
                }
                default {
                    $content = "# Test skeleton for $baseName$ext"
                }
            }
        }

        $utf8NoBom = [System.Text.UTF8Encoding]::new($false)
        [System.IO.File]::WriteAllText($testPath, $content, $utf8NoBom)
        return 'Processed'
    } catch {
        Write-Warning "Failed: $fullPath`n$($_.Exception.Message)"
        return 'Skipped'
    }
}

# ============================================================================
# 9. MAIN
# ============================================================================
$normalizedInput = $InputPath -replace '\\', '/'

$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
$testsDir  = Split-Path $scriptDir -Parent
if (-not $testsDir) {
    Write-Error "Cannot determine _Tests directory from script location: $scriptDir"
    exit 1
}

$testOutputDir = if ($OutputPath) { $OutputPath }
elseif ($env:TESTS_ROOT) { $env:TESTS_ROOT }
else { Join-Path $testsDir "Tests" }

if (-not (Test-Path $testOutputDir)) {
    New-Item -Path $testOutputDir -ItemType Directory -Force | Out-Null
}

$projectRoot = Find-ProjectRoot -StartPath $testsDir
if (-not $projectRoot) {
    $projectRoot = Split-Path $testsDir -Parent
    if (-not $projectRoot) { $projectRoot = (Get-Location).Path }
    Write-Warning "Project root not found, using fallback: $projectRoot"
}

$allowedExtensions = @($PowerShellExtensions + $SourceCodeExtensions)
if ($IncludeConfig) { $allowedExtensions += $ConfigExtensions }

$inputFiles = Get-SourceFilesClean -Path $normalizedInput -AllowedExtensions $allowedExtensions

$processed = 0; $skipped = 0
Write-Host "`nMulti-Language Test Generation Started..." -ForegroundColor Magenta

if ($PSVersionTable.PSVersion.Major -ge 7) {
    $funcNames = @(
        'Test-IsBlacklisted','Get-RelativePath','Find-ProjectRoot','Get-SourceFilesClean',
        'Get-PSFunctionMetas','New-PSArgValue','New-PowerShellTest',
        'Get-CSharpAnalysis','New-CSharpTest',
        'Get-TypeScriptAnalysis','New-TypeScriptTest',
        'Get-PythonAnalysis','New-PythonTest',
        'New-ConfigTest','Get-TestFileName','New-TestFile'
    )
    $funcsCodeBuilder = [System.Text.StringBuilder]::new()
    foreach ($fn in $funcNames) {
        if (Test-Path "function:\$fn") {
            $def = (Get-Item "function:\$fn").ScriptBlock.ToString()
            [void]$funcsCodeBuilder.AppendLine("function $fn { $def }")
        }
    }
    $funcsCode = $funcsCodeBuilder.ToString()

    $cfg = @{
        KnownExternalCLIs         = $script:KnownExternalCLIs
        CommonCommandNames        = $script:CommonCommandNames
        HelpersDir                = $script:HelpersDir
        BlacklistPatterns         = $script:BlacklistPatterns
        BlacklistFoldersPattern   = $script:BlacklistFoldersPattern
        PowerShellExtensions      = $PowerShellExtensions
        ConfigExtensions          = $ConfigExtensions
    }

    $results = $inputFiles | ForEach-Object -Parallel {
        $script:KnownExternalCLIs       = $using:cfg.KnownExternalCLIs
        $script:CommonCommandNames      = $using:cfg.CommonCommandNames
        $script:HelpersDir              = $using:cfg.HelpersDir
        $script:BlacklistPatterns       = $using:cfg.BlacklistPatterns
        $script:BlacklistFoldersPattern = $using:cfg.BlacklistFoldersPattern

        $PowerShellExtensions = $using:cfg.PowerShellExtensions
        $ConfigExtensions     = $using:cfg.ConfigExtensions

        . ([scriptblock]::Create($using:funcsCode))
        New-TestFile -FileInfo $_ -TestOutputDir $using:testOutputDir -ProjectRoot $using:projectRoot -SkipExisting:$using:SkipExisting -PreserveStructure:$using:PreserveStructure
    } -ThrottleLimit 8

    $processed = ($results | Where-Object { $_ -eq 'Processed' }).Count
    $skipped   = ($results | Where-Object { $_ -eq 'Skipped' }).Count
} else {
    foreach ($f in $inputFiles) {
        $r = New-TestFile -FileInfo $f -TestOutputDir $testOutputDir -ProjectRoot $projectRoot -SkipExisting:$SkipExisting -PreserveStructure:$PreserveStructure
        if ($r -eq 'Processed') { $processed++ } else { $skipped++ }
    }
}

Write-Host "`n═══════════════════════════════════════════" -ForegroundColor Magenta
Write-Host "Processed : $processed file(s)" -ForegroundColor Green
Write-Host "Skipped   : $skipped file(s)" -ForegroundColor Yellow
Write-Host "Output    : $testOutputDir" -ForegroundColor Gray
Write-Host "═══════════════════════════════════════════`n" -ForegroundColor Magenta

