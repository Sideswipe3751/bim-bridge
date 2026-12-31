[CmdletBinding()]
param(
    # project : an `.mcp.json` object to merge into a project root (project scope).
    # command : the `claude mcp add-json` command for the user scope, printed only.
    [ValidateSet('project', 'command')]
    [string]$Style = 'project'
)

# Read-only generator for the non-plugin fallback. It prints configuration that
# points at this checkout's verified launcher wrapper by absolute path. It never
# edits Claude Code user or project configuration.

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

$launcher = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot 'Start-BimBridgeClaudeMcp.ps1'))
if (-not (Test-Path -LiteralPath $launcher -PathType Leaf)) {
    throw "Claude Code BIM Bridge launcher is missing: $launcher"
}

$server = [ordered]@{
    type = 'stdio'
    command = 'powershell.exe'
    args = @('-NoLogo', '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $launcher)
}

if ($Style -eq 'command') {
    # `claude mcp add ... -- <command> <args>` rather than `add-json`: Windows
    # PowerShell 5.1 strips embedded double quotes from native-command arguments,
    # which would corrupt a JSON argument.
    "claude mcp add --scope user --transport stdio bim-bridge -- powershell.exe -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$launcher`""
    return
}

[ordered]@{
    mcpServers = [ordered]@{
        'bim-bridge' = $server
    }
} | ConvertTo-Json -Depth 8
