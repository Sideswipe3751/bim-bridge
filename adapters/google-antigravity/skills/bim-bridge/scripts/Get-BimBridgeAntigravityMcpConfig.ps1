[CmdletBinding()]
param(
    [ValidateSet('Installed', 'Dev', 'Both')]
    [string]$Mode = 'Installed',
    [string]$PythonPath
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

$installedLauncher = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot 'Start-BimBridgeAntigravityMcp.ps1'))
$devLauncher = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot 'Start-BimBridgeAntigravityDevMcp.ps1'))

if ($Mode -in @('Installed', 'Both') -and -not (Test-Path -LiteralPath $installedLauncher -PathType Leaf)) {
    throw "Google Antigravity BIM Bridge installed launcher is missing: $installedLauncher"
}
if ($Mode -in @('Dev', 'Both') -and -not (Test-Path -LiteralPath $devLauncher -PathType Leaf)) {
    throw "Google Antigravity BIM Bridge development launcher is missing: $devLauncher"
}

$servers = [ordered]@{}

if ($Mode -in @('Installed', 'Both')) {
    $servers['bim-bridge'] = [ordered]@{
        command = 'powershell.exe'
        args = @('-NoLogo', '-NoProfile', '-NonInteractive', '-File', $installedLauncher)
    }
}

if ($Mode -in @('Dev', 'Both')) {
    $devArgs = @('-NoLogo', '-NoProfile', '-NonInteractive', '-File', $devLauncher)
    if ($PythonPath) {
        $devArgs += @('-PythonPath', [IO.Path]::GetFullPath($PythonPath))
    }
    $servers['bim-bridge-dev'] = [ordered]@{
        command = 'powershell.exe'
        args = $devArgs
    }
}

[ordered]@{
    mcpServers = $servers
} | ConvertTo-Json -Depth 8
