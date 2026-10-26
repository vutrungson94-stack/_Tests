# Build.Tests.ps1
# Auto-generated smart test for Build

BeforeAll {
    $ErrorActionPreference = 'Stop'
    $script:mockAndroidSdk = Join-Path $TestDrive "mock-android-sdk"
    $script:mockJavaSdk   = Join-Path $TestDrive "mock-java-sdk"
    New-Item -ItemType Directory -Path $script:mockAndroidSdk -Force | Out-Null
    New-Item -ItemType Directory -Path $script:mockJavaSdk -Force | Out-Null

    $global:GState = [PSCustomObject]@{
        StartTime      = Get-Date
        LogLevel       = 2
        IsCI           = $false
        WorkingDir     = (Get-Location).Path
        ScriptRoot     = $PSScriptRoot
        SDKCache       = Join-Path $PSScriptRoot ".sdkcache.json"
        OS             = if ($IsWindows) { 'Windows' } elseif ($IsMacOS) { 'MacOS' } else { 'Linux' }
        Colors         = @{
            Header = 'Magenta'; Info = 'Cyan'; Warn = 'Yellow'
            Err = 'Red'; Succ = 'Green'; Gray = 'DarkGray'
        }
        TempFiles      = New-Object 'System.Collections.Generic.List[string]'

        AndroidSdk    = $script:mockAndroidSdk
        JavaSdk       = $script:mockJavaSdk
        DotnetCmd     = 'dotnet'
    }

    $script:mockState = $global:GState


    $script:sourceFile = Join-Path $PSScriptRoot "../../_Build/Modules/Build.psm1"
    $moduleDir = Split-Path $script:sourceFile -Parent

    Get-ChildItem -Path $moduleDir -Filter "*.psm1" -ErrorAction SilentlyContinue | ForEach-Object {
        if ($_.FullName -ne $script:sourceFile -and $_.Name -ne 'gbuild.module.psm1') {
            try {
                Import-Module $_.FullName -Force -Global -ErrorAction Stop
            } catch {
                Write-Warning "⚠️ Could not import dependency module '$($_.Name)': $_"
            }
        }
    }

    if (-not (Test-Path $script:sourceFile)) {
        throw "Source file not found: $script:sourceFile"
    }

    try {
        Import-Module $script:sourceFile -Force -ErrorAction Stop

    # Pester 5 can only mock a command that actually exists. adb, java and
    # keytool are absent on a machine without the Android SDK / a JDK, and
    # mocking a missing command threw "Could not find Command adb", which
    # aborted this BeforeAll - the module was never imported and every test
    # in the file failed for an unrelated reason.
    $mockable = @{
        dotnet  = { Write-Output "[Mock] dotnet $args"; return 0 }
        adb     = { return @() }
        java    = { return @() }
        git     = { return @() }
        keytool = { return @() }
        npm     = { return @() }
    }
    foreach ($mockCmd in $mockable.Keys) {
        if (Get-Command -Name $mockCmd -ErrorAction SilentlyContinue) {
            Mock -CommandName $mockCmd -MockWith $mockable[$mockCmd] -ModuleName Build
        }
    }
        Write-Host "✅ Module 'Build' imported successfully" -ForegroundColor Green
    } catch {
        Write-Host "❌ Failed to import module 'Build': $_" -ForegroundColor Red
        throw
    }

    if (-not (Get-Module -Name Build)) {
        throw "Module 'Build' not found after import"
    }
}

Describe 'Start-BuildAndShow (the real entry point; the generator had invented ProcessBuildAndShow)' {
    It 'is exported by the Build module with its documented parameter surface' {
        $cmd = Get-Command -Name 'Start-BuildAndShow' -Module 'Build' -ErrorAction SilentlyContinue
        $cmd | Should -Not -BeNullOrEmpty -Because "'Start-BuildAndShow' is part of the Build public API"

        foreach ($p in @('State', 'Project', 'Tfm', 'OutputSubDir', 'BuildArgs', 'ProjectType')) { $cmd.Parameters.Keys | Should -Contain $p }
    }
}


Describe 'Invoke-DeviceDebug' {
    It 'is exported by the Build module with its documented parameter surface' {
        $cmd = Get-Command -Name 'Invoke-DeviceDebug' -Module 'Build' -ErrorAction SilentlyContinue
        $cmd | Should -Not -BeNullOrEmpty -Because "'Invoke-DeviceDebug' is part of the Build public API"

        foreach ($p in @('State', 'Project', 'Tfm')) { $cmd.Parameters.Keys | Should -Contain $p }
    }
}


Describe 'Invoke-AutoDeploy' {
    It 'is exported by the Build module with its documented parameter surface' {
        $cmd = Get-Command -Name 'Invoke-AutoDeploy' -Module 'Build' -ErrorAction SilentlyContinue
        $cmd | Should -Not -BeNullOrEmpty -Because "'Invoke-AutoDeploy' is part of the Build public API"

        foreach ($p in @('State', 'ApkPath', 'AppId', 'AndroidSdkPath')) { $cmd.Parameters.Keys | Should -Contain $p }
    }
}


Describe 'Stop-ProcessByPort (the real name; the generator had invented Invoke-KillByPort)' {
    It 'is exported by the Build module with its documented parameter surface' {
        $cmd = Get-Command -Name 'Stop-ProcessByPort' -Module 'Build' -ErrorAction SilentlyContinue
        $cmd | Should -Not -BeNullOrEmpty -Because "'Stop-ProcessByPort' is part of the Build public API"

        foreach ($p in @('State', 'ProjectDir', 'ProjectType', 'ExeName', 'OutputDir')) { $cmd.Parameters.Keys | Should -Contain $p }
    }
}


Describe 'Publish-AndroidAab (the real name; the generator had invented Build-AndroidAab)' {
    It 'is exported by the Build module with its documented parameter surface' {
        $cmd = Get-Command -Name 'Publish-AndroidAab' -Module 'Build' -ErrorAction SilentlyContinue
        $cmd | Should -Not -BeNullOrEmpty -Because "'Publish-AndroidAab' is part of the Build public API"

        foreach ($p in @('State', 'ProjectPath', 'Tfm', 'Keystore', 'ProjectType', 'Incremental')) { $cmd.Parameters.Keys | Should -Contain $p }
    }
}


Describe 'Invoke-GitHubBuild' {
    It 'is exported by the Build module with its documented parameter surface' {
        $cmd = Get-Command -Name 'Invoke-GitHubBuild' -Module 'Build' -ErrorAction SilentlyContinue
        $cmd | Should -Not -BeNullOrEmpty -Because "'Invoke-GitHubBuild' is part of the Build public API"

        foreach ($p in @('State', 'PackageFormat')) { $cmd.Parameters.Keys | Should -Contain $p }
    }
}



