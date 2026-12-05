### Removed

- `Client_identity.from_mcp_params` no longer reads an unprefixed `agent_name` argument as the caller name. The caller name comes from `_agent_name`, which both MCP doors (HTTP and stdio) write on every `tools/call`, or from the system fallback when it is absent. Tools that declare `agent_name` as their own target argument read it as before. Only a direct executor call that carries no `_agent_name` was affected (#PR).
