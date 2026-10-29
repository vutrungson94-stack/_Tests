Set-StrictMode -Version 1.0
function Clear-TestArtifacts {
    param([string]$Root)
    $patterns = @('coverage.xml', 'results-junit.xml', 'gsync_tests_*.json', '*.test.log', '*.run.log')
    foreach ($pat in $patterns) {
        Get-ChildItem -LiteralPath $Root -Filter $pat -File -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -ne 'process-baseline.json' -and $_.Name -ne 'gtest.config.json' } |
            Remove-Item -Force -ErrorAction SilentlyContinue
    }
    $tr = Join-Path $Root 'TestResults'
    if (Test-Path -LiteralPath $tr -PathType Container) {
        Get-ChildItem -LiteralPath $tr -File -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
    }
}