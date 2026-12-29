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
(** Reads every day of the ledger that retention has left. Nothing is kept
    between reads, so a caller on an Eio fiber runs it on a worker. When given
    a verification ID, keeps only ledger rows for that submission and verdict. *)

val read_with_positions :
  Workspace_core.config -> task_id:string ->
  (positioned_change list * int, Dated_jsonl.read_error) result
(** Returns changes newest first with their Task-local position within the
    ledger day, followed by the unreadable-row count. The ordinal starts at
    zero and continues across rotated segments of the same day. *)
