### Added

- A step of `runtime.toml` that runs on Codex can ask to be answered faster with
  `speed = "fast"` or `speed = "ultrafast"`. It uses more of the account's plan, so
  nothing asks for it until a step says so. An account that does not offer the speed
  for the model answers at the next slower one it has, or as if the step had asked
  for none.
