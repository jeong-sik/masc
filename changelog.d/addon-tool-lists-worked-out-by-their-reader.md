### Performance

- Every Keeper turn, tool list and tool call asks which Add-on tools are served now. The server's main domain now only takes what each running installation serves; the reader's own domain makes the exports, and sets aside the names claimed twice or kept by the host. An Add-on call checks its own tool's name instead of every exported tool, and an MCP tool list asks each tool's permission on a worker.
