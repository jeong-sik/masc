(** What the change log says to one reader: which changes it gets, and what each
    of them did to a shared fact. *)

open World_memory_types

val read_log
  :  reads_keeper:(string -> bool)
  -> base_path:string
  -> since_seq:int
  -> limit:int
  -> (change_event list * int, World_memory_db.error) result
(** The first [limit] changes after [since_seq] that this reader gets, the
    oldest first, and the newest sequence among all the retained ones it gets
    ([0] when there are none). A reader gets the change of a shared fact, and of
    an edge between two, when it may read every fact the change is about
    ({!World_memory_types.fact_readable}); the change of one index entry when it
    gets the entry ({!World_memory_types.index_entry_readable}); and no change
    of the whole index or the digest, whose counts hold what it may not read. *)

type history =
  World_memory_snapshot.t * (change_event list, World_memory_db.error) result
(** Every fact, private and inactive ones too, and every retained change. The
    caller cuts what one reader may not see. A log that did not read stands
    beside the facts, which did. *)

val history_reader : unit -> base_path:string -> (history option, World_memory_db.error) result
(** A reader that keeps its answer until the database changes; an answer without
    its log is not kept. [Ok None] is a missing database. *)

(** An edge whose two texts are established at the time of the change.
    The reader still has to be allowed both facts today. *)
type relation = private
  { edge : world_edge
  ; from_claim : string
  ; to_claim : string
  ; replaces_retired : bool
  }

(** A replacement that retired the predecessor before the edge was written. *)
type public_replacement =
  { predecessor_fact_id : string
  ; predecessor_claim : string
  ; successor_claim : string
  }

val replacement : relation -> public_replacement option
(** [None] when the relation does not establish a dated replacement. *)

type shared_change =
  | Claim_added of fact_version
  | Claim_updated of { previous : fact_version option; current : fact_version }
  | Claim_retracted of { previous : fact_version option; current : fact_version }
  | Shared_edge of relation option
  | Shared_index
  | Private_change  (** {!read_log} leaves it out for this reader, or it told of
                        a scope that was private then. *)
  | Missing_change_evidence

val reader_head
  :  World_memory_snapshot.readable_history
  -> change_event list
  -> int
(** The newest sequence this reader gets, including gaps in the evidence,
    or zero when there is none. Use the same projection as the digest.
    This does not resolve any edge texts. *)

type store_state = Missing | Available
[@@deriving enumerate]

type balance_snapshot =
  { store_state : store_state
        (** From the same read as the inventory. An existing, empty store is [Available]. *)
  ; inventory : World_memory_snapshot.t
        (** Every fact: the comparison needs them all. *)
  ; active_facts : world_fact list
        (** Only the active, shared facts visible to this reader at this same read. *)
  ; changes : (change_event * shared_change) list
  ; retained_from_seq : int option
        (** The first retained change that this reader gets. *)
  ; observed_rev : int
        (** The last change that this reader gets, [0] when there is none. *)
  ; head : int
        (** The last change of the whole log. It moves with changes that this
            reader does not get, so only the balance check reads it. *)
  ; verified : bool
        (** The log, the facts and their kept versions agree
            ({!World_memory_history_check}). *)
  }

val read_balance_snapshot
  :  reads_keeper:(string -> bool)
  -> base_path:string
  -> (balance_snapshot, World_memory_db.error) result
(** The facts and every retained change, from one read transaction. A change
    whose fact the check disputes is {!Missing_change_evidence}. Like the
    current map this reuses a database snapshot only until the next commit.
    The visibility decision is made again for each call. *)
