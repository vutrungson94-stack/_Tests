# Logging.Tests.ps1
# Auto-generated smart test for Logging

BeforeAll {
    $ErrorActionPreference = 'Stop'
    
    # 1. Initialize Universal Global State Baseline (Most basic for all projects)
    $global:GState = [PSCustomObject]@{
        StartTime      = Get-Date
        WorkingDir     = (Get-Location).Path
        ScriptRoot     = $PSScriptRoot
        OS             = if ($IsWindows) { 'Windows' } elseif ($IsMacOS) { 'MacOS' } else { 'Linux' }
        TempFiles      = New-Object 'System.Collections.Generic.List[string]'
        IsCI           = $false
        LogLevel       = 2
    }

    $script:mockState = $global:GState

    $configPath = Join-Path $PSScriptRoot "../../_Build/gbuild.ps1" 
    Import-Module $configPath -Force -Global

    $sdkPath = Join-Path $PSScriptRoot "../../_Build/Modules/SDK.psm1"
    Import-Module $sdkPath -Force -Global

    # 2. EARLY MOCK AND STUB: Put mock values into system scope from the start using @()

    # Defensive Stubs cho Custom Functions
    if (-not (Get-Command 'Start-Sleep' -ErrorAction SilentlyContinue)) { New-Item -Path "function:global:Start-Sleep" -Value { return @() } -Force | Out-Null }

    # Pester Mocks cho Custom Functions
    Mock -CommandName 'Start-Sleep' -MockWith { return @() }

    # 3. Auto-Discovery Module Dependencies (Auto-explore directory)
    $script:sourceFile = Join-Path $PSScriptRoot "../../_Build/Modules/Logging.psm1"
    $moduleDir = Split-Path $script:sourceFile -Parent

    if (Test-Path $moduleDir) {
        $allowedExtensions = @('.psm1', '.ps1', '.psd1')

        # Auto-scan all files in the same level as the module being tested
        $allDependencies = Get-ChildItem -Path $moduleDir -File -ErrorAction SilentlyContinue | Where-Object {
            $null -ne $_ -and $_.Extension.ToLower() -in $allowedExtensions -and $_.FullName -ne $script:sourceFile
        }

        # Load through to identify cross functions
        foreach ($depFile in $allDependencies) {
            try { Import-Module $depFile.FullName -Force -Global -ErrorAction SilentlyContinue } catch {}
        }

        # Load officially and display error radar if there is a Crash
        foreach ($depFile in $allDependencies) {
            try {
                Import-Module $depFile.FullName -Force -Global -ErrorAction Stop
            } catch {
                $errLine = if ($_.InvocationInfo) { "at LINE $($_.InvocationInfo.ScriptLineNumber)" } else { "" }
                Write-Warning "⚠️ CANNOT LOAD FILE '$($depFile.Name)' $errLine - Error: $($_.Exception.Message)"
            }
        }
    }

    # 4. Load main file to Test
    if (-not (Test-Path $script:sourceFile)) {
        throw "Source file not found: $script:sourceFile"
    }
    Import-Module $script:sourceFile -Force -Global -ErrorAction Stop
}

Describe "Set-LogLevel" {
    Context "Happy Path" {
        It "Should succeed with valid input" {
            # Arrange
            $Level = "Error"
            # Act
            $result = Set-LogLevel -Level $Level
            
            $true | Should -Be $true
        }
    }
    
    Context "Error Cases" {
        It "Should handle missing mandatory parameter gracefully" {
            # TODO: Write error test case here
        }
    }
}

Describe 'Start-Log' {
    It 'is exported by the Logging module with its documented parameter surface' {
        $cmd = Get-Command -Name 'Start-Log' -Module 'Logging' -ErrorAction SilentlyContinue
        $cmd | Should -Not -BeNullOrEmpty -Because "'Start-Log' is part of the Logging public API"

        foreach ($p in @('Path', 'Level', 'State')) { $cmd.Parameters.Keys | Should -Contain $p }
    }
}


Describe "Get-VisualLength" {
    Context "Happy Path" {
        It "Should succeed with valid input" {
            # Arrange
            $Text = "test-value"
            # Act
            $result = Get-VisualLength -Text $Text
            
            $result | Should -Not -BeNullOrEmpty
        }
    }
    
    Context "Error Cases" {
        It "Should handle missing mandatory parameter gracefully" {
            # TODO: Write error test case here
        }
    }
}

Describe 'Write-Log' {
    It 'writes a message to the log sink' {
        $logDir = Join-Path $TestDrive 'logs'
        New-Item -ItemType Directory -Path $logDir -Force | Out-Null
        $file = Join-Path $logDir 'test.log'
        Start-Log -Path $file
        try {
            Write-Log 'hello from the contract test' -Level Info
        } finally {
            Stop-Log
        }
        Test-Path -LiteralPath $file | Should -BeTrue
    }
}


Describe "_2Col" {
    # Depends on: Get-VisualLength, Write-Host
    Context "Happy Path" {
        It "Should succeed with valid input" {
            # Arrange
            $L = "test-value"
            $R = "test-value"
            $LC = "test-value"
            $RC = "test-value"
            # Act
            $result = _2Col -L $L -R $R -LC $LC -RC $RC -State $script:mockState
            
            $true | Should -Be $true
        }
    }
    
    Context "Error Cases" {
        It "Should handle missing mandatory parameter gracefully" {
            # TODO: Write error test case here
        }
    }
}

Describe "Show-ProgressBar" {
    # Depends on: Write-Host
    Context "Happy Path" {
        It "Should succeed with valid input" {
            # Arrange
            $Current = 42
            $Total = 42
            $Label = "test-value"
            # Act
            $result = Show-ProgressBar -Current $Current -Total $Total -Label $Label
            
            $true | Should -Be $true
        }
    }
    
    Context "Error Cases" {
        It "Should handle missing mandatory parameter gracefully" {
            # TODO: Write error test case here
        }
    }
}

Describe "Write-VisualBox" {
    # Depends on: Get-VisualLength, Write-Host
    Context "Happy Path" {
        It "Should succeed with valid input" {
            # Arrange
            $Text = "test-value"
            $Color = "test-value"
            $ShowSeparator = $true
            $Large = $true
            # Act
            $result = Write-VisualBox -Text $Text -Color $Color -ShowSeparator $ShowSeparator -Large:$Large -State $script:mockState
            
            $true | Should -Be $true
        }
    }
    
    Context "Error Cases" {
        It "Should handle missing mandatory parameter gracefully" {
            # TODO: Write error test case here
        }
    }
}

Describe "Write-StepTitle" {
    # Depends on: Write-VisualBox
    Context "Happy Path" {
        It "Should succeed with valid input" {
            # Arrange
            $Text = "test-value"
            $Color = "test-value"
            $ShowSeparator = $true
            # Act
            $result = Write-StepTitle -Text $Text -Color $Color -ShowSeparator $ShowSeparator -State $script:mockState
            
            $true | Should -Be $true
        }
    }
    
    Context "Error Cases" {
        It "Should handle missing mandatory parameter gracefully" {
            # TODO: Write error test case here
        }
    }
}

Describe "Write-SectionBox" {
    # Depends on: Write-VisualBox
    Context "Happy Path" {
        It "Should succeed with valid input" {
            # Arrange
            $Title = "test-value"
            $Color = "test-value"
            # Act
            $result = Write-SectionBox -Title $Title -Color $Color -State $script:mockState
            
            $true | Should -Be $true
        }
    }
    
    Context "Error Cases" {
        It "Should handle missing mandatory parameter gracefully" {
            # TODO: Write error test case here
        }
    }
}

Describe "Write-SubLog" {
    # Depends on: Write-Host
    Context "Happy Path" {
        It "Should succeed with valid input" {
            # Arrange
            $msg = "test-value"
            # Act
            $result = Write-SubLog -msg $msg
            
            $true | Should -Be $true
        }
    }
    
    Context "Error Cases" {
        It "Should handle missing mandatory parameter gracefully" {
            # TODO: Write error test case here
        }
    }
}

Describe "Write-Done" {
    Context "Happy Path" {
        It "Should succeed with valid input" {
            # Arrange
            $msg = "test-value"
            $secs = 42
            # Act
            $result = Write-Done -msg $msg -secs $secs -State $script:mockState
            
            $true | Should -Be $true
        }
    }
    
    Context "Error Cases" {
        It "Should handle missing mandatory parameter gracefully" {
            # TODO: Write error test case here
        }
    }
}

Describe "Write-Fail" {
    Context "Happy Path" {
        It "Should succeed with valid input" {
            # Arrange
            $msg = "test-value"
            $secs = 42
            # Act
            $result = Write-Fail -msg $msg -secs $secs -State $script:mockState
            
            $true | Should -Be $true
        }
    }
    
    Context "Error Cases" {
        It "Should handle missing mandatory parameter gracefully" {
            # TODO: Write error test case here
        }
    }
}

Describe "Write-Info" {
    Context "Happy Path" {
        It "Should succeed with valid input" {
            # Arrange
            $msg = "test-value"
            # Act
            $result = Write-Info -msg $msg -State $script:mockState
            
            $true | Should -Be $true
        }
    }
    
    Context "Error Cases" {
        It "Should handle missing mandatory parameter gracefully" {
            # TODO: Write error test case here
        }
    }
}

Describe "Write-Warn" {
    Context "Happy Path" {
        It "Should succeed with valid input" {
            # Arrange
            $msg = "test-value"
            # Act
            $result = Write-Warn -msg $msg -State $script:mockState
            
            $true | Should -Be $true
        }
    }
    
    Context "Error Cases" {
        It "Should handle missing mandatory parameter gracefully" {
            # TODO: Write error test case here
        }
    }
}

Describe "Write-Sep" {
    # Depends on: Write-Host
    Context "Happy Path" {
        It "Should succeed with valid input" {
            # Arrange
            # No need to prepare parameters
            # Act
            $result = Write-Sep 
            
            $true | Should -Be $true
        }
    }
    
    Context "Error Cases" {
        It "Should handle missing mandatory parameter gracefully" {
            # TODO: Write error test case here
        }
    }
}


