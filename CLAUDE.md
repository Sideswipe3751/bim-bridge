@AGENTS.md

## Claude Code notes

- The Claude Code adapter lives in `adapters/claude-code/` with its marketplace
  entry in `.claude-plugin/marketplace.json`. Keep it thin: no Autodesk or
  runtime logic, no edits to Claude Code user configuration from scripts.
- Use an existing, verified BIM Bridge Host. If unavailable, report the
  read-only diagnostics and stop. See the adapter README.
- Adapter tests: `tests\adapters\claude-code\Test-ClaudeCodeAdapter.ps1`
  (Windows PowerShell 5.1).
