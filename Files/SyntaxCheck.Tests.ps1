$ErrorActionPreference = 'Stop'

Describe 'PowerShell Syntax Parse Check' {
    It 'All .ps1 and .psm1 files should parse without errors' {
        $scriptRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
        $targetDirs = @('_Build', '_Sync')
        $parseErrors = [System.Collections.ArrayList]::new()

        foreach ($dir in $targetDirs) {
            $searchPath = Join-Path $scriptRoot $dir
            if (-not (Test-Path $searchPath)) { continue }
            $files = Get-ChildItem -Path $searchPath -Recurse -Include @('*.ps1', '*.psm1') -Exclude @('*.Tests.ps1') | Where-Object { $_.Directory.Name -ne 'Plugins' }
            foreach ($file in $files) {
                $errors = $null
                $null = [System.Management.Automation.Language.Parser]::ParseFile(
                    $file.FullName, [ref]$null, [ref]$errors)
                if ($errors -and $errors.Count -gt 0) {
                    [void]$parseErrors.Add(@{File = $file.FullName; Errors = $errors})
                }
            }
        }

        if ($parseErrors.Count -gt 0) {
            $msg = foreach ($entry in $parseErrors) {
                $rel = $entry.File.Substring($scriptRoot.Length + 1)
                "  $rel"
                foreach ($e in $entry.Errors) {
                    "    Line $($e.Extent.StartLineNumber): $($e.Message)"
                }
            }
            throw "Parse errors found:`n$($msg -join "`n")"
        }
        $true | Should -Be $true
    }
}
