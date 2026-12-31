# Google Antigravity adapter

## Status

The Google Antigravity adapter is experimental and targets Google Antigravity Desktop on Windows x64. It mounts the existing BIM Bridge stdio MCP projection (`aec_*` version-1 compatibility surface) over the shared `BimBridgeRuntime` and does not certify a new Contract-v2 adapter, Autodesk connector, or native Host release.

## Components

- `adapters/google-antigravity/skills/bim-bridge/SKILL.md`: Google Antigravity skill with first-activation preflight, Revit Home project lifecycle rules, and safety boundaries.
- `adapters/google-antigravity/skills/bim-bridge/scripts/Get-BimBridgeAntigravityStatus.ps1`: Read-only status probe for `%USERPROFILE%\.gemini\config\mcp_config.json`, `%LOCALAPPDATA%\BIM Bridge\install-state.json`, critical file SHA-256 hashes (via .NET), checkout capability gaps, and running Autodesk processes.
- `adapters/google-antigravity/skills/bim-bridge/scripts/Start-BimBridgeAntigravityMcp.ps1`: Verified stdio launcher wrapper for the installed Host (`BIM_BRIDGE_AGENT_ADAPTER=google-antigravity`). Enforces schema v4, lexical and Win32 real-path containment under `<StateRoot>\host\`, non-reparse-point and single-hard-link checks, and .NET SHA-256 verification before delegating to `Start-BimBridgeMcp.ps1`.
- `adapters/google-antigravity/skills/bim-bridge/scripts/Start-BimBridgeAntigravityDevMcp.ps1`: Isolated development checkout stdio launcher (`BIM_BRIDGE_AGENT_ADAPTER=google-antigravity-dev`) using verified local Python with `plugins/aec-codex/mcp-server/aec_mcp_server.py` and `runtime/aec_runtime`. Used when the installed Host lacks checkout capabilities such as Revit Home `create_project` / `open_project`, task coordination, or family session tools.
- `adapters/google-antigravity/skills/bim-bridge/scripts/Get-BimBridgeAntigravityMcpConfig.ps1`: Read-only JSON generator for `mcp_config.json` (`-Mode Installed | Dev | Both`).
- `adapters/google-antigravity/mcp.template.json` and `mcp.dev.template.json`: Documentation templates only.
- `tests/adapters/google-antigravity/Test-GoogleAntigravityAdapter.ps1`: Automated static, security-containment, and offline MCP stdio handshake test suite.

## Architecture contract

Preserved without alteration:

- `runtime/aec_runtime` remains free of Google/Antigravity SDK imports and agent-specific policy.
- The single versioned BIM Bridge Contract and ten version-1 `aec_*` MCP tool names/schemas remain untouched.
- Installed Host binaries (`%LOCALAPPDATA%\BIM Bridge`), global Autodesk manifests, the release installer, and Codex/Kimi/WorkBuddy/DeepSeek Harness configurations remain untouched.
- Local stdio transport only: no public internet exposure, no tunnels, and no Gemini API Key or Vertex AI pay-as-you-go calls.

## Acceptance

1. Offline adapter and MCP handshake tests pass (`tests/adapters/google-antigravity/Test-GoogleAntigravityAdapter.ps1`) without touching any running Revit process.
2. `%USERPROFILE%\.gemini\config\mcp_config.json` is backed up before merge and contains only the required `bim-bridge` / `bim-bridge-dev` stdio entries.
3. After restarting Google Antigravity Desktop and confirming Revit is idle (no other client testing), run live Revit 2024 end-to-end verification in a disposable temporary project: `aec_list_instances`, Revit Home `create_project` / `open_project` discovery + `dryRun` + execution, bounded test wall creation + readback + focused view capture + save/close/reopen/readback, family session and failure/rollback checks.
