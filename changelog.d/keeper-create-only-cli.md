### Added

- `masc keeper-create --create-only` asks the server to refuse an existing name without reconfiguring it. It works with both flags and `--edit`.

### Fixed

- A refused create-only request leaves a pre-existing Keeper declaration unregistered, so it cannot start the Keeper on the next automatic scan. Dashboard creation also refuses a name that still has a snapshot.
- `masc keeper-create` checks the requested Keeper's name and the result of the write before returning success. A malformed response or an update to a create-only request now returns a nonzero exit code.
