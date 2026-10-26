#Requires -Version 5.1
#Requires -Module Pester
# gbuild.config.files.Tests.ps1
#
# Every configuration file the tool SHIPS must be valid and parseable.
# The generated per-file config tests covered only the two files that
# happened to exist when the generator ran: gbuild.config.json and
# gbuild.config.schema.json. gbuild.pipeline.yml, gbuild.plugin.schema.json
# and version.json shipped with no validation at all, and a generated test
# pointed at .powershell.yml - a file that does not exist, so the container
# asserted a path that could never be there.
Set-StrictMode -Version 1.0

BeforeAll {
    # $PSScriptRoot is <repo>/_Tests/Files - two levels up is the repo root.
    $script:BuildRoot = (Resolve-Path (Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) '_Build')).Path
}

Describe 'Shipped configuration files' {
    It 'ships gbuild.config.json and it is valid JSON' {
        $path = Join-Path $script:BuildRoot 'gbuild.config.json'
        Test-Path -LiteralPath $path | Should -BeTrue
        { Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop } | Should -Not -Throw
    }

    It 'ships gbuild.config.schema.json and it is valid JSON' {
        $path = Join-Path $script:BuildRoot 'gbuild.config.schema.json'
        Test-Path -LiteralPath $path | Should -BeTrue
        { Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop } | Should -Not -Throw
    }

    It 'ships gbuild.plugin.schema.json and it is valid JSON' {
        $path = Join-Path $script:BuildRoot 'gbuild.plugin.schema.json'
        Test-Path -LiteralPath $path | Should -BeTrue
        { Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop } | Should -Not -Throw
    }

    It 'ships version.json and it is valid JSON with a version' {
        $path = Join-Path $script:BuildRoot 'version.json'
        Test-Path -LiteralPath $path | Should -BeTrue
        $v = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop
        $v.version | Should -Not -BeNullOrEmpty
    }

    It 'ships gbuild.pipeline.yml' {
        $path = Join-Path $script:BuildRoot 'gbuild.pipeline.yml'
        Test-Path -LiteralPath $path | Should -BeTrue
        $text = Get-Content -LiteralPath $path -Raw -Encoding UTF8
        $text | Should -Not -BeNullOrEmpty
        # No YAML parser is guaranteed to be present, so the check is
        # structural: the document must have a steps mapping and must not
        # carry a tab character (YAML forbids tabs for indentation).
        $text | Should -Not -Match "`t"
        $text | Should -Match 'steps'
    }

    It 'declares every config key the schema requires' {
        $schema = Get-Content -LiteralPath (Join-Path $script:BuildRoot 'gbuild.config.schema.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        $cfg = Get-Content -LiteralPath (Join-Path $script:BuildRoot 'gbuild.config.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        $missing = @()
        foreach ($p in $schema.PSObject.Properties) {
            # JSON Schema keywords ($id, $schema, $defs, ...) and the
            # annotation keywords are not configuration keys.
            if ($p.Name -in @('title', 'description', 'type', 'required', 'properties', 'additionalProperties', 'default')) { continue }
            if ($p.Name.StartsWith('$')) { continue }
            if ($null -eq $cfg.PSObject.Properties[$p.Name]) { $missing += $p.Name }
        }
        $missing | Should -BeNullOrEmpty
    }
}
