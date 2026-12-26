### Fixed

- `masc-stdio` follows the `[shutdown]` settings of `runtime.toml`: cleanup
  hooks get `cleanup_timeout_sec`, and the process ends after
  `force_timeout_sec`. It used a fixed ten seconds for the hooks and had no
  limit on the whole shutdown. Like the HTTP server, it does not start when a
  time there cannot be used.

### Performance

- Searching shared memory for a word that many claims share no longer compares
  every pair of matches.
