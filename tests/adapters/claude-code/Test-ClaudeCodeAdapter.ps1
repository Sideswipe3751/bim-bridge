[CmdletBinding()]
param(
    [string]$SourceRoot
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

if (-not $SourceRoot) {
    $scriptDirectory = Split-Path -Parent $MyInvocation.MyCommand.Path
    $SourceRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $scriptDirectory))
}
$SourceRoot = [IO.Path]::GetFullPath($SourceRoot)

$adapterRoot = Join-Path $SourceRoot 'adapters\claude-code'
$skillRoot = Join-Path $adapterRoot 'skills\bim-bridge'
$statusScript = Join-Path $skillRoot 'scripts\Get-BimBridgeClaudeStatus.ps1'
$configScript = Join-Path $skillRoot 'scripts\Get-BimBridgeClaudeMcpConfig.ps1'
$launcherScript = Join-Path $skillRoot 'scripts\Start-BimBridgeClaudeMcp.ps1'
$installScript = Join-Path $adapterRoot 'Install-BimBridgeForClaudeCode.ps1'
$skillPath = Join-Path $skillRoot 'SKILL.md'
$pluginManifestPath = Join-Path $adapterRoot '.claude-plugin\plugin.json'
$mcpPath = Join-Path $adapterRoot '.mcp.json'
$marketplacePath = Join-Path $SourceRoot '.claude-plugin\marketplace.json'
$sharedInstaller = Join-Path $SourceRoot 'installer\Install-BimBridge.ps1'
$codexPluginManifest = Join-Path $SourceRoot 'plugins\bim-bridge\.codex-plugin\plugin.json'

foreach ($path in @($statusScript, $configScript, $launcherScript, $skillPath,
        $pluginManifestPath, $mcpPath, $marketplacePath, $sharedInstaller)) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Missing Claude Code adapter file: $path" }
}

foreach ($script in @($statusScript, $configScript, $launcherScript, $sharedInstaller)) {
    $tokens = $null
    $errors = $null
    [void][Management.Automation.Language.Parser]::ParseFile($script, [ref]$tokens, [ref]$errors)
    if ($errors.Count -gt 0) { throw "PowerShell parse failure in $script`: $($errors[0].Message)" }
}
Write-Host 'PASS Claude Code adapter scripts parse'

# --- manifests -------------------------------------------------------------
$codexVersion = [string](Get-Content -LiteralPath $codexPluginManifest -Raw | ConvertFrom-Json).version
$plugin = Get-Content -LiteralPath $pluginManifestPath -Raw | ConvertFrom-Json
if ([string]$plugin.name -ne 'bim-bridge' -or [string]$plugin.version -ne $codexVersion) {
    throw 'Claude Code plugin manifest name or version does not match the shared BIM Bridge plugin.'
}
$marketplace = Get-Content -LiteralPath $marketplacePath -Raw | ConvertFrom-Json
$entry = @($marketplace.plugins | Where-Object { [string]$_.name -eq 'bim-bridge' })
if ($entry.Count -ne 1 -or [string]$entry[0].source -ne './adapters/claude-code' -or [string]$entry[0].version -ne $codexVersion) {
    throw 'Claude Code marketplace does not expose exactly one bim-bridge plugin from ./adapters/claude-code.'
}
Write-Host 'PASS Claude Code marketplace and plugin manifests are consistent'

$mcp = Get-Content -LiteralPath $mcpPath -Raw | ConvertFrom-Json
$server = $mcp.mcpServers.'bim-bridge'
if (-not $server -or [string]$server.type -ne 'stdio' -or [string]$server.command -ne 'powershell.exe' -or $server.PSObject.Properties['url']) {
    throw 'Plugin MCP declaration is not a PowerShell stdio server.'
}
$pluginLauncherArgument = [string]@($server.args)[-1]
if ($pluginLauncherArgument -ne '${CLAUDE_PLUGIN_ROOT}/skills/bim-bridge/scripts/Start-BimBridgeClaudeMcp.ps1') {
    throw 'Plugin MCP declaration does not target its bundled launcher through ${CLAUDE_PLUGIN_ROOT}.'
}
if (@($server.args) -notcontains '-NonInteractive' -or @($server.args) -notcontains '-NoProfile') {
    throw 'Plugin MCP declaration must run PowerShell non-interactively without a profile.'
}
Write-Host 'PASS Claude Code plugin MCP declaration is relocatable and bounded'

$skill = Get-Content -LiteralPath $skillPath -Raw
if ($skill -notmatch '(?s)^---\r?\nname: bim-bridge\r?\ndescription: .+?\r?\n---') {
    throw 'Claude Code Skill frontmatter must declare name and description.'
}
foreach ($required in @('Get-BimBridgeClaudeStatus.ps1', 'dryRun: true', 'aec_execute_write', 'references/setup.md')) {
    if (-not $skill.Contains($required)) { throw "Claude Code Skill is missing required guidance: $required" }
}
foreach ($reference in @('setup.md', 'tool-routing.md', 'drawing-quality.md', 'multi-agent-tasks.md')) {
    if (-not (Test-Path -LiteralPath (Join-Path $skillRoot "references\$reference") -PathType Leaf)) {
        throw "Claude Code Skill reference is missing: $reference"
    }
}
Write-Host 'PASS Claude Code Skill frontmatter, gate, and references'

# The adapter can only consume an existing verified Host.
if (Test-Path -LiteralPath $installScript) { throw 'Unexpected Host installer in the Claude adapter.' }
foreach ($script in @($statusScript, $configScript, $launcherScript)) {
    if ((Get-Content -LiteralPath $script -Raw) -match 'Install-BimBridge|McpRegistration|Sign-RevitLiveTestArtifacts') {
        throw "Claude adapter must not trigger installation or signing: $script"
    }
}
Write-Host 'PASS Claude Code only uses the existing Host'

# --- config generator --------------------------------------------------------
$config = (& $configScript) | ConvertFrom-Json
$generated = $config.mcpServers.'bim-bridge'
$generatedLauncher = [string]@($generated.args)[-1]
if ([string]$generated.command -ne 'powershell.exe' -or -not [IO.Path]::IsPathRooted($generatedLauncher) -or
    [IO.Path]::GetFullPath($generatedLauncher) -ne [IO.Path]::GetFullPath($launcherScript)) {
    throw 'Generated project MCP configuration does not target the absolute bundled launcher wrapper.'
}
$commandLine = [string](& $configScript -Style command)
if (-not $commandLine.StartsWith('claude mcp add --scope user') -or -not $commandLine.Contains($launcherScript)) {
    throw 'Generated claude mcp add command does not target the bundled launcher wrapper.'
}
Write-Host 'PASS Claude Code fallback MCP configuration is absolute and deterministic'

# --- status probe and launcher against a fake Host ---------------------------
function New-FileRecord([string]$Path) {
    [ordered]@{ path=[IO.Path]::GetFullPath($Path); sha256=(Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() }
}

$temporaryRoot = Join-Path ([IO.Path]::GetTempPath()) ('bim-bridge-claude-test-' + [Guid]::NewGuid().ToString('N'))
$roamingRoot = Join-Path $temporaryRoot 'roaming'
$hostRoot = Join-Path $temporaryRoot 'host\test'
$mcpRoot = Join-Path $hostRoot 'mcp-server'
$pythonRoot = Join-Path $hostRoot 'python'
New-Item -ItemType Directory -Force -Path $mcpRoot, $pythonRoot, $roamingRoot | Out-Null
try {
    $fakeLauncher = Join-Path $hostRoot 'Start-BimBridgeMcp.ps1'
    $fakePython = Join-Path $pythonRoot 'python.exe'
    $fakeServer = Join-Path $mcpRoot 'aec_mcp_server.py'
    Set-Content -LiteralPath $fakeLauncher -Value '[Console]::Out.WriteLine("fake-claude-mcp:" + $env:BIM_BRIDGE_AGENT_ADAPTER)' -Encoding UTF8
    Set-Content -LiteralPath $fakePython -Value 'test' -Encoding UTF8
    Set-Content -LiteralPath $fakeServer -Value 'test' -Encoding UTF8
    $addin = Join-Path $roamingRoot 'Autodesk\Revit\Addins\2025\BIM.Bridge.addin'
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $addin) | Out-Null
    Set-Content -LiteralPath $addin -Value '<RevitAddIns />' -Encoding UTF8
    $statePath = Join-Path $temporaryRoot 'install-state.json'

    function Write-State([string]$Launcher, [string]$Version = '2.0.0-alpha.4', [switch]$OmitFiles) {
        $state = [ordered]@{
            schemaVersion = 4
            version = $Version
            installMode = 'Codex'
            launcher = [IO.Path]::GetFullPath($Launcher)
            python = [IO.Path]::GetFullPath($fakePython)
            localMcpServer = [IO.Path]::GetFullPath($fakeServer)
            products = [ordered]@{ revit = @([ordered]@{ version='2025'; targetFramework='net8.0-windows' }); autocad = @() }
        }
        if (-not $OmitFiles) { $state.files = @(@($Launcher, $fakePython, $fakeServer) | ForEach-Object { New-FileRecord $_ }) }
        $state | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $statePath -Encoding UTF8
    }

    function Get-Status {
        (& $statusScript -StateRoot $temporaryRoot -RoamingRoot $roamingRoot -ClaudeVersionOverride '2.1.0') | ConvertFrom-Json
    }

    $missing = (& $statusScript -StateRoot (Join-Path $temporaryRoot 'absent') -RoamingRoot $roamingRoot -ClaudeVersionOverride '2.1.0') | ConvertFrom-Json
    if ([string]$missing.status -ne 'not_installed' -or [string]$missing.recommendedAction -ne 'stop') {
        throw 'Absent Host was not reported as not_installed.'
    }
    Write-Host 'PASS Claude Code status reports a missing Host'

    Write-State $fakeLauncher
    $status = Get-Status
    if ([string]$status.status -ne 'healthy' -or [string]$status.adapter -ne 'claude-code' -or -not @($status.revitAddins)[0].present) {
        throw "Healthy fixture returned unexpected status: $($status.status)"
    }
    Write-Host 'PASS Claude Code status accepts a healthy neutral Host'

    Remove-Item -LiteralPath $addin -Force
    $noAddin = Get-Status
    if ([string]$noAddin.status -ne 'needs_repair') { throw 'Missing Revit add-in manifest was not reported as a repair condition.' }
    Set-Content -LiteralPath $addin -Value '<RevitAddIns />' -Encoding UTF8
    Write-Host 'PASS Claude Code status detects a missing Revit add-in manifest'

    Set-Content -LiteralPath $fakeServer -Value 'changed' -Encoding UTF8
    $changed = Get-Status
    if ([string]$changed.status -ne 'needs_repair' -or @($changed.host.changedFiles).Count -ne 1) {
        throw 'Changed MCP server was not reported as a Host repair condition.'
    }
    Set-Content -LiteralPath $fakeServer -Value 'test' -Encoding UTF8
    Write-Host 'PASS Claude Code status detects changed Host files'

    Write-State $fakeLauncher -OmitFiles
    $invalid = Get-Status
    if ([string]$invalid.status -ne 'needs_repair' -or [string]$invalid.host.stateError -notmatch "missing 'files'") {
        throw 'Missing Host file manifest was not reported as a repair condition.'
    }
    Write-Host 'PASS Claude Code status fails closed on incomplete Host state'

    Write-State $fakeLauncher -Version '2.0.0-alpha.3'
    $old = Get-Status
    if ([string]$old.status -ne 'needs_upgrade') { throw 'Older Host version was not reported as needs_upgrade.' }
    Write-Host 'PASS Claude Code status detects an older Host'

    Write-State $fakeLauncher
    $stderrPath = Join-Path $temporaryRoot 'stderr.txt'
    $output = (& powershell.exe -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $launcherScript -StateRoot $temporaryRoot 2> $stderrPath) -join [Environment]::NewLine
    $processExitCode = $LASTEXITCODE
    if ($processExitCode -ne 0 -or $output.Trim() -ne 'fake-claude-mcp:claude-code') {
        $stderr = Get-Content -LiteralPath $stderrPath -Raw
        throw "Verified Claude Code launcher did not delegate with the claude-code adapter identity. $stderr"
    }
    Write-Host 'PASS Claude Code launcher verifies and delegates to the neutral Host'

    function Invoke-RejectedLauncher([string]$ExpectedPattern, [string]$Name) {
        $errPath = Join-Path $temporaryRoot ("stderr-" + [Guid]::NewGuid().ToString('N') + '.txt')
        $previous = $ErrorActionPreference
        try {
            $ErrorActionPreference = 'Continue'
            $stdout = (& powershell.exe -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $launcherScript -StateRoot $temporaryRoot 2> $errPath) -join ''
            $code = $LASTEXITCODE
            $global:LASTEXITCODE = 0
        } finally {
            $ErrorActionPreference = $previous
        }
        $stderr = (Get-Content -LiteralPath $errPath -Raw) -replace '\s+', ' '
        if ($code -eq 0 -or $stderr -notmatch $ExpectedPattern -or $stdout.Contains('fake-claude-mcp')) {
            throw "Claude Code launcher did not reject $Name."
        }
        Write-Host "PASS Claude Code launcher rejects $Name"
    }

    $outsideLauncher = Join-Path $temporaryRoot 'outside-host.ps1'
    Set-Content -LiteralPath $outsideLauncher -Value "Write-Output 'unsafe'" -Encoding UTF8
    Write-State $outsideLauncher
    Invoke-RejectedLauncher 'outside the BIM Bridge Host root' 'a launcher outside the Host root'

    Write-State $fakeLauncher
    Add-Content -LiteralPath $fakeLauncher -Value '# tampered' -Encoding UTF8
    Invoke-RejectedLauncher 'hash mismatch' 'a tampered launcher'
} finally {
    if (Test-Path -LiteralPath $temporaryRoot) {
        $resolved = [IO.Path]::GetFullPath($temporaryRoot)
        $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
        if (-not $resolved.StartsWith($tempRoot, [StringComparison]::OrdinalIgnoreCase)) {
            throw "Unsafe test cleanup target: $resolved"
        }
        Remove-Item -LiteralPath $resolved -Recurse -Force -ErrorAction SilentlyContinue
    }
}
