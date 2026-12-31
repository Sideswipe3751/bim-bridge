# BIM Bridge for Google Antigravity

This directory contains an isolated, experimental Google Antigravity compatibility adapter for BIM Bridge. It reuses the existing agent-independent BIM Bridge Runtime, version-1 `aec_*` stdio MCP projection, policy layer, and installed Autodesk connectors.

It does **not** install, repair, upgrade, or uninstall the native BIM Bridge Host, does **not** modify global Revit add-in manifests or AutoCAD bundles, does **not** expose local Revit endpoints to the public internet or create tunnels, and does **not** call Gemini API Key, Vertex AI, or pay-as-you-go APIs.

## Two isolated stdio entry points

1. **Installed Host (`bim-bridge`)** — `skills/bim-bridge/scripts/Start-BimBridgeAntigravityMcp.ps1`
   - Reads `%LOCALAPPDATA%\BIM Bridge\install-state.json` (schema v4).
   - Verifies that the recorded `Start-BimBridgeMcp.ps1` is lexically and physically contained under `<StateRoot>\host\`, is not a reparse point, has a single hard link, and matches its recorded SHA-256 hash.
   - Sets `BIM_BRIDGE_AGENT_ADAPTER=google-antigravity` and delegates stdio directly to the installed Host launcher.
2. **Checkout Development Runtime (`bim-bridge-dev`)** — `skills/bim-bridge/scripts/Start-BimBridgeAntigravityDevMcp.ps1`
   - Use when the installed Host (for example `2.0.0-alpha.1`) lacks checkout-only capabilities such as Revit Home `create_project`/`open_project`, multi-client task coordination, or resident family session tools.
   - Uses a verified local Python 3 interpreter together with this checkout's `plugins/aec-codex/mcp-server/aec_mcp_server.py` and `runtime/aec_runtime`.
   - Sets `BIM_BRIDGE_AGENT_ADAPTER=google-antigravity-dev` without overwriting `%LOCALAPPDATA%\BIM Bridge` or touching installed Autodesk manifests.

## Setup (Google Antigravity Desktop)

1. Run the read-only preflight check:

   ```powershell
   & .\adapters\google-antigravity\skills\bim-bridge\scripts\Get-BimBridgeAntigravityStatus.ps1
   ```

2. Generate the exact absolute-path MCP snippet (read-only; never edits your config automatically):

   ```powershell
   # Installed Host only:
   & .\adapters\google-antigravity\skills\bim-bridge\scripts\Get-BimBridgeAntigravityMcpConfig.ps1 -Mode Installed

   # Both installed Host and checkout development runtime:
   & .\adapters\google-antigravity\skills\bim-bridge\scripts\Get-BimBridgeAntigravityMcpConfig.ps1 -Mode Both
   ```

3. Back up `%USERPROFILE%\.gemini\config\mcp_config.json` before editing, then merge only the generated `bim-bridge` (and optionally `bim-bridge-dev`) entries into `mcpServers`.
4. Reload MCP servers or restart Google Antigravity Desktop and inspect active servers under **Additional Options (...) > MCP Servers** (or Skills & Customizations).

## Rollback

Restore your backup of `%USERPROFILE%\.gemini\config\mcp_config.json` (or remove the `bim-bridge` and `bim-bridge-dev` keys from `mcpServers`), then restart Google Antigravity Desktop. No Host binaries, Autodesk manifests, or other client configurations are modified by this adapter.

See [the adapter documentation](../../docs/google-antigravity-adapter.md) and [setup reference](skills/bim-bridge/references/setup.md) for details.
