open Sandbox_fleet_types
module Sandbox_profile = Keeper_types_profile_sandbox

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

let shim_parity shim =
  match shim, Source_identity.current with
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
      }
;;

let check_shim_parity ~base_path =
  let dir = Config_dir_resolver.microvm_shim_dir ~base_path in
  match Keeper_sandbox_microvm.inspect_shim ~dir with
  | Error msg -> Shim_unavailable msg
  | Ok inspection -> shim_parity inspection.source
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
      { major; capabilities; release; source_identity; observed_at; boot } ->
      let named =
        match source_identity with
        | Some identity -> Source_identity.Declared identity
        | None -> Source_identity.Undeclared
      in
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
        ; shim_parity = shim_parity named
        }
  | Keeper_sandbox_remote.Probe_failed { at; detail } ->
      Spr_failed { at_unix = at; detail }

let ssh_shims_not_placed ~base_path =
  Keeper_ssh_machine_shims.placements ~base_path
  |> List.filter_map (fun (placement : Keeper_ssh_machine_shims.placement) ->
    match placement.outcome with
    | Keeper_ssh_machine_shims.Already_own | Keeper_ssh_machine_shims.Placed -> None
    | Keeper_ssh_machine_shims.Kept kept ->
      Some
        { snp_folder = placement.folder
        ; snp_reason = Keeper_ssh_machine_shims.kept_to_string kept
        })
;;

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
        (* Both are the lane not delivering, which is what the fleet shows;
           the detail says which. *)
        | Keeper_sandbox_remote.Not_sent
        | Keeper_sandbox_remote.Transport_failed -> Df_transport_failed
        | Keeper_sandbox_remote.Shim_refused -> Df_shim_refused
        | Keeper_sandbox_remote.Trailer_disagreement -> Df_trailer_disagreement
      in
      Some (Dr_dispatch_failed { at_unix = at; failure; detail })

type endpoints =
  ((Keeper_sandbox_ssh.configured_endpoint * ssh_reachability) list, string) result

let endpoints ~base_path ~observe =
  Keeper_sandbox_ssh.configured_endpoints_with_notes ~base_path
  |> Result.map
       (List.map (fun (declaration : Keeper_sandbox_ssh.configured_endpoint) ->
          declaration, observe declaration.endpoint))

type firecracker_observation =
  { guest_name : string
  ; network_mode : Keeper_types_profile_sandbox.network_mode
  ; presence : guest_presence
  ; socket : agent_socket
  ; size : guest_size
  }

let read_firecracker_inventory ~base_path ~timeout_sec =
  Keeper_firecracker_guest.list ~base_path ~timeout_sec
  |> Result.map (List.map (fun (guest : Keeper_firecracker_guest.t) ->
    let presence = match guest.state with
      | Running -> Gp_running | Stopped -> Gp_stopped in
    guest.keeper_name,
    { guest_name = guest.name; network_mode = guest.network_mode; presence
    ; socket = socket_status_of_path ~host_socket:guest.host_socket
    ; size = { gs_cpus = Some guest.cpus
             ; gs_memory_mib = Some (guest.memory_bytes / (1024 * 1024)) } }))

let apple_presence inventory ~guest_name =
  let module I = Keeper_microvm_guest_inventory in
  match inventory with
  | None -> Gp_probe_pending
  | Some (Error _) -> Gp_unavailable
  | Some (Ok inventory) ->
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

let declared_network_mode profile (defaults : Keeper_types_profile.keeper_profile_defaults) =
  Option.value defaults.network_mode
    ~default:(Sandbox_profile.default_network_mode_for_profile profile)

let project ~snapshot ~keeper_names ~base_path ~probe ~endpoints
    ?apple_inventory ?firecracker_inventory ?tool_series ?(volume_gc_report = `Null) () =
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
  (match tool_series with
   | Some (Error message) -> add_unobserved "tool_metrics" message
   | Some (Ok _) | None -> ());
  let usage = Sandbox_tool_metrics.source tool_series in
  let fleet_tool_metrics = Sandbox_tool_metrics.fleet usage in
  let metrics_for_keeper = Sandbox_tool_metrics.keeper usage in
  (* Only a declared backend is observed. One build consumes each callback
     once in this fiber, including failures shared by several Keepers. *)
  let observe backend probe = lazy (
    let result = Option.map (fun read ->
      match read () with
      | observation -> observation
      | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
      | exception (Eio.Io _ | Unix.Unix_error _ | Sys_error _) ->
        Error "guest inventory read failed") probe in
    (match result with
     | Some (Error detail) -> add_unobserved (Keeper_microvm_backend.to_string backend) detail
     | Some (Ok _) | None -> ());
    result) in
  let apple = observe Keeper_microvm_backend.Apple_container apple_inventory in
  let firecracker = observe Keeper_microvm_backend.Firecracker firecracker_inventory in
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
          let net_mode = declared_network_mode profile defaults in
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
              let mg_guest_size =
                { gs_cpus =
                    Option.map Keeper_microvm_guest_size.cpus_count
                      defaults.microvm_cpus
                ; gs_memory_mib =
                    Option.map Keeper_microvm_guest_size.memory_mib
                      defaults.microvm_memory
                }
              in
              (* A failed network or image change can leave the previous VM
                 running. Show that Keeper's observed machine, even if its
                 name differs from the currently requested one. *)
              let requested presence socket =
                { guest_name=mg_guest_name; network_mode=net_mode; presence; socket; size=mg_guest_size } in
              let observed =
                match backend with
                | Some Keeper_microvm_backend.Firecracker ->
                  (match Lazy.force firecracker with
                   | None -> requested Gp_probe_pending Sock_unreadable
                   | Some (Error _) -> requested Gp_unavailable Sock_unreadable
                   | Some (Ok entries) ->
                     (match List.assoc_opt keeper_name entries with
                      | Some reading -> reading
                      | None -> requested Gp_absent Sock_unreadable))
                | Some Keeper_microvm_backend.Apple_container ->
                  let host_socket = Keeper_microvm_agent_socket.host_path ~base_path
                      ~guest_name:mg_guest_name in
                  requested (apple_presence (Lazy.force apple) ~guest_name:mg_guest_name)
                    (socket_status_of_path ~host_socket)
                | Some (Keeper_microvm_backend.Microsandbox | Keeper_microvm_backend.Nerdctl_kata)
                | None ->
                  requested (if Option.is_some apple_inventory || Option.is_some firecracker_inventory
                             then Gp_unavailable else Gp_probe_pending) Sock_unreadable
              in
              let mg_presence = observed.presence and mg_agent_socket = observed.socket in
              if mg_presence = Gp_running then incr microvm_running;
              (match mg_agent_socket with
               | Sock_present _ -> incr microvm_socket_present
               | Sock_absent _ | Sock_non_socket _ | Sock_unreadable -> ());
              let mg_volume =
                let name =
                  match backend with
                  | Some Keeper_microvm_backend.Apple_container ->
                    Keeper_volume_filesystem_watch.selected_work_volume ~base_path ~keeper_name
                  | Some Keeper_microvm_backend.Firecracker ->
                    Ok (Filename.concat (Keeper_sandbox_runtime.base_path_hash base_path)
                          (Playground_paths.sanitize_keeper_name keeper_name ^ ".ext4"))
                  | Some (Keeper_microvm_backend.Microsandbox | Keeper_microvm_backend.Nerdctl_kata)
                  | None -> Keeper_sandbox_microvm.work_volume_name ~keeper_name
                in
                match name with
                | Ok vname -> Vol_declared vname
                | Error msg -> Vol_invalid msg
              in
              microvm_guests :=
                { mg_keeper = keeper_name
                ; mg_backend
                ; mg_guest_name = observed.guest_name
                ; mg_presence
                ; mg_agent_socket
                ; mg_shim_parity = shim_parity
                ; mg_network_mode = observed.network_mode
                ; mg_guest_size = observed.size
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
              let keeper_sessions =
                List.map
                  (fun k ->
                    let k_report =
                      Keeper_sandbox_remote.report_openssh ~keeper_name:k
                        ~base_path openssh
                    in
                    { sks_keeper = k
                    ; sks_last_dispatch = dispatch_of_remote k_report.last_dispatch
                    ; sks_tool_metrics_24h = metrics_for_keeper k
                    })
                  assigned_keepers
              in
              let pool_stats =
                Sandbox_tool_metrics.pool usage assigned_keepers
              in
              { sp_pool_name = ep.name
              ; sp_channel = ep.channel
              ; sp_host = ep.host
              ; sp_port = ep.port
              ; sp_unix_user = ep.user
              ; sp_remote_root = ep.remote_root
              ; sp_note = note
              ; sp_private_home = ep.private_home
              ; sp_max_sessions = ep.max_concurrent_sessions
              ; sp_active_sessions = None
              ; sp_reachability = reachability
              ; sp_shim_probe =
                  shim_probe_of_remote
                    (Keeper_sandbox_remote.openssh_probe ~base_path ~assigned_keepers openssh)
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
  ; fs_ssh_shims_not_placed = ssh_shims_not_placed ~base_path
  ; fs_ssh_unbound_keepers = ssh_unbound_keepers
  ; fs_docker_keepers = docker_list
  ; fs_volume_gc_report_json = volume_gc_report
  ; fs_host_storage_json = `Null
  ; fs_tool_metrics_24h = fleet_tool_metrics
  ; fs_unobserved_reasons = List.rev !unobserved
  }

let build ~base_path ~probe ~endpoints ?apple_inventory ?firecracker_inventory
    ?tool_series ?volume_gc_report () =
  let snapshot = Keeper_types_profile.read_keeper_profile_snapshot ~base_path in
  let keeper_names =
    (Keeper_types_profile.snapshot_configured_keeper_names snapshot :> string list)
  in
  project ~snapshot ~keeper_names ~base_path ~probe ~endpoints
    ?apple_inventory ?firecracker_inventory ?tool_series ?volume_gc_report ()

let build_fallback_snapshot ~now ~base_path =
  let probe = { phase = Probe_warming; measured_at = now } in
  let tool_series = read_24h_tool_series ~now ~base_path in
  let endpoints = endpoints ~base_path ~observe:(fun _ -> Ssh_probe_pending) in
  build ~base_path ~probe ~endpoints ~tool_series ()

let host_storage ~base_path =
  let masc_root = Config_dir_resolver.masc_root ~base_path in
  Keeper_disk_pressure.(measure ~masc_root () |> observation_to_json)

let current_network ~base_path =
  let profiles = Keeper_types_profile.read_available_keeper_profile_snapshot ~base_path in
  (* A row whose file cannot be read, or names another sandbox by now, keeps
     what was measured until the next measurement draws that sandbox. *)
  let network_mode keeper ~sandbox ~measured =
    match Result.bind profiles (fun profiles -> read_profile profiles keeper) with
    | Ok (profile, defaults) when profile = sandbox -> declared_network_mode profile defaults
    | Ok _ | Error (_ : string) -> measured
  in
  let microvm guest =
    match Keeper_microvm_backend.of_string guest.mg_backend with
    | Some Keeper_microvm_backend.Firecracker -> guest
    | Some
        ( Keeper_microvm_backend.Apple_container | Keeper_microvm_backend.Nerdctl_kata
        | Keeper_microvm_backend.Microsandbox )
    | None ->
      { guest with
        mg_network_mode =
          network_mode guest.mg_keeper ~sandbox:Sandbox_profile.Micro_vm
            ~measured:guest.mg_network_mode
      }
  in
  let docker keeper =
    { keeper with
      dk_network_mode =
        network_mode keeper.dk_keeper ~sandbox:Sandbox_profile.Docker
          ~measured:keeper.dk_network_mode
    }
  in
  microvm, docker

let current ~base_path snap =
  let microvm, docker = current_network ~base_path in
  { snap with
    fs_microvm_guests = List.map microvm snap.fs_microvm_guests
  ; fs_docker_keepers = List.map docker snap.fs_docker_keepers
  ; fs_host_storage_json = host_storage ~base_path
  }

let current_details ~base_path = function
  | [] -> []
  | selected ->
      let microvm, docker = current_network ~base_path in
      List.map
        (fun (probe, row) ->
          let row = match row with
            | Ks_microvm guest -> Ks_microvm (microvm guest)
            | Ks_docker keeper -> Ks_docker (docker keeper)
            | Ks_ssh_bound _ | Ks_ssh_unbound _ -> row
          in
          probe, row)
        selected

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

let keeper_of_detail = function
  | Ks_microvm guest -> guest.mg_keeper
  | Ks_ssh_bound bound -> bound.sbk_keeper
  | Ks_ssh_unbound unbound -> unbound.su_keeper
  | Ks_docker docker -> docker.dk_keeper

type keeper_observation_error =
  | Missing_keeper
  | Unreadable_profile of string
  | Backend_unavailable of { backend : string; detail : string }

let observe_keeper ~base_path ~keeper ~observe ~apple_inventory ~firecracker_inventory ~now =
  let open Result.Syntax in
  let* snapshot =
    Keeper_types_profile.read_available_keeper_profile_snapshot ~base_path
    |> Result.map_error (fun reason -> Unreadable_profile reason)
  in
  let names = (Keeper_types_profile.snapshot_configured_keeper_names snapshot :> string list) in
  if not (List.mem keeper names) then
    if Keeper_types_profile.snapshot_has_file snapshot keeper then
      Error (Unreadable_profile "Keeper profile is not configured")
    else Error Missing_keeper
  else
    let profile name = read_profile snapshot name in
    let* selected = profile keeper |> Result.map_error (fun msg -> Unreadable_profile msg) in
    let endpoint = function
      | Sandbox_profile.Remote_ssh, (defaults : Keeper_types_profile.keeper_profile_defaults) ->
          Keeper_types_profile.normalize_remote_endpoint defaults.remote_endpoint
      | (Sandbox_profile.Docker | Sandbox_profile.Micro_vm), _ -> None
    in
    (* The pool projection includes the other declared members of the
       same pool, but the only network measurement is of that endpoint. *)
    let keeper_names, endpoints =
      match endpoint selected with
      | None -> [keeper], Ok []
      | Some name ->
          let shares_pool other =
            String.equal keeper other
            || (match profile other with
                | Error _ -> false
                | Ok entry -> Option.equal String.equal (endpoint entry) (Some name))
          in
          let endpoints =
            Keeper_sandbox_ssh.configured_endpoints_with_notes ~base_path
            |> Result.map (List.filter_map
                 (fun (declaration : Keeper_sandbox_ssh.configured_endpoint) ->
                   if String.equal declaration.endpoint.name name then
                     Some (declaration, observe declaration.endpoint)
                   else None))
          in
          List.filter shares_pool names, endpoints
    in
    let probe = { phase = Probe_fresh; measured_at = now } in
    let tool_series = read_24h_tool_series ~now ~base_path in
    let projected =
      project ~snapshot ~keeper_names ~base_path ~probe ~endpoints
        ~apple_inventory ~firecracker_inventory ~tool_series ()
    in
    let unavailable backend =
      let detail =
        match List.find_opt (fun row -> String.equal row.ur_scope backend)
                projected.fs_unobserved_reasons with
        | Some row -> row.ur_reason
        | None -> "This backend has no inventory reader for the requested guest."
      in
      Error (Backend_unavailable { backend; detail })
    in
    match find_keeper_sandbox ~keeper projected with
    | Some (Ks_microvm guest as detail) ->
        (match guest.mg_presence with
         | Gp_unavailable | Gp_probe_pending -> unavailable guest.mg_backend
         | Gp_running | Gp_stopped | Gp_present | Gp_absent -> Ok detail)
    | Some (Ks_ssh_unbound row as detail) ->
        (match binding_state row with
         | Sb_catalog_unavailable -> unavailable "remote_ssh_endpoints"
         | Sb_unbound | Sb_endpoint_unknown -> Ok detail)
    | Some ((Ks_docker _ | Ks_ssh_bound _) as detail) -> Ok detail
    | None -> Error (Unreadable_profile "No sandbox observation for this Keeper")
