### Upgrade notes

- Before replacing the executable, rename `[typesafeai]` to `[system_one]` in
  the workspace's `runtime.toml`, including any destination table headers.
  Keep the job switches and Keeper exclusions. The v0.93.1 default file includes
  this table even without a key. With the old header, a new server starts
  without Keepers and `masc restart` leaves the running server in place.
- No first judgment goes to an implicit server. Set `system_one.order` to an
  existing model order or name decision servers explicitly. A job can have
  its own route without a common one. With no route the Board uses its full
  judgment directly.

### Changed

- Board attention, context review, Skill advice and memory selection can each use a
  model order from the workspace or a separate list of decision servers. See the
  [runtime configuration guide](docs/RUNTIME-TOML-REFERENCE.md#61-choosing-decision-models-with-system_one).
