(** Which pending Gate rows wait for a person rather than for the Auto Judge.

    The one answer the operator's desktop notices and the dashboard's
    notifications share. *)

type reason = Queued | Human_required | Blocked

val waiting_reason :
  base_path:string -> Keeper_approval_queue_rules_types.pending_approval -> reason option
(** The operator-facing phase of a row. [None] while the judge takes it. *)

val waits_for_person :
  base_path:string -> Keeper_approval_queue_rules_types.pending_approval -> bool
(** [waits_for_person ~base_path] reads the modes of both Gate lanes once; the
    function it returns judges the rows of that workspace under them.

    A row the Auto Judge handed over or stopped on waits for a person. So does
    one whose judge has started and has no call in flight, because it may be
    waiting for an account's seat, and that wait has no limit. One whose judge
    has a call in flight does not. A queued one waits for a person unless the
    judge may take it ({!Keeper_gate_auto_judge_queue.judge_takes}), the same
    rule every judge start, resume and retry asks. *)
