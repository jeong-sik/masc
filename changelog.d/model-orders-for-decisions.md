### Upgrade notes

- [Prepare the decision settings upgrade](docs/INSTALL.md#moving-decision-settings-to-system-one)
  in a private copy of `runtime.toml`. The v0.93.1 default file includes
  `[typesafeai]` even without a key. Rename it to `[system_one]`, including
  any destination table headers. Keep job switches and Keeper exclusions.
  Remove copied destinations you no longer want. For both upgrade and
  rollback, prevent automatic restarts and wait for the running server to
  release the workspace before replacing the live file.
- No first judgment goes to an implicit server. Set `system_one.order` to an
  existing model order or name decision servers explicitly. A job can have
  its own route without a common one. With no route the Board uses its full
  judgment directly.

### Changed

- Board attention, context review, Skill advice and memory selection can each use a
  model order from the workspace or a separate list of decision servers. See the
  [runtime configuration guide](docs/RUNTIME-TOML-REFERENCE.md#61-choosing-decision-models-with-system_one).
