(** Types and strict JSON codecs for MASC lock-free MVCC World Memory.

    World Memory stores shared cross-Keeper facts with explicit provenance back
    to proposing Keepers and local Memory OS fact IDs, typed relational edges
    ([Supersedes | Refines | Contradicts]), closed algebraic
    lifecycle states ([Working | Consolidated | Canonical | Superseded | Molted]),
    and a typed index of Wiki pages and MCP Resources.

    No wall-clock TTL expiry and no numeric importance scoring exist here:
    every lifecycle transition is strictly declarative. *)

open Keeper_memory_os_types

type lifecycle =
  | Working
  | Consolidated
  | Canonical
  | Superseded
  | Molted

val lifecycle_to_string : lifecycle -> string
val lifecycle_of_string : string -> lifecycle option
val is_active_lifecycle : lifecycle -> bool

val lifecycle_rank : lifecycle -> int
(** 0 for the lifecycle in which a fact is most trusted, [Canonical]. *)

val stronger_lifecycle : lifecycle -> lifecycle -> lifecycle
(** The one with the lower {!lifecycle_rank}. *)

type invalid_lifecycle_transition =
  { from : lifecycle
  ; to_ : lifecycle
  ; reason : string
  }

val transition_lifecycle
  :  from:lifecycle
  -> to_:lifecycle
  -> (lifecycle, invalid_lifecycle_transition) result

val invalid_lifecycle_transition_to_string : invalid_lifecycle_transition -> string

type edge_kind =
  | Supersedes
  | Refines
  | Contradicts
[@@deriving enumerate]

val edge_kind_to_string : edge_kind -> string
val edge_kind_of_string : string -> edge_kind option

(** One Keeper's proposal: the Keeper and the ids of its own memories the
    promotion came from. *)
type proposal =
  { keeper_id : string
  ; source_fact_ids : string list
  ; board_threads : World_memory_origins.t list
    (** Private source groups from complete proposals, not a count of votes. *)
  }

(** Who proposed a fact. [Proposed_by_keepers] holds two or more proposals,
    one per Keeper, ordered by Keeper id: the decoder refuses any other
    list. *)
type provenance =
  | Proposed_by of proposal
  | Proposed_by_keepers of proposal list

(** The Keepers that proposed a fact, in provenance order. *)
val keepers_of_provenance : provenance -> string list

(** The proposals of a fact, one per Keeper. *)
val proposals_of_provenance : provenance -> proposal list

(** [provenance] with [proposal] added: a Keeper already present gains the
    proposal's source ids, another Keeper becomes one more proposal. *)
val add_proposal : provenance -> proposal -> provenance

(** Check the same proposer cardinality and strict Keeper order on decoded
    input and in-memory writes. The check does not reorder proposals. *)
val validate_provenance : provenance -> (unit, string) result

val string_list_of_json : Yojson.Safe.t -> (string list, string) result
val provenance_to_json : provenance -> Yojson.Safe.t
val stored_provenance : provenance -> Yojson.Safe.t
(** Durable representation including private source groups. Public reads
    use [provenance_to_json]. *)
val provenance_of_json : Yojson.Safe.t -> (provenance, string) result

type scope =
  | Private of string
      (** Keeper-private, with the name its owner had when the scope was
          written: excluded from workspace-shared digests, FTS indices and
          sibling Keeper views by construction, never by re-reading a string
          prefix. *)
  | Shared of string
      (** A workspace-shared scope name (validated, non-empty, bounded). *)

type world_fact =
  { fact_id : string
  ; claim : string
  ; category : category
  ; facets : string list
  ; scope : scope
  ; provenance : provenance
  ; lifecycle : lifecycle
  ; revision : int
  ; created_seq : int
  ; updated_seq : int
  }

(** Security and resource bounds for World Memory fields. *)
val max_scope_bytes : int
val max_claim_bytes : int
val max_facet_bytes : int
val max_facets_per_fact : int
val max_change_log_summary_bytes : int

(** Decode a scope string: non-empty, at most {!max_scope_bytes}, free of
    ASCII control characters including ['\n'], ['\r'], and ['\000']. A
    [keeper:]/[private:] prefix (case-insensitive, after trimming) decodes
    to [Private] and its remainder must be a valid Keeper name, otherwise
    the whole scope is refused. Any other scope is [Shared]. *)
val scope_of_string : string -> (scope, string) result

(** {!scope_of_string} for a scope read back from the store: any owner that is
    not empty is taken as it is written, also a name no Keeper can have any
    more. *)
val scope_of_stored : string -> (scope, string) result

(** Render a scope for storage and wire. [Private] always renders with the
    canonical [keeper:] prefix, so the legacy [private:] spelling decodes
    once and is never re-emitted. *)
val scope_to_string : scope -> string

(** The owner's name when [scope] is [Private], [None] for [Shared]. *)
val private_scope_owner : scope -> string option

(** True exactly for [Private] scopes, which must never leak into
    workspace-shared digests, FTS indices, or sibling Keeper views. *)
val is_private_scope : scope -> bool

val is_indexable_fact : world_fact -> bool
(** Active and shared. A reader still needs permission from all proponents. *)

(** The exact public form of a World fact ID, [wf-] followed by the
    24 lowercase hex digits emitted by the fact ID constructors. *)
val is_world_fact_id : string -> bool

(** Whether a reader gets the fact. Its text is what every proposing Keeper
    remembers, and a [Private] fact is its owner's alone, so the reader has to
    read each of these Keepers. [reads_keeper] answers for one Keeper by name
    ([Keeper_access.check] with [Private_read]). *)
val fact_readable : reads_keeper:(string -> bool) -> world_fact -> bool

(** Every proposing Keeper stays. The [source_fact_ids] of a proposal name facts
    in that Keeper's own memory, so they stay only where the reader reads the
    Keeper: [reads_keeper keeper_id]. *)
val scrub_provenance : reads_keeper:(string -> bool) -> provenance -> provenance

(** Apply {!scrub_provenance} to [fact.provenance]. *)
val scrub_fact : reads_keeper:(string -> bool) -> world_fact -> world_fact

(** Validate and normalize a single facet tag: non-empty, at most
    {!max_facet_bytes}, and free of ASCII control characters including ['\n'],
    ['\r'], and ['\000']. *)
val validate_facet : string -> (string, string) result

(** Validate, deduplicate, and sort a fact's facets, enforcing at most
    {!max_facets_per_fact} distinct facets. *)
val validate_facets : string list -> (string list, string) result

(** Validate and normalize a claim: non-empty, at most {!max_claim_bytes}, and
    free of NUL or non-whitespace ASCII control characters. *)
val validate_claim : string -> (string, string) result

(** Deterministic content-addressed world fact ID derived unambiguously from
    [(scope, claim)] via JSON array encoding (immune to delimiter collisions). *)
val fact_id_of_claim : scope:scope -> claim:string -> string

val fact_id_of_reproposal : scope:scope -> claim:string -> proposal -> string
(** A new, as yet unclassified proposal after the original statement
    folded into a shared claim. Replaying the same proposal is idempotent. *)

(** The fact ID of a shared ledger claim within [scope] (RFC
    world-promotion-joins-the-ledger-claim §3.1). *)
val fact_id_of_shared_claim : scope:scope -> claim_id:string -> string

(** The shared ledger claim a promotion's source facts were classified into.
    [corroborated] is true when the ledger counts more than one Keeper
    supporting the claim. *)
type shared_claim =
  { claim_id : string
  ; corroborated : bool
  }

val world_fact_to_json : world_fact -> Yojson.Safe.t

type world_edge =
  { from_fact_id : string
  ; to_fact_id : string
  ; kind : edge_kind
  ; reason : string
  ; created_seq : int
  }

val check_edge_endpoints : from_fact_id:string -> to_fact_id:string -> (unit, string) result
(** An edge relates two distinct facts, including when read back from storage. *)

val world_edge_to_json : world_edge -> Yojson.Safe.t

type index_entry_kind =
  | Wiki_page
  | Mcp_resource

val index_entry_kind_to_string : index_entry_kind -> string
val index_entry_kind_of_string : string -> index_entry_kind option

type fts_entry_kind =
  | Fts_world_fact
  | Fts_indexed of index_entry_kind

val fts_entry_kind_to_string : fts_entry_kind -> string
val fts_entry_kind_of_string : string -> fts_entry_kind option

type index_entry =
  { entry_id : string
  ; kind : index_entry_kind
  ; title : string
  ; uri : string
  ; summary : string
  ; facets : string list
  ; sha256 : string option
  ; updated_seq : int
  }

val index_entry_readable
  :  reads_keeper:(string -> bool)
  -> facts:world_fact list
  -> index_entry
  -> bool
(** Whether a reader gets [entry]. Workspace-wide entries (Wiki pages
    and workspace MCP resources) stay visible; entries
    whose URI targets a Keeper ([masc://keepers/<keeper>/...]) or a World fact
    ([masc://world-memory/facts/<fact_id>]), or whose [entry_id] or [facets]
    name a private Keeper scope, require the corresponding reader access.
    [facts] are the shared, active facts that this reader gets. *)

val index_entry_to_json : index_entry -> Yojson.Safe.t

type world_digest =
  { digest_revision : int
  ; digest_sha256 : string
  ; fact_count : int
  ; canonical_count : int
  ; wiki_count : int
  ; resource_count : int
  ; rendered : string
  }

val world_digest_to_json : world_digest -> Yojson.Safe.t

type change_event_kind =
  | Fact_upserted
  | Fact_lifecycle_changed
  | Edge_added
  | Index_upserted
  | Digest_committed

val change_event_kind_to_string : change_event_kind -> string
val change_event_kind_of_string : string -> change_event_kind option

type fact_version =
  { version_scope : scope
  ; version_text : string
  ; version_lifecycle : lifecycle
  ; version_revision : int
  }

type change_evidence =
  | Fact_written of { previous : fact_version option; current : fact_version }
  | Edge_written of
      { from_fact_id : string
      ; from_scope : scope
      ; to_fact_id : string
      ; to_scope : scope
      }

val fact_version : world_fact -> fact_version
val change_evidence_to_json : change_evidence -> Yojson.Safe.t
val change_evidence_of_json : Yojson.Safe.t -> (change_evidence, string) result

type change_event =
  { seq : int
  ; kind : change_event_kind
  ; target_id : string
  ; summary : string
  ; actor : string
  ; recorded_at : float
  ; evidence : change_evidence option
  }

val change_event_to_json : change_event -> Yojson.Safe.t

type search_hit =
  { entry_type : fts_entry_kind
  ; target_id : string
  ; title : string
  ; body : string
  ; score : float
  ; matched_terms : Workspace_memory_terms.evidence
      (** The query's literal matches on a partial hit. Omitted on complete
          hits and when the query was shortened. *)
  ; conflicting_fact_ids : string list
      (** Directly conflicting active World facts visible in the same read.
          Always empty for resources, even if their ID equals a fact ID. *)
  }

val search_hit_fields : search_hit -> (string * Yojson.Safe.t) list
(** Public lexical result fields. Keep the proposers' local identities
    and the ranking score of the full corpus out of the response. *)
