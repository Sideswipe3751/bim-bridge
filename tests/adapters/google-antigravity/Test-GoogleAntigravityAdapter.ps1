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

function Get-Sha256([string]$Path) {
    $stream = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
    try {
        $sha = [Security.Cryptography.SHA256]::Create()
        try { $bytes = $sha.ComputeHash($stream) } finally { $sha.Dispose() }
    } finally {
        $stream.Dispose()
    }
    return ([BitConverter]::ToString($bytes) -replace '-', '').ToLowerInvariant()
}

function Invoke-McpHandshakeTest {
    param(
        [Parameter(Mandatory)][string]$ScriptPath,
        [string[]]$ExtraArgs = @(),
        [Parameter(Mandatory)][string]$IsolatedInstanceDir,
        [string]$Label = 'MCP'
    )

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'powershell.exe'
    $allArgs = @('-NoLogo', '-NoProfile', '-NonInteractive', '-File', ('"' + $ScriptPath + '"')) + $ExtraArgs
    $psi.Arguments = $allArgs -join ' '
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8
    $psi.CreateNoWindow = $true
    # Isolate descriptor directory so offline handshake NEVER reads or contacts any running Revit instance.
    $psi.EnvironmentVariables['BIM_BRIDGE_INSTANCE_DIR'] = $IsolatedInstanceDir
    $psi.EnvironmentVariables['AEC_CODEX_INSTANCE_DIR'] = $IsolatedInstanceDir

    $proc = [System.Diagnostics.Process]::Start($psi)
    try {
        $messages = @(
            '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"google-antigravity-test","version":"0.1.0"}}}'
            '{"jsonrpc":"2.0","method":"notifications/initialized"}'
            '{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}'
            '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"aec_list_instances","arguments":{}}}'
        )
        foreach ($line in $messages) {
            $proc.StandardInput.WriteLine($line)
        }
        $proc.StandardInput.Flush()
        $proc.StandardInput.Close()

        $stdout = $proc.StandardOutput.ReadToEnd()
        $stderr = $proc.StandardError.ReadToEnd()
        if (-not $proc.WaitForExit(20000)) {
            $proc.Kill()
            throw "$Label handshake timed out. stderr=$stderr"
        }
        if ($proc.ExitCode -ne 0) {
            throw "$Label exited with code $($proc.ExitCode). stderr=$stderr"
        }

        $lines = @($stdout -split "`r?`n" | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        if ($lines.Count -lt 3) {
            throw "$Label returned fewer than 3 JSON-RPC responses ($($lines.Count)). stdout=$stdout stderr=$stderr"
        }

        $initResp = $lines[0] | ConvertFrom-Json
        $listResp = $lines[1] | ConvertFrom-Json
        $instResp = $lines[2] | ConvertFrom-Json

        if ($initResp.id -ne 1 -or [string]$initResp.result.serverInfo.name -ne 'aec-codex') {
            throw "$Label initialize response invalid: $($lines[0])"
        }
        $toolNames = @($listResp.result.tools | ForEach-Object { [string]$_.name })
        $expectedTools = @(
            'aec_list_instances',
            'aec_get_document_info',
            'aec_get_selection',
            'aec_list_providers',
            'aec_search_provider_tools',
            'aec_get_provider_tool_schema',
            'aec_call_provider_read',
            'aec_call_provider_write',
            'aec_execute_read',
            'aec_execute_write'
        )
        if ($toolNames.Count -ne 10) {
            throw "$Label expected 10 tools, got $($toolNames.Count): $($toolNames -join ', ')"
        }
        foreach ($expected in $expectedTools) {
            if ($expected -notin $toolNames) {
                throw "$Label missing expected tool: $expected"
            }
        }
        if ($instResp.id -ne 3 -or $instResp.result.isError -eq $true) {
            throw "$Label aec_list_instances failed: $($lines[2])"
        }
        $instPayload = $instResp.result.structuredContent
        if ($null -eq $instPayload -or @($instPayload.instances).Count -ne 0) {
            throw "$Label isolated instance list was not empty: $($lines[2])"
        }

        return [ordered]@{
            protocolVersion = [string]$initResp.result.protocolVersion
            serverVersion = [string]$initResp.result.serverInfo.version
            toolCount = $toolNames.Count
            tools = $toolNames
        }
    } finally {
        if (-not $proc.HasExited) {
            try { $proc.Kill() } catch {}
        }
        $proc.Dispose()
    }
}

# Record hashes of real read-only files before tests to prove non-mutation.
$realStatePath = Join-Path ([Environment]::GetFolderPath([Environment+SpecialFolder]::LocalApplicationData)) 'BIM Bridge\install-state.json'
$baselinePath = Join-Path $SourceRoot 'protocol\v1\baseline.json'
$realStateHashBefore = if (Test-Path -LiteralPath $realStatePath -PathType Leaf) { Get-Sha256 $realStatePath } else { $null }
$baselineHashBefore = if (Test-Path -LiteralPath $baselinePath -PathType Leaf) { Get-Sha256 $baselinePath } else { $null }

$adapterRoot = Join-Path $SourceRoot 'adapters\google-antigravity'
$skillRoot = Join-Path $adapterRoot 'skills\bim-bridge'
$statusScript = Join-Path $skillRoot 'scripts\Get-BimBridgeAntigravityStatus.ps1'
$configScript = Join-Path $skillRoot 'scripts\Get-BimBridgeAntigravityMcpConfig.ps1'
$launcherScript = Join-Path $skillRoot 'scripts\Start-BimBridgeAntigravityMcp.ps1'
$devLauncherScript = Join-Path $skillRoot 'scripts\Start-BimBridgeAntigravityDevMcp.ps1'
$skillPath = Join-Path $skillRoot 'SKILL.md'
$setupPath = Join-Path $skillRoot 'references\setup.md'
$readmePath = Join-Path $adapterRoot 'README.md'
$templatePath = Join-Path $adapterRoot 'mcp.template.json'
$devTemplatePath = Join-Path $adapterRoot 'mcp.dev.template.json'
$docPath = Join-Path $SourceRoot 'docs\google-antigravity-adapter.md'

foreach ($path in @($statusScript, $configScript, $launcherScript, $devLauncherScript, $skillPath, $setupPath, $readmePath, $templatePath, $devTemplatePath, $docPath)) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw "Missing Google Antigravity adapter file: $path"
    }
}
Write-Host 'PASS Google Antigravity adapter file layout is complete'

foreach ($script in @($statusScript, $configScript, $launcherScript, $devLauncherScript)) {
    $tokens = $null
    $errors = $null
    [void][Management.Automation.Language.Parser]::ParseFile($script, [ref]$tokens, [ref]$errors)
    if ($errors.Count -gt 0) {
        throw "PowerShell parse failure in $script`: $($errors[0].Message)"
    }
}
Write-Host 'PASS Google Antigravity adapter scripts parse cleanly'

foreach ($script in @($statusScript, $launcherScript)) {
    $tokens = $null
    $errors = $null
    $ast = [Management.Automation.Language.Parser]::ParseFile($script, [ref]$tokens, [ref]$errors)
    $commandCalls = $ast.FindAll({ param($node) $node -is [Management.Automation.Language.CommandAst] }, $true)
    foreach ($call in $commandCalls) {
        if ($call.GetCommandName() -ieq 'Get-FileHash') {
            throw "Script must compute SHA-256 via .NET without invoking Get-FileHash: $script"
        }
    }
}
Write-Host 'PASS Status and launcher scripts avoid Get-FileHash cmdlet dependency'

$skillContent = Get-Content -LiteralPath $skillPath -Raw
foreach ($required in @('name: bim-bridge', 'description:', 'Get-BimBridgeAntigravityStatus.ps1', 'create_project', 'open_project')) {
    if (-not $skillContent.Contains($required)) {
        throw "SKILL.md missing required content: $required"
    }
}
$installedTemplate = Get-Content -LiteralPath $templatePath -Raw | ConvertFrom-Json
$devTemplate = Get-Content -LiteralPath $devTemplatePath -Raw | ConvertFrom-Json
if ([string]$installedTemplate.mcpServers.'bim-bridge'.command -ne 'powershell.exe' -or
    [string]$devTemplate.mcpServers.'bim-bridge-dev'.command -ne 'powershell.exe') {
    throw 'MCP template JSON files do not declare expected powershell.exe stdio servers.'
}
Write-Host 'PASS Skill and MCP templates match Antigravity format'

$installedCfg = (& $configScript -Mode Installed) | ConvertFrom-Json
$devCfg = (& $configScript -Mode Dev) | ConvertFrom-Json
$bothCfg = (& $configScript -Mode Both) | ConvertFrom-Json
if ($installedCfg.mcpServers.'bim-bridge'.PSObject.Properties['url'] -or
    $devCfg.mcpServers.'bim-bridge-dev'.PSObject.Properties['url']) {
    throw 'Generated MCP configuration must remain local stdio (no remote url).'
}
if ([IO.Path]::GetFullPath([string]@($installedCfg.mcpServers.'bim-bridge'.args)[-1]) -ne [IO.Path]::GetFullPath($launcherScript)) {
    throw 'Installed MCP config does not target Start-BimBridgeAntigravityMcp.ps1.'
}
if ([IO.Path]::GetFullPath([string]@($devCfg.mcpServers.'bim-bridge-dev'.args)[-1]) -ne [IO.Path]::GetFullPath($devLauncherScript)) {
    throw 'Dev MCP config does not target Start-BimBridgeAntigravityDevMcp.ps1.'
}
if (-not ($bothCfg.mcpServers.PSObject.Properties['bim-bridge'] -and $bothCfg.mcpServers.PSObject.Properties['bim-bridge-dev'])) {
    throw 'Mode Both did not include both bim-bridge and bim-bridge-dev.'
}
Write-Host 'PASS MCP config generator is deterministic for Installed, Dev, and Both modes'

$temporaryRoot = Join-Path ([IO.Path]::GetTempPath()) ('bim-bridge-antigravity-test-' + [Guid]::NewGuid().ToString('N'))
$hostRoot = Join-Path $temporaryRoot 'host\test'
$mcpRoot = Join-Path $hostRoot 'mcp-server'
$runtimeDir = Join-Path $mcpRoot 'runtime\aec_runtime'
$pythonRoot = Join-Path $hostRoot 'python'
$agyConfigRoot = Join-Path $temporaryRoot 'antigravity-config'
$isolatedInstanceDir = Join-Path $temporaryRoot 'empty-instances'
New-Item -ItemType Directory -Force -Path $runtimeDir, $pythonRoot, $agyConfigRoot, $isolatedInstanceDir | Out-Null

try {
    Set-Content -LiteralPath (Join-Path $agyConfigRoot 'mcp_config.json') -Value '{"mcpServers":{"bim-bridge":{"command":"powershell.exe","args":[]}}}' -Encoding UTF8

    $fakeLauncher = Join-Path $hostRoot 'Start-BimBridgeMcp.ps1'
    $fakePython = Join-Path $pythonRoot 'python.exe'
    $fakeServer = Join-Path $mcpRoot 'aec_mcp_server.py'
    Set-Content -LiteralPath $fakeLauncher -Value '[Console]::Out.WriteLine("fake-agy-mcp:" + $env:BIM_BRIDGE_AGENT_ADAPTER)' -Encoding UTF8
    Set-Content -LiteralPath $fakePython -Value 'test' -Encoding UTF8
    Set-Content -LiteralPath $fakeServer -Value 'test' -Encoding UTF8

    $files = @($fakeLauncher, $fakePython, $fakeServer) | ForEach-Object {
        [ordered]@{ path = [IO.Path]::GetFullPath($_); sha256 = (Get-Sha256 $_) }
    }
    $validState = [ordered]@{
        schemaVersion = 4
        version = '2.0.0-test'
        launcher = [IO.Path]::GetFullPath($fakeLauncher)
        python = [IO.Path]::GetFullPath($fakePython)
        localMcpServer = [IO.Path]::GetFullPath($fakeServer)
        files = $files
    }
    $stateFile = Join-Path $temporaryRoot 'install-state.json'
    $validState | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $stateFile -Encoding UTF8

    # 1. Healthy status + capability gap detection (project_tools.py absent in fake Host)
    $status = (& $statusScript -StateRoot $temporaryRoot -AntigravityConfigRoot $agyConfigRoot -SourceRoot $SourceRoot) | ConvertFrom-Json
    if ([string]$status.status -ne 'healthy' -or [string]$status.adapter -ne 'google-antigravity') {
        throw "Healthy fixture returned unexpected status: $($status.status)"
    }
    if ($status.host.hasProjectTools -ne $false -or $status.devCheckout.hasProjectTools -ne $true -or $status.devCheckout.recommendedForProjectLifecycle -ne $true) {
        throw 'Status probe did not accurately detect Host vs checkout project_tools capability gap.'
    }
    Write-Host 'PASS Read-only status accepts healthy Host and detects project_tools capability gap'

    # 2. Tampered file detection
    Set-Content -LiteralPath $fakeServer -Value 'tampered' -Encoding UTF8
    $changed = (& $statusScript -StateRoot $temporaryRoot -AntigravityConfigRoot $agyConfigRoot -SourceRoot $SourceRoot) | ConvertFrom-Json
    if ([string]$changed.status -ne 'needs_repair' -or @($changed.host.changedFiles).Count -ne 1) {
        throw 'Tampered Host file was not reported as needs_repair.'
    }
    Set-Content -LiteralPath $fakeServer -Value 'test' -Encoding UTF8
    Write-Host 'PASS Read-only status detects tampered Host files'

    # 3. Malformed Antigravity mcp_config.json detection
    Set-Content -LiteralPath (Join-Path $agyConfigRoot 'mcp_config.json') -Value '{invalid json' -Encoding UTF8
    $badMcp = (& $statusScript -StateRoot $temporaryRoot -AntigravityConfigRoot $agyConfigRoot -SourceRoot $SourceRoot) | ConvertFrom-Json
    if ([string]$badMcp.status -ne 'invalid_mcp_config') {
        throw "Malformed mcp_config.json returned unexpected status: $($badMcp.status)"
    }
    Set-Content -LiteralPath (Join-Path $agyConfigRoot 'mcp_config.json') -Value '{"mcpServers":{"bim-bridge":{"command":"powershell.exe","args":[]}}}' -Encoding UTF8
    Write-Host 'PASS Read-only status detects malformed Antigravity mcp_config.json'

    # 4. Verified installed-Host launcher delegates with google-antigravity adapter identity
    $stderrPath = Join-Path $temporaryRoot 'delegate-stderr.txt'
    $output = (& powershell.exe -NoLogo -NoProfile -NonInteractive -File $launcherScript -StateRoot $temporaryRoot 2> $stderrPath) -join [Environment]::NewLine
    if ($LASTEXITCODE -ne 0 -or $output.Trim() -ne 'fake-agy-mcp:google-antigravity') {
        $errText = Get-Content -LiteralPath $stderrPath -Raw
        throw "Verified launcher failed to delegate cleanly. exit=$LASTEXITCODE out=$output err=$errText"
    }
    Write-Host 'PASS Installed-Host launcher verifies and delegates with google-antigravity identity'

    # 5. Reject launcher outside Host root
    $outsideLauncher = Join-Path $temporaryRoot 'outside.ps1'
    Set-Content -LiteralPath $outsideLauncher -Value "Write-Output 'unsafe'" -Encoding UTF8
    $outsideState = [ordered]@{
        schemaVersion = 4
        version = 'test'
        launcher = [IO.Path]::GetFullPath($outsideLauncher)
        python = [IO.Path]::GetFullPath($fakePython)
        localMcpServer = [IO.Path]::GetFullPath($fakeServer)
        files = @($outsideLauncher, $fakePython, $fakeServer) | ForEach-Object {
            [ordered]@{ path = [IO.Path]::GetFullPath($_); sha256 = (Get-Sha256 $_) }
        }
    }
    $outsideState | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $stateFile -Encoding UTF8
    $errFile = Join-Path $temporaryRoot 'outside-stderr.txt'
    $prevPref = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $outsideOut = (& powershell.exe -NoLogo -NoProfile -NonInteractive -File $launcherScript -StateRoot $temporaryRoot 2> $errFile) -join ''
        $outsideCode = $LASTEXITCODE
        $global:LASTEXITCODE = 0
    } finally { $ErrorActionPreference = $prevPref }
    $outsideErr = (Get-Content -LiteralPath $errFile -Raw) -replace '\s+', ' '
    if ($outsideCode -eq 0 -or -not [string]::IsNullOrWhiteSpace($outsideOut) -or $outsideErr -notmatch 'outside the BIM Bridge Host root') {
        throw "Launcher did not fail closed on outside path. code=$outsideCode out=$outsideOut err=$outsideErr"
    }
    Write-Host 'PASS Installed-Host launcher rejects paths outside Host root (stderr-only)'

    # 6. Reject hard-linked launcher
    $hardlinkAlias = Join-Path $temporaryRoot 'hardlink-outside.ps1'
    $null = & fsutil.exe hardlink create $hardlinkAlias $fakeLauncher 2>&1
    if ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $hardlinkAlias)) {
        $validState | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $stateFile -Encoding UTF8
        $hlErrFile = Join-Path $temporaryRoot 'hardlink-stderr.txt'
        $prevPref = $ErrorActionPreference
        try {
            $ErrorActionPreference = 'Continue'
            $hlOut = (& powershell.exe -NoLogo -NoProfile -NonInteractive -File $launcherScript -StateRoot $temporaryRoot 2> $hlErrFile) -join ''
            $hlCode = $LASTEXITCODE
            $global:LASTEXITCODE = 0
        } finally { $ErrorActionPreference = $prevPref }
        $hlErr = (Get-Content -LiteralPath $hlErrFile -Raw) -replace '\s+', ' '
        Remove-Item -LiteralPath $hardlinkAlias -Force
        if ($hlCode -eq 0 -or -not [string]::IsNullOrWhiteSpace($hlOut) -or $hlErr -notmatch 'multiple hard links') {
            throw "Launcher did not reject hard-linked script. code=$hlCode out=$hlOut err=$hlErr"
        }
        Write-Host 'PASS Installed-Host launcher rejects multi-hard-link alias'
    }

    # 7. Reject directory junction pointing outside Host root
    $outsideDir = Join-Path $temporaryRoot 'outside-dir'
    New-Item -ItemType Directory -Force -Path $outsideDir | Out-Null
    $juncTargetLauncher = Join-Path $outsideDir 'Start-BimBridgeMcp.ps1'
    Set-Content -LiteralPath $juncTargetLauncher -Value "Write-Output 'escaped'" -Encoding UTF8
    $juncPath = Join-Path $temporaryRoot 'host\junction-escape'
    $null = & cmd.exe /c mklink /J "`"$juncPath`"" "`"$outsideDir`"" 2>&1
    if ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $juncPath)) {
        $juncLauncher = Join-Path $juncPath 'Start-BimBridgeMcp.ps1'
        $juncState = [ordered]@{
            schemaVersion = 4
            version = 'test'
            launcher = [IO.Path]::GetFullPath($juncLauncher)
            python = [IO.Path]::GetFullPath($fakePython)
            localMcpServer = [IO.Path]::GetFullPath($fakeServer)
            files = @($juncLauncher, $fakePython, $fakeServer) | ForEach-Object {
                [ordered]@{ path = [IO.Path]::GetFullPath($_); sha256 = (Get-Sha256 $_) }
            }
        }
        $juncState | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $stateFile -Encoding UTF8
        $juncErrFile = Join-Path $temporaryRoot 'junction-stderr.txt'
        $prevPref = $ErrorActionPreference
        try {
            $ErrorActionPreference = 'Continue'
            $juncOut = (& powershell.exe -NoLogo -NoProfile -NonInteractive -File $launcherScript -StateRoot $temporaryRoot 2> $juncErrFile) -join ''
            $juncCode = $LASTEXITCODE
            $global:LASTEXITCODE = 0
        } finally { $ErrorActionPreference = $prevPref }
        $juncErr = (Get-Content -LiteralPath $juncErrFile -Raw) -replace '\s+', ' '
        $null = & cmd.exe /c rmdir "`"$juncPath`"" 2>&1
        if ($juncCode -eq 0 -or -not [string]::IsNullOrWhiteSpace($juncOut) -or $juncErr -notmatch 'resolves outside the BIM Bridge Host root') {
            throw "Launcher did not reject junction escape. code=$juncCode out=$juncOut err=$juncErr"
        }
        Write-Host 'PASS Installed-Host launcher rejects directory junction escape'
    }

    # 8. Real offline MCP stdio handshake against checkout dev runtime (isolated empty instance dir)
    $devHandshake = Invoke-McpHandshakeTest -ScriptPath $devLauncherScript -IsolatedInstanceDir $isolatedInstanceDir -Label 'Dev Checkout MCP'
    Write-Host ("PASS Dev checkout stdio MCP handshake succeeded (protocol={0}, tools={1})" -f $devHandshake.protocolVersion, $devHandshake.toolCount)

    # 9. Real offline MCP stdio handshake against installed Host (if installed on this machine)
    if (Test-Path -LiteralPath $realStatePath -PathType Leaf) {
        $hostHandshake = Invoke-McpHandshakeTest -ScriptPath $launcherScript -IsolatedInstanceDir $isolatedInstanceDir -Label 'Installed Host MCP'
        Write-Host ("PASS Installed Host stdio MCP handshake succeeded (protocol={0}, tools={1})" -f $hostHandshake.protocolVersion, $hostHandshake.toolCount)
    } else {
        Write-Host 'SKIP Installed Host stdio MCP handshake (Host not installed on this machine)'
    }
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

# Verify real Host state and protocol baseline were never mutated.
$realStateHashAfter = if (Test-Path -LiteralPath $realStatePath -PathType Leaf) { Get-Sha256 $realStatePath } else { $null }
$baselineHashAfter = if (Test-Path -LiteralPath $baselinePath -PathType Leaf) { Get-Sha256 $baselinePath } else { $null }
if ($realStateHashBefore -ne $realStateHashAfter) {
    throw 'Real install-state.json changed during test run!'
}
if ($baselineHashBefore -ne $baselineHashAfter) {
    throw 'protocol/v1/baseline.json changed during test run!'
}
Write-Host 'PASS Real Host install-state and protocol/v1/baseline.json remained byte-identical'
