[CmdletBinding()]
param(
    [string]$StateRoot
)

# Claude Code stdio MCP wrapper for the installed, agent-independent BIM Bridge Host.
#
# Claude Code starts this script from the plugin's `.mcp.json`. It validates the
# neutral Host launcher recorded in `install-state.json` and then delegates stdio to
# it unchanged. stdout carries nothing but MCP protocol; every diagnostic goes to
# stderr and a refusal exits 1. This wrapper never installs, repairs, or edits any
# Host, Autodesk, or Claude Code state.

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

function Write-McpError([string]$Message) {
    [Console]::Error.WriteLine('BIM Bridge Claude Code adapter: ' + $Message)
}

function Get-Sha256([string]$Path) {
    # .NET instead of Get-FileHash: an MCP child process may inherit a PSModulePath
    # (for example from PowerShell 7) that leaves Microsoft.PowerShell.Utility
    # partially loaded under Windows PowerShell 5.1.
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

# A lexical "inside the Host root" check can be defeated by file-system aliases: a
# reparse point (junction/symlink) on the path, or a hard link to bytes created
# elsewhere. Resolve the real path and link count through Win32 and refuse both.
if (-not ('BimBridgeClaudeLinkGuard.Win32' -as [type])) {
    Add-Type -Namespace BimBridgeClaudeLinkGuard -Name Win32 -MemberDefinition @'
[StructLayout(LayoutKind.Sequential)]
public struct NativeFileTime { public uint Low; public uint High; }

[StructLayout(LayoutKind.Sequential)]
public struct ByHandleFileInformation {
    public uint FileAttributes;
    public NativeFileTime CreationTime;
    public NativeFileTime LastAccessTime;
    public NativeFileTime LastWriteTime;
    public uint VolumeSerialNumber;
    public uint FileSizeHigh;
    public uint FileSizeLow;
    public uint NumberOfLinks;
    public uint FileIndexHigh;
    public uint FileIndexLow;
}

[DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
public static extern Microsoft.Win32.SafeHandles.SafeFileHandle CreateFileW(
    string lpFileName, uint dwDesiredAccess, uint dwShareMode, IntPtr lpSecurityAttributes,
    uint dwCreationDisposition, uint dwFlagsAndAttributes, IntPtr hTemplateFile);

[DllImport("kernel32.dll", SetLastError = true)]
public static extern bool GetFileInformationByHandle(
    Microsoft.Win32.SafeHandles.SafeFileHandle hFile, out ByHandleFileInformation lpFileInformation);

[DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
public static extern uint GetFinalPathNameByHandleW(
    Microsoft.Win32.SafeHandles.SafeFileHandle hFile, System.Text.StringBuilder lpszFilePath,
    uint cchFilePath, uint dwFlags);
'@
}

function Get-LauncherPathShape([string]$Path) {
    $openExisting = 3
    $flagOpenReparsePoint = 0x00200000
    $flagBackupSemantics = 0x02000000
    $result = @{ Ok = $false; RealPath = $null; IsReparsePoint = $false; NumberOfLinks = 0 }

    $reparseHandle = [BimBridgeClaudeLinkGuard.Win32]::CreateFileW(
        $Path, 0, 7, [IntPtr]::Zero, $openExisting, ($flagOpenReparsePoint -bor $flagBackupSemantics), [IntPtr]::Zero)
    if ($reparseHandle.IsInvalid) { return $result }
    try {
        $reparseInfo = New-Object BimBridgeClaudeLinkGuard.Win32+ByHandleFileInformation
        if ([BimBridgeClaudeLinkGuard.Win32]::GetFileInformationByHandle($reparseHandle, [ref]$reparseInfo)) {
            $result.IsReparsePoint = (($reparseInfo.FileAttributes -band 0x400) -eq 0x400)
        }
    } finally {
        $reparseHandle.Dispose()
    }

    $handle = [BimBridgeClaudeLinkGuard.Win32]::CreateFileW(
        $Path, 0, 7, [IntPtr]::Zero, $openExisting, $flagBackupSemantics, [IntPtr]::Zero)
    if ($handle.IsInvalid) { return $result }
    try {
        $buffer = New-Object System.Text.StringBuilder 32768
        $written = [BimBridgeClaudeLinkGuard.Win32]::GetFinalPathNameByHandleW($handle, $buffer, 32768, 0)
        if ($written -gt 0) {
            $result.RealPath = $buffer.ToString() -replace '^\\\\\?\\UNC\\', '\\' -replace '^\\\\\?\\', ''
            $result.Ok = $true
        }
        $information = New-Object BimBridgeClaudeLinkGuard.Win32+ByHandleFileInformation
        if ([BimBridgeClaudeLinkGuard.Win32]::GetFileInformationByHandle($handle, [ref]$information)) {
            $result.NumberOfLinks = $information.NumberOfLinks
        }
    } finally {
        $handle.Dispose()
    }
    return $result
}

try {
    if (-not $StateRoot) {
        $StateRoot = Join-Path ([Environment]::GetFolderPath([Environment+SpecialFolder]::LocalApplicationData)) 'BIM Bridge'
    }
    $StateRoot = [IO.Path]::GetFullPath($StateRoot)
    $statePath = Join-Path $StateRoot 'install-state.json'
    if (-not (Test-Path -LiteralPath $statePath -PathType Leaf)) {
        throw "BIM Bridge Host state is missing: $statePath. An existing verified Host is required."
    }

    $state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
    if ($state.schemaVersion -ne 4) { throw 'Unsupported BIM Bridge install-state schema.' }
    $launcher = [IO.Path]::GetFullPath([string]$state.launcher)
    $hostRoot = [IO.Path]::GetFullPath((Join-Path $StateRoot 'host'))
    $hostPrefix = $hostRoot.TrimEnd([IO.Path]::DirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
    if (-not $launcher.StartsWith($hostPrefix, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Recorded Host launcher is outside the BIM Bridge Host root: $launcher"
    }
    if (-not (Test-Path -LiteralPath $launcher -PathType Leaf)) {
        throw "Recorded Host launcher is missing: $launcher"
    }

    $shape = Get-LauncherPathShape $launcher
    if (-not $shape.Ok -or [string]::IsNullOrWhiteSpace($shape.RealPath)) {
        throw "Recorded Host launcher could not be resolved to a real path: $launcher"
    }
    if ($shape.IsReparsePoint) { throw "Recorded Host launcher is a reparse point: $launcher" }
    $realLauncher = [IO.Path]::GetFullPath($shape.RealPath)
    if (-not $realLauncher.StartsWith($hostPrefix, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Recorded Host launcher resolves outside the BIM Bridge Host root: $launcher -> $realLauncher"
    }
    if ($shape.NumberOfLinks -gt 1) {
        throw "Recorded Host launcher has multiple hard links: $launcher"
    }

    $expectedHash = Get-RecordedHash $state $launcher
    if ([string]::IsNullOrWhiteSpace($expectedHash) -or $expectedHash -notmatch '^[A-Fa-f0-9]{64}$') {
        throw 'Recorded Host launcher does not have a valid installation hash.'
    }
    if ((Get-Sha256 $launcher) -ne $expectedHash.ToUpperInvariant()) {
        throw "Recorded Host launcher hash mismatch: $launcher"
    }

    # Adapter identity reaches the neutral Host through the environment only.
    $env:BIM_BRIDGE_AGENT_ADAPTER = 'claude-code'
    & $launcher
    $processExitCode = 0
    $lastExitCodeVariable = Get-Variable -Name LASTEXITCODE -ErrorAction SilentlyContinue
    if ($lastExitCodeVariable) { $processExitCode = [int]$lastExitCodeVariable.Value }
    exit $processExitCode
} catch {
    Write-McpError $_.Exception.Message
    exit 1
}
