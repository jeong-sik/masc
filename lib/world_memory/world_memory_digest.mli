(** The digest of World Memory: its counts, its hash and a bounded text. *)

open World_memory_types

val facts_by_rank : world_fact list -> world_fact list
(** By {!World_memory_types.lifecycle_rank}, and the most recently written first
    within one. *)

(** How many entries of each kind an index holds. *)
type kinds =
  { wiki : int
  ; artifacts : int
  ; resources : int
  }

val kinds : index_entry list -> kinds

val newest_seq : facts:world_fact list -> entries:index_entry list -> int
(** The sequence of the last write among these, [0] when there are none. *)

val one_line : string -> string
(** Every control character becomes a space. *)

val max_rendered_bytes : int
(** Bound on the rendered briefing, including the header and resource summary.
    A resource tag that does not fit the World facet contract stays searchable
    but is omitted from the summary. *)

val within
  :  ?size:(string -> int)
  -> bytes:int
  -> rest:string
  -> render:('a -> string)
  -> 'a list
  -> string list
(** The longest ranked prefix that fits with its omission count. [size]
    charges for one more rendered line, including its separator. It defaults
    to raw bytes with a leading newline. [rest] names the omitted rows.
    Only rows up to the first overflow are formatted. *)

val of_visible : World_memory_snapshot.visible -> world_digest option
(** Render the same visible rows that inventory and discovery counted. *)

val for_reader
  :  reads_keeper:(string -> bool)
  -> World_memory_snapshot.t
  -> world_digest option
(** The digest of what this reader gets: the shared facts
    ({!World_memory_snapshot.shared_facts}) and the index entries
    ({!World_memory_types.index_entry_readable}). Its [digest_revision] is their
    {!newest_seq}, so a change of anything the reader does not get leaves the
    digest as it was. [None] when there is nothing to tell. *)

val commit_inventory_on
  :  Sqlite3.db
  -> now:float
  -> actor:string
  -> World_memory_rows.index_inventory
  -> (world_digest * bool, World_memory_db.error) result
(** Commit from the same full inventory used to reconcile the search table
    inside this transaction. *)

val commit_on
  :  Sqlite3.db
  -> now:float
  -> actor:string
  -> (world_digest * bool, World_memory_db.error) result
(** Inside a write transaction: stores the digest of every shared fact and entry
    as the next revision, unless its hash is the one of the latest. The boolean
    says whether it was stored. *)

val commit
  :  base_path:string
  -> now:float
  -> actor:string
  -> unit
  -> (world_digest * bool, World_memory_db.error) result
(** {!commit_on} in a transaction of its own. *)
