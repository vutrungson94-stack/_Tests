#Requires -Version 5.1
#Requires -Module Pester
# TestContext.Tests.ps1 - behavioral guards for the core test context.
Set-StrictMode -Version 1.0

BeforeAll {
    $script:TcRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
    $script:TcModule = Join-Path $script:TcRoot 'Core\TestContext.psm1'
    Import-Module $script:TcModule -Force -Global -DisableNameChecking -ErrorAction Stop
}

Describe 'TestContext: construction' {
    It 'creates a context with the expected roots and counters' {
        $ctx = New-TestContext -ScriptRoot $script:TcRoot
        $ctx.ScriptRoot | Should -Be $script:TcRoot
        $ctx.TestRoot | Should -Be (Join-Path $script:TcRoot 'Files')
        $ctx.PassedCount | Should -Be 0
        $ctx.FailedCount | Should -Be 0
        $ctx.SkippedCount | Should -Be 0
        $ctx.TotalCount | Should -Be 0
        $ctx.TestMode | Should -Be 'sequential'
        $ctx.Errors.Count | Should -Be 0
    }
}

Describe 'TestContext: recording results' {
    It 'increments passed and total on a passing result' {
        $ctx = New-TestContext -ScriptRoot $script:TcRoot
        $ctx.RecordResult($true, 't1')
        $ctx.PassedCount | Should -Be 1
        $ctx.FailedCount | Should -Be 0
        $ctx.TotalCount | Should -Be 1
    }

    It 'increments failed and total on a failing result' {
        $ctx = New-TestContext -ScriptRoot $script:TcRoot
        $ctx.RecordResult($false, 't2')
        $ctx.PassedCount | Should -Be 0
        $ctx.FailedCount | Should -Be 1
        $ctx.TotalCount | Should -Be 1
    }

    It 'returns a summary matching recorded counts' {
        $ctx = New-TestContext -ScriptRoot $script:TcRoot
        $ctx.RecordResult($true, 'a')
        $ctx.RecordResult($false, 'b')
        $s = $ctx.GetSummary()
        $s.Total | Should -Be 2
        $s.Passed | Should -Be 1
        $s.Failed | Should -Be 1
        $s.Skipped | Should -Be 0
        $s.Mode | Should -Be 'sequential'
    }
}

Describe 'TestContext: error tracking' {
    It 'records and reports errors' {
        $ctx = New-TestContext -ScriptRoot $script:TcRoot
        $ctx.HasErrors() | Should -BeFalse
        $ctx.AddError('boom')
        $ctx.HasErrors() | Should -BeTrue
        $ctx.Errors.Count | Should -Be 1
        $ctx.Errors[0].Message | Should -Be 'boom'
    }
}
