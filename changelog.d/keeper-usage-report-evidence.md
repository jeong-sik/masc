### Fixed

- Keeper records measured zero tokens separately from missing counters and
  keeps the amount reported before a host stop in the ledger. The terminal
  response now has its own reporting flag. A missing cache write no longer
  turns all input outside the read prefix into confirmed cache misses.

- Gemini thought tokens and tool prompts now count toward the output and
  input reported by the provider. An incomplete response keeps the counters
  and charge the provider supplied in the raw ledger.

### Upgrade notes

- New decision telemetry describes the settled amount in `usage_reported`,
  `usage_trust` and `usage_scope`. Use `terminal_usage_reported` for the final
  response. Older rows lack that distinction. The per-turn trust counter
  still measures the final response.
- Read `cache_miss_input_tokens` as nullable when either cache count is
  unknown. Older writers could report a number in this case.
- A raw row with `usage_trust=partial` stores its individual observations
  under `partial_usage`. The complete pair remains unavailable. Earlier
  readers see a gap, so rolling back can hide this detail. The observations
  do not add a second charge to settled totals. No rows are rewritten.
