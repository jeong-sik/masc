(** Prepare data before opening a writable World database. A rejected
    first request must leave the file-backed Curator selected. *)

open World_memory_types

val event : now:float -> actor:string -> (unit, string) result
(** A writer may only record a time and actor that history can read. *)

val proposers : provenance -> (unit, string) result
(** Validate the Keeper names on a direct proposal. Existing evidence is
    still decoded with its original spelling. *)

type content = private
  { scope : scope
  ; claim : string
  ; facets : string list
  }

val content :
  proposer:Keeper_id.Keeper_name.t option -> redaction:Keeper_secret_redaction.t ->
  scope:string -> claim:string -> facets:string list -> (content, string) result
(** What a world fact may say: the one judge of its scope, claim and facets.
    The Librarian asks it for each promotion of an answer, so a promotion that
    is not taken here is left out alone, and a promotion read back from the
    Librarian log is asked again. A [proposer] may write into no private scope
    but its own; [None] is a write that no Keeper proposes. *)

type fact = private
  { content : content
  ; provenance : provenance
  }

val fact :
  scope:string -> claim:string -> facets:string list -> provenance:provenance ->
  (fact, string) result

type promotion = private
  { content : content
  ; category : Keeper_memory_os_types.category
  ; source_fact_ids : string list
  ; replaces : string list
  ; receipt : Librarian_lifecycle.world_promotion_receipt option
  }

val promotions :
  keeper:Keeper_id.Keeper_name.t -> redaction:Keeper_secret_redaction.t ->
  Librarian_lifecycle.world_promotion list -> (promotion list, string) result
(** Normalize the entire batch in order. Receipt identity is checked
    against the original source sequence before sorting the source IDs. *)

val reached :
  provenance -> corroborated:bool -> lifecycle
(** Agreement and independent evidence are separate. Only two different
    proposers with disjoint complete source groups can establish [Canonical]. *)
