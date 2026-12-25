### Fixed

- After a server start a Keeper whose queue already holds input starts on it at once instead of 60 seconds to 15 minutes later. Only the first self-wake waits for the Keeper's next tick. The first turn still waits for the Add-ons the Keeper reads. When the turn of a waiting row makes the server stop at every start, set `[autonomous] enabled = false` in `runtime.toml`: the server then starts no Keeper by itself, and that Keeper can be paused before the setting goes back.

### Removed

- The settings `bootstrap.keeper_warmup_sec` and `bootstrap.keeper_stagger_sec`. A `runtime.toml` that still holds one loads, and the server says in its log that the line can be deleted.
