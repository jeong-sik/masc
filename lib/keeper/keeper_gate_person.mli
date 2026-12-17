(** Which pending Gate rows wait for a person rather than for the Auto Judge.

    The one answer the operator's desktop notices and the dashboard's
    notifications share. *)

val waits_for_person :
  base_path:string -> Keeper_approval_queue_rules_types.pending_approval -> bool
(** [waits_for_person ~base_path] reads the modes of both Gate lanes once; the
    function it returns judges the rows of that workspace under them.

    A row the Auto Judge handed over or stopped on waits for a person. One it is
    working on does not. A queued one waits for a person unless the judge was
    started for it: the row's own lane is in [Auto_judge], and so is the
    workspace lane, without which no judge runs. A lane whose mode cannot be read
    defers to a person, as the Gate does. *)
