open Sandbox_fleet_types

let probe_state_to_string = function
  | Probe_fresh -> "fresh"
  | Probe_warming -> "warming"
  | Probe_stale -> "stale"
  | Probe_error _ -> "error"
;;

let shim_parity_to_json = function
  | Shim_matched { build_identity } ->
    `Assoc [ "status", `String "matched"; "build_identity", `String build_identity ]
  | Shim_mismatch { shim; server } ->
    `Assoc
      [ "status", `String "mismatch"
      ; "shim_identity", `String shim
      ; "server_identity", Json_util.string_opt_to_json server
      ]
  | Shim_undeclared -> `Assoc [ "status", `String "undeclared" ]
  | Shim_unavailable detail ->
    `Assoc [ "status", `String "unavailable"; "detail", `String detail ]
;;

(* Where a guest stands in the backend's container list. The list keeps
   stopped containers, so a listed guest is running, stopped, or listed in a
   state the list does not say ([Gp_present], written "present"). *)
let guest_presence_to_string = function
  | Gp_probe_pending -> "probe_pending"
  | Gp_running -> "running"
  | Gp_stopped -> "stopped"
  | Gp_present -> "present"
  | Gp_absent -> "absent"
  | Gp_unavailable -> "unavailable"
;;

let ssh_reachability_to_json = function
  | Ssh_probe_pending -> `Assoc [ "status", `String "probe_pending" ]
  | Ssh_reachable { rtt_ms; measured_at } ->
    `Assoc
      [ "status", `String "reachable"
      ; "rtt_ms", `Float rtt_ms
      ; "measured_at_unix", `Float measured_at
      ]
  | Ssh_unreachable { detail; measured_at } ->
    `Assoc
      [ "status", `String "unreachable"
      ; "detail", `String detail
      ; "measured_at_unix", `Float measured_at
      ]
;;

let failure_classes_to_json (fc : failure_classes) =
  `Assoc
    [ "dependency_unavailable", `Int fc.fc_dependency_unavailable
    ; "runtime_failure", `Int fc.fc_runtime_failure
    ; "policy_rejection", `Int fc.fc_policy_rejection
    ; "workflow_rejection", `Int fc.fc_workflow_rejection
    ; "operator_cancelled", `Int fc.fc_operator_cancelled
    ]
;;

let stat_to_json (st : tool_metrics_24h) =
  `Assoc
    [ "calls", `Int st.tm_calls
    ; "deferred", `Int st.tm_deferred
    ; "failures", `Int st.tm_failures
    ; "failure_unclassified", `Int st.tm_failure_unclassified
    ; "p50_ms", Json_util.float_opt_to_json st.tm_p50_ms
    ; "p95_ms", Json_util.float_opt_to_json st.tm_p95_ms
    ; "max_ms", Json_util.float_opt_to_json st.tm_max_ms
    ; "failure_classes", failure_classes_to_json st.tm_failure_classes
    ]
;;

let probe { phase; measured_at } =
  let fields =
    [ "kind", `String (probe_state_to_string phase); "measured_at_unix", `Float measured_at ]
  in
  match phase with
  | Probe_error detail -> `Assoc (fields @ [ "error", `String detail ])
  | Probe_fresh | Probe_stale | Probe_warming -> `Assoc fields

let agent_socket = function
  | Sock_present name ->
      `Assoc [ "status", `String "socket_present"; "exists", `Bool true; "path_basename", `String name ]
  | Sock_absent name ->
      `Assoc [ "status", `String "socket_absent"; "exists", `Bool false; "path_basename", `String name ]
  | Sock_non_socket kind ->
      `Assoc [ "status", `String "non_socket"; "exists", `Bool true; "file_kind", `String kind ]
  | Sock_unreadable -> `Assoc [ "status", `String "unreadable"; "exists", `Bool false ]

let volume = function
  | Vol_declared name -> `Assoc [ "name", `String name; "status", `String "declared" ]
  | Vol_invalid detail ->
      `Assoc [ "name", `Null; "status", `String "invalid"; "detail", `String detail ]

let shim_probe = function
  | Spr_not_asked -> `Assoc [ "status", `String "not_asked" ]
  | Spr_answered { protocol_major; release; capabilities; observed_at_unix; boot_change } ->
      let change =
        match boot_change with
        | Bc_unreported -> "unreported"
        | Bc_first -> "first"
        | Bc_unchanged -> "unchanged"
        | Bc_changed -> "changed"
      in
      `Assoc
        [ "status", `String "answered"
        ; "protocol_major", `Int protocol_major
        ; "release", Json_util.string_opt_to_json release
        ; "capabilities", `List (List.map (fun value -> `String value) capabilities)
        ; "observed_at_unix", `Float observed_at_unix
        ; "boot_change", `String change
        ]
  | Spr_failed { at_unix; detail } ->
      `Assoc [ "status", `String "failed"; "at_unix", `Float at_unix; "detail", `String detail ]

let dispatch = function
  | None -> `Null
  | Some (Dr_payload_finished { at_unix; process_status; code }) ->
      let status =
        match process_status with
        | Proc_exited -> "exited"
        | Proc_signaled -> "signaled"
        | Proc_stopped -> "stopped"
      in
      `Assoc
        [ "kind", `String "payload_finished"
        ; "at_unix", `Float at_unix
        ; "process_status", `String status
        ; "code", Json_util.int_opt_to_json code
        ]
  | Some (Dr_dispatch_failed { at_unix; failure; detail }) ->
      let kind =
        match failure with
        | Df_local_timeout -> "local_timeout"
        | Df_remote_timeout -> "remote_timeout"
        | Df_transport_failed -> "transport_failed"
        | Df_shim_refused -> "shim_refused"
        | Df_trailer_disagreement -> "trailer_disagreement"
      in
      `Assoc
        [ "kind", `String "dispatch_failed"
        ; "at_unix", `Float at_unix
        ; "failure", `String kind
        ; "detail", `String detail
        ]

let network mode = `String (Keeper_types_profile_sandbox.network_mode_to_string mode)

let guest g =
  `Assoc
    [ "keeper", `String g.mg_keeper
    ; "backend", `String g.mg_backend
    ; "guest_name", `String g.mg_guest_name
    ; "presence", `String (guest_presence_to_string g.mg_presence)
    ; "agent_socket", agent_socket g.mg_agent_socket
    ; "shim_parity", shim_parity_to_json g.mg_shim_parity
    ; "network_mode", network g.mg_network_mode
    ; "guest_size", `Assoc
        [ "cpus", Json_util.int_opt_to_json g.mg_guest_size.gs_cpus
        ; "memory_mib", Json_util.int_opt_to_json g.mg_guest_size.gs_memory_mib ]
    ; "volume", volume g.mg_volume
    ; "tool_metrics_24h", stat_to_json g.mg_tool_metrics_24h
    ]

let docker d =
  `Assoc
    [ "keeper", `String d.dk_keeper
    ; "backend", `String d.dk_backend
    ; "network_mode", network d.dk_network_mode
    ; "tool_metrics_24h", stat_to_json d.dk_tool_metrics_24h
    ]

let account a =
  `Assoc
    [ "unix_user", `String a.sa_unix_user
    ; "active_sessions", Json_util.int_opt_to_json a.sa_active_sessions
    ; "max_sessions", `Int a.sa_max_sessions
    ; "keepers", `List (List.map (fun k -> `String k) a.sa_keepers) ]

let session s =
  `Assoc
    [ "keeper", `String s.sks_keeper
    ; "last_dispatch", dispatch s.sks_last_dispatch
    ; "tool_metrics_24h", stat_to_json s.sks_tool_metrics_24h ]

let pool p =
  `Assoc
    [ "pool_name", `String p.sp_pool_name
    ; "host", `String p.sp_host
    ; "port", `Int p.sp_port
    ; "unix_user", `String p.sp_unix_user
    ; "remote_root", `String p.sp_remote_root
    ; "note", Json_util.string_opt_to_json p.sp_note
    ; "private_home", `Bool p.sp_private_home
    ; "max_sessions", `Int p.sp_max_sessions
    ; "active_sessions", Json_util.int_opt_to_json p.sp_active_sessions
    ; "reachability", ssh_reachability_to_json p.sp_reachability
    ; "shim_probe", shim_probe p.sp_shim_probe
    ; "last_dispatch", dispatch p.sp_last_dispatch
    ; "accounts", `List (List.map account p.sp_accounts)
    ; "keeper_sessions", `List (List.map session p.sp_keeper_sessions)
    ; "tool_metrics_24h", stat_to_json p.sp_tool_metrics_24h
    ]

let unbound u =
  let binding =
    match u.su_binding_state with
    | Sb_unbound -> "unbound"
    | Sb_endpoint_unknown -> "endpoint_unknown"
  in
  `Assoc
    [ "keeper", `String u.su_keeper
    ; "backend", `String u.su_backend
    ; "binding_state", `String binding
    ; "remote_endpoint", Json_util.string_opt_to_json u.su_remote_endpoint
    ; "tool_metrics_24h", stat_to_json u.su_tool_metrics_24h ]

let summary s =
  `Assoc
    [ "microvm_declared", `Int s.sum_microvm_declared
    ; "microvm_running", `Int s.sum_microvm_running
    ; "microvm_sockets_present", `Int s.sum_microvm_sockets_present
    ; "microvm_shim_mismatch", `Int s.sum_microvm_shim_mismatch
    ; "ssh_pools", `Int s.sum_ssh_pools
    ; "ssh_keepers", `Int s.sum_ssh_keepers
    ; "ssh_unbound_keepers", `Int s.sum_ssh_unbound_keepers
    ; "ssh_active_sessions", Json_util.int_opt_to_json s.sum_ssh_active_sessions
    ; "ssh_max_sessions", `Int s.sum_ssh_max_sessions
    ; "docker_keepers", `Int s.sum_docker_keepers ]

let fields s =
  let reason r = `Assoc [ "scope", `String r.ur_scope; "reason", `String r.ur_reason ] in
  [ "probe_state", probe s.fs_probe_state
  ; "summary", summary s.fs_summary
  ; "shim_parity", shim_parity_to_json s.fs_shim_parity
  ; "microvm_guests", `List (List.map guest s.fs_microvm_guests)
  ; "ssh_pools", `List (List.map pool s.fs_ssh_pools)
  ; "ssh_unbound_keepers", `List (List.map unbound s.fs_ssh_unbound_keepers)
  ; "docker_keepers", `List (List.map docker s.fs_docker_keepers)
  ; "volume_gc_report", Option.value ~default:`Null s.fs_volume_gc_report_json
  ; "tool_metrics_24h", stat_to_json s.fs_tool_metrics_24h
  ; "unobserved_reasons", `List (List.map reason s.fs_unobserved_reasons) ]

let keeper ~keeper state detail =
  let row =
    match detail with
    | Ks_microvm g -> guest g
    | Ks_ssh_unbound u -> unbound u
    | Ks_docker d -> docker d
    | Ks_ssh_bound b ->
        `Assoc
          [ "keeper", `String b.sbk_keeper
          ; "backend", `String b.sbk_backend
          ; "pool", pool b.sbk_pool
          ; "session", session b.sbk_session ]
  in
  `Assoc [ "keeper", `String keeper; "sandbox", row; "probe_state", probe state ]
