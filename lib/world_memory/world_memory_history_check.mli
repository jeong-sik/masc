(** Independent evidence for a World history page. The snapshot, the
    bounded log tail, its allocation cursor and the archive rows must be
    read under the same transaction. No archived text escapes in a verdict. *)

type witness

(** Bind the first retained sequence, then the two fact event kinds. *)
val select : string
val witness : Sqlite3.stmt -> witness

type t

val check
  :  facts:World_memory_types.world_fact list
  -> events:World_memory_types.change_event list
  -> head:int
  -> next_seq:int option
  -> witnesses:witness list option
  -> t

val complete : t -> bool
val disputed : t -> World_memory_types.change_event -> bool
(** Conflicting versions or visibility preclude publishing the affected
    event. A timing discrepancy alone only prevents a historical balance. *)
