### Removed

- Keeper crashes are no longer copied to `.masc/keepers/<name>/crash-events/`,
  which nothing read; the transition audit and the server log keep the reason,
  and an old folder can be deleted. `crash_persist_drain_interval_sec` in
  `[turn]` of `runtime.toml` is no longer used: a file that still holds it
  starts with a warning, and the line can be deleted.
