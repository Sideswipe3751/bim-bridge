[CmdletBinding()]
param(
    [string]$SourceRoot,
    [string]$PythonPath,
    [string]$StateRoot
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

function Write-McpError([string]$Message) {
    [Console]::Error.WriteLine('BIM Bridge Google Antigravity dev adapter: ' + $Message)
}

function Assert-NoRedirectingLink([string]$Path) {
    # Reject symlinks and junctions while allowing OneDrive cloud placeholders.
    $current = [IO.Path]::GetFullPath($Path)
    while ($current) {
        if (Test-Path -LiteralPath $current) {
            $item = Get-Item -LiteralPath $current -Force
            if ($item.LinkType) {
                throw "Redirecting link is not permitted for development MCP path: $current ($($item.LinkType))"
            }
        }
        $parent = Split-Path -Parent $current
        if ($parent -eq $current) { break }
        $current = $parent
    }
}

function Resolve-VerifiedPython([string]$ExplicitPath, [string]$HostStateRoot) {
    if ($ExplicitPath) {
        $resolved = [IO.Path]::GetFullPath($ExplicitPath)
        if (-not (Test-Path -LiteralPath $resolved -PathType Leaf)) {
            throw "Configured Python executable does not exist: $resolved"
        }
        Assert-NoRedirectingLink $resolved
        return $resolved
    }

    if ($env:BIM_BRIDGE_DEV_PYTHON) {
        $resolved = [IO.Path]::GetFullPath([string]$env:BIM_BRIDGE_DEV_PYTHON)
        if (-not (Test-Path -LiteralPath $resolved -PathType Leaf)) {
            throw "BIM_BRIDGE_DEV_PYTHON does not exist: $resolved"
        }
        Assert-NoRedirectingLink $resolved
        return $resolved
    }

    # Prefer the verified installed Host private Python when install-state.json is healthy,
    # otherwise fall back to a verified local Python 3 on PATH (excluding the Windows Store stub).
    if (-not $HostStateRoot) {
        $HostStateRoot = Join-Path ([Environment]::GetFolderPath([Environment+SpecialFolder]::LocalApplicationData)) 'BIM Bridge'
    }
    $statePath = Join-Path ([IO.Path]::GetFullPath($HostStateRoot)) 'install-state.json'
    if (Test-Path -LiteralPath $statePath -PathType Leaf) {
        try {
            $state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
            if ($state.schemaVersion -eq 4 -and $state.python) {
                $hostPython = [IO.Path]::GetFullPath([string]$state.python)
                $hostRoot = [IO.Path]::GetFullPath((Join-Path $HostStateRoot 'host'))
                $hostPrefix = $hostRoot.TrimEnd([IO.Path]::DirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
                if ($hostPython.StartsWith($hostPrefix, [StringComparison]::OrdinalIgnoreCase) -and
                    (Test-Path -LiteralPath $hostPython -PathType Leaf)) {
                    Assert-NoRedirectingLink $hostPython
                    return $hostPython
                }
            }
        } catch {
            # Fall through to system Python lookup if Host state is unavailable.
        }
    }

    foreach ($name in @('python.exe', 'python3.exe')) {
        $commands = @(Get-Command $name -ErrorAction SilentlyContinue)
        foreach ($cmd in $commands) {
            $candidate = if ($cmd.Path) { [string]$cmd.Path } else { [string]$cmd.Source }
            if (-not $candidate) { continue }
            if ($candidate -match '\\WindowsApps\\python3?\.exe$') { continue }
            if (Test-Path -LiteralPath $candidate -PathType Leaf) {
                $resolved = [IO.Path]::GetFullPath($candidate)
                Assert-NoRedirectingLink $resolved
                return $resolved
            }
        }
    }

    throw 'No verified local Python 3 executable was found. Set -PythonPath or BIM_BRIDGE_DEV_PYTHON.'
}

try {
    if (-not $SourceRoot) {
        # scripts -> bim-bridge -> skills -> google-antigravity -> adapters -> <repo root>
        $SourceRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))))
    }
    $SourceRoot = [IO.Path]::GetFullPath($SourceRoot)
    $serverPath = [IO.Path]::GetFullPath((Join-Path $SourceRoot 'plugins\aec-codex\mcp-server\aec_mcp_server.py'))
    $runtimeRoot = [IO.Path]::GetFullPath((Join-Path $SourceRoot 'runtime'))
    $runtimeInit = Join-Path $runtimeRoot 'aec_runtime\__init__.py'

    $sourcePrefix = $SourceRoot.TrimEnd([IO.Path]::DirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
    if (-not $serverPath.StartsWith($sourcePrefix, [StringComparison]::OrdinalIgnoreCase) -or
        -not $runtimeRoot.StartsWith($sourcePrefix, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Development MCP paths escaped repository root: $SourceRoot"
    }
    if (-not (Test-Path -LiteralPath $serverPath -PathType Leaf)) {
        throw "Checkout MCP server is missing: $serverPath"
    }
    if (-not (Test-Path -LiteralPath $runtimeInit -PathType Leaf)) {
        throw "Checkout runtime is missing: $runtimeInit"
    }

    Assert-NoRedirectingLink $serverPath
    Assert-NoRedirectingLink $runtimeInit

    $resolvedPython = Resolve-VerifiedPython $PythonPath $StateRoot

    # Keep stdout clean for MCP stdio framing; set isolated adapter identity and runtime root.
    $env:BIM_BRIDGE_RUNTIME_ROOT = $runtimeRoot
    $env:BIM_BRIDGE_AGENT_ADAPTER = 'google-antigravity-dev'

    & $resolvedPython $serverPath
    $processExitCode = 0
    $lastExitCodeVariable = Get-Variable -Name LASTEXITCODE -ErrorAction SilentlyContinue
    if ($lastExitCodeVariable) { $processExitCode = [int]$lastExitCodeVariable.Value }
    exit $processExitCode
} catch {
    Write-McpError $_.Exception.Message
    exit 1
}
