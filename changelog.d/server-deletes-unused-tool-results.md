### Upgrade notes

- Before you start the new version, look at `[maintenance]
  jsonl_retention_days` (30 by default). Stored tool results now go after that
  many days too. To keep them longer, raise it first: the server reads it when
  it starts.
- The first run can start right after the upgrade and deletes the whole backlog.
  It goes by when a result's file was last written. Older versions noted no
  read there, and did not always note the same result coming up again.

### Changed

- The server now deletes stored tool results nobody uses, once a day. A result
  goes when no record names it and nothing wrote or read it for
  `[maintenance] jsonl_retention_days` (30 by default). Before, the server only
  counted them. Attachments are never deleted. While the workspace holds an
  entry the server does not know or a record it cannot read, nothing is
  deleted, and the server log says which one. The log line
  `tool blob sweep: deleted=` gives the count and the size.
- A digest that a post, a Task or a wiki page only quotes as text does not keep
  the result. A stored-result reference in a record does.
- The full text of a web page may have to be fetched again after that time. The
  stored result is its only copy.

### Removed

- `masc-deployment-preflight-helper tool-blob-maintenance` is gone. The server
  now does this by itself. The command did not look at
  `jsonl_retention_days`, so its second run could delete a result made a moment
  before. Its `.masc/tool_blob_maintenance/candidates.json` can be deleted.
- `.masc/tool_blob_maintenance/candidates-v2` is no longer written or read. A
  file left there can be deleted.
