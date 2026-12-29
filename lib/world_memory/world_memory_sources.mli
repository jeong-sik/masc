(** A single ledger read supplies both the claims that still exist and
    the classifications of their sources. *)

open World_memory_types

type shared_claims = keeper_id:string -> source_fact_ids:string list -> shared_claim option

type t
val of_ledger : Workspace_memory_ledger.t -> t
val claims : t -> shared_claim list
(** Current claims, including ones whose earliest supporters disappeared. *)

val shared_claim : t -> shared_claims
(** A nonempty list of ordinary memory IDs of this Keeper must all
    belong to one claim. Missing classifications are not abstentions. *)

val proposed_claim : shared_claim:shared_claims -> world_fact -> shared_claim option
(** Every proposing Keeper must identify the same claim before a
    separate fact can transfer its support. *)

type proposer =
  { keeper_id : string
  ; complete : bool
  ; members : Workspace_memory_ledger_view.fact_row list
  }
(** [complete] is about membership in the visible ledger, not whether
    the Keeper stores still hold the original statements. *)

type comparison =
  { fact_id : string
  ; revision : int
  ; common_claim : string option
  ; proposers : proposer list
  }

val read
  :  reads_keeper:(string -> bool)
  -> base_path:string
  -> fact_id:string
  -> revision:int
  -> Workspace_memory_ledger_view.view
  -> (comparison option, World_memory_db.error) result
(** Use the caller's [Workspace_memory_ledger_view.for_reader] result.
    A private, stale, absent or unreadable World fact gives [None]. No
    match in the visible ledger reveals neither an ID nor a reason. *)
