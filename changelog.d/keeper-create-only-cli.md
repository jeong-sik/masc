### Added

- `masc keeper-create --create-only` asks the server to refuse an existing name without reconfiguring it. It works with both flags and `--edit`.

### Fixed

- `masc keeper-create` checks the requested Keeper's name and the result of the write before returning success. A malformed response or an update to a create-only request now returns a nonzero exit code.
