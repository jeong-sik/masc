(** Compares three records of the same writes: the change log, the kept versions
    of the facts ({!World_memory_fact_history}) and the facts as they stand. *)

open World_memory_types

type t

val on_db
  :  Sqlite3.db
  -> facts:world_fact list
  -> events:change_event list
  -> (t, World_memory_db.error) result
(** [facts] and [events] are all the facts and all the retained changes, read in
    the transaction this runs in. *)

val complete : t -> bool
(** The three agree, and no change is missing between them. An empty log proves
    nothing, so it is not complete. *)

val disputed : t -> change_event -> bool
(** Two records of this fact say different things, so its changes cannot be told.
    A time or an actor that differs only stops {!complete}. *)

val version_before : t -> before:int -> world_fact -> fact_version option
(** The version when a retained edge was added. A later write must name
    the same previous version as the archive, at a sequence before the edge.
    [None] if that version is disputed, private or cannot be established.
    The caller still checks today's reader access and the edge's own scopes. *)
