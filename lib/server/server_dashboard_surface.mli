(** Shared DashboardSurface envelope helpers.

    The envelope is additive: callers keep their current JSON body and attach
    [dashboard_surface_envelope] so frontend/read-model migrations can consume a
    stable metadata shape before any endpoint body is versioned. *)

type cache_state =
  | Cache_hit
  | Cache_miss
  | Cache_request_cache
  | Cache_timeout_fallback
  | Cache_initializing
  | Cache_stale
  | Cache_fresh
  | Cache_request_swr_or_inline_compute

val cache_state_to_string : cache_state -> string
(** The [cache_state] word every producer emits; the only encoding site. *)

val cache_state_of_string : string -> cache_state option
(** Strict decode of a stored [cache_state] word; [None] outside the set. *)

type cache_metadata = {
  state : cache_state;
  key : string option;
  ttl_s : float option;
  stale : bool;
  stale_reason : string option;
  latest_age_s : float option;
  health : string option;
}

type t = {
  schema : string;
  schema_version : int;
  surface : string;
  source : string;
  generated_at_iso : string;
  cache : cache_metadata;
}

val attach :
  ?cache_key:string ->
  ?ttl_s:float ->
  ?cache_state:cache_state ->
  surface:string ->
  source:string ->
  Yojson.Safe.t ->
  Yojson.Safe.t
(** [attach json] returns [json] with a [dashboard_surface_envelope] field when
    [json] is an object. Existing root fields are preserved. *)
