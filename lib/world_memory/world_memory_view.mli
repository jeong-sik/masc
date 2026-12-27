(** What a reader of World Memory is shown: the shared, active facts, the
    edges between them, the contradictions, the digest and the sequence of the
    last committed change, all read from [world_memory.db] at one SQLite read
    boundary.

    A keeper-private fact never appears here, in a fact list or an edge. Neither
    does a fact of a Keeper this reader may not read
    ({!World_memory_types.fact_readable}). [index_count], [digest] and
    [last_committed_seq] count only the facts, index entries and changes this
    reader gets, so a write to a record that it may not read leaves its view as
    it was. [Query.worldMemory] answers from {!read}. *)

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
        (** Over [facts]: {!World_memory_digest.for_reader}. *)
  ; index_count : int
  ; last_committed_seq : (int, World_memory_db.error) result
        (** [Error] when the change log did not read; the facts above it did. *)
  }

type t =
  | Missing  (** There is no [world_memory.db] yet. *)
  | Available of available

(** The Keepers whose proposals support the fact, in provenance order. *)
val supporting_keepers : World_memory_types.world_fact -> string list

(** The number of recorded proposers in the validated provenance. *)
val support_count : World_memory_types.world_fact -> int

(** The contradictions between two of these facts, in the order of the edges. *)
val contradictions
  :  facts:World_memory_types.world_fact list
  -> World_memory_types.world_edge list
  -> World_memory_types.world_edge list

(** [Missing] when {!World_memory_db.presence} is [Absent], else the
    database read. [Error] when the database exists but cannot be read, at
    all or at its file. [reads_keeper] says for one Keeper by name whether this
    reader may read it. The cached read serves every reader, so the cut is made
    here on every call. *)
val read
  :  reads_keeper:(string -> bool)
  -> base_path:string
  -> (t, World_memory_db.error) result
