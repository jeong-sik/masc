(** The PayoutOwed step (RFC-goal-candle-ledger 3.2, step 2).

    When the operator confirms a Goal's passing result, the Goal owes a payout
    for that pass. The step writes that fact to the Candle ledger under the
    Goal's lock, after the confirmation record is saved and before the phase is.
    Reopen and drop take the same lock, so neither can come between the writes.
    The three writes are not atomic. RFC 3.2 lists what each failure leaves: a
    row that could not be written leaves a confirmation and no debt, and a phase
    that could not be saved leaves the row, which confirming again does not
    write twice. One case is not in that list: an append that fails and then
    fails to roll back too can leave a whole row in the file while the
    confirmation is refused, which is the state a phase that could not be saved
    leaves.

    The confirmed verifier run identifies its Snapshot. Two runs answering
    the same request within one second are distinct even when their
    [recorded_at] strings are equal.

    It writes nothing when Candle is Off. Invalid configuration or ledger
    recovery failure refuses confirmation until repaired. Appraiser availability
    is not consulted: a busy or unpublished lane postpones settlement without
    discarding the debt. It also writes nothing when the pass has no [Snapshot],
    such as when Candle was not on when the Goal passed, or when the Goal already
    owes a payout ({!Candle_payout.owed_pass}). While
    Candle is enabled, a row that cannot be written refuses the confirmation.
    The operator confirms again, and the step gives the same answer the second
    time. *)

val record :
  now:(unit -> float)
  -> Workspace_utils_backend_setup.config
  -> Goal_store.goal
  -> Goal_verification.verdict
  -> Goal_verification.confirmation
  -> (bool, string) result
(** Whether the step wrote the row. [now] gives the Unix time the row is
    stamped with. *)

val record_later_runs :
  now:(unit -> float) -> Workspace_utils_backend_setup.config -> (unit, string) result
(** Writes the row that a confirmation could not write because an earlier run of
    the Goal still owed its payout. Once that payout was given up, the Goal owes
    one for the run that completed it. The run is read from the Goal's proof
    record, so a Goal that was reopened, dropped or edited since owes nothing,
    and neither does a run that was itself given up
    ({!Candle_payout.History.may_owe_another}). Nothing stored tells such a run
    from one that was confirmed while Candle was Off: both get their row.

    It takes no Goal lock. A Goal that is reopened in between was complete when
    it was read, as if the reopen had come after the row.

    Writes nothing unless Candle is on. An error names each Goal that could not
    be asked about; the others have their rows, and the next call asks again. *)
