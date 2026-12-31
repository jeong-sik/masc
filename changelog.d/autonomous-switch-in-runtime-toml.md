### Removed

- The environment variable `MASC_KEEPER_AUTONOMOUS_ENABLED`. `[autonomous] enabled` in `runtime.toml` is now the only switch for Keepers that start and take turns on their own.

### Upgrade notes

- If you keep Keepers from starting on their own with `MASC_KEEPER_AUTONOMOUS_ENABLED=false`, run `masc config set autonomous.enabled=false --base-path <path>` for each such workspace before you upgrade. This version ignores the variable and writes a warning to the server log. A `runtime.toml` that says `enabled = true`, as the shipped one does, then starts the Keepers.
