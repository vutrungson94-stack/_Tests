# DotnetLocator.psm1 - find a .NET SDK installation even when PATH points at a runtime-only host.
#
# A common Windows layout has `C:\Program Files\dotnet\dotnet.exe` (runtime
# only) on PATH while the actual SDK lives in `%USERPROFILE%\.dotnet`. The old
# probe asked `dotnet --list-sdks`, got an empty list, and reported "no .NET
# SDK" even though the machine could build C#. This module owns the lookup so
# the test runner, Roslyn hygiene and source validation agree on one answer.
Set-StrictMode -Version 1.0

function Get-DotnetSdkInstallation {
    <#
    .SYNOPSIS
        Return every dotnet root that actually contains an SDK folder.
    .DESCRIPTION
        Roots searched: the directory of the `dotnet` on PATH, DOTNET_ROOT,
        `%USERPROFILE%\.dotnet` / `$HOME/.dotnet`, and any caller-supplied
        roots. A root without `sdk/` is ignored; it cannot build anything.
    #>
    [CmdletBinding()]
    param([string[]]$AdditionalRoots = @())

    $roots = @()
    $pathDotnet = Get-Command dotnet -ErrorAction SilentlyContinue
    if ($pathDotnet) { $roots += (Split-Path -Parent $pathDotnet.Source) }
    if ($env:DOTNET_ROOT) { $roots += $env:DOTNET_ROOT }
    $homeDir = ''
    if ($env:USERPROFILE) { $homeDir = $env:USERPROFILE }
    elseif ($env:HOME) { $homeDir = $env:HOME }
    if ($homeDir) { $roots += (Join-Path $homeDir '.dotnet') }
    if ($AdditionalRoots) { $roots += $AdditionalRoots }

    $roots = @($roots | Where-Object { $_ } | Select-Object -Unique)
    $installations = @()
    foreach ($root in $roots) {
        if (-not (Test-Path -LiteralPath $root -PathType Container)) { continue }
        $sdkDir = Join-Path $root 'sdk'
        if (-not (Test-Path -LiteralPath $sdkDir -PathType Container)) { continue }

        $exe = Join-Path $root 'dotnet.exe'
        if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) {
            $exe = Join-Path $root 'dotnet'
        }
        if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) {
            # A distro package may symlink /usr/bin/dotnet to /usr/share/dotnet.
            if ($pathDotnet -and (Split-Path -Parent $pathDotnet.Source) -eq $root) { $exe = $pathDotnet.Source }
        }
        if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) { continue }

        $versions = @(Get-ChildItem -LiteralPath $sdkDir -Directory -ErrorAction SilentlyContinue |
            Sort-Object Name -Descending | Select-Object -ExpandProperty Name)
        if ($versions.Count -eq 0) { continue }

        $reported = ''
        try { $reported = (& $exe --version 2>$null | Out-String).Trim() } catch { }
        $version = if ($reported -and ($versions -contains $reported)) { $reported } else { $versions[0] }
        $installations += [PSCustomObject]@{
            Exe     = $exe
            SdkDir  = $sdkDir
            Version = $version
            Root    = $root
        }
    }

    return @($installations | Sort-Object { [version]$_.Version } -Descending)
}

Export-ModuleMember -Function @('Get-DotnetSdkInstallation')
