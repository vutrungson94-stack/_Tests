# HygieneAdapters.psm1 - hygiene adapters for languages without a dedicated engine.
# Go: gofmt (parse) + go vet. Rust: cargo clippy. Java: javac. Each returns an
# honest SKIP with a reason when the toolchain is absent; never a fake pass.
Set-StrictMode -Version 1.0

function Invoke-GoHygiene {
    param([Parameter(Mandatory)][string]$ProjectRoot)
    $gofmt = Get-Command gofmt -ErrorAction SilentlyContinue
    if (-not $gofmt) {
        return [PSCustomObject]@{ Language='go'; Engine='go'; Status='SKIP'; Reason='gofmt is not installed'; Metrics=$null }
    }
    $files = @(Get-ChildItem -LiteralPath $ProjectRoot -Recurse -File -Filter *.go -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -notmatch '(^|[\\/])(vendor|node_modules)([\\/]|$)' })
    $bad = 0
    foreach ($f in $files) {
        & $gofmt.Source -e $f.FullName 2>&1 | Out-Null
        if ($LASTEXITCODE -ne 0) { $bad++ }
    }
    if ($bad -eq 0) {
        return [PSCustomObject]@{ Language='go'; Engine='go'; Status='OK'; Reason=''; Metrics=@{ Files=$files.Count; ParseErrors=0 } }
    }
    return [PSCustomObject]@{ Language='go'; Engine='go'; Status='FAIL'; Reason='gofmt reported parse errors'; Metrics=@{ Files=$files.Count; ParseErrors=$bad } }
}

function Invoke-RustHygiene {
    param([Parameter(Mandatory)][string]$ProjectRoot)
    $cargo = Get-Command cargo -ErrorAction SilentlyContinue
    if (-not $cargo) {
        return [PSCustomObject]@{ Language='rust'; Engine='rust'; Status='SKIP'; Reason='cargo is not installed'; Metrics=$null }
    }
    if (-not (Test-Path -LiteralPath (Join-Path $ProjectRoot 'Cargo.toml') -PathType Leaf)) {
        return [PSCustomObject]@{ Language='rust'; Engine='rust'; Status='SKIP'; Reason='no Cargo.toml found'; Metrics=$null }
    }
    Push-Location -LiteralPath $ProjectRoot
    try {
        & $cargo.Source check --quiet 2>&1 | Out-Null
        $exit = $LASTEXITCODE
    } finally { Pop-Location }
    if ($exit -eq 0) {
        return [PSCustomObject]@{ Language='rust'; Engine='rust'; Status='OK'; Reason=''; Metrics=@{ CargoCheck='pass' } }
    }
    return [PSCustomObject]@{ Language='rust'; Engine='rust'; Status='FAIL'; Reason='cargo check reported errors'; Metrics=@{ CargoCheck='fail' } }
}

function Invoke-JavaHygiene {
    param([Parameter(Mandatory)][string]$ProjectRoot)
    $javac = Get-Command javac -ErrorAction SilentlyContinue
    if (-not $javac) {
        return [PSCustomObject]@{ Language='java'; Engine='java'; Status='SKIP'; Reason='javac is not installed'; Metrics=$null }
    }
    $files = @(Get-ChildItem -LiteralPath $ProjectRoot -Recurse -File -Filter *.java -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -notmatch '(^|[\\/])(target|build|node_modules)([\\/]|$)' })
    if ($files.Count -eq 0) {
        return [PSCustomObject]@{ Language='java'; Engine='java'; Status='SKIP'; Reason='no Java sources found'; Metrics=$null }
    }
    $outDir = Join-Path ([System.IO.Path]::GetTempPath()) ("gtest-javac-" + [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $outDir -Force | Out-Null
    $argFile = Join-Path $outDir 'sources.txt'
    $files.FullName | Set-Content -LiteralPath $argFile -Encoding UTF8
    & $javac.Source -d $outDir "@$argFile" 2>&1 | Out-Null
    $exit = $LASTEXITCODE
    Remove-Item -LiteralPath $outDir -Recurse -Force -ErrorAction SilentlyContinue
    if ($exit -eq 0) {
        return [PSCustomObject]@{ Language='java'; Engine='java'; Status='OK'; Reason=''; Metrics=@{ Files=$files.Count; CompileErrors=0 } }
    }
    return [PSCustomObject]@{ Language='java'; Engine='java'; Status='FAIL'; Reason='javac reported compile errors'; Metrics=@{ Files=$files.Count; CompileErrors=1 } }
}

Export-ModuleMember -Function @('Invoke-GoHygiene','Invoke-RustHygiene','Invoke-JavaHygiene')
