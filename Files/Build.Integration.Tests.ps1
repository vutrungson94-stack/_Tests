BeforeAll {
    $ErrorActionPreference = 'Stop'
    $ProjectRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    $Csproj = Get-ChildItem $ProjectRoot -Filter *.csproj -Recurse | Select-Object -First 1
    if (-not $Csproj) { Write-Warning "No .csproj found at $ProjectRoot" }

    $DotnetExe = $null
    $userRoot = [Environment]::GetEnvironmentVariable('DOTNET_ROOT', 'User')
    $machineRoot = [Environment]::GetEnvironmentVariable('DOTNET_ROOT', 'Machine')
    $dotnetCmd = (Get-Command dotnet -ErrorAction SilentlyContinue).Source
    foreach ($c in @($userRoot, $machineRoot, $dotnetCmd)) {
        if (-not $c) { continue }
        if (Test-Path $c -PathType Leaf) { $DotnetExe = $c; break }
        $exe = Join-Path $c 'dotnet.exe'
        if (Test-Path $exe -PathType Leaf) { $DotnetExe = $exe; break }
    }

    $SdkVersion = if ($DotnetExe) { $v = & $DotnetExe --version 2>&1; "$v".Trim() } else { $null }
    $Tfm = if ($Csproj) {
        try {
            $xml = [System.Xml.XmlDocument]::new(); $xml.Load($Csproj.FullName)
            $tfm = $xml.SelectSingleNode('//TargetFramework')
            if (-not $tfm) { $tfm = $xml.SelectSingleNode('//TargetFrameworks') }
            if ($tfm) { $tfm.InnerText.Trim() } else { 'net10.0' }
        } catch { 'net10.0' }
    } else { $null }

    Write-Host "[Integration] Project: $($Csproj.Name)" -ForegroundColor DarkGray
    Write-Host "[Integration] SDK: $SdkVersion" -ForegroundColor DarkGray
    Write-Host "[Integration] TFM: $Tfm" -ForegroundColor DarkGray
    Write-Host "[Integration] Dotnet: $DotnetExe" -ForegroundColor DarkGray
}

Describe 'Build — integration' {
    It 'finds the .csproj' {
        $Csproj | Should -Not -BeNullOrEmpty
    }

    It 'has .NET SDK available' {
        if (-not $Csproj) { Set-ItResult -Skipped -Because 'no project file'; return }
        $DotnetExe | Should -Not -BeNullOrEmpty
        $SdkVersion | Should -Not -BeNullOrEmpty
    }

    It 'dotnet build succeeds' {
        if (-not $Csproj) { Set-ItResult -Skipped -Because 'no project file'; return }
        if (-not $DotnetExe) { Set-ItResult -Skipped -Because 'no .NET SDK found'; return }

        $output = & $DotnetExe build $Csproj.FullName --nologo -v q 2>&1
        $exitCode = $LASTEXITCODE
        if ($exitCode -ne 0) {
            $errorLines = $output | Where-Object { $_ -match 'error ' }
            Write-Host "--- Build errors ---" -ForegroundColor Red
            $errorLines | ForEach-Object { Write-Host $_ -ForegroundColor Red }
            Write-Host "--- end ---" -ForegroundColor Red
        }
        $exitCode | Should -Be 0
    }
}
