# Google Antigravity adapter setup

This experimental adapter connects Google Antigravity Desktop to BIM Bridge over local stdio MCP. It does not install, repair, upgrade, or uninstall the BIM Bridge Host.

## 1. Read-only status check

Run `../scripts/Get-BimBridgeAntigravityStatus.ps1` and verify:

- `antigravity.detected` and `antigravity.mcpConfigPath` (`%USERPROFILE%\.gemini\config\mcp_config.json`);
- `host.statePath`, `host.installedVersion`, `host.stateSchemaVersion` (`4`), and empty `missingFiles` / `changedFiles`;
- `host.hasProjectTools` vs `devCheckout.hasProjectTools` to see whether the installed Host includes Revit Home `create_project` / `open_project`;
- `runningAutodesk` to confirm whether Revit or AutoCAD is currently occupied before any live test.

## 2. Local MCP configuration

Generate the exact JSON configuration without mutating files:

```powershell
& .\adapters\google-antigravity\skills\bim-bridge\scripts\Get-BimBridgeAntigravityMcpConfig.ps1 -Mode Both
```

Before editing `%USERPROFILE%\.gemini\config\mcp_config.json`:

1. Create a timestamped backup copy in `%USERPROFILE%\.gemini\config\`.
2. Merge only the `bim-bridge` and (when checkout capabilities are needed) `bim-bridge-dev` keys into `mcpServers`. Do not remove unrelated MCP servers.
3. Restart Google Antigravity Desktop (or reload MCP servers) and start a new conversation so the Language Server spawns the stdio MCP server(s) and registers the ten `aec_*` tools.

## 3. Installed Host vs Development Checkout

- `bim-bridge`: Runs `Start-BimBridgeAntigravityMcp.ps1`, which validates `%LOCALAPPDATA%\BIM Bridge\install-state.json`, checks launcher containment (no reparse point, single hard link, real path inside `<StateRoot>\host\`), verifies SHA-256 via .NET, sets `BIM_BRIDGE_AGENT_ADAPTER=google-antigravity`, and delegates to `Start-BimBridgeMcp.ps1`.
- `bim-bridge-dev`: Runs `Start-BimBridgeAntigravityDevMcp.ps1`, which resolves a verified local Python 3 interpreter (preferring the installed Host's private Python or a verified local Python 3, skipping the Microsoft Store stub), sets `BIM_BRIDGE_RUNTIME_ROOT=<repo>\runtime` and `BIM_BRIDGE_AGENT_ADAPTER=google-antigravity-dev`, and launches `plugins\aec-codex\mcp-server\aec_mcp_server.py`.

Note that live Revit Home `create_project` and `open_project` execution also requires a connector build with those capabilities. When Revit is idle and no other client is testing, `eng\Start-RevitProjectSession.ps1 -Version 2024` can launch an isolated, reversible development Revit session from Home without modifying the installed Host. Never run it while another client is using Revit.

## 4. Rollback

1. Restore the backup over `%USERPROFILE%\.gemini\config\mcp_config.json`, or delete the `bim-bridge` and `bim-bridge-dev` entries from `mcpServers`.
2. Restart Google Antigravity Desktop.
3. If you also want to remove the adapter files from the checkout, delete `adapters/google-antigravity/`, `tests/adapters/google-antigravity/`, and `docs/google-antigravity-adapter.md`.
