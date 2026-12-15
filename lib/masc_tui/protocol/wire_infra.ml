open Masc_tui_core
open Json_decode_fields
open Wire_common

let ( let* ) = Result.bind

let infra_sandboxes_path = Sandboxes_graphql_query.get_path

let infra_sandbox_keeper_path ~keeper =
  Keeper_sandbox_graphql_query.get_path ~keeper

let infra_sandboxes_probe_path = "/api/v1/infra/sandboxes/probe"
let repositories_path = "/api/v1/repositories"
let repositories_read_path = Repositories_graphql_query.get_path
let repository_pulls_path = Repository_pulls_graphql_query.get_path

let repository_detail_path ~repo_id =
  "/api/v1/repositories/" ^ percent_encode repo_id

let repository_activity_window_hours = 24.0

let repository_activity_path ~repo_id =
  Printf.sprintf "/api/v1/ide/repository-activity?repo_id=%s&window_hours=%g"
    (percent_encode repo_id) repository_activity_window_hours

let system_logs_path ?(limit = 200) ?level () =
  let params =
    [ Printf.sprintf "limit=%d" (max 1 limit) ]
    @ match level with None -> [] | Some l -> [ "level=" ^ percent_encode l ]
  in
  "/api/v1/dashboard/logs?" ^ String.concat "&" params

let system_logs_stream_path ?since_seq () =
  match since_seq with
  | None -> "/api/v1/dashboard/logs/stream"
  | Some s -> Printf.sprintf "/api/v1/dashboard/logs/stream?since_seq=%d" s

type probe_freshness =
  | Probe_fresh of float
  | Probe_warming of float
  | Probe_stale of float
  | Probe_error of { measured_at_unix : float; detail : string }

type socket_status =
  | Socket_present of { path_basename : string option }
  | Socket_absent of { path_basename : string option }
  | Socket_non_socket of { file_kind : string option }
  | Socket_unreadable of { detail : string option }

type shim_parity =
  | Shim_matched of string
  | Shim_mismatch of { shim_identity : string; server_identity : string option }
  | Shim_undeclared
  | Shim_unavailable of string

type volume_status =
  | Volume_declared of string
  | Volume_invalid of string

type sandbox_network_mode =
  | Net_inherit
  | Net_none
  | Net_policy

type tool_failure_breakdown = {
  dependency_unavailable : int;
  runtime_failure : int;
  policy_rejection : int;
  workflow_rejection : int;
  operator_cancelled : int;
}

type tool_metrics_24h = {
  calls : int;
  failures : int;
  failure_unclassified : int;
  p50_ms : float Observed.t;
  p95_ms : float Observed.t;
  max_ms : float Observed.t;
  failure_classes : tool_failure_breakdown;
}

type microvm_guest = {
  keeper : string;
  backend : string;
  guest_name : string;
  presence : string;
  agent_socket : socket_status;
  shim_parity : shim_parity;
  network_mode : sandbox_network_mode;
  cpus : int Observed.t;
  memory_mib : int Observed.t;
  volume : volume_status;
  metrics_24h : tool_metrics_24h;
}

type ssh_reachability =
  | Ssh_probe_pending
  | Ssh_reachable of { rtt_ms : float; measured_at_unix : float }
  | Ssh_unreachable of { detail : string; measured_at_unix : float }

type ssh_account_usage = {
  unix_user : string;
  active_sessions : int Observed.t;
  max_sessions : int;
  keepers : string list;
}

type ssh_keeper_session = {
  keeper : string;
  last_dispatch : Yojson.Safe.t;
  metrics_24h : tool_metrics_24h;
}

type ssh_pool = {
  pool_name : string;
  host : string;
  port : int;
  unix_user : string;
  remote_root : string;
  private_home : bool;
  max_sessions : int;
  active_sessions : int Observed.t;
  reachability : ssh_reachability;
  accounts : ssh_account_usage list;
  keeper_sessions : ssh_keeper_session list;
  metrics_24h : tool_metrics_24h;
}

type ssh_unbound_keeper = {
  keeper : string;
  backend : string;
  binding_state : string;
  remote_endpoint : string option;
  metrics_24h : tool_metrics_24h;
}

type docker_keeper = {
  keeper : string;
  backend : string;
  network_mode : sandbox_network_mode;
  metrics_24h : tool_metrics_24h;
}

type unobserved_reason = {
  scope : string;
  reason : string;
}

type host_storage_status =
  | Storage_ok
  | Storage_warning
  | Storage_degraded
  | Storage_critical
  | Storage_error of string
  | Storage_unknown of string

type host_storage_health =
  | Disk_healthy
  | Disk_low_space
  | Disk_critical_space
  | Disk_exhausted_enospc
  | Disk_probe_unavailable
  | Disk_health_unknown of string

type host_storage_summary = {
  status : host_storage_status option;
  health : host_storage_health option;
  mounted_on : string option;
  available_bytes : int64 option;
  total_bytes : int64 option;
  used_bytes : int64 option;
  capacity_percent : float option;
  enospc_observations : int;
  probe_error : string option;
}

let host_storage_health_of_string = function
  | "healthy" -> Disk_healthy
  | "low_space" -> Disk_low_space
  | "critical_space" -> Disk_critical_space
  | "exhausted_enospc" -> Disk_exhausted_enospc
  | "probe_unavailable" -> Disk_probe_unavailable
  | other -> Disk_health_unknown other

let host_storage_status_of_string raw =
  let s = String.lowercase_ascii (String.trim raw) in
  if String.equal s "" then None
  else
    match s with
    | "ok" | "healthy" | "normal" -> Some Storage_ok
    | "warning" | "warn" | "low" -> Some Storage_warning
    | "degraded" -> Some Storage_degraded
    | "critical" | "exhausted" | "full" -> Some Storage_critical
    | "error" | "failed" -> Some (Storage_error s)
    | other -> Some (Storage_unknown other)

let json_assoc_opt key = function
  | `Assoc kvs -> List.assoc_opt key kvs
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> None

let json_nonblank_string_opt key json =
  match json_assoc_opt key json with
  | Some (`String s) ->
      let t = String.trim s in
      if String.equal t "" then None else Some t
  | Some (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null)
  | None ->
      None

let json_nonneg_int64_opt key json =
  match json_assoc_opt key json with
  | Some (`Int n) when n >= 0 -> Some (Int64.of_int n)
  | Some (`Intlit s) -> (
      match Int64.of_string_opt s with
      | Some v when Int64.compare v 0L >= 0 -> Some v
      | Some _ | None -> None)
  | Some (`Float f) when Float.is_finite f && f >= 0.0 -> Some (Int64.of_float f)
  | Some (`Int _ | `Float _ | `Assoc _ | `Bool _ | `List _ | `Null | `String _)
  | None ->
      None

let json_finite_float_opt key json =
  match json_assoc_opt key json with
  | Some (`Float f) when Float.is_finite f -> Some f
  | Some (`Int n) -> Some (float_of_int n)
  | Some (`Intlit s) -> (
      match float_of_string_opt s with
      | Some f when Float.is_finite f -> Some f
      | Some _ | None -> None)
  | Some (`Float _ | `Assoc _ | `Bool _ | `List _ | `Null | `String _) | None ->
      None

let json_nonneg_int_opt key json =
  match json_assoc_opt key json with
  | Some (`Int n) when n >= 0 -> Some n
  | Some (`Intlit s) -> (
      match int_of_string_opt s with
      | Some v when v >= 0 -> Some v
      | Some _ | None -> None)
  | Some (`Int _ | `Assoc _ | `Bool _ | `Float _ | `List _ | `Null | `String _)
  | None ->
      None

let parse_host_storage json =
  match json with
  | `Assoc _ ->
      let status =
        Option.bind (json_nonblank_string_opt "status" json)
          host_storage_status_of_string
      in
      let health =
        Option.map host_storage_health_of_string
          (json_nonblank_string_opt "health_status" json)
      in
      let enospc_opt =
        json_nonneg_int_opt "storage_space_exhaustion_observations_total" json
      in
      let fs_opt =
        match json_assoc_opt "filesystem" json with
        | Some (`Assoc _ as fs) -> Some fs
        | Some (`Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _)
        | None ->
            None
      in
      if
        Option.is_none status && Option.is_none health && Option.is_none enospc_opt
        && Option.is_none fs_opt
      then None
      else
        let mounted_on, available_bytes, total_bytes, used_bytes, cap_opt, probe_error =
          match fs_opt with
          | None -> (None, None, None, None, None, None)
          | Some fs ->
              ( json_nonblank_string_opt "mounted_on" fs,
                json_nonneg_int64_opt "available_bytes" fs,
                json_nonneg_int64_opt "total_bytes" fs,
                json_nonneg_int64_opt "used_bytes" fs,
                json_finite_float_opt "capacity_percent" fs,
                json_nonblank_string_opt "error" fs )
        in
        let capacity_percent =
          match cap_opt with
          | Some pct -> Some (Float.max 0.0 (Float.min 100.0 pct))
          | None -> (
              match (used_bytes, available_bytes, total_bytes) with
              | Some u, _, Some t when Int64.compare t 0L > 0 ->
                  Some
                    (Float.max 0.0
                       (Float.min 100.0
                          (Int64.to_float u /. Int64.to_float t *. 100.0)))
              | None, Some a, Some t when Int64.compare t 0L > 0 ->
                  let u = Int64.max 0L (Int64.sub t a) in
                  Some
                    (Float.max 0.0
                       (Float.min 100.0
                          (Int64.to_float u /. Int64.to_float t *. 100.0)))
              | (Some _ | None), (Some _ | None), (Some _ | None) -> None)
        in
        let enospc_observations =
          match enospc_opt with Some n -> n | None -> 0
        in
        Some
          {
            status;
            health;
            mounted_on;
            available_bytes;
            total_bytes;
            used_bytes;
            capacity_percent;
            enospc_observations;
            probe_error;
          }
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> None

(* The server decides whether an ENOSPC is recent, by its own clock; this
   client does not time the window again. *)
let host_storage_has_recent_enospc (hs : host_storage_summary) =
  match hs.health with
  | Some Disk_exhausted_enospc -> true
  | Some
      ( Disk_healthy | Disk_low_space | Disk_critical_space | Disk_probe_unavailable
      | Disk_health_unknown _ )
  | None ->
      false

(* The level is the server's judgement (Keeper_disk_pressure, sent as
   [status]): it warns and turns critical on the free space it measures. The
   used share only labels the gauge; a threshold of its own here would warn
   where the server says the disk is fine, as the dashboard did before. *)
let host_storage_is_critical (hs : host_storage_summary) =
  host_storage_has_recent_enospc hs
  ||
  match hs.status with
  | Some (Storage_critical | Storage_error _) -> true
  | Some (Storage_ok | Storage_warning | Storage_degraded | Storage_unknown _)
  | None ->
      false

(* A judgement this build does not know (the server's "unavailable" reads
   so), or none, is unread: it alerts, like the dashboard's 디스크 상태 미확인. *)
let host_storage_is_alert (hs : host_storage_summary) =
  host_storage_is_critical hs
  || Option.is_some hs.probe_error
  ||
  match hs.status with
  | Some
      ( Storage_warning | Storage_degraded | Storage_critical | Storage_error _
      | Storage_unknown _ )
  | None ->
      true
  | Some Storage_ok -> false

type sandboxes_snapshot = {
  probe_state : probe_freshness;
  microvm_declared : int;
  microvm_running : int;
  microvm_sockets_present : int;
  microvm_shim_mismatch : int;
  ssh_pools_count : int;
  ssh_keepers_count : int;
  ssh_unbound_keepers_count : int;
  ssh_active_sessions : int Observed.t;
  ssh_max_sessions : int;
  docker_keepers_count : int;
  microvm_guests : microvm_guest list;
  ssh_pools : ssh_pool list;
  ssh_unbound_keepers : ssh_unbound_keeper list;
  docker_keepers : docker_keeper list;
  fleet_metrics_24h : tool_metrics_24h;
  volume_gc_report : Yojson.Safe.t option;
  host_storage : Yojson.Safe.t option;
  unobserved_reasons : unobserved_reason list;
}

let host_storage_of_snapshot (snap : sandboxes_snapshot) =
  Option.bind snap.host_storage parse_host_storage

type keeper_sandbox_detail =
  | Sandbox_microvm of microvm_guest
  | Sandbox_ssh_keeper of {
      session : ssh_keeper_session;
      pool : ssh_pool option;
    }
  | Sandbox_ssh_unbound of ssh_unbound_keeper
  | Sandbox_docker of docker_keeper

type keeper_sandbox_response = {
  keeper : string;
  probe_state : probe_freshness option;
  sandbox : keeper_sandbox_detail;
}

type sandboxes_fleet_read =
  | Sandboxes_fleet_pending
  | Sandboxes_fleet_ready of sandboxes_snapshot
  | Sandboxes_fleet_unavailable of { message : string }

type keeper_sandbox_read =
  | Keeper_sandbox_found of keeper_sandbox_response
  | Keeper_sandbox_pending of { keeper : string; message : string }
  | Keeper_sandbox_not_found of { keeper : string; message : string }
  | Keeper_sandbox_invalid_name of { keeper : string; message : string }
  | Keeper_sandbox_unavailable of { message : string }

let sb_nonblank ~field s =
  let trimmed = String.trim s in
  if String.equal trimmed "" then
    Error (Printf.sprintf "sandbox.%s must not be blank" field)
  else Ok trimmed

let sb_nonblank_opt = function
  | None -> None
  | Some s ->
      let trimmed = String.trim s in
      if String.equal trimmed "" then None else Some trimmed

let sb_nonneg_int ~field n =
  if n >= 0 then Ok n
  else Error (Printf.sprintf "sandbox.%s must be non-negative: %d" field n)

let sb_finite_float ~field f =
  if Float.is_finite f then Ok f
  else Error (Printf.sprintf "sandbox.%s must be finite" field)

let sb_nonneg_float ~field f =
  if Float.is_finite f && f >= 0.0 then Ok f
  else Error (Printf.sprintf "sandbox.%s must be non-negative finite" field)

let sb_observed_float ~observed_at ~field = function
  | None -> Ok Observed.absent
  | Some f ->
      let* v = sb_finite_float ~field f in
      Ok (Observed.known ~observed_at v)

let sb_observed_int ~observed_at = function
  | None -> Observed.absent
  | Some n -> Observed.known ~observed_at n

(* The server writes every live SSH session count as [null] because nothing
   counts them yet, and lists [ssh_active_sessions_unreported] under
   [unobservedReasons]. A [null] here is a count nobody took, not an empty
   pool, so it reads as Unreported rather than Absent. *)
let sb_unobserved_session_count ~observed_at = function
  | None -> Observed.unreported
  | Some n -> Observed.known ~observed_at n

let sb_parse_optional_json ~field = function
  | None -> Ok None
  | Some raw -> (
      try
        match Yojson.Safe.from_string raw with
        | `Null -> Ok None
        | v -> Ok (Some v)
      with Yojson.Json_error msg ->
        Error (Printf.sprintf "sandbox.%s invalid JSON: %s" field msg))

module Fleet_sb = struct
  module G = Sandboxes_graphql_t

  let decode_probe_freshness (ps : G.sandbox_probe_state) =
    let* ts =
      match ps.measured_at_unix with
      | Some f -> sb_finite_float ~field:"probeState.measuredAtUnix" f
      | None -> Error "sandbox.probeState.measuredAtUnix is required"
    in
    match ps.probe_kind with
    | G.Pk_fresh -> Ok (Probe_fresh ts)
    | G.Pk_warming -> Ok (Probe_warming ts)
    | G.Pk_stale -> Ok (Probe_stale ts)
    | G.Pk_error ->
        let detail =
          match sb_nonblank_opt ps.probe_error with
          | Some d -> d
          | None -> "sandbox probe error"
        in
        Ok (Probe_error { measured_at_unix = ts; detail })

  let decode_socket = function
    | G.SandboxSocketPresent s ->
        Ok (Socket_present { path_basename = sb_nonblank_opt (Some s.present_basename) })
    | G.SandboxSocketAbsent s ->
        Ok (Socket_absent { path_basename = sb_nonblank_opt (Some s.absent_basename) })
    | G.SandboxSocketNonSocket s ->
        Ok (Socket_non_socket { file_kind = sb_nonblank_opt (Some s.file_kind) })
    | G.SandboxSocketUnreadable s ->
        let _ : bool = s.unreadable in
        Ok (Socket_unreadable { detail = None })

  let decode_shim_parity = function
    | G.SandboxShimMatched s ->
        let* id = sb_nonblank ~field:"shimParity.buildIdentity" s.build_identity in
        Ok (Shim_matched id)
    | G.SandboxShimMismatch s ->
        let* shim_identity =
          sb_nonblank ~field:"shimParity.shimIdentity" s.shim_identity
        in
        Ok
          (Shim_mismatch
             {
               shim_identity;
               server_identity = sb_nonblank_opt s.server_identity;
             })
    | G.SandboxShimUndeclared s ->
        let _ : bool = s.undeclared in
        Ok Shim_undeclared
    | G.SandboxShimUnavailable s ->
        let detail =
          match sb_nonblank_opt (Some s.shim_detail) with
          | Some d -> d
          | None -> "unavailable"
        in
        Ok (Shim_unavailable detail)

  let decode_volume = function
    | G.SandboxWorkVolumeDeclared v ->
        let* name = sb_nonblank ~field:"volume.name" v.vol_name in
        Ok (Volume_declared name)
    | G.SandboxWorkVolumeInvalid v ->
        let detail =
          match sb_nonblank_opt (Some v.vol_detail) with
          | Some d -> d
          | None -> "invalid volume"
        in
        Ok (Volume_invalid detail)

  let map_network_mode = function
    | G.Nm_inherit -> Net_inherit
    | G.Nm_none -> Net_none
    | G.Nm_policy -> Net_policy

  let map_presence = function
    | G.Gp_probe_pending -> "probe_pending"
    | G.Gp_running -> "running"
    | G.Gp_stopped -> "stopped"
    | G.Gp_present -> "present"
    | G.Gp_absent -> "absent"
    | G.Gp_unavailable -> "unavailable"

  let map_binding_state = function
    | G.Sb_unbound -> "unbound"
    | G.Sb_endpoint_unknown -> "endpoint_unknown"

  let map_process_status = function
    | G.Ps_exited -> "exited"
    | G.Ps_signaled -> "signaled"
    | G.Ps_stopped -> "stopped"

  let map_dispatch_failure = function
    | G.Df_local_timeout -> "local_timeout"
    | G.Df_remote_timeout -> "remote_timeout"
    | G.Df_transport_failed -> "transport_failed"
    | G.Df_shim_refused -> "shim_refused"
    | G.Df_trailer_disagreement -> "trailer_disagreement"

  let decode_dispatch_record = function
    | None -> Ok `Null
    | Some (G.SandboxPayloadFinished r) ->
        let* at_unix = sb_finite_float ~field:"lastDispatch.atUnix" r.pf_at_unix in
        Ok
          (`Assoc
             ([
                ("kind", `String "payload_finished");
                ("at_unix", `Float at_unix);
                ("process_status", `String (map_process_status r.process_status));
              ]
             @
             match r.code with
             | None -> []
             | Some c -> [ ("code", `Int c) ]))
    | Some (G.SandboxDispatchFailed r) ->
        let* at_unix = sb_finite_float ~field:"lastDispatch.atUnix" r.df_at_unix in
        Ok
          (`Assoc
             [
               ("kind", `String "dispatch_failed");
               ("at_unix", `Float at_unix);
               ("failure", `String (map_dispatch_failure r.failure));
               ("detail", `String r.df_detail);
             ])

  let decode_failure_classes (fc : G.sandbox_tool_failure_classes) =
    let* dependency_unavailable =
      sb_nonneg_int ~field:"failureClasses.dependencyUnavailable"
        fc.dependency_unavailable
    in
    let* runtime_failure =
      sb_nonneg_int ~field:"failureClasses.runtimeFailure" fc.runtime_failure
    in
    let* policy_rejection =
      sb_nonneg_int ~field:"failureClasses.policyRejection" fc.policy_rejection
    in
    let* workflow_rejection =
      sb_nonneg_int ~field:"failureClasses.workflowRejection"
        fc.workflow_rejection
    in
    let* operator_cancelled =
      sb_nonneg_int ~field:"failureClasses.operatorCancelled"
        fc.operator_cancelled
    in
    Ok
      {
        dependency_unavailable;
        runtime_failure;
        policy_rejection;
        workflow_rejection;
        operator_cancelled;
      }

  let decode_metrics ~observed_at (tm : G.sandbox_tool_metrics_24h) =
    let* calls = sb_nonneg_int ~field:"toolMetrics24h.calls" tm.calls in
    let* failures = sb_nonneg_int ~field:"toolMetrics24h.failures" tm.failures in
    let* failure_unclassified =
      sb_nonneg_int ~field:"toolMetrics24h.failureUnclassified"
        tm.failure_unclassified
    in
    let* p50_ms =
      sb_observed_float ~observed_at ~field:"toolMetrics24h.p50Ms" tm.p50_ms
    in
    let* p95_ms =
      sb_observed_float ~observed_at ~field:"toolMetrics24h.p95Ms" tm.p95_ms
    in
    let* max_ms =
      sb_observed_float ~observed_at ~field:"toolMetrics24h.maxMs" tm.max_ms
    in
    let* failure_classes = decode_failure_classes tm.failure_classes in
    Ok
      {
        calls;
        failures;
        failure_unclassified;
        p50_ms;
        p95_ms;
        max_ms;
        failure_classes;
      }

  let decode_microvm_guest ~observed_at (g : G.sandbox_microvm_guest) =
    let* keeper = sb_nonblank ~field:"microvmGuests[].keeper" g.mg_keeper in
    let* backend = sb_nonblank ~field:"microvmGuests[].backend" g.mg_backend in
    let* guest_name =
      sb_nonblank ~field:"microvmGuests[].guestName" g.guest_name
    in
    let* agent_socket = decode_socket g.agent_socket in
    let* shim_parity = decode_shim_parity g.shim_parity in
    let* volume = decode_volume g.volume in
    let* metrics_24h = decode_metrics ~observed_at g.mg_metrics in
    Ok
      {
        keeper;
        backend;
        guest_name;
        presence = map_presence g.presence;
        agent_socket;
        shim_parity;
        network_mode = map_network_mode g.mg_network_mode;
        cpus = sb_observed_int ~observed_at g.guest_size.cpus;
        memory_mib = sb_observed_int ~observed_at g.guest_size.memory_mib;
        volume;
        metrics_24h;
      }

  let decode_ssh_reachability = function
    | G.SandboxSshProbePending p ->
        let _ : bool = p.ssh_pending in
        Ok Ssh_probe_pending
    | G.SandboxSshReachable r ->
        let* rtt_ms = sb_nonneg_float ~field:"reachability.rttMs" r.rtt_ms in
        let* measured_at_unix =
          sb_finite_float ~field:"reachability.measuredAtUnix"
            r.reach_measured_at_unix
        in
        Ok (Ssh_reachable { rtt_ms; measured_at_unix })
    | G.SandboxSshUnreachable u ->
        let* measured_at_unix =
          sb_finite_float ~field:"reachability.measuredAtUnix"
            u.unreach_measured_at_unix
        in
        Ok (Ssh_unreachable { detail = u.unreach_detail; measured_at_unix })

  let decode_ssh_account ~observed_at (a : G.sandbox_ssh_account) =
    let* unix_user = sb_nonblank ~field:"accounts[].unixUser" a.acct_unix_user in
    let* max_sessions =
      sb_nonneg_int ~field:"accounts[].maxSessions" a.acct_max_sessions
    in
    Ok
      {
        unix_user;
        active_sessions =
          sb_unobserved_session_count ~observed_at a.acct_active_sessions;
        max_sessions;
        keepers = a.acct_keepers;
      }

  let decode_ssh_keeper_session ~observed_at (s : G.sandbox_ssh_keeper_session) =
    let* keeper = sb_nonblank ~field:"keeperSessions[].keeper" s.ks_keeper in
    let* last_dispatch = decode_dispatch_record s.ks_last_dispatch in
    let* metrics_24h = decode_metrics ~observed_at s.ks_metrics in
    Ok { keeper; last_dispatch; metrics_24h }

  let decode_ssh_pool ~observed_at (p : G.sandbox_ssh_pool) =
    let* pool_name = sb_nonblank ~field:"sshPools[].poolName" p.pool_name in
    let* host = sb_nonblank ~field:"sshPools[].host" p.host in
    let* () =
      if p.port < 1 || p.port > 65535 then
        Error (Printf.sprintf "invalid ssh pool port %d" p.port)
      else Ok ()
    in
    let* unix_user = sb_nonblank ~field:"sshPools[].unixUser" p.pool_unix_user in
    let* max_sessions =
      sb_nonneg_int ~field:"sshPools[].maxSessions" p.pool_max_sessions
    in
    let* reachability = decode_ssh_reachability p.reachability in
    let* accounts =
      decode_list "accounts" (decode_ssh_account ~observed_at) p.accounts
    in
    let* keeper_sessions =
      decode_list "keeperSessions"
        (decode_ssh_keeper_session ~observed_at)
        p.keeper_sessions
    in
    let* metrics_24h = decode_metrics ~observed_at p.pool_metrics in
    Ok
      {
        pool_name;
        host;
        port = p.port;
        unix_user;
        remote_root = p.remote_root;
        private_home = p.private_home;
        max_sessions;
        active_sessions =
          sb_unobserved_session_count ~observed_at p.pool_active_sessions;
        reachability;
        accounts;
        keeper_sessions;
        metrics_24h;
      }

  let decode_ssh_unbound_keeper ~observed_at (u : G.sandbox_ssh_unbound_keeper) =
    let* keeper = sb_nonblank ~field:"sshUnboundKeepers[].keeper" u.ub_keeper in
    let* backend =
      sb_nonblank ~field:"sshUnboundKeepers[].backend" u.ub_backend
    in
    let* metrics_24h = decode_metrics ~observed_at u.ub_metrics in
    Ok
      {
        keeper;
        backend;
        binding_state = map_binding_state u.binding_state;
        remote_endpoint = sb_nonblank_opt u.remote_endpoint;
        metrics_24h;
      }

  let decode_docker_keeper ~observed_at (d : G.sandbox_docker_keeper) =
    let* keeper = sb_nonblank ~field:"dockerKeepers[].keeper" d.dk_keeper in
    let* backend = sb_nonblank ~field:"dockerKeepers[].backend" d.dk_backend in
    let* metrics_24h = decode_metrics ~observed_at d.dk_metrics in
    Ok
      {
        keeper;
        backend;
        network_mode = map_network_mode d.dk_network_mode;
        metrics_24h;
      }

  let decode_unobserved_reason (u : G.sandbox_unobserved_reason) =
    let* scope = sb_nonblank ~field:"unobservedReasons[].scope" u.scope in
    let* reason = sb_nonblank ~field:"unobservedReasons[].reason" u.ur_reason in
    Ok { scope; reason }
end

module Keeper_sb = struct
  module G = Keeper_sandbox_graphql_t

  let decode_probe_freshness (ps : G.sandbox_probe_state) =
    let* ts =
      match ps.measured_at_unix with
      | Some f -> sb_finite_float ~field:"probeState.measuredAtUnix" f
      | None -> Error "sandbox.probeState.measuredAtUnix is required"
    in
    match ps.probe_kind with
    | G.Pk_fresh -> Ok (Probe_fresh ts)
    | G.Pk_warming -> Ok (Probe_warming ts)
    | G.Pk_stale -> Ok (Probe_stale ts)
    | G.Pk_error ->
        let detail =
          match sb_nonblank_opt ps.probe_error with
          | Some d -> d
          | None -> "sandbox probe error"
        in
        Ok (Probe_error { measured_at_unix = ts; detail })

  let decode_socket = function
    | G.SandboxSocketPresent s ->
        Ok (Socket_present { path_basename = sb_nonblank_opt (Some s.present_basename) })
    | G.SandboxSocketAbsent s ->
        Ok (Socket_absent { path_basename = sb_nonblank_opt (Some s.absent_basename) })
    | G.SandboxSocketNonSocket s ->
        Ok (Socket_non_socket { file_kind = sb_nonblank_opt (Some s.file_kind) })
    | G.SandboxSocketUnreadable s ->
        let _ : bool = s.unreadable in
        Ok (Socket_unreadable { detail = None })

  let decode_shim_parity = function
    | G.SandboxShimMatched s ->
        let* id = sb_nonblank ~field:"shimParity.buildIdentity" s.build_identity in
        Ok (Shim_matched id)
    | G.SandboxShimMismatch s ->
        let* shim_identity =
          sb_nonblank ~field:"shimParity.shimIdentity" s.shim_identity
        in
        Ok
          (Shim_mismatch
             {
               shim_identity;
               server_identity = sb_nonblank_opt s.server_identity;
             })
    | G.SandboxShimUndeclared s ->
        let _ : bool = s.undeclared in
        Ok Shim_undeclared
    | G.SandboxShimUnavailable s ->
        let detail =
          match sb_nonblank_opt (Some s.shim_detail) with
          | Some d -> d
          | None -> "unavailable"
        in
        Ok (Shim_unavailable detail)

  let decode_volume = function
    | G.SandboxWorkVolumeDeclared v ->
        let* name = sb_nonblank ~field:"volume.name" v.vol_name in
        Ok (Volume_declared name)
    | G.SandboxWorkVolumeInvalid v ->
        let detail =
          match sb_nonblank_opt (Some v.vol_detail) with
          | Some d -> d
          | None -> "invalid volume"
        in
        Ok (Volume_invalid detail)

  let map_network_mode = function
    | G.Nm_inherit -> Net_inherit
    | G.Nm_none -> Net_none
    | G.Nm_policy -> Net_policy

  let map_presence = function
    | G.Gp_probe_pending -> "probe_pending"
    | G.Gp_running -> "running"
    | G.Gp_stopped -> "stopped"
    | G.Gp_present -> "present"
    | G.Gp_absent -> "absent"
    | G.Gp_unavailable -> "unavailable"

  let map_binding_state = function
    | G.Sb_unbound -> "unbound"
    | G.Sb_endpoint_unknown -> "endpoint_unknown"

  let map_process_status = function
    | G.Ps_exited -> "exited"
    | G.Ps_signaled -> "signaled"
    | G.Ps_stopped -> "stopped"

  let map_dispatch_failure = function
    | G.Df_local_timeout -> "local_timeout"
    | G.Df_remote_timeout -> "remote_timeout"
    | G.Df_transport_failed -> "transport_failed"
    | G.Df_shim_refused -> "shim_refused"
    | G.Df_trailer_disagreement -> "trailer_disagreement"

  let decode_dispatch_record = function
    | None -> Ok `Null
    | Some (G.SandboxPayloadFinished r) ->
        let* at_unix = sb_finite_float ~field:"lastDispatch.atUnix" r.pf_at_unix in
        Ok
          (`Assoc
             ([
                ("kind", `String "payload_finished");
                ("at_unix", `Float at_unix);
                ("process_status", `String (map_process_status r.process_status));
              ]
             @
             match r.code with
             | None -> []
             | Some c -> [ ("code", `Int c) ]))
    | Some (G.SandboxDispatchFailed r) ->
        let* at_unix = sb_finite_float ~field:"lastDispatch.atUnix" r.df_at_unix in
        Ok
          (`Assoc
             [
               ("kind", `String "dispatch_failed");
               ("at_unix", `Float at_unix);
               ("failure", `String (map_dispatch_failure r.failure));
               ("detail", `String r.df_detail);
             ])

  let decode_failure_classes (fc : G.sandbox_tool_failure_classes) =
    let* dependency_unavailable =
      sb_nonneg_int ~field:"failureClasses.dependencyUnavailable"
        fc.dependency_unavailable
    in
    let* runtime_failure =
      sb_nonneg_int ~field:"failureClasses.runtimeFailure" fc.runtime_failure
    in
    let* policy_rejection =
      sb_nonneg_int ~field:"failureClasses.policyRejection" fc.policy_rejection
    in
    let* workflow_rejection =
      sb_nonneg_int ~field:"failureClasses.workflowRejection"
        fc.workflow_rejection
    in
    let* operator_cancelled =
      sb_nonneg_int ~field:"failureClasses.operatorCancelled"
        fc.operator_cancelled
    in
    Ok
      {
        dependency_unavailable;
        runtime_failure;
        policy_rejection;
        workflow_rejection;
        operator_cancelled;
      }

  let decode_metrics ~observed_at (tm : G.sandbox_tool_metrics_24h) =
    let* calls = sb_nonneg_int ~field:"toolMetrics24h.calls" tm.calls in
    let* failures = sb_nonneg_int ~field:"toolMetrics24h.failures" tm.failures in
    let* failure_unclassified =
      sb_nonneg_int ~field:"toolMetrics24h.failureUnclassified"
        tm.failure_unclassified
    in
    let* p50_ms =
      sb_observed_float ~observed_at ~field:"toolMetrics24h.p50Ms" tm.p50_ms
    in
    let* p95_ms =
      sb_observed_float ~observed_at ~field:"toolMetrics24h.p95Ms" tm.p95_ms
    in
    let* max_ms =
      sb_observed_float ~observed_at ~field:"toolMetrics24h.maxMs" tm.max_ms
    in
    let* failure_classes = decode_failure_classes tm.failure_classes in
    Ok
      {
        calls;
        failures;
        failure_unclassified;
        p50_ms;
        p95_ms;
        max_ms;
        failure_classes;
      }

  let decode_microvm_guest ~observed_at (g : G.sandbox_microvm_guest) =
    let* keeper = sb_nonblank ~field:"sandbox.keeper" g.mg_keeper in
    let* backend = sb_nonblank ~field:"sandbox.backend" g.mg_backend in
    let* guest_name = sb_nonblank ~field:"sandbox.guestName" g.guest_name in
    let* agent_socket = decode_socket g.agent_socket in
    let* shim_parity = decode_shim_parity g.shim_parity in
    let* volume = decode_volume g.volume in
    let* metrics_24h = decode_metrics ~observed_at g.mg_metrics in
    Ok
      {
        keeper;
        backend;
        guest_name;
        presence = map_presence g.presence;
        agent_socket;
        shim_parity;
        network_mode = map_network_mode g.mg_network_mode;
        cpus = sb_observed_int ~observed_at g.guest_size.cpus;
        memory_mib = sb_observed_int ~observed_at g.guest_size.memory_mib;
        volume;
        metrics_24h;
      }

  let decode_ssh_reachability = function
    | G.SandboxSshProbePending p ->
        let _ : bool = p.ssh_pending in
        Ok Ssh_probe_pending
    | G.SandboxSshReachable r ->
        let* rtt_ms = sb_nonneg_float ~field:"reachability.rttMs" r.rtt_ms in
        let* measured_at_unix =
          sb_finite_float ~field:"reachability.measuredAtUnix"
            r.reach_measured_at_unix
        in
        Ok (Ssh_reachable { rtt_ms; measured_at_unix })
    | G.SandboxSshUnreachable u ->
        let* measured_at_unix =
          sb_finite_float ~field:"reachability.measuredAtUnix"
            u.unreach_measured_at_unix
        in
        Ok (Ssh_unreachable { detail = u.unreach_detail; measured_at_unix })

  let decode_ssh_account ~observed_at (a : G.sandbox_ssh_account) =
    let* unix_user = sb_nonblank ~field:"accounts[].unixUser" a.acct_unix_user in
    let* max_sessions =
      sb_nonneg_int ~field:"accounts[].maxSessions" a.acct_max_sessions
    in
    Ok
      {
        unix_user;
        active_sessions =
          sb_unobserved_session_count ~observed_at a.acct_active_sessions;
        max_sessions;
        keepers = a.acct_keepers;
      }

  let decode_ssh_keeper_session ~observed_at (s : G.sandbox_ssh_keeper_session) =
    let* keeper = sb_nonblank ~field:"session.keeper" s.ks_keeper in
    let* last_dispatch = decode_dispatch_record s.ks_last_dispatch in
    let* metrics_24h = decode_metrics ~observed_at s.ks_metrics in
    Ok { keeper; last_dispatch; metrics_24h }

  let decode_ssh_pool ~observed_at (p : G.sandbox_ssh_pool) =
    let* pool_name = sb_nonblank ~field:"pool.poolName" p.pool_name in
    let* host = sb_nonblank ~field:"pool.host" p.host in
    let* () =
      if p.port < 1 || p.port > 65535 then
        Error (Printf.sprintf "invalid ssh pool port %d" p.port)
      else Ok ()
    in
    let* unix_user = sb_nonblank ~field:"pool.unixUser" p.pool_unix_user in
    let* max_sessions =
      sb_nonneg_int ~field:"pool.maxSessions" p.pool_max_sessions
    in
    let* reachability = decode_ssh_reachability p.reachability in
    let* accounts =
      decode_list "accounts" (decode_ssh_account ~observed_at) p.accounts
    in
    let* keeper_sessions =
      decode_list "keeperSessions"
        (decode_ssh_keeper_session ~observed_at)
        p.keeper_sessions
    in
    let* metrics_24h = decode_metrics ~observed_at p.pool_metrics in
    Ok
      {
        pool_name;
        host;
        port = p.port;
        unix_user;
        remote_root = p.remote_root;
        private_home = p.private_home;
        max_sessions;
        active_sessions =
          sb_unobserved_session_count ~observed_at p.pool_active_sessions;
        reachability;
        accounts;
        keeper_sessions;
        metrics_24h;
      }

  let decode_ssh_unbound_keeper ~observed_at (u : G.sandbox_ssh_unbound_keeper) =
    let* keeper = sb_nonblank ~field:"sandbox.keeper" u.ub_keeper in
    let* backend = sb_nonblank ~field:"sandbox.backend" u.ub_backend in
    let* metrics_24h = decode_metrics ~observed_at u.ub_metrics in
    Ok
      {
        keeper;
        backend;
        binding_state = map_binding_state u.binding_state;
        remote_endpoint = sb_nonblank_opt u.remote_endpoint;
        metrics_24h;
      }

  let decode_docker_keeper ~observed_at (d : G.sandbox_docker_keeper) =
    let* keeper = sb_nonblank ~field:"sandbox.keeper" d.dk_keeper in
    let* backend = sb_nonblank ~field:"sandbox.backend" d.dk_backend in
    let* metrics_24h = decode_metrics ~observed_at d.dk_metrics in
    Ok
      {
        keeper;
        backend;
        network_mode = map_network_mode d.dk_network_mode;
        metrics_24h;
      }
end

let decode_sandboxes_fleet_read ~observed_at json =
  let* normalized = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Sandboxes_graphql_t.query_root) =
    try
      Ok
        (Sandboxes_graphql_j.read_query_root
           (Yojson.Safe.init_lexer ())
           (Lexing.from_string (Yojson.Safe.to_string normalized)))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("sandboxes GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("sandboxes GraphQL JSON error: " ^ msg)
  in
  match root.Sandboxes_graphql_t.sandboxes with
  | Sandboxes_graphql_t.SandboxFleetPending p ->
      let _ : bool = p.fleet_pending in
      Ok Sandboxes_fleet_pending
  | Sandboxes_graphql_t.SandboxFleetUnavailable u ->
      let message =
        match sb_nonblank_opt (Some u.fleet_unavail_message) with
        | Some m -> m
        | None -> "sandboxes unavailable"
      in
      Ok (Sandboxes_fleet_unavailable { message })
  | Sandboxes_graphql_t.SandboxFleetSnapshot snap ->
      let* probe_state = Fleet_sb.decode_probe_freshness snap.fleet_probe_state in
      let sum = snap.summary in
      let* microvm_declared =
        sb_nonneg_int ~field:"summary.microvmDeclared" sum.microvm_declared
      in
      let* microvm_running =
        sb_nonneg_int ~field:"summary.microvmRunning" sum.microvm_running
      in
      let* microvm_sockets_present =
        sb_nonneg_int ~field:"summary.microvmSocketsPresent"
          sum.microvm_sockets_present
      in
      let* microvm_shim_mismatch =
        sb_nonneg_int ~field:"summary.microvmShimMismatch"
          sum.microvm_shim_mismatch
      in
      let* ssh_pools_count =
        sb_nonneg_int ~field:"summary.sshPools" sum.sum_ssh_pools
      in
      let* ssh_keepers_count =
        sb_nonneg_int ~field:"summary.sshKeepers" sum.sum_ssh_keepers
      in
      let* ssh_unbound_keepers_count =
        sb_nonneg_int ~field:"summary.sshUnboundKeepers"
          sum.sum_ssh_unbound_keepers
      in
      let* ssh_max_sessions =
        sb_nonneg_int ~field:"summary.sshMaxSessions" sum.sum_ssh_max_sessions
      in
      let* docker_keepers_count =
        sb_nonneg_int ~field:"summary.dockerKeepers" sum.sum_docker_keepers
      in
      let* microvm_guests =
        decode_list "microvmGuests"
          (Fleet_sb.decode_microvm_guest ~observed_at)
          snap.microvm_guests
      in
      let* ssh_pools =
        decode_list "sshPools"
          (Fleet_sb.decode_ssh_pool ~observed_at)
          snap.ssh_pools
      in
      let* ssh_unbound_keepers =
        decode_list "sshUnboundKeepers"
          (Fleet_sb.decode_ssh_unbound_keeper ~observed_at)
          snap.ssh_unbound_keepers
      in
      let* docker_keepers =
        decode_list "dockerKeepers"
          (Fleet_sb.decode_docker_keeper ~observed_at)
          snap.docker_keepers
      in
      let* fleet_metrics_24h =
        Fleet_sb.decode_metrics ~observed_at snap.fleet_metrics
      in
      let* volume_gc_report =
        sb_parse_optional_json ~field:"volumeGcReportJson"
          snap.volume_gc_report_json
      in
      let* host_storage =
        sb_parse_optional_json ~field:"hostStorageJson" snap.host_storage_json
      in
      let* unobserved_reasons =
        decode_list "unobservedReasons" Fleet_sb.decode_unobserved_reason
          snap.unobserved_reasons
      in
      Ok
        (Sandboxes_fleet_ready
           {
             probe_state;
             microvm_declared;
             microvm_running;
             microvm_sockets_present;
             microvm_shim_mismatch;
             ssh_pools_count;
             ssh_keepers_count;
             ssh_unbound_keepers_count;
             ssh_active_sessions =
               sb_unobserved_session_count ~observed_at
                 sum.sum_ssh_active_sessions;
             ssh_max_sessions;
             docker_keepers_count;
             microvm_guests;
             ssh_pools;
             ssh_unbound_keepers;
             docker_keepers;
             fleet_metrics_24h;
             volume_gc_report;
             host_storage;
             unobserved_reasons;
           })

let decode_sandboxes_read ~observed_at json =
  match decode_sandboxes_fleet_read ~observed_at json with
  | Error _ as err -> err
  | Ok Sandboxes_fleet_pending -> Ok None
  | Ok (Sandboxes_fleet_ready snap) -> Ok (Some snap)
  | Ok (Sandboxes_fleet_unavailable { message }) ->
      Error ("sandboxes unavailable: " ^ message)

let decode_sandboxes_snapshot ~observed_at json =
  match decode_sandboxes_fleet_read ~observed_at json with
  | Error _ as err -> err
  | Ok (Sandboxes_fleet_ready snap) -> Ok snap
  | Ok Sandboxes_fleet_pending -> Error "sandboxes snapshot pending"
  | Ok (Sandboxes_fleet_unavailable { message }) ->
      Error ("sandboxes unavailable: " ^ message)

let decode_keeper_sandbox_read ~observed_at json =
  let* normalized = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Keeper_sandbox_graphql_t.query_root) =
    try
      Ok
        (Keeper_sandbox_graphql_j.read_query_root
           (Yojson.Safe.init_lexer ())
           (Lexing.from_string (Yojson.Safe.to_string normalized)))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("keeperSandbox GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("keeperSandbox GraphQL JSON error: " ^ msg)
  in
  match root.Keeper_sandbox_graphql_t.keeper_sandbox with
  | Keeper_sandbox_graphql_t.KeeperSandboxPending p ->
      Ok
        (Keeper_sandbox_pending
           { keeper = p.pend_keeper; message = p.pend_message })
  | Keeper_sandbox_graphql_t.KeeperSandboxNotFound n ->
      Ok
        (Keeper_sandbox_not_found
           { keeper = n.nf_keeper; message = n.nf_message })
  | Keeper_sandbox_graphql_t.KeeperSandboxInvalidName i ->
      Ok
        (Keeper_sandbox_invalid_name
           { keeper = i.inv_keeper; message = i.inv_message })
  | Keeper_sandbox_graphql_t.KeeperSandboxUnavailable u ->
      let message =
        match sb_nonblank_opt (Some u.ks_unavail_message) with
        | Some m -> m
        | None -> "keeper sandbox unavailable"
      in
      Ok (Keeper_sandbox_unavailable { message })
  | Keeper_sandbox_graphql_t.KeeperSandboxFound f ->
      let* keeper = sb_nonblank ~field:"keeperSandbox.keeper" f.found_keeper in
      let* probe_state =
        match f.found_probe_state with
        | None -> Ok None
        | Some ps ->
            let* decoded = Keeper_sb.decode_probe_freshness ps in
            Ok (Some decoded)
      in
      let* sandbox =
        match f.sandbox with
        | Keeper_sandbox_graphql_t.SandboxMicrovmGuest g ->
            let* decoded = Keeper_sb.decode_microvm_guest ~observed_at g in
            Ok (Sandbox_microvm decoded)
        | Keeper_sandbox_graphql_t.SandboxSshBoundKeeper b ->
            let* _ = sb_nonblank ~field:"sandbox.keeper" b.sbk_keeper in
            let* _ = sb_nonblank ~field:"sandbox.backend" b.sbk_backend in
            let* pool = Keeper_sb.decode_ssh_pool ~observed_at b.pool in
            let* session =
              Keeper_sb.decode_ssh_keeper_session ~observed_at b.session
            in
            Ok (Sandbox_ssh_keeper { session; pool = Some pool })
        | Keeper_sandbox_graphql_t.SandboxSshUnboundKeeper u ->
            let* decoded = Keeper_sb.decode_ssh_unbound_keeper ~observed_at u in
            Ok (Sandbox_ssh_unbound decoded)
        | Keeper_sandbox_graphql_t.SandboxDockerKeeper d ->
            let* decoded = Keeper_sb.decode_docker_keeper ~observed_at d in
            Ok (Sandbox_docker decoded)
      in
      Ok (Keeper_sandbox_found { keeper; probe_state; sandbox })

let decode_keeper_sandbox ~observed_at json =
  match decode_keeper_sandbox_read ~observed_at json with
  | Error _ as err -> err
  | Ok (Keeper_sandbox_found resp) -> Ok resp
  | Ok (Keeper_sandbox_pending { message; _ }) ->
      Error ("keeper sandbox pending: " ^ message)
  | Ok (Keeper_sandbox_not_found { message; _ }) ->
      Error ("keeper sandbox not found: " ^ message)
  | Ok (Keeper_sandbox_invalid_name { message; _ }) ->
      Error ("invalid keeper name: " ^ message)
  | Ok (Keeper_sandbox_unavailable { message }) ->
      Error ("keeper sandbox unavailable: " ^ message)

let encode_sandbox_probe_request = function
  | `All -> `Assoc [ ("scope", `String "all") ]
  | `Keeper name ->
      `Assoc [ ("scope", `Assoc [ ("keeper", `String name) ]) ]
  | `Ssh_pool pool ->
      `Assoc [ ("scope", `Assoc [ ("ssh_pool", `String pool) ]) ]

type repo_status =
  | Repo_active
  | Repo_paused
  | Repo_cloning
  | Repo_error of string

type repository = {
  id : string;
  name : string;
  codebase : string option;
  url : string;
  resolved_local_path : string;
  default_branch : string;
  status : repo_status;
  keepers : string list;
  auto_sync : bool;
}

type line_range = {
  start_line : int;
  end_line : int;
}

type edit_occurrence = {
  old_range : line_range;
  new_range : line_range option;
}

type line_evidence =
  | Edit_ranges of edit_occurrence list
  | Edit_ranges_omitted
  | Write_range of line_range option

type change_kind =
  | Change_edit of {
      before : string;
      after : string;
      replace_all : bool;
    }
  | Change_write of { content : string }
  | Change_insert of {
      line : int;
      text : string;
    }
  | Change_from_host
  | Change_materialize of { sha256 : string }

type file_change = {
  path : string;
  keeper : string;
  change : change_kind;
  line_evidence : line_evidence option;
  succeeded : bool;
}

type repository_activity = {
  window_hours : float;
  changes : file_change list;
  incomplete : int;
  unattributed : int;
}

type line_counts = {
  added : int option;
  removed : int option;
}

(* [ERROR] is the word for [Repo_manager_types.Error], and its reason arrives in
   [errorMessage]. An [ERROR] without its cause is not a status this can
   complete. *)
let decode_repository (row : Repositories_graphql_t.repository) =
  let require field value =
    let trimmed = String.trim value in
    if String.equal trimmed "" then Error (field ^ " must not be blank")
    else Ok trimmed
  in
  let nonblank = function
    | None -> None
    | Some value ->
        let trimmed = String.trim value in
        if String.equal trimmed "" then None else Some trimmed
  in
  let* id = require "id" row.id in
  let* name = require "name" row.name in
  let* url = require "url" row.url in
  (* The server resolves the stored [local_path], which is often relative to its
     base path, and sends the absolute result. *)
  let* resolved_local_path =
    require "resolvedLocalPath" row.resolved_local_path
  in
  let* default_branch = require "defaultBranch" row.default_branch in
  let* status =
    match row.status with
    | Repositories_graphql_t.ACTIVE -> Ok Repo_active
    | Repositories_graphql_t.PAUSED -> Ok Repo_paused
    | Repositories_graphql_t.CLONING -> Ok Repo_cloning
    | Repositories_graphql_t.ERROR -> (
        match nonblank row.error_message with
        | Some message -> Ok (Repo_error message)
        | None -> Error "status ERROR carries no errorMessage")
  in
  Ok
    {
      id;
      name;
      codebase = nonblank row.codebase;
      url;
      resolved_local_path;
      default_branch;
      status;
      keepers = row.keepers;
      auto_sync = row.auto_sync;
    }

let decode_repositories json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Repositories_graphql_t.query_root) =
    try
      Ok
        (Repositories_graphql_j.query_root_of_string
           (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("repositories GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("repositories GraphQL JSON error: " ^ msg)
  in
  decode_list "repositories" decode_repository
    root.Repositories_graphql_t.repositories

(* Each change row is one logged file-writing tool call, as
   [Keeper_tool_call_file_change.to_json] writes it. *)

let decode_line_range json =
  let* start_line = required_int_field json "start_line" in
  let* end_line = required_int_field json "end_line" in
  if start_line < 1 then Error "line range start_line must be at least 1"
  else if end_line < start_line then
    Error "line range end_line must not precede start_line"
  else Ok { start_line; end_line }

let decode_nullable_line_range json key =
  let* value = required_member json key in
  match value with
  | `Null -> Ok None
  | `Assoc _ as range ->
      let* decoded = decode_line_range range in
      Ok (Some decoded)
  | bad -> field_type_error key "a line range or null" bad

let decode_edit_occurrence json =
  let* old_obj = required_object_field json "old_range" in
  let* old_range = decode_line_range old_obj in
  let* new_range = decode_nullable_line_range json "new_range" in
  Ok { old_range; new_range }

(* [null] on rows logged before the producer recorded line evidence.
   [occurrences] is [null] only above the producer's range limit, and is
   otherwise one entry per occurrence. *)
let decode_line_evidence json =
  let* evidence = required_member json "line_evidence" in
  match evidence with
  | `Null -> Ok None
  | `Assoc _ as ev -> (
      let* kind = required_nonblank_string ev "kind" in
      match kind with
      | "edit" -> (
          let* occurrence_count = required_int_field ev "occurrence_count" in
          let* occurrences = required_member ev "occurrences" in
          match occurrences with
          | `Null -> Ok (Some Edit_ranges_omitted)
          | `List items ->
              let* ranges =
                decode_list "occurrences" decode_edit_occurrence items
              in
              if Int.equal (List.length ranges) occurrence_count then
                Ok (Some (Edit_ranges ranges))
              else
                Error
                  (Printf.sprintf
                     "line_evidence occurrence_count %d names %d occurrences"
                     occurrence_count (List.length ranges))
          | bad -> field_type_error "occurrences" "a list or null" bad)
      | "write" ->
          let* new_range = decode_nullable_line_range ev "new_range" in
          Ok (Some (Write_range new_range))
      | other -> Error (Printf.sprintf "unknown line_evidence kind %S" other))
  | bad -> field_type_error "line_evidence" "an object or null" bad

let decode_change_kind json =
  let* change = required_object_field json "change" in
  let* kind = required_nonblank_string change "kind" in
  match kind with
  | "edit" ->
      let* before = required_string_field change "before" in
      let* after = required_string_field change "after" in
      let* replace_all = required_bool_field change "replace_all" in
      Ok (Change_edit { before; after; replace_all })
  | "write" ->
      let* content = required_string_field change "content" in
      Ok (Change_write { content })
  | "insert" ->
      let* line = required_int_field change "line" in
      let* text = required_string_field change "text" in
      Ok (Change_insert { line; text })
  | "from_host" -> Ok Change_from_host
  | "materialize" ->
      let* sha256 = required_nonblank_string change "sha256" in
      Ok (Change_materialize { sha256 })
  | other -> Error (Printf.sprintf "unknown file change kind %S" other)

(* The server keeps only rows whose location is [repo] with the asked id
   ([Server_ide_http.repository_activity_json]). The location is read as the
   closed set the projection writes; a bundle or absolute target, or another
   repository, means the answer is not for this repository. *)
let decode_repo_change_path ~repo_id json =
  let* location = required_object_field json "location" in
  let* kind = required_nonblank_string location "kind" in
  match kind with
  | "repo" ->
      let* row_repo_id = required_nonblank_string location "repo_id" in
      let* path = required_string_field location "path" in
      if String.equal row_repo_id repo_id then Ok path
      else
        Error
          (Printf.sprintf "a change in repository %S answered for %S"
             row_repo_id repo_id)
  | "bundle" | "absolute" | "endpoint" ->
      Error
        (Printf.sprintf "repository activity for %S carries a %s location"
           repo_id kind)
  | other -> Error (Printf.sprintf "unknown change location kind %S" other)

let decode_repo_file_change ~repo_id json =
  let* path = decode_repo_change_path ~repo_id json in
  let* keeper = required_nonblank_string json "keeper" in
  let* change = decode_change_kind json in
  let* line_evidence = decode_line_evidence json in
  let* succeeded = required_bool_field json "succeeded" in
  Ok { path; keeper; change; line_evidence; succeeded }

let refused_repository_activity json =
  let* error = optional_nonblank_string json "error" in
  match error with
  | Some reason -> Error ("repository activity refused: " ^ reason)
  | None -> Error "repository activity answered ok=false without an error"

(* [Server_ide_http.json_ok] wraps the answer as [{ok; data}]. *)
let decode_repository_activity ~repo_id json =
  let* ok = required_bool_field json "ok" in
  if not ok then refused_repository_activity json
  else
    let* data = required_object_field json "data" in
    let* answered_repo_id = required_nonblank_string data "repo_id" in
    if not (String.equal answered_repo_id repo_id) then
      Error
        (Printf.sprintf "repository activity for %S answered for %S" repo_id
           answered_repo_id)
    else
      let* window_hours = required_finite_float data "window_hours" in
      let* items = required_list_field data "changes" in
      let* changes =
        decode_list "changes" (decode_repo_file_change ~repo_id) items
      in
      let* incomplete = required_nonnegative_int_field data "incomplete" in
      let* unattributed = required_nonnegative_int_field data "unattributed" in
      Ok { window_hours; changes; incomplete; unattributed }

(* The ranges are the lines the replaced and the replacing text occupy
   ([Keeper_file_change_evidence]), so their lengths are exact. An insert is
   one non-empty line put above an existing one
   ([Keeper_tool_patch.Insert_before_line]); its evidence also spans the line
   it went above, which did not change, so the insert is counted from its kind
   instead. Anything the row does not determine stays [None]. *)
let range_line_count range = range.end_line - range.start_line + 1

let optional_range_line_count = function
  | Some range -> range_line_count range
  | None -> 0

let unreported_line_counts = { added = None; removed = None }

let file_change_line_counts change =
  if not change.succeeded then unreported_line_counts
  else
    match (change.change, change.line_evidence) with
    | Change_edit _, Some (Edit_ranges occurrences) ->
        let sum count_of =
          List.fold_left (fun total occ -> total + count_of occ) 0 occurrences
        in
        {
          added = Some (sum (fun occ -> optional_range_line_count occ.new_range));
          removed = Some (sum (fun occ -> range_line_count occ.old_range));
        }
    | Change_write _, Some (Write_range new_range) ->
        { added = Some (optional_range_line_count new_range); removed = None }
    | ( Change_insert _,
        (None | Some (Edit_ranges _ | Edit_ranges_omitted | Write_range _)) ) ->
        { added = Some 1; removed = Some 0 }
    | Change_edit _, (None | Some (Edit_ranges_omitted | Write_range _))
    | Change_write _, (None | Some (Edit_ranges _ | Edit_ranges_omitted))
    | ( (Change_materialize _ | Change_from_host),
        (None | Some (Edit_ranges _ | Edit_ranges_omitted | Write_range _)) ) ->
        unreported_line_counts

type log_level =
  | Log_debug
  | Log_info
  | Log_warn
  | Log_error

type system_log_entry = {
  seq : int;
  ts : string;
  level : log_level;
  source : string;
  module_name : string;
  message : string;
  keeper : string option;
  turn_id : int option;
  category : string option;
  details : Yojson.Safe.t;
}

let log_level_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "debug" -> Some Log_debug
  | "info" -> Some Log_info
  | "warn" | "warning" -> Some Log_warn
  | "error" | "err" | "critical" -> Some Log_error
  | _ -> None

let log_level_to_string = function
  | Log_debug -> "debug"
  | Log_info -> "info"
  | Log_warn -> "warn"
  | Log_error -> "error"

let decode_system_log_entry json =
  let* seq = required_int_field json "seq" in
  let* ts = required_nonblank_string json "ts" in
  let* level = decode_enum ~field:"level" log_level_of_string json in
  let* source = required_nonblank_string json "source" in
  let* module_name = required_nonblank_string json "module" in
  let* message = required_string_field json "message" in
  let* keeper = optional_nonblank_string json "keeper_name" in
  let* turn_id = optional_int_field json "turn_id" in
  let* category = optional_nonblank_string json "category" in
  let details = member "details" json in
  Ok
    {
      seq;
      ts;
      level;
      source;
      module_name;
      message;
      keeper;
      turn_id;
      category;
      details;
    }

let decode_system_log_snapshot json =
  let* _, body = unwrap_v2_or_raw json in
  let* items = required_list_field body "entries" in
  decode_list "entries" decode_system_log_entry items

type system_log_frame = { reset : bool; entries : system_log_entry list }

let decode_system_log_frame json =
  let* reset = required_bool_field json "reset" in
  let* entries = decode_system_log_snapshot json in
  Ok { reset; entries }

(* --- Wave 3: Activity Backfill, Runtime Trace, Workspace Code Browser & Git --- *)

let activity_events_path ?(limit = 200) ?(after_seq = 0) () =
  Printf.sprintf "/api/v1/activity/events?limit=%d&after_seq=%d" (max 1 limit)
    (max 0 after_seq)

let keeper_runtime_trace_path ~keeper ?(limit = 50) () =
  Printf.sprintf "/api/v1/keepers/%s/runtime-trace?limit=%d"
    (percent_encode keeper) (max 1 limit)

type workspace_scope =
  | Ws_project
  | Ws_repo of string
  | Ws_keeper of string

let equal_workspace_scope a b =
  match a, b with
  | Ws_project, Ws_project -> true
  | Ws_repo x, Ws_repo y | Ws_keeper x, Ws_keeper y -> String.equal x y
  | Ws_project, (Ws_repo _ | Ws_keeper _)
  | Ws_repo _, (Ws_project | Ws_keeper _)
  | Ws_keeper _, (Ws_project | Ws_repo _) ->
      false

let workspace_scope_label = function
  | Ws_project -> "project"
  | Ws_repo r -> "repo:" ^ r
  | Ws_keeper k -> "keeper:" ^ k

let scope_query_params = function
  | Ws_project -> []
  | Ws_repo id -> [ "repo_id=" ^ percent_encode id ]
  | Ws_keeper k -> [ "keeper=" ^ percent_encode k ]

let with_query base params =
  match params with
  | [] -> base
  | ps -> base ^ "?" ^ String.concat "&" ps

let workspace_children_path ~scope ~path ?(limit = 200) () =
  let params =
    scope_query_params scope
    @ [ "path=" ^ percent_encode path; Printf.sprintf "limit=%d" (max 1 limit) ]
  in
  with_query "/api/v1/workspace/children" params

let normalized_workspace_path path =
  let p = Option.value ~default:"" path in
  if String.equal (String.trim p) "." then "" else p

let workspace_files_path ~scope ?path () =
  let params =
    scope_query_params scope
    @ [ "path=" ^ percent_encode (normalized_workspace_path path) ]
  in
  with_query "/api/v1/workspace/files" params

let workspace_search_path ~scope ?path ~query ?(ignore_case = true) () =
  let params =
    scope_query_params scope
    @ [
        "path=" ^ percent_encode (normalized_workspace_path path);
        "q=" ^ percent_encode query;
        "ignore_case=" ^ if ignore_case then "1" else "0";
      ]
  in
  with_query "/api/v1/workspace/search" params

let workspace_file_path ~scope ~path () =
  with_query "/api/v1/workspace/file"
    (scope_query_params scope @ [ "path=" ^ percent_encode path ])

let git_branches_path ~scope ?path () =
  let params =
    scope_query_params scope
    @ [ "path=" ^ percent_encode (normalized_workspace_path path) ]
  in
  with_query "/api/v1/git/branches" params

let git_worktrees_path ~scope ?path () =
  let params =
    scope_query_params scope
    @ [ "path=" ^ percent_encode (normalized_workspace_path path) ]
  in
  with_query "/api/v1/git/worktrees" params

let git_status_path ~scope () =
  with_query "/api/v1/git/status" (scope_query_params scope)

let git_blame_path ~scope ~path () =
  with_query "/api/v1/git/blame"
    (scope_query_params scope @ [ "path=" ^ percent_encode path ])

type lsp_question = Lsp_definition | Lsp_hover | Lsp_references

let lsp_question_to_string = function
  | Lsp_definition -> "definition"
  | Lsp_hover -> "hover"
  | Lsp_references -> "references"

type lsp_request = {
  keeper : string;
  question : lsp_question;
  path : string;
  line : int;
  symbol : string;
  occurrence : int;
}

type lsp_ask =
  | Lsp_at of lsp_request
  | Lsp_outline of { keeper : string; path : string }

type lsp_attempt = { request : lsp_ask; generation : int }

let equal_lsp_question a b =
  match (a, b) with
  | Lsp_definition, Lsp_definition
  | Lsp_hover, Lsp_hover
  | Lsp_references, Lsp_references ->
      true
  | Lsp_definition, (Lsp_hover | Lsp_references)
  | Lsp_hover, (Lsp_definition | Lsp_references)
  | Lsp_references, (Lsp_definition | Lsp_hover) ->
      false

let equal_lsp_request a b =
  String.equal a.keeper b.keeper
  && equal_lsp_question a.question b.question
  && String.equal a.path b.path && Int.equal a.line b.line
  && String.equal a.symbol b.symbol
  && Int.equal a.occurrence b.occurrence

let equal_lsp_ask a b =
  match (a, b) with
  | Lsp_at x, Lsp_at y -> equal_lsp_request x y
  | Lsp_outline x, Lsp_outline y ->
      String.equal x.keeper y.keeper && String.equal x.path y.path
  | Lsp_at _, Lsp_outline _ | Lsp_outline _, Lsp_at _ -> false

let lsp_ask_keeper = function
  | Lsp_at r -> r.keeper
  | Lsp_outline o -> o.keeper

(* An outline asks about the whole file: no line, name or occurrence. *)
let lsp_question_path = function
  | Lsp_at r ->
      with_query "/api/v1/lsp/question"
        [
          "keeper=" ^ percent_encode r.keeper;
          "question=" ^ lsp_question_to_string r.question;
          "path=" ^ percent_encode r.path;
          "line=" ^ string_of_int r.line;
          "symbol=" ^ percent_encode r.symbol;
          "occurrence=" ^ string_of_int r.occurrence;
        ]
  | Lsp_outline o ->
      with_query "/api/v1/lsp/question"
        [
          "keeper=" ^ percent_encode o.keeper;
          "question=symbols";
          "path=" ^ percent_encode o.path;
        ]

let git_log_path ~scope ~path ?(limit = 50) () =
  with_query "/api/v1/git/log"
    (scope_query_params scope
    @ [ "path=" ^ percent_encode path; Printf.sprintf "limit=%d" (max 1 limit) ])

let git_diff_path ~scope ~path () =
  with_query "/api/v1/git/diff"
    (scope_query_params scope @ [ "path=" ^ percent_encode path ])

type activity_event_item = {
  seq : int;
  ts_ms : int;
  ts_iso : string;
  kind : Activity_event_kind.t;
  actor_id : string option;
  actor_kind : string option;
  subject_id : string option;
  tags : string list;
  payload : Yojson.Safe.t;
}

let decode_activity_event_item json =
  let* seq = required_int_field json "seq" in
  let* ts_ms = required_int_field json "ts_ms" in
  let* ts_iso = required_nonblank_string json "ts_iso" in
  let* kind = required_string_field json "kind" in
  let* kind =
    if String.equal (String.trim kind) "" then Error "field \"kind\" must not be blank"
    else Ok (Activity_event_kind.of_string kind)
  in
  let actor_id, actor_kind =
    match optional_object_field json "actor" with
    | Ok (Some a) ->
        let id =
          match optional_nonblank_string a "id" with Ok v -> v | Error _ -> None
        in
        let k =
          match optional_nonblank_string a "kind" with Ok v -> v | Error _ -> None
        in
        (id, k)
    | Ok None | Error _ -> (None, None)
  in
  let subject_id =
    match optional_object_field json "subject" with
    | Ok (Some s) -> (
        match optional_nonblank_string s "id" with Ok v -> v | Error _ -> None)
    | Ok None | Error _ -> None
  in
  let* tags = optional_string_list json "tags" in
  let payload = member "payload" json in
  Ok { seq; ts_ms; ts_iso; kind; actor_id; actor_kind; subject_id; tags; payload }

let decode_activity_events_page json =
  let* _, body = unwrap_v2_or_raw json in
  let* items = required_list_field body "events" in
  let* events = decode_list "events" decode_activity_event_item items in
  let next_seq =
    match optional_int_field body "next_after_seq" with
    | Ok (Some n) -> n
    | Ok None | Error _ -> (
        match optional_int_field body "latest_seq" with
        | Ok (Some n) -> n
        | Ok None | Error _ -> 0)
  in
  Ok (events, next_seq)

type runtime_trace_snapshot = {
  keeper : string;
  trace_id : string;
  turn_id : int option;
  health : string;
  stale_reason : string option;
  manifest_returned_rows : int;
  receipt_returned_rows : int;
  raw : Yojson.Safe.t;
}

let int_or_zero_infra json key =
  match optional_int_field json key with Ok (Some n) -> n | Ok None | Error _ -> 0

let decode_runtime_trace json =
  let* _, body = unwrap_v2_or_raw json in
  let* keeper = required_nonblank_string body "keeper" in
  let trace_id =
    match optional_string_field body "trace_id" with
    | Ok (Some s) -> s
    | Ok None | Error _ -> ""
  in
  let* turn_id = optional_int_field body "turn_id" in
  let health =
    match optional_nonblank_string body "health" with
    | Ok (Some s) -> s
    | Ok None | Error _ -> "empty"
  in
  let* stale_reason = optional_nonblank_string body "stale_reason" in
  Ok
    {
      keeper;
      trace_id;
      turn_id;
      health;
      stale_reason;
      manifest_returned_rows = int_or_zero_infra body "manifest_returned_rows";
      receipt_returned_rows = int_or_zero_infra body "receipt_returned_rows";
      raw = body;
    }

type workspace_tree_node = {
  path : string;
  label : string;
  depth : int;
  parent : string;
  has_children : bool;
  diff : string option;
  keeper_id : string option;
}

type workspace_files_catalog = {
  root : string;
  files : string list;
}

type workspace_search_match = {
  path : string;
  line : int;
  text : string;
}

type workspace_search_result = {
  root : string;
  query : string;
  matches : workspace_search_match list;
  truncated : bool;
}

type workspace_file_content = {
  path : string;
  content : string;
  revision : string;
}

type git_branch_entry = {
  name : string;
  current : bool;
  upstream_name : string option;
  ahead : int option;
  behind : int option;
  commit_epoch : int;
  subject : string;
}

type git_worktree_entry = {
  name : string;
  main : bool;
  head : string option;
  state : string;
  branch : string option;
  locked : bool;
  prunable : bool;
}

type git_status_change = {
  path : string;
  staged : bool;
  unstaged : bool;
  untracked : bool;
  conflicted : bool;
}

type git_status_snapshot = {
  head : string option;
  upstream : string option;
  total : int;
  changes : git_status_change list;
}

type git_blame_entry = {
  file_path : string;
  line_start : int;
  line_end : int;
  keeper_id : string;
  timestamp_ms : int;
  kind : string;
}

type git_log_commit = {
  hash : string;
  timestamp_ms : int;
  author : string;
  subject : string;
}

type git_diff_line = {
  kind : [ `Add | `Delete | `Context ];
  old_line : int option;
  new_line : int option;
  text : string;
}

type git_diff_hunk = {
  old_start : int;
  old_count : int;
  new_start : int;
  new_count : int;
  section : string option;
}

type git_diff_row =
  | Hunk of git_diff_hunk
  | Line of git_diff_line

type git_no_hunk_change =
  | File_added
  | File_deleted
  | Mode_changed of { old_mode : string; new_mode : string }
  | Binary_changed

type git_diff_snapshot = {
  has_changes : bool;
  rows : git_diff_row list;
  no_hunk_change : git_no_hunk_change option;
}

let decode_workspace_tree_node json =
  let* path = required_nonblank_string json "path" in
  let label =
    match optional_nonblank_string json "label" with
    | Ok (Some s) -> s
    | Ok None | Error _ -> Filename.basename path
  in
  let depth = Int.max 0 (int_or_zero_infra json "depth") in
  let parent =
    match optional_string_field json "parent" with
    | Ok (Some s) -> s
    | Ok None | Error _ -> ""
  in
  let has_children =
    match optional_bool_field json "hasChildren" with
    | Ok (Some b) -> b
    | Ok None | Error _ -> false
  in
  let* diff = optional_nonblank_string json "diff" in
  let* keeper_id = optional_nonblank_string json "keeperId" in
  Ok { path; label; depth; parent; has_children; diff; keeper_id }

let decode_workspace_children json =
  match json with
  | `List items -> decode_list "children" decode_workspace_tree_node items
  | `Assoc _ -> (
      let* _, body = unwrap_v2_or_raw json in
      match optional_list_field body "children" with
      | Ok (_ :: _ as items) -> decode_list "children" decode_workspace_tree_node items
      | Ok [] -> (
          match optional_list_field body "entries" with
          | Ok items -> decode_list "entries" decode_workspace_tree_node items
          | Error _ as err -> err)
      | Error _ as err -> err)
  | _ -> Error "workspace/children expected JSON array or object"

let decode_workspace_files json =
  let* _, body = unwrap_v2_or_raw json in
  let root =
    match optional_string_field body "root" with
    | Ok (Some s) -> s
    | Ok None | Error _ -> "."
  in
  let* files = required_string_list body "files" in
  Ok { root; files }

let decode_workspace_search_match json =
  let* path = required_nonblank_string json "path" in
  let* line = required_int_field json "line" in
  let* text = required_string_field json "text" in
  Ok { path; line; text }

let decode_workspace_search json =
  let* _, body = unwrap_v2_or_raw json in
  let root =
    match optional_string_field body "root" with
    | Ok (Some s) -> s
    | Ok None | Error _ -> "."
  in
  let query =
    match optional_string_field body "query" with
    | Ok (Some s) -> s
    | Ok None | Error _ -> ""
  in
  let* items = required_list_field body "matches" in
  let* matches = decode_list "matches" decode_workspace_search_match items in
  let truncated =
    match optional_bool_field body "truncated" with
    | Ok (Some b) -> b
    | Ok None | Error _ -> false
  in
  Ok { root; query; matches; truncated }

let decode_workspace_file ~path json =
  let* _, body = unwrap_v2_or_raw json in
  let* content = required_string_field body "content" in
  let revision =
    match optional_string_field body "revision" with
    | Ok (Some s) -> s
    | Ok None | Error _ -> ""
  in
  Ok { path; content; revision }

let decode_git_branch_entry json =
  let* name = required_nonblank_string json "name" in
  let current =
    match optional_bool_field json "current" with
    | Ok (Some b) -> b
    | Ok None | Error _ -> false
  in
  let upstream_name, ahead, behind =
    match optional_object_field json "upstream" with
    | Ok (Some u) ->
        let uname =
          match optional_nonblank_string u "name" with Ok v -> v | Error _ -> None
        in
        let ah =
          match optional_int_field u "ahead" with Ok v -> v | Error _ -> None
        in
        let bh =
          match optional_int_field u "behind" with Ok v -> v | Error _ -> None
        in
        (uname, ah, bh)
    | Ok None | Error _ -> (None, None, None)
  in
  let commit_epoch = int_or_zero_infra json "commit_epoch" in
  let subject =
    match optional_string_field json "subject" with
    | Ok (Some s) -> s
    | Ok None | Error _ -> ""
  in
  Ok { name; current; upstream_name; ahead; behind; commit_epoch; subject }

let decode_git_branches json =
  let* _, body = unwrap_v2_or_raw json in
  let* items = required_list_field body "branches" in
  decode_list "branches" decode_git_branch_entry items

let decode_git_worktree_entry json =
  let* name = required_nonblank_string json "name" in
  let main =
    match optional_bool_field json "main" with
    | Ok (Some b) -> b
    | Ok None | Error _ -> false
  in
  let* head = optional_nonblank_string json "head" in
  let state =
    match optional_nonblank_string json "state" with
    | Ok (Some s) -> s
    | Ok None | Error _ -> "branch"
  in
  let* branch = optional_nonblank_string json "branch" in
  let locked =
    match optional_bool_field json "locked" with
    | Ok (Some b) -> b
    | Ok None | Error _ -> false
  in
  let prunable =
    match optional_bool_field json "prunable" with
    | Ok (Some b) -> b
    | Ok None | Error _ -> false
  in
  Ok { name; main; head; state; branch; locked; prunable }

let decode_git_worktrees json =
  let* _, body = unwrap_v2_or_raw json in
  let* items = required_list_field body "worktrees" in
  decode_list "worktrees" decode_git_worktree_entry items

let decode_git_status_change json =
  let* path = required_nonblank_string json "path" in
  let bool_or_f k =
    match optional_bool_field json k with Ok (Some b) -> b | Ok None | Error _ -> false
  in
  Ok
    {
      path;
      staged = bool_or_f "staged";
      unstaged = bool_or_f "unstaged";
      untracked = bool_or_f "untracked";
      conflicted = bool_or_f "conflicted";
    }

let decode_git_status json =
  let* _, body = unwrap_v2_or_raw json in
  let head, upstream =
    match optional_object_field body "branch" with
    | Ok (Some b) ->
        let h =
          match optional_nonblank_string b "head" with Ok v -> v | Error _ -> None
        in
        let u =
          match optional_nonblank_string b "upstream" with
          | Ok (Some s) -> Some s
          | Ok None | Error _ -> (
              match optional_object_field b "upstream" with
              | Ok (Some uo) -> (
                  match optional_nonblank_string uo "name" with
                  | Ok v -> v
                  | Error _ -> None)
              | Ok None | Error _ -> None)
        in
        (h, u)
    | Ok None | Error _ -> (None, None)
  in
  let* items = optional_list_field body "changes" in
  let* changes = decode_list "changes" decode_git_status_change items in
  let total =
    match optional_int_field body "total" with
    | Ok (Some n) -> n
    | Ok None | Error _ -> List.length changes
  in
  Ok { head; upstream; total; changes }

let decode_git_blame_entry json =
  let* file_path = required_nonblank_string json "file_path" in
  let line_start = int_or_zero_infra json "line_start" in
  let line_end = int_or_zero_infra json "line_end" in
  let* keeper_id = required_nonblank_string json "keeper_id" in
  let timestamp_ms = int_or_zero_infra json "timestamp_ms" in
  let kind =
    match optional_nonblank_string json "kind" with
    | Ok (Some s) -> s
    | Ok None | Error _ -> "edit"
  in
  Ok { file_path; line_start; line_end; keeper_id; timestamp_ms; kind }

let decode_git_blame json =
  match json with
  | `List items -> decode_list "blame" decode_git_blame_entry items
  | `Assoc _ ->
      let* _, body = unwrap_v2_or_raw json in
      let* items = optional_list_field body "entries" in
      decode_list "entries" decode_git_blame_entry items
  | _ -> Error "git/blame expected JSON array or object"

type lsp_location = {
  path : string;
  in_workspace : bool;
  line : int;
  character : int;
}

type lsp_symbol_kind =
  | Symbol_file
  | Symbol_module
  | Symbol_namespace
  | Symbol_package
  | Symbol_class
  | Symbol_method
  | Symbol_property
  | Symbol_field
  | Symbol_constructor
  | Symbol_enum
  | Symbol_interface
  | Symbol_function
  | Symbol_variable
  | Symbol_constant
  | Symbol_string
  | Symbol_number
  | Symbol_boolean
  | Symbol_array
  | Symbol_object
  | Symbol_key
  | Symbol_null
  | Symbol_enum_member
  | Symbol_struct
  | Symbol_event
  | Symbol_operator
  | Symbol_type_parameter
  | Symbol_other of int

type lsp_symbol = {
  name : string;
  kind : lsp_symbol_kind;
  detail : string option;
  line : int;
  character : int;
  end_line : int;
  children : lsp_symbol list;
}

type lsp_answer =
  | Lsp_locations of lsp_location list
  | Lsp_hover_text of string option
  | Lsp_symbols of lsp_symbol list

let decode_lsp_location json =
  let* path = required_nonblank_string json "path" in
  let* in_workspace = required_bool_field json "in_workspace" in
  let* line = required_int_field json "line" in
  let* character = required_int_field json "character" in
  Ok { path; in_workspace; line; character }

(* The route answers the Keeper tool's own data: [locations] for definition
   and references, [text] (a string, or null when the server had none) for
   hover. Anything else is not read as an empty answer. *)
(* The route names each kind by the LSP SymbolKind's own word; a word it does
   not name is a different route, not a kind to guess. [other] carries the
   number the server sent. *)
let decode_lsp_symbol_kind json =
  let* word = required_nonblank_string json "kind" in
  let* code = required_int_field json "kind_code" in
  match word with
  | "file" -> Ok Symbol_file
  | "module" -> Ok Symbol_module
  | "namespace" -> Ok Symbol_namespace
  | "package" -> Ok Symbol_package
  | "class" -> Ok Symbol_class
  | "method" -> Ok Symbol_method
  | "property" -> Ok Symbol_property
  | "field" -> Ok Symbol_field
  | "constructor" -> Ok Symbol_constructor
  | "enum" -> Ok Symbol_enum
  | "interface" -> Ok Symbol_interface
  | "function" -> Ok Symbol_function
  | "variable" -> Ok Symbol_variable
  | "constant" -> Ok Symbol_constant
  | "string" -> Ok Symbol_string
  | "number" -> Ok Symbol_number
  | "boolean" -> Ok Symbol_boolean
  | "array" -> Ok Symbol_array
  | "object" -> Ok Symbol_object
  | "key" -> Ok Symbol_key
  | "null" -> Ok Symbol_null
  | "enum_member" -> Ok Symbol_enum_member
  | "struct" -> Ok Symbol_struct
  | "event" -> Ok Symbol_event
  | "operator" -> Ok Symbol_operator
  | "type_parameter" -> Ok Symbol_type_parameter
  | "other" -> Ok (Symbol_other code)
  | unknown -> Error (Printf.sprintf "lsp/question: unknown symbol kind %S" unknown)

let rec decode_lsp_symbol json =
  let* name = required_string_field json "name" in
  let* kind = decode_lsp_symbol_kind json in
  let* detail = required_nullable_string_field json "detail" in
  let* line = required_int_field json "line" in
  let* character = required_int_field json "character" in
  let* end_line = required_int_field json "end_line" in
  let* items = required_list_field json "children" in
  let* children = decode_list "children" decode_lsp_symbol items in
  Ok { name; kind; detail; line; character; end_line; children }

let decode_lsp_answer json =
  let* data = required_object_field json "data" in
  if has_field data "symbols" then
    let* items = required_list_field data "symbols" in
    let* symbols = decode_list "symbols" decode_lsp_symbol items in
    Ok (Lsp_symbols symbols)
  else if has_field data "locations" then
    let* items = required_list_field data "locations" in
    let* locations = decode_list "locations" decode_lsp_location items in
    Ok (Lsp_locations locations)
  else if has_field data "text" then
    let* text = required_nullable_string_field data "text" in
    Ok (Lsp_hover_text text)
  else Error "lsp/question: the answer has neither symbols, locations nor text"

let decode_git_log_commit json =
  let* hash = required_nonblank_string json "hash" in
  let timestamp_ms = int_or_zero_infra json "timestamp_ms" in
  let author =
    match optional_string_field json "author" with
    | Ok (Some s) -> s
    | Ok None | Error _ -> ""
  in
  let subject =
    match optional_string_field json "subject" with
    | Ok (Some s) -> s
    | Ok None | Error _ -> ""
  in
  Ok { hash; timestamp_ms; author; subject }

let decode_git_log json =
  let* _, body = unwrap_v2_or_raw json in
  let* items = required_list_field body "commits" in
  decode_list "commits" decode_git_log_commit items

let decode_git_diff_line ~kind json =
  let* old_line = optional_int_field json "oldLine" in
  let* new_line = optional_int_field json "newLine" in
  let* text = required_string_field json "text" in
  Ok (Line { kind; old_line; new_line; text })

let decode_git_diff_hunk json =
  let* old_start = required_int_field json "oldStart" in
  let* old_count = required_int_field json "oldCount" in
  let* new_start = required_int_field json "newStart" in
  let* new_count = required_int_field json "newCount" in
  let* section = optional_string_field json "section" in
  Ok (Hunk { old_start; old_count; new_start; new_count; section })

let decode_git_diff_row json =
  let* kind = required_nonblank_string json "kind" in
  match kind with
  | "hunk" -> decode_git_diff_hunk json
  | "add" -> decode_git_diff_line ~kind:`Add json
  | "delete" -> decode_git_diff_line ~kind:`Delete json
  | "context" -> decode_git_diff_line ~kind:`Context json
  | other -> Error (Printf.sprintf "unknown git diff row kind %S" other)

let decode_git_no_hunk_change json =
  let* kind = required_nonblank_string json "kind" in
  match kind with
  | "file_added" -> Ok File_added
  | "file_deleted" -> Ok File_deleted
  | "mode_changed" ->
      let* old_mode = required_nonblank_string json "old_mode" in
      let* new_mode = required_nonblank_string json "new_mode" in
      Ok (Mode_changed { old_mode; new_mode })
  | "binary" -> Ok Binary_changed
  | _ -> Error "unknown git diff no_hunk_change kind"

let decode_git_diff json =
  let* _, body = unwrap_v2_or_raw json in
  let* has_changes = required_bool_field body "has_changes" in
  let* items = required_list_field body "unified" in
  let* rows = decode_list "unified" decode_git_diff_row items in
  let* metadata = optional_object_field body "no_hunk_change" in
  let* no_hunk_change =
    match metadata with
    | None -> Ok None
    | Some json -> Result.map Option.some (decode_git_no_hunk_change json)
  in
  Ok { has_changes; rows; no_hunk_change }

(* --- Repository Open Pull Requests & Per-Repo Git Observation --- *)

type repository_pull_row = {
  repo_slug : string;
  number : int;
  draft : bool;
  checks : string;
  review : string;
  mergeable : string;
  author : string option;
  keeper : string option;
  title : string option;
  head_review : string;
}

type repository_pulls_entry = {
  repository_id : string;
  slug : string option;
  state : string;
  pulls : repository_pull_row list;
  undecodable : int;
  failure_summary : string option;
}

type repository_pulls_snapshot = {
  reader_state : string;
  reader_detail : string option;
  repositories_error : string option;
  entries : repository_pulls_entry list;
}

let pull_check_text (v : Repository_pulls_graphql_t.pull_check_state) =
  match v with
  | PASSING -> "passing"
  | FAILING -> "failing"
  | RUNNING -> "running"
  | CHECKS_NONE -> "none"

let pull_review_text (v : Repository_pulls_graphql_t.pull_review_state) =
  match v with
  | APPROVED -> "approved"
  | CHANGES_REQUESTED -> "changes_requested"
  | WAITING -> "waiting"
  | REVIEW_NONE -> "none"

let pull_mergeable_text (v : Repository_pulls_graphql_t.pull_mergeable) =
  match v with
  | MERGEABLE -> "mergeable"
  | CONFLICTING -> "conflicting"
  | MERGE_UNKNOWN -> "unknown"

let pull_head_review_text (v : Repository_pulls_graphql_t.pull_head_review) =
  match v with
  | REVIEWED_ON_HEAD -> "reviewed_on_head"
  | NOT_REVIEWED_ON_HEAD -> "not_reviewed_on_head"
  | REVIEW_HISTORY_INCOMPLETE -> "review_history_incomplete"
  | HEAD_REVIEW_UNKNOWN -> "unknown"

let pulls_token_file_error_text
    (v : Repository_pulls_graphql_t.pulls_token_file_error) =
  match v with
  | RELATIVE_PATH -> "relative_path"
  | NOT_AN_OWNED_REGULAR_FILE -> "not_an_owned_regular_file"
  | MISSING -> "missing"
  | NOT_PRIVATE -> "not_private"
  | EMPTY -> "empty"
  | CONTROL_CHARACTER -> "control_character"
  | JSON_DOCUMENT -> "json_document"

(* A blank text carries nothing the screen can show. *)
let nonblank_text (text : string) : string option =
  if String.equal (String.trim text) "" then None else Some text

let nonblank_text_opt (text : string option) : string option =
  Option.bind text nonblank_text

let decode_pull_row (row : Repository_pulls_graphql_t.pull_request) :
    (repository_pull_row, string) result =
  if String.equal (String.trim row.repo_slug) "" then
    Error "repositoryPulls.repositories[].pulls[].repoSlug must not be blank"
  else
    Ok
      {
        repo_slug = row.repo_slug;
        number = row.number;
        draft = row.draft;
        checks = pull_check_text row.checks;
        review = pull_review_text row.review;
        mergeable = pull_mergeable_text row.mergeable;
        author = nonblank_text_opt row.author;
        keeper = nonblank_text_opt row.keeper;
        title = nonblank_text_opt row.title;
        head_review = pull_head_review_text row.head_review;
      }

(* The one line the screen shows for a repository the reader could not read.
   A failure that carries a message shows it; a blank message shows the
   failure's name. *)
let format_pull_failure (failure : Repository_pulls_graphql_t.pulls_failure) :
    string =
  match failure with
  | PullsRateLimited _ -> "GitHub rate limited"
  | PullsTokenRejected _ -> "GitHub token rejected (401)"
  | PullsRepositoryNotVisible _ -> "Repository not visible"
  | PullsForbidden _ -> "GitHub access forbidden (403)"
  | PullsHttpStatus h -> Printf.sprintf "GitHub HTTP %d" h.http_status
  | PullsGraphqlErrors g -> (
      match g.messages with m :: _ -> m | [] -> "GraphQL error")
  | PullsTransportFailed t ->
      Option.value (nonblank_text t.transport_message) ~default:"transport_failed"
  | PullsResponseUnreadable u ->
      Option.value
        (nonblank_text u.unreadable_message)
        ~default:"response_unreadable"

let decode_rows decode rows =
  List.fold_left
    (fun acc row ->
      let* xs = acc in
      let* decoded = decode row in
      Ok (decoded :: xs))
    (Ok []) rows
  |> Result.map List.rev

let decode_repository_pulls_entry
    (entry : Repository_pulls_graphql_t.repository_pulls_entry) :
    (repository_pulls_entry, string) result =
  if String.equal (String.trim entry.repository_id) "" then
    Error "repositoryPulls.repositories[].repositoryId must not be blank"
  else
    let* state, pulls, undecodable, failure_summary =
      match entry.pulls with
      | PullsNotRead _ -> Ok ("not_read", [], 0, None)
      | PullsNotGithub _ -> Ok ("not_github", [], 0, None)
      | PullsRead r ->
          let* pulls = decode_rows decode_pull_row r.pulls in
          Ok ("read", pulls, r.undecodable, None)
      | PullsFailed f -> Ok ("failed", [], 0, Some (format_pull_failure f.failure))
    in
    Ok
      {
        repository_id = entry.repository_id;
        slug = nonblank_text_opt entry.slug;
        state;
        pulls;
        undecodable;
        failure_summary;
      }

let decode_repository_pulls json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Repository_pulls_graphql_t.query_root) =
    try
      Ok
        (Repository_pulls_graphql_j.query_root_of_string
           (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("repository pulls GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("repository pulls GraphQL JSON error: " ^ msg)
  in
  let pulls = root.Repository_pulls_graphql_t.repository_pulls in
  let reader_state, reader_detail =
    match pulls.reader with
    | PullsReaderNotDeclared _ -> ("not_declared", None)
    | PullsReaderDeclarationInvalid r ->
        ("declaration_invalid", nonblank_text r.reason)
    | PullsReaderTokenUnreadable e ->
        ("token_unreadable", Some (pulls_token_file_error_text e.error))
    | PullsReaderReady _ -> ("ready", None)
  in
  let* entries =
    decode_rows decode_repository_pulls_entry pulls.repositories
  in
  Ok
    {
      reader_state;
      reader_detail;
      repositories_error = nonblank_text_opt pulls.repositories_error;
      entries;
    }

type repo_git_status = {
  available : bool;
  dirty : bool;
  changed_files : int;
  conflicted_files : int;
  error : string option;
}

type repo_sync_currency = {
  available : bool;
  target_ref : string option;
  behind : int;
  ahead : int;
  error : string option;
}

type repository_observation = {
  repo_id : string;
  git_status : repo_git_status option;
  sync_currency : repo_sync_currency option;
}

let decode_repository_observation json =
  let* _, body = unwrap_v2_or_raw json in
  let target =
    match member "repository" body with
    | `Assoc _ as r -> r
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
        body
  in
  let* repo_id = required_nonblank_string target "id" in
  let git_status =
    match member "git_status" target with
    | `Assoc _ as gs ->
        let state =
          match optional_nonblank_string gs "state" with
          | Ok (Some s) -> s
          | Ok None | Error _ -> "unavailable"
        in
        let available = String.equal state "available" in
        let dirty =
          match optional_bool_field gs "dirty" with
          | Ok (Some b) -> b
          | Ok None | Error _ -> false
        in
        let changed_files = int_or_zero_infra gs "changed_files" in
        let conflicted_files = int_or_zero_infra gs "conflicted_files" in
        let error =
          match optional_nonblank_string gs "error" with
          | Ok v -> v
          | Error _ -> None
        in
        Some { available; dirty; changed_files; conflicted_files; error }
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
        None
  in
  let sync_currency =
    match member "sync_currency" target with
    | `Assoc _ as sc ->
        let state =
          match optional_nonblank_string sc "state" with
          | Ok (Some s) -> s
          | Ok None | Error _ -> "unavailable"
        in
        let available = String.equal state "available" in
        let target_ref =
          match optional_nonblank_string sc "target_ref" with
          | Ok v -> v
          | Error _ -> None
        in
        let behind = int_or_zero_infra sc "behind" in
        let ahead = int_or_zero_infra sc "ahead" in
        let error =
          match optional_nonblank_string sc "error" with
          | Ok v -> v
          | Error _ -> None
        in
        Some { available; target_ref; behind; ahead; error }
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
        None
  in
  Ok { repo_id; git_status; sync_currency }

type guest_presence =
  | Presence_running
  | Presence_unobserved
  | Presence_other of string

let classify_guest_presence raw =
  match String.lowercase_ascii (String.trim raw) with
  | "running" -> Presence_running
  | "unobserved" -> Presence_unobserved
  | _ -> Presence_other raw

type pr_entry_state =
  | Pr_entry_read
  | Pr_entry_failed
  | Pr_entry_other of string

let classify_pr_entry_state raw =
  match String.lowercase_ascii (String.trim raw) with
  | "read" -> Pr_entry_read
  | "failed" -> Pr_entry_failed
  | _ -> Pr_entry_other raw

type pr_checks_state =
  | Checks_passing
  | Checks_running
  | Checks_failing
  | Checks_other of string

let classify_pr_checks_state raw =
  match String.lowercase_ascii (String.trim raw) with
  | "passing" -> Checks_passing
  | "running" -> Checks_running
  | "failing" -> Checks_failing
  | _ -> Checks_other raw

type pr_mergeable_state =
  | Mergeable_conflicting
  | Mergeable_other of string

let classify_pr_mergeable_state raw =
  match String.lowercase_ascii (String.trim raw) with
  | "conflicting" -> Mergeable_conflicting
  | _ -> Mergeable_other raw

type pr_review_state =
  | Review_approved
  | Review_changes_requested
  | Review_other of string

let classify_pr_review_state raw =
  match String.lowercase_ascii (String.trim raw) with
  | "approved" -> Review_approved
  | "changes_requested" -> Review_changes_requested
  | _ -> Review_other raw

type pr_head_review_state =
  | Head_not_reviewed
  | Head_review_other of string

let classify_pr_head_review_state raw =
  match String.lowercase_ascii (String.trim raw) with
  | "not_reviewed_on_head" -> Head_not_reviewed
  | _ -> Head_review_other raw

type pulls_reader_state =
  | Reader_ready
  | Reader_other of string

let classify_pulls_reader_state raw =
  match String.lowercase_ascii (String.trim raw) with
  | "ready" -> Reader_ready
  | _ -> Reader_other raw
