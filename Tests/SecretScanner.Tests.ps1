#Requires -Version 5.1
#Requires -Module Pester
#
# SecretScanner.Tests.ps1 - the security section must actually scan and block.
Set-StrictMode -Version 1.0

Describe 'Test-GTestSecretScanner (security section)' {
    BeforeAll {
        $modulePath = Join-Path (Split-Path -Parent $PSScriptRoot) 'Helpers/SecretScanner.psm1'
        Import-Module $modulePath -Force -Global -DisableNameChecking -ErrorAction Stop
        $script:root = Join-Path ([System.IO.Path]::GetTempPath()) ('gtest-secret-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
        $null = New-Item -ItemType Directory -Path $script:root -Force
    }

    AfterAll {
        if (Test-Path -LiteralPath $script:root) { Remove-Item -LiteralPath $script:root -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'passes a clean tree with no findings' {
        $r = Test-GTestSecretScanner -Root $script:root -SecretPatterns @('(sk-or-v1-[a-z0-9]{8,})') -SensitivePatterns @('(?i)\.pem$')
        $r.Passed | Should -BeTrue
        $r.Findings.Count | Should -Be 0
    }

    It 'finds a secret by content pattern and blocks when blockOnMatch is true' {
        Set-Content -LiteralPath (Join-Path $script:root 'config.txt') -Encoding UTF8 -Value 'password = hunter2'
        $r = Test-GTestSecretScanner -Root $script:root -SecretPatterns @('(?i)password\s*=\s*\S+') -BlockOnMatch $true
        $r.Blocked | Should -BeTrue
        $r.Passed | Should -BeFalse
        $r.Findings.Count | Should -BeGreaterThan 0
        $r.Findings[0].Kind | Should -Be 'secret'
    }

    It 'does not block when blockOnMatch is false (advisory)' {
        $r = Test-GTestSecretScanner -Root $script:root -SecretPatterns @('(?i)password\s*=\s*\S+') -BlockOnMatch $false
        $r.Blocked | Should -BeFalse
        $r.Passed | Should -BeTrue
        $r.Findings.Count | Should -BeGreaterThan 0
    }

    It 'flags a sensitive file name' {
        Set-Content -LiteralPath (Join-Path $script:root 'server.pem') -Encoding UTF8 -Value '-----BEGIN KEY-----'
        $r = Test-GTestSecretScanner -Root $script:root -SecretPatterns @() -SensitivePatterns @('(?i)\.pem$')
        $kinds = @($r.Findings | ForEach-Object { $_.Kind })
        $kinds | Should -Contain 'sensitive-file'
    }

    It 'skips honestly when security.enabled is false in config' {
        $cfgRoot = Join-Path $script:root 'disabled-cfg'
        $null = New-Item -ItemType Directory -Path $cfgRoot -Force
        Set-Content -LiteralPath (Join-Path $cfgRoot 'gtest.config.json') -Encoding UTF8 -Value '{"security":{"enabled":false,"blockOnMatch":true,"secretPatterns":[],"sensitivePatterns":[]}}'
        $r = Test-GTestSecretScanner -Root $cfgRoot
        $r.Skipped | Should -BeTrue
        $r.Passed | Should -BeTrue
    }

    It 'honors security.ignoreFiles and security.ignorePatterns from config' {
        $cfgRoot = Join-Path $script:root 'ignore-cfg'
        $null = New-Item -ItemType Directory -Path $cfgRoot -Force
        $cfg = '{"security":{"enabled":true,"blockOnMatch":true,"secretPatterns":["(?i)password\\s*=\\s*\\S+"],"sensitivePatterns":[],"ignorePatterns":["EXAMPLE"],"ignoreFiles":["skip-.*\\.txt$"]}}'
        Set-Content -LiteralPath (Join-Path $cfgRoot 'gtest.config.json') -Encoding UTF8 -Value $cfg
        Set-Content -LiteralPath (Join-Path $cfgRoot 'skip-file.txt') -Encoding UTF8 -Value 'password = hunter2'
        Set-Content -LiteralPath (Join-Path $cfgRoot 'keep.txt') -Encoding UTF8 -Value 'password = EXAMPLE'
        $r = Test-GTestSecretScanner -Root $cfgRoot
        $r.Findings.Count | Should -Be 0 -Because 'ignoreFiles skips skip-file.txt and ignorePatterns skips the EXAMPLE line'
        $r.Passed | Should -BeTrue
    }

    It 'detects a high-entropy token when entropyCheck is enabled' {
        $cfgRoot = Join-Path $script:root 'entropy-cfg'
        $null = New-Item -ItemType Directory -Path $cfgRoot -Force
        $cfg = '{"security":{"enabled":true,"blockOnMatch":true,"secretPatterns":[],"sensitivePatterns":[],"ignorePatterns":[],"ignoreFiles":[],"entropyCheck":true,"entropyThreshold":4.0}}'
        Set-Content -LiteralPath (Join-Path $cfgRoot 'gtest.config.json') -Encoding UTF8 -Value $cfg
        Set-Content -LiteralPath (Join-Path $cfgRoot 'token.txt') -Encoding UTF8 -Value 'key = aZ9xK2mQ7pL4wR8tY3nB6vC1dF5gH0j'
        $r = Test-GTestSecretScanner -Root $cfgRoot
        $r.Findings.Count | Should -BeGreaterThan 0
        $r.Blocked | Should -BeTrue
    }

    It 'does not flag a plain word as entropy' {
        $cfgRoot = Join-Path $script:root 'entropy-word'
        $null = New-Item -ItemType Directory -Path $cfgRoot -Force
        $cfg = '{"security":{"enabled":true,"blockOnMatch":true,"secretPatterns":[],"sensitivePatterns":[],"ignorePatterns":[],"ignoreFiles":[],"entropyCheck":true,"entropyThreshold":4.0}}'
        Set-Content -LiteralPath (Join-Path $cfgRoot 'gtest.config.json') -Encoding UTF8 -Value $cfg
        Set-Content -LiteralPath (Join-Path $cfgRoot 'words.txt') -Encoding UTF8 -Value 'this is a normal sentence with words'
        $r = Test-GTestSecretScanner -Root $cfgRoot
        $r.Findings.Count | Should -Be 0
    }

    It 'skips an entropy-allowed token' {
        $cfgRoot = Join-Path $script:root 'entropy-allow'
        $null = New-Item -ItemType Directory -Path $cfgRoot -Force
        $cfg = '{"security":{"enabled":true,"blockOnMatch":true,"secretPatterns":[],"sensitivePatterns":[],"ignorePatterns":[],"ignoreFiles":[],"entropyCheck":true,"entropyThreshold":4.0,"entropyAllow":["^aZ9x"]}}'
        Set-Content -LiteralPath (Join-Path $cfgRoot 'gtest.config.json') -Encoding UTF8 -Value $cfg
        Set-Content -LiteralPath (Join-Path $cfgRoot 'token.txt') -Encoding UTF8 -Value 'key = aZ9xK2mQ7pL4wR8tY3nB6vC1dF5gH0j'
        $r = Test-GTestSecretScanner -Root $cfgRoot
        $r.Findings.Count | Should -Be 0
    }
}