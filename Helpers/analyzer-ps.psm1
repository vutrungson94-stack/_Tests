
function Get-PSDeepScriptRequirements {
    param(
        [string]$FilePath,
        [string[]]$KnownExternalCLIs,
        [string[]]$CommonCommandNames
    )

Set-StrictMode -Version 1.0
    $requirements = @{
        GlobalVars       = @{}
        CalledFunctions  = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        ExternalCommands = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        UsesFileIO       = $false
        LocalFunctions   = @()
    }
    if (-not (Test-Path $FilePath)) { return $requirements }
    try {
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($FilePath, [ref]$null, [ref]$null)
    } catch { return $requirements }

    $localFuncsAst = $ast.FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $false)
    foreach ($f in $localFuncsAst) { $requirements.LocalFunctions += $f.Name }

    $members = $ast.FindAll({ $args[0] -is [System.Management.Automation.Language.MemberExpressionAst] }, $true)
    foreach ($m in $members) {
        $curr = $m; $chain = @()
        while ($curr -is [System.Management.Automation.Language.MemberExpressionAst]) {
            if ($curr.Property -is [System.Management.Automation.Language.StringConstantExpressionAst]) {
                $chain = @($curr.Property.Value) + $chain
            }
            $curr = $curr.Expression
        }
        if ($curr -is [System.Management.Automation.Language.VariableExpressionAst]) {
            $varName = $curr.VariablePath.UserPath
            if ($varName -match '^(global:|script:)' -or $varName -match '(?i)State$|Config$') {
                if (-not $requirements.GlobalVars.ContainsKey($varName)) {
                    $requirements.GlobalVars[$varName] = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                }
                if ($chain.Count -gt 0) { [void]$requirements.GlobalVars[$varName].Add($chain[0]) }
            }
        }
    }

    $allVars = $ast.FindAll({ $args[0] -is [System.Management.Automation.Language.VariableExpressionAst] }, $true)
    foreach ($v in $allVars) {
        $varName = $v.VariablePath.UserPath
        if ($varName -match '^(global:|script:)' -and $varName -notmatch '^(global:)?(Error|ConfirmPreference|VerbosePreference|DebugPreference|WarningPreference|InformationPreference|WhatIfPreference|MyInvocation|PSScriptRoot|PSCommandPath|ExecutionContext|PID|HOME|env:)') {
            if (-not $requirements.GlobalVars.ContainsKey($varName)) {
                $requirements.GlobalVars[$varName] = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
            }
        }
    }

    $commands = $ast.FindAll({ $args[0] -is [System.Management.Automation.Language.CommandAst] }, $true)
    foreach ($cmd in $commands) {
        if ($cmd.CommandElements[0] -is [System.Management.Automation.Language.StringConstantExpressionAst]) {
            $cmdName = $cmd.CommandElements[0].Value
            if ($cmdName -match '^\w+-\w+$' -and $cmdName -notin $CommonCommandNames -and $cmdName -notin $requirements.LocalFunctions) {
                [void]$requirements.CalledFunctions.Add($cmdName)
            }
        }
    }

    $funcText = $ast.Extent.Text
    foreach ($ext in $KnownExternalCLIs) {
        if ($funcText -match "(&\s+`$$ext\b)|(&\s+$ext\b)|(\|\s+$ext\b)|(^$ext\s+)|(\s+$ext\s+-)") {
            [void]$requirements.ExternalCommands.Add($ext)
        }
    }
    $requirements.UsesFileIO = $funcText -match '(Join-Path|Test-Path|Get-Content|Set-Content|Get-ChildItem|New-Item|Remove-Item)'
    return $requirements
}

function Get-PSFunctions {
    param(
        [string]$FilePath,
        [string[]]$KnownExternalCLIs,
        [string[]]$CommonCommandNames
    )
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($FilePath, [ref]$null, [ref]$null)
    $functions = $ast.FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $false)
    $result = @()
    foreach ($funcAst in $functions) {
        if ($funcAst.Name -match '^\w+-\w+\.\w+$') { continue }
        $params = @()
        if ($funcAst.Body.ParamBlock.Parameters) {
            foreach ($p in $funcAst.Body.ParamBlock.Parameters) {
                $paramName = $p.Name.VariablePath.UserPath
                $paramType = if ($p.Attributes.TypeName) { $p.Attributes.TypeName.FullName } else { "string" }
                $isMandatory = $null -ne ($p.Attributes | Where-Object { $_.TypeName.Name -eq "Parameter" -and $_.NamedArguments.ArgumentName -eq "Mandatory" })
                $validSetValues = @()
                $validateSetAttr = $p.Attributes | Where-Object { $_.TypeName.Name -eq "ValidateSet" }
                if ($validateSetAttr -and $validateSetAttr.PositionalArguments) {
                    foreach ($arg in $validateSetAttr.PositionalArguments) {
                        if ($arg -is [System.Management.Automation.Language.StringConstantExpressionAst]) { $validSetValues += $arg.Value }
                    }
                }
                $params += @{ Name = $paramName; Type = $paramType; Mandatory = $isMandatory; ValidateSet = $validSetValues }
            }
        }
        $funcText = $funcAst.Extent.Text
        $externalCommands = @()
        foreach ($cmd in $KnownExternalCLIs) {
            if ($funcText -match "(&\s+`$$cmd\b)|(&\s+$cmd\b)|(\|\s+$cmd\b)|(^$cmd\s+)|(\s+$cmd\s+-)") { $externalCommands += $cmd }
        }
        $usesFileIO = $funcText -match '(Join-Path|Test-Path|Get-Content|Set-Content|Get-ChildItem|New-Item|Remove-Item)'
        $hasReturn  = $funcAst.Body.FindAll({ $args[0] -is [System.Management.Automation.Language.ReturnStatementAst] }, $true).Count -gt 0
        $calledFunctions = @()
        $commandAsts = $funcAst.FindAll({ $args[0] -is [System.Management.Automation.Language.CommandAst] }, $true)
        foreach ($cmdAst in $commandAsts) {
            if ($cmdAst.CommandElements[0] -is [System.Management.Automation.Language.StringConstantExpressionAst]) {
                $cmdName = $cmdAst.CommandElements[0].Value
                if ($cmdName -match '^\w+-\w+$' -and $cmdName -notin $KnownExternalCLIs -and $cmdName -notin $CommonCommandNames) {
                    $calledFunctions += $cmdName
                }
            }
        }
        $result += @{ Name = $funcAst.Name; Parameters = $params; ExternalCommands = $externalCommands | Sort-Object -Unique; UsesFileIO = $usesFileIO; HasReturn = $hasReturn; CalledFunctions = $calledFunctions | Sort-Object -Unique; Ast = $funcAst }
    }
    return $result
}

function Resolve-PSProjectDependencies {
    param(
        [string]$ProjectRoot,
        [System.Collections.Generic.HashSet[string]]$CalledFuncs,
        [string]$SourceFilePath,
        [scriptblock]$IsBlacklisted
    )
    $candidateRelPaths = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    if (-not $ProjectRoot -or -not (Test-Path $ProjectRoot)) { return "" }

    $projectFiles = Get-ChildItem -Path $ProjectRoot -Recurse -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Extension -in '.ps1', '.psm1' -and -not (& $IsBlacklisted $_.FullName) }

    foreach ($file in $projectFiles) {
        $content = Get-Content -Path $file.FullName -Raw -ErrorAction SilentlyContinue
        if ([string]::IsNullOrEmpty($content)) { continue }
        $shouldInclude = $false
        foreach ($func in $CalledFuncs) {
            if ($content -match "(?i)function\s+$([regex]::Escape($func))\b") { $shouldInclude = $true; break }
        }
        if ($shouldInclude) {
            $relPath = [System.IO.Path]::GetRelativePath($ProjectRoot, $file.FullName)
            [void]$candidateRelPaths.Add($relPath)
        }
    }

    $sourceTopSegment = $null
    if ($SourceFilePath -and (Test-Path $SourceFilePath)) {
        $sourceRel = [System.IO.Path]::GetRelativePath($ProjectRoot, $SourceFilePath)
        $sourceTopSegment = (($sourceRel -replace '/', '\') -split '\\')[0]
    }

    $bestByLeaf = @{}
    foreach ($relPath in $candidateRelPaths) {
        $leaf = Split-Path $relPath -Leaf
        if (-not $bestByLeaf.ContainsKey($leaf)) { $bestByLeaf[$leaf] = $relPath; continue }
        $current = $bestByLeaf[$leaf]
        $newNorm = $relPath -replace '/', '\'
        $oldNorm = $current -replace '/', '\'
        $newTop = ($newNorm -split '\\')[0]
        $oldTop = ($oldNorm -split '\\')[0]
        $newScore = 0; $oldScore = 0
        if ($sourceTopSegment) {
            if ($newTop -eq $sourceTopSegment) { $newScore += 3 }
            if ($oldTop -eq $sourceTopSegment) { $oldScore += 3 }
        }
        $newDepth = ($newNorm -split '\\').Count
        $oldDepth = ($oldNorm -split '\\').Count
        if ($newDepth -lt $oldDepth) { $newScore += 1 } elseif ($oldDepth -lt $newDepth) { $oldScore += 1 }
        if ($newScore -gt $oldScore) { $bestByLeaf[$leaf] = $relPath }
    }

    $imports = @()
    foreach ($relPath in ($bestByLeaf.Values | Sort-Object)) {
        $ext = [System.IO.Path]::GetExtension($relPath).ToLower()
        if ($ext -eq '.psm1') {
            $imports += "    if (Test-Path (Join-Path `$global:ScriptRoot `"$relPath`")) { Import-Module (Join-Path `$global:ScriptRoot `"$relPath`") -Force -Global }"
        } else {
            $imports += "    if (Test-Path (Join-Path `$global:ScriptRoot `"$relPath`")) { . (Join-Path `$global:ScriptRoot `"$relPath`") }"
        }
    }
    if ($imports.Count -gt 0) { return "# ── AUTO IMPORTED DEPENDENCIES ──`n" + ($imports -join "`n") }
    return "    # No external dependencies found."
}

Export-ModuleMember -Function @('Get-PSDeepScriptRequirements', 'Get-PSFunctions', 'Resolve-PSProjectDependencies')
