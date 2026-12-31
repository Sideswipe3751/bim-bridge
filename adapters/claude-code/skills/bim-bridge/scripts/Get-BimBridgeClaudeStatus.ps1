[CmdletBinding()]
param(
    [string]$StateRoot,
    [string]$RoamingRoot,
    [string]$ClaudeVersionOverride,
    [string]$ClaudeCommandOverride
)

# Read-only BIM Bridge status probe for the Claude Code adapter.
#
# Reports the neutral Host install state, critical-file integrity, Revit add-in
# manifests, credential-free connector descriptor evidence, and running Autodesk
# processes as one JSON object. It never writes, installs, repairs, or edits Claude
# Code configuration, and it never reads connector tokens.

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

$expectedHostVersion = '2.0.0-alpha.4'

function Get-Sha256([string]$Path) {
    $stream = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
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

function Find-ClaudeCode {
    # Informational only: when this probe runs from Claude Code, Claude Code is by
    # definition present even if its CLI is not on PATH (desktop app, IDE host).
    if ($ClaudeVersionOverride) {
        return [ordered]@{
            command = if ($ClaudeCommandOverride) { $ClaudeCommandOverride } else { 'claude.exe' }
            version = $ClaudeVersionOverride
        }
    }
    $candidates = New-Object System.Collections.ArrayList
    $command = Get-Command claude -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($command) {
        $path = if ($command.Path) { [string]$command.Path } else { [string]$command.Source }
        if ([IO.Path]::GetExtension($path) -ieq '.ps1') {
            $cmdShim = [IO.Path]::ChangeExtension($path, '.cmd')
            if (Test-Path -LiteralPath $cmdShim -PathType Leaf) { $path = $cmdShim }
        }
        [void]$candidates.Add($path)
    }
    $profileRoot = [Environment]::GetFolderPath([Environment+SpecialFolder]::UserProfile)
    [void]$candidates.Add((Join-Path $profileRoot '.local\bin\claude.exe'))
    foreach ($candidate in $candidates) {
        if (-not $candidate -or -not (Test-Path -LiteralPath $candidate -PathType Leaf)) { continue }
        $version = $null
        try { $version = [string]@(& $candidate --version 2>$null)[0] } catch { $version = $null }
        return [ordered]@{ command = $candidate; version = $version }
    }
    return $null
}

function Get-DescriptorEvidence([string]$Directory) {
    if (-not (Test-Path -LiteralPath $Directory -PathType Container)) {
        return [ordered]@{ path = $Directory; exists = $false; descriptorCount = 0; newestUtc = $null }
    }
    $files = @(Get-ChildItem -LiteralPath $Directory -File -Filter '*.json' -ErrorAction SilentlyContinue)
    $newest = $files | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1
    return [ordered]@{
        path = $Directory
        exists = $true
        descriptorCount = $files.Count
        newestUtc = if ($newest) { $newest.LastWriteTimeUtc.ToString('o') } else { $null }
    }
}

if (-not $StateRoot) {
    $StateRoot = Join-Path ([Environment]::GetFolderPath([Environment+SpecialFolder]::LocalApplicationData)) 'BIM Bridge'
}
if (-not $RoamingRoot) {
    $RoamingRoot = [Environment]::GetFolderPath([Environment+SpecialFolder]::ApplicationData)
}
$StateRoot = [IO.Path]::GetFullPath($StateRoot)
$statePath = Join-Path $StateRoot 'install-state.json'
$claudeCode = Find-ClaudeCode

$state = $null
$stateError = $null
if (Test-Path -LiteralPath $statePath -PathType Leaf) {
    try { $state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json }
    catch { $stateError = $_.Exception.Message }
}
if ($state -and $state.schemaVersion -ne 4) { $stateError = 'Unsupported BIM Bridge install-state schema.' }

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

if ($state -and -not $stateError) {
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

# Revit add-in manifests for the products the Host recorded as installed.
$revitAddins = @()
if ($state -and -not $stateError) {
    $productsProperty = $state.PSObject.Properties['products']
    if ($productsProperty -and $productsProperty.Value -and $productsProperty.Value.PSObject.Properties['revit']) {
        foreach ($product in @($productsProperty.Value.revit)) {
            if (-not $product) { continue }
            $manifest = Join-Path $RoamingRoot ("Autodesk\Revit\Addins\$([string]$product.version)\BIM.Bridge.addin")
            $revitAddins += [ordered]@{
                version = [string]$product.version
                targetFramework = [string]$product.targetFramework
                manifest = $manifest
                present = (Test-Path -LiteralPath $manifest -PathType Leaf)
            }
        }
    }
}
$missingAddins = @($revitAddins | Where-Object { -not $_.present })

$runningAutodesk = @()
foreach ($process in @(Get-Process -Name Revit,acad -ErrorAction SilentlyContinue)) {
    $runningAutodesk += [ordered]@{
        name = $process.ProcessName
        processId = $process.Id
        title = $process.MainWindowTitle
    }
}

$installedVersion = if ($state -and $state.PSObject.Properties['version']) { [string]$state.version } else { $null }

$status = 'healthy'
$recommendedAction = 'none'
if (-not $state) {
    $status = if ($stateError) { 'needs_repair' } else { 'not_installed' }
    $recommendedAction = if ($stateError) { 'stop' } else { 'stop' }
} elseif ($stateError -or $missingFiles.Count -gt 0 -or $changedFiles.Count -gt 0 -or $missingAddins.Count -gt 0) {
    $status = 'needs_repair'
    $recommendedAction = 'stop'
} elseif ($installedVersion -ne $expectedHostVersion) {
    $status = 'needs_upgrade'
    $recommendedAction = 'stop'
}

$descriptors = Get-DescriptorEvidence (Join-Path $RoamingRoot 'BIM Bridge\instances')
$nextStep = switch ($status) {
    'healthy' {
        if ($runningAutodesk.Count -eq 0) { 'Host is healthy. Start Revit (or AutoCAD) and open a model; BIM Bridge connectors register automatically.' }
        elseif ($descriptors.descriptorCount -eq 0) { 'Autodesk is running but no connector descriptor is published yet. Wait for the model to finish loading, then call aec_list_instances.' }
        else { 'Continue with aec_list_providers (probe: true) and aec_list_instances.' }
    }
    'not_installed' { 'Stop. Claude Code requires an existing BIM Bridge Host.' }
    'needs_upgrade' { 'Stop. Report the installed and required Host versions.' }
    default { 'Stop. Report the Host integrity failure. This adapter cannot repair the Host.' }
}

[ordered]@{
    schemaVersion = 1
    adapter = 'claude-code'
    status = $status
    recommendedAction = $recommendedAction
    nextStep = $nextStep
    claudeCode = [ordered]@{
        cliFound = [bool]$claudeCode
        command = if ($claudeCode) { [string]$claudeCode.command } else { $null }
        version = if ($claudeCode) { [string]$claudeCode.version } else { $null }
        mcpConfiguration = 'plugin_or_claude_mcp_add'
    }
    host = [ordered]@{
        statePath = $statePath
        expectedVersion = $expectedHostVersion
        installedVersion = $installedVersion
        installMode = if ($state -and $state.PSObject.Properties['installMode']) { [string]$state.installMode } else { $null }
        stateSchemaVersion = if ($state) { $state.schemaVersion } else { $null }
        stateError = $stateError
        launcher = if ($state -and $state.PSObject.Properties['launcher']) { [string]$state.launcher } else { $null }
        missingFiles = @($missingFiles)
        changedFiles = @($changedFiles)
    }
    revitAddins = @($revitAddins)
    connectorDescriptors = $descriptors
    runningAutodesk = @($runningAutodesk)
} | ConvertTo-Json -Depth 8
