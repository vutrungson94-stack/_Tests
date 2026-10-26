# Android.Tests.ps1
BeforeAll {
    $ErrorActionPreference = 'Stop'
    $env:NON_INTERACTIVE = 'true'
    if (-not (Get-Command 'Register-TempFile' -ErrorAction SilentlyContinue)) { New-Item -Path "function:global:Register-TempFile" -Value { return @() } -Force | Out-Null }
    if (-not (Get-Command 'Select-String' -ErrorAction SilentlyContinue)) { New-Item -Path "function:global:Select-String" -Value { return @() } -Force | Out-Null }
    if (-not (Get-Command 'Write-Log' -ErrorAction SilentlyContinue)) { New-Item -Path "function:global:Write-Log" -Value { return @() } -Force | Out-Null }
    New-Item -ItemType Directory -Path (Join-Path $TestDrive 'mock-JavaSdk') -Force | Out-Null

    # ── Auto-inject mock config (Suppress Warnings) ──────────────────────────
    $global:SDK_Config = @{
        'Dotnet'  = @{ Label = '.NET SDK'; Exe = 'dotnet'; Bin = '.'; GetHome = { param($p) return $p }; SetEnv = { param($h) }; EnvHome = { return $null }; DirectoryPatterns = @('*dotnet*'); ExeRelativePath = 'dotnet'; PriorityPaths = { return @() } };
        'JDK'     = @{ Label = 'Java JDK'; Exe = 'javac'; Bin = 'bin'; GetHome = { param($p) return $p }; SetEnv = { param($h) }; EnvHome = { return $null }; DirectoryPatterns = @('*jdk*', '*jre*'); ExeRelativePath = 'bin/javac'; PriorityPaths = { return @() } };
        'Android' = @{ Label = 'Android SDK'; Exe = 'adb'; Bin = 'platform-tools'; GetHome = { param($p) return $p }; SetEnv = { param($h) }; EnvHome = { return $null }; DirectoryPatterns = @('*android*', '*sdk*'); ExeRelativePath = 'platform-tools/adb'; PriorityPaths = { return @() } }
    }

    $global:GState = [PSCustomObject]@{
        StartTime      = Get-Date
        WorkingDir     = (Get-Location).Path
        ScriptRoot     = $PSScriptRoot
        OS             = if ($IsWindows) { 'Windows' } elseif ($IsMacOS) { 'MacOS' } else { 'Linux' }
        TempFiles      = New-Object 'System.Collections.Generic.List[string]'
        IsCI           = $false
        NonInteractive = $true
        LogLevel       = 2
        Colors         = @{ Gray='DarkGray'; Cyan='Cyan'; Warn='Yellow'; Err='Red'; Succ='Green'; White='White' }
        JavaSdk             = Join-Path $TestDrive 'mock-JavaSdk'
    }
    
    $searchDir = $PSScriptRoot; $projRoot = $null
    
    # Wrap the (Test-Path) command in parentheses inside the while loop to avoid PowerShell mistaking -or for a parameter
    while (-not [string]::IsNullOrWhiteSpace($searchDir) -and $searchDir.Length -gt 3) {
        if (((Test-Path (Join-Path $searchDir ".git"))) -or (Get-ChildItem $searchDir -Filter "*.sln" -EA Ignore) -or (Get-ChildItem $searchDir -Filter "package.json" -EA Ignore)) { $projRoot = $searchDir; break }
        $parent = Split-Path $searchDir -Parent; if ($parent -eq $searchDir) { break }; $searchDir = $parent
    }
    
    if ($projRoot) {
        $sourceBaseName = [System.IO.Path]::GetFileNameWithoutExtension("../../_Build/Modules/Android.psm1")
        Get-ChildItem -Path $projRoot -Filter "*.psm1" -Recurse -ErrorAction SilentlyContinue |
            Where-Object { $_.FullName -notmatch '[\\/](node_modules|\.git|_Tests|Tests|obj|bin)[\\/]' -and $_.BaseName -ne $sourceBaseName } |
            ForEach-Object { try { Import-Module $_.FullName -Force -Global -ErrorAction Stop } catch {} }
    }
    $script:sourceFile = Join-Path $PSScriptRoot "../../_Build/Modules/Android.psm1"
    if (Test-Path $script:sourceFile) { Import-Module $script:sourceFile -Force -Global -ErrorAction Stop } else { throw "Source file not found: $script:sourceFile" }
}
Describe "Find-AndroidKeystore" {
    # ⚠️ File I/O detected - Use $TestDrive to isolate data
    # Depends on: ForEach-Object, Get-ChildItem, Get-Content, Join-Path, Select-Object, Test-Path, Where-Object, Write-Log

    BeforeAll {
        Mock -CommandName 'Write-Log' -MockWith { return @() }
    }
    Context "Happy Path" {
        It "Should succeed with valid input" {
            # Arrange
            $projectDir = Join-Path $TestDrive "test-projectDir"
            New-Item -ItemType Directory -Path $projectDir -Force | Out-Null
            
            # ✅ ADD THESE 2 LINES: Create a virtual keystore file so Find-AndroidKeystore can find it
            $keystoreFile = Join-Path $projectDir "debug.keystore"
            New-Item -ItemType File -Path $keystoreFile -Force | Out-Null

            # Act
            $result = Find-AndroidKeystore -State $global:GState -projectDir $projectDir

            # Assert
            $result | Should -Not -BeNullOrEmpty
            $result.Path | Should -Be $keystoreFile # Verify returned path is correct
        }
    }

    Context "Error Cases" {
        It "Should handle missing mandatory parameter gracefully" {
            # TODO: Write error test case here
        }
    }
}

Describe 'New-DebugKeystore' {
    It 'is exported by the Android module with its documented parameter surface' {
        $cmd = Get-Command -Name 'New-DebugKeystore' -Module 'Android' -ErrorAction SilentlyContinue
        $cmd | Should -Not -BeNullOrEmpty -Because "'New-DebugKeystore' is part of the Android public API"

        foreach ($p in @('State', 'ProjectDir')) { $cmd.Parameters.Keys | Should -Contain $p }
    }
}



Describe "Get-LauncherActivity" {
    # ⚠️ File I/O detected - Use $TestDrive to isolate data
    # Depends on: Select-String, Write-Log

    BeforeAll {
        Mock -CommandName 'Select-String' -MockWith { return @() }
        Mock -CommandName 'Write-Log' -MockWith { return @() }
    }
    Context "Happy Path" {
        It "Should succeed with valid input" {
            # Arrange
            $AdbPath = Join-Path $TestDrive "fake-AdbPath.ps1"
            Set-Content -Path $AdbPath -Value 'Write-Output "mock output line"'
            $Device = "test-value"
            $AppId = "test-value"
            # Note: $TestDrive auto-cleans after each test

            # Act
            $result = Get-LauncherActivity -State $global:GState -AdbPath $AdbPath -Device $Device -AppId $AppId

            $result | Should -Not -BeNullOrEmpty
        }
    }

    Context "Error Cases" {
        It "Should handle missing mandatory parameter gracefully" {
            # TODO: Write error test case here
        }
    }
}



