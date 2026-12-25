### Fixed

- An unknown key in `[discord]`, `[telegram]` or `[imessage]` of `runtime.toml` is refused by name, as in `[slack]`. A misspelt `trigger_policy` was ignored without a word.

### Upgrade notes

- The server does not start while `[discord]`, `[telegram]` or `[imessage]` of `runtime.toml` holds a key it does not know; the log names the key. No shipped file ever held one. Remove or correct a key you added yourself before the first start.
