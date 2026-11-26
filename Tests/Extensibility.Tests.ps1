BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\Modules\TestRunner.psm1') -Force -DisableNameChecking
    Import-Module (Join-Path $PSScriptRoot '..\Helpers\HygieneDispatcher.psm1') -Force -DisableNameChecking
    Import-Module (Join-Path $PSScriptRoot '..\Modules\TestReport.psm1') -Force -DisableNameChecking
}

Describe 'Extensibility - registries and dispatchers' {
    It 'registers and lists a custom language' {
        Register-GTestLanguage -Type 'mylang' -Description 'demo' | Should -Not -BeNullOrEmpty
        (Get-GTestSupportedLanguages) | Should -Contain 'mylang'
    }
    It 'reports plugin capabilities for a valid plugin' {
        $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('plug-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $tmp -Force | Out-Null
        $m = Join-Path $tmp 'p.psm1'
        "function Get-CustomProjectType { param(`$ProjectDir) return 'x' }`nExport-ModuleMember -Function @('Get-CustomProjectType')" | Set-Content -LiteralPath $m -Encoding UTF8
        (Get-PluginCapabilities -Path $m) | Should -Contain 'Get-CustomProjectType'
        Remove-Item -LiteralPath $tmp -Recurse -Force
    }
    It 'returns SKIP for an unsupported hygiene language' {
        $r = Invoke-HygieneCheck -ProjectRoot $PSScriptRoot -Language 'cobol'
        $r.Status | Should -Be 'SKIP'
        $r.Engine | Should -Be ''
    }
    It 'returns a known engine for supported languages' {
        (Get-HygieneEngine -Language 'powershell') | Should -Be 'process'
        (Get-HygieneEngine -Language 'csharp') | Should -Be 'enterprise'
        (Get-HygieneEngine -Language 'python') | Should -Be 'script'
    }
    It 'registers and lists a report writer' {
        Register-GTestReportWriter -Name 'demo' -Writer { param($r,$p) } | Should -Be 'demo'
        (Get-GTestReportWriters).Name | Should -Contain 'demo'
    }
}
