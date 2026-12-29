### Changed

- Board attention, context review, Skill advice and memory selection can each use a
  model order from the workspace or a separate list of decision servers.
  When upgrading, rename the `[typesafeai]` table to `[system_one]` and keep
  all its settings, including Keeper exclusions. See the
  [runtime configuration guide](docs/RUNTIME-TOML-REFERENCE.md#61-choosing-decision-models-with-system_one).
