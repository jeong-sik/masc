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

val index
  :  Workspace_memory_ledger.t
  -> fact:('a -> Workspace_memory_ledger.fact_ref)
  -> disposition:('a -> Workspace_memory_ledger.disposition)
  -> 'a list
  -> (keeper_id:string -> string -> 'a option) * t
(** Like [of_ledger], retaining each supplied row for source lookup.
    The rows must be the given ledger's dispositions, optionally enriched
    with the source state visible to its reader. *)
