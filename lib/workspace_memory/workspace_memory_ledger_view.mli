(** Reads of the file-backed Curator ledger. A read that takes [reads_keeper]
    answers one reader: it holds only what {!Workspace_memory_ledger.for_reader}
    leaves, and its counts count that. *)

type source_state = Source_present | Source_absent | Source_unavailable
(** Whether the Keeper store a fact came from still holds it. [Source_absent]
    means the store was read and the fact is not there; [Source_unavailable]
    means the store, or the whole source resolution, could not be read. *)

val source_state_to_string : source_state -> string

type fact_row =
  { fact : Workspace_memory_ledger.fact_ref
  ; disposition : Workspace_memory_ledger.disposition
  ; current_claim : string option
  ; source_state : source_state
  }
(** One ledger fact in {!Workspace_memory_ledger.dispositions} order, with the
    claim its source holds now. *)

type source_resolution =
  | Sources_resolved
  | Sources_unavailable of string

type view =
  | Ledger_missing
  | Ledger_available of
      { ledger_sha256 : string
      ; source_resolution : source_resolution
      ; ledger : Workspace_memory_ledger.t
      ; facts : fact_row list
      }

type captured
(** A checked classification file or its observed absence, without sources. *)

val capture : base_path:string -> (captured, string) result
val classifications : captured -> Workspace_memory_ledger.t option
(** The unfiltered ledger. Apply [Workspace_memory_ledger.for_reader] to the
    entire classification before selecting individual sources. *)

val resolve : base_path:string -> captured -> view
(** Resolve the inventory for the captured ledger, including source gaps. *)

val observe : base_path:string -> (view, string) result
(** The ledger read behind {!read}, before it becomes JSON. *)

val for_reader : reads_keeper:(string -> bool) -> view -> view
(** The view as one reader is shown it. A cache may hold the view of
    {!observe}, which is the same for everybody, and cut it per answer. *)

type entry_kind = Claim | Conflict

type entry =
  { id : string
  ; text : string
  ; members : fact_row list
  }

val entries : entry_kind -> view -> entry list
(** Entries and the facts assigned to them in this reader's view, in ledger
    order. A conflict is a classification, not a set of pairwise edges. *)

val view_to_json : view -> Yojson.Safe.t

val read : base_path:string -> (Yojson.Safe.t, string) result
(** Current file-backed Curator ledger with best-effort Keeper fact resolution.
    Old proposal files are ignored. A missing ledger is explicit; a corrupt
    ledger is an error. Resolved claims are observations, not verification. *)

val summary :
  reads_keeper:(string -> bool) -> base_path:string -> (Yojson.Safe.t, string) result
(** Claim/conflict summaries with member fact references only. No original
    bodies or workspace-sized fact array is returned. *)

val conflicts :
  reads_keeper:(string -> bool) -> base_path:string -> (Yojson.Safe.t, string) result
(** Only the visible conflict groups and their member references. Claim
    summaries wait for an explicit index request. *)

val inventory :
  ?now:float ->
  reads_keeper:(string -> bool) ->
  base_path:string ->
  unit ->
  (Yojson.Safe.t, string) result
(** Availability, counts and ordinary fact absence from that ledger snapshot,
    without memory bodies. Store discovery failures and partial ordinary reads
    remain explicit; reasons for absence are not inferred. Only the stores of
    Keepers accepted by [reads_keeper] contribute to the absence counts. *)

val search :
  reads_keeper:(string -> bool) ->
  base_path:string ->
  query:string ->
  limit:int ->
  (Yojson.Safe.t, string) result
(** Rank claim/conflict texts using the memory search index. Whole queries
    come first, then all literal terms, then partial matches. Partial hits
    include [matched_terms] for bounded queries. Counts include
    visible matches outside the page. Results carry IDs for detail reads.
    An unavailable index preserves literal and all-term matches in store order,
    with literal matches first and [ranking_unavailable] set. Ledger read
    failures remain errors. *)

type resolved_snapshot
val resolve_snapshot :
  reads_keeper:(string -> bool) -> base_path:string -> (resolved_snapshot, string) result
(** Resolve the ledger and current source records once, as one reader is shown
    them. The immutable result can answer multiple IDs without further
    storage reads. It remains an observation of that read; callers must refresh
    before publishing after intervening model work. *)

val detail_in_snapshot : resolved_snapshot -> id:string -> (Yojson.Safe.t, string) result
(** Look up one claim or conflict in a previously resolved snapshot. *)

val summary_in_snapshot : resolved_snapshot -> (Yojson.Safe.t, string) result
(** Project the candidate list from the same snapshot used for detail reads. *)

val detail :
  reads_keeper:(string -> bool) ->
  base_path:string ->
  id:string ->
  (Yojson.Safe.t, string) result
(** Resolve one claim or conflict and its current member facts. An id the reader
    is not shown answers like an id the ledger does not hold. *)

module For_testing : sig
  val search_with_rank :
    rank:(query:string -> string list ->
      ((int * float) list, Keeper_memory_search_index.error) result) ->
    reads_keeper:(string -> bool) ->
    base_path:string -> query:string -> limit:int -> (Yojson.Safe.t, string) result
  (** Exercise index unavailability while using the real ledger read and
      query selection. Production uses [Keeper_memory_search_index.rank]. *)

  val summary_with_load :
    load:(base_path:string -> (Workspace_memory_ledger.t, string) result) ->
    reads_keeper:(string -> bool) ->
    base_path:string -> (Yojson.Safe.t, string) result
  (** Exercise an atomic replacement between descriptor observation and the
      content read. Production uses [Workspace_memory_ledger.load]. *)
end
