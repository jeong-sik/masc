### Fixed

- Old tool results are cleaned up again after `masc runtime-token-sample` ran on
  the workspace server, or after a provider dispatch authority was set up. The
  cleanup did not know `runtime-sample-receipts`, `provider-dispatch.sqlite3`
  and `provider-dispatch-witness.sqlite3` below `.masc`, and it deletes nothing
  while it sees an unknown name.
- The `filter` of `keeper_artifact_read` keeps its temporary files in
  `.masc/execute_output`, which a starting server empties. They were directly
  below `.masc`, where one that a stopped server left would have ended the
  cleanup for good.
