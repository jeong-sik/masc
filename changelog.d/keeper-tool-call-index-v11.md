### Upgrade notes

- `Keeper_tool_call_index` advances from schema version 10 to 11. On first read after upgrade, the derived SQLite index (`tool_calls/read-index.sqlite` and its `-wal`/`-shm` sidecars) is automatically removed and rebuilt from the authoritative JSONL ledger. Pre-flight measurements on 16 MiB rotated segments project ~8–10 s at 50k rows (304 MiB ledger), ~34–40 s at 200k rows (1.18 GiB), ~87–102 s at 500k rows (2.93 GiB, +2.3% DB size), and ~135–160 s on a 4.7 GB ledger, with peak `-wal` capped at ~8 MiB under `wal_autocheckpoint=1000` (legacy unrotated 242+ MiB day files temporarily spike `-wal` to ~1x that file's DB pages and need ~2x DB free disk headroom).
- Rolling back from a v11 binary to a v10 binary is safe without manual cleanup: v10 detects `user_version <> 10`, removes the v11 index, and rebuilds v10 cleanly from the authoritative JSONL ledger.

### Performance

- Indexed `/api/v1/ide/file-activity` and `/api/v1/ide/repository-activity` in `Keeper_tool_call_index` v11 using five partial composite indexes (`rows_fc_codebase_file_ts`, `rows_fc_repo_file_ts`, `rows_fc_codebase_ts`, `rows_fc_repo_ts`, `rows_fc_unreadable_ts`) with single-SSOT classification via `Keeper_tool_call_file_change.index_facts_of_row`, eliminating full-window JSONL scans (zero table scans verified by `EXPLAIN QUERY PLAN`; ~30–40x faster in SQLite benchmarks and ~300–1,000x faster against OCaml cold 24h–72h scans) and returning HTTP 503 (`tool_call_store_unavailable`) on index failure instead of falling back to an empty response.

### Added

- Added additive nullable `"turn_ref"` (`"<trace_id>#<keeper_turn_id>"` or `null`) to `Keeper_tool_call_file_change.t` and `/api/v1/ide/{file,repository}-activity` change rows so IDE activity entries can deep-link directly to the Keeper causal waterfall without breaking existing TUI or dashboard decoders.
