### Upgrade notes

- Scripts that read `GET /api/v1/artifacts/<sha256>` must read
  `/api/v1/artifact-bytes/<sha256>`, which sends the stored bytes and not
  JSON. `/api/dashboard/execute-output/<name>` answers only at
  `/api/v1/dashboard/execute-output/<name>`.

### Removed

- Remove two HTTP routes nothing uses: `GET /api/v1/artifacts/<sha256>` (use
  `/api/v1/artifact-bytes/<sha256>`) and `/api/dashboard/execute-output/` (use
  `/api/v1/dashboard/execute-output/`). The `approval:audit` event, which no
  client handles, is no longer sent.
- Remove ten Keeper memory metrics that no code moved:
  `masc_keeper_memory_changes_total`, `masc_keeper_memory_facts`,
  `masc_keeper_memory_snapshot_bytes` and the seven
  `masc_keeper_memory_recall_*` metrics. They always read zero or nothing.
