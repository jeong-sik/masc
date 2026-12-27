### Fixed

- Removed `kimi-code/k3.2-flash` from `[services.kimi_code]` in `config/model-services.toml` and
  pointed `first-step` to `kimi-code/k3.1-pro` so `kimi_code` ACP sessions request a model the
  `kimi` CLI actually advertises instead of warning and falling back to the CLI default.
- Late-approval journal replay now distinguishes retired-schema rows (`v1`, `v2`, retired `v3`
  permission rows, and pre-schema rows) from malformed entries and logs a single summary line per
  restore (`INFO` for retired-schema-only skips, `WARN` when malformed entries are present) instead
  of per-row `WARN` lines on every boot.
