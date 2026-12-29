(** What Keepers' Librarians promote into World Memory, and how equal claims
    become one fact (RFC world-promotion-joins-the-ledger-claim). *)

open World_memory_types

(** Names a claim only when all of a Keeper's cited sources belong to it. *)
type shared_claims = keeper_id:string -> source_fact_ids:string list -> shared_claim option

val common_claim : resolve:('a -> shared_claim option) -> 'a list -> shared_claim option
(** A nonempty set of sources or proposals must resolve unanimously.
    A missing classification cannot be discarded as an abstention. *)

val apply
  :  base_path:string
  -> now:float
  -> keeper_id:string
  -> shared_claim:shared_claims
  -> Librarian_lifecycle.world_promotion list
  -> (world_fact list * world_edge list * world_digest * bool, World_memory_db.error) result
(** Writes a batch of one Keeper's promotions and the digest, in one
    transaction. The batch is checked first: a batch that is refused opens no
    database and asks for no shared claim.

    A workspace promotion that names a shared claim joins that claim's fact
    (§3.1): the fact shows the latest text, names every proposer, and
    supersedes the active facts proposed earlier whose sources name the same
    claim. It is [Canonical] once two Keepers proposed it and [Consolidated]
    while the claim is [corroborated]; it never steps down. Without an
    explicit common claim the promotion keeps the World identity of its
    scope and exact text. It cannot add support to a ledger claim by matching
    the wording that claim currently displays. A terminal ([Superseded] or
    [Molted]) fact takes no promotion. Facts that share a facet stay separate
    facts (§3.3).

    Returns the facts written, the edges added, the digest, and whether the
    digest changed. *)

val fold
  :  base_path:string
  -> now:float
  -> shared_claim:shared_claims
  -> (world_edge list * bool, World_memory_db.error) result
(** Folds the facts that the shared ledger classifies now into their claims'
    facts, in one transaction (§3.1): each takes the latest of those facts'
    text, every proposer and the ledger's corroboration, and supersedes the
    others. Run after the ledger records a classification, so a fact promoted
    before its source was classified joins without waiting for the claim's next
    promotion. Returns the edges added and whether the digest changed. Without a
    database it does nothing and makes none. *)
