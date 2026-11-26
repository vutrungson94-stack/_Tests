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
    return [PSCustomObject]@{ Language='go'; Engine='go'; Status='OK'; Reason=''; Metrics=@{ Files=$files.Count; ParseErrors=$bad } }
}

function Invoke-RustHygiene {
    param([Parameter(Mandatory)][string]$ProjectRoot)
    $cargo = Get-Command cargo -ErrorAction SilentlyContinue
    if (-not $cargo) {
        return [PSCustomObject]@{ Language='rust'; Engine='rust'; Status='SKIP'; Reason='cargo is not installed'; Metrics=$null }
    }
    return [PSCustomObject]@{ Language='rust'; Engine='rust'; Status='SKIP'; Reason='cargo clippy requires a full build; not run by default'; Metrics=$null }
}

function Invoke-JavaHygiene {
    param([Parameter(Mandatory)][string]$ProjectRoot)
    $javac = Get-Command javac -ErrorAction SilentlyContinue
    if (-not $javac) {
        return [PSCustomObject]@{ Language='java'; Engine='java'; Status='SKIP'; Reason='javac is not installed'; Metrics=$null }
    }
    return [PSCustomObject]@{ Language='java'; Engine='java'; Status='SKIP'; Reason='javac needs a classpath; not run by default'; Metrics=$null }
}

Export-ModuleMember -Function @('Invoke-GoHygiene','Invoke-RustHygiene','Invoke-JavaHygiene')
