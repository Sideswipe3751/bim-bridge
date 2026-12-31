---
name: bim-bridge
description: Inspect, model, draw, and verify local Autodesk Revit and AutoCAD sessions in Google Antigravity through the shared BIM Bridge Host and stdio MCP Runtime.
---

# BIM Bridge for Google Antigravity

Use the configured local stdio `bim-bridge` (installed Host) or `bim-bridge-dev` (checkout development runtime) MCP server as the only route into local Revit or AutoCAD. The existing `aec_*` MCP tool names are shared version-1 compatibility identifiers; do not rename them or invent a Google-specific request model.

Never expose local Revit or AutoCAD connector endpoints to the public internet, never create tunnels, and never substitute pay-as-you-go Gemini API Key or Vertex AI calls for the user's Google Antigravity account subscription.

## First activation gate

At the first activation in every Google Antigravity task concerning BIM Bridge, Revit, or AutoCAD, run the read-only status probe shipped beside this skill:

```powershell
& .\adapters\google-antigravity\skills\bim-bridge\scripts\Get-BimBridgeAntigravityStatus.ps1
```

Run it again only after the Host, MCP configuration, or Autodesk process state changes.

- Continue to MCP only when `status` is `healthy`.
- If `runningAutodesk` indicates another client (such as Kimi or Codex) is actively using Revit, stop before touching Revit or calling connector tools, report what is ready, and wait until the user confirms Revit is idle.
- For `not_installed` or `needs_repair`, read `references/setup.md`, report exact evidence, and stop. This adapter does not mutate `%LOCALAPPDATA%\BIM Bridge` or Autodesk add-in manifests.
- If `devCheckout.recommendedForProjectLifecycle` is `true`, use `bim-bridge-dev` when exercising Revit Home `create_project` / `open_project`, task coordination, or resident family sessions; keep `bim-bridge` for the installed Host baseline.

## MCP workflow

1. Call `aec_list_instances` first and bind the exact `instanceId` and document state (`document: null` only at Revit Home for `create_project` / `open_project`).
2. Call `aec_list_providers` with `probe: true` and discover capabilities dynamically via `aec_search_provider_tools` and `aec_get_provider_tool_schema`.
3. For Revit Home project creation or opening, inspect the actual schema of `create_project` or `open_project` under `revit.connector.v1`, run with `dryRun: true` first, and execute with `dryRun: false` only against a disposable local `.rvt` path when authorized.
4. Read current state before changing it. Preview writes with `dryRun: true` when supported.
5. Do not fall back to arbitrary code after a structured write is denied, invalid, failed, or may have started mutation.
6. After writes, perform structured readback of identifiers, dimensions, properties, and relationships, plus focused view capture when visual layout matters.

## Safety and isolation

- Keep Google Antigravity's built-in tool approval policy active; do not add a second approval dialog inside Revit or bypass BIM Bridge exact-target, transaction, or rollback rules.
- Treat `aec_execute_read` and `aec_execute_write` as critical dynamic-code capabilities with ambient Autodesk-process authority.
- Never attach live acceptance or smoke tests to a user or competition project; use disposable temporary `.rvt` files only.
- Never overwrite the installed Host, switch global Revit manifests permanently, or modify Codex, Kimi, WorkBuddy, or DeepSeek Harness configurations.

For setup, dual-mode configuration, backup, and rollback instructions, read `references/setup.md`.
