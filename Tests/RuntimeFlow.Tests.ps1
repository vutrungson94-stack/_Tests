#Requires -Version 5.1
#Requires -Module Pester
# RuntimeFlow.Tests.ps1 - end-to-end runtime flows for the Build and Sync pipelines.
#
# The rest of the harness validates modules and contracts in isolation. These
# tests actually RUN the two tools against throw-away projects so that a
# regression that only surfaces at runtime (a missing command, a null deref,
# a broken step) fails the gate instead of shipping.
Set-StrictMode -Version 1.0

BeforeAll {
    $buildRoot = Get-ToolRoot -Tool '_Build'
    $syncRoot  = Get-ToolRoot -Tool '_Sync'
    $script:BuildTool  = if ($buildRoot) { Join-Path $buildRoot 'gbuild.ps1' } else { $null }
    $script:SyncTool   = if ($syncRoot)  { Join-Path $syncRoot  'gsync.ps1' } else { $null }
    $script:Pwsh       = (Get-Command pwsh -ErrorAction SilentlyContinue).Source
    if (-not $script:Pwsh) { $script:Pwsh = 'powershell' }
}

Describe 'Build runtime flow' {
    It 'runs a full build flow on a sandbox Node project' {
        if (-not $script:BuildTool -or -not (Test-Path -LiteralPath $script:BuildTool)) { Set-ItResult -Skipped -Because 'sibling tool _Build not present'; return }
        $proj = Join-Path $TestDrive 'sandbox-node'
        New-Item -ItemType Directory -Path $proj -Force | Out-Null
        @{ name = 'sandbox'; version = '1.0.0'; scripts = @{ build = 'echo BUILD-OK'; test = 'echo TEST-OK' } } |
            ConvertTo-Json -Depth 4 | Set-Content -Path (Join-Path $proj 'package.json') -Encoding UTF8
        'console.log("hi");' | Set-Content -Path (Join-Path $proj 'index.js') -Encoding UTF8

        $log = Join-Path $TestDrive 'gbuild-flow.log'
        # Start-Process does not quote array elements, so paths with spaces
        # (e.g. "TRUNG SON") must be passed as one quoted argument string.
        $proc = Start-Process -FilePath $script:Pwsh -ArgumentList "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$script:BuildTool`" -NonInteractive -LogLevel Error" -WorkingDirectory $proj -RedirectStandardOutput $log -RedirectStandardError "$log.err" -Wait -PassThru -NoNewWindow
        $combined = ''
        if (Test-Path -LiteralPath $log) { $combined += (Get-Content -LiteralPath $log -Raw) }
        if (Test-Path -LiteralPath "$log.err") { $combined += (Get-Content -LiteralPath "$log.err" -Raw) }
        # The full pipeline must RUN (not crash). In some environments the
        # security gate blocks the build (exit 2) even though every step
        # executed; that is a gate verdict, not a runtime failure.
        $proc.ExitCode | Should -BeIn @(0, 2) -Because "gbuild should run the full pipeline without crashing (0 = success, 2 = gate failure)"
        $combined | Should -Match 'Log ended' -Because "the build pipeline must run to completion"
        $combined | Should -Not -Match 'Method invocation failed' -Because "the tool must not throw an unhandled exception"
        (Test-Path -LiteralPath $log) | Should -BeTrue
    }

    It 'reports a malformed project as a graceful failure (no crash)' {
        if (-not $script:BuildTool -or -not (Test-Path -LiteralPath $script:BuildTool)) { Set-ItResult -Skipped -Because 'sibling tool _Build not present'; return }
        $proj = Join-Path $TestDrive 'sandbox-bad'
        New-Item -ItemType Directory -Path $proj -Force | Out-Null
        '{ invalid json' | Set-Content -Path (Join-Path $proj 'package.json') -Encoding UTF8

        $log = Join-Path $TestDrive 'gbuild-bad.log'
        $proc = Start-Process -FilePath $script:Pwsh -ArgumentList "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$script:BuildTool`" -NonInteractive" -WorkingDirectory $proj -RedirectStandardOutput $log -RedirectStandardError "$log.err" -Wait -PassThru -NoNewWindow
        $proc.ExitCode | Should -Not -Be 0 -Because "a malformed manifest must fail the build"
        $combined = ''
        if (Test-Path -LiteralPath $log) { $combined += (Get-Content -LiteralPath $log -Raw) }
        if (Test-Path -LiteralPath "$log.err") { $combined += (Get-Content -LiteralPath "$log.err" -Raw) }
        $combined | Should -Match '\[FATAL\]' -Because "failure must be reported, not a silent crash"
        $combined | Should -Not -Match 'Method invocation failed' -Because "the tool must not throw an unhandled exception"
    }
}

Describe 'Sync runtime flow' {
    It 'runs a dry-run flow on a disposable git repo pair' {
        if (-not $script:SyncTool -or -not (Test-Path -LiteralPath $script:SyncTool)) { Set-ItResult -Skipped -Because 'sibling tool _Sync not present'; return }
        $base = Join-Path $TestDrive 'pair'
        $remote = Join-Path $base 'remote.git'
        $work   = Join-Path $base 'work'
        New-Item -ItemType Directory -Path $remote -Force | Out-Null
        Push-Location $remote
        try { git init --bare -q } finally { Pop-Location }
        New-Item -ItemType Directory -Path $work -Force | Out-Null
        Push-Location $work
        try {
            git init -q
            git config user.email 't@t.com'
            git config user.name 't'
            'hello' | Set-Content README.md -Encoding UTF8
            git add .
            git commit -q -m 'init'
            git remote add origin $remote
            git push -q -u origin (git branch --show-current) 2>&1 | Out-Null
            # Seed a valid config (gsync requires version/logging/security).
            Copy-Item -LiteralPath (Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) '_Sync\gsync.config.json') -Destination (Join-Path $work 'gsync.config.json') -Force
            'changed' | Add-Content README.md -Encoding UTF8
        } finally { Pop-Location }

        $log = Join-Path $TestDrive 'gsync-flow.log'
        $toolConfig = Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) '_Sync\gsync.config.json'
        $proc = Start-Process -FilePath $script:Pwsh -ArgumentList "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$script:SyncTool`" -Project `"$work`" -ConfigPath `"$toolConfig`" -DryRun -NonInteractive" -RedirectStandardOutput $log -RedirectStandardError "$log.err" -Wait -PassThru -NoNewWindow
        $proc.ExitCode | Should -Be 0 -Because "gsync dry-run should complete on a valid repo pair"
        $combined = ''
        if (Test-Path -LiteralPath $log) { $combined += (Get-Content -LiteralPath $log -Raw) }
        if (Test-Path -LiteralPath "$log.err") { $combined += (Get-Content -LiteralPath "$log.err" -Raw) }
        $combined | Should -Match 'DRY RUN' -Because "the dry-run path must actually execute"
    }
}
