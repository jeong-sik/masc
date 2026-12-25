(** What a reader of World Memory is shown: the shared, active facts, the
    edges between them, the contradictions, the digest and the sequence of the
    last committed change, all read from [world_memory.db] at one SQLite read
    boundary.

    A keeper-private fact never appears here, in a fact list or an edge.
    [Query.worldMemory] answers from {!read}. *)

type conflict =
  { from_fact_id : string
  ; to_fact_id : string
  ; reason : string
  ; members : World_memory_types.world_fact list
        (** The contradicting facts that are shared and active, in edge order. *)
  }

type available =
  { facts : World_memory_types.world_fact list
  ; edges : World_memory_types.world_edge list
  ; conflicts : conflict list
  ; digest : World_memory_types.world_digest option
  ; index_count : int
  ; last_committed_seq : (int, World_memory_store.store_error) result
        (** [Error] when the change log did not read; the facts above it did. *)
  }

type t =
  | Missing  (** There is no [world_memory.db] yet. *)
  | Available of available

(** The Keepers whose proposals support the fact, in provenance order. *)
val supporting_keepers : World_memory_types.world_fact -> string list

(** The number of recorded proposers in the validated provenance. *)
val support_count : World_memory_types.world_fact -> int

(** Shared, active facts and the number of contradictions between them in
    a snapshot the caller already read. Does not read the change log. *)
val shared_facts_and_conflict_count :
  World_memory_store.consistent_snapshot -> World_memory_types.world_fact list * int

(** The same facts and one [(from_fact_id, to_fact_id)] per counted
    contradiction, in snapshot order. Both IDs name facts in the result. *)
val shared_facts_and_conflict_endpoints :
  World_memory_store.consistent_snapshot -> World_memory_types.world_fact list * (string * string) list

(** [Missing] when {!World_memory_store.presence} is [Absent], else the
    database read. [Error] when the database exists but cannot be read, at
    all or at its file. *)
val read : base_path:string -> (t, World_memory_store.store_error) result
