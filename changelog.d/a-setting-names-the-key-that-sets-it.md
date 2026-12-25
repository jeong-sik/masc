### Fixed

- `masc_config` names the `runtime.toml` key that sets each setting, and an environment variable only where the server reads one. Most rows named a variable that did nothing. Values and sources now come from the same functions as the settings screen.
- The settings screens name `[exec.ssh.endpoints]` instead of a table the server refuses.

### Upgrade notes

- The rows of `masc_config` hold `key`, `env`, `description`, `value`, `default`, `source` and, for a value that cannot be read, `error`. The fields `source_detail`, `provenance` and `sensitive` are gone, and `source` says `toml` where it said `runtime`.
