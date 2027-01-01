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

type alignment = One_claim | Multiple_claims | In_conflict | Unresolved
[@@deriving enumerate]

val alignment_to_string : alignment -> string

val originals : world_fact list -> (string * string) list
(** Original (proposer, local ID) pairs. Keep these on the host. *)

val observe
  :  base_path:string
  -> reads_keeper:(string -> bool)
  -> sources:(string * string) list
  -> world_fact -> alignment
(** For a reader's selected facts, project their Curator classifications
    from one permission-filtered read. Missing or unreadable membership
    yields [Unresolved]. Without an ordinary source ID no file is read. *)

type observation
val reobserve
  :  previous:observation option
  -> base_path:string
  -> reads_keeper:(string -> bool)
  -> world_fact list
  -> observation option
(** Recheck the current file and reader for a question spanning model calls.
    Only the requested classifications and their inputs survive the read.
    Neither a missing ledger nor lost access can reuse a prior result. *)

val observed_alignment : observation option -> world_fact -> alignment
(** [Unresolved] when absent or when the fact's source inputs differ. *)

val alignment : t -> world_fact -> alignment
(** Use an index of the reader's visible ledger. [One_claim] requires the
    same resolution as {!proposed_claim}. A visible conflict takes precedence
    over missing classifications. [Multiple_claims] requires every source
    to have a claim. No state verifies what the World fact says. *)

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
    with the source state visible to its reader. Both paths use the same
    claim membership for {!alignment} and {!proposed_claim}. A missing
    claim cannot be counted as a classified source. *)
