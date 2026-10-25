# TestContext.psm1 - Core context for unified test runner

#Requires -Version 5.1

<#
.SYNOPSIS
    TestContext - Strongly-typed context for test operations
.DESCRIPTION
    Replaces scattered test variables with centralized context
#>
class TestContext {
    [string]$ScriptRoot
    [string]$TestRoot
    [string]$LogPath
    [datetime]$StartTime
    [System.Collections.ArrayList]$Errors
    [hashtable]$Metadata
    [int]$PassedCount = 0
    [int]$FailedCount = 0
    [int]$SkippedCount = 0
    [int]$TotalCount = 0
    [string]$TestMode = 'sequential'

    TestContext([string]$scriptRoot) {
        $this.ScriptRoot = $scriptRoot
        $this.TestRoot = Join-Path $scriptRoot 'Files'
        $this.LogPath = Join-Path $scriptRoot "test_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
        $this.StartTime = Get-Date
        $this.Errors = [System.Collections.ArrayList]::new()
        $this.Metadata = @{}
    }

    [void] AddError([string]$message) {
        [void]$this.Errors.Add(@{
            Time    = Get-Date
            Message = $message
        })
    }

    [bool] HasErrors() {
        return $this.Errors.Count -gt 0
    }

    [void] RecordResult([bool]$passed, [string]$testName) {
        $this.TotalCount++
        if ($passed) { $this.PassedCount++ }
        else { $this.FailedCount++ }
    }

    [hashtable] GetSummary() {
        return @{
            Total   = $this.TotalCount
            Passed  = $this.PassedCount
            Failed  = $this.FailedCount
            Skipped = $this.SkippedCount
            Mode    = $this.TestMode
            TimeSec = [math]::Round(((Get-Date) - $this.StartTime).TotalSeconds, 2)
        }
    }
}

<#
.SYNOPSIS
    New-TestContext - Factory function
#>
function New-TestContext {
    param(
        [Parameter(Mandatory)][string]$ScriptRoot
    )

Set-StrictMode -Version 1.0
    return [TestContext]::new($ScriptRoot)
}

export-modulemember -Function @('New-TestContext')
