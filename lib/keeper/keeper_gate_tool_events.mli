(** Keeper_gate_tool_events — operator-visible aggregates of tool
    rejections and the live approval queue.

    Two ingestion paths backing the public surface:
    - In-memory ring of recent tool-skip events fed by
      [record_tool_skipped] (the [Keeper_keepalive_signal] callback).
    - Workspace-scoped durable approval queue reads.

    The ring buffer, rejection event record, and its snapshot are
    intentionally hidden: callers consume the top-level {!t} value only. *)

(** Approval queue snapshot computed from the live pending set.
    [depth] is the count of pending approvals; the percentile fields
    are [None] only when [depth = 0]. *)
type approval_summary = {
  depth : int;
  p50_wait_sec : float option;
  p95_wait_sec : float option;
  oldest_pending_sec : float option;
}

(** Tool-rejection counts over a window with the approval queue summary.
    [approval_queue] is [Error] when the queue store cannot be read, so an
    unreadable queue is never reported as an empty one. [tool_rejections] is
    the top rows of {!tool_rejection_counts}, in its order. *)
type t = {
  generated_at : float;  (** Unix seconds. *)
  window_minutes : int;
  tool_rejections : (string * string * int) list;
      (** [(tool_name, reason_code, count)]. *)
  approval_queue :
    (approval_summary, Keeper_approval_queue_result.storage_error) result;
}

val record_tool_skipped_for_keeper :
  keeper_name:string ->
  tool_name:string ->
  reason_code:string ->
  unit
(** Record a Keeper-attributed tool-skip event so per-Keeper read filters can
    scope rejection counts to Keepers the caller may read. *)

val read :
  ?reads_keeper:(string -> bool) ->
  ?include_unattributed:bool ->
  base_path:string ->
  window_minutes:int ->
  unit ->
  t
(** The production boundary samples its clock exactly once. Pending approval
    entries and attributed rejection events are filtered through [reads_keeper]
    (defaulting to all Keepers). Unattributed rejection events are included only
    when [include_unattributed] is [true] (default [true]). *)

(** {1 Test hooks} *)

val reset_for_testing : unit -> unit
(** Drop every event from the in-memory ring so an alcotest case can
    start from a clean state regardless of test order. *)

val inject_for_testing :
  tool_name:string ->
  reason_code:string ->
  ts:float ->
  unit
(** Push a synthetic unattributed skip event into the ring without going through
    the production [record_tool_skipped] path so tests can backdate
    [ts] for window-boundary assertions. *)

val inject_with_keeper_for_testing :
  keeper_name:string ->
  tool_name:string ->
  reason_code:string ->
  ts:float ->
  unit
(** Push a synthetic Keeper-attributed skip event into the ring for per-Keeper
    visibility assertions. *)

val max_ring_size_for_testing : int
(** Production ring cap, exposed only so tests do not duplicate the
    bounded-buffer constant. *)

val ring_size_for_testing : unit -> int
(** Current bounded ring size. *)

val record_tool_skipped_with_append_for_testing :
  append:(unit -> unit) ->
  tool_name:string ->
  reason_code:string ->
  unit
(** Run the production exception-handling path with an injected append
    callback so tests can prove metrics/log visibility without relying
    on an actual mutex failure. *)

val of_pending_result_for_testing :
  ?reads_keeper:(string -> bool) ->
  ?include_unattributed:bool ->
  now_ts:float ->
  window_minutes:int ->
  ( Keeper_approval_queue_rules_types.pending_approval list
  , Keeper_approval_queue_result.storage_error )
  result ->
  t
(** Project an injected workspace read result through the production
    projection. *)

val tool_rejection_counts :
  ?reads_keeper:(string -> bool) ->
  ?include_unattributed:bool ->
  now_ts:float ->
  window_minutes:int ->
  unit ->
  (string * string * int) list
(** Aggregate [(tool_name, reason_code, count)] over the supplied
    window. [now_ts] is injectable for testing. Returns a deterministic
    ordering: count desc, then tool_name asc, then reason_code asc.
    Exposed for direct test access; the GraphQL path consumes it via
    {!read}. *)
