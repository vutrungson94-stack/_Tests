
$savedEnv = @{}

function Save-TestEnvironment {
    [CmdletBinding()]
    param()

Set-StrictMode -Version 1.0
    $script:savedEnv = @{}
    Get-ChildItem Env: | ForEach-Object { $script:savedEnv[$_.Name] = $_.Value }
}

function Restore-TestEnvironment {
    [CmdletBinding()]
    param()
    foreach ($key in $script:savedEnv.Keys) {
        Set-Item -Path "Env:$key" -Value $script:savedEnv[$key] -ErrorAction SilentlyContinue
    }
    Get-ChildItem Env: | ForEach-Object {
        if (-not $script:savedEnv.ContainsKey($_.Name)) {
            Remove-Item -Path "Env:$($_.Name)" -ErrorAction SilentlyContinue
        }
    }
}

function Enter-TestEnvironment {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable]$Variables
    )
    $script:enteredKeys = @()
    foreach ($key in $Variables.Keys) {
        Set-Item -Path "Env:$key" -Value $Variables[$key] -ErrorAction SilentlyContinue
        $script:enteredKeys = $script:enteredKeys + @($key)
    }
}

function Exit-TestEnvironment {
    [CmdletBinding()]
    param()
    foreach ($key in $script:enteredKeys) {
        Remove-Item -Path "Env:$key" -ErrorAction SilentlyContinue
    }
    $script:enteredKeys = @()
    $script:savedEnv = @{}
}

export-modulemember -Function @('Save-TestEnvironment', 'Restore-TestEnvironment', 'Enter-TestEnvironment', 'Exit-TestEnvironment')
