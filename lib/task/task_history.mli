(** What happened to one Task: its claims, transitions, links and verdicts, as
    the workspace recorded them in its Task ledger ([<masc root>/events/]). *)

type t =
  { changes : Yojson.Safe.t list  (** The ledger's rows as written, newest first. *)
  ; unreadable_rows : int
      (** Rows of the ledger that are not JSON. Such a row may be a change of
          this Task. *)
  }

type position = { day : string; ordinal : int }
type positioned_change = { position : position; row : Yojson.Safe.t }

val read :
  ?verification_id:string -> Workspace_core.config -> task_id:string ->
  (t, Dated_jsonl.read_error) result
(** Reads the retained ledger. A caller on an Eio fiber runs it on a worker.
    When given a verification ID, keeps only rows for that submission and
    verdict. A per-file index of Task name hashes skips unchanged files
    that cannot contain the Task. Their damaged rows still count. Rows returned
    to the caller are always read from storage. Both readers enumerate again
    once if their file selection becomes invalid during a scan. *)

val page :
  read_review:Task_verification_summary.reader ->
  ?verification_id:string -> ?current_for:string ->
  Workspace_core.config -> task_id:string -> limit:int ->
  (Yojson.Safe.t, Dated_jsonl.read_error) result
(** The history tool's page. The minimum limit is zero. With an exact
    verification and zero rows,
    [verification] describes the evidence without returning notes, reasons
    or handoff bodies. If a retained review supplies the decision, a positive
    limit also returns [verification] and any rejection reason. Only ledger
    rows contribute to [changes] and [older_changes]. A successor is identified only by a
    recorded link on the same Task. It never contributes a verdict or a row
    to [older_changes]. Only [current_for] together with an exact ID adds a point-in-time
    [current_review] observation for that reader. At positive limits it can
    return the producer's still-open rejection reason even if historical
    rows have expired. It grants no authority. *)

val read_with_positions :
  Workspace_core.config -> task_id:string ->
  (positioned_change list * int, Dated_jsonl.read_error) result
(** Returns changes newest first with their Task-local position within the
    ledger day, followed by the unreadable-row count. The ordinal starts at
    zero and continues across rotated segments of the same day. *)
