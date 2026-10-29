#Requires -Version 5.1
#Requires -Module Pester
# Translation.Tests.ps1 - Ensures localization standards for SonVuDev-Upload.
#
# Implements Enterprise Level 5: no missing translations, no drift between
# server-side copy and client-side dictionary, and no orphaned keys.

Set-StrictMode -Version 1.0

BeforeAll {
    $script:TransRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
    $script:AnalyzerPath = Join-Path $script:TransRoot 'Helpers\translation-analyzer.mjs'
    
    # SonVuDev-Upload path: prefer env var, fallback to sibling of _Tests.
    $script:ProjectRoot = if ($env:SONVUDEV_UPLOAD_PATH) {
        $env:SONVUDEV_UPLOAD_PATH
    } else {
        Join-Path $script:TransRoot '..\SonVuDev-Upload'
    }
    
    if (-not (Test-Path (Join-Path $script:ProjectRoot 'public\i18n.js')) -or
        -not (Test-Path (Join-Path $script:ProjectRoot 'src\pages.js'))) {
        $script:ProjectRoot = $null
    }
    
    if (-not $script:ProjectRoot) {
        $script:SkipReason = "SonVuDev-Upload not found. Set SONVUDEV_UPLOAD_PATH to enable."
        return
    }
    
    # Execute the analyzer and capture JSON output
    $jsonOutput = & node $script:AnalyzerPath $script:ProjectRoot
    if ($lastExitCode -ne 0) {
        throw "Translation analyzer failed with exit code ${lastExitCode}. Output: $jsonOutput"
    }
    $script:AuditReport = $jsonOutput | ConvertFrom-Json
}

Describe 'Localization Audit: Parity' {
    It 'has no missing translations between VI and EN' {
        if ($script:SkipReason) {
            Set-TestSkip -Skip $script:SkipReason
            return
        }
        $parityErrors = $script:AuditReport.parity
        $parityErrors.Count | Should -Be 0 -Because "Every key in i18n.js must have both Vietnamese and English translations"
        
        if ($parityErrors.Count -gt 0) {
            $details = $parityErrors | ForEach-Object { "$($_.type): $($_.key)" }
            Write-Host "Parity Errors found:`n$($details -join "`n")" -ForegroundColor Red
        }
    }
}

Describe 'Localization Audit: Consistency' {
    It 'matches server-side COPY_VI/EN with client-side DICT' {
        if ($script:SkipReason) {
            Set-TestSkip -Skip $script:SkipReason
            return
        }
        $consistErrors = $script:AuditReport.consistency
        $consistErrors.Count | Should -Be 0 -Because "COPY_VI/EN in src/pages.js must be perfectly synchronized with public/i18n.js"
        
        if ($consistErrors.Count -gt 0) {
            $details = $consistErrors | ForEach-Object { "$($_.type): $($_.key) (Expected: $($_.expected), Actual: $($_.actual))" }
            Write-Host "Consistency Errors found:`n$($details -join "`n")" -ForegroundColor Red
        }
    }
}

Describe 'Localization Audit: Orphans' {
    It 'has no orphaned keys in the dictionary' {
        if ($script:SkipReason) {
            Set-TestSkip -Skip $script:SkipReason
            return
        }
        $orphanKeys = $script:AuditReport.orphans
        $orphanKeys.Count | Should -Be 0 -Because "Every key in i18n.js must be used at least once in the application"
        
        if ($orphanKeys.Count -gt 0) {
            Write-Host "Orphaned Keys found: $($orphanKeys -join ', ')" -ForegroundColor Yellow
        }
    }
}

# I will modify the analyzer to be runnable via CLI.
