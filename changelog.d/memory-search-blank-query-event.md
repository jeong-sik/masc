### Fixed

- Blank-query `keeper_memory_search` browse and pagination calls now record typed `browsed` events in `.memory-events.jsonl` instead of `retrieved` events with an empty `query`, eliminating per-memory `Blank_string` validation warnings and preserving `retrieval_id` version-join receipts while keeping existing `retrieved` sidecar rows backwards-compatible.
