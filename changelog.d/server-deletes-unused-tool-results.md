### Changed

- The server now deletes stored tool results nobody uses, once a day. A result
  goes when no record names it and nothing wrote or read it for
  `[maintenance] jsonl_retention_days` (30 by default). Before, the server only
  counted them. Attachments are never deleted. While the workspace holds an
  entry the server does not know or a record it cannot read, nothing is
  deleted, and the server log says which one. The log line
  `tool blob sweep: deleted=` gives the count and the size.
- The full text of a web page may have to be fetched again after that time. The
  stored result is its only copy.

### Removed

- `.masc/tool_blob_maintenance/candidates-v2` is no longer written or read. A
  file left there can be deleted.
