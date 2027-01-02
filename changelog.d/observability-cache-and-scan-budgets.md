### Performance

- Decouple `Causal_waterfall` replay key caching (`max_replay_keys = 8192`) from `max_nodes` and share a caller-independent `Verification.listing` cache across requests while enforcing per-request Keeper authorization on read.
- Cache parsed newest `Reliability_scorecard` reports per strict file metadata version (`File_version_cache.Strict`) while still walking `artifacts/benchmarks` with explicit `(Float.compare, String.compare)` selection.
- Bound `GET /api/v1/keepers/fleet-edges` reverse scans with explicit scanned-row work budgets (`8192` turns per Keeper, `65536` turns total, `32768` passages) so day files filled with excluded rows stop cleanly and report `truncated: true`.

### Fixed

- Make `Otel_spans.with_span` and `Otel_spans.current_trace_id` honor runtime and test enabled overrides (`enabled ()`), and add in-process OTel span-capture tests covering `patchbay.delivery`, `verifier.run`, `keeper.delegation`, and `firecracker.ensure`/`delete`.
