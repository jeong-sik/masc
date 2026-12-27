(** Receipt-append safety escalation, extracted from
    [keeper_agent_run.run_turn].

    Cycle 5 [every_turn_has_terminal_receipt] safety invariant
    ([proofs/turn_fsm/TurnFsmLaws.v]): a turn whose
    authoritative receipt is silently dropped cannot be reported as
    Ok.  Pre-Cycle 5 the catch arm logged a WARN, recorded a
    coverage-gap and let [turn_result] fall through unchanged.  This
    wrapper preserves the Cycle 5 escalation: the caller observes a
    typed [(Keeper_execution_receipt.operator_disposition, string) result],
    carrying the single disposition computed during receipt commit, and an
    [Ok _] turn_result combined with an [Error _] receipt outcome surfaces a
    structured internal error to the caller's [match turn_result with Ok _ | Error _].

    Side effects:
    - [on_committed] captures the actual path inside the store lock.
      [on_appended] runs after leaving the lock and writes the
      [Keeper_runtime_manifest.Receipt_appended] manifest log
    - an ordinary manifest failure is logged after publication
    - on write failure: increment failure counter, log warn, record
      coverage-gap, return [Error err_msg]

    [Eio.Cancel.Cancelled] and owner interrupts propagate at every stage. *)
val append_with_coverage_gap
  :  config:Workspace.config
  -> receipt:Keeper_execution_receipt.t
  -> keeper_name:string
  -> trace_id:string
  -> on_committed:(string -> unit)
  -> on_appended:(unit -> unit)
  -> (Keeper_execution_receipt.operator_disposition, string) result
