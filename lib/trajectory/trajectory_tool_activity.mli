(** How often a Keeper used each tool, how long the calls took and how many
    failed, over a window of its trace files. *)

type tool_stat = {
  name : string;
  call_count : int;
  success_count : int;
  failure_count : int;
  avg_duration_ms : int;
  p95_duration_ms : int;
  max_duration_ms : int;
  last_used_at : string;
}

type hourly_bucket = {
  hour : string;  (** ISO8601 hour start, e.g. "2026-04-06T10:00:00Z" *)
  call_count : int;
  error_count : int;
}

type t = {
  tools : tool_stat list;  (** Most calls first. *)
  timeline : hourly_bucket list;  (** Oldest hour first. *)
  latest_ts : float option;
  partial_read : bool;  (** A trace file could not be read during this scan. *)
}

val read :
  masc_root:string -> keeper_name:string -> since:float -> retain_since:float -> t
(** The calls made from [since] on. A call that ended in an error counts as a
    failure. [p95_duration_ms] is the sample at {!Tool_rank_laws.rank}, as in
    the server-wide tool metrics.

    Calls from [retain_since] on are kept between reads, without their arguments
    and results, so the next read decodes only what was appended. A file that
    cannot be read is logged, and what was kept of it is counted. *)

val tool_stat_to_json : tool_stat -> Yojson.Safe.t
val hourly_bucket_to_json : hourly_bucket -> Yojson.Safe.t
