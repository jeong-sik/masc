(** What Keepers' Librarians promote into World Memory, and how equal claims
    become one fact (RFC world-promotion-joins-the-ledger-claim). *)

open World_memory_types

(** Names a claim only when all of a Keeper's cited sources belong to it. *)
type shared_claims = World_memory_sources.shared_claims

(** [Added_only] proves that every change before the digest inserted
    a new shared fact with just this proposer. Existing facts, their
    proposers and their relationships are untouched. History can still
    roll out of the retention window. *)
type update =
  | Added_only of { keeper : string }
  | Recheck

type batch_report =
  { upserted_facts : world_fact list
  ; edges_added : world_edge list
  ; digest : world_digest
  ; digest_changed : bool
  ; update : update option
  }

val apply
  :  base_path:string
  -> now:float
  -> keeper_id:string
  -> shared_claim:shared_claims
  -> Librarian_lifecycle.world_promotion list
  -> (batch_report, World_memory_db.error) result
(** Writes a batch of one Keeper's promotions and the digest, in one
    transaction. The batch is checked first: a batch that is refused opens no
    database and asks for no shared claim.

    A workspace promotion that names a shared claim joins that claim's fact
    (§3.1): the fact shows the latest text, names every proposer, and
    supersedes the active facts proposed earlier whose sources name the same
    claim. Agreement among Keepers or ledger corroboration can reach
    [Consolidated]. [Canonical] requires two proposers whose complete
    observations have disjoint roots. A fact never steps down. Without an
    explicit common claim the promotion keeps the World identity of its
    scope and exact text. It cannot add support to a ledger claim by matching
    the wording that claim currently displays. A terminal ([Superseded] or
    [Molted]) fact takes no promotion. A new proposal of an already folded
    statement has its own identity until classified. Facts that share a
    facet stay separate facts (§3.3).

    A promotion that replaces facts supersedes them with the fact it joined,
    in the same transaction. It is not written when one of them no longer
    rests on its Keeper alone ({!World_memory_own_proposals.alone}), so
    applying the same promotion again changes nothing.

    Computes the update inside the write transaction and returns it only
    after commit. No public change and no digest change give [None]. *)

val fold
  :  base_path:string
  -> now:float
  -> sources:World_memory_sources.t
  -> (world_edge list * bool, World_memory_db.error) result
(** Folds the facts that the shared ledger classifies now into their claims'
    facts, in one transaction (§3.1): each takes the latest of those facts'
    text, every proposer and the ledger's corroboration, and supersedes the
    others. Run after the ledger records a classification, so a fact promoted
    before its source was classified joins without waiting for the claim's next
    promotion. Returns the edges added and whether the digest changed. Without a
    database it does nothing and makes none. *)
