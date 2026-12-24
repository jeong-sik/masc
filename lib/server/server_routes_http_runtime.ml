
open Server_utils
open Server_auth

open Server_routes_http_common

module Http = Http_server_eio

let is_dashboard_spa_deep_link path =
  String.starts_with ~prefix:Dashboard_link.under_root path
  && not (String.starts_with ~prefix:Dashboard_link.assets_prefix path)

(** JSON-RPC error response helper *)
let json_rpc_error (code : Mcp_error_code.t) message =
  Mcp_error_code.jsonrpc_error_body code ~message

(** Server start time for uptime calculation *)
(* server_start_time moved to [Server_routes_http_runtime_health_helpers]
   (godfile decomp). *)

let server_start_time = Server_routes_http_runtime_health_helpers.server_start_time

let authority_host host =
  Host_address.(url_host_to_string (url_host_of_string host))

let authority_of_host_port host port =
  Printf.sprintf "%s:%d" (authority_host host) port

let advertised_host_port_authority ~request_authority =
  let request_host = Server_request_authority.host request_authority in
  let port_opt = Server_request_authority.port request_authority in
  let port = Server_request_authority.port_or_default request_authority in
  let host = Transport_read_model.normalize_advertised_host request_host in
  let authority =
    match port_opt with
    | Some _ -> authority_of_host_port host port
    | None -> authority_host host
  in
  host, port, authority

let advertised_host_port ~request_authority =
  let host, port, _authority =
    advertised_host_port_authority ~request_authority
  in
  (host, port)

let advertised_base_url ~request_authority _request =
  let _host, _port, authority =
    advertised_host_port_authority ~request_authority
  in
  Printf.sprintf
    "%s://%s"
    (Server_request_authority.scheme request_authority
     |> Server_request_authority.scheme_to_string)
    authority

let transport_json ~request_authority request =
  Transport_read_model.transport_status_json
    ~base_url:(advertised_base_url ~request_authority request)

let agent_card_json ~request_authority request =
  let host, port = advertised_host_port ~request_authority in
  let base_url = advertised_base_url ~request_authority request in
  let build = Build_identity.current () in
  `Assoc
    [
      ("schema", `String "masc.agent_card.v1");
      ("name", `String "MASC");
      ("description", `String "MASC multi-agent workspace MCP server");
      ("url", `String base_url);
      ("version", `String build.release_version);
      ( "build",
        `Assoc
          [
            ( "commit",
              Option.fold ~none:`Null ~some:(fun value -> `String value)
                build.commit );
            ( "commit_source",
              Option.fold ~none:`Null ~some:(fun value -> `String value)
                build.commit_source );
            ( "binary_commit",
              Option.fold ~none:`Null ~some:(fun value -> `String value)
                build.binary_commit );
            ( "repo_head_commit",
              Option.fold ~none:`Null ~some:(fun value -> `String value)
                build.repo_head_commit );
            ("started_at", `String build.started_at);
            ("uptime_seconds", `Int build.uptime_seconds);
          ] );
      ( "endpoints",
        `Assoc
          [
            ("mcp", `String (base_url ^ "/mcp"));
            ("health", `String (base_url ^ Server_health_paths.health));
            ("dashboard", `String (base_url ^ Dashboard_link.under_root));
          ] );
      ("transport", Transport_read_model.agent_card_transports_json ~host ~port);
      ( "capabilities",
        `Assoc
          [
            ("workspace", `Bool true);
            ("task_backlog", `Bool true);
            ("keeper_runtime", `Bool true);
            ("dashboard", `Bool true);
          ] );
    ]

(* /health probe building blocks (path diagnostics, uptime, protocol
   negotiation, GC counters) extracted to
   [Server_routes_http_runtime_health_helpers] (godfile decomp). *)
let health_path_diagnostics = Server_routes_http_runtime_health_helpers.health_path_diagnostics
let health_uptime_secs = Server_routes_http_runtime_health_helpers.health_uptime_secs
let health_uptime_string = Server_routes_http_runtime_health_helpers.health_uptime_string
let protocol_json = Server_routes_http_runtime_health_helpers.protocol_json
let quick_gc_json = Server_routes_http_runtime_health_helpers.quick_gc_json
let process_memory_json = Server_routes_http_runtime_health_helpers.process_memory_json
let scheduler_json = Server_routes_http_runtime_health_helpers.scheduler_json

type health_file_stat = {
  hf_dev : int;
  hf_ino : int;
  hf_size : int;
  hf_mtime : float;
  hf_ctime : float;
}

let equal_health_file_stat a b =
  a.hf_dev = b.hf_dev
  && a.hf_ino = b.hf_ino
  && a.hf_size = b.hf_size
  && Float.equal a.hf_mtime b.hf_mtime
  && Float.equal a.hf_ctime b.hf_ctime

let health_stat_regular_opt path =
  try
    let st = Unix.stat path in
    if st.Unix.st_kind = Unix.S_REG then
      Some
        { hf_dev = st.st_dev
        ; hf_ino = st.st_ino
        ; hf_size = st.st_size
        ; hf_mtime = st.st_mtime
        ; hf_ctime = st.st_ctime
        }
    else None
  with Unix.Unix_error _ | Sys_error _ -> None

let health_stat_is_settled ~now st =
  now -. st.hf_mtime >= 0.05 && now -. st.hf_ctime >= 0.05

type cached_dashboard_surface_status = {
  ds_assets_dir : string option;
  ds_index_path : string;
  ds_index_stat : health_file_stat;
  ds_stamp_path : string option;
  ds_stamp_stat : health_file_stat option;
  ds_identity_stats : (string * health_file_stat option) list;
  ds_json : Yojson.Safe.t;
}

let dashboard_surface_status_cache_mu = Stdlib.Mutex.create ()
let dashboard_surface_status_cache : cached_dashboard_surface_status option ref = ref None

let equal_opt_health_stat a b =
  match a, b with
  | None, None -> true
  | Some x, Some y -> equal_health_file_stat x y
  | Some _, None | None, Some _ -> false

let cached_dashboard_surface_status_json () =
  let assets_dir = (Host_config.from_env ()).assets_dir in
  let now = Time_compat.now () in
  let identity_paths =
    match Installed_dashboard.current () with
    | Installed_dashboard.Bound binding -> Installed_dashboard.identity_paths binding
    | Installed_dashboard.Not_installed | Installed_dashboard.Unavailable _ -> []
  in
  let identity_stats () =
    List.map (fun path -> path, health_stat_regular_opt path) identity_paths
  in
  let stat_opt_of_path = function
    | Some p -> health_stat_regular_opt p
    | None -> None
  in
  let opt_stat_settled ~now = function
    | None -> true
    | Some st -> health_stat_is_settled ~now st
  in
  let hit =
    match
      Stdlib.Mutex.protect dashboard_surface_status_cache_mu (fun () ->
        !dashboard_surface_status_cache)
    with
    | Some cached when Option.equal String.equal cached.ds_assets_dir assets_dir ->
      let idx_st = health_stat_regular_opt cached.ds_index_path in
      let stamp_st = stat_opt_of_path cached.ds_stamp_path in
      (match idx_st with
       | Some st
         when equal_health_file_stat st cached.ds_index_stat
              && health_stat_is_settled ~now st
              && equal_opt_health_stat stamp_st cached.ds_stamp_stat
              && opt_stat_settled ~now stamp_st
              && List.equal
                   (fun (path_a, a) (path_b, b) ->
                      String.equal path_a path_b && equal_opt_health_stat a b)
                   (identity_stats ())
                   cached.ds_identity_stats ->
         Some cached.ds_json
       | Some _ | None -> None)
    | Some _ | None -> None
  in
  match hit with
  | Some json -> json
  | None ->
    let json = Web_dashboard.surface_status_json () in
    let status_is_ok =
      match Json_util.assoc_string_opt "status" json with
      | Some "ok" -> true
      | Some _ | None -> false
    in
    let index_path =
      Option.map (fun root -> Filename.concat root "index.html")
        (Json_util.assoc_string_opt "dashboard_asset_root" json)
    in
    let stamp_path = Json_util.assoc_string_opt "build_stamp_path" json in
    let idx_st = stat_opt_of_path index_path in
    let stamp_st = stat_opt_of_path stamp_path in
    let identity_st = identity_stats () in
    let now_after = Time_compat.now () in
    let opt_present_and_settled path st =
      match path, st with
      | None, None -> true
      | Some _, Some stat -> health_stat_is_settled ~now:now_after stat
      | Some _, None | None, Some _ -> false
    in
    (match index_path, idx_st with
     | Some idx_path, Some idx_stat
       when status_is_ok
            && health_stat_is_settled ~now:now_after idx_stat
            && opt_present_and_settled stamp_path stamp_st
            && List.for_all
                 (fun (path, st) -> opt_present_and_settled (Some path) st)
                 identity_st ->
       Stdlib.Mutex.protect dashboard_surface_status_cache_mu (fun () ->
         dashboard_surface_status_cache :=
           Some
             { ds_assets_dir = assets_dir
             ; ds_index_path = idx_path
             ; ds_index_stat = idx_stat
             ; ds_stamp_path = stamp_path
             ; ds_stamp_stat = stamp_st
             ; ds_identity_stats = identity_st
             ; ds_json = json
             })
     | Some _, Some _ | Some _, None | None, Some _ | None, None ->
       Stdlib.Mutex.protect dashboard_surface_status_cache_mu (fun () ->
         dashboard_surface_status_cache := None));
    json

let otel_health_json () =
  let enabled = Otel_config.enabled () in
  let degraded = Otel_spans.is_exporter_degraded () in
  let exporter_active = Otel_spans.is_exporter_active () in
  let status =
    if not enabled
    then "disabled"
    else if degraded
    then "degraded"
    else if exporter_active
    then "ok"
    else "inactive"
  in
  `Assoc
    [ "enabled", `Bool enabled
    ; "status", `String status
    ; ( "endpoint"
      , match Otel_config.endpoint () with
        | Some endpoint -> `String endpoint
        | None -> `Null )
    ; "service_name", `String (Otel_config.service_name ())
    ; "exporter_active", `Bool exporter_active
    ; "exporter_degraded", `Bool degraded
    ; "consecutive_failures", `Int (Otel_spans.consecutive_failures ())
    ; ( "last_successful_export_unix",
        Json_util.float_opt_to_json (Otel_spans.last_successful_export ()) )
    ; ( "last_degradation_error",
        Json_util.string_opt_to_json (Otel_spans.last_degradation_error ()) )
    ]
;;

let schedule_runner_status_json () =
  Server_schedule_runner_policy.status_json
    ~now:(Time_compat.now ())
    (Schedule_runner_status.snapshot ())
;;

let measure_health_phase timing phase f =
  match timing with
  | None -> f ()
  | Some timing -> Server_timing.measure timing phase f

(* The [protocol.listener] label of a health body: the ALPN identifier of the
   protocol the request came on. *)
let listener_of_protocol = function
  | Transport_metrics.H1 -> Server_tls_material.alpn_http1
  | Transport_metrics.H2 -> Server_tls_material.alpn_h2

let default_listener = listener_of_protocol Transport_metrics.H1

let default_auth_methods_json () =
  Server_health_public.auth_methods_to_json
    Server_health_public.default_auth_methods
;;

let make_health_probe_json ?timing ~listener ~request_authority request =
  let uptime_secs = health_uptime_secs () in
  let build =
    measure_health_phase timing Server_timing.Health_build_identity Build_identity.current
  in
  let path_diagnostics =
    measure_health_phase timing Server_timing.Health_paths health_path_diagnostics
  in
  Tool_args.ok_assoc
    [
      ("server", `String "masc");
      ("version", `String build.release_version);
      (Server_health_public.auth_methods_field, default_auth_methods_json ());
      ("release_version", `String build.release_version);
      ("build", Build_identity.to_yojson build);
      ("health_detail", `String "probe");
      ("full_health_url", `String Server_health_paths.full);
      ("protocol", protocol_json ~listener);
      ("transport", transport_json ~request_authority request);
      ("http_listener", Transport_metrics.http_listener_json ());
      ("https_listener", Https_listener_metrics.json ());
      ("paths", Server_base_path_diagnostics.to_yojson path_diagnostics);
      ("otel", otel_health_json ());
      ("uptime", `String (health_uptime_string uptime_secs));
      ("sse_clients", `Int (Sse.client_count ()));
      ("startup", Server_startup_state.to_yojson ());
      ("schedule_runner", schedule_runner_status_json ());
      ("runtime_startup_degradation", Runtime.startup_report_to_yojson ());
      ("dashboard_surface",
       measure_health_phase timing Server_timing.Health_dashboard_surface
         cached_dashboard_surface_status_json);
      ("subsystems", Subsystem_health.to_yojson ());
      ("logs", Log.Ring.summary_json ());
      ("gc", quick_gc_json ());
      ("process_memory", process_memory_json ());
      ("scheduler", scheduler_json ());
      ("auxiliary_startup", Server_auxiliary_startup.to_yojson Server_auxiliary_startup.global);
      ("rocq_source_observation", Server_rocq_source_events.health_json ());
    ]

(* Keeper fleet scan / paused-keeper diagnostics / phase counts / fleet safety
   extracted to [Server_routes_http_runtime_fleet_scan] (godfile decomp). *)
include Server_routes_http_runtime_fleet_scan
(* Fleet-level health field helpers extracted to
   [Server_routes_http_runtime_health_fleet] (godfile decomp). *)
include Server_routes_http_runtime_health_fleet

(* One section of the full health response. A section that raises says so in
   its own place, and the others still answer. [timings] keeps how long each
   section took, newest first. *)
let compute_section ~name ~timings f =
  let started = Unix.gettimeofday () in
  let note_duration () =
    let elapsed_ms = max 0 (int_of_float ((Unix.gettimeofday () -. started) *. 1000.)) in
    timings := (name, elapsed_ms) :: !timings
  in
  match f () with
  | section ->
    note_duration ();
    section
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception exn ->
    note_duration ();
    `Assoc
      [ "component", `String name
      ; "status", `String "error"
      ; "error", `String (Printexc.to_string exn)
      ]

(* The sections, then the rollup that reads them. A section added to the list
   below reaches [/health?full=1] without being named anywhere else. *)
let make_health_json ?(listener = default_listener) ~request_authority request =
  let timings = ref [] in
  let uptime_secs = health_uptime_secs () in
  let build = Build_identity.current () in
  let keeper_config_errors, keeper_config_probe_error =
    match Keeper_types_profile.keeper_toml_config_errors_result () with
    | Ok errors -> errors, None
    | Error error -> [], Some error
  in
  let keeper_config_unknown_keys =
    match keeper_config_probe_error with
    | Some _ -> []
    | None -> Keeper_types_profile.keeper_toml_unknown_keys ()
  in
  let keeper_config_unknown_key_count =
    List.fold_left
      (fun acc (entry : Keeper_types_profile.keeper_toml_unknown_keys) ->
        acc + List.length entry.unknown_keys)
      0
      keeper_config_unknown_keys
  in
  let keeper_config_error_count = List.length keeper_config_errors in
  let keeper_config_schema_blocking =
    keeper_config_error_count > 0
    || Option.is_some keeper_config_probe_error
    || keeper_config_unknown_key_count > 0
  in
  let keeper_config_schema_terminal_reason =
    if keeper_config_error_count > 0 then "config_invalid"
    else if Option.is_some keeper_config_probe_error then "config_probe_failed"
    else if keeper_config_unknown_key_count > 0 then "config_unknown_keys"
    else "none"
  in
  let key_paused_keepers = "paused_keepers" in
  let path_diagnostics = health_path_diagnostics () in
  let base_path = runtime_base_path_opt () in
  let phase_snapshot = keeper_phase_snapshot ?base_path () in
  let phase_counts = phase_snapshot.counts in
  let keeper_fibers = phase_counts.running in
  let server_state = current_server_state_opt () in
  let keeper_identity_drift_json =
    compute_section ~name:"keeper_identity_drift" ~timings
      (fun () ->
        match server_state with
        | Some state ->
          keeper_identity_drift_health_json (Mcp_server.workspace_config state)
        | None ->
          `Assoc
            [
              ("schema", `String "masc.keeper_identity_drift.v1");
              ("status", `String "snapshot_not_ready");
              ("blocking", `Bool false);
              ("terminal_reason", `String "snapshot_not_ready");
              ("operator_action_required", `Bool false);
              ("configured_keeper_count", `Int 0);
              ("configured_keeper_names", `List []);
              ("materializable_configured_keeper_count", `Int 0);
              ("materializable_configured_keeper_names", `List []);
              ("persisted_meta_names", `List []);
              ("configured_without_meta_count", `Int 0);
              ("configured_without_meta_names", `List []);
              ("meta_without_config_count", `Int 0);
              ("meta_without_config_names", `List []);
              ("next_action", `String "none");
            ])
  in
  let publication_recovery_activation_json =
    compute_section
      ~name:"publication_recovery_activation"
      ~timings
      (fun () ->
        match server_state with
        | None ->
          `Assoc
            [ "status", `String "unavailable"
            ; "operator_action_required", `Bool false
            ; "reason", `String "server_state_not_ready"
            ]
        | Some state ->
          let workspace_scope = Mcp_server.workspace_scope state in
          workspace_scope
          |> Mcp_server.workspace_scope_publication_recovery_snapshot
          |> Mcp_server.publication_recovery_snapshot_to_health_yojson)
  in
  let keeper_owner_json =
    compute_section ~name:"keeper_owner" ~timings
      keeper_owner_health_json
  in
  let board_event_collection_json =
    compute_section ~name:"keeper_board_event_collection" ~timings
      keeper_board_event_collection_health_json
  in
  let keeper_hitl_gate_json =
    compute_section ~name:"keeper_hitl_gate" ~timings
      keeper_hitl_gate_health_json
  in
  (* One read of each keeper meta file, shared by the paused-keepers,
     execution and fleet-safety sections. It is taken right before the
     event-queue section, which discovers the queue-holding Keepers again:
     the owner set and that discovery stay adjacent. The paused and autoboot
     answers are therefore read after the owner and board-event sections
     above; a meta change in between shows in these sections and not in
     those, for one response. The reaction-ledger projection below shares
     this execution snapshot after the adjacent event-queue read. *)
  let fleet_reading =
    Option.map
      (fun state ->
        let reading = read_keeper_metas (Mcp_server.workspace_config state) in
        reading, keeper_fleet_meta_scan reading)
      server_state
  in
  let meta_reading = Option.map fst fleet_reading in
  let paused_scan, bootable_names, autoboot_scan =
    match fleet_reading with
    | Some (_, scan) -> scan.paused_scan, scan.bootable_names, scan.autoboot_scan
    | None -> empty_paused_keeper_scan, [], empty_autoboot_keeper_scan
  in
  let paused_keepers_json =
    compute_section ~name:"paused_keepers" ~timings
      (fun () ->
        paused_keepers_health_json_of_scan
          ~registry_paused_names:(registry_paused_keeper_names ())
          paused_scan)
  in
  let execution_snapshot =
    match meta_reading with
    | Some reading -> keeper_execution_snapshot reading
    | None -> empty_keeper_execution_snapshot
  in
  let keeper_event_queue_json =
    compute_section ~name:"keeper_event_queue" ~timings
      (fun () ->
        keeper_event_queue_health_json ~execution_snapshot ())
  in
  let reaction_ledger_json =
    compute_section ~name:"keeper_reaction_ledger" ~timings
      (fun () -> keeper_reaction_ledger_health_json ~execution_snapshot ())
  in
  let keeper_waiting_inventory_json =
    compute_section ~name:"keeper_waiting_inventory" ~timings
      (fun () ->
        match server_state with
        | Some state ->
          Server_keeper_waiting_inventory.health_json
            (Mcp_server.workspace_config state)
        | None ->
          Server_keeper_waiting_inventory.health_placeholder ~status:Health_status.Unavailable)
  in
  let typesafeai_json =
    compute_section ~name:"typesafeai" ~timings Server_typesafeai_health.health_json
  in
  let fd_accountant_json =
    compute_section ~name:"fd_accountant" ~timings fd_accountant_snapshot_json
  in
  let provider_connection_cache_json =
    compute_section ~name:"provider_connection_cache" ~timings
      provider_connection_cache_json
  in
  let disk_observation_json =
    compute_section ~name:"disk_observation" ~timings (fun () ->
      Keeper_disk_pressure.snapshot_json
        ~masc_root:path_diagnostics.effective_masc_root
        ())
  in
  let keeper_fleet_safety =
    compute_section ~name:"keeper_fleet_safety" ~timings
      (fun () ->
        keeper_fleet_safety_health_json
          ~meta_reading
          ~bootable_names
          ~autoboot_scan
          ~phase_snapshot
          ~execution_snapshot
          ?base_path
          ~phase_counts
          ~paused_keepers_json
          ())
  in
  let skill_catalog_json =
    compute_section ~name:"skill_catalog" ~timings (fun () ->
      Server_skill_catalog_health.to_yojson
        (match base_path with
         | Some base_path -> Server_skill_snapshot_runtime.lookup ~base_path
         | None -> Ok Server_skill_snapshot_runtime.Uninitialized))
  in
  let dashboard_bundle_json =
    compute_section ~name:"dashboard_bundle" ~timings (fun () ->
      Server_dashboard_bundle_health.to_yojson
        (Web_dashboard.load_dashboard_asset
           Server_dashboard_bundle_health.page))
  in
  let keeper_config_operator_action_required = keeper_config_schema_blocking in
  (* The Memory writers' rows (RFC librarian-call-only-proposes §12.3), read
     from what each writer holds now. *)
  let librarian_json =
    compute_section ~name:"librarian" ~timings (fun () ->
      match server_state with
      | None -> `Assoc ["status", `String "snapshot_not_ready";
          "operator_action_required", `Bool false]
      | Some state ->
        Keeper_memory_writer_health.section_json ~config:(Mcp_server.workspace_config state))
  in
  (* The sections come first and the rollup reads them, rather than the rollup
     being handed the eight it used to name. The rollup fields are
     appended after, so the payload's key order is unchanged. *)
  let sections = [
    ("server", `String "masc");
    ("version", `String build.release_version);
    (Server_health_public.auth_methods_field, default_auth_methods_json ());
    ("release_version", `String build.release_version);
    ("build", Build_identity.to_yojson build);
    ("health_detail", `String "full");
    ("protocol", protocol_json ~listener);
    ("transport", transport_json ~request_authority request);
    ("http_listener", Transport_metrics.http_listener_json ());
    ("https_listener", Https_listener_metrics.json ());
    ("paths", Server_base_path_diagnostics.to_yojson path_diagnostics);
    ("otel", otel_health_json ());
    ( "runtime_truth"
    , runtime_truth_json ~build ~path_diagnostics ~keeper_fibers
        ~fd_accountant:fd_accountant_json );
    ("uptime", `String (health_uptime_string uptime_secs));
    ("sse_clients", `Int (Sse.client_count ()));
    ("startup", Server_startup_state.to_yojson ());
    ("schedule_runner", schedule_runner_status_json ());
    ("runtime_startup_degradation", Runtime.startup_report_to_yojson ());
    ("dashboard_surface", Web_dashboard.surface_status_json ());
    ("subsystems", Subsystem_health.to_yojson ());
    ("auxiliary_startup", Server_auxiliary_startup.to_yojson Server_auxiliary_startup.global);
    ("rocq_source_observation", Server_rocq_source_events.health_json ());
    (* Server log visibility belongs on the first health probe too.  Keep the
       payload cheap and redacted: only ring counters, latest metadata, and
       file-sink state are exposed here; full log rows stay behind the
       dashboard logs API. *)
    ("logs", Log.Ring.summary_json ());
    ("gc", quick_gc_json ());
    ("process_memory", process_memory_json ());
    ("scheduler", scheduler_json ());
    ("keeper_fibers", `Int keeper_fibers);
    ( "fd_observation"
    , Keeper_fd_pressure.runtime_state_json ~active_keepers:keeper_fibers
        () );
    ("fd_accountant", fd_accountant_json);
    ("provider_connection_cache", provider_connection_cache_json);
    ("disk_observation", disk_observation_json);
    ("keeper_fleet_safety", keeper_fleet_safety);
    ("keeper_identity_drift", keeper_identity_drift_json);
    ("librarian", librarian_json);
    ("publication_recovery_activation", publication_recovery_activation_json);
    ("keeper_reaction_ledger", reaction_ledger_json);
    ("keeper_owner", keeper_owner_json);
    ("keeper_board_event_collection", board_event_collection_json);
    ("keeper_hitl_gate", keeper_hitl_gate_json);
    ("keeper_event_queue", keeper_event_queue_json);
    ("keeper_waiting_inventory", keeper_waiting_inventory_json);
    ("typesafeai", typesafeai_json);
    ( "keeper_terminal_effect_policy"
    , Keeper_terminal_effect_policy.matrix_to_yojson () );
    ( "keeper_observability_artifacts"
    , Keeper_observability_artifact_registry.to_yojson () );
    ("skill_catalog", skill_catalog_json);
    ("dashboard_bundle", dashboard_bundle_json);
    (* Paused-keeper visibility: a keeper with [meta.paused = true] does not
       run turns and may no longer have a live registry entry. Operators still
       need a durable count and the typed pause cause. *)
    (key_paused_keepers, paused_keepers_json);
    ("keeper_config_error_count",
     `Int keeper_config_error_count);
    ( "keeper_config_errors",
      `List
        (List.map Keeper_types_profile.keeper_toml_config_error_to_json
           keeper_config_errors) );
    ( "keeper_config_probe_error",
      Json_util.option_to_yojson
        Keeper_types_profile.keeper_config_probe_error_to_json
        keeper_config_probe_error );
    ( "keeper_config_unknown_key_count",
      `Int keeper_config_unknown_key_count );
    ( "keeper_config_unknown_keys",
      `List
        (List.map Keeper_types_profile.keeper_toml_unknown_keys_to_json
           keeper_config_unknown_keys) );
    ( "keeper_config_schema_status",
      `String (if keeper_config_schema_blocking then "blocked" else "ok") );
    ( "keeper_config_schema_blocking",
      `Bool keeper_config_schema_blocking );
    ( "keeper_config_schema_terminal_reason",
      `String keeper_config_schema_terminal_reason );
    ( "keeper_config_operator_action_required",
      `Bool keeper_config_operator_action_required );

  ]
  in
  let rollup =
    Server_health_rollup.operator_summary
      ~sections
      ~keeper_config_schema_status:
        (if keeper_config_schema_blocking then "blocked" else "ok")
      ~keeper_config_schema_blocking
      ~keeper_config_schema_terminal_reason
      ~keeper_config_operator_action_required
  in
  let string_list reasons = `List (List.map (fun reason -> `String reason) reasons) in
  let section_timing (name, ms) = `Assoc [ ("name", `String name); ("ms", `Int ms) ] in
  Tool_args.ok_assoc
    (sections
     @ [
      ("capabilities", Server_health_public.capabilities_json);
      ( "overall_status"
      , `String (Health_status.to_string rollup.Server_health_rollup.overall_status) );
      ( "operator_action_required",
        `Bool rollup.Server_health_rollup.operator_action_required );
      ( "operator_action_reasons",
        string_list rollup.Server_health_rollup.operator_action_reasons );
      ( "operator_actions",
        `List (List.map Operator_action_reason.to_json rollup.Server_health_rollup.operator_actions) );
      ( "overall_status_reasons",
        string_list rollup.Server_health_rollup.overall_status_reasons );
      ("section_timings", `List (List.rev_map section_timing !timings));
    ])

let full_health_requested request =
  Server_utils.bool_query_param request "full" ~default:false

let make_health_response_json ?timing ?(listener = default_listener) ~request_authority
    request =
  measure_health_phase timing Server_timing.Health_response (fun () ->
    if full_health_requested request
    then
      (* It reads every Keeper's files, so it belongs on a pool worker. *)
      Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
        make_health_json ~listener ~request_authority request)
    else make_health_probe_json ?timing ~listener ~request_authority request)

let make_health_response_body ?listener ~request_authority request =
  let timing = Server_timing.create () in
  let json = make_health_response_json ~timing ?listener ~request_authority request in
  let body =
    Server_timing.measure timing Server_timing.Json_serialize (fun () ->
      Yojson.Safe.to_string json)
  in
  body, Server_timing.extra_header timing

(* The readiness both [/health/ready] and the public body of [/health] say:
   a published state and the startup flag, read once. *)
let public_readiness () =
  let ready = Option.is_some (ready_server_state ()) in
  ready, (Server_startup_state.snapshot ()).phase
;;

let liveness_prepared =
  Server_cached_read_http.prepare_json Server_health_public.liveness_json
;;

let public_health_prepared_cache_mu = Stdlib.Mutex.create ()
let public_health_prepared_cache :
    (bool * Server_startup_state.phase, Server_cached_read_http.prepared_http) Hashtbl.t =
  Hashtbl.create 8
let public_health_prepared_cache_max = 32

let public_health_prepared ~ready ~phase =
  let key = ready, phase in
  match
    Stdlib.Mutex.protect public_health_prepared_cache_mu (fun () ->
      Hashtbl.find_opt public_health_prepared_cache key)
  with
  | Some prepared -> prepared
  | None ->
    let prepared =
      Server_cached_read_http.prepare_json
        (Server_health_public.health_json ~ready ~phase ())
    in
    Stdlib.Mutex.protect public_health_prepared_cache_mu (fun () ->
      if Hashtbl.length public_health_prepared_cache >= public_health_prepared_cache_max
         && not (Hashtbl.mem public_health_prepared_cache key)
      then Hashtbl.clear public_health_prepared_cache;
      Hashtbl.replace public_health_prepared_cache key prepared);
    prepared
;;

let readiness_prepared_cache_mu = Stdlib.Mutex.create ()
let readiness_prepared_cache :
    ( bool * Server_startup_state.phase * Startup_progress.step
    , Server_cached_read_http.prepared_http )
    Hashtbl.t =
  Hashtbl.create 8
let readiness_prepared_cache_max = 32

(* The body of a server that is not ready names the boot step, so the step is
   part of the key: a body prepared for one step is never sent for another. *)
let readiness_prepared ~ready ~phase ~step =
  let key = ready, phase, step in
  match
    Stdlib.Mutex.protect readiness_prepared_cache_mu (fun () ->
      Hashtbl.find_opt readiness_prepared_cache key)
  with
  | Some prepared -> prepared
  | None ->
    let prepared =
      Server_cached_read_http.prepare_json
        (Server_health_public.readiness_json ~ready ~phase ~step)
    in
    Stdlib.Mutex.protect readiness_prepared_cache_mu (fun () ->
      if Hashtbl.length readiness_prepared_cache >= readiness_prepared_cache_max
         && not (Hashtbl.mem readiness_prepared_cache key)
      then Hashtbl.clear readiness_prepared_cache;
      Hashtbl.replace readiness_prepared_cache key prepared);
    prepared
;;

let patch_multi_account_health_json ~auth_methods_json json =
  let account_mode =
    `String (Masc_domain.account_mode_label Masc_domain.Multi_account)
  in
  match json with
  | `Assoc fields ->
    let without_overridden =
      List.filter
        (fun (k, _) ->
          not (String.equal k "account_mode")
          && not (String.equal k Server_health_public.auth_methods_field))
        fields
    in
    `Assoc
      (( "account_mode", account_mode )
       :: ( Server_health_public.auth_methods_field, auth_methods_json )
       :: without_overridden)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> json
;;

let multi_account_public_health_json ~auth_methods_json =
  `Assoc
    [ Server_health_public.server_field, `String Server_health_public.server_name
    ; Server_health_public.version_field, `String Build_version.current
    ; "account_mode", `String (Masc_domain.account_mode_label Masc_domain.Multi_account)
    ; Server_health_public.auth_methods_field, auth_methods_json
    ]
;;

let serve_multi_account_health ~zone ~now_ms ~auth_methods_json request reqd =
  let respond_public () =
    Http.Response.json_value
      (multi_account_public_health_json ~auth_methods_json)
      reqd
  in
  let full = full_health_requested request in
  match Server_request_authority.current () with
  | None ->
    if full then Http.Response.internal_error "the request has no admitted authority" reqd
    else respond_public ()
  | Some request_authority ->
    let gate_req = Server_auth_gate_wrappers.gate_request ~request_authority request in
    (match Authz_zone.read zone with
     | Error uncertain ->
       if full
          || gate_req.Auth_gate.credentials.authorization <> []
          || gate_req.Auth_gate.credentials.internal_token <> []
          || gate_req.Auth_gate.credentials.session_cookies <> []
          || gate_req.Auth_gate.credentials.query_credential
       then Server_auth_context.respond reqd (Login_routes.zone_uncertain uncertain)
       else respond_public ()
     | Ok trusted ->
       let listener = listener_of_protocol (Http_reqd.protocol reqd) in
       let respond_authenticated () =
         let timing = Server_timing.create () in
         let json =
           make_health_response_json ~timing ~listener ~request_authority request
           |> patch_multi_account_health_json ~auth_methods_json
         in
         let body =
           Server_timing.measure timing Server_timing.Json_serialize (fun () ->
             Yojson.Safe.to_string json)
         in
         Http.Response.json
           ~extra_headers:(Server_timing.extra_header timing)
           ~request
           body
           reqd
       in
       if full then
         (match Auth_gate.decide trusted ~now_ms (Route_access.Permission Masc_domain.CanAdmin) gate_req with
          | Error reason ->
            Server_auth_context.respond reqd (Server_auth_context.gate_error_answer reason)
          | Ok (Auth_gate.Anonymous | Auth_gate.Judged_by_route) ->
            Server_auth_context.respond
              reqd
              (Server_auth_context.gate_error_answer Auth_gate.Credential_required)
          | Ok (Auth_gate.Authenticated _) ->
            (match current_server_state_opt () with
             | None -> Server_auth_gate_wrappers.respond_engine_starting reqd
             | Some _ -> respond_authenticated ()))
       else
         (match Auth_gate.decide trusted ~now_ms Route_access.Always_public gate_req with
          | Error reason ->
            Server_auth_context.respond reqd (Server_auth_context.gate_error_answer reason)
          | Ok (Auth_gate.Anonymous | Auth_gate.Judged_by_route) -> respond_public ()
          | Ok (Auth_gate.Authenticated _) ->
            (match Auth_gate.decide trusted ~now_ms Route_access.Read_auth gate_req with
             | Error reason ->
               Server_auth_context.respond reqd (Server_auth_context.gate_error_answer reason)
             | Ok (Auth_gate.Anonymous | Auth_gate.Judged_by_route) ->
               Server_auth_context.respond
                 reqd
                 (Server_auth_context.gate_error_answer Auth_gate.Credential_required)
             | Ok (Auth_gate.Authenticated _) ->
               (match current_server_state_opt () with
                | None -> respond_public ()
                | Some _ -> respond_authenticated ()))))
;;

let multi_account_health_handler ~base_path ~(login : Login_routes.t) request reqd =
  let auth_methods_json =
    Server_health_public.auth_methods_to_json
      { Server_health_public.google = Option.is_some login.google
      ; github = Option.is_some login.github
      ; local_operator = Login_routes.local_operator_available login ~base_path
      }
  in
  let now_ms = int_of_float (Ptime.to_float_s (login.now ()) *. 1000.) in
  serve_multi_account_health ~zone:login.zone ~now_ms ~auth_methods_json request reqd
;;

let health_handler request reqd =
  match Runtime_account_access.current_multi_account_zone () with
  | Some (zone, now_ms) ->
    let auth_methods_json = default_auth_methods_json () in
    serve_multi_account_health ~zone ~now_ms:(now_ms ()) ~auth_methods_json request reqd
  | None ->
    let ready, phase = public_readiness () in
    let prepared = public_health_prepared ~ready ~phase in
    Server_cached_read_http.respond_prepared ~request reqd prepared
;;

(* The two sibling probes answer everyone with no
   judgment of the requester, so a field added to either body is public. The
   readiness probe says the boot step while the server is not ready: one of
   the fixed words of [Startup_progress.step_to_string], so [masc restart]
   can show what a slow start is doing. *)

(** Liveness probe: responds 200 as soon as the HTTP accept loop is running.
    Does not depend on server_state initialization.
    Kubernetes/Railway liveness probe target. *)
let liveness_handler request reqd =
  Server_cached_read_http.respond_prepared ~request reqd liveness_prepared
;;

(** Readiness probe: responds 200 only after the startup barrier and state publication. *)
let readiness_handler request reqd =
  let ready, phase = public_readiness () in
  let prepared =
    readiness_prepared ~ready ~phase ~step:(Startup_progress.current_step ())
  in
  if ready then
    Server_cached_read_http.respond_prepared ~request reqd prepared
  else
    Server_cached_read_http.respond_prepared_status
      ~status:`Service_unavailable ~extra_headers:Server_auth.not_initialized_headers
      ~request reqd prepared
;;

let board_comment_request_of_query ~offset ~limit =
  let open Result.Syntax in
  let integer_field name = function
    | None -> Ok None
    | Some raw ->
      (match int_of_string_opt raw with
       | Some value -> Ok (Some value)
       | None -> Error (Printf.sprintf "%s must be an integer" name))
  in
  let error message =
    Server_refusal.json
      ~code:Server_refusal.Code.(Shared_board Invalid_board_comment_page)
      message
  in
  let parsed =
    let* offset = integer_field "comment_offset" offset in
    let* limit = integer_field "comment_limit" limit in
    let fields =
      List.filter_map Fun.id
        [ Option.map (fun value -> "comment_offset", `Int value) offset
        ; Option.map (fun value -> "comment_limit", `Int value) limit
        ]
    in
    match Board.Comment_page.request_of_args (`Assoc fields) with
    | Ok request -> Ok request
    | Error detail ->
      Error (Board.Comment_page.request_error_to_string detail)
  in
  Result.map_error error parsed
;;

let default_board_comment_request =
  match board_comment_request_of_query ~offset:None ~limit:None with
  | Ok request -> request
  | Error detail ->
    invalid_arg
      ("Board comment page default is invalid: " ^ Yojson.Safe.to_string detail)
;;

module Comment_id_map = Map.Make (String)
module Comment_id_set = Set.Make (String)

(* Resolve every displayed reply's ancestry in the already-read thread. The
   companion context may include rows outside the numeric page; the original
   comments/page contract stays unchanged for clients that only page rows. *)
let board_comment_context ~focused_comment comments selected =
  let by_id =
    List.fold_left
      (fun acc (comment : Board.comment) ->
        Comment_id_map.add (Board.Comment_id.to_string comment.id) comment acc)
      Comment_id_map.empty
      comments
  in
  let rec include_id included id =
    if Comment_id_set.mem id included then included
    else
      let included = Comment_id_set.add id included in
      match Comment_id_map.find_opt id by_id with
      | None -> included
      | Some comment ->
        (match comment.parent_id with
         | None -> included
         | Some parent -> include_id included (Board.Comment_id.to_string parent))
  in
  let included =
    List.fold_left
      (fun acc (comment : Board.comment) ->
        include_id acc (Board.Comment_id.to_string comment.id))
      Comment_id_set.empty
      selected
  in
  let included =
    match focused_comment with
    | None -> included
    | Some id -> include_id included id
  in
  List.filter
    (fun (comment : Board.comment) ->
      Comment_id_set.mem (Board.Comment_id.to_string comment.id) included)
    comments

let board_post_detail_json ~reader ?(comment_request = default_board_comment_request) ?focused_comment ~config ~voter
    ~reaction_actor ~response_format ~post_id () =
  match Board_dispatch.get_post_and_comments ~reader ~post_id with
  | Error err ->
      let status = match err with
        | Board.Io_error _ -> `Service_unavailable
        | Board.Invalid_id _ | Board.Post_not_found _ | Board.Comment_not_found _
        | Board.Validation_error _ | Board.Already_voted _ | Board.Already_exists _
        | Board.Unauthorized _ | Board.Recipient_lookup_failed _ -> `Not_found
      in
      (status, Yojson.Safe.to_string
         (`Assoc ["error", `String (Board_tool.board_error_to_string err)]))
  | Ok (post, comments) ->
      let _, comment_positions =
        List.fold_left
          (fun (offset, acc) (comment : Board.comment) ->
            offset + 1,
            Comment_id_map.add (Board.Comment_id.to_string comment.id) offset acc)
          (0, Comment_id_map.empty)
          comments
      in
      let comment_revision =
        `List (List.map (fun (comment : Board.comment) ->
            `List [ `String (Board.Comment_id.to_string comment.id)
                  ; (match comment.parent_id with
                     | None -> `Null
                     | Some parent -> `String (Board.Comment_id.to_string parent)) ]) comments)
        |> Yojson.Safe.to_string |> Agent_core_sha256.digest_string |> Agent_core_sha256.to_hex in
      let author = Board.Agent_id.to_string post.author in
      let author_karma = Board_dispatch.get_agent_karma ~reader ~agent_name:author in
      match
        Board.Comment_page.select
          ~comment_id_of:(fun (comment : Board.comment) ->
            Some (Board.Comment_id.to_string comment.id))
          comment_request comments
      with
      | Board.Comment_page.Offset_out_of_range { requested; total } ->
        ( `Bad_request
        , Yojson.Safe.to_string
            (Server_refusal.json
               ~code:Server_refusal.Code.(Shared_board Invalid_board_comment_page)
               (Printf.sprintf
                  "comment_offset %d is past the end of a thread with %d comments"
                  requested total)) )
      | Board.Comment_page.Comment_not_found { comment_id; _ } ->
        ( `Bad_request
        , Yojson.Safe.to_string
            (Server_refusal.json
               ~code:Server_refusal.Code.(Shared_board Invalid_board_comment_page)
               (Printf.sprintf "comment %s is not in this thread"
                  (Board.Comment_id.to_string comment_id))) )
      | Board.Comment_page.Page page ->
        let context_comments = board_comment_context ~focused_comment comments page.items in
        let comments = page.items in
        let comment_page_json =
          Board.Comment_page.Position.to_yojson
            (Board.Comment_page.Position.of_page page)
        in
        let reaction_targets =
          (Board.Reaction_post, post_id)
          :: List.map
               (fun (comment : Board.comment) ->
                  (Board.Reaction_comment, Board.Comment_id.to_string comment.id))
               context_comments
        in
        let reaction_rows =
          board_reactions_batch ~reader ~targets:reaction_targets ~voter:reaction_actor
        in
        let current_vote_for =
          board_current_vote_lookup ~reader ~voter ~targets:reaction_targets
        in
        let current_vote = current_vote_for (Board.Reaction_post, post_id) in
        let reactions_for = board_reactions_lookup reaction_rows in
        let reactions = reactions_for (Board.Reaction_post, post_id) in
        let post_json =
          board_post_dashboard_json ?current_vote
            ?reactions ~author_karma post
        in
        let comment_json (comment : Board.comment) =
          let comment_id = Board.Comment_id.to_string comment.id in
          let current_vote = current_vote_for (Board.Reaction_comment, comment_id) in
          let reactions = reactions_for (Board.Reaction_comment, comment_id) in
          board_comment_dashboard_json ?current_vote ?reactions comment in
        let context_comment_json (comment : Board.comment) =
          match comment_json comment with
          | `Assoc fields -> `Assoc
              (("thread_offset", `Int (Comment_id_map.find
                  (Board.Comment_id.to_string comment.id) comment_positions)) :: fields)
          | json -> json in
        let page_fields =
          [ "comments", `List (List.map comment_json comments);
            "comment_page", comment_page_json;
            "comment_context", `List (List.map context_comment_json context_comments);
            "comment_revision", `String comment_revision ]
        in
        let json =
          match response_format with
          | Server_board_post_response_format.Flat ->
            (match post_json with
             | `Assoc fields -> `Assoc (fields @ page_fields)
             | _ -> `Assoc (("post", post_json) :: page_fields))
          | Server_board_post_response_format.Nested ->
            `Assoc (("post", post_json) :: page_fields)
        in
        (`OK, Yojson.Safe.to_string json)

let board_sub_board_detail_prefix = "/api/v1/board/sub-boards/"

let board_sub_board_error_status ~fallback = function
  | Board.Io_error _ -> `Service_unavailable
  | Board.Invalid_id _ | Board.Post_not_found _ | Board.Comment_not_found _
  | Board.Validation_error _ | Board.Already_voted _ | Board.Already_exists _
  | Board.Unauthorized _ | Board.Recipient_lookup_failed _ -> fallback

let board_sub_board_detail_json ~reader ~path =
  match extract_path_param ~prefix:board_sub_board_detail_prefix path with
  | None ->
    (`Bad_request, `Assoc [ ("error", `String "sub_board_id is required") ])
  | Some sub_board_id ->
    (match Board_dispatch.get_sub_board ~reader ~sub_board_id with
     | Ok sb -> (`OK, Board.sub_board_to_yojson sb)
     | Error e ->
       ( board_sub_board_error_status ~fallback:`Not_found e,
         `Assoc [ ("error", `String (Board_tool.board_error_to_string e)) ] ))

(** CORS preflight handler *)
let options_handler request reqd =
  let request_authority = Server_request_authority.current_exn () in
  let cors =
    match public_read_cors_origin_opt ~request_authority request with
    | Some origin -> Server_auth.cors_headers origin
    | None -> [ "vary", "Origin" ]
  in
  let headers =
    Httpun.Headers.of_list (("content-length", "0") :: cors)
  in
  let response = Httpun.Response.create ~headers `No_content in
  Http_reqd.respond_with_string reqd response ""
