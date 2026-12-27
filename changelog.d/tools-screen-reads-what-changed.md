### Changed

- Observability > Tools reads a list again only when the server says that list changed. The skill list no longer reads again when a Keeper calls a tool, and it keeps its rows when a later read fails. The buttons that stood over the skill list and the MCP client list appear only when a read has failed or is slow.
