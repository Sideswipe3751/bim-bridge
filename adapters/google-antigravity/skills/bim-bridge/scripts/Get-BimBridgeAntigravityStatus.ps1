[CmdletBinding()]
param(
    [string]$StateRoot,
    [string]$AntigravityConfigRoot,
    [string]$SourceRoot
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

function Get-Sha256([string]$Path) {
    $stream = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
    try {
        $sha = [Security.Cryptography.SHA256]::Create()
        try { $bytes = $sha.ComputeHash($stream) } finally { $sha.Dispose() }
    } finally {
        $stream.Dispose()
    }
    return ([BitConverter]::ToString($bytes) -replace '-', '')
}

function Get-RecordedHash($State, [string]$Path) {
    foreach ($file in @($State.files)) {
        if ($file.path -and [IO.Path]::GetFullPath([string]$file.path) -eq $Path) {
            return [string]$file.sha256
        }
    }
    return $null
}

if (-not $StateRoot) {
    $StateRoot = Join-Path ([Environment]::GetFolderPath([Environment+SpecialFolder]::LocalApplicationData)) 'BIM Bridge'
}
$StateRoot = [IO.Path]::GetFullPath($StateRoot)
$statePath = Join-Path $StateRoot 'install-state.json'

if (-not $AntigravityConfigRoot) {
    $AntigravityConfigRoot = Join-Path ([Environment]::GetFolderPath([Environment+SpecialFolder]::UserProfile)) '.gemini\config'
}
$AntigravityConfigRoot = [IO.Path]::GetFullPath($AntigravityConfigRoot)
$mcpConfigPath = Join-Path $AntigravityConfigRoot 'mcp_config.json'
$appConfigPath = Join-Path $AntigravityConfigRoot 'config.json'

if (-not $SourceRoot) {
    $SourceRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))))
}
$SourceRoot = [IO.Path]::GetFullPath($SourceRoot)

# Inspect Antigravity MCP config read-only.
$configuredServers = @()
$mcpConfigError = $null
if (Test-Path -LiteralPath $mcpConfigPath -PathType Leaf) {
    $rawMcp = Get-Content -LiteralPath $mcpConfigPath -Raw
    if (-not [string]::IsNullOrWhiteSpace($rawMcp)) {
        try {
            $parsedMcp = $rawMcp | ConvertFrom-Json
            if ($parsedMcp -and $parsedMcp.PSObject.Properties['mcpServers'] -and $parsedMcp.mcpServers) {
                $configuredServers = @($parsedMcp.mcpServers.PSObject.Properties | ForEach-Object { $_.Name } | Sort-Object)
            }
        } catch {
            $mcpConfigError = $_.Exception.Message
        }
    }
}

$antigravityDetected = (Test-Path -LiteralPath $AntigravityConfigRoot -PathType Container) -or
    (Test-Path -LiteralPath $appConfigPath -PathType Leaf) -or
    (Test-Path -LiteralPath $mcpConfigPath -PathType Leaf)

# Inspect installed BIM Bridge Host state read-only.
$state = $null
$stateError = $null
if (Test-Path -LiteralPath $statePath -PathType Leaf) {
    try { $state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json }
    catch { $stateError = $_.Exception.Message }
}
if ($state -and $state.schemaVersion -ne 4) {
    $stateError = 'Unsupported BIM Bridge install-state schema.'
}

$missingFiles = New-Object System.Collections.ArrayList
$changedFiles = New-Object System.Collections.ArrayList
$criticalFiles = @()
if ($state -and -not $stateError) {
    foreach ($property in @('launcher', 'python', 'localMcpServer', 'files')) {
        $value = $state.PSObject.Properties[$property]
        if (-not $value -or $null -eq $value.Value -or
            ($property -ne 'files' -and [string]::IsNullOrWhiteSpace([string]$value.Value))) {
            $stateError = "BIM Bridge install state is missing '$property'."
            break
        }
        if ($property -eq 'files') { continue }
        $criticalFiles += [IO.Path]::GetFullPath([string]$value.Value)
    }
}

if (-not $stateError) {
    foreach ($path in $criticalFiles) {
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            [void]$missingFiles.Add($path)
            continue
        }
        $expectedHash = Get-RecordedHash $state $path
        if ([string]::IsNullOrWhiteSpace($expectedHash) -or $expectedHash -notmatch '^[A-Fa-f0-9]{64}$') {
            [void]$changedFiles.Add($path)
            continue
        }
        if ((Get-Sha256 $path) -ne $expectedHash.ToUpperInvariant()) {
            [void]$changedFiles.Add($path)
        }
    }
}

# Compare installed Host runtime modules against checkout dev capabilities (read-only).
$hostRuntimeDir = $null
$hostHasProjectTools = $false
$hostHasCoordination = $false
$hostHasFamilySessions = $false
if ($state -and -not $stateError -and $state.localMcpServer) {
    $hostRuntimeDir = Join-Path (Split-Path -Parent ([IO.Path]::GetFullPath([string]$state.localMcpServer))) 'runtime\aec_runtime'
    $hostHasProjectTools = Test-Path -LiteralPath (Join-Path $hostRuntimeDir 'project_tools.py') -PathType Leaf
    $hostHasCoordination = Test-Path -LiteralPath (Join-Path $hostRuntimeDir 'coordination.py') -PathType Leaf
    $hostHasFamilySessions = Test-Path -LiteralPath (Join-Path $hostRuntimeDir 'family_sessions.py') -PathType Leaf
}

$checkoutMcpServer = Join-Path $SourceRoot 'plugins\aec-codex\mcp-server\aec_mcp_server.py'
$checkoutRuntimeRoot = Join-Path $SourceRoot 'runtime'
$checkoutHasProjectTools = Test-Path -LiteralPath (Join-Path $checkoutRuntimeRoot 'aec_runtime\project_tools.py') -PathType Leaf
$checkoutHasCoordination = Test-Path -LiteralPath (Join-Path $checkoutRuntimeRoot 'aec_runtime\coordination.py') -PathType Leaf
$checkoutHasFamilySessions = Test-Path -LiteralPath (Join-Path $checkoutRuntimeRoot 'aec_runtime\family_sessions.py') -PathType Leaf

$devRuntimeRequiredForProjectLifecycle = ($checkoutHasProjectTools -and -not $hostHasProjectTools)

# Read-only process observation (never interacts with Revit or AutoCAD).
$runningAutodesk = @()
foreach ($process in @(Get-Process -Name Revit,acad -ErrorAction SilentlyContinue)) {
    $runningAutodesk += [ordered]@{
        name = $process.ProcessName
        processId = $process.Id
        title = $process.MainWindowTitle
    }
}

$status = 'healthy'
$recommendedAction = 'none'
if (-not $antigravityDetected) {
    $status = 'antigravity_config_not_found'
    $recommendedAction = 'configure_antigravity'
} elseif ($mcpConfigError) {
    $status = 'invalid_mcp_config'
    $recommendedAction = 'repair_antigravity_mcp_config'
} elseif (-not $state) {
    $status = if ($stateError) { 'needs_repair' } else { 'not_installed' }
    $recommendedAction = if ($stateError) { 'repair_host' } else { 'install_host' }
} elseif ($stateError -or $missingFiles.Count -gt 0 -or $changedFiles.Count -gt 0) {
    $status = 'needs_repair'
    $recommendedAction = 'repair_host'
}

[ordered]@{
    schemaVersion = 1
    adapter = 'google-antigravity'
    status = $status
    recommendedAction = $recommendedAction
    antigravity = [ordered]@{
        detected = $antigravityDetected
        configRoot = $AntigravityConfigRoot
        mcpConfigPath = $mcpConfigPath
        mcpConfigError = $mcpConfigError
        configuredServers = $configuredServers
    }
    host = [ordered]@{
        statePath = $statePath
        installedVersion = if ($state) { [string]$state.version } else { $null }
        stateSchemaVersion = if ($state) { $state.schemaVersion } else { $null }
        stateError = $stateError
        launcher = if ($state) { [string]$state.launcher } else { $null }
        python = if ($state) { [string]$state.python } else { $null }
        localMcpServer = if ($state) { [string]$state.localMcpServer } else { $null }
        missingFiles = @($missingFiles)
        changedFiles = @($changedFiles)
        hasProjectTools = $hostHasProjectTools
        hasCoordination = $hostHasCoordination
        hasFamilySessions = $hostHasFamilySessions
    }
    devCheckout = [ordered]@{
        sourceRoot = $SourceRoot
        mcpServerExists = (Test-Path -LiteralPath $checkoutMcpServer -PathType Leaf)
        runtimeExists = (Test-Path -LiteralPath (Join-Path $checkoutRuntimeRoot 'aec_runtime\__init__.py') -PathType Leaf)
        hasProjectTools = $checkoutHasProjectTools
        hasCoordination = $checkoutHasCoordination
        hasFamilySessions = $checkoutHasFamilySessions
        recommendedForProjectLifecycle = $devRuntimeRequiredForProjectLifecycle
    }
    runningAutodesk = $runningAutodesk
} | ConvertTo-Json -Depth 8
