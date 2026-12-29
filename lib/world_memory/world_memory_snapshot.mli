(** The World Memory as it stands at one moment: one read transaction, so the
    facts, the edges, the index and the digest belong together. *)

open World_memory_types

type t =
  { facts : world_fact list
  ; edges : world_edge list
  ; entries : index_entry list
  ; digest : world_digest option
  }

val empty : t
(** What a missing database holds. *)

val on_db : include_inactive:bool -> Sqlite3.db -> (t, World_memory_db.error) result

val read
  :  ?include_inactive:bool
  -> base_path:string
  -> unit
  -> (t, World_memory_db.error) result
(** Inactive ([Superseded] or [Molted]) facts are left out unless asked for.
    The edges always come whole. The active read can reuse the immutable
    database result while the same connection sees no commit. No permission
    decision or reader's projection is cached with it. *)

val shared : reads_keeper:(string -> bool) -> world_fact -> bool
(** Visibility of one shared fact, independently of its lifecycle. *)

val shared_facts : reads_keeper:(string -> bool) -> world_fact list -> world_fact list
(** The active facts of no private scope that this reader gets
    ({!World_memory_types.fact_readable}). *)

type visible = private
  { visible_facts : world_fact list
  ; visible_entries : index_entry list
  }

val visible :
  reads_keeper:(string -> bool) -> facts:world_fact list -> entries:index_entry list -> visible
(** The facts and index entries for one reader. An entry pointing at a fact
    is checked against exactly the facts that survived this read. Rights
    are resolved once per Keeper across facts and resources, for this call. *)

type readable_history = private
  { current : visible
  ; retired : world_fact list
  }
(** A single reader's active view and the inactive facts needed only for
    change events. Retired facts never make an index entry visible. *)

val for_history : reads_keeper:(string -> bool) -> t -> readable_history
(** Project the snapshot once for both the view and its change cursor. *)

val read_fact_with_edges
  :  ?include_inactive:bool
  -> reads_fact:(world_fact -> bool)
  -> base_path:string
  -> fact_id:string
  -> unit
  -> ((world_fact * world_edge list) option, World_memory_db.error) result
(** One fact with the edges that begin or end at it. When [include_inactive] is
    [false] (the default), a terminal ([Superseded] or [Molted]) fact is
    [Ok None] and edges to terminal facts are left out. A fact that
    [reads_fact] refuses is [Ok None] too, like an id nobody has. An edge is
    left out when [reads_fact] refuses the fact at its other end or that fact
    is missing. *)
