(** Hands the committed Task facts over in backlog order. *)

val freeze_links :
  Workspace_utils_backend_setup.config -> Masc_domain.backlog -> task_id:string ->
  (unit, string) result
(** Caller holds the backlog lock. Stores the Goal links on the rows of
    [task_id] that were written without them, before an assignment or an
    unlink changes those links. *)

val drain :
  ?prepare:(Patchbay_task_input.committed -> (unit, string) result) ->
  Workspace_utils_backend_setup.config ->
  accept:(Patchbay_task_input.committed -> (unit, string) result) -> (unit, string) result
(** Gives [accept] the oldest row, takes the row off the outbox when [accept]
    answers [Ok], and goes on to the next until none is left. [accept] runs
    with the backlog lock released. An [accept] that answers [Error], or a row
    that could not be taken off, ends the pass with that error and leaves the
    row for the next one: [accept] is given a row again after a pass that
    stopped between the two steps, so it must take a row twice as it takes it
    once. Two passes at the same time may give [accept] the same row.
    A [prepare] error holds the affected Task's rows in order while the
    pass gives the other Tasks' rows to [accept]. *)
