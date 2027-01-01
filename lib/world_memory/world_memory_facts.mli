(** Writes facts and edges. Each write takes the next sequence, keeps the search
    table in step, and leaves its version ({!World_memory_fact_history}) and its
    change ({!World_memory_change_log}). A write that changes nothing takes no
    sequence.

    The [_on] functions work inside a write transaction; the others make one. *)

open World_memory_types

val put_on
  :  ?promotion:World_memory_fact_history.promotion
  -> Sqlite3.db
  -> now:float
  -> actor:string
  -> fact_id:string
  -> category:Keeper_memory_os_types.category
  -> lifecycle:lifecycle
  -> World_memory_write.fact
  -> (world_fact, World_memory_db.error) result
(** A new fact, or the next revision of the one with this id. A terminal fact
    ([Superseded] or [Molted]) takes no revision. *)

val transition_on
  :  Sqlite3.db
  -> now:float
  -> actor:string
  -> fact_id:string
  -> to_lifecycle:lifecycle
  -> reason:string
  -> (world_fact, World_memory_db.error) result

val add_edge_on
  :  Sqlite3.db
  -> now:float
  -> actor:string
  -> from_fact_id:string
  -> to_fact_id:string
  -> kind:edge_kind
  -> reason:string
  -> (world_edge, World_memory_db.error) result
(** Both facts must exist and have different IDs. *)

val put
  :  base_path:string
  -> now:float
  -> actor:string
  -> fact_id:string
  -> claim:string
  -> category:Keeper_memory_os_types.category
  -> facets:string list
  -> scope:string
  -> provenance:provenance
  -> lifecycle:lifecycle
  -> (world_fact, World_memory_db.error) result

val transition
  :  base_path:string
  -> now:float
  -> actor:string
  -> fact_id:string
  -> to_lifecycle:lifecycle
  -> reason:string
  -> (world_fact, World_memory_db.error) result

val add_edge
  :  base_path:string
  -> now:float
  -> actor:string
  -> from_fact_id:string
  -> to_fact_id:string
  -> kind:edge_kind
  -> reason:string
  -> (world_edge, World_memory_db.error) result
