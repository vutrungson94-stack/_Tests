# MkTest Plugin System

Custom analyzers can be added as PowerShell scripts in this directory.

## Plugin Structure

Each plugin should:
1. Be a PowerShell script (.ps1)
2. Accept parameters: FilePath (string)
3. Return a custom object with:
   - `items`: Array of testable items (functions, classes, etc.)
   - Each item should have: `name` (string), `kind` (string)

## Example Plugin

```powershell
param(
    [Parameter(Mandatory)]
    [string]$FilePath
)

$content = Get-Content $FilePath -Raw -ErrorAction SilentlyContinue
if (-not $content) { return $null }

$items = @()

# Your custom analysis logic here
# ...

return [PSCustomObject]@{ items = $items }
```

## Registration

Plugins are automatically loaded from this directory. To register a custom language:
1. Add your plugin script here
2. Configure it in .mktest.yml under `customAnalyzers`
