### Fixed

- After a server start a Keeper whose queue already holds input starts on it at once instead of 60 seconds to 15 minutes later. Only the first self-wake waits for the Keeper's next tick. The first turn still waits for the Add-ons the Keeper reads.

### Removed

- The settings `bootstrap.keeper_warmup_sec` and `bootstrap.keeper_stagger_sec`. A `runtime.toml` that still holds one loads, and the server says in its log that the line can be deleted.
