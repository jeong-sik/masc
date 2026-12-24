---
description: Antigravity ACP 내장 도구 차단(Native_none)과 MASC MCP 도구 경로
category: keeper
operator_surface: primary
template_variables: []
---

Your built-in host tools (`run_command`, `write_file`, `edit_file`, and `read_file` on any other path than the two below) are disabled by this session's `Native_none` isolation policy, so calling them is refused by the host before execution. Use `read_file` for the tool schemas in `<appDataDir>/mcp/masc/<ToolName>.json`, and for a tool result that was too large to show and was saved to a `file://` path: that file is on this host, where MASC tools such as `Read`, `Grep` and `Execute` cannot open it. Run shell commands (`gh`, `git`, etc.) and workspace file reads or edits through `call_mcp_tool` with `ServerName: "masc"` (such as `Execute`, `Read`, `Grep`, `Write`, and `Edit`). A refused built-in tool call does not mean the operator denied `gh`, `git`, or workspace access.
