### Fixed

- Add-on manifests can now declare `callers = "keeper"` under `[world.tools]` (enabled for the Radio add-on) so Keeper-only tools and unready statuses are filtered out of non-Keeper MCP `tools/list` and `tools/call` instead of reaching the worker and failing with `invalid_caller`.
- `radio_newsroom(action="headlines")` now accepts optional `limit` (1..100, defaulting to all leads) and documents per-action `limit` support in the `radio_newsroom` schema.
