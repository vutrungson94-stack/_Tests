# Shared helper: Find-ProjectRoot
# Single source of truth for both MkTest.ps1 and Tester.ps1.
function Find-ProjectRoot {
    param([string]$StartPath)
    $fileMarkers = @('.git', '*.sln', 'package.json', 'build.gradle', 'build.gradle.kts',
                     'pubspec.yaml', 'pyproject.toml', 'setup.py', 'Cargo.toml',
                     'CMakeLists.txt', 'Makefile', 'go.mod', 'pom.xml')
    $buildDirNames = @('_Build', 'build', 'Build', 'dist', 'bin', 'obj',
                       'publish', 'out', 'output', 'Tools', 'tools', 'src', 'Src', '_Tests')
    $dir = if (Test-Path $StartPath -PathType Container) { $StartPath } else { Split-Path $StartPath -Parent }
    if ([string]::IsNullOrWhiteSpace($dir)) { return $null }
    while (-not [string]::IsNullOrWhiteSpace($dir) -and $dir.Length -gt 3) {
        $dirLeaf = Split-Path $dir -Leaf
        if ($dirLeaf -notin $buildDirNames) {
            foreach ($marker in $fileMarkers) {
                if (Get-ChildItem -Path $dir -Filter $marker -ErrorAction SilentlyContinue) { return $dir }
            }
        }
        $parent = Split-Path $dir -Parent
        if ([string]::IsNullOrWhiteSpace($parent) -or $parent -eq $dir) { break }
        $dir = $parent
    }
    return $null
}