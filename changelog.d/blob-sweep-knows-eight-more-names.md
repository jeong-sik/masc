### Fixed

- Old tool results and attachments can be cleaned up again in a workspace that
  holds `mcp-tasks`, `panel`, `media-readings`, `skill-history`, `graphql-hive`,
  `workspace-pool.disabled`, `runtime_params.json` or `exports` directly below
  `.masc`. The cleanup did not know these names and deletes nothing while it
  sees an unknown one. Results that a finished MCP request or a panel record
  names are kept.
