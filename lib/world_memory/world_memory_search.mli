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

val update_fact : Sqlite3.db -> world_fact -> (unit, World_memory_db.error) result
(** Withdraw private and inactive facts. Index the canonical fields of any
    remaining fact within the transaction that wrote it. *)

val replace_entry : Sqlite3.db -> index_entry -> (unit, World_memory_db.error) result
(** An index entry is identified by its ID across resource kinds. A World
    fact with the same ID is independent. *)

val reconcile :
  Sqlite3.db -> World_memory_rows.index_inventory -> (unit, World_memory_db.error) result
(** In the Curator's index transaction only, compare the complete shared
    inventory with the FTS table. Retain one exact row per document and
    repair missing, obsolete or duplicate projections. An unknown kind
    aborts the batch. The operator log identifies the physical row without
    exposing its contents. *)

type hit =
  | Fact_hit of search_hit * world_fact
  | Resource_hit of search_hit
(** The visible fact and its search row come from the same read transaction.
    Each hit is checked against the same projection that wrote the index.
    Inconsistent text on a visible row fails the read. A public hit omits
    local IDs. Partial matches disclose only literal query words verified
    against this document, including its facets. A fact's conflicting
    World IDs come from the same visible snapshot, including off-page peers.
    A count-only query consumes no links. Only the ranked page is indexed
    by endpoint, after the read transaction closes.
    An unknown link between visible facts fails the page only when
    one of those facts is returned. Resource IDs are independent. *)

type page =
  { terms : Workspace_memory_terms.t
  ; hits : hit list
  ; total_matches : int
  ; all_terms_count : int option
  }
(** Counts precede the page limit and follow reader visibility. Each visible
    document counts once even before the next index refresh. [None] means
    the search bound shortened the query, so full coverage is unknown. *)

val find
  :  reads_keeper:(string -> bool)
  -> base_path:string
  -> query:string
  -> limit:int
  -> (page, World_memory_db.error) result
(** Literal BM25 hits, followed by additional stem hits ranked separately.
    The number of literal terms covered is evidence only.
    ASCII alphanumeric endpoints obey {!String_util.Memory_term} in
    every searchable field. A Porter vocabulary of visible fields supplies
    related English forms without affecting the first ranking.
    SQLite FTS5 trigrams and terms counted on
    the original text use the same distinct visible indexed documents, including
    non-matches. The best [limit]
    hits among what this reader gets: the shared facts
    ({!World_memory_snapshot.shared_facts}) and the index entries
    ({!World_memory_types.index_entry_readable}). A row the reader does not get
    takes no place in [limit]. A private fact is never a hit.
    The read transaction closes before scoring and sorting the captured
    rows as CPU work. A caller already on a pool worker runs inline. *)

module Before : sig
  val find
    :  reads_keeper:(string -> bool)
    -> base_path:string
    -> query:string
    -> limit:int
    -> (page, World_memory_db.error) result
end
