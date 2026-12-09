### Upgrade notes

- A `[models.<id>]` row in runtime.toml that still has `turn-timeout-s` is refused at load as an unknown model key, so the runtime table does not load. Delete every `turn-timeout-s` line before restarting into this build. The previous build reads a row without the key as the 300 s adapter default, so the lines can be deleted before the upgrade.

### Removed

- The model key `turn-timeout-s` is gone, and with it every MASC-side silence deadline on an official-client turn. A Claude Code, Codex app-server or ACP turn now ends only on the client's answer, the client process exiting, a cancel of its owner or caller, or a protocol error. This holds for Keeper turns and for one-shot Fusion and exact-lane calls. The admission window (300 s by default) still bounds the steps before the turn starts, and on Codex every later stdin write.
- The provider timeout phase `cli_stdout_idle`: only the removed Codex window produced it. A stored record that names it reads as a timeout of unknown phase.

### Changed

- A Fusion preset group's `timeout_s` (and a judge's) now bounds the whole official-client call, from spawn to answer, by cancelling it, as it already did on ACP and as `body_timeout_s` does on Agent Core. Before, on Claude Code and Codex it bounded only the silence between stream messages.
- The HTTP personal Keeper turn bounds only the client's admission, by 120 s; its `silent` refusal (504) now says the client did not take the turn within that time.
- The TUI waits for the answer of a personal Keeper turn with no window of its own. Before, it gave up after 130 s even when the turn was still running on the server.
- The capability probe (`keeper_capability_probe_cli`) cancels an official-client probe turn after the runtime's admission bound (300 s for Claude Code and Codex) and reports `Provider_rejected`, instead of reading the model's turn timeout.
- A Codex `Timeout` after the `turn/start` write now comes only from an admission-bounded stdin write or callback.
