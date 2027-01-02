### Performance

- Decouple `Causal_waterfall` replay key caching (`max_replay_keys = 8192`) from `max_nodes` and keep a bounded, workspace-scoped `Verification.listing` cache (pruning deleted verification requests on directory walks) while enforcing per-request Keeper authorization on read.
- Cache parsed newest `Reliability_scorecard` reports per strict file metadata version (`File_version_cache.Strict`) while still walking `artifacts/benchmarks` with explicit `(Float.compare, String.compare)` selection.
- Bound `GET /api/v1/keepers/fleet-edges` reverse scans over caller-visible rows with fair-share per-Keeper turn budgets (`<= 8192` per Keeper, `<= 65536` total) and a `32768` visible-passage scan budget so excluded visible rows stop cleanly with `truncated: true` without letting private activity or early noisy Keepers perturb visible results.

### Fixed

- Make `Otel_spans.with_span` and `Otel_spans.current_trace_id` honor runtime and test enabled overrides (`enabled ()`), and add in-process OTel span-capture tests covering `patchbay.delivery`, `verifier.run`, `keeper.delegation`, and `firecracker.ensure`/`delete`.
