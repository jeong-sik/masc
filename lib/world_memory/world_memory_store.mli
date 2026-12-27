(** Lock-free MVCC SQLite WAL store for MASC World Memory
    ([<base_path>/.masc/world_memory.db]).

    All SQLite access runs off the main Eio domain via
    {!Domain_pool_ref.submit_io_or_inline}. SQLite WAL mode guarantees that
    concurrent Keepers and MCP resource readers NEVER block writers or sibling
    Keepers — ZERO workspace-global {!File_lock_eio} locks! *)

open World_memory_types

type store_error =
  | Db_unavailable of string
  | Invalid_state of string

val error_to_string : store_error -> string

val database_filename : string
val db_path : base_path:string -> string

(** Whether the database file is there to read. [Absent] is no file, or one
    that was created and never written. [Unreadable] is a path that cannot be
    looked at (permission, I/O) or is not a plain file; the reason is in the
    string. *)
type presence =
  | Absent
  | Present
  | Unreadable of string

val presence : base_path:string -> presence

(** {1 Lock-Free MVCC Reads} *)

val list_facts
  :  ?include_inactive:bool
  -> base_path:string
  -> unit
  -> (world_fact list, store_error) result

val get_fact
  :  base_path:string
  -> fact_id:string
  -> (world_fact option, store_error) result

val list_edges
  :  ?fact_id:string
  -> base_path:string
  -> unit
  -> (world_edge list, store_error) result

val list_index
  :  ?kind:index_entry_kind
  -> base_path:string
  -> unit
  -> (index_entry list, store_error) result

(** The best [limit] hits among the facts this reader gets and the readable
    index entries. A private fact is never a hit. [reads_fact] judges a fact
    before [limit] counts it. With the caller's [reads_keeper], indexed
    entries are checked with {!World_memory_types.index_entry_readable}. *)
val search_fts
  :  reads_keeper:(string -> bool)
  -> reads_fact:(world_fact -> bool)
  -> base_path:string
  -> query:string
  -> limit:int
  -> (search_hit list, store_error) result

(** Point-in-time consistent MVCC snapshot read inside a single lock-free
    [BEGIN DEFERRED] read-only SQLite WAL transaction on one connection,
    eliminating torn reads between [facts], [edges], [entries], and [digest]. *)
type consistent_snapshot =
  { facts : world_fact list
  ; edges : world_edge list
  ; entries : index_entry list
  ; digest : world_digest option
  }

val read_snapshot
  :  ?include_inactive:bool
  -> base_path:string
  -> unit
  -> (consistent_snapshot, store_error) result

(** The digest a reader gets: compiled solely from the shared active facts
    accepted by [reads_fact] and the index entries accepted by [reads_entry]
    (defaulting to all entries), with [digest_revision] derived from the
    maximum [updated_seq] of those reader-visible facts and entries so
    mutations or digest commits for unreadable records never shift the result.
    [None] when no reader-visible facts or entries exist. *)
val digest_for_reader
  :  ?reads_entry:(index_entry -> bool)
  -> reads_fact:(world_fact -> bool)
  -> consistent_snapshot
  -> world_digest option

(** Read one fact and its incident edges from a single lock-free
    [BEGIN DEFERRED] read-only SQLite WAL snapshot. When [include_inactive] is
    [false] (the default), a terminal ([Superseded] / [Molted]) fact returns
    [Ok None] and edges to terminal peers are omitted. A fact that [reads_fact]
    refuses is [Ok None] too, like an id nobody has. An edge is left out when
    [reads_fact] refuses the fact at its other end or that fact is missing. *)
val read_fact_with_edges
  :  ?include_inactive:bool
  -> reads_fact:(world_fact -> bool)
  -> base_path:string
  -> fact_id:string
  -> unit
  -> ((world_fact * world_edge list) option, store_error) result

(** Compact, deterministic read-only snapshot of verified [Canonical] World
    Memory facts (clearly framed as untrusted workspace notes) and unified
    Wiki/Artifact/Resource index entries, injected into per-Keeper Librarian
    context. It holds and counts the facts that [reads_fact] accepts and the
    entries visible to [reads_keeper], deriving the header's
    revision from those reader-visible rows alone. Returns [Ok None] when the
    DB has none of these yet. *)
val read_index_snapshot
  :  reads_keeper:(string -> bool)
  -> reads_fact:(world_fact -> bool)
  -> base_path:string
  -> (string option, store_error) result

(** The first [limit] changes after [since_seq] that this reader gets, oldest
    first, and the newest sequence among all retained changes visible to this
    reader ([0] when none). A change of a fact, and an edge between two, is
    left out unless [reads_fact] accepts every non-private fact it is about;
    store-wide digests and index batches are omitted. Single-entry upserts follow
    {!World_memory_types.index_entry_readable} for this reader. *)
val read_change_log
  :  reads_keeper:(string -> bool)
  -> reads_fact:(world_fact -> bool)
  -> base_path:string
  -> since_seq:int
  -> limit:int
  -> (change_event list * int, store_error) result

val max_change_log_rows : int
(** Retention bound for the World Memory change log. *)

val history_reader
  :  unit
  -> base_path:string
  -> ( (consistent_snapshot * (change_event list * int, store_error) result) option
     , store_error )
     result
(** Construct a cached reader of one SQLite read snapshot and its whole
    retained change log: the newest page of the log could hold only changes
    that one reader does not get. The cache serves every reader, so it holds
    inactive and private facts too, and the caller cuts what one reader may not
    see. A log that did not read is reported alongside the current facts, but
    is never cached. [Ok None] is a missing database. *)

type public_replacement =
  { predecessor_fact_id : string
  ; predecessor_claim : string
  ; successor_fact_id : string
  ; successor_claim : string
  }
(** A recorded replacement with public endpoints. The predecessor had
    already been superseded at the edge revision. The successor claim is
    the visible text at the read snapshot. *)

type shared_change =
  | Claim_added of fact_version
  | Claim_updated of { previous : fact_version option; current : fact_version }
  | Claim_retracted of { previous : fact_version option; current : fact_version }
  | Shared_edge of public_replacement option
  | Shared_index
  | Shared_digest
  | Private_change
  | Missing_change_evidence

val change_for_reader
  :  reads_keeper:(string -> bool)
  -> reads_fact:(world_fact -> bool)
  -> consistent_snapshot
  -> change_event
  -> shared_change
(** Interpret history using event-time evidence. A pre-existing row without
    evidence is eligible only when its subject can be proved from that same
    snapshot. Fact and endpoint visibility respects both the event scope
    and current private ownership. A change that {!read_change_log} leaves out
    for this reader is a [Private_change]. An edge has no replacement witness
    when the recorded endpoints, present edge tuple or retained claims do not
    establish one. *)

type balance_snapshot =
  { inventory : consistent_snapshot
  ; changes : (change_event * shared_change) list
  ; retained_from_seq : int option
        (** The first retained change that this reader gets. *)
  ; observed_rev : int
        (** The last change that this reader gets, [0] when there is none. *)
  ; head : int
        (** The last change of the whole log. It moves with changes that this
            reader does not get, so only the balance check reads it. *)
  ; verified : bool
  }

val read_balance_snapshot
  :  reads_keeper:(string -> bool)
  -> reads_fact:(world_fact -> bool)
  -> base_path:string
  -> (balance_snapshot, store_error) result
(** Read the bounded change tail and compare the allocation cursor, fact
    archive and retained versions within the inventory transaction. Older
    databases without that evidence still support individual changes. Each
    change is what it is for this reader ({!change_for_reader}); [inventory]
    holds every fact, because the comparison needs them all. *)

type captured_fact_version =
  { fact_id : string
  ; revision : int
  ; updated_seq : int
  ; claim : string
  }

type fact_history_action = Recorded | Revised | Retracted
type fact_history_writer = Librarian_promotion of { keeper_id : string }

type fact_history_event =
  { seq : int
  ; revision : int
  ; claim : string
  ; at_unix : float
  ; lifecycle : lifecycle
  ; action : fact_history_action
  ; actor : string
  ; writer : fact_history_writer option
  ; promotion_source_recorded : bool
  }

type fact_history =
  { captured : fact_history_event
  ; events : fact_history_event list
  ; complete : bool
  }

val read_fact_histories_for_reply
  :  base_path:string
  -> captured_fact_version list
  -> (fact_history option list, store_error) result
(** Resolve exact captured versions in input order, using one SQLite read
    transaction. Returned events are ordered by their ledger sequence. The
    range includes the capture, nearby public events, and the earliest and
    latest demonstrable public events. [complete] requires every revision from
    inception to the current version to be represented. An absent, unproved,
    or restricted anchor returns [None]. Only explicitly recorded Keeper
    promotions have a [writer]. [promotion_source_recorded] only indicates
    that a receipt exists in the World ledger; it carries no local source
    coordinates and must be filtered by the caller's access to the writer. *)

val read_promotion_source_for_reply
  :  base_path:string
  -> captured_fact_version
  -> event_seq:int
  -> can_read_source:(string -> bool)
  -> ((string * Librarian_lifecycle.world_promotion_receipt) option, store_error) result
(** Reprove the captured version and select one public promotion event of
    that same fact, within a single SQLite read transaction. The receipt is
    read only after [can_read_source] authorizes the recorded contributor.
    Absent, unproved, or restricted evidence returns [None]. *)

(** {1 Atomic Off-Domain Writes} *)

val upsert_fact
  :  base_path:string
  -> now:float
  -> actor:string
  -> fact_id:string
  -> claim:string
  -> category:Keeper_memory_os_types.category
  -> facets:string list
  -> scope:string
  -> provenance:provenance
  -> lifecycle:lifecycle
  -> (world_fact, store_error) result

val add_edge
  :  base_path:string
  -> now:float
  -> actor:string
  -> from_fact_id:string
  -> to_fact_id:string
  -> kind:edge_kind
  -> reason:string
  -> (world_edge, store_error) result

val transition_fact_lifecycle
  :  base_path:string
  -> now:float
  -> actor:string
  -> fact_id:string
  -> to_lifecycle:lifecycle
  -> reason:string
  -> (world_fact, store_error) result

type index_sync_input =
  { entry_id : string
  ; kind : index_entry_kind
  ; title : string
  ; uri : string
  ; summary : string
  ; facets : string list
  ; sha256 : string option
  }

val upsert_index_entry
  :  base_path:string
  -> now:float
  -> actor:string
  -> entry_id:string
  -> kind:index_entry_kind
  -> title:string
  -> uri:string
  -> summary:string
  -> facets:string list
  -> sha256:string option
  -> (index_entry, store_error) result

(** Atomically reconcile the full [world_index] table in ONE off-domain SQLite
    WAL transaction: skips unchanged entries (matching metadata + [sha256]),
    upserts new/changed entries, prunes stale/deleted entries, and recomputes
    the immutable {!world_digest}. [unread] holds the entry ids whose source is
    there and did not open: their rows stay as they are. Returns
    [(upserted_count, pruned_count, digest, digest_changed)]. *)
val sync_index_batch
  :  base_path:string
  -> now:float
  -> actor:string
  -> unread:string list
  -> index_sync_input list
  -> (int * int * world_digest * bool, store_error) result

(** Validate a nonempty batch of per-Keeper [Promote_to_world] proposals
    before opening the database or calling [shared_claim]. Apply them in ONE
    off-domain SQLite WAL transaction: skips terminal ([Superseded] /
    [Molted]) facts without resurrection and commits the updated
    {!world_digest}. Facts that share a facet tag stay separate facts; only
    the shared ledger joins facts (RFC world-promotion-joins-the-ledger-claim
    §3.3).

    [shared_claim ~keeper_id ~source_fact_ids] names the shared ledger claim a
    proposer's source facts were classified into (RFC
    world-promotion-joins-the-ledger-claim §3.1). A workspace promotion that
    names one joins that claim's fact: the fact shows the latest text, merges
    every proposer's provenance, and supersedes the active facts proposed
    earlier whose sources name the same claim. It is [Canonical] once two
    Keepers proposed it and [Consolidated] while the claim is
    [corroborated]; it never steps down. Other promotions keep the text
    identity. The returned edges include the supersede edges. *)
val apply_promotion_batch
  :  base_path:string
  -> now:float
  -> keeper_id:string
  -> shared_claim:(keeper_id:string -> source_fact_ids:string list -> shared_claim option)
  -> Librarian_lifecycle.world_promotion list
  -> (world_fact list * world_edge list * world_digest * bool, store_error) result

(** Every stored fact and edge, each labelled and with this build's verdict:
    [Ok ()] when it decodes, [Error detail] when every read that meets it
    fails. The deploy preflight's [validate-stores] reads this; an absent
    store gives no rows. *)
val validate_rows
  :  base_path:string
  -> ((string * (unit, string) result) list, store_error) result

(** Fold the World facts the shared ledger now classifies, in ONE off-domain
    SQLite WAL transaction (RFC world-promotion-joins-the-ledger-claim §3.1).
    For each workspace claim that an active text fact's sources name, or that
    the claim's own fact still names, the claim's fact takes the latest of
    those facts' text, every proposer and the ledger's corroboration, and
    supersedes the text facts. Run after the ledger records a classification,
    so a fact promoted before its source was classified joins its claim
    without waiting for the claim's next promotion. Returns the supersede
    edges added and whether the digest changed. Without a store it does
    nothing and creates none. *)
val fold_shared_claims
  :  base_path:string
  -> now:float
  -> shared_claim:(keeper_id:string -> source_fact_ids:string list -> shared_claim option)
  -> (world_edge list * bool, store_error) result

(** Deterministically compile and persist a new immutable {!world_digest}
    revision whenever the active fact set or unified index hash changed. *)
val commit_digest
  :  base_path:string
  -> now:float
  -> actor:string
  -> unit
  -> (world_digest * bool, store_error) result
