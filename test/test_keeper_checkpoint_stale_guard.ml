(** Stale AGENT_CORE checkpoint writes are a disk-SSOT no-op.

    Two writers for the same session are last-writer-wins on disk; the
    2026-06-10 voice incident had a stale lane (turn_count=1324) clobber
    the conversation the newer lane had just saved (turn_count=1355).
    [Keeper_checkpoint_store.save_agent_core_classified] skips a save whose [turn_count] is older
    than the canonical checkpoint observed inside the save transaction, without
    turning that watermark hit into keeper lifecycle failure.

    The canonical file is read whole under the stable session lock for every
    admission decision and hashed against the reference the candidate claims to
    advance; a file whose hash differs is then parsed, because the refusal
    names the reference that file now carries. No process-local cache,
    fingerprint, or sidecar may substitute for reading those bytes. The
    canonical file is written in compact JSON. *)

let () =
  Alcotest.run "Keeper_checkpoint_store checkpoint watermark (RFC-0225 §3.2)"
    (List.concat
       [ Test_keeper_checkpoint_stale_guard_history.suites
       ; Test_keeper_checkpoint_stale_guard_run_context.suites
       ; Test_keeper_checkpoint_stale_guard_watermark.suites
       ; Test_keeper_checkpoint_stale_guard_install.suites
       ; Test_keeper_checkpoint_stale_guard_encoding.suites
       ; Test_keeper_checkpoint_stale_guard_summary.suites
       ; Test_keeper_checkpoint_stale_guard_reuse.suites
       ])
