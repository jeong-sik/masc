(** The search table of World Memory: the shared, active facts and the index
    entries, by words of any length. *)

open World_memory_types

val max_query_bytes : int
val max_words : int
val max_limit : int
(** Host resource bounds for one shared memory search. The Curator shares
    the query bounds across all additional expressions for a subject, and
    the result bound across all its searches, including the original. *)

val default_limit : int
(** One standard Keeper page when no depth was supplied. *)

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

type hit =
  | Fact_hit of search_hit * world_fact
  | Resource_hit of search_hit
(** The visible fact and its search row come from the same read transaction.
    The host uses the fact to check sources. A public hit omits local IDs. *)

type page =
  { hits : hit list
  ; total_matches : int
  ; all_terms_count : int option
  }
(** Counts precede the page limit and follow reader visibility. [None] means
    the search bound shortened the query, so full coverage is unknown. *)

val find
  :  reads_keeper:(string -> bool)
  -> base_path:string
  -> query:string
  -> limit:int
  -> (page, World_memory_db.error) result
(** Hits containing every literal term in their title, body or facets come
    before partial hits. Within a group, short terms contribute their
    FTS5 inverse document frequency among rows visible to this reader,
    alongside the trigram scores. World search has
    no separate whole-phrase tier. The best [limit]
    hits among what this reader gets: the shared facts
    ({!World_memory_snapshot.shared_facts}) and the index entries
    ({!World_memory_types.index_entry_readable}). A row the reader does not get
    takes no place in [limit]. A private fact is never a hit. *)
