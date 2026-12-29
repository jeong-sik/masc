(** How often a Keeper used each tool, how long the calls took and how many
    failed, over a window of its trace files. *)

type tool_stat = {
  name : string;
  call_count : int;
  success_count : int;
  failure_count : int;
  deferred_count : int;
  unknown_count : int;
  avg_duration_ms : int;
  p95_duration_ms : int;
  max_duration_ms : int;
  last_used_at : string;
}

type hourly_bucket = {
  hour : string;  (** ISO8601 hour start, e.g. "2026-04-06T10:00:00Z" *)
  call_count : int;
  error_count : int;
  deferred_count : int;
  unknown_count : int;
}

(** The file name and one-based positions among nonblank JSONL records.
    Damaged records without a timestamp cannot be assigned to a narrower window. *)
type read_issue = {
  file : string;
  invalid_json : int;
  invalid_record : int;
  first_skipped_record : int option;
  last_skipped_record : int option;
  unreadable : bool;
}

type t = {
  tools : tool_stat list;  (** Most calls first. *)
  timeline : hourly_bucket list;  (** Oldest hour first. *)
  latest_ts : float option;
  issues : read_issue list;
  conflicting_executions : int;
  partial_read : bool;  (** The trace or its execution identities are incomplete. *)
}

val read :
  masc_root:string -> keeper_name:string -> since:float -> retain_since:float -> t
(** The calls made from [since] on. The typed disposition settles a
    call. An explicit error with no disposition is counted as a failure.
    Coalesce the retained observations before applying [since]. A settlement
    belongs to the hour of the most recent terminal receipt. In the absence of
    a settlement use the latest deferral, then the latest unknown observation.
    Conflicting receipts count once as unknown at the latest observation. A
    conflict between tool names contributes to the hour but to neither tool.
    [p95_duration_ms] is the sample at {!Tool_rank_laws.rank}, as in
    the server-wide tool metrics.

    Calls from [retain_since] on are kept between reads, without their arguments
    and results, so the next read decodes only what was appended. A file that
    cannot be read is logged, and what was kept of it is counted. *)

val read_with_observations :
  masc_root:string -> keeper_name:string -> since:float -> retain_since:float ->
  t * (trace_id:string -> execution_id:string -> recorded_at:float -> bool)
(** As {!read}. The accompanying lookup checks the exact original's
    timestamp and execution identity in the same trace snapshot. It does
    no I/O and refuses incomplete reads. *)

val read_issue_to_json : read_issue -> Yojson.Safe.t
val tool_stat_to_json : tool_stat -> Yojson.Safe.t
val hourly_bucket_to_json : hourly_bucket -> Yojson.Safe.t
