[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[0-9]{4}$')][string]$Version,
    [string]$InstanceDirectory,
    [ValidateSet('Debug', 'Release')][string]$Configuration = 'Release',
    [switch]$SkipBuild,
    [ValidateRange(10, 600)][int]$TimeoutSeconds = 180
)

# Development only. Start at Home without opening a file or installing a Host.
# Run the checkout's MCP server against the reported directory and instance ID.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
. (Join-Path $PSScriptRoot 'RevitVersionMatrix.ps1')
$root = Split-Path -Parent $PSScriptRoot
$entries = @(Get-RevitMatrixEntries (Join-Path $PSScriptRoot 'Autodesk.Versions.props') |
    Where-Object { $_.Include -eq $Version })
if ($entries.Count -ne 1) { throw "Unknown Revit release: $Version" }
$release = Resolve-RevitMatrixEntry $entries[0]
if (-not (Get-RevitInstalledApiEvidence $release).installed) { throw "Revit $Version is missing." }

function Assert-ProjectSessionPath([string]$Path) {
    # Reject redirecting links, but allow non-link OneDrive placeholders.
    while ($Path) {
        if (Test-Path -LiteralPath $Path) {
            $item = Get-Item -LiteralPath $Path -Force
            if ($item.LinkType) { throw "Linked paths are not supported: $Path" }
        }
        $Path = Split-Path -Parent $Path
    }
}

function Copy-SessionComposer([string]$SourceDirectory, [string]$RunDirectory) {
    # Copy this build's complete self-contained tool, including its license and
    # culture directories. Check each path before descending into a directory.
    Assert-ProjectSessionPath $SourceDirectory
    Assert-ProjectSessionPath $RunDirectory
    [void][IO.Directory]::CreateDirectory($RunDirectory)
    foreach ($item in Get-ChildItem -LiteralPath $SourceDirectory -Force -ErrorAction Stop) {
        $target = Join-Path $RunDirectory $item.Name
        if ($item.LinkType) { throw "Linked composer input refused: $($item.Name)" }
        if ($item.PSIsContainer) {
            Copy-SessionComposer $item.FullName $target
        } elseif ($item.Extension -ne '.pdb') {
            [IO.File]::Copy($item.FullName, $target, $false)
        }
    }
}

function Copy-SessionPdfRuntime([string]$AdapterDirectory, [string]$RunDirectory) {
    $core = Join-Path $AdapterDirectory 'BimBridge.LayeredPdf.Core.dll'
    $composer = Join-Path $AdapterDirectory 'Composer'
    Assert-ProjectSessionPath $core
    Assert-ProjectSessionPath $composer
    Assert-ProjectSessionPath $RunDirectory
    foreach ($name in 'BimBridge.LayeredPdf.Composer.exe', 'PDFsharp-LICENSE.txt') {
        if (-not (Test-Path -LiteralPath (Join-Path $composer $name) -PathType Leaf)) {
            throw "Incomplete layered PDF build. Missing $name."
        }
    }
    [IO.File]::Copy($core, (Join-Path $RunDirectory 'BimBridge.LayeredPdf.Core.dll'), $false)
    Copy-SessionComposer $composer (Join-Path $RunDirectory 'Composer')
}

$addins = Join-Path $env:APPDATA "Autodesk\Revit\Addins\$Version"
$installed = Join-Path $addins 'BIM.Bridge.addin'
Assert-ProjectSessionPath $installed
if (-not (Test-RevitAddInManifest $release $installed).valid) {
    throw "Expected an installed BIM Bridge manifest at $installed"
}
if (-not $InstanceDirectory) { $InstanceDirectory = Join-Path $env:APPDATA 'BIM Bridge\instances' }
if ($InstanceDirectory -notmatch '^[A-Za-z]:[\\/]') { throw 'Specify an absolute local instance directory.' }
$InstanceDirectory = [IO.Path]::GetFullPath($InstanceDirectory)
Assert-ProjectSessionPath $InstanceDirectory

if (-not $SkipBuild) {
    & (Join-Path $PSScriptRoot 'Build-RevitAdapters.ps1') -Version $Version -Configuration $Configuration | Out-Null
}
$source = Join-Path $root "src\BimBridge.Revit\bin\$Configuration\$Version\$($release.TargetFramework)"
$runId = [Guid]::NewGuid().ToString('N')
$run = Join-Path $root "artifacts\dev\revit\$Version\$runId"
Assert-ProjectSessionPath $run
[void][IO.Directory]::CreateDirectory($run)
$files = @("$($release.AssemblyName).dll", 'BimBridge.Host.dll')
if ($release.RuntimeFamily -eq 'modern') {
    $files += @("$($release.AssemblyName).deps.json", 'Microsoft.CodeAnalysis.dll', 'Microsoft.CodeAnalysis.CSharp.dll')
}
foreach ($name in $files) {
    $file = Join-Path $source $name
    Assert-ProjectSessionPath $file
    [IO.File]::Copy($file, (Join-Path $run $name))
}
Copy-SessionPdfRuntime $source $run
$adapter = Join-Path $run $files[0]
$hostAssembly = Join-Path $run $files[1]
& (Join-Path $PSScriptRoot 'Sign-RevitLiveTestArtifacts.ps1') -Path @($adapter, $hostAssembly) | Out-Null
$content = New-RevitAddInManifest $release $adapter (Join-Path $root 'src\BimBridge.Revit\BimBridge.Revit.addin.template')
$staged = Join-Path $run 'Connector.addin'
[IO.File]::WriteAllText($staged, $content, [Text.UTF8Encoding]::new($false))
if (-not (Test-RevitAddInManifest $release $staged).valid) { throw 'Invalid development manifest.' }

# A separate name prevents a failed cleanup from overwriting the original.
$backup = "$installed.disabled.project.$runId"
$temporary = Join-Path $addins "BimBridge.ProjectSession.$runId.addin"
$moved = $deployed = $ready = $false
$child = $null
try {
    Assert-ProjectSessionPath $installed
    Move-Item -LiteralPath $installed -Destination $backup
    $moved = $true
    [IO.File]::Copy($staged, $temporary)
    $deployed = $true
    $start = [Diagnostics.ProcessStartInfo]::new($release.RevitExecutable)
    $start.WorkingDirectory = $run
    $start.UseShellExecute = $false
    $start.WindowStyle = 'Hidden'
    $start.EnvironmentVariables['BIM_BRIDGE_INSTANCE_DIR'] = $InstanceDirectory
    $child = [Diagnostics.Process]::Start($start)
    $id = "revit-$Version-$($child.Id)"
    $descriptor = Join-Path $InstanceDirectory "$id.json"
    $timer = [Diagnostics.Stopwatch]::StartNew()
    while ($timer.Elapsed.TotalSeconds -lt $TimeoutSeconds) {
        if ($child.HasExited) { throw "$id exited before registration (code $($child.ExitCode))." }
        if (Test-Path -LiteralPath $descriptor -PathType Leaf) {
            $info = Get-Content -LiteralPath $descriptor -Raw | ConvertFrom-Json
            if ($info.instanceId -ceq $id -and $info.processId -eq $child.Id -and
                $info.application -eq 'revit' -and $info.applicationVersion -eq $Version -and
                ([DateTimeOffset]$info.startedAtUtc).UtcDateTime -ge $child.StartTime.ToUniversalTime() -and
                $info.capabilities -contains 'project.create' -and $info.capabilities -contains 'project.open' -and
                $info.capabilities -contains 'document.open' -and $info.capabilities -contains 'conduit.open_ends' -and
                $info.capabilities -contains 'layered_pdf.export') {
                $ready = $true
                break
            }
        }
        Start-Sleep -Milliseconds 500
    }
    if (-not $ready) { throw "Timed out waiting for project operations on $id." }
} finally {
    try {
        if ($deployed -and (Test-Path -LiteralPath $temporary)) {
            Assert-ProjectSessionPath $temporary
            if ([IO.File]::ReadAllText($temporary) -cne $content) { throw "Changed manifest preserved: $temporary" }
            Remove-Item -LiteralPath $temporary
        }
    } finally {
        if ($moved) {
            Assert-ProjectSessionPath $backup
            if (Test-Path -LiteralPath $installed) { throw "Cannot overwrite $installed. Original preserved at $backup" }
            Move-Item -LiteralPath $backup -Destination $installed
        }
        if (-not $ready -and $child -and -not $child.HasExited) {
            [void]$child.CloseMainWindow()
            if (-not $child.WaitForExit(10000)) { Write-Warning "Development process $($child.Id) is still running." }
        }
    }
}
[ordered]@{
    processId = $child.Id; instanceId = $id; instanceDirectory = $InstanceDirectory
    runDirectory = $run; revitExecutable = $release.RevitExecutable
    adapterDll = $adapter; manifestRestored = $true
} | ConvertTo-Json
