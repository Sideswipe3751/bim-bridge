[CmdletBinding()]
param(
    [string]$StateRoot
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

function Write-McpError([string]$Message) {
    [Console]::Error.WriteLine('BIM Bridge Google Antigravity adapter: ' + $Message)
}

function Get-Sha256([string]$Path) {
    # Compute SHA-256 via .NET rather than Get-FileHash so the launcher works
    # even if the MCP client spawns Windows PowerShell with a scrubbed PSModulePath.
    $stream = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
    try {
        $sha = [Security.Cryptography.SHA256]::Create()
        try { $bytes = $sha.ComputeHash($stream) } finally { $sha.Dispose() }
    } finally {
        $stream.Dispose()
    }
    return ([BitConverter]::ToString($bytes) -replace '-', '')
}

if (-not ('BimBridgeAntigravityLinkGuard.Win32' -as [type])) {
    Add-Type -Namespace BimBridgeAntigravityLinkGuard -Name Win32 -MemberDefinition @'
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
    $openReparse = $flagOpenReparsePoint -bor $flagBackupSemantics
    $result = @{ Ok = $false; RealPath = $null; IsReparsePoint = $false; NumberOfLinks = 0 }

    $reparseHandle = [BimBridgeAntigravityLinkGuard.Win32]::CreateFileW(
        $Path, 0, 7, [IntPtr]::Zero, $openExisting, $openReparse, [IntPtr]::Zero)
    if ($reparseHandle.IsInvalid) {
        return $result
    }
    try {
        $reparseInfo = New-Object BimBridgeAntigravityLinkGuard.Win32+ByHandleFileInformation
        if ([BimBridgeAntigravityLinkGuard.Win32]::GetFileInformationByHandle($reparseHandle, [ref]$reparseInfo)) {
            $result.IsReparsePoint = (($reparseInfo.FileAttributes -band 0x400) -eq 0x400)
        }
    } finally {
        $reparseHandle.Dispose()
    }

    $handle = [BimBridgeAntigravityLinkGuard.Win32]::CreateFileW(
        $Path, 0, 7, [IntPtr]::Zero, $openExisting, $flagBackupSemantics, [IntPtr]::Zero)
    if ($handle.IsInvalid) {
        return $result
    }
    try {
        $buffer = New-Object System.Text.StringBuilder 32768
        $written = [BimBridgeAntigravityLinkGuard.Win32]::GetFinalPathNameByHandleW($handle, $buffer, 32768, 0)
        if ($written -gt 0) {
            $realPath = $buffer.ToString()
            $result.RealPath = $realPath -replace '^\\\\\?\\UNC\\', '\\' -replace '^\\\\\?\\', ''
            $result.Ok = $true
        }
        $information = New-Object BimBridgeAntigravityLinkGuard.Win32+ByHandleFileInformation
        if ([BimBridgeAntigravityLinkGuard.Win32]::GetFileInformationByHandle($handle, [ref]$information)) {
            $result.NumberOfLinks = $information.NumberOfLinks
        }
    } finally {
        $handle.Dispose()
    }
    return $result
}

function Get-RecordedHash($State, [string]$Path) {
    foreach ($file in @($State.files)) {
        if ($file.path -and [IO.Path]::GetFullPath([string]$file.path) -eq $Path) {
            return [string]$file.sha256
        }
    }
    return $null
}

try {
    if (-not $StateRoot) {
        $StateRoot = Join-Path ([Environment]::GetFolderPath([Environment+SpecialFolder]::LocalApplicationData)) 'BIM Bridge'
    }
    $StateRoot = [IO.Path]::GetFullPath($StateRoot)
    $statePath = Join-Path $StateRoot 'install-state.json'
    if (-not (Test-Path -LiteralPath $statePath -PathType Leaf)) {
        throw "BIM Bridge Host state is missing: $statePath"
    }

    $state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
    if ($state.schemaVersion -ne 4) {
        throw 'Unsupported BIM Bridge install-state schema.'
    }

    $launcher = [IO.Path]::GetFullPath([string]$state.launcher)
    $hostRoot = [IO.Path]::GetFullPath((Join-Path $StateRoot 'host'))
    $hostPrefix = $hostRoot.TrimEnd([IO.Path]::DirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
    if (-not $launcher.StartsWith($hostPrefix, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Recorded Host launcher is outside the BIM Bridge Host root: $launcher"
    }
    if (-not (Test-Path -LiteralPath $launcher -PathType Leaf)) {
        throw "Recorded Host launcher is missing: $launcher"
    }

    $launcherShape = Get-LauncherPathShape $launcher
    if (-not $launcherShape.Ok -or [string]::IsNullOrWhiteSpace($launcherShape.RealPath)) {
        throw "Recorded Host launcher could not be resolved to a real path: $launcher"
    }
    $realLauncher = [IO.Path]::GetFullPath($launcherShape.RealPath)
    $realHostRoot = [IO.Path]::GetFullPath($hostRoot)
    $realHostPrefix = $realHostRoot.TrimEnd([IO.Path]::DirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
    if ($launcherShape.IsReparsePoint) {
        throw "Recorded Host launcher is a reparse point: $launcher"
    }
    if ($realLauncher -ne $realHostRoot -and -not $realLauncher.StartsWith($realHostPrefix, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Recorded Host launcher resolves outside the BIM Bridge Host root: $launcher -> $realLauncher"
    }
    if ($launcherShape.NumberOfLinks -gt 1) {
        throw "Recorded Host launcher has multiple hard links and is not contained by the BIM Bridge Host root: $launcher"
    }

    $expectedHash = Get-RecordedHash $state $launcher
    if ([string]::IsNullOrWhiteSpace($expectedHash) -or $expectedHash -notmatch '^[A-Fa-f0-9]{64}$') {
        throw 'Recorded Host launcher does not have a valid installation hash.'
    }
    $actualHash = Get-Sha256 $launcher
    if ($actualHash -ne $expectedHash.ToUpperInvariant()) {
        throw "Recorded Host launcher hash mismatch: $launcher"
    }

    # stdout belongs exclusively to the MCP protocol.
    $env:BIM_BRIDGE_AGENT_ADAPTER = 'google-antigravity'
    & $launcher
    $processExitCode = 0
    $lastExitCodeVariable = Get-Variable -Name LASTEXITCODE -ErrorAction SilentlyContinue
    if ($lastExitCodeVariable) { $processExitCode = [int]$lastExitCodeVariable.Value }
    exit $processExitCode
} catch {
    Write-McpError $_.Exception.Message
    exit 1
}
