---
name: bim-bridge
description: Inspect, model, draw, change, and verify live Autodesk Revit and AutoCAD sessions on this Windows PC through the installed BIM Bridge Host and its MCP tools. Use when the user asks about BIM Bridge, Revit, or AutoCAD — setting it up, checking the connection, reading the open model or selection, creating or editing elements, or verifying results.
---

# BIM Bridge for Claude Code

The `bim-bridge` MCP server from this plugin is the only route into Revit or
AutoCAD. Its tools appear in Claude Code as `mcp__plugin_bim-bridge_bim-bridge__aec_*`
(or `mcp__bim-bridge__aec_*` when configured with `claude mcp add`). The
`aec_*` names are shared compatibility identifiers; never rename them or invent a
Claude-only request model. All Autodesk API work happens inside the matching
Autodesk process via its connector.

## First activation gate

At the first activation in a session, before any MCP call, run the read-only
status probe that ships next to this file (use this skill's base directory):

```bash
powershell.exe -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "<skill-base-dir>/scripts/Get-BimBridgeClaudeStatus.ps1"
```

Run it again only after the Host, plugin, MCP configuration, or Autodesk process
state changes.

- `healthy` → continue to the MCP workflow. Follow `nextStep` (for example, open
  Revit and a model if nothing is running).
- `not_installed`, `needs_repair`, `needs_upgrade` → read
  [setup.md](references/setup.md), report the status and stop. This adapter
  requires an existing verified Host. Never install or repair native components.
- If the MCP server shows as failed in `/mcp`, run the probe; the launcher
  wrapper refuses to start when the Host is missing or its launcher hash changed.

## MCP workflow

1. Call `aec_list_providers` with `probe: true`; do not assume a provider name or
   precedence.
2. Call `aec_list_instances` to find running Revit/AutoCAD sessions. If several
   are compatible, pick the target from application, version, and document; ask
   only when the user's intent does not determine one. If Revit is not running,
   crashed, or shows no document, follow "Starting Revit and opening a model" in
   [tool-routing.md](references/tool-routing.md): start Revit with no file, verify
   it, then use `open_document`.
3. Use `aec_get_document_info` and `aec_get_selection` to read the current
   state before any change.
4. Find structured tools with `aec_search_provider_tools`, read the schema with
   `aec_get_provider_tool_schema`, and call `aec_call_provider_read` or
   `aec_call_provider_write` as classified.
5. For a write, call it with `dryRun: true` first, then execute only the bounded
   change the user asked for against the exact instance and document.
6. Use `aec_execute_read` / `aec_execute_write` (arbitrary in-process C#) only
   when discovery proves no structured tool covers the operation. Both carry
   ambient Autodesk-process and OS authority — treat them as critical even for a
   query. Read [tool-routing.md](references/tool-routing.md) before writing that
   code. Never send Revit API code to AutoCAD or the reverse.
7. Never fall back to dynamic code, another provider, or another instance after a
   structured write was denied, invalid, failed, or may have started mutating.
8. Read back identifiers, geometry, properties, counts, and relationships that
   define success. For creation/layout work follow
   [drawing-quality.md](references/drawing-quality.md), including the discovered
   view-capture capability for a focused visual check when appearance matters.

For multi-agent or queued work (`task_status`, resident family jobs) read
[multi-agent-tasks.md](references/multi-agent-tasks.md).

## Claude Code permissions and safety

- Claude Code's permission prompt is the single user-facing approval layer;
  Revit and AutoCAD show no second dialog. Read-only tools (`aec_list_*`,
  `aec_get_*`, `aec_search_provider_tools`) may be pre-allowed; do not add a
  blanket allow rule for the whole server, `aec_call_provider_write`, or
  `aec_execute_*`.
- `--dangerously-skip-permissions` or an accept-all mode does not weaken BIM
  Bridge authentication, target checks, policy, transactions, or rollback; never
  present it as a safety bypass.
- Use disposable models for write testing and keep backups.
- Stop on any target, authentication, transaction, or version mismatch.
- Do not claim completion until structured readback (and a focused visual
  check when it matters) passes. After two failed correction passes, stop and
  report instead of looping.
