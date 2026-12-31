### Fixed

- Old tool results are cleaned up again after `masc runtime-token-sample` ran on
  the workspace server, or after a provider dispatch authority was set up. The
  cleanup did not know `runtime-sample-receipts`, `provider-dispatch.sqlite3`
  and `provider-dispatch-witness.sqlite3` below `.masc`, and it deletes nothing
  while it sees an unknown name.
