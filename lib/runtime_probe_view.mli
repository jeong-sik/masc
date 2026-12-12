(** The dashboard's runtime reachability probe, as a typed value.

    The server probes each configured provider's metadata endpoint on its own
    clock and keeps the latest result. [GET /api/v1/dashboard/runtime-probe]
    answers that result as JSON and the dashboard reads every key of it. This
    module is the value both the server and a GraphQL reader take, so a client
    never classifies a status string itself. {!to_json} writes the REST body
    from the value.

    A provider's outcome and the probe's overall state are closed sums. Each
    is converted to its wire spelling by a match with no catch-all. *)

type transport =
  | Http
  | Cli
[@@deriving enumerate]

val transport_to_string : transport -> string

(** What one provider's probe found. [Skipped_cli], [Skipped_native_auth] and
    [Refused] are stated skips: the provider was not asked. [Reachable] is the
    one answer; every other status is a failure. {!provider_reachable} says
    which. *)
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

val provider_status_to_string : provider_status -> string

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

(** The probe's overall state. [Healthy] (spelled [ok]), [Idle], [Degraded] and [Unavailable] are
    the shared health vocabulary; [Unreachable] is a probe that raised and
    [Warming_up] is the stand-in before the first probe lands. *)
type probe_status =
  | Healthy
  | Idle
  | Degraded
  | Unavailable
  | Unreachable
  | Warming_up
[@@deriving enumerate]

val probe_status_to_string : probe_status -> string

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

val provider_reachable : provider -> bool option
(** What the probe found of the provider: [Some true] when it answered, [None]
    when it was not asked, [Some false] otherwise. It follows from the status,
    so a row cannot claim both. *)

val probe_of_providers
  :  source:string
  -> checked_at:string
  -> default_runtime_id:string option
  -> provider list
  -> probe
(** Counts the providers, derives the overall status and the error list, and
    writes the two fixed observation and limitation lines. There is one
    provider row per configured runtime. *)

val degraded_probe
  :  source:string
  -> checked_at:string
  -> status:probe_status
  -> error:string
  -> observation:string
  -> limitation:string
  -> probe
(** A probe with no providers, [probe_ok = false] and every count zero, for a
    probe that has not run ([Warming_up]) or raised ([Unreachable]). *)

val equal_ignoring_check_times : probe -> probe -> bool
(** Whether two probes found the same thing, the times they looked aside. *)

(** How a read stands against the probe loop. [Refresh_fresh] is a value
    younger than the cache TTL. [Refresh_recent] is a forced read inside the
    force window: the recent value is served and no probe is asked for.
    [Refresh_served_stale] is a value older than the window: the loop is
    probing, or this forced read woke it. [Refresh_warming_up] is the time
    before any probe has landed. *)
type refresh_state =
  | Refresh_fresh
  | Refresh_recent
  | Refresh_served_stale
  | Refresh_warming_up
[@@deriving enumerate]

val refresh_state_to_string : refresh_state -> string

type envelope =
  { generated_at : string
  ; refreshed_at_unix : float option
  ; cache_ttl_sec : float
  ; cache_age_sec : float option
  ; cache_hit : bool
  ; refresh_state : refresh_state
  ; probe : probe
  }

val provider_to_json : provider -> Yojson.Safe.t
val probe_to_json : probe -> Yojson.Safe.t
val to_json : envelope -> Yojson.Safe.t
(** The body [GET /api/v1/dashboard/runtime-probe] answers. *)
