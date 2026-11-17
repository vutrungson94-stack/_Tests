# ChangeDetector.psm1 - select projects that have working-tree or branch changes.
#
# The workspace is a collection of repositories, not one repository, so change
# detection runs `git -C <project>` per candidate. A non-git folder has no
# reliable history and is reported as not changed; -Changed never pretends a
# folder changed. The default signal is the working tree (status --porcelain);
# -BaseRef additionally checks <base>...HEAD.
Set-StrictMode -Version 1.0

function Test-ProjectChanged {
    <#
    .SYNOPSIS
        Return true when the project's git worktree or branch has changes.
    #>
    param(
        [Parameter(Mandatory)][string]$ProjectPath,
        [string]$BaseRef = ''
    )

    $gitPath = Join-Path $ProjectPath '.git'
    if (-not (Test-Path -LiteralPath $gitPath)) { return $false }
    $git = Get-Command git -ErrorAction SilentlyContinue
    if (-not $git) { return $false }

    try {
        $status = & $git.Source -C $ProjectPath status --porcelain 2>$null
        if ($LASTEXITCODE -ne 0) { return $false }
        if (@($status | Where-Object { $_.Trim() }).Count -gt 0) { return $true }
        if ($BaseRef) {
            $diff = & $git.Source -C $ProjectPath diff --name-only "$BaseRef...HEAD" 2>$null
            if ($LASTEXITCODE -eq 0 -and @($diff | Where-Object { $_.Trim() }).Count -gt 0) { return $true }
        }
    } catch { return $false }
    return $false
}

function Get-ChangedTestProject {
    <#
    .SYNOPSIS
        Filter discovered projects to those with changes.
    .DESCRIPTION
        Returns an object with the changed candidates and the names that were
        filtered out. Projects without a .git directory are counted as
        unversioned and never treated as changed.
    #>
    param(
        [Parameter(Mandatory)]$Candidates,
        [string]$BaseRef = ''
    )

    $changed = @()
    $unchanged = @()
    $unversioned = @()
    foreach ($candidate in @($Candidates)) {
        if (-not (Test-Path -LiteralPath (Join-Path $candidate.Path '.git'))) {
            $unversioned += $candidate.Name
            continue
        }
        if (Test-ProjectChanged -ProjectPath $candidate.Path -BaseRef $BaseRef) {
            $changed += $candidate
        } else {
            $unchanged += $candidate.Name
        }
    }
    return [PSCustomObject]@{
        Candidates  = @($changed)
        Unchanged   = @($unchanged)
        Unversioned = @($unversioned)
        BaseRef     = $BaseRef
    }
}

Export-ModuleMember -Function @('Test-ProjectChanged', 'Get-ChangedTestProject')
