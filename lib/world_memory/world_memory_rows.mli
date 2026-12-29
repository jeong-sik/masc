(** Reads the tables of the World Memory database into their types, on a
    connection that a transaction of {!World_memory_db} gave. A stored value
    this build does not know is an [Invalid_state] and fails the read. *)

open World_memory_types

val facts
  :  include_inactive:bool
  -> Sqlite3.db
  -> (world_fact list, World_memory_db.error) result
(** The most recently written fact first. *)

val fact
  :  Sqlite3.db
  -> fact_id:string
  -> (world_fact option, World_memory_db.error) result

val edges
  :  ?fact_id:string
  -> Sqlite3.db
  -> (world_edge list, World_memory_db.error) result
(** Every edge, or the ones that begin or end at one fact, oldest first. *)

val index : Sqlite3.db -> (index_entry list, World_memory_db.error) result

type index_inventory = private
  { shared_facts : world_fact list
  ; resources : index_entry list
  }

val index_inventory : Sqlite3.db -> (index_inventory, World_memory_db.error) result
(** All active shared facts and the complete resource index in this transaction.
    Used to rebuild derived tables. Never a single reader's projection. *)

val latest_digest : Sqlite3.db -> (world_digest option, World_memory_db.error) result

val known
  :  what:string
  -> (string -> 'a option)
  -> string
  -> ('a, World_memory_db.error) result
(** Decodes a stored word. [what] names it in the error. *)

val optional_text
  :  what:string
  -> Sqlite3.stmt
  -> int
  -> (string option, World_memory_db.error) result
(** A column that holds a text or NULL. *)

val facets_to_text : string list -> string
(** The JSON array that the facet columns hold. *)

val check
  :  base_path:string
  -> ((string * (unit, string) result) list, World_memory_db.error) result
(** Every stored fact and edge, each labelled and with this build's verdict:
    [Ok ()] when it decodes, [Error detail] when every read that meets it
    fails. The deploy preflight's [validate-stores] reads this; an absent
    store gives no rows. *)
