(** Telemetry_coverage_gap — durable record of telemetry write-path
    failures.

    A "coverage gap" is a moment when one telemetry lane wrote
    successfully but another did not, leaving the dashboards
    showing stale data even though the producer is healthy.
    {!record} stamps a JSONL row under
    [<masc_root>/telemetry-coverage-gaps/] so unified telemetry
    can surface the gap on its next read.

    Callers consume only the recorder and the reader. *)

val subscribe_changed : (canonical_masc_root:string -> unit) -> (unit -> unit)
(** Process-local after-attempt read invalidation, including uncertain writes.
    It does not assert that a durable gap exists. The root is resolved before the
    append attempt. Notification itself performs no I/O and names only the root. The callback must not block or yield; release is
    idempotent. Listener exceptions cannot reclassify the durable append. *)

val record :
  masc_root:string ->
  source:string ->
  producer:string ->
  durable_store:string ->
  dashboard_surface:string ->
  stale_reason:string ->
  ?keeper_name:string ->
  ?trace_id:string ->
  ?execution_id:string ->
  ?row_ts:float ->
  ?error:string ->
  ?exn:exn ->
  unit ->
  unit
(** Append one [masc.telemetry_coverage_gap.v1] JSONL row to the
    durable store.

    [keeper_name] / [trace_id] / [error] are optional contextual
    fields — when omitted (or empty after trim) the JSON value
    is rendered as [`Null] rather than the empty string so
    downstream consumers can distinguish "missing" from
    "deliberately blank".

    [exn] is the typed path: when present, [record] calls
    [System_error_class.classify_exn] internally to derive
    [error_class] (errno match → typed variant) and uses
    [Printexc.to_string exn] as the raw [error] string unless an
    explicit [error] argument is also supplied. When [exn] is absent
    but [error] is present, the tag is [other]. When both are absent,
    [error_class] is [`Null].

    The wire row carries an [error_class] field alongside the existing
    [error] field — readers key on the typed tag, not on substrings of
    [error]. *)

type tool_source = Tool_calls | Trajectory
type proof = { execution_id : string; trace_id : string; recorded_at : float }
type tool_gaps = {
  visible : Yojson.Safe.t list;
  unresolved : int;
  confirmed : int;
  incomplete : bool;
}

val read_tools :
  masc_root:string -> keeper_name:string -> source:tool_source ->
  period:(float * float) option ->
  verify:(proof list -> proof -> bool) -> tool_gaps
(** Select the Keeper's own and workspace-wide failures for the source
    and half-open period before limiting the displayed evidence. A recovery
    needs positive evidence for that exact original, never a later timestamp.
    [verify] performs one batched lookup for the selected proofs, if any. *)

val reason : tool_gaps -> string option
val summary : tool_gaps -> Yojson.Safe.t

val read_recent :
  masc_root:string ->
  n:int ->
  Yojson.Safe.t list
(** Return the most recent [n] JSON rows from the coverage-gap
    store. Newest-first ordering matches
    [Dated_jsonl.read_recent]. Returns the empty list when
    [n <= 0] or when the store directory does not yet exist
    (no rows have been recorded for this [masc_root]). *)
