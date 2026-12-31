### Removed

- `masc-deployment-preflight-helper tool-blob-maintenance` is gone. The server
  now does this by itself. The command did not look at
  `jsonl_retention_days`, so its second run could delete a result made a moment
  before. Its `.masc/tool_blob_maintenance/candidates.json` can be deleted.
