### Removed

- The `keeper_tool_call` event no longer carries what a tool was given or what it answered: `tool_args`, `tool_result`, `tool_args_preview`, `tool_output_preview`, `error_text` and `tool_io_redacted` are gone. No screen read them. The event still names the tool, the turn, the time it took and how it ended. A client that needs the rest reads `GET /api/v1/keepers/<name>/tool-calls`.

### Fixed

- When a tool failed in a Keeper on Claude Code or Codex, the event quoted the start of the error without masking the secrets in it. It quotes nothing now.
