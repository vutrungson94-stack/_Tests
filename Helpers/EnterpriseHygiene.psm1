# EnterpriseHygiene.psm1 - Enterprise Level 5 hygiene metrics for a TARGET project.
#
# The harness already measures its own PowerShell streams (ProcessMetrics.psm1:
# orphanModules / duplicateFunctions / hardcodedPaths). This module applies the
# SAME three questions - hardcode, orphan, duplication - to a C# / .NET target
# such as LamToanLop1, using the Roslyn compiler that ships inside the .NET SDK
# (no NuGet restore, no text-regex guesses that flag lambdas and calls as
# declarations).
#
# Classes measured (all ratcheted against a committed baseline):
#   duplicateMethods      - same name + parameter-type signature defined in more
#                           than one containing type.
#   orphanPrivateMethods  - private methods whose name is referenced nowhere
#                           else in the project (XAML wired handlers count as
#                           referenced because their names appear in .xaml text).
#   hardcodedLiterals     - string literals holding machine-specific locations
#                           (drive-letter paths, loopback / IP-literal URLs).
#   duplicateMethodBodies - two methods in different types with the same
#                           normalized token body (>= 20 tokens).
Set-StrictMode -Version 1.0

$script:EnterpriseRoslynLoaded = $false
$script:EnterpriseRoslynError = ''

function Import-EnterpriseRoslyn {
    <#
    .SYNOPSIS
        Load the Roslyn assemblies from the .NET SDK that dotnet itself uses.
    .DESCRIPTION
        The SDK folder is resolved from the dotnet executable on PATH, preferring
        the version `dotnet --version` reports (global.json pins it). Returns
        $true when both assemblies are loaded; on failure the reason is kept in
        $script:EnterpriseRoslynError so the gate can SKIP with a message instead
        of hard-failing a host that has no .NET SDK.
    #>
    if ($script:EnterpriseRoslynLoaded) { return $true }

    try {
        $dotnetCmd = Get-Command dotnet -ErrorAction Stop
    } catch {
        $script:EnterpriseRoslynError = 'dotnet not found on PATH'
        return $false
    }

    $dotnetRoot = Split-Path -Parent $dotnetCmd.Source
    $sdkDir = Join-Path $dotnetRoot 'sdk'
    if (-not (Test-Path -LiteralPath $sdkDir -PathType Container)) {
        $script:EnterpriseRoslynError = "no SDK folder under $dotnetRoot"
        return $false
    }

    $version = ''
    try { $version = (& $dotnetCmd.Source --version 2>$null | Out-String).Trim() } catch { $version = '' }
    $candidateDirs = @()
    if ($version -and (Test-Path -LiteralPath (Join-Path $sdkDir $version) -PathType Container)) {
        $candidateDirs += (Join-Path $sdkDir $version)
    }
    $candidateDirs += @(Get-ChildItem -LiteralPath $sdkDir -Directory -ErrorAction SilentlyContinue |
        Sort-Object Name -Descending | Select-Object -ExpandProperty FullName)

    foreach ($dir in $candidateDirs) {
        $bincore = Join-Path $dir 'Roslyn\bincore'
        if (-not (Test-Path -LiteralPath $bincore -PathType Container)) { continue }
        $coreDll = Join-Path $bincore 'Microsoft.CodeAnalysis.dll'
        $csDll = Join-Path $bincore 'Microsoft.CodeAnalysis.CSharp.dll'
        if (-not (Test-Path -LiteralPath $coreDll -PathType Leaf)) { continue }
        if (-not (Test-Path -LiteralPath $csDll -PathType Leaf)) { continue }
        try {
            Add-Type -Path $coreDll -ErrorAction Stop
            Add-Type -Path $csDll -ErrorAction Stop
            $script:EnterpriseRoslynLoaded = $true
            return $true
        } catch {
            $script:EnterpriseRoslynError = "load failed: $($_.Exception.Message)"
        }
    }
    if (-not $script:EnterpriseRoslynError) { $script:EnterpriseRoslynError = 'no Roslyn bincore found in any SDK' }
    return $false
}

function Get-EnterpriseProjectLanguage {
    <#
    .SYNOPSIS
        Detect whether a target project is C#-based (.csproj/.sln with .cs sources).
    #>
    param([Parameter(Mandatory)][string]$ProjectRoot)

    # Top-level-only detection misses multi-project solutions where the .csproj
    # lives in sub-folders (BAOS\BCTC, BAOS\CheckExcel, src\TrueCapacityTester).
    # Scan recursively, excluding build/vendor output; the harness must either
    # measure or say why it cannot - never silently skip.
    $excludeRe = '(^|[\\/])(node_modules|\.git|bin|obj|deps|third-party|vendor|packages|dist|publish-output|build-output|\.vs|\.idea|\.vscode|\.gbuildbot|\.gbuildcache|build-reports|build-output)([\\/]|$)'
    $hasProject = @(Get-ChildItem -LiteralPath $ProjectRoot -Recurse -Depth 5 -File `
        -Include *.csproj, *.sln, *.slnx -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -notmatch $excludeRe }).Count -gt 0
    if (-not $hasProject) { return '' }
    $hasCs = @(Get-ChildItem -LiteralPath $ProjectRoot -Recurse -File -Filter *.cs -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -notmatch $excludeRe }).Count -gt 0
    if (-not $hasCs) { return '' }
    return 'csharp'
}

function Get-EnterpriseSourceFiles {
    param([Parameter(Mandatory)][string]$ProjectRoot)
    $exclude = '\\(bin|obj|\.git|publish-output|release|build-reports|logs|node_modules)\\'
    $files = @(Get-ChildItem -LiteralPath $ProjectRoot -Recurse -File -Filter *.cs -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -notmatch $exclude -and $_.Name -notmatch '\.(Designer|designer|g|g\.i)\.cs$' })
    return $files
}

function Get-EnterpriseCSharpMetrics {
    <#
    .SYNOPSIS
        Measure the four hygiene classes of a C# project on the CURRENT tree.
    .OUTPUTS
        PSCustomObject with Classes[] (Class, Adopted, Total, Adoption, Offenders,
        Metric, Description), ClassCount, ClassesAtParity, MeanAdoption.
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param([Parameter(Mandatory)][string]$ProjectRoot)

    if (-not (Import-EnterpriseRoslyn)) {
        throw "Roslyn unavailable: $script:EnterpriseRoslynError"
    }

    $files = @(Get-EnterpriseSourceFiles -ProjectRoot $ProjectRoot)
    if ($files.Count -eq 0) { return $null }

    $classes = [System.Collections.Generic.List[object]]::new()

    # ---- parse everything once -------------------------------------------------
    $parsed = [System.Collections.Generic.List[object]]::new()   # { File, Root, Text }
    foreach ($f in $files) {
        try {
            $text = [System.IO.File]::ReadAllText($f.FullName)
            $tree = [Microsoft.CodeAnalysis.CSharp.CSharpSyntaxTree]::ParseText($text)
            $parsed.Add([PSCustomObject]@{ File = $f; Root = $tree.GetRoot(); Text = $text })
        } catch { continue }
    }

    # ---- reference set: identifiers + XAML words --------------------------------
    # Conservative ON PURPOSE: any mention of a name anywhere (call, member
    # access, string, XAML attribute) counts as a reference. False "orphan"
    # reports are worse than missed ones, because a wrong orphan cleanup deletes
    # live event handlers.
    $refNames = @{}
    foreach ($p in $parsed) {
        $idents = [System.Linq.Enumerable]::OfType[Microsoft.CodeAnalysis.CSharp.Syntax.IdentifierNameSyntax]($p.Root.DescendantNodes())
        foreach ($id in $idents) { $refNames[$id.Identifier.ValueText] = $true }
    }
    $xamlFiles = @(Get-ChildItem -LiteralPath $ProjectRoot -Recurse -File -Filter *.xaml -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -notmatch '\\(bin|obj|\.git|publish-output|release)\\' })
    foreach ($xf in $xamlFiles) {
        try { $xt = [System.IO.File]::ReadAllText($xf.FullName) } catch { continue }
        foreach ($m in [regex]::Matches($xt, '\b[A-Za-z_][A-Za-z0-9_]*\b')) { $refNames[$m.Value] = $true }
    }

    # ---- methods ---------------------------------------------------------------
    $methods = [System.Collections.Generic.List[object]]::new()
    foreach ($p in $parsed) {
        $ms = [System.Linq.Enumerable]::OfType[Microsoft.CodeAnalysis.CSharp.Syntax.MethodDeclarationSyntax]($p.Root.DescendantNodes())
        foreach ($m in $ms) {
            $containingType = ''
            $ancestor = $m.Parent
            while ($null -ne $ancestor) {
                if ($ancestor -is [Microsoft.CodeAnalysis.CSharp.Syntax.TypeDeclarationSyntax]) {
                    $containingType = $ancestor.Identifier.ValueText
                    break
                }
                $ancestor = $ancestor.Parent
            }
            $paramTypes = @()
            foreach ($prm in $m.ParameterList.Parameters) {
                $pt = if ($null -ne $prm.Type) { $prm.Type.ToString() } else { 'object' }
                $paramTypes += ($pt -replace '\s+', '')
            }
            $mods = @($m.Modifiers | ForEach-Object { $_.ToString() })
            $isInterfaceMember = $ancestor -is [Microsoft.CodeAnalysis.CSharp.Syntax.InterfaceDeclarationSyntax]
            $methods.Add([PSCustomObject]@{
                Name = $m.Identifier.ValueText
                Signature = $m.Identifier.ValueText + '(' + ($paramTypes -join ',') + ')'
                ContainingType = $containingType
                File = $p.File.FullName.Substring($ProjectRoot.Length).TrimStart('\')
                IsPrivate = ($mods -contains 'private')
                IsOverride = ($mods -contains 'override')
                IsPublic = ($mods -contains 'public')
                IsStatic = ($mods -contains 'static')
                IsInterfaceMember = $isInterfaceMember
                Body = $m.Body
                TokenCount = -1
                BodyKey = ''
            })
        }
    }

    # Token-normalized body key: identical token sequence => copy-paste body.
    foreach ($mo in $methods) {
        if ($null -eq $mo.Body) {
            $mo.TokenCount = 0
            continue
        }
        $toks = @()
        foreach ($tok in $mo.Body.DescendantTokens()) {
            $t = $tok.ToString()
            if ([string]::IsNullOrWhiteSpace($t)) { continue }
            $toks += $t
        }
        $mo.TokenCount = $toks.Count
        $mo.BodyKey = ($toks -join '|')
    }

    # ---- class 1: duplicateMethods --------------------------------------------
    # A signature declared in an interface is a CONTRACT, and its implementations
    # are not duplication; an override-only group (lifecycle hooks like
    # OnAppearing, per-platform CreateMauiApp) is a framework contract, not a
    # copy-paste. Both shapes are excluded so the metric only reports signatures
    # genuinely re-implemented in more than one place.
    $sigGroups = @{}
    foreach ($mo in $methods) {
        if (-not $sigGroups.ContainsKey($mo.Signature)) { $sigGroups[$mo.Signature] = [System.Collections.Generic.List[object]]::new() }
        $sigGroups[$mo.Signature].Add($mo)
    }
    $dupOffenders = @()
    foreach ($kv in $sigGroups.GetEnumerator()) {
        $members = $kv.Value
        $types = @($members | ForEach-Object { $_.ContainingType } | Where-Object { $_ } | Select-Object -Unique)
        if ($types.Count -le 1) { continue }
        if (@($members | Where-Object { $_.IsInterfaceMember }).Count -gt 0) { continue }
        if (@($members | Where-Object { -not $_.IsOverride }).Count -eq 0) { continue }
        # Only count a group as duplication when at least two members are real,
        # non-contract implementations (a static factory + per-platform overrides
        # of one scaffolding method is one contract, not five copies).
        if (@($members | Where-Object { -not $_.IsInterfaceMember -and -not $_.IsOverride -and -not $_.IsStatic }).Count -lt 2) { continue }
        $where = @($members | ForEach-Object { $_.ContainingType + '.' + $_.Name + ' (' + $_.File + ')' } | Select-Object -Unique)
        $dupOffenders += ($kv.Key + ' => ' + ($where -join ' | '))
    }
    $totalSig = $sigGroups.Count
    $adoptedSig = $totalSig - $dupOffenders.Count
    [void]$classes.Add([PSCustomObject]@{
        Class = 'duplicateMethods'; Adopted = $adoptedSig; Total = $totalSig
        Adoption = ($(if ($totalSig -gt 0) { $adoptedSig / $totalSig } else { 1.0 }))
        Offenders = $dupOffenders
        Metric = 'signatures shared by more than one containing type'; Description = 'No duplicated method signatures across types'
    })

    # ---- class 2: orphanPrivateMethods ----------------------------------------
    $privates = @($methods | Where-Object { $_.IsPrivate -and -not $_.IsOverride })
    $orphans = @()
    foreach ($pv in $privates) {
        if ($refNames.ContainsKey($pv.Name)) { continue }
        $orphans += ($pv.ContainingType + '.' + $pv.Name + ' (' + $pv.File + ')')
    }
    $privTotal = if ($privates.Count -gt 0) { $privates.Count } else { 1 }
    [void]$classes.Add([PSCustomObject]@{
        Class = 'orphanPrivateMethods'; Adopted = ($privates.Count - $orphans.Count); Total = $privates.Count
        Adoption = (($privates.Count - $orphans.Count) / $privTotal)
        Offenders = $orphans
        Metric = 'private methods referenced nowhere else (XAML mentions count)'; Description = 'No unreferenced private methods'
    })

    # ---- class 3: hardcodedLiterals -------------------------------------------
    $hardFiles = [System.Collections.Generic.List[string]]::new()
    $hardDetails = [System.Collections.Generic.List[string]]::new()
    $hardRe = [regex]'"[^"]*(\b[A-Za-z]:\\|localhost|127\.0\.0\.1|\b\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}\b)[^"]*"'
    foreach ($p in $parsed) {
        $hits = @()
        foreach ($lit in [System.Linq.Enumerable]::OfType[Microsoft.CodeAnalysis.CSharp.Syntax.LiteralExpressionSyntax]($p.Root.DescendantNodes())) {
            # IsKind/Kind are C# extension methods; compare the instance RawKind instead.
            if ($lit.RawKind -ne [int][Microsoft.CodeAnalysis.CSharp.SyntaxKind]::StringLiteralExpression) { continue }
            $val = $lit.Token.ValueText
            if ($val -and $hardRe.IsMatch($val)) { $hits += $val }
        }
        if ($hits.Count -gt 0) {
            $hardFiles.Add($p.File.FullName.Substring($ProjectRoot.Length).TrimStart('\'))
            foreach ($h in ($hits | Select-Object -Unique)) { $hardDetails.Add(($p.File.Name + ': ' + $h)) }
        }
    }
    $fileTotal = if ($files.Count -gt 0) { $files.Count } else { 1 }
    [void]$classes.Add([PSCustomObject]@{
        Class = 'hardcodedLiterals'; Adopted = ($files.Count - $hardFiles.Count); Total = $files.Count
        Adoption = (($files.Count - $hardFiles.Count) / $fileTotal)
        Offenders = $hardDetails
        Metric = 'files with machine-specific string literals (drive paths, loopback/IP URLs)'; Description = 'No machine-specific literals'
    })

    # ---- class 4: duplicateMethodBodies ---------------------------------------
    $bodyGroups = @{}
    foreach ($mo in $methods) {
        if ($mo.TokenCount -lt 20) { continue }
        if (-not $bodyGroups.ContainsKey($mo.BodyKey)) { $bodyGroups[$mo.BodyKey] = [System.Collections.Generic.List[object]]::new() }
        $bodyGroups[$mo.BodyKey].Add($mo)
    }
    $dupBodies = @()
    foreach ($kv in $bodyGroups.GetEnumerator()) {
        $types = @($kv.Value | ForEach-Object { $_.ContainingType } | Select-Object -Unique)
        if ($types.Count -le 1) { continue }
        $names = @($kv.Value | ForEach-Object { $_.ContainingType + '.' + $_.Name } | Select-Object -Unique)
        $dupBodies += ($names -join ' == ')
    }
    $longBodyTotal = 0
    foreach ($kv in $bodyGroups.GetEnumerator()) { $longBodyTotal += $kv.Value.Count }
    $adoptedBodies = $longBodyTotal - (@($dupBodies).Count * 2)
    if ($adoptedBodies -lt 0) { $adoptedBodies = 0 }
    $bodyDen = if ($longBodyTotal -gt 0) { $longBodyTotal } else { 1 }
    [void]$classes.Add([PSCustomObject]@{
        Class = 'duplicateMethodBodies'; Adopted = $adoptedBodies; Total = $longBodyTotal
        Adoption = ($adoptedBodies / $bodyDen)
        Offenders = $dupBodies
        Metric = 'identical normalized bodies shared across different types (>= 20 tokens)'; Description = 'No copy-pasted method bodies'
    })

    $parity = @($classes | Where-Object { $_.Adoption -ge 1.0 }).Count
    return [PSCustomObject]@{
        ProjectRoot = $ProjectRoot
        Language = 'csharp'
        FileCount = $files.Count
        ClassCount = $classes.Count
        ClassesAtParity = $parity
        MeanAdoption = (($classes | Measure-Object -Property Adoption -Average).Average)
        Classes = $classes
    }
}

function New-EnterpriseBaseline {
    <#
    .SYNOPSIS
        Measure a C# target and write its ratchet baseline (raise-only data).
    .DESCRIPTION
        The baseline stores floors rounded DOWN and the current offender count as
        a ceiling, keyed by the project FOLDER NAME only - no machine path is
        ever written into the committed JSON.
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [string]$BaselineRoot = ''
    )
    if (-not $BaselineRoot) {
        $BaselineRoot = Join-Path (Split-Path -Parent $PSScriptRoot) 'Tests\enterprise-baselines'
    }
    $metrics = Get-EnterpriseCSharpMetrics -ProjectRoot $ProjectRoot
    if ($null -eq $metrics) { throw "no C# sources found under $ProjectRoot" }

    $classes = [ordered]@{}
    foreach ($c in $metrics.Classes) {
        $floor = [math]::Floor([double]$c.Adoption * 10000) / 10000
        if ($floor -lt 0) { $floor = 0.0 }
        $classes[$c.Class] = [ordered]@{
            minAdoption  = $floor
            maxOffenders = @($c.Offenders).Count
        }
    }
    $doc = [ordered]@{
        description    = 'Measured C# hygiene envelope (hardcode / orphan / duplication) for the project. Ratchet: raise floors only as findings shrink.'
        generatedAtUtc = (Get-Date).ToUniversalTime().ToString('o')
        project        = (Split-Path $ProjectRoot -Leaf)
        language       = $metrics.Language
        fileCount      = $metrics.FileCount
        classes        = $classes
    }
    $key = Split-Path $ProjectRoot -Leaf
    $out = Join-Path $BaselineRoot ($key + '.json')
    New-Item -ItemType Directory -Path $BaselineRoot -Force | Out-Null
    $json = $doc | ConvertTo-Json -Depth 6
    [System.IO.File]::WriteAllText($out, $json, (New-Object System.Text.UTF8Encoding($false)))
    return [PSCustomObject]@{ Path = $out; Metrics = $metrics }
}

function Invoke-EnterpriseProjectGate {
    <#
    .SYNOPSIS
        Run the enterprise hygiene ratchet for a target project.
    .DESCRIPTION
        Returns an object with Pass/Skipped/Reason and prints the evidence table.
        A project with no supported language, or no .NET SDK for a C# project, is
        SKIPPED with a message (never a false red). A missing committed baseline is
        a FAILURE: the envelope has to be measured before it can be enforced.
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [string]$BaselineRoot = ''
    )

    if (-not (Test-Path -LiteralPath $ProjectRoot -PathType Container)) {
        return [PSCustomObject]@{ Pass = $false; Skipped = $false; Reason = "project root not found: $ProjectRoot"; Metrics = $null }
    }

    $language = Get-EnterpriseProjectLanguage -ProjectRoot $ProjectRoot
    if (-not $language) {
        return [PSCustomObject]@{ Pass = $true; Skipped = $true; Reason = 'no C# project detected (skipped)'; Metrics = $null }
    }
    if ($language -ne 'csharp') {
        return [PSCustomObject]@{ Pass = $true; Skipped = $true; Reason = "language '$language' not measured yet (skipped)"; Metrics = $null }
    }
    if (-not (Import-EnterpriseRoslyn)) {
        return [PSCustomObject]@{ Pass = $true; Skipped = $true; Reason = "SKIP: Roslyn unavailable ($script:EnterpriseRoslynError)"; Metrics = $null }
    }

    if (-not $BaselineRoot) {
        $BaselineRoot = Join-Path (Split-Path -Parent $PSScriptRoot) 'Tests\enterprise-baselines'
    }
    $key = Split-Path $ProjectRoot -Leaf
    $baselinePath = Join-Path $BaselineRoot ($key + '.json')

    try {
        $metrics = Get-EnterpriseCSharpMetrics -ProjectRoot $ProjectRoot
    } catch {
        return [PSCustomObject]@{ Pass = $false; Skipped = $false; Reason = "measurement failed: $($_.Exception.Message)"; Metrics = $null }
    }
    if ($null -eq $metrics) {
        return [PSCustomObject]@{ Pass = $true; Skipped = $true; Reason = 'no C# sources found'; Metrics = $null }
    }

    if (-not (Test-Path -LiteralPath $baselinePath -PathType Leaf)) {
        return [PSCustomObject]@{ Pass = $false; Skipped = $false; Reason = "no committed baseline: $baselinePath"; Metrics = $metrics }
    }
    $baseline = Get-Content -LiteralPath $baselinePath -Raw -Encoding UTF8 | ConvertFrom-Json

    $violations = [System.Collections.Generic.List[string]]::new()
    Write-Host "  [enterprise] $key ($($metrics.FileCount) .cs files, language=$($metrics.Language))"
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
        Reason = ($(if ($violations.Count -gt 0) { 'ratchet violation' } else { 'within measured envelope' }))
        Metrics = $metrics
    }
}

Export-ModuleMember -Function @(
    'Get-EnterpriseProjectLanguage',
    'Get-EnterpriseCSharpMetrics',
    'New-EnterpriseBaseline',
    'Invoke-EnterpriseProjectGate'
)
