(** Shared additive envelope for dashboard read models. *)

type cache_state =
  | Cache_hit
  | Cache_miss
  | Cache_request_cache
  | Cache_timeout_fallback
  | Cache_initializing
  | Cache_stale
  | Cache_fresh
  | Cache_request_swr_or_inline_compute

let cache_state_to_string = function
  | Cache_hit -> "hit"
  | Cache_miss -> "miss"
  | Cache_request_cache -> "request_cache"
  | Cache_timeout_fallback -> "timeout_fallback"
  | Cache_initializing -> "initializing"
  | Cache_stale -> "stale"
  | Cache_fresh -> "fresh"
  | Cache_request_swr_or_inline_compute -> "request_swr_or_inline_compute"

let cache_state_of_string = function
  | "hit" -> Some Cache_hit
  | "miss" -> Some Cache_miss
  | "request_cache" -> Some Cache_request_cache
  | "timeout_fallback" -> Some Cache_timeout_fallback
  | "initializing" -> Some Cache_initializing
  | "stale" -> Some Cache_stale
  | "fresh" -> Some Cache_fresh
  | "request_swr_or_inline_compute" -> Some Cache_request_swr_or_inline_compute
  | _ -> None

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

let schema = "masc.dashboard_surface.v1"

let string_field key json =
  match Json_util.assoc_member_opt key json with
  | Some (`String value) -> String_util.trim_nonempty value
  | _ -> None
;;

let float_field key json =
  match Json_util.assoc_member_opt key json with
  | Some (`Float value) -> Some value
  | Some (`Int value) -> Some (float_of_int value)
  | _ -> None
;;

let projection_diagnostics json =
  match Json_util.assoc_member_opt "projection_diagnostics" json with
  | Some (`Assoc fields) -> `Assoc fields
  | _ -> `Assoc []
;;

let first_some values =
  List.find_map Fun.id values
;;

let generated_at_iso json =
  let diagnostics = projection_diagnostics json in
  first_some
    [ string_field "generated_at_iso" json
    ; string_field "generated_at" json
    ; string_field "generated_at" diagnostics
    ]
  (* NDT-OK: response metadata fallback only; source projections remain deterministic. *)
  |> Option.value ~default:(Masc_domain.now_iso ())
;;

let stale_reason json =
  let diagnostics = projection_diagnostics json in
  first_some
    [ string_field "stale_reason" json
    ; string_field "stale_reason" diagnostics
    ]
;;

let cache_state_of_json ~default json =
  match string_field "cache_state" (projection_diagnostics json) with
  | Some value -> (
      match cache_state_of_string value with
      | Some state -> state
      | None -> default)
  | None -> default
;;

let make
      ?cache_key
      ?ttl_s
      ?(cache_state = Cache_request_cache)
      ~surface
      ~source
      json
  =
  let stale_reason = stale_reason json in
  {
    schema;
    schema_version = 1;
    surface;
    source;
    generated_at_iso = generated_at_iso json;
    cache =
      {
        state = cache_state_of_json ~default:cache_state json;
        key = cache_key;
        ttl_s;
        stale = Option.is_some stale_reason;
        stale_reason;
        latest_age_s = float_field "latest_age_s" json;
        health = string_field "health" json;
      };
  }
;;

let to_json envelope =
  `Assoc
    [ "schema", `String envelope.schema
    ; "schema_version", `Int envelope.schema_version
    ; "surface", `String envelope.surface
    ; "source", `String envelope.source
    ; "generated_at_iso", `String envelope.generated_at_iso
    ; ( "cache"
      , `Assoc
          [ "state", `String (cache_state_to_string envelope.cache.state)
          ; "key", Json_util.string_opt_to_json envelope.cache.key
          ; "ttl_s", Json_util.float_opt_to_json envelope.cache.ttl_s
          ; "stale", `Bool envelope.cache.stale
          ; "stale_reason", Json_util.string_opt_to_json envelope.cache.stale_reason
          ; "latest_age_s", Json_util.float_opt_to_json envelope.cache.latest_age_s
          ; "health", Json_util.string_opt_to_json envelope.cache.health
          ] )
    ]
;;

let attach ?cache_key ?ttl_s ?cache_state ~surface ~source json =
  match json with
  | `Assoc fields ->
    let envelope = make ?cache_key ?ttl_s ?cache_state ~surface ~source json in
    `Assoc
      (("dashboard_surface_envelope", to_json envelope)
       :: List.remove_assoc "dashboard_surface_envelope" fields)
  | other -> other
;;
