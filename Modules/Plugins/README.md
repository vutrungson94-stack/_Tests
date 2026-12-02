# Modules/Plugins - gtest plugin directory

Drop custom adapter modules (`*.psm1`) here; `gtest.ps1` auto-imports every
`*.psm1` in this folder at startup (and in a target project's `plugins/` or
`gtest-plugins/` folder). Loading is gated by the `plugins` section of
`gtest.config.json`:

- `plugins.enabled` (bool) - `false` disables all plugin loading.
- `plugins.enabledPlugins` (string[]) - when non-empty, an allow-list of module
  base names (e.g. `ReferencePlugin`).
- `plugins.disabledPlugins` (string[]) - a deny-list of module base names.

## Plugin contract

A plugin module may export any subset of these commands (see
`Tests/PluginContract.Tests.ps1` and `Helpers/.../TestRunner.psm1`):

- `Get-CustomProjectType -ProjectDir <dir>` - return a project type string to
  claim the project, or `$null` to decline. Called from `Get-ProjectTestType`.
- `Invoke-PluginProjectTests -ProjectDir <dir> -Type <type> [-Coverage]` -
  return a result object (`ExitCode`, `Output`, `Counts`, `Coverage`,
  `Command`) or `$null` to decline. Called from `Invoke-ProjectTests` for
  unknown types.

`Test-GTestPlugin` accepts a module exporting at least one of the two commands.
An optional `plugin.json` (`{ "name": "...", "version": "1.2.3" }`) is validated
by `Test-PluginManifest` (semver `major.minor.patch`).

## Reference

`ReferencePlugin.psm1` is the canonical, inert example: it claims the
`reference` type only when a `.gtest-reference-plugin` marker file exists, so it
never affects real projects. Copy it as the starting point for a real adapter.