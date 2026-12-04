# SecretScanner.psm1 - scan a project tree for secrets before a run.
#
# Consumes the `security` section of gtest.config.json:
#   security.enabled         - master switch (false -> no scan, honest skip)
#   security.blockOnMatch    - when true a match fails the run; false -> advisory
#   security.secretPatterns  - regexes matched against file CONTENT
#   security.sensitivePatterns - regexes matched against the file NAME
#
# The scan is offline and read-only. It never prints the matched secret value,
# only the file, line and pattern, so a finding cannot leak the secret it found.
Set-StrictMode -Version 1.0

$script:SecretSkipDirs = @('.git', 'node_modules', 'bin', 'obj', 'dist', 'build', 'publish-output',
    'build-output', 'build-reports', 'TestResults', 'logs', '.vs', '.idea', '.vscode',
    '__pycache__', '.pytest_cache', 'coverage',
    # Runtime snapshot artifacts (gitignored copies of the tree); never a secret source.
    '.sync_snapshots', '.sync_snapshots_test')

function Get-GTestSecuritySettings {
    <#
    .SYNOPSIS
        Read the security section, applying defaults. Returns $null when disabled.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Root)

    $settings = [PSCustomObject]@{
        Enabled          = $true
        BlockOnMatch     = $true
        SecretPatterns   = @()
        SensitivePatterns = @()
        IgnorePatterns   = @()
        IgnoreFiles      = @()
        EntropyCheck     = $false
        EntropyThreshold = 4.5
        EntropyAllow     = @()
    }

    $configPath = Join-Path $Root 'gtest.config.json'
    if (Test-Path -LiteralPath $configPath -PathType Leaf) {
        try {
            $cfg = Get-Content -LiteralPath $configPath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($cfg.PSObject.Properties['security'] -and $cfg.security) {
                $sec = $cfg.security
                if ($null -ne $sec.enabled) { $settings.Enabled = [bool]$sec.enabled }
                if ($null -ne $sec.blockOnMatch) { $settings.BlockOnMatch = [bool]$sec.blockOnMatch }
                if ($sec.PSObject.Properties['secretPatterns']) { $settings.SecretPatterns = @($sec.secretPatterns) }
                if ($sec.PSObject.Properties['sensitivePatterns']) { $settings.SensitivePatterns = @($sec.sensitivePatterns) }
                if ($sec.PSObject.Properties['ignorePatterns']) { $settings.IgnorePatterns = @($sec.ignorePatterns) }
                if ($sec.PSObject.Properties['ignoreFiles']) { $settings.IgnoreFiles = @($sec.ignoreFiles) }
                if ($null -ne $sec.entropyCheck) { $settings.EntropyCheck = [bool]$sec.entropyCheck }
                if ($null -ne $sec.entropyThreshold) { $settings.EntropyThreshold = [double]$sec.entropyThreshold }
                if ($sec.PSObject.Properties['entropyAllow']) { $settings.EntropyAllow = @($sec.entropyAllow) }
            }
        } catch { }
    }
    return $settings
}

function Get-GTestScannableFiles {
    <#
    .SYNOPSIS
        List files to scan, skipping build/vendor/cache directories and binaries.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Root)

    $rootPath = (Get-Item -LiteralPath $Root).FullName
    $files = @(Get-ChildItem -LiteralPath $rootPath -Recurse -File -ErrorAction SilentlyContinue)
    $out = @()
    foreach ($f in $files) {
        $relative = $f.FullName.Substring($rootPath.Length) -replace '^[\\/]+', ''
        $segments = $relative -split '[\\/]'
        $skip = $false
        foreach ($s in $segments) { if ($s -in $script:SecretSkipDirs) { $skip = $true; break } }
        if ($skip) { continue }
        # Skip obvious binaries by extension.
        if ($f.Extension -in @('.exe', '.dll', '.pdb', '.zip', '.7z', '.rar', '.png', '.jpg', '.jpeg', '.gif', '.ico', '.pdf')) { continue }
        $out += $f
    }
    return @($out)
}

function Get-StringEntropy {
    <#
    .SYNOPSIS
        Shannon entropy (bits per char) of a string. High entropy + length is a
        common signal of a random token/key that no regex pattern matches.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Text)
    if ($Text.Length -eq 0) { return 0.0 }
    $counts = @{}
    foreach ($ch in $Text.ToCharArray()) { $counts[$ch] = [int]$counts[$ch] + 1 }
    $len = $Text.Length
    $entropy = 0.0
    foreach ($c in $counts.Values) {
        $p = $c / $len
        $entropy -= $p * [math]::Log($p, 2)
    }
    return $entropy
}

function Test-GTestSecretScanner {
    <#
    .SYNOPSIS
        Scan a project tree for secrets and sensitive files.
    .DESCRIPTION
        Returns an object with:
          - Passed: $true when no blocking finding (or scan disabled).
          - Blocked: whether a finding blocks (security.blockOnMatch).
          - Findings: file/line/pattern for each match (never the secret value).
          - ScannedFiles: number of files inspected.
          - Skipped: $true when security.enabled is false.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Root,
        [string]$ConfigRoot = '',
        [string[]]$SecretPatterns = @(),
        [string[]]$SensitivePatterns = @(),
        [Nullable[bool]]$BlockOnMatch = $null
    )

    # Patterns come from the harness config (ConfigRoot) but the scan walks the
    # target tree (Root). Default ConfigRoot to Root for standalone/test use.
    if (-not $ConfigRoot) { $ConfigRoot = $Root }
    $settings = Get-GTestSecuritySettings -Root $ConfigRoot
    if (-not $settings.Enabled) {
        return [PSCustomObject]@{ Passed = $true; Skipped = $true; Blocked = $false; Findings = @(); ScannedFiles = 0; Reason = 'security.enabled is false' }
    }

    # Explicit params override config (used by tests).
    if ($SecretPatterns.Count -gt 0) { $settings.SecretPatterns = $SecretPatterns }
    if ($SensitivePatterns.Count -gt 0) { $settings.SensitivePatterns = $SensitivePatterns }
    if ($null -ne $BlockOnMatch) { $settings.BlockOnMatch = [bool]$BlockOnMatch }

    $findings = New-Object System.Collections.Generic.List[object]
    $files = @(Get-GTestScannableFiles -Root $Root)
    $scanned = 0

    foreach ($f in $files) {
        $relative = $f.FullName.Substring((Get-Item -LiteralPath $Root).FullName.Length) -replace '^[\\/]+', ''

        # ignoreFiles: skip a file whose relative path matches any pattern.
        $ignored = $false
        foreach ($ip in $settings.IgnoreFiles) {
            if (-not $ip) { continue }
            try { if ($relative -match $ip) { $ignored = $true; break } } catch { }
        }
        if ($ignored) { continue }

        $scanned++

        # Sensitive file NAME patterns (e.g. *.pem, *.env).
        foreach ($sp in $settings.SensitivePatterns) {
            if (-not $sp) { continue }
            if ($f.Name -match $sp) {
                $findings.Add([PSCustomObject]@{ File = $relative; Line = 0; Pattern = $sp; Kind = 'sensitive-file' })
            }
        }

        # Secret CONTENT patterns, line by line (line number without the value).
        if ($settings.SecretPatterns.Count -gt 0 -or $settings.EntropyCheck) {
            $lineNo = 0
            try {
                $reader = [System.IO.StreamReader]::new($f.FullName)
                try {
                    while (-not $reader.EndOfStream) {
                        $line = $reader.ReadLine()
                        $lineNo++
                        if (-not $line) { continue }
                        # ignorePatterns: skip a line that matches an ignore rule.
                        $lineIgnored = $false
                        foreach ($ip in $settings.IgnorePatterns) {
                            if (-not $ip) { continue }
                            try { if ($line -match $ip) { $lineIgnored = $true; break } } catch { }
                        }
                        if ($lineIgnored) { continue }
                        foreach ($pat in $settings.SecretPatterns) {
                            if (-not $pat) { continue }
                            try {
                                if ($line -match $pat) {
                                    $findings.Add([PSCustomObject]@{ File = $relative; Line = $lineNo; Pattern = $pat; Kind = 'secret' })
                                    break
                                }
                            } catch { }
                        }
                        # Entropy check: high-entropy token-like runs (>= 20 chars).
                        if ($settings.EntropyCheck) {
                            foreach ($m in [regex]::Matches($line, '[A-Za-z0-9+/=_\-]{20,}')) {
                                $tok = $m.Value
                                if ($tok -cmatch '^[A-Za-z]+$') { continue }  # skip pure words
                                $allowed = $false
                                foreach ($allow in $settings.EntropyAllow) {
                                    if (-not $allow) { continue }
                                    try { if ($tok -match $allow) { $allowed = $true; break } } catch { }
                                }
                                if ($allowed) { continue }
                                if ((Get-StringEntropy -Text $tok) -ge $settings.EntropyThreshold) {
                                    $findings.Add([PSCustomObject]@{ File = $relative; Line = $lineNo; Pattern = "entropy>=$($settings.EntropyThreshold)"; Kind = 'secret' })
                                    break
                                }
                            }
                        }
                    }
                } finally { $reader.Close() }
            } catch { }
        }
    }

    $blocked = ($settings.BlockOnMatch -and $findings.Count -gt 0)
    return [PSCustomObject]@{
        Passed      = (-not $blocked)
        Skipped     = $false
        Blocked     = $blocked
        Findings    = @($findings.ToArray())
        ScannedFiles = $scanned
        Reason      = $(if ($findings.Count -gt 0) { "$($findings.Count) finding(s)" } else { 'no secrets detected' })
    }
}

Export-ModuleMember -Function @('Get-GTestSecuritySettings', 'Get-GTestScannableFiles', 'Get-StringEntropy', 'Test-GTestSecretScanner')