module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module Sandbox_profile = Keeper_types_profile_sandbox
open Result.Syntax

type server_fleet_observation =
  | Server_probe_pending
  | Server_unavailable of string
  | Server_snapshot of Yojson.Safe.t

open Sandbox_fleet_types

type fleet_result =
  | Fleet_pending
  | Fleet_ready of fleet_snapshot
  | Fleet_unavailable of string

type fleet_request = fleet_result Lazy.t

type authorized =
  { fleet : fleet_request
  ; caller : Auth_gate.authenticated
  ; authz_state : Authz_state.t option
  }

type keeper_sandbox_found =
  { ksf_keeper : string
  ; ksf_probe_state : probe_state option
  ; ksf_sandbox : keeper_sandbox_detail
  }

type keeper_sandbox_named_msg =
  { ksm_keeper : string
  ; ksm_message : string
  }

type keeper_sandbox_result =
  | Ks_found of keeper_sandbox_found
  | Ks_pending of keeper_sandbox_named_msg
  | Ks_not_found of keeper_sandbox_named_msg
  | Ks_invalid_name of keeper_sandbox_named_msg
  | Ks_unavailable of string

(* ------------------------------------------------------------------------- *)
(* Server reader hook + standalone warm fallback cache                       *)
(* ------------------------------------------------------------------------- *)

let server_fleet_reader :
    (base_path:string -> server_fleet_observation) option Atomic.t =
  Atomic.make None

let install_server_fleet_reader reader =
  Atomic.set server_fleet_reader (Some reader)

let fallback_cache_ttl_sec = 15.0
let fallback_cache_max_entries = 64
let fallback_cache_mu = Stdlib.Mutex.create ()
let fallback_cache : (string, float * fleet_snapshot) Hashtbl.t = Hashtbl.create 8

module For_testing = struct
  let clear_caches () =
    Stdlib.Mutex.protect fallback_cache_mu (fun () -> Hashtbl.clear fallback_cache)

  let with_server_fleet_reader reader f =
    let previous = Atomic.get server_fleet_reader in
    Atomic.set server_fleet_reader reader;
    Fun.protect
      ~finally:(fun () -> Atomic.set server_fleet_reader previous)
      f
end

(* ------------------------------------------------------------------------- *)
(* Strict JSON helpers for decoding server-cached snapshots                  *)
(* ------------------------------------------------------------------------- *)

let assoc_opt key fields = List.assoc_opt key fields

let string_opt key fields =
  match assoc_opt key fields with
  | Some (`String s) -> Some s
  | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _)
  | None -> None

let string_or ~default key fields =
  Option.value ~default (string_opt key fields)

let bool_or ~default key fields =
  match assoc_opt key fields with
  | Some (`Bool b) -> b
  | Some (`Null | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ | `List _)
  | None -> default

let int_opt key fields =
  match assoc_opt key fields with
  | Some (`Int i) -> Some i
  | Some (`Null | `Bool _ | `Intlit _ | `Float _ | `String _ | `Assoc _ | `List _)
  | None -> None

let int_or ~default key fields = Option.value ~default (int_opt key fields)

let float_opt key fields =
  match assoc_opt key fields with
  | Some (`Float f) when Float.is_finite f -> Some f
  | Some (`Int i) -> Some (Float.of_int i)
  | Some (`Null | `Bool _ | `Intlit _ | `Float _ | `String _ | `Assoc _ | `List _)
  | None -> None

let obj_opt key fields =
  match assoc_opt key fields with
  | Some (`Assoc sub) -> Some sub
  | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _)
  | None -> None

let list_or_empty key fields =
  match assoc_opt key fields with
  | Some (`List items) -> items
  | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _)
  | None -> []

let opaque_json key fields =
  match assoc_opt key fields with
  | None | Some `Null -> None
  | Some value -> Some value

let empty_tool_metrics = Sandbox_fleet.empty_tool_metrics
let empty_failure_classes = empty_tool_metrics.tm_failure_classes

let network_mode_of_string = function
  | "none" -> Sandbox_profile.Network_none
  | "policy" -> Sandbox_profile.Network_policy
  | "inherit" | _ -> Sandbox_profile.Network_inherit

let probe_state_of_fields fields =
  let ps_kind =
    match string_opt "kind" fields with
    | Some "fresh" -> Pk_fresh
    | Some "stale" -> Pk_stale
    | Some "error" -> Pk_error
    | Some "warming" | Some _ | None -> Pk_warming
  in
  { ps_kind
  ; ps_measured_at_unix = float_opt "measured_at_unix" fields
  ; ps_error = string_opt "error" fields
  }

let shim_parity_of_fields fields =
  match string_opt "status" fields with
  | Some "matched" ->
      Shim_matched (string_or ~default:"" "build_identity" fields)
  | Some "mismatch" ->
      Shim_mismatch
        { shim_identity = string_or ~default:"" "shim_identity" fields
        ; server_identity = string_opt "server_identity" fields
        }
  | Some "undeclared" -> Shim_undeclared
  | Some "unavailable" ->
      Shim_unavailable (string_or ~default:"" "detail" fields)
  | Some other -> Shim_unavailable other
  | None -> Shim_unavailable "missing shim_parity status"

let guest_presence_of_string = function
  | "running" -> Gp_running
  | "stopped" -> Gp_stopped
  | "present" -> Gp_present
  | "absent" -> Gp_absent
  | "unavailable" -> Gp_unavailable
  | "probe_pending" | _ -> Gp_probe_pending

let agent_socket_of_fields fields =
  match string_opt "status" fields with
  | Some "socket_present" ->
      Sock_present (string_or ~default:"" "path_basename" fields)
  | Some "socket_absent" ->
      Sock_absent (string_or ~default:"" "path_basename" fields)
  | Some "non_socket" ->
      Sock_non_socket (string_or ~default:"" "file_kind" fields)
  | Some "unreadable" | Some _ | None -> Sock_unreadable

let work_volume_of_fields fields =
  match string_opt "status" fields with
  | Some "declared" -> Vol_declared (string_or ~default:"" "name" fields)
  | Some "invalid" -> Vol_invalid (string_or ~default:"" "detail" fields)
  | Some other -> Vol_invalid other
  | None -> Vol_invalid "missing volume status"

let tool_metrics_of_fields fields =
  let fc =
    match obj_opt "failure_classes" fields with
    | None -> empty_failure_classes
    | Some sub ->
        { fc_dependency_unavailable = int_or ~default:0 "dependency_unavailable" sub
        ; fc_runtime_failure = int_or ~default:0 "runtime_failure" sub
        ; fc_policy_rejection = int_or ~default:0 "policy_rejection" sub
        ; fc_workflow_rejection = int_or ~default:0 "workflow_rejection" sub
        ; fc_operator_cancelled = int_or ~default:0 "operator_cancelled" sub
        }
  in
  { tm_calls = int_or ~default:0 "calls" fields
  ; tm_deferred = int_or ~default:0 "deferred" fields
  ; tm_failures = int_or ~default:0 "failures" fields
  ; tm_failure_unclassified = int_or ~default:0 "failure_unclassified" fields
  ; tm_p50_ms = float_opt "p50_ms" fields
  ; tm_p95_ms = float_opt "p95_ms" fields
  ; tm_max_ms = float_opt "max_ms" fields
  ; tm_failure_classes = fc
  }

let ssh_reachability_of_fields fields =
  match string_opt "status" fields with
  | Some "reachable" ->
      Sr_reachable
        { rtt_ms = Option.value ~default:0.0 (float_opt "rtt_ms" fields)
        ; measured_at_unix =
            Option.value ~default:0.0 (float_opt "measured_at_unix" fields)
        }
  | Some "unreachable" ->
      Sr_unreachable
        { detail = string_or ~default:"" "detail" fields
        ; measured_at_unix =
            Option.value ~default:0.0 (float_opt "measured_at_unix" fields)
        }
  | Some "probe_pending" | Some _ | None -> Sr_probe_pending

let shim_probe_of_fields fields =
  match string_opt "status" fields with
  | Some "answered" ->
      let boot_change =
        match string_opt "boot_change" fields with
        | Some "first" -> Bc_first
        | Some "unchanged" -> Bc_unchanged
        | Some "changed" -> Bc_changed
        | Some "unreported" | Some _ | None -> Bc_unreported
      in
      let capabilities =
        list_or_empty "capabilities" fields
        |> List.filter_map (function `String s -> Some s | _ -> None)
      in
      Spr_answered
        { protocol_major = int_or ~default:0 "protocol_major" fields
        ; release = string_opt "release" fields
        ; capabilities
        ; observed_at_unix =
            Option.value ~default:0.0 (float_opt "observed_at_unix" fields)
        ; boot_change
        }
  | Some "failed" ->
      Spr_failed
        { at_unix = Option.value ~default:0.0 (float_opt "at_unix" fields)
        ; detail = string_or ~default:"" "detail" fields
        }
  | Some "not_asked" | Some _ | None -> Spr_not_asked

let dispatch_record_of_json = function
  | `Assoc fields -> (
      match string_opt "kind" fields with
      | Some "payload_finished" ->
          let process_status =
            match string_opt "process_status" fields with
            | Some "signaled" -> Proc_signaled
            | Some "stopped" -> Proc_stopped
            | Some "exited" | Some _ | None -> Proc_exited
          in
          Some
            (Dr_payload_finished
               { at_unix = Option.value ~default:0.0 (float_opt "at_unix" fields)
               ; process_status
               ; code = int_opt "code" fields
               })
      | Some "dispatch_failed" ->
          let failure =
            match string_opt "failure" fields with
            | Some "local_timeout" -> Df_local_timeout
            | Some "remote_timeout" -> Df_remote_timeout
            | Some "shim_refused" -> Df_shim_refused
            | Some "trailer_disagreement" -> Df_trailer_disagreement
            | Some "transport_failed" | Some _ | None -> Df_transport_failed
          in
          Some
            (Dr_dispatch_failed
               { at_unix = Option.value ~default:0.0 (float_opt "at_unix" fields)
               ; failure
               ; detail = string_or ~default:"" "detail" fields
               })
      | Some _ | None -> None)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      None

let microvm_guest_of_json = function
  | `Assoc fields ->
      let gs =
        match obj_opt "guest_size" fields with
        | None -> { gs_cpus = None; gs_memory_mib = None }
        | Some sub ->
            { gs_cpus = int_opt "cpus" sub
            ; gs_memory_mib = int_opt "memory_mib" sub
            }
      in
      Some
        { mg_keeper = string_or ~default:"" "keeper" fields
        ; mg_backend = string_or ~default:"unresolved" "backend" fields
        ; mg_guest_name = string_or ~default:"" "guest_name" fields
        ; mg_presence =
            guest_presence_of_string
              (string_or ~default:"probe_pending" "presence" fields)
        ; mg_agent_socket =
            (match obj_opt "agent_socket" fields with
             | Some sub -> agent_socket_of_fields sub
             | None -> Sock_unreadable)
        ; mg_shim_parity =
            (match obj_opt "shim_parity" fields with
             | Some sub -> shim_parity_of_fields sub
             | None -> Shim_unavailable "missing shim_parity")
        ; mg_network_mode =
            network_mode_of_string
              (string_or ~default:"inherit" "network_mode" fields)
        ; mg_guest_size = gs
        ; mg_volume =
            (match obj_opt "volume" fields with
             | Some sub -> work_volume_of_fields sub
             | None -> Vol_invalid "missing volume")
        ; mg_tool_metrics_24h =
            (match obj_opt "tool_metrics_24h" fields with
             | Some sub -> tool_metrics_of_fields sub
             | None -> empty_tool_metrics)
        }
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      None

let ssh_account_of_json = function
  | `Assoc fields ->
      let keepers =
        list_or_empty "keepers" fields
        |> List.filter_map (function `String s -> Some s | _ -> None)
      in
      Some
        { sa_unix_user = string_or ~default:"" "unix_user" fields
        ; sa_active_sessions = int_opt "active_sessions" fields
        ; sa_max_sessions = int_or ~default:0 "max_sessions" fields
        ; sa_keepers = keepers
        }
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      None

let ssh_keeper_session_of_json = function
  | `Assoc fields ->
      Some
        { sks_keeper = string_or ~default:"" "keeper" fields
        ; sks_last_dispatch =
            Option.bind (assoc_opt "last_dispatch" fields)
              dispatch_record_of_json
        ; sks_tool_metrics_24h =
            (match obj_opt "tool_metrics_24h" fields with
             | Some sub -> tool_metrics_of_fields sub
             | None -> empty_tool_metrics)
        }
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      None

let ssh_pool_of_json = function
  | `Assoc fields ->
      Some
        { sp_pool_name = string_or ~default:"" "pool_name" fields
        ; sp_host = string_or ~default:"" "host" fields
        ; sp_port = int_or ~default:22 "port" fields
        ; sp_unix_user = string_or ~default:"" "unix_user" fields
        ; sp_remote_root = string_or ~default:"" "remote_root" fields
        ; sp_note = string_opt "note" fields
        ; sp_private_home = bool_or ~default:false "private_home" fields
        ; sp_max_sessions = int_or ~default:0 "max_sessions" fields
        ; sp_active_sessions = int_opt "active_sessions" fields
        ; sp_reachability =
            (match obj_opt "reachability" fields with
             | Some sub -> ssh_reachability_of_fields sub
             | None -> Sr_probe_pending)
        ; sp_shim_probe =
            (match obj_opt "shim_probe" fields with
             | Some sub -> shim_probe_of_fields sub
             | None -> Spr_not_asked)
        ; sp_last_dispatch =
            Option.bind (assoc_opt "last_dispatch" fields)
              dispatch_record_of_json
        ; sp_accounts =
            List.filter_map ssh_account_of_json (list_or_empty "accounts" fields)
        ; sp_keeper_sessions =
            List.filter_map ssh_keeper_session_of_json
              (list_or_empty "keeper_sessions" fields)
        ; sp_tool_metrics_24h =
            (match obj_opt "tool_metrics_24h" fields with
             | Some sub -> tool_metrics_of_fields sub
             | None -> empty_tool_metrics)
        }
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      None

let ssh_unbound_of_json = function
  | `Assoc fields ->
      let binding_state =
        match string_opt "binding_state" fields with
        | Some "endpoint_unknown" -> Sb_endpoint_unknown
        | Some "unbound" | Some _ | None -> Sb_unbound
      in
      Some
        { su_keeper = string_or ~default:"" "keeper" fields
        ; su_backend = string_or ~default:"remote_ssh" "backend" fields
        ; su_binding_state = binding_state
        ; su_remote_endpoint = string_opt "remote_endpoint" fields
        ; su_tool_metrics_24h =
            (match obj_opt "tool_metrics_24h" fields with
             | Some sub -> tool_metrics_of_fields sub
             | None -> empty_tool_metrics)
        }
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      None

let docker_keeper_of_json = function
  | `Assoc fields ->
      Some
        { dk_keeper = string_or ~default:"" "keeper" fields
        ; dk_backend = string_or ~default:"docker" "backend" fields
        ; dk_network_mode =
            network_mode_of_string
              (string_or ~default:"inherit" "network_mode" fields)
        ; dk_tool_metrics_24h =
            (match obj_opt "tool_metrics_24h" fields with
             | Some sub -> tool_metrics_of_fields sub
             | None -> empty_tool_metrics)
        }
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      None

let unobserved_of_json = function
  | `Assoc fields ->
      Some
        { ur_scope = string_or ~default:"" "scope" fields
        ; ur_reason = string_or ~default:"" "reason" fields
        }
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      None

let fleet_result_of_server_json (json : Yojson.Safe.t) : fleet_result =
  let data_fields =
    match json with
    | `Assoc top -> (
        match obj_opt "data" top with
        | Some data -> data
        | None -> top)
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
        []
  in
  match string_opt "observation" data_fields with
  | Some "pending" -> Fleet_pending
  | Some _ | None -> (
      match
        ( obj_opt "probe_state" data_fields
        , obj_opt "summary" data_fields
        , obj_opt "shim_parity" data_fields )
      with
      | Some probe_f, Some sum_f, Some shim_f ->
          let fs_summary =
            { sum_microvm_declared = int_or ~default:0 "microvm_declared" sum_f
            ; sum_microvm_running = int_or ~default:0 "microvm_running" sum_f
            ; sum_microvm_sockets_present =
                int_or ~default:0 "microvm_sockets_present" sum_f
            ; sum_microvm_shim_mismatch =
                int_or ~default:0 "microvm_shim_mismatch" sum_f
            ; sum_ssh_pools = int_or ~default:0 "ssh_pools" sum_f
            ; sum_ssh_keepers = int_or ~default:0 "ssh_keepers" sum_f
            ; sum_ssh_unbound_keepers =
                int_or ~default:0 "ssh_unbound_keepers" sum_f
            ; sum_ssh_active_sessions = int_opt "ssh_active_sessions" sum_f
            ; sum_ssh_max_sessions = int_or ~default:0 "ssh_max_sessions" sum_f
            ; sum_docker_keepers = int_or ~default:0 "docker_keepers" sum_f
            }
          in
          Fleet_ready
            { fs_probe_state = probe_state_of_fields probe_f
            ; fs_summary
            ; fs_shim_parity = shim_parity_of_fields shim_f
            ; fs_microvm_guests =
                List.filter_map microvm_guest_of_json
                  (list_or_empty "microvm_guests" data_fields)
            ; fs_ssh_pools =
                List.filter_map ssh_pool_of_json
                  (list_or_empty "ssh_pools" data_fields)
            ; fs_ssh_unbound_keepers =
                List.filter_map ssh_unbound_of_json
                  (list_or_empty "ssh_unbound_keepers" data_fields)
            ; fs_docker_keepers =
                List.filter_map docker_keeper_of_json
                  (list_or_empty "docker_keepers" data_fields)
            ; fs_volume_gc_report_json =
                opaque_json "volume_gc_report" data_fields
            ; fs_host_storage_json =
                opaque_json "host_storage" data_fields
            ; fs_tool_metrics_24h =
                (match obj_opt "tool_metrics_24h" data_fields with
                 | Some sub -> tool_metrics_of_fields sub
                 | None -> empty_tool_metrics)
            ; fs_unobserved_reasons =
                List.filter_map unobserved_of_json
                  (list_or_empty "unobserved_reasons" data_fields)
            }
      | _ -> Fleet_unavailable "malformed sandbox inventory snapshot")

let read_fleet_internal ~base_path : fleet_result =
  (* Call the live server reader directly on the request fiber (main domain):
     [Server_dashboard_http_infra_sandboxes.fleet_observation ~sw ~clock] is
     already non-blocking (reads the 15s cache and forks [trigger_probe ~sw] on
     the HTTP server's main-domain switch, which offloads the actual probe to
     [Domain_pool_ref]). Invoking it from a [Domain_pool_ref] worker domain
     would violate Eio's single-domain [Switch] ownership invariant. *)
  match Atomic.get server_fleet_reader with
  | Some reader -> (
      match reader ~base_path with
      | Server_probe_pending -> Fleet_pending
      | Server_unavailable msg -> Fleet_unavailable msg
      | Server_snapshot json -> fleet_result_of_server_json json)
  | None ->
      Domain_pool_ref.submit_io_or_inline ~name:"Graphql_sandboxes.read_fleet"
        (fun () ->
          let now = Time_compat.now () in
          let cached =
            Stdlib.Mutex.protect fallback_cache_mu (fun () ->
              match Hashtbl.find_opt fallback_cache base_path with
              | Some (at, snap) when now -. at <= fallback_cache_ttl_sec ->
                  Some snap
              | Some _ | None -> None)
          in
          let base_snap =
            match cached with
            | Some snap -> snap
            | None ->
                let computed = Sandbox_fleet.build_fallback_snapshot ~now ~base_path in
                Stdlib.Mutex.protect fallback_cache_mu (fun () ->
                  if
                    Hashtbl.length fallback_cache >= fallback_cache_max_entries
                    && not (Hashtbl.mem fallback_cache base_path)
                  then Hashtbl.clear fallback_cache;
                  Hashtbl.replace fallback_cache base_path (now, computed));
                computed
          in
          Fleet_ready (Sandbox_fleet.with_host_storage ~base_path base_snap))

let create_request ~base_path : fleet_request =
  lazy (read_fleet_internal ~base_path)

let read_keeper_sandbox ~(auth : authorized) ~keeper :
    (keeper_sandbox_result, Gql_field_error.t) result =
  let keeper = String.trim keeper in
  let* state =
    match auth.authz_state with
    | Some s -> Ok s
    | None ->
        Error
          (Gql_field_error.Failed
             "Keeper authorization state is not configured")
  in
  if not (Keeper_config.validate_name keeper) then
    Ok
      (Ks_invalid_name
         { ksm_keeper = keeper; ksm_message = "invalid keeper name" })
  else if
    not
      (Keeper_access.check ~state ~caller:(Keeper_access.Caller auth.caller)
         ~scope:Keeper_access_scope.Sandbox_or_stop ~keeper)
  then
    Error
      (Gql_field_error.Forbidden "caller is not authorized for this Keeper")
  else if not (Keeper_access.pat_allows_keeper_mutation auth.caller) then
    Error
      (Gql_field_error.Forbidden
         (Auth_gate.reason_to_string Auth_gate.Pat_scope_lacks_own_keeper))
  else
    match Lazy.force auth.fleet with
    | Fleet_pending ->
        Ok
          (Ks_pending
             { ksm_keeper = keeper
             ; ksm_message = "Sandbox inventory has not been observed yet"
             })
    | Fleet_unavailable msg -> Ok (Ks_unavailable msg)
    | Fleet_ready snap -> (
        match Sandbox_fleet.find_keeper_sandbox ~keeper snap with
        | None ->
            Ok
              (Ks_not_found
                 { ksm_keeper = keeper
                 ; ksm_message =
                     Printf.sprintf "sandbox telemetry for keeper %S not found"
                       keeper
                 })
        | Some sandbox ->
            Ok
              (Ks_found
                 { ksf_keeper = keeper
                 ; ksf_probe_state = Some snap.fs_probe_state
                 ; ksf_sandbox = sandbox
                 }))

(* ------------------------------------------------------------------------- *)
(* GraphQL schema builders (polymorphic in ['ctx])                           *)
(* ------------------------------------------------------------------------- *)

let make_fields ~authorize =
  let probe_kind_enum =
    Schema.enum "SandboxProbeKind"
      ~values:
        [ Schema.enum_value "FRESH" ~value:Pk_fresh
        ; Schema.enum_value "WARMING" ~value:Pk_warming
        ; Schema.enum_value "STALE" ~value:Pk_stale
        ; Schema.enum_value "ERROR" ~value:Pk_error
        ]
  in
  let guest_presence_enum =
    Schema.enum "SandboxGuestPresence"
      ~values:
        [ Schema.enum_value "PROBE_PENDING" ~value:Gp_probe_pending
        ; Schema.enum_value "RUNNING" ~value:Gp_running
        ; Schema.enum_value "STOPPED" ~value:Gp_stopped
        ; Schema.enum_value "PRESENT" ~value:Gp_present
        ; Schema.enum_value "ABSENT" ~value:Gp_absent
        ; Schema.enum_value "UNAVAILABLE" ~value:Gp_unavailable
        ]
  in
  let network_mode_enum =
    Schema.enum "SandboxNetworkMode"
      ~values:
        [ Schema.enum_value "INHERIT" ~value:Sandbox_profile.Network_inherit
        ; Schema.enum_value "NONE" ~value:Sandbox_profile.Network_none
        ; Schema.enum_value "POLICY" ~value:Sandbox_profile.Network_policy
        ]
  in
  let ssh_binding_state_enum =
    Schema.enum "SandboxSshBindingState"
      ~values:
        [ Schema.enum_value "UNBOUND" ~value:Sb_unbound
        ; Schema.enum_value "ENDPOINT_UNKNOWN" ~value:Sb_endpoint_unknown
        ]
  in
  let boot_change_enum =
    Schema.enum "SandboxBootChange"
      ~values:
        [ Schema.enum_value "UNREPORTED" ~value:Bc_unreported
        ; Schema.enum_value "FIRST" ~value:Bc_first
        ; Schema.enum_value "UNCHANGED" ~value:Bc_unchanged
        ; Schema.enum_value "CHANGED" ~value:Bc_changed
        ]
  in
  let process_status_enum =
    Schema.enum "SandboxProcessStatus"
      ~values:
        [ Schema.enum_value "EXITED" ~value:Proc_exited
        ; Schema.enum_value "SIGNALED" ~value:Proc_signaled
        ; Schema.enum_value "STOPPED" ~value:Proc_stopped
        ]
  in
  let dispatch_failure_enum =
    Schema.enum "SandboxDispatchFailure"
      ~values:
        [ Schema.enum_value "LOCAL_TIMEOUT" ~value:Df_local_timeout
        ; Schema.enum_value "REMOTE_TIMEOUT" ~value:Df_remote_timeout
        ; Schema.enum_value "TRANSPORT_FAILED" ~value:Df_transport_failed
        ; Schema.enum_value "SHIM_REFUSED" ~value:Df_shim_refused
        ; Schema.enum_value "TRAILER_DISAGREEMENT" ~value:Df_trailer_disagreement
        ]
  in
  let probe_state_typ =
    Schema.obj "SandboxProbeState"
      ~fields:
        [ Schema.field "kind"
            ~typ:(Schema.non_null probe_kind_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (p : probe_state) -> p.ps_kind)
        ; Schema.field "measuredAtUnix"
            ~typ:Schema.float
            ~args:Arg.[]
            ~resolve:(fun _ (p : probe_state) -> p.ps_measured_at_unix)
        ; Schema.field "error"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (p : probe_state) -> p.ps_error)
        ]
  in
  let shim_matched_typ =
    Schema.obj "SandboxShimMatched"
      ~fields:
        [ Schema.field "buildIdentity"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (id : string) -> id)
        ]
  in
  let shim_mismatch_typ =
    Schema.obj "SandboxShimMismatch"
      ~fields:
        [ Schema.field "shimIdentity"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ ((shim, _) : string * string option) -> shim)
        ; Schema.field "serverIdentity"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ ((_, server) : string * string option) -> server)
        ]
  in
  let shim_undeclared_typ =
    Schema.obj "SandboxShimUndeclared"
      ~fields:
        [ Schema.field "undeclared"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ () -> true)
        ]
  in
  let shim_unavailable_typ =
    Schema.obj "SandboxShimUnavailable"
      ~fields:
        [ Schema.field "detail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let shim_parity_union = Schema.union "SandboxShimParity" in
  let shim_as_matched = Schema.add_type shim_parity_union shim_matched_typ in
  let shim_as_mismatch = Schema.add_type shim_parity_union shim_mismatch_typ in
  let shim_as_undeclared =
    Schema.add_type shim_parity_union shim_undeclared_typ
  in
  let shim_as_unavailable =
    Schema.add_type shim_parity_union shim_unavailable_typ
  in
  let inject_shim_parity = function
    | Shim_matched id -> shim_as_matched id
    | Shim_mismatch { shim_identity; server_identity } ->
        shim_as_mismatch (shim_identity, server_identity)
    | Shim_undeclared -> shim_as_undeclared ()
    | Shim_unavailable detail -> shim_as_unavailable detail
  in
  let sock_present_typ =
    Schema.obj "SandboxSocketPresent"
      ~fields:
        [ Schema.field "pathBasename"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : string) -> p)
        ]
  in
  let sock_absent_typ =
    Schema.obj "SandboxSocketAbsent"
      ~fields:
        [ Schema.field "pathBasename"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : string) -> p)
        ]
  in
  let sock_non_socket_typ =
    Schema.obj "SandboxSocketNonSocket"
      ~fields:
        [ Schema.field "fileKind"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (k : string) -> k)
        ]
  in
  let sock_unreadable_typ =
    Schema.obj "SandboxSocketUnreadable"
      ~fields:
        [ Schema.field "unreadable"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ () -> true)
        ]
  in
  let agent_socket_union = Schema.union "SandboxAgentSocket" in
  let sock_as_present = Schema.add_type agent_socket_union sock_present_typ in
  let sock_as_absent = Schema.add_type agent_socket_union sock_absent_typ in
  let sock_as_non_socket =
    Schema.add_type agent_socket_union sock_non_socket_typ
  in
  let sock_as_unreadable =
    Schema.add_type agent_socket_union sock_unreadable_typ
  in
  let inject_agent_socket = function
    | Sock_present p -> sock_as_present p
    | Sock_absent p -> sock_as_absent p
    | Sock_non_socket k -> sock_as_non_socket k
    | Sock_unreadable -> sock_as_unreadable ()
  in
  let vol_declared_typ =
    Schema.obj "SandboxWorkVolumeDeclared"
      ~fields:
        [ Schema.field "name"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (n : string) -> n)
        ]
  in
  let vol_invalid_typ =
    Schema.obj "SandboxWorkVolumeInvalid"
      ~fields:
        [ Schema.field "detail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (d : string) -> d)
        ]
  in
  let work_volume_union = Schema.union "SandboxWorkVolume" in
  let vol_as_declared = Schema.add_type work_volume_union vol_declared_typ in
  let vol_as_invalid = Schema.add_type work_volume_union vol_invalid_typ in
  let inject_work_volume = function
    | Vol_declared n -> vol_as_declared n
    | Vol_invalid d -> vol_as_invalid d
  in
  let guest_size_typ =
    Schema.obj "SandboxGuestSize"
      ~fields:
        [ Schema.field "cpus"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (g : guest_size) -> g.gs_cpus)
        ; Schema.field "memoryMib"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (g : guest_size) -> g.gs_memory_mib)
        ]
  in
  let failure_classes_typ =
    Schema.obj "SandboxToolFailureClasses"
      ~fields:
        [ Schema.field "dependencyUnavailable"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (fc : failure_classes) ->
              fc.fc_dependency_unavailable)
        ; Schema.field "runtimeFailure"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (fc : failure_classes) -> fc.fc_runtime_failure)
        ; Schema.field "policyRejection"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (fc : failure_classes) -> fc.fc_policy_rejection)
        ; Schema.field "workflowRejection"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (fc : failure_classes) -> fc.fc_workflow_rejection)
        ; Schema.field "operatorCancelled"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (fc : failure_classes) -> fc.fc_operator_cancelled)
        ]
  in
  let tool_metrics_typ =
    Schema.obj "SandboxToolMetrics24h"
      ~fields:
        [ Schema.field "calls"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (m : tool_metrics_24h) -> m.tm_calls)
        ; Schema.field "deferred"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (m : tool_metrics_24h) -> m.tm_deferred)
        ; Schema.field "failures"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (m : tool_metrics_24h) -> m.tm_failures)
        ; Schema.field "failureUnclassified"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (m : tool_metrics_24h) ->
              m.tm_failure_unclassified)
        ; Schema.field "p50Ms"
            ~typ:Schema.float
            ~args:Arg.[]
            ~resolve:(fun _ (m : tool_metrics_24h) -> m.tm_p50_ms)
        ; Schema.field "p95Ms"
            ~typ:Schema.float
            ~args:Arg.[]
            ~resolve:(fun _ (m : tool_metrics_24h) -> m.tm_p95_ms)
        ; Schema.field "maxMs"
            ~typ:Schema.float
            ~args:Arg.[]
            ~resolve:(fun _ (m : tool_metrics_24h) -> m.tm_max_ms)
        ; Schema.field "failureClasses"
            ~typ:(Schema.non_null failure_classes_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (m : tool_metrics_24h) -> m.tm_failure_classes)
        ]
  in
  let ssh_reach_pending_typ =
    Schema.obj "SandboxSshProbePending"
      ~fields:
        [ Schema.field "pending"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ () -> true)
        ]
  in
  let ssh_reach_ok_typ =
    Schema.obj "SandboxSshReachable"
      ~fields:
        [ Schema.field "rttMs"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ ((rtt, _) : float * float) -> rtt)
        ; Schema.field "measuredAtUnix"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ ((_, at) : float * float) -> at)
        ]
  in
  let ssh_reach_err_typ =
    Schema.obj "SandboxSshUnreachable"
      ~fields:
        [ Schema.field "detail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ ((detail, _) : string * float) -> detail)
        ; Schema.field "measuredAtUnix"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ ((_, at) : string * float) -> at)
        ]
  in
  let ssh_reachability_union = Schema.union "SandboxSshReachability" in
  let reach_as_pending =
    Schema.add_type ssh_reachability_union ssh_reach_pending_typ
  in
  let reach_as_ok = Schema.add_type ssh_reachability_union ssh_reach_ok_typ in
  let reach_as_err = Schema.add_type ssh_reachability_union ssh_reach_err_typ in
  let inject_ssh_reachability = function
    | Sr_probe_pending -> reach_as_pending ()
    | Sr_reachable { rtt_ms; measured_at_unix } ->
        reach_as_ok (rtt_ms, measured_at_unix)
    | Sr_unreachable { detail; measured_at_unix } ->
        reach_as_err (detail, measured_at_unix)
  in
  let shim_probe_not_asked_typ =
    Schema.obj "SandboxShimProbeNotAsked"
      ~fields:
        [ Schema.field "notAsked"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ () -> true)
        ]
  in
  let shim_probe_answered_typ =
    Schema.obj "SandboxShimProbeAnswered"
      ~fields:
        [ Schema.field "protocolMajor"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (major, _, _, _, _) -> major)
        ; Schema.field "release"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (_, release, _, _, _) -> release)
        ; Schema.field "capabilities"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (_, _, caps, _, _) -> caps)
        ; Schema.field "observedAtUnix"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (_, _, _, at, _) -> at)
        ; Schema.field "bootChange"
            ~typ:(Schema.non_null boot_change_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (_, _, _, _, boot) -> boot)
        ]
  in
  let shim_probe_failed_typ =
    Schema.obj "SandboxShimProbeFailed"
      ~fields:
        [ Schema.field "atUnix"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ ((at, _) : float * string) -> at)
        ; Schema.field "detail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ ((_, detail) : float * string) -> detail)
        ]
  in
  let shim_probe_union = Schema.union "SandboxShimProbeReport" in
  let spr_as_not_asked =
    Schema.add_type shim_probe_union shim_probe_not_asked_typ
  in
  let spr_as_answered =
    Schema.add_type shim_probe_union shim_probe_answered_typ
  in
  let spr_as_failed = Schema.add_type shim_probe_union shim_probe_failed_typ in
  let inject_shim_probe = function
    | Spr_not_asked -> spr_as_not_asked ()
    | Spr_answered
        { protocol_major; release; capabilities; observed_at_unix; boot_change } ->
        spr_as_answered
          (protocol_major, release, capabilities, observed_at_unix, boot_change)
    | Spr_failed { at_unix; detail } -> spr_as_failed (at_unix, detail)
  in
  let payload_finished_typ =
    Schema.obj "SandboxPayloadFinished"
      ~fields:
        [ Schema.field "atUnix"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (at, _, _) -> at)
        ; Schema.field "processStatus"
            ~typ:(Schema.non_null process_status_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (_, status, _) -> status)
        ; Schema.field "code"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (_, _, code) -> code)
        ]
  in
  let dispatch_failed_typ =
    Schema.obj "SandboxDispatchFailed"
      ~fields:
        [ Schema.field "atUnix"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (at, _, _) -> at)
        ; Schema.field "failure"
            ~typ:(Schema.non_null dispatch_failure_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (_, failure, _) -> failure)
        ; Schema.field "detail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (_, _, detail) -> detail)
        ]
  in
  let dispatch_record_union = Schema.union "SandboxDispatchRecord" in
  let dr_as_finished =
    Schema.add_type dispatch_record_union payload_finished_typ
  in
  let dr_as_failed =
    Schema.add_type dispatch_record_union dispatch_failed_typ
  in
  let inject_dispatch_record = function
    | Dr_payload_finished { at_unix; process_status; code } ->
        dr_as_finished (at_unix, process_status, code)
    | Dr_dispatch_failed { at_unix; failure; detail } ->
        dr_as_failed (at_unix, failure, detail)
  in
  let ssh_account_typ =
    Schema.obj "SandboxSshAccount"
      ~fields:
        [ Schema.field "unixUser"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (a : ssh_account) -> a.sa_unix_user)
        ; Schema.field "activeSessions"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (a : ssh_account) -> a.sa_active_sessions)
        ; Schema.field "maxSessions"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (a : ssh_account) -> a.sa_max_sessions)
        ; Schema.field "keepers"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (a : ssh_account) -> a.sa_keepers)
        ]
  in
  let ssh_keeper_session_typ =
    Schema.obj "SandboxSshKeeperSession"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : ssh_keeper_session) -> s.sks_keeper)
        ; Schema.field "lastDispatch"
            ~typ:dispatch_record_union
            ~args:Arg.[]
            ~resolve:(fun _ (s : ssh_keeper_session) ->
              Option.map inject_dispatch_record s.sks_last_dispatch)
        ; Schema.field "toolMetrics24h"
            ~typ:(Schema.non_null tool_metrics_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (s : ssh_keeper_session) -> s.sks_tool_metrics_24h)
        ]
  in
  let ssh_pool_typ =
    Schema.obj "SandboxSshPool"
      ~fields:
        [ Schema.field "poolName"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : ssh_pool) -> p.sp_pool_name)
        ; Schema.field "host"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : ssh_pool) -> p.sp_host)
        ; Schema.field "port"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (p : ssh_pool) -> p.sp_port)
        ; Schema.field "unixUser"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : ssh_pool) -> p.sp_unix_user)
        ; Schema.field "remoteRoot"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : ssh_pool) -> p.sp_remote_root)
        ; Schema.field "note"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (p : ssh_pool) -> p.sp_note)
        ; Schema.field "privateHome"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (p : ssh_pool) -> p.sp_private_home)
        ; Schema.field "maxSessions"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (p : ssh_pool) -> p.sp_max_sessions)
        ; Schema.field "activeSessions"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (p : ssh_pool) -> p.sp_active_sessions)
        ; Schema.field "reachability"
            ~typ:(Schema.non_null ssh_reachability_union)
            ~args:Arg.[]
            ~resolve:(fun _ (p : ssh_pool) ->
              inject_ssh_reachability p.sp_reachability)
        ; Schema.field "shimProbe"
            ~typ:(Schema.non_null shim_probe_union)
            ~args:Arg.[]
            ~resolve:(fun _ (p : ssh_pool) ->
              inject_shim_probe p.sp_shim_probe)
        ; Schema.field "lastDispatch"
            ~typ:dispatch_record_union
            ~args:Arg.[]
            ~resolve:(fun _ (p : ssh_pool) ->
              Option.map inject_dispatch_record p.sp_last_dispatch)
        ; Schema.field "accounts"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null ssh_account_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (p : ssh_pool) -> p.sp_accounts)
        ; Schema.field "keeperSessions"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null ssh_keeper_session_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (p : ssh_pool) -> p.sp_keeper_sessions)
        ; Schema.field "toolMetrics24h"
            ~typ:(Schema.non_null tool_metrics_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (p : ssh_pool) -> p.sp_tool_metrics_24h)
        ]
  in
  let microvm_guest_typ =
    Schema.obj "SandboxMicrovmGuest"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (g : microvm_guest) -> g.mg_keeper)
        ; Schema.field "backend"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (g : microvm_guest) -> g.mg_backend)
        ; Schema.field "guestName"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (g : microvm_guest) -> g.mg_guest_name)
        ; Schema.field "presence"
            ~typ:(Schema.non_null guest_presence_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (g : microvm_guest) -> g.mg_presence)
        ; Schema.field "agentSocket"
            ~typ:(Schema.non_null agent_socket_union)
            ~args:Arg.[]
            ~resolve:(fun _ (g : microvm_guest) ->
              inject_agent_socket g.mg_agent_socket)
        ; Schema.field "shimParity"
            ~typ:(Schema.non_null shim_parity_union)
            ~args:Arg.[]
            ~resolve:(fun _ (g : microvm_guest) ->
              inject_shim_parity g.mg_shim_parity)
        ; Schema.field "networkMode"
            ~typ:(Schema.non_null network_mode_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (g : microvm_guest) -> g.mg_network_mode)
        ; Schema.field "guestSize"
            ~typ:(Schema.non_null guest_size_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (g : microvm_guest) -> g.mg_guest_size)
        ; Schema.field "volume"
            ~typ:(Schema.non_null work_volume_union)
            ~args:Arg.[]
            ~resolve:(fun _ (g : microvm_guest) ->
              inject_work_volume g.mg_volume)
        ; Schema.field "toolMetrics24h"
            ~typ:(Schema.non_null tool_metrics_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (g : microvm_guest) -> g.mg_tool_metrics_24h)
        ]
  in
  let ssh_unbound_typ =
    Schema.obj "SandboxSshUnboundKeeper"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (u : ssh_unbound_keeper) -> u.su_keeper)
        ; Schema.field "backend"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (u : ssh_unbound_keeper) -> u.su_backend)
        ; Schema.field "bindingState"
            ~typ:(Schema.non_null ssh_binding_state_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (u : ssh_unbound_keeper) -> u.su_binding_state)
        ; Schema.field "remoteEndpoint"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (u : ssh_unbound_keeper) -> u.su_remote_endpoint)
        ; Schema.field "toolMetrics24h"
            ~typ:(Schema.non_null tool_metrics_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (u : ssh_unbound_keeper) -> u.su_tool_metrics_24h)
        ]
  in
  let docker_keeper_typ =
    Schema.obj "SandboxDockerKeeper"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (d : docker_keeper) -> d.dk_keeper)
        ; Schema.field "backend"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (d : docker_keeper) -> d.dk_backend)
        ; Schema.field "networkMode"
            ~typ:(Schema.non_null network_mode_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (d : docker_keeper) -> d.dk_network_mode)
        ; Schema.field "toolMetrics24h"
            ~typ:(Schema.non_null tool_metrics_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (d : docker_keeper) -> d.dk_tool_metrics_24h)
        ]
  in
  let unobserved_reason_typ =
    Schema.obj "SandboxUnobservedReason"
      ~fields:
        [ Schema.field "scope"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (u : unobserved_reason) -> u.ur_scope)
        ; Schema.field "reason"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (u : unobserved_reason) -> u.ur_reason)
        ]
  in
  let fleet_summary_typ =
    Schema.obj "SandboxFleetSummary"
      ~fields:
        [ Schema.field "microvmDeclared"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : fleet_summary) -> s.sum_microvm_declared)
        ; Schema.field "microvmRunning"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : fleet_summary) -> s.sum_microvm_running)
        ; Schema.field "microvmSocketsPresent"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : fleet_summary) ->
              s.sum_microvm_sockets_present)
        ; Schema.field "microvmShimMismatch"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : fleet_summary) -> s.sum_microvm_shim_mismatch)
        ; Schema.field "sshPools"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : fleet_summary) -> s.sum_ssh_pools)
        ; Schema.field "sshKeepers"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : fleet_summary) -> s.sum_ssh_keepers)
        ; Schema.field "sshUnboundKeepers"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : fleet_summary) -> s.sum_ssh_unbound_keepers)
        ; Schema.field "sshActiveSessions"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (s : fleet_summary) -> s.sum_ssh_active_sessions)
        ; Schema.field "sshMaxSessions"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : fleet_summary) -> s.sum_ssh_max_sessions)
        ; Schema.field "dockerKeepers"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : fleet_summary) -> s.sum_docker_keepers)
        ]
  in
  let fleet_snapshot_typ =
    Schema.obj "SandboxFleetSnapshot"
      ~fields:
        [ Schema.field "probeState"
            ~typ:(Schema.non_null probe_state_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (s : fleet_snapshot) -> s.fs_probe_state)
        ; Schema.field "summary"
            ~typ:(Schema.non_null fleet_summary_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (s : fleet_snapshot) -> s.fs_summary)
        ; Schema.field "shimParity"
            ~typ:(Schema.non_null shim_parity_union)
            ~args:Arg.[]
            ~resolve:(fun _ (s : fleet_snapshot) ->
              inject_shim_parity s.fs_shim_parity)
        ; Schema.field "microvmGuests"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null microvm_guest_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : fleet_snapshot) -> s.fs_microvm_guests)
        ; Schema.field "sshPools"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null ssh_pool_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : fleet_snapshot) -> s.fs_ssh_pools)
        ; Schema.field "sshUnboundKeepers"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null ssh_unbound_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : fleet_snapshot) -> s.fs_ssh_unbound_keepers)
        ; Schema.field "dockerKeepers"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null docker_keeper_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : fleet_snapshot) -> s.fs_docker_keepers)
        ; Schema.field "volumeGcReportJson"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (s : fleet_snapshot) -> Option.map Yojson.Safe.to_string s.fs_volume_gc_report_json)
        ; Schema.field "hostStorageJson"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (s : fleet_snapshot) -> Option.map Yojson.Safe.to_string s.fs_host_storage_json)
        ; Schema.field "toolMetrics24h"
            ~typ:(Schema.non_null tool_metrics_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (s : fleet_snapshot) -> s.fs_tool_metrics_24h)
        ; Schema.field "unobservedReasons"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null unobserved_reason_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : fleet_snapshot) -> s.fs_unobserved_reasons)
        ]
  in
  let fleet_pending_typ =
    Schema.obj "SandboxFleetPending"
      ~fields:
        [ Schema.field "pending"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ () -> true)
        ]
  in
  let fleet_unavailable_typ =
    Schema.obj "SandboxFleetUnavailable"
      ~fields:
        [ Schema.field "message"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (msg : string) -> msg)
        ]
  in
  let fleet_result_union = Schema.union "SandboxFleetResult" in
  let fleet_as_pending = Schema.add_type fleet_result_union fleet_pending_typ in
  let fleet_as_ready = Schema.add_type fleet_result_union fleet_snapshot_typ in
  let fleet_as_unavailable =
    Schema.add_type fleet_result_union fleet_unavailable_typ
  in
  let inject_fleet_result = function
    | Fleet_pending -> fleet_as_pending ()
    | Fleet_ready snap -> fleet_as_ready snap
    | Fleet_unavailable msg -> fleet_as_unavailable msg
  in
  let ssh_bound_keeper_typ =
    Schema.obj "SandboxSshBoundKeeper"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (b : ssh_bound_keeper) -> b.sbk_keeper)
        ; Schema.field "backend"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (b : ssh_bound_keeper) -> b.sbk_backend)
        ; Schema.field "pool"
            ~typ:(Schema.non_null ssh_pool_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (b : ssh_bound_keeper) -> b.sbk_pool)
        ; Schema.field "session"
            ~typ:(Schema.non_null ssh_keeper_session_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (b : ssh_bound_keeper) -> b.sbk_session)
        ]
  in
  let keeper_sandbox_detail_union = Schema.union "KeeperSandboxDetail" in
  let ksd_as_microvm =
    Schema.add_type keeper_sandbox_detail_union microvm_guest_typ
  in
  let ksd_as_ssh_bound =
    Schema.add_type keeper_sandbox_detail_union ssh_bound_keeper_typ
  in
  let ksd_as_ssh_unbound =
    Schema.add_type keeper_sandbox_detail_union ssh_unbound_typ
  in
  let ksd_as_docker =
    Schema.add_type keeper_sandbox_detail_union docker_keeper_typ
  in
  let inject_keeper_sandbox_detail = function
    | Ks_microvm g -> ksd_as_microvm g
    | Ks_ssh_bound b -> ksd_as_ssh_bound b
    | Ks_ssh_unbound u -> ksd_as_ssh_unbound u
    | Ks_docker d -> ksd_as_docker d
  in
  let ks_found_typ =
    Schema.obj "KeeperSandboxFound"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (f : keeper_sandbox_found) -> f.ksf_keeper)
        ; Schema.field "probeState"
            ~typ:probe_state_typ
            ~args:Arg.[]
            ~resolve:(fun _ (f : keeper_sandbox_found) -> f.ksf_probe_state)
        ; Schema.field "sandbox"
            ~typ:(Schema.non_null keeper_sandbox_detail_union)
            ~args:Arg.[]
            ~resolve:(fun _ (f : keeper_sandbox_found) ->
              inject_keeper_sandbox_detail f.ksf_sandbox)
        ]
  in
  let ks_pending_typ =
    Schema.obj "KeeperSandboxPending"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (m : keeper_sandbox_named_msg) -> m.ksm_keeper)
        ; Schema.field "message"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (m : keeper_sandbox_named_msg) -> m.ksm_message)
        ]
  in
  let ks_not_found_typ =
    Schema.obj "KeeperSandboxNotFound"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (m : keeper_sandbox_named_msg) -> m.ksm_keeper)
        ; Schema.field "message"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (m : keeper_sandbox_named_msg) -> m.ksm_message)
        ]
  in
  let ks_invalid_name_typ =
    Schema.obj "KeeperSandboxInvalidName"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (m : keeper_sandbox_named_msg) -> m.ksm_keeper)
        ; Schema.field "message"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (m : keeper_sandbox_named_msg) -> m.ksm_message)
        ]
  in
  let ks_unavailable_typ =
    Schema.obj "KeeperSandboxUnavailable"
      ~fields:
        [ Schema.field "message"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (msg : string) -> msg)
        ]
  in
  let ks_result_union = Schema.union "KeeperSandboxResult" in
  let ks_as_found = Schema.add_type ks_result_union ks_found_typ in
  let ks_as_pending = Schema.add_type ks_result_union ks_pending_typ in
  let ks_as_not_found = Schema.add_type ks_result_union ks_not_found_typ in
  let ks_as_invalid_name = Schema.add_type ks_result_union ks_invalid_name_typ in
  let ks_as_unavailable = Schema.add_type ks_result_union ks_unavailable_typ in
  let inject_ks_result = function
    | Ks_found f -> ks_as_found f
    | Ks_pending m -> ks_as_pending m
    | Ks_not_found m -> ks_as_not_found m
    | Ks_invalid_name m -> ks_as_invalid_name m
    | Ks_unavailable msg -> ks_as_unavailable msg
  in
  [ Schema.io_field "sandboxes"
      ~typ:(Schema.non_null fleet_result_union)
      ~args:Arg.[]
      ~resolve:(fun info () ->
        let* auth = authorize info.ctx ~parent:"Query" ~field:"sandboxes" in
        Ok (inject_fleet_result (Lazy.force auth.fleet)))
  ; Schema.io_field "keeperSandbox"
      ~typ:(Schema.non_null ks_result_union)
      ~args:Arg.[ Arg.arg "keeper" ~typ:(Arg.non_null Arg.string) ]
      ~resolve:(fun info () keeper ->
        let* auth =
          authorize info.ctx ~parent:"Query" ~field:"keeperSandbox"
        in
        Result.map inject_ks_result (read_keeper_sandbox ~auth ~keeper))
  ]
