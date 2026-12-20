open Sandbox_fleet_types
module Sandbox_profile = Keeper_types_profile_sandbox

let empty_failure_classes : failure_classes =
  { fc_dependency_unavailable = 0
  ; fc_runtime_failure = 0
  ; fc_policy_rejection = 0
  ; fc_workflow_rejection = 0
  ; fc_operator_cancelled = 0
  }

let empty_tool_metrics : tool_metrics_24h =
  { tm_calls = 0
  ; tm_deferred = 0
  ; tm_failures = 0
  ; tm_failure_unclassified = 0
  ; tm_p50_ms = None
  ; tm_p95_ms = None
  ; tm_max_ms = None
  ; tm_failure_classes = empty_failure_classes
  }

let ssh_binding_code = function
  | Sb_unbound -> "unbound"
  | Sb_endpoint_unknown -> "endpoint_unknown"
  | Sb_catalog_unavailable -> "catalog_unavailable"

(* The GraphQL encoder compares enum values by physical identity. Return a
   constant constructor even for a declaration that carries an endpoint. *)
let binding_state u =
  match u.su_endpoint with
  | None -> Sb_unbound
  | Some { gap = Endpoint_unknown; _ } -> Sb_endpoint_unknown
  | Some { gap = Catalog_unavailable; _ } -> Sb_catalog_unavailable

let remote_endpoint u = Option.map (fun ep -> ep.name) u.su_endpoint

let read_24h_tool_series ~now ~base_path =
  let masc_root = Config_dir_resolver.masc_root ~base_path in
  match
    Tool_metrics_series.sliding_window
      ~span_s:Masc_time_constants.day
      ~until:now
      ~width:Tool_metrics_series.Hour
      ~utc_offset_min:0
  with
  | Error msg -> Error msg
  | Ok window -> Tool_metrics_store.read_series ~masc_root ~window ~max_callers:None ()
;;

let check_shim_parity ~base_path =
  let dir = Config_dir_resolver.microvm_shim_dir ~base_path in
  match Keeper_sandbox_microvm.inspect_shim ~dir with
  | Error msg -> Shim_unavailable msg
  | Ok inspection ->
    (match inspection.source, Source_identity.current with
     | Source_identity.Declared shim_id, Some srv_id ->
       if Source_identity.equal shim_id srv_id
       then Shim_matched { build_identity = Source_identity.to_string shim_id }
       else
         Shim_mismatch
           { shim = Source_identity.to_string shim_id
           ; server = Some (Source_identity.to_string srv_id)
           }
     | Source_identity.Declared shim_id, None ->
       Shim_mismatch { shim = Source_identity.to_string shim_id; server = None }
     | Source_identity.Undeclared, _ -> Shim_undeclared
     | Source_identity.Several ids, srv_opt ->
       let shim_desc =
         ids |> List.map Source_identity.to_string |> String.concat ","
       in
       Shim_mismatch
         { shim = shim_desc
         ; server = Option.map Source_identity.to_string srv_opt
         })
;;

let socket_status_of_path ~host_socket =
  match Fs_compat.exact_path_kind ~follow:false host_socket with
  | Fs_compat.Exact_kind Unix.S_SOCK ->
      Sock_present (Filename.basename host_socket)
  | Fs_compat.Exact_missing -> Sock_absent (Filename.basename host_socket)
  | Fs_compat.Exact_kind
      (( Unix.S_REG
       | Unix.S_DIR
       | Unix.S_CHR
       | Unix.S_BLK
       | Unix.S_LNK
       | Unix.S_FIFO ) as kind) ->
      Sock_non_socket (Fs_compat.file_kind_to_string kind)
  | Fs_compat.Exact_unknown -> Sock_unreadable

let shim_probe_of_remote (report : Keeper_sandbox_remote.probe_report) =
  match report with
  | Keeper_sandbox_remote.Probe_not_asked -> Spr_not_asked
  | Keeper_sandbox_remote.Probe_answered
      { major; capabilities; release; observed_at; boot } ->
      let boot_change =
        match boot.change with
        | Keeper_sandbox_remote.Boot_unreported -> Bc_unreported
        | Keeper_sandbox_remote.Boot_first -> Bc_first
        | Keeper_sandbox_remote.Boot_unchanged -> Bc_unchanged
        | Keeper_sandbox_remote.Boot_changed -> Bc_changed
      in
      Spr_answered
        { protocol_major = Exec_ssh_protocol.int_of_major major
        ; release
        ; capabilities
        ; observed_at_unix = observed_at
        ; boot_change
        }
  | Keeper_sandbox_remote.Probe_failed { at; detail } ->
      Spr_failed { at_unix = at; detail }

let dispatch_of_remote = function
  | None -> None
  | Some (Keeper_sandbox_remote.Payload_finished { at; status }) ->
      let process_status, code =
        match status with
        | Unix.WEXITED n -> (Proc_exited, Some n)
        | Unix.WSIGNALED n -> (Proc_signaled, Some n)
        | Unix.WSTOPPED n -> (Proc_stopped, Some n)
      in
      Some (Dr_payload_finished { at_unix = at; process_status; code })
  | Some (Keeper_sandbox_remote.Dispatch_failed { at; failure; detail }) ->
      let failure =
        match failure with
        | Keeper_sandbox_remote.Local_timeout -> Df_local_timeout
        | Keeper_sandbox_remote.Remote_timeout -> Df_remote_timeout
        | Keeper_sandbox_remote.Transport_failed -> Df_transport_failed
        | Keeper_sandbox_remote.Shim_refused -> Df_shim_refused
        | Keeper_sandbox_remote.Trailer_disagreement -> Df_trailer_disagreement
      in
      Some (Dr_dispatch_failed { at_unix = at; failure; detail })

let metrics_of_stat (st : Tool_metrics_series.stat) : tool_metrics_24h =
  { tm_calls = st.call_count
  ; tm_deferred = st.deferred_count
  ; tm_failures = st.failure_count
  ; tm_failure_unclassified = st.failure_unclassified_count
  ; tm_p50_ms = st.p50_ms
  ; tm_p95_ms = st.p95_ms
  ; tm_max_ms = st.max_ms
  ; tm_failure_classes =
      { fc_dependency_unavailable = st.failure_classes.dependency_unavailable
      ; fc_runtime_failure = st.failure_classes.runtime_failure
      ; fc_policy_rejection = st.failure_classes.policy_rejection
      ; fc_workflow_rejection = st.failure_classes.workflow_rejection
      ; fc_operator_cancelled = st.failure_classes.operator_cancelled
      }
  }

let combine_caller_stats (stats : Tool_metrics_series.stat list) :
    tool_metrics_24h =
  let calls = ref 0 in
  let deferred = ref 0 in
  let failures = ref 0 in
  let unclassified = ref 0 in
  let dep_unavail = ref 0 in
  let runtime_fail = ref 0 in
  let policy_rej = ref 0 in
  let workflow_rej = ref 0 in
  let op_cancel = ref 0 in
  let max_ms = ref None in
  List.iter
    (fun (st : Tool_metrics_series.stat) ->
      calls := !calls + st.call_count;
      deferred := !deferred + st.deferred_count;
      failures := !failures + st.failure_count;
      unclassified := !unclassified + st.failure_unclassified_count;
      dep_unavail := !dep_unavail + st.failure_classes.dependency_unavailable;
      runtime_fail := !runtime_fail + st.failure_classes.runtime_failure;
      policy_rej := !policy_rej + st.failure_classes.policy_rejection;
      workflow_rej := !workflow_rej + st.failure_classes.workflow_rejection;
      op_cancel := !op_cancel + st.failure_classes.operator_cancelled;
      match (st.max_ms, !max_ms) with
      | Some m, None -> max_ms := Some m
      | Some m, Some prev when Float.compare m prev > 0 -> max_ms := Some m
      | Some _, Some _ | None, _ -> ())
    stats;
  let p50_ms, p95_ms =
    match stats with
    | [ single ] -> (single.p50_ms, single.p95_ms)
    | [] | _ :: _ :: _ -> (None, None)
  in
  { tm_calls = !calls
  ; tm_deferred = !deferred
  ; tm_failures = !failures
  ; tm_failure_unclassified = !unclassified
  ; tm_p50_ms = p50_ms
  ; tm_p95_ms = p95_ms
  ; tm_max_ms = !max_ms
  ; tm_failure_classes =
      { fc_dependency_unavailable = !dep_unavail
      ; fc_runtime_failure = !runtime_fail
      ; fc_policy_rejection = !policy_rej
      ; fc_workflow_rejection = !workflow_rej
      ; fc_operator_cancelled = !op_cancel
      }
  }

type endpoints =
  ((Keeper_sandbox_ssh.configured_endpoint * ssh_reachability) list, string) result

let endpoints ~base_path ~observe =
  Keeper_sandbox_ssh.configured_endpoints_with_notes ~base_path
  |> Result.map
       (List.map (fun (declaration : Keeper_sandbox_ssh.configured_endpoint) ->
          declaration, observe declaration.endpoint))

let guest_presence inventory backend ~guest_name =
  let module I = Keeper_microvm_guest_inventory in
  match inventory, backend with
  | None, _ -> Gp_probe_pending
  | Some (Error _), _
  | Some (Ok _), (None | Some (Keeper_microvm_backend.Microsandbox | Nerdctl_kata)) ->
      Gp_unavailable
  | Some (Ok inventory), Some Keeper_microvm_backend.Apple_container ->
      match I.presence ~guest_name inventory with
      | Error _ -> Gp_unavailable
      | Ok I.Absent -> Gp_absent
      | Ok I.Present ->
          match I.apple_state ~guest_name inventory with
          | Some I.Apple_running -> Gp_running
          | Some I.Apple_stopped -> Gp_stopped
          | Some (I.Apple_other_state _ | I.Apple_state_unreported) | None -> Gp_present

let read_profile snapshot keeper_name =
  let open Result.Syntax in
  let* defaults =
    Keeper_types_profile.snapshot_profile_defaults snapshot keeper_name
    |> Result.map_error Keeper_types_profile.keeper_toml_load_error_to_string
  in
  match defaults.sandbox_profile with
  | None ->
    Error (Keeper_meta_contract.missing_required_sandbox_profile_error ~keeper_name defaults)
  | Some profile ->
    match Keeper_meta_contract.missing_required_sandbox_image_error ~keeper_name profile defaults with
    | Some reason -> Error reason
    | None -> Ok (profile, defaults)

let build ~base_path ~probe ~endpoints ?apple_inventory ?tool_series ?(volume_gc_report = `Null) () =
  let snapshot = Keeper_types_profile.read_keeper_profile_snapshot ~base_path in
  let keeper_names =
    Keeper_types_profile.snapshot_configured_keeper_names snapshot
  in
  let shim_parity = check_shim_parity ~base_path in
  let shim_mismatch_flag =
    match shim_parity with
    | Shim_mismatch _ -> true
    | Shim_matched _ | Shim_undeclared | Shim_unavailable _ -> false
  in
  let unobserved = ref [] in
  let add_unobserved ur_scope ur_reason =
    unobserved := { ur_scope; ur_reason } :: !unobserved
  in
  let caller_metrics_tbl = Hashtbl.create 16 in
  let fleet_tool_metrics =
    match tool_series with
    | None -> empty_tool_metrics
    | Some (Error msg) ->
        add_unobserved "tool_metrics" msg;
        empty_tool_metrics
    | Some (Ok (series : Tool_metrics_series.t)) ->
        List.iter
          (fun (cu : Tool_metrics_series.caller_usage) ->
            Hashtbl.replace caller_metrics_tbl cu.caller cu.usage)
          series.Tool_metrics_series.by_caller;
        metrics_of_stat series.Tool_metrics_series.total
  in
  let metrics_for_keeper name =
    match Hashtbl.find_opt caller_metrics_tbl name with
    | Some st -> metrics_of_stat st
    | None -> empty_tool_metrics
  in
  (match apple_inventory with
   | Some (Error detail) -> add_unobserved "apple_container" detail
   | Some (Ok _) | None -> ());
  let microvm_guests = ref [] in
  let microvm_running = ref 0 in
  let docker_keepers = ref [] in
  let ssh_keepers_by_endpoint : (string, string list) Hashtbl.t =
    Hashtbl.create 8
  in
  let ssh_keepers_unbound = ref [] in
  let microvm_socket_present = ref 0 in
  List.iter
    (fun keeper_name ->
      match read_profile snapshot keeper_name with
      | Error reason -> add_unobserved ("keeper:" ^ keeper_name) reason
      | Ok (profile, defaults) -> (
          let net_mode =
            Option.value defaults.network_mode
              ~default:(Sandbox_profile.default_network_mode_for_profile profile)
          in
          match profile with
          | Sandbox_profile.Micro_vm ->
              let backend = Keeper_meta_contract.microvm_backend_of_profile_defaults defaults in
              let mg_backend =
                match backend with
                | Some b -> Keeper_microvm_backend.to_string b
                | None -> "unresolved"
              in
              let mg_guest_name =
                Keeper_sandbox_container_name.make
                  (Keeper_sandbox_container_name.Micro_vm_persistent
                     { keeper_name; network_mode = net_mode; base_path })
                |> Keeper_sandbox_container_name.to_string
              in
              let host_socket =
                Keeper_microvm_agent_socket.host_path ~base_path
                  ~guest_name:mg_guest_name
              in
              let mg_presence = guest_presence apple_inventory backend ~guest_name:mg_guest_name in
              if mg_presence = Gp_running then incr microvm_running;
              let mg_agent_socket = socket_status_of_path ~host_socket in
              (match mg_agent_socket with
               | Sock_present _ -> incr microvm_socket_present
               | Sock_absent _ | Sock_non_socket _ | Sock_unreadable -> ());
              let mg_volume =
                match Keeper_sandbox_microvm.work_volume_name ~keeper_name with
                | Ok vname -> Vol_declared vname
                | Error msg -> Vol_invalid msg
              in
              let mg_guest_size =
                { gs_cpus =
                    Option.map Keeper_microvm_guest_size.cpus_count
                      defaults.microvm_cpus
                ; gs_memory_mib =
                    Option.map Keeper_microvm_guest_size.memory_mib
                      defaults.microvm_memory
                }
              in
              microvm_guests :=
                { mg_keeper = keeper_name
                ; mg_backend
                ; mg_guest_name
                ; mg_presence
                ; mg_agent_socket
                ; mg_shim_parity = shim_parity
                ; mg_network_mode = net_mode
                ; mg_guest_size
                ; mg_volume
                ; mg_tool_metrics_24h = metrics_for_keeper keeper_name
                }
                :: !microvm_guests
          | Sandbox_profile.Remote_ssh -> (
              match
                Keeper_types_profile.normalize_remote_endpoint
                  defaults.remote_endpoint
              with
              | Some ep ->
                  let prev =
                    Option.value ~default:[]
                      (Hashtbl.find_opt ssh_keepers_by_endpoint ep)
                  in
                  Hashtbl.replace ssh_keepers_by_endpoint ep
                    (keeper_name :: prev)
              | None ->
                  ssh_keepers_unbound := keeper_name :: !ssh_keepers_unbound)
          | Sandbox_profile.Docker ->
              docker_keepers :=
                { dk_keeper = keeper_name
                ; dk_backend = Sandbox_profile.sandbox_profile_to_string profile
                ; dk_network_mode = net_mode
                ; dk_tool_metrics_24h = metrics_for_keeper keeper_name
                }
                :: !docker_keepers))
    keeper_names;
  (* Consume each configured group once. What remains is every declared
     assignment we could not join, including when the catalog itself failed. *)
  let ssh_pools, ssh_total_max, ssh_total_keepers, gap =
    match endpoints with
    | Error detail ->
        add_unobserved "remote_ssh_endpoints" detail;
        ([], 0, 0, Catalog_unavailable)
    | Ok endpoints ->
        let total_max = ref 0 in
        let total_keepers = ref 0 in
        let pools =
          List.map
            (fun (({ endpoint = ep; note } : Keeper_sandbox_ssh.configured_endpoint), reachability) ->
              total_max := !total_max + ep.max_concurrent_sessions;
              let assigned_keepers =
                match Hashtbl.find_opt ssh_keepers_by_endpoint ep.name with
                | Some lst ->
                    Hashtbl.remove ssh_keepers_by_endpoint ep.name;
                    List.sort String.compare lst
                | None -> []
              in
              total_keepers := !total_keepers + List.length assigned_keepers;
              let openssh =
                Keeper_sandbox_ssh.openssh_configuration ~base_path ~endpoint:ep
                  ()
              in
              let ep_report =
                Keeper_sandbox_remote.report_openssh
                  ~scope:Keeper_sandbox_remote.Endpoint_dispatch ~base_path
                  openssh
              in
              let keeper_sessions =
                List.map
                  (fun k ->
                    let k_report =
                      Keeper_sandbox_remote.report_openssh
                        ~scope:(Keeper_sandbox_remote.Keeper_dispatch k)
                        ~base_path openssh
                    in
                    { sks_keeper = k
                    ; sks_last_dispatch = dispatch_of_remote k_report.last_dispatch
                    ; sks_tool_metrics_24h = metrics_for_keeper k
                    })
                  assigned_keepers
              in
              let pool_stats =
                assigned_keepers
                |> List.filter_map (Hashtbl.find_opt caller_metrics_tbl)
                |> combine_caller_stats
              in
              { sp_pool_name = ep.name
              ; sp_host = ep.host
              ; sp_port = ep.port
              ; sp_unix_user = ep.user
              ; sp_remote_root = ep.remote_root
              ; sp_note = note
              ; sp_private_home = ep.private_home
              ; sp_max_sessions = ep.max_concurrent_sessions
              ; sp_active_sessions = None
              ; sp_reachability = reachability
              ; sp_shim_probe = shim_probe_of_remote ep_report.probe
              ; sp_last_dispatch = dispatch_of_remote ep_report.last_dispatch
              ; sp_accounts =
                  [ { sa_unix_user = ep.user
                    ; sa_active_sessions = None
                    ; sa_max_sessions = ep.max_concurrent_sessions
                    ; sa_keepers = assigned_keepers
                    }
                  ]
              ; sp_keeper_sessions = keeper_sessions
              ; sp_tool_metrics_24h = pool_stats
              })
            endpoints
        in
        (pools, !total_max, !total_keepers, Endpoint_unknown)
  in
  let ssh_unbound_keepers =
    let unbound = List.map (fun k -> k, None) !ssh_keepers_unbound in
    Hashtbl.fold
      (fun name keepers acc ->
         let endpoint = Some { name; gap } in
         List.fold_left (fun rows k -> (k, endpoint) :: rows) acc keepers)
      ssh_keepers_by_endpoint unbound
    |> List.sort (fun (a, _) (b, _) -> String.compare a b)
    |> List.map (fun (k, su_endpoint) ->
           { su_keeper = k
           ; su_backend = Sandbox_profile.sandbox_profile_to_string Remote_ssh
           ; su_endpoint
           ; su_tool_metrics_24h = metrics_for_keeper k
           })
  in
  if ssh_pools <> [] || ssh_unbound_keepers <> [] then
    add_unobserved "remote_ssh_sessions" "ssh_active_sessions_unreported";
  let microvm_list = List.rev !microvm_guests in
  let docker_list = List.rev !docker_keepers in
  { fs_probe_state = probe
  ; fs_summary =
      { sum_microvm_declared = List.length microvm_list
      ; sum_microvm_running = !microvm_running
      ; sum_microvm_sockets_present = !microvm_socket_present
      ; sum_microvm_shim_mismatch =
          (if shim_mismatch_flag then List.length microvm_list else 0)
      ; sum_ssh_pools = List.length ssh_pools
      ; sum_ssh_keepers = ssh_total_keepers
      ; sum_ssh_unbound_keepers = List.length ssh_unbound_keepers
      ; sum_ssh_active_sessions = None
      ; sum_ssh_max_sessions = ssh_total_max
      ; sum_docker_keepers = List.length docker_list
      }
  ; fs_shim_parity = shim_parity
  ; fs_microvm_guests = microvm_list
  ; fs_ssh_pools = ssh_pools
  ; fs_ssh_unbound_keepers = ssh_unbound_keepers
  ; fs_docker_keepers = docker_list
  ; fs_volume_gc_report_json = volume_gc_report
  ; fs_host_storage_json = `Null
  ; fs_tool_metrics_24h = fleet_tool_metrics
  ; fs_unobserved_reasons = List.rev !unobserved
  }

let build_fallback_snapshot ~now ~base_path =
  let probe = { phase = Probe_warming; measured_at = now } in
  let tool_series = read_24h_tool_series ~now ~base_path in
  let endpoints = endpoints ~base_path ~observe:(fun _ -> Ssh_probe_pending) in
  build ~base_path ~probe ~endpoints ~tool_series ()

let host_storage ~base_path =
  let masc_root = Config_dir_resolver.masc_root ~base_path in
  Keeper_disk_pressure.measured_json ~masc_root ()

let with_host_storage ~base_path snap =
  { snap with fs_host_storage_json = host_storage ~base_path }

let find_keeper_sandbox ~keeper (snap : fleet_snapshot) :
    keeper_sandbox_detail option =
  match
    List.find_opt
      (fun (g : microvm_guest) -> String.equal g.mg_keeper keeper)
      snap.fs_microvm_guests
  with
  | Some g -> Some (Ks_microvm g)
  | None -> (
      let ssh_bound =
        List.find_map
          (fun (pool : ssh_pool) ->
            List.find_map
              (fun (sess : ssh_keeper_session) ->
                if String.equal sess.sks_keeper keeper then
                  Some
                    (Ks_ssh_bound
                       { sbk_keeper = keeper
                       ; sbk_backend = Sandbox_profile.sandbox_profile_to_string Remote_ssh
                       ; sbk_pool = pool
                       ; sbk_session = sess
                       })
                else None)
              pool.sp_keeper_sessions)
          snap.fs_ssh_pools
      in
      match ssh_bound with
      | Some _ as hit -> hit
      | None -> (
          match
            List.find_opt
              (fun (u : ssh_unbound_keeper) -> String.equal u.su_keeper keeper)
              snap.fs_ssh_unbound_keepers
          with
          | Some u -> Some (Ks_ssh_unbound u)
          | None ->
              Option.map
                (fun d -> Ks_docker d)
                (List.find_opt
                   (fun (d : docker_keeper) -> String.equal d.dk_keeper keeper)
                   snap.fs_docker_keepers)))
