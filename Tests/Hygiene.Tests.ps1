#Requires -Version 5.1
#Requires -Module Pester
# Hygiene.Tests.ps1 - the locale catalogs of the tools must stay in parity.
#
# The catalogs used to live in a vendored copy under _Tests/Locales. That
# copy is gone: the harness now consumes the catalogs the tools actually
# ship, so a drift between what the tools serve and what the harness
# validates is impossible by construction.
Set-StrictMode -Version 1.0

BeforeAll {
    $script:HygTestsRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
    $script:HygToolPaths = Join-Path $script:HygTestsRoot 'Modules\ToolPaths.psm1'
    Import-Module $script:HygToolPaths -Force -Global -DisableNameChecking -ErrorAction Stop
    $script:HygTools = @('_Build', '_Sync') | Where-Object { Get-ToolRoot -Tool $_ }
    $script:HygLocales = @('en', 'vi', 'zh', 'ja', 'fr', 'es', 'de')
        # Keys whose value is a product name or a bare command invocation
        # and therefore has no translatable prose. Everything else must
        # carry a real translation in every language.
        $script:HygExempt = @(
            # Product names, command lines and pure symbols: there is no
            # prose in them to translate.
            'menu.githubCloudBuild',            # 'GitHub Cloud Build'
            'log.build.publishHeader',           # 'dotnet publish [{0}]'
            'gsync.msg.git.conflictContinue',    # '3. git {0} --continue'
            'gsync.msg.cleanup.largeFile',       # '(!) {0}'
            'gsync.msg.progress.bar',            # '[{0}%] {1} > {2}'
            'gsync.msg.metrics.gear',            # '{0}  {1}'
            'gsync.msg.metrics.msg',             # '{0}'
            'gsync.msg.ui.header',               # '-- [ {0} ] {1}'
            'gsync.msg.ui.label',                 # '  {0}'
            'gsync.msg.hook.postCommitRef'        # '[HOOK] post-commit: {0}@{1}' - git ref
        )
}

Describe 'Hygiene: locale key sets identical' {
    It 'keeps key sets identical across all locales of every tool' {
        foreach ($tool in $script:HygTools) {
            $ref = $null
            foreach ($l in $script:HygLocales) {
                $p = Get-ToolLocalePath -Tool $tool -Locale $l
                Test-Path -LiteralPath $p | Should -BeTrue -Because "$tool needs the $l catalog"
                $keys = @((Get-Content -LiteralPath $p -Raw -Encoding UTF8 | ConvertFrom-Json).PSObject.Properties.Name) | Sort-Object
                if ($null -eq $ref) { $ref = $keys; continue }
                (Compare-Object $ref $keys) | Should -BeNullOrEmpty -Because "$tool/Locales/$l.json must carry the same keys as en.json"
            }
        }
    }
}

Describe 'Hygiene: no locale key ships untranslated' {
    It 'translates every English string' {
        foreach ($tool in $script:HygTools) {
            $enPath = Get-ToolLocalePath -Tool $tool -Locale 'en'
            $en = Get-Content -LiteralPath $enPath -Raw -Encoding UTF8 | ConvertFrom-Json
            $others = @('vi', 'zh', 'ja', 'fr', 'es', 'de')
            $locs = @{}
            foreach ($l in $others) {
                $p = Get-ToolLocalePath -Tool $tool -Locale $l
                $locs[$l] = Get-Content -LiteralPath $p -Raw -Encoding UTF8 | ConvertFrom-Json
            }
            $offenders = @()
            foreach ($prop in $en.PSObject.Properties) {
                if ($script:HygExempt -contains $prop.Name) { continue }
                $value = [string]$prop.Value
                $words = @($value -split '\s+' | Where-Object { $_ -match '[A-Za-z]{2,}' })
                if ($words.Count -lt 2) { continue }
                foreach ($l in $others) {
                    $other = [string]$locs[$l].PSObject.Properties[$prop.Name].Value
                    if ($other -ceq $value) { $offenders += "$tool/$($prop.Name) is still English in $l" }
                }
            }
            $offenders | Should -BeNullOrEmpty
        }
    }
}
