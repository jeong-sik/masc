### Fixed

- Redact non-string JSON leaves (`Int`, `Intlit`, `Float`, `Bool`, `Null`) under secret keys and secret containers in TUI `Json_tree`, and align `Bearer` / `sk-` / `xox-` token matching across Server `Secret_patterns`, TUI `Json_tree`, and Dashboard `StructuredPayloadView`.
- Mask camelCase secret assignments (`accessToken=`, `apiKey:`, `clientSecret=`, `signingKey=`) and PEM values following a secret key in TUI `Chat_secrets` without letting an empty line-ending assignment consume the following line's secret key.
- Mask `signing_key` and `encryption_key` environment assignments and CLI flags (`SIGNING_KEY=...`, `--signing-key ...`, `--encryption-key ...`) in `Command_secret_mask` via a single shared helper.
