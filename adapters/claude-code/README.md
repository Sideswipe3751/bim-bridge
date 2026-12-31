# BIM Bridge for Claude Code

Experimental Claude Code adapter. It lets Claude Code inspect and control live
Revit (and AutoCAD) sessions through the same agent-independent BIM Bridge Host
and stdio MCP projection used by the other adapters. It contains no Autodesk
logic and no Claude-specific runtime.

```text
Claude Code ──stdio MCP──> Start-BimBridgeClaudeMcp.ps1 (verifies Host)
                              └─> %LOCALAPPDATA%\BIM Bridge\host\<ver>\Start-BimBridgeMcp.ps1
                                    └─> private Python + aec_mcp_server.py (runtime, policy)
                                          └─127.0.0.1 + bearer token─> BIM Bridge add-in in Revit/AutoCAD
```

## Quick start (Windows x64)

1. **Check the existing Host** from the checkout in Windows PowerShell.

   ```powershell
   & .\adapters\claude-code\skills\bim-bridge\scripts\Get-BimBridgeClaudeStatus.ps1
   ```

   Stop unless the Host is healthy. The plugin cannot install, repair, upgrade,
   sign or remove native components. Check advertised capabilities before use.

2. **Install the plugin in Claude Code**:

   ```text
   /plugin marketplace add C:\path\to\bim-bridge
   /plugin install bim-bridge@bim-bridge
   ```

   (`/plugin marketplace add <owner>/bim-bridge` works for a GitHub fork.)

3. **Restart Claude Code and Revit**, open a model, then check `/mcp` shows
   `bim-bridge` connected. Ask, for example: "List the open Revit instances and
   tell me the active document and current selection."

## Without the plugin

```powershell
& .\adapters\claude-code\skills\bim-bridge\scripts\Get-BimBridgeClaudeMcpConfig.ps1 -Style command
```

Run the printed `claude mcp add ...` line (user scope), or use `-Style project`
and merge the entry into a project `.mcp.json`. The generator never edits Claude
Code configuration itself.

## Permissions

Claude Code prompts for access. Runtime policy and task ownership still apply. A reasonable
`settings.json` pre-allows only read tools:

```json
{
  "permissions": {
    "allow": [
      "mcp__plugin_bim-bridge_bim-bridge__aec_list_providers",
      "mcp__plugin_bim-bridge_bim-bridge__aec_list_instances",
      "mcp__plugin_bim-bridge_bim-bridge__aec_get_document_info",
      "mcp__plugin_bim-bridge_bim-bridge__aec_get_selection",
      "mcp__plugin_bim-bridge_bim-bridge__aec_search_provider_tools",
      "mcp__plugin_bim-bridge_bim-bridge__aec_get_provider_tool_schema"
    ]
  }
}
```

Keep `aec_call_provider_*`, `aec_execute_read`, and `aec_execute_write` on
prompt; the last two run arbitrary C# inside Revit.

## Files

| Path | Purpose |
| --- | --- |
| `../../.claude-plugin/marketplace.json` | Repository marketplace entry |
| `.claude-plugin/plugin.json` | Plugin manifest |
| `.mcp.json` | stdio server via `${CLAUDE_PLUGIN_ROOT}` |
| `skills/bim-bridge/SKILL.md` | Workflow and safety rules for Claude |
| `skills/bim-bridge/scripts/Get-BimBridgeClaudeStatus.ps1` | Read-only probe |
| `skills/bim-bridge/scripts/Start-BimBridgeClaudeMcp.ps1` | Verified launcher wrapper |
| `skills/bim-bridge/scripts/Get-BimBridgeClaudeMcpConfig.ps1` | Fallback config printer |

Tests: `tests\adapters\claude-code\Test-ClaudeCodeAdapter.ps1`.
See [the adapter guide](../../docs/claude-code-adapter.md).
