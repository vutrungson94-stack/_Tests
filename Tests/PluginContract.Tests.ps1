BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\Modules\TestRunner.psm1') -Force -DisableNameChecking
    $script:tmpDir = Join-Path ([System.IO.Path]::GetTempPath()) ("plugin-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $script:tmpDir -Force | Out-Null
    $valid = Join-Path $script:tmpDir 'valid.psm1'
    "function Get-CustomProjectType { param(`$ProjectDir) return 'custom' }`nExport-ModuleMember -Function @('Get-CustomProjectType')" | Set-Content -LiteralPath $valid -Encoding UTF8
    $invalid = Join-Path $script:tmpDir 'invalid.psm1'
    "function Foo { 'bar' }" | Set-Content -LiteralPath $invalid -Encoding UTF8
    $script:validPath = $valid
    $script:invalidPath = $invalid
    $script:missingPath = Join-Path $script:tmpDir 'nope.psm1'
    $pluginDir = Join-Path $script:tmpDir 'plugindir'
    New-Item -ItemType Directory -Path $pluginDir -Force | Out-Null
    '{"name":"demo","version":"1.2.3"}' | Set-Content -LiteralPath (Join-Path $pluginDir 'plugin.json') -Encoding UTF8
    "function Get-CustomProjectType { param(`$ProjectDir) return 'custom' }`nExport-ModuleMember -Function @('Get-CustomProjectType')" | Set-Content -LiteralPath (Join-Path $pluginDir 'demo.psm1') -Encoding UTF8
    $badDir = Join-Path $script:tmpDir 'baddir'
    New-Item -ItemType Directory -Path $badDir -Force | Out-Null
    '{"name":"demo","version":"1.2"}' | Set-Content -LiteralPath (Join-Path $badDir 'plugin.json') -Encoding UTF8
    "function Get-CustomProjectType { param(`$ProjectDir) return 'custom' }`nExport-ModuleMember -Function @('Get-CustomProjectType')" | Set-Content -LiteralPath (Join-Path $badDir 'demo.psm1') -Encoding UTF8
    $script:pluginDir = $pluginDir
    $script:badDir = $badDir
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
Describe 'Test-PluginManifest' {
    It 'returns true for a valid plugin directory with semver manifest' {
        Test-PluginManifest -Path $script:pluginDir | Should -BeTrue
    }
    It 'returns false for a manifest with invalid semver' {
        Test-PluginManifest -Path $script:badDir | Should -BeFalse
    }
}
Describe 'Test-PluginVersion' {
    It 'accepts a manifest at or above the minimum' {
        Test-PluginVersion -Path (Join-Path $script:pluginDir 'plugin.json') -MinVersion '1.0.0' | Should -BeTrue
    }
    It 'rejects a manifest below the minimum' {
        Test-PluginVersion -Path (Join-Path $script:pluginDir 'plugin.json') -MinVersion '2.0.0' | Should -BeFalse
    }
    It 'rejects a manifest with invalid semver' {
        Test-PluginVersion -Path (Join-Path $script:badDir 'plugin.json') -MinVersion '1.0.0' | Should -BeFalse
    }
    It 'treats a missing manifest as no version constraint (compatible)' {
        Test-PluginVersion -Path (Join-Path $script:tmpDir 'nope.json') -MinVersion '1.0.0' | Should -BeTrue
    }
}