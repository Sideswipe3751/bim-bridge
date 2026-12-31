# Claude Code adapter

Status: experimental. Not certified until an independent Claude Code end-to-end
acceptance (install → `/mcp` connected → read → previewed write → readback in a
disposable Revit model) is recorded.

## Shape

The adapter follows the same thin-adapter contract as WorkBuddy and Kimi:

- `.claude-plugin/marketplace.json` at the repository root lists one plugin whose
  source is `./adapters/claude-code`.
- The plugin contributes one Skill (`skills/bim-bridge`) and one stdio MCP
  server (`.mcp.json`) launched through `${CLAUDE_PLUGIN_ROOT}`, so the manifest
  stays relocatable inside Claude Code's plugin cache.
- `Start-BimBridgeClaudeMcp.ps1` validates `install-state.json` schema 4, that
  the recorded launcher is inside `<StateRoot>\host\`, is not a reparse point,
  resolves inside the Host root, has a single hard link, and matches its
  recorded SHA-256 (computed through .NET). It then sets
  `BIM_BRIDGE_AGENT_ADAPTER=claude-code` and delegates stdio. Diagnostics go to
  stderr only; refusals exit 1.
- `Get-BimBridgeClaudeStatus.ps1` is read-only. It does not require the
  `claude` CLI on `PATH` (the desktop app and IDE hosts run Claude Code without
  it); CLI discovery is reported as information only.
- `Get-BimBridgeClaudeMcpConfig.ps1` prints a project `.mcp.json` object or a
  `claude mcp add` command line. It never writes Claude Code configuration.

## Existing Host requirement

Use a healthy installed Host. Missing or mismatched installations stop the
workflow. The adapter cannot provision the Host, sign local connectors or
change Autodesk registration. Check advertised capabilities before use.

## Acceptance checklist

1. `tests\adapters\claude-code\Test-ClaudeCodeAdapter.ps1` passes.
2. Missing, unavailable and modified launchers stop before execution.
3. `/plugin install bim-bridge@bim-bridge`, restart, `/mcp` shows connected.
4. Status probe returns `healthy`; `aec_list_instances` sees the open Revit model.
5. A structured read, a `dryRun: true` write preview, an executed bounded write
   in a disposable model, and structured readback all succeed.
