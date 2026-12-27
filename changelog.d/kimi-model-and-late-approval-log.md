### Fixed

- Removed `kimi-code/k3.2-flash` from `[services.kimi_code]` in `config/model-services.toml` and
  pointed `first-step` to `kimi-code/k3.1-pro` so `kimi_code` ACP sessions request a model the
  `kimi` CLI actually advertises instead of warning and falling back to the CLI default.
- Restoring late approvals now warns once with the number of unreadable rows.
  The journal retains those rows. Valid answers still apply to their matching retries.
