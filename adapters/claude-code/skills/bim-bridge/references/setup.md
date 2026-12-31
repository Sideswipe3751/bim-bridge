# Claude Code adapter setup

The Claude Code adapter connects Claude Code to the neutral BIM Bridge Host. The
Host (private Python runtime, MCP server, Revit/AutoCAD connectors) is shared by
every agent adapter and is installed once per Windows user.

## Read-only status

Run `../scripts/Get-BimBridgeClaudeStatus.ps1` relative to this file and report:

- install-state path, schema, installed vs expected Host version, install mode;
- launcher, private Python, and MCP server integrity (missing/changed files);
- Revit add-in manifests for each installed Revit version;
- connector descriptor evidence (count and newest timestamp only, no tokens);
- running Revit and AutoCAD processes.

| Status | Meaning | Next action |
| --- | --- | --- |
| `healthy` | Host present and intact | Continue with MCP discovery |
| `not_installed` | No Host state | Report the missing Host and stop |
| `needs_repair` | Missing or changed critical file or manifest | Report the integrity failure and stop |
| `needs_upgrade` | Host and adapter versions differ | Report both versions and stop |

Use an existing verified Host. Do not install or sign binaries, modify trust,
repair registrations or substitute a source checkout. If Revit presents
a trust dialog, stop and ask the operator to review it.

## MCP configuration

Preferred: the plugin. From Claude Code:

```text
/plugin marketplace add <checkout path or GitHub owner/repo>
/plugin install bim-bridge@bim-bridge
```

Fallback without the plugin: run `../scripts/Get-BimBridgeClaudeMcpConfig.ps1
-Style command` and execute the printed `claude mcp add` line, or run it with
`-Style project` and merge the `bim-bridge` entry into a project `.mcp.json`.
The generator only prints; it never edits Claude Code configuration.

Use `/mcp` to confirm the `bim-bridge` server is connected. If it failed, its
stderr names the integrity check that refused to start.

## In Revit

Connectors register automatically when Revit loads the add-in. If structured
providers are installed, click **Revit MCP Switch** once per Revit session to
start the structured-provider listener. Use a disposable model for write tests.
