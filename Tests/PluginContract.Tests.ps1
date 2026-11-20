BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\Modules\TestRunner.psm1') -Force -DisableNameChecking
    $script:tmpDir = Join-Path ([System.IO.Path]::GetTempPath()) ("plugin-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $script:tmpDir -Force | Out-Null
    # valid plugin
    $valid = Join-Path $script:tmpDir 'valid.psm1'
    "function Get-CustomProjectType { param(`$ProjectDir) return 'custom' }`nExport-ModuleMember -Function @('Get-CustomProjectType')" | Set-Content -LiteralPath $valid -Encoding UTF8
    # invalid plugin (no contract exports)
    $invalid = Join-Path $script:tmpDir 'invalid.psm1'
    "function Foo { 'bar' }" | Set-Content -LiteralPath $invalid -Encoding UTF8
    $script:validPath = $valid
    $script:invalidPath = $invalid
    $script:missingPath = Join-Path $script:tmpDir 'nope.psm1'
}
AfterAll {
    Remove-Item -LiteralPath $script:tmpDir -Recurse -Force -ErrorAction SilentlyContinue
}
Describe 'Test-GTestPlugin' {
    It 'returns true for a plugin exporting Get-CustomProjectType' {
        Test-GTestPlugin -Path $script:validPath | Should -BeTrue
    }
    It 'returns false for a module without contract exports' {
        Test-GTestPlugin -Path $script:invalidPath | Should -BeFalse
    }
    It 'returns false for a missing file' {
        Test-GTestPlugin -Path $script:missingPath | Should -BeFalse
    }
}
