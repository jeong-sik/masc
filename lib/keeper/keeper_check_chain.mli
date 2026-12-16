(** A chain of group check runs: one Task, one definition and one set of
    submitted paths (RFC
    a-production-template-brings-qualified-desks-and-typed-checks, D3).

    A definition is told by the digest of its five fields. Changing its
    command, its steps or its box starts a new chain, and two names for the
    same five fields share one. *)

type t

val of_registration : Keeper_check_run_record.registration -> t
val equal : t -> t -> bool

val verdict :
  t ->
  record:Keeper_check_run_record.t ->
  Keeper_check_verdict.t ->
  Keeper_check_run_record.verdict
(** The verdict to record for a run of this chain whose command gave this one.
    A failure whose steps are no proper subset of those of the last failure
    that counts is recorded as stopped ({!Failure_progress_laws}).

    [record] must hold the end of every run of the chain that started before
    this one. {!Keeper_check_run_service} sees to it by letting one run of a
    chain go at a time. When a row of the record did not read, or its end
    could not be verified, the progress is [Unread]: a row that is missing may
    belong to any chain. *)
