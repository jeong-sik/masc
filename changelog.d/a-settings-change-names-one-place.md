### Upgrade notes

- A script that changes settings with `POST /api/v1/config/patch` is refused when
  `op`, `table`, `key` or `full_key` is there and is not a string, and the answer
  names it. The server read such a field as one that was not sent and made the
  change without it. Leave out a field that does not apply; `null` is no string.
- In that request `"value": null` removes a setting with the `op` `remove` or
  `remove_key`, or with no `op`. With any other `op` it removed the setting too,
  and is now refused.

### Fixed

- The voice of a Keeper whose name holds a dot can be changed in the settings of
  the dashboard and of `masc-tui`. They showed its row under
  `[voice.tts.agent_voices]`, and the server refused to save it.
- A change sent to `POST /api/v1/config/patch` does the same in every spelling
  that TOML has for its table. With `"keeper"` in quotes the order of a Keeper
  could not be changed. With an escape in the name a wrong iMessage `reply_mode`
  was saved, and iMessage did not start with the next server.
- A change without a table is refused. A switch with the name of a table, such as
  `debug = true` above all tables of `runtime.toml`, was saved, and then nothing
  could be set in `[debug]`. The settings still show such a line, but it can only
  be changed in the file.
- A new value for a setting that stands in an inline table of `runtime.toml`,
  such as `tts = { default_voice = "Yuna" }` under `[voice]`, is refused with the
  reason: the change would write that table a second time. It ended in a server
  error.
