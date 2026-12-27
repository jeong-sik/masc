(** The log of what changed in World Memory: one row for each sequence, the
    newest {!max_rows} of them. *)

open World_memory_types

val max_rows : int

val append
  :  Sqlite3.db
  -> seq:int
  -> kind:change_event_kind
  -> evidence:change_evidence option
  -> target_id:string
  -> summary:string
  -> actor:string
  -> now:float
  -> (unit, World_memory_db.error) result
(** Inside a write transaction. A long [summary] is cut, and rows older than
    {!max_rows} sequences are removed. *)

val read : Sqlite3.db -> (change_event list, World_memory_db.error) result
(** Every retained change, the oldest first. *)

val head : change_event list -> int
(** The sequence of the last change, [0] when there is none. *)
