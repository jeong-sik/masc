(** Cache readings from a captured turn's final attempt. A resumed
    conversation's delta has already been resolved against its own cursor.
    Request-by-request reporting instead uses the recorded sum. *)
type t

type page

type preparation =
  { turn_ref : Ids.Turn_ref.t
  ; captured_at : float
  ; capture_id : string
  }
(** The selected stored preparation. Retries can share both the turn and
    the timestamp. New settlements must name its exact capture. *)

val prepare_page :
  store:Dated_jsonl.t -> keeper:string -> preparation list -> unit -> page
(** A reader for this exact selection. Repeated reads validate the day files
    and process only appended rows while their cursors hold. An invalidated
    cursor requires a new read of that file. No metric row text is kept. *)

val read_page : store:Dated_jsonl.t -> keeper:string -> preparation list -> page
(** One read for all requested preparations.
    A settlement that predates a new preparation cannot answer for it.
    Each lookup ends at its own row or the end of the requested day range.
    Duplicate identity fields and conflicting preparations for one
    reference make that reading unreadable. *)

val find : page -> Ids.Turn_ref.t -> t
val page_cacheable : page -> bool

val read : store:Dated_jsonl.t -> keeper:string -> preparation -> t
(** Look up one Keeper, trace and turn in the metrics store, newest first.
    Settlement can cross midnight. Only files from the capture's UTC day
    onward can contain it. Missing reports, unresolved counters, read errors
    and measured zeroes are distinct. A settled reading uses its own
    evidence. An explicit absence, mismatch or invalid capture identity
    blocks association, including a fallback from the turn record. Rows
    predating capture receipts remain identified as turn-level readings. *)

val cacheable : t -> bool
(** Retry a failed store read on the next request. A bad measurement
    remains unreadable while its file stamp stays the same. *)

val to_json : t -> Yojson.Safe.t
(** Carries a reason when unresolved. When measured, conveys the scope,
    counts, optional first reported request and excluded attempts. Session
    increases expose [first_request] only when [turn_boundary] is aligned.
    Older receipts give no counter boundary, even if they contain a candidate
    first request. Their separately settled session delta remains visible. A new
    Codex session can include its start reason, a resume its host decisions.
    A Claude Code turn total can include its input mode, the User blocks
    of a resume and whether the client reported compaction during the turn.
    ACP can report the actual start or resume and any resumed User blocks
    on either a turn total or a matching conversation delta, according to
    the driver. No decision is inferred from a count or a runtime id.
    An unknown decision never invalidates the separately measured counts. *)

val response_field : t -> string * Yojson.Safe.t
(** Direct response sums use [request_cache]. [client_cache] is reserved
    for official client scopes and common availability states. *)
