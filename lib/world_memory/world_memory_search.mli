(** The search table of World Memory: the shared, active facts and the index
    entries, by words of any length. *)

open World_memory_types

val replace
  :  Sqlite3.db
  -> kind:fts_entry_kind
  -> target_id:string
  -> title:string
  -> body:string
  -> facets:string list
  -> (unit, World_memory_db.error) result
(** Writes the row of one fact or entry in place of the one it had. *)

val remove
  :  Sqlite3.db
  -> kind:fts_entry_kind
  -> target_id:string
  -> (unit, World_memory_db.error) result

val find
  :  reads_keeper:(string -> bool)
  -> base_path:string
  -> query:string
  -> limit:int
  -> (search_hit list, World_memory_db.error) result
(** The best [limit] hits among what this reader gets: the shared facts
    ({!World_memory_snapshot.shared_facts}) and the index entries
    ({!World_memory_types.index_entry_readable}). A row the reader does not get
    takes no place in [limit]. A private fact is never a hit. *)
