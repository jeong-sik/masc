type transport =
  | Http
  | Cli
[@@deriving enumerate]

let transport_to_string = function
  | Http -> "http"
  | Cli -> "cli"
;;

type provider_status =
  | Reachable
  | Auth_failed
  | Endpoint_not_found
  | Server_error
  | Http_error
  | Skipped_cli
  | Skipped_native_auth
  | Refused
  | Invalid_execution_transport
  | Invalid_endpoint
  | Missing_auth
  | Network_error
[@@deriving enumerate]

let provider_status_to_string = function
  | Reachable -> "reachable"
  | Auth_failed -> "auth_failed"
  | Endpoint_not_found -> "endpoint_not_found"
  | Server_error -> "server_error"
  | Http_error -> "http_error"
  | Skipped_cli -> "skipped_cli"
  | Skipped_native_auth -> "skipped_native_auth"
  | Refused -> "refused"
  | Invalid_execution_transport -> "invalid_execution_transport"
  | Invalid_endpoint -> "invalid_endpoint"
  | Missing_auth -> "missing_auth"
  | Network_error -> "network_error"
;;

type provider =
  { runtime_id : string
  ; provider_id : string
  ; provider_display_name : string
  ; model_id : string
  ; model_api_name : string
  ; protocol : string
  ; runtime_kind : string
  ; transport : transport
  ; auth_kind : string
  ; credential_required : bool
  ; auth_present : bool
  ; status : provider_status
  ; http_status : int option
  ; latency_ms : float option
  ; model_count : int option
  ; content_type : string option
  ; downloaded_bytes : int option
  ; endpoint_url : string option
  ; probe_url : string option
  ; error : string option
  ; checked_at : string
  }

type probe_status =
  | Healthy
  | Idle
  | Degraded
  | Unavailable
  | Unreachable
  | Warming_up
[@@deriving enumerate]

(* The four states a probe of providers can end in are the shared health words;
   the two a probe that gave nothing can end in are this probe's own. *)
let probe_status_to_string = function
  | Healthy -> Health_status.to_string Health_status.Ok
  | Idle -> Health_status.to_string Health_status.Idle
  | Degraded -> Health_status.to_string Health_status.Degraded
  | Unavailable -> Health_status.to_string Health_status.Unavailable
  | Unreachable -> "unreachable"
  | Warming_up -> "warming_up"
;;

type summary =
  { runtimes : int
  ; probed : int
  ; reachable : int
  ; failed : int
  ; skipped : int
  ; default_runtime_id : string option
  }

type probe =
  { source : string
  ; status : probe_status
  ; probe_ok : bool
  ; checked_at : string
  ; summary : summary
  ; providers : provider list
  ; errors : string list
  ; observations : string list
  ; limitations : string list
  }

let provider_reachable (p : provider) =
  match p.status with
  | Reachable -> Some true
  | Skipped_cli | Skipped_native_auth | Refused -> None
  | Auth_failed
  | Endpoint_not_found
  | Server_error
  | Http_error
  | Invalid_execution_transport
  | Invalid_endpoint
  | Missing_auth
  | Network_error -> Some false
;;

let probe_of_providers ~source ~checked_at ~default_runtime_id (providers : provider list) : probe =
  let count found =
    providers
    |> List.filter (fun p -> Option.equal Bool.equal (provider_reachable p) found)
    |> List.length
  in
  let skipped = count None in
  let reachable = count (Some true) in
  let failed = count (Some false) in
  let probed = List.length providers - skipped in
  (* Every provider asked answered: ok. None asked: idle. Some failed: degraded
     when another answered, unavailable when none did. *)
  let status =
    if failed = 0 && probed > 0
    then Healthy
    else if failed = 0
    then Idle
    else if reachable > 0
    then Degraded
    else Unavailable
  in
  let errors =
    List.filter_map
      (fun (p : provider) ->
         match provider_reachable p with
         | Some false ->
           Some (Printf.sprintf "%s: %s" p.runtime_id (provider_status_to_string p.status))
         | Some true | None -> None)
      providers
  in
  { source
  ; status
  ; probe_ok = failed = 0
  ; checked_at
  ; summary = { runtimes = List.length providers
      ; probed
      ; reachable
      ; failed
      ; skipped
      ; default_runtime_id
      }
  ; providers
  ; errors
  ; observations =
      [ Printf.sprintf
          "runtime.toml provider reachability: %d reachable, %d failed, %d skipped"
          reachable
          failed
          skipped
      ]
  ; limitations =
      [ "Probe checks provider metadata endpoints only; it does not send a completion \
         request."
      ; "CLI runtimes are listed but not executed by the dashboard probe."
      ]
  }
;;

let degraded_probe ~source ~checked_at ~status ~error ~observation ~limitation : probe =
  { source
  ; status
  ; probe_ok = false
  ; checked_at
  ; summary =
      { runtimes = 0
      ; probed = 0
      ; reachable = 0
      ; failed = 0
      ; skipped = 0
      ; default_runtime_id = None
      }
  ; providers = []
  ; errors = [ error ]
  ; observations = [ observation ]
  ; limitations = [ limitation ]
  }
;;

let without_check_times (probe : probe) : probe =
  { probe with
    checked_at = ""
  ; providers = List.map (fun (p : provider) -> { p with checked_at = "" }) probe.providers
  }
;;

let equal_ignoring_check_times (a : probe) (b : probe) =
  without_check_times a = without_check_times b
;;

type refresh_state =
  | Refresh_fresh
  | Refresh_recent
  | Refresh_served_stale
  | Refresh_warming_up
[@@deriving enumerate]

let refresh_state_to_string = function
  | Refresh_fresh -> "fresh"
  | Refresh_recent -> "recent"
  | Refresh_served_stale -> "served_stale"
  | Refresh_warming_up -> "warming_up"
;;

type envelope =
  { generated_at : string
  ; refreshed_at_unix : float option
  ; cache_ttl_sec : float
  ; cache_age_sec : float option
  ; cache_hit : bool
  ; refresh_state : refresh_state
  ; probe : probe
  }

let provider_to_json (p : provider) : Yojson.Safe.t =
  `Assoc
    [ "runtime_id", `String p.runtime_id
    ; "provider_id", `String p.provider_id
    ; "provider_display_name", `String p.provider_display_name
    ; "model_id", `String p.model_id
    ; "model_api_name", `String p.model_api_name
    ; "protocol", `String p.protocol
    ; "runtime_kind", `String p.runtime_kind
    ; "transport", `String (transport_to_string p.transport)
    ; "auth_kind", `String p.auth_kind
    ; "credential_required", `Bool p.credential_required
    ; "auth_present", `Bool p.auth_present
    ; "status", `String (provider_status_to_string p.status)
    ; ( "reachable"
      , match provider_reachable p with
        | Some value -> `Bool value
        | None -> `Null )
    ; "http_status", Json_util.int_opt_to_json p.http_status
    ; "latency_ms", Json_util.float_opt_to_json p.latency_ms
    ; "model_count", Json_util.int_opt_to_json p.model_count
    ; "content_type", Json_util.string_opt_to_json p.content_type
    ; "downloaded_bytes", Json_util.int_opt_to_json p.downloaded_bytes
    ; "endpoint_url", Json_util.string_opt_to_json p.endpoint_url
    ; "probe_url", Json_util.string_opt_to_json p.probe_url
    ; "error", Json_util.string_opt_to_json p.error
    ; "checked_at", `String p.checked_at
    ]
;;

let probe_to_json (p : probe) : Yojson.Safe.t =
  `Assoc
    [ "source", `String p.source
    ; "status", `String (probe_status_to_string p.status)
    ; "probe_ok", `Bool p.probe_ok
    ; "checked_at", `String p.checked_at
    ; ( "summary"
      , `Assoc
          [ "runtimes", `Int p.summary.runtimes
          ; "probed", `Int p.summary.probed
          ; "reachable", `Int p.summary.reachable
          ; "failed", `Int p.summary.failed
          ; "skipped", `Int p.summary.skipped
          ; "default_runtime_id", Json_util.string_opt_to_json p.summary.default_runtime_id
          ] )
    ; "providers", `List (List.map provider_to_json p.providers)
    ; "errors", Json_util.json_string_list p.errors
    ; "observations", Json_util.json_string_list p.observations
    ; "limitations", Json_util.json_string_list p.limitations
    ]
;;

let to_json (e : envelope) : Yojson.Safe.t =
  `Assoc
    [ "generated_at", `String e.generated_at
    ; "refreshed_at_unix", Json_util.float_opt_to_json e.refreshed_at_unix
    ; "cache_ttl_sec", `Float e.cache_ttl_sec
    ; "cache_age_sec", Json_util.float_opt_to_json e.cache_age_sec
    ; "cache_hit", `Bool e.cache_hit
    ; "refresh_state", `String (refresh_state_to_string e.refresh_state)
    ; "probe", probe_to_json e.probe
    ]
;;
