(** End-to-end TUI GraphQL contract tests for [Query.sandboxes],
    [Query.keeperSandbox], and [Query.dashboardTools].

    Exercises the exact percent-encoded [GET /graphql?query=...] URLs built by
    [Wire_infra.infra_sandboxes_path], [Wire_infra.infra_sandbox_keeper_path],
    and [Wire_runtime.dashboard_tools_path] against live
    [Masc.Graphql_api.handle_query] and decodes the server's JSON responses
    through the TUI ATD decoders. *)

open Masc
module Clock = Masc_tui_core.Clock
module Wire_infra = Masc_tui_protocol.Wire_infra
module Wire_runtime = Masc_tui_protocol.Wire_runtime
module Sandboxes_query = Masc_tui_protocol.Sandboxes_graphql_query
module Keeper_sandbox_query = Masc_tui_protocol.Keeper_sandbox_graphql_query
module Dashboard_tools_query = Masc_tui_protocol.Dashboard_tools_graphql_query

let observed_at = Clock.Mono.of_ns 1_000_000_000L

let ok_or_fail label = function
  | Ok v -> v
  | Error msg -> Alcotest.failf "%s: %s" label msg

let expect_err label = function
  | Ok _ -> Alcotest.failf "%s: expected Error, got Ok" label
  | Error msg -> msg

let temp_dir () =
  let dir = Filename.temp_file "test_tui_graphql_sandboxes_tools_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  try Unix.realpath dir with Unix.Unix_error _ -> dir

let rec mkdir_p path =
  if Sys.file_exists path then ()
  else begin
    mkdir_p (Filename.dirname path);
    try Unix.mkdir path 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ()
  end

let write_file path content =
  mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun ch -> Out_channel.output_string ch content)

let seed_keeper_toml ~base_path ~name ~profile ?remote_endpoint () =
  let path = Config_dir_resolver.keeper_toml_path_for_base_path ~base_path name in
  let ep_line =
    match remote_endpoint with
    | Some ep -> Printf.sprintf "remote_endpoint = %S\n" ep
    | None -> ""
  in
  write_file path
    (Printf.sprintf
       "[keeper]\n\
        activation_mode = \"manual\"\n\
        sandbox_profile = %S\n\
        sandbox_image = \"base\"\n\
        instructions = \"Test keeper.\"\n\
        %s"
       profile ep_line)

let with_workspace f =
  Config_dir_resolver.reset ();
  Graphql_sandboxes.For_testing.clear_caches ();
  Graphql_runtime_tools_usage.For_testing.reset_caches ();
  let base_path = temp_dir () in
  let config = Workspace.default_config base_path in
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  ignore (Workspace.init config ~agent_name:None : string);
  Fun.protect
    ~finally:(fun () ->
      Tool_metrics_store.reset_for_testing ();
      ignore (Workspace.reset config);
      Graphql_sandboxes.For_testing.clear_caches ();
      Graphql_runtime_tools_usage.For_testing.reset_caches ();
      Config_dir_resolver.reset ();
      Fs_compat.clear_fs ();
      Masc_test_deps.cleanup_test_workspace base_path)
    (fun () ->
      Graphql_sandboxes.For_testing.with_server_fleet_reader None (fun () ->
        Graphql_runtime_tools_usage.For_testing.with_published_tools_reader None
          (fun () -> f ~base_path ~config)))

let worker_caller () : Auth_gate.authenticated =
  { (Masc_test_deps.operator_caller ()) with
    Auth_gate.role = Masc_domain.Worker
  ; narrowing = Auth.Unnarrowed
  }

let player_caller () : Auth_gate.authenticated =
  { (Masc_test_deps.operator_caller ()) with
    Auth_gate.role = Masc_domain.Player
  ; narrowing = Auth.Unnarrowed
  }

let exec_get_path ~config ?(caller = Masc_test_deps.operator_caller ())
    ?authz_state path =
  Alcotest.(check bool)
    "GET path uses /graphql?query=" true
    (String.starts_with ~prefix:"/graphql?query=" path);
  Alcotest.(check bool)
    "GET path fits 7500B URL budget" true
    (String.length path <= 7500);
  let uri = Uri.of_string path in
  let query =
    match Uri.get_query_param uri "query" with
    | Some q -> q
    | None -> Alcotest.failf "missing query param in %s" path
  in
  let variables_json =
    Option.map Yojson.Safe.from_string (Uri.get_query_param uri "variables")
  in
  let resp =
    Graphql_api.handle_query ~config ~caller ?authz_state ?variables_json
      ~allow_mutations:false ~query ()
  in
  (match resp.status with
   | `OK -> ()
   | `Bad_request ->
       Alcotest.failf "expected HTTP 200 OK for %s, got 400: %s" path resp.body);
  Yojson.Safe.from_string resp.body

let test_sandboxes_live_roundtrip () =
  with_workspace @@ fun ~base_path ~config ->
  let runtime_path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
  Fs_compat.mkdir_p (Filename.dirname runtime_path);
  Fs_compat.save_file runtime_path "# Empty SSH endpoint catalog\n";
  seed_keeper_toml ~base_path ~name:"dock-1" ~profile:"docker" ();
  seed_keeper_toml ~base_path ~name:"vm-1" ~profile:"microvm" ();
  seed_keeper_toml ~base_path ~name:"ssh-drifter" ~profile:"remote_ssh" ();
  seed_keeper_toml ~base_path ~name:"ssh-unknown-ep" ~profile:"remote_ssh"
    ~remote_endpoint:"unknown-pool" ();
  (* 1. Standalone fleet snapshot -> Sandboxes_fleet_ready *)
  let ready_json = exec_get_path ~config Wire_infra.infra_sandboxes_path in
  (match
     ok_or_fail "decode sandboxes fleet"
       (Wire_infra.decode_sandboxes_fleet_read ~observed_at ready_json)
   with
   | Wire_infra.Sandboxes_fleet_ready snap ->
       Alcotest.(check bool) "docker keeper present" true
         (List.exists
            (fun (d : Wire_infra.docker_keeper) -> String.equal d.keeper "dock-1")
            snap.docker_keepers);
       Alcotest.(check bool) "microvm guest present" true
         (List.exists
            (fun (g : Wire_infra.microvm_guest) -> String.equal g.keeper "vm-1")
            snap.microvm_guests);
       Alcotest.(check bool) "unbound ssh keeper present" true
         (List.exists
            (fun (u : Wire_infra.ssh_unbound_keeper) ->
              String.equal u.keeper "ssh-drifter"
              && u.binding_state = Masc_tui_protocol.Sandboxes_graphql_t.Sb_unbound)
            snap.ssh_unbound_keepers);
       Alcotest.(check bool) "endpoint_unknown ssh keeper present" true
         (List.exists
            (fun (u : Wire_infra.ssh_unbound_keeper) ->
              String.equal u.keeper "ssh-unknown-ep"
              && u.binding_state = Masc_tui_protocol.Sandboxes_graphql_t.Sb_endpoint_unknown)
            snap.ssh_unbound_keepers)
   | Wire_infra.Sandboxes_fleet_pending | Wire_infra.Sandboxes_fleet_unavailable _ ->
       Alcotest.fail "expected Sandboxes_fleet_ready");
  (* 2. Server probe pending -> Sandboxes_fleet_pending *)
  Graphql_sandboxes.For_testing.with_server_fleet_reader
    (Some (fun ~base_path:_ -> Graphql_sandboxes.Server_probe_pending))
    (fun () ->
      let pending_json = exec_get_path ~config Wire_infra.infra_sandboxes_path in
      match
        ok_or_fail "decode sandboxes pending"
          (Wire_infra.decode_sandboxes_fleet_read ~observed_at pending_json)
      with
      | Wire_infra.Sandboxes_fleet_pending -> ()
      | Wire_infra.Sandboxes_fleet_ready _
      | Wire_infra.Sandboxes_fleet_unavailable _ ->
          Alcotest.fail "expected Sandboxes_fleet_pending");
  (* 3. Server unavailable -> Sandboxes_fleet_unavailable *)
  Graphql_sandboxes.For_testing.with_server_fleet_reader
    (Some (fun ~base_path:_ -> Graphql_sandboxes.Server_unavailable "probe backend offline"))
    (fun () ->
      let unavail_json = exec_get_path ~config Wire_infra.infra_sandboxes_path in
      match
        ok_or_fail "decode sandboxes unavailable"
          (Wire_infra.decode_sandboxes_fleet_read ~observed_at unavail_json)
      with
      | Wire_infra.Sandboxes_fleet_unavailable { message } ->
          Alcotest.(check string) "unavailable message" "probe backend offline"
            message
      | Wire_infra.Sandboxes_fleet_pending | Wire_infra.Sandboxes_fleet_ready _ ->
          Alcotest.fail "expected Sandboxes_fleet_unavailable");
  (* 4. Worker denied CanAdmin -> GraphQL error *)
  let denied_json =
    exec_get_path ~config ~caller:(worker_caller ()) Wire_infra.infra_sandboxes_path
  in
  ignore
    (expect_err "Worker denied Query.sandboxes"
       (Wire_infra.decode_sandboxes_fleet_read ~observed_at denied_json))

let test_failed_ssh_catalog () =
  with_workspace @@ fun ~base_path ~config ->
  seed_keeper_toml ~base_path ~name:"named" ~profile:"remote_ssh"
    ~remote_endpoint:"assigned" ();
  seed_keeper_toml ~base_path ~name:"no-endpoint" ~profile:"remote_ssh" ();
  Masc_test_rbac_fixture.with_fixture ~base_path ~operator_keepers:[ "named"; "no-endpoint" ]
  @@ fun fx ->
  let authz_state =
    match Authz_zone.read fx.zone with
    | Ok snapshot -> (snapshot :> Authz_zone.snapshot).Authz_zone.state
    | Error _ -> Alcotest.fail "Authz_zone.read failed"
  in
  let runtime = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
  write_file runtime "[exec.ssh.endpoints.assigned]\nhost = 42\n";
  let fleet_json = exec_get_path ~config Wire_infra.infra_sandboxes_path in
  let rows =
    match ok_or_fail "decode failed catalog"
            (Wire_infra.decode_sandboxes_fleet_read ~observed_at fleet_json) with
    | Wire_infra.Sandboxes_fleet_ready snap ->
        Alcotest.(check int) "declared remote Keepers remain visible" 2
          snap.ssh_unbound_keepers_count;
        Alcotest.(check bool) "catalog failure is reported" true
          (List.exists (fun (r : Wire_infra.unobserved_reason) ->
              String.equal r.scope "remote_ssh_endpoints") snap.unobserved_reasons);
        snap.ssh_unbound_keepers
    | Wire_infra.Sandboxes_fleet_pending | Wire_infra.Sandboxes_fleet_unavailable _ ->
        Alcotest.fail "expected local declarations"
  in
  List.iter (fun (name, binding, endpoint) ->
    let row = List.find (fun (r : Wire_infra.ssh_unbound_keeper) -> r.keeper = name) rows in
    Alcotest.(check string) "reason" binding (Wire_infra.ssh_binding_name row.binding_state);
    Alcotest.(check (option string)) "original assignment" endpoint row.remote_endpoint;
    let detail = exec_get_path ~config ~authz_state
        (Wire_infra.infra_sandbox_keeper_path ~keeper:name) in
    (match ok_or_fail "decode detail after catalog failure"
             (Wire_infra.decode_keeper_sandbox_read ~observed_at detail) with
     | Wire_infra.Keeper_sandbox_found { sandbox = Wire_infra.Sandbox_ssh_unbound r; _ } ->
         Alcotest.(check bool) "list and detail agree" true (r = row)
     | Wire_infra.Keeper_sandbox_found _ | Wire_infra.Keeper_sandbox_pending _
     | Wire_infra.Keeper_sandbox_not_found _ | Wire_infra.Keeper_sandbox_invalid_name _
     | Wire_infra.Keeper_sandbox_unavailable _ ->
         Alcotest.fail "expected the remote declaration"))
    [ "named", "catalog_unavailable", Some "assigned"; "no-endpoint", "unbound", None ]

let test_keeper_sandbox_live_roundtrip () =
  with_workspace @@ fun ~base_path ~config ->
  seed_keeper_toml ~base_path ~name:"dock-1" ~profile:"docker" ();
  seed_keeper_toml ~base_path ~name:"ssh-drifter" ~profile:"remote_ssh" ();
  seed_keeper_toml ~base_path ~name:"ssh-unknown-ep" ~profile:"remote_ssh"
    ~remote_endpoint:"unknown-pool" ();
  Masc_test_rbac_fixture.with_fixture ~base_path
    ~operator_keepers:[ "dock-1"; "ssh-drifter"; "ssh-unknown-ep"; "ghost-keeper" ]
  @@ fun fx ->
  let trusted =
    match Authz_zone.read fx.zone with
    | Ok snapshot -> snapshot
    | Error _ -> Alcotest.fail "Authz_zone.read failed"
  in
  let authz_state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
  (* Pass the persisted dispositions through the actual GraphQL request.
     An unattributed call affects coverage, not the selected Keeper's count. *)
  let masc_root = Config_dir_resolver.masc_root ~base_path in
  let ts = Time_compat.now () -. 1. in
  List.iter (fun (record_id, caller, disposition, duration_ms) ->
    Tool_metrics_store.insert ~masc_root ~result_bytes:5 ~failure_class:None ?caller
      {record_id; ts; tool_name = "read"; disposition; duration_ms}
    |> ok_or_fail "insert tool event")
    ["c1", Some "dock-1", "deferred", 2.;
     "c2", Some "dock-1", "failed", 4.;
     "c3", None, "completed", 8.];
  (* 1. Found Docker keeper *)
  let dock_json =
    exec_get_path ~config ~authz_state
      (Wire_infra.infra_sandbox_keeper_path ~keeper:"dock-1")
  in
  (match
     ok_or_fail "decode dock-1 keeper sandbox"
       (Wire_infra.decode_keeper_sandbox_read ~observed_at dock_json)
   with
   | Wire_infra.Keeper_sandbox_found
       { keeper = "dock-1"; sandbox = Wire_infra.Sandbox_docker d; _ } ->
       Alcotest.(check string) "docker keeper name" "dock-1" d.keeper;
       (match d.metrics_24h with
        | Tools_measured m ->
            Alcotest.(check bool) "partial attribution" true (m.coverage = Attributed_only);
            Alcotest.(check (list int)) "Keeper outcomes" [2; 1; 1; 1]
              [m.calls; m.failures; m.deferred; m.failure_classes.unclassified];
            Alcotest.(check (option (float 0.))) "peak belongs to this Keeper" (Some 4.)
              (Masc_tui_core.Observed.to_option m.max_ms)
        | Tools_unobserved _ -> Alcotest.fail "lost stored calls")
   | Wire_infra.Keeper_sandbox_found _ | Wire_infra.Keeper_sandbox_pending _
   | Wire_infra.Keeper_sandbox_not_found _
   | Wire_infra.Keeper_sandbox_invalid_name _
   | Wire_infra.Keeper_sandbox_unavailable _ ->
       Alcotest.fail "expected Keeper_sandbox_found (Sandbox_docker)");
  (* 2. Found unbound SSH keeper *)
  let ssh_json =
    exec_get_path ~config ~authz_state
      (Wire_infra.infra_sandbox_keeper_path ~keeper:"ssh-drifter")
  in
  (match
     ok_or_fail "decode ssh-drifter keeper sandbox"
       (Wire_infra.decode_keeper_sandbox_read ~observed_at ssh_json)
   with
   | Wire_infra.Keeper_sandbox_found
       { keeper = "ssh-drifter"; sandbox = Wire_infra.Sandbox_ssh_unbound u; _ } ->
       Alcotest.(check string) "unbound keeper name" "ssh-drifter" u.keeper;
       Alcotest.(check string) "unbound binding state" "unbound" (Wire_infra.ssh_binding_name u.binding_state)
   | Wire_infra.Keeper_sandbox_found _ | Wire_infra.Keeper_sandbox_pending _
   | Wire_infra.Keeper_sandbox_not_found _
   | Wire_infra.Keeper_sandbox_invalid_name _
   | Wire_infra.Keeper_sandbox_unavailable _ ->
       Alcotest.fail "expected Keeper_sandbox_found (Sandbox_ssh_unbound)");
  (* 3. Missing keeper -> Keeper_sandbox_not_found *)
  let missing_json =
    exec_get_path ~config ~authz_state
      (Wire_infra.infra_sandbox_keeper_path ~keeper:"ghost-keeper")
  in
  (match
     ok_or_fail "decode missing keeper sandbox"
       (Wire_infra.decode_keeper_sandbox_read ~observed_at missing_json)
   with
   | Wire_infra.Keeper_sandbox_not_found { keeper; _ } ->
       Alcotest.(check string) "missing keeper name" "ghost-keeper" keeper
   | Wire_infra.Keeper_sandbox_found _ | Wire_infra.Keeper_sandbox_pending _
   | Wire_infra.Keeper_sandbox_invalid_name _
   | Wire_infra.Keeper_sandbox_unavailable _ ->
       Alcotest.fail "expected Keeper_sandbox_not_found");
  (* 4. Invalid keeper name -> Keeper_sandbox_invalid_name *)
  let invalid_json =
    exec_get_path ~config ~authz_state
      (Wire_infra.infra_sandbox_keeper_path ~keeper:"../bad")
  in
  (match
     ok_or_fail "decode invalid keeper name"
       (Wire_infra.decode_keeper_sandbox_read ~observed_at invalid_json)
   with
   | Wire_infra.Keeper_sandbox_invalid_name _ -> ()
   | Wire_infra.Keeper_sandbox_found _ | Wire_infra.Keeper_sandbox_pending _
   | Wire_infra.Keeper_sandbox_not_found _
   | Wire_infra.Keeper_sandbox_unavailable _ ->
       Alcotest.fail "expected Keeper_sandbox_invalid_name");
  (* 5. Pending & Unavailable via server fleet reader *)
  Graphql_sandboxes.For_testing.with_server_fleet_reader
    (Some (fun ~base_path:_ -> Graphql_sandboxes.Server_probe_pending))
    (fun () ->
      let pending_json =
        exec_get_path ~config ~authz_state
          (Wire_infra.infra_sandbox_keeper_path ~keeper:"dock-1")
      in
      match
        ok_or_fail "decode keeper sandbox pending"
          (Wire_infra.decode_keeper_sandbox_read ~observed_at pending_json)
      with
      | Wire_infra.Keeper_sandbox_pending { keeper = "dock-1"; _ } -> ()
      | Wire_infra.Keeper_sandbox_found _ | Wire_infra.Keeper_sandbox_pending _
      | Wire_infra.Keeper_sandbox_not_found _
      | Wire_infra.Keeper_sandbox_invalid_name _
      | Wire_infra.Keeper_sandbox_unavailable _ ->
          Alcotest.fail "expected Keeper_sandbox_pending");
  Graphql_sandboxes.For_testing.with_server_fleet_reader
    (Some (fun ~base_path:_ -> Graphql_sandboxes.Server_unavailable "probe down"))
    (fun () ->
      let unavail_json =
        exec_get_path ~config ~authz_state
          (Wire_infra.infra_sandbox_keeper_path ~keeper:"dock-1")
      in
      match
        ok_or_fail "decode keeper sandbox unavailable"
          (Wire_infra.decode_keeper_sandbox_read ~observed_at unavail_json)
      with
      | Wire_infra.Keeper_sandbox_unavailable { message = "probe down" } -> ()
      | Wire_infra.Keeper_sandbox_found _ | Wire_infra.Keeper_sandbox_pending _
      | Wire_infra.Keeper_sandbox_not_found _
      | Wire_infra.Keeper_sandbox_invalid_name _
      | Wire_infra.Keeper_sandbox_unavailable _ ->
          Alcotest.fail "expected Keeper_sandbox_unavailable");
  (* 6. Player denied CanReadState -> GraphQL error *)
  let denied_json =
    exec_get_path ~config ~caller:(player_caller ()) ~authz_state
      (Wire_infra.infra_sandbox_keeper_path ~keeper:"dock-1")
  in
  ignore
    (expect_err "Player denied Query.keeperSandbox"
       (Wire_infra.decode_keeper_sandbox_read ~observed_at denied_json))

let test_dashboard_tools_live_roundtrip () =
  with_workspace @@ fun ~base_path ~config ->
  (* 1. Standalone tools catalog -> Ready *)
  let ready_json =
    exec_get_path ~config (Wire_runtime.dashboard_tools_path ())
  in
  let snap =
    ok_or_fail "decode standalone dashboardTools"
      (Wire_runtime.decode_tools_dashboard ~observed_at ready_json)
  in
  Alcotest.(check bool) "standalone dashboardTools is ready" false
    snap.is_warming;
  Alcotest.(check bool) "standalone catalog non-empty" true
    (List.length snap.entries > 0);
  Alcotest.(check bool) "no keeper filter -> no effective surface" true
    (Option.is_none snap.effective_keeper_surface);
  (* 2. Warming via published tools reader *)
  Graphql_runtime_tools_usage.For_testing.with_published_tools_reader
    (Some
       (fun _ ->
         Some
           (`Assoc
              [ ("is_warming", `Bool true)
              ; ("stale_reason", `String "warming")
              ])))
    (fun () ->
      let warming_json =
        exec_get_path ~config (Wire_runtime.dashboard_tools_path ())
      in
      let warming_snap =
        ok_or_fail "decode warming dashboardTools"
          (Wire_runtime.decode_tools_dashboard ~observed_at warming_json)
      in
      Alcotest.(check bool) "warming decodes as warming" true
        warming_snap.is_warming);
  (* 3. Keeper filter with authz_state -> effective_keeper_surface populated *)
  Masc_test_rbac_fixture.with_fixture ~base_path
    ~operator_keepers:[ "op-keeper" ]
  @@ fun fx ->
  let trusted =
    match Authz_zone.read fx.zone with
    | Ok snapshot -> snapshot
    | Error _ -> Alcotest.fail "Authz_zone.read failed"
  in
  let authz_state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
  let keeper_json =
    exec_get_path ~config ~authz_state
      (Wire_runtime.dashboard_tools_path ~keeper:"op-keeper" ())
  in
  let keeper_snap =
    ok_or_fail "decode keeper dashboardTools"
      (Wire_runtime.decode_tools_dashboard ~observed_at keeper_json)
  in
  Alcotest.(check bool) "keeper filter populates effective_keeper_surface" true
    (Option.is_some keeper_snap.effective_keeper_surface);
  (* 4. Player denied CanReadState -> GraphQL error *)
  let denied_json =
    exec_get_path ~config ~caller:(player_caller ())
      (Wire_runtime.dashboard_tools_path ())
  in
  ignore
    (expect_err "Player denied Query.dashboardTools"
       (Wire_runtime.decode_tools_dashboard ~observed_at denied_json))

let has_bare_id_selection query =
  let len = String.length query in
  let is_ident_char = function
    | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' -> true
    | _ -> false
  in
  let rec scan i =
    if i + 2 > len then false
    else if
      query.[i] = 'i' && query.[i + 1] = 'd'
      && (i = 0 || not (is_ident_char query.[i - 1]))
      && (i + 2 = len || not (is_ident_char query.[i + 2]))
    then true
    else scan (i + 1)
  in
  scan 0

let test_operation_names_budgets_and_no_bare_id () =
  Alcotest.(check string) "sandboxes op name" "TuiSandboxesQuery"
    Sandboxes_query.operation_name;
  Alcotest.(check string) "keeperSandbox op name" "TuiKeeperSandboxQuery"
    Keeper_sandbox_query.operation_name;
  Alcotest.(check string) "dashboardTools op name" "TuiDashboardToolsQuery"
    Dashboard_tools_query.operation_name;
  Alcotest.(check bool) "sandboxes GET URL <= 7500B" true
    (String.length Wire_infra.infra_sandboxes_path <= 7500);
  Alcotest.(check bool) "keeperSandbox GET URL <= 7500B" true
    (String.length (Wire_infra.infra_sandbox_keeper_path ~keeper:"dock-1")
     <= 7500);
  Alcotest.(check bool) "dashboardTools GET URL <= 7500B" true
    (String.length (Wire_runtime.dashboard_tools_path ~keeper:"op-keeper" ())
     <= 7500);
  Alcotest.(check bool) "sandboxes has 0 bare id" false
    (has_bare_id_selection Sandboxes_query.compact_query);
  Alcotest.(check bool) "keeperSandbox has 0 bare id" false
    (has_bare_id_selection Keeper_sandbox_query.compact_query);
  Alcotest.(check bool) "dashboardTools has 0 bare id" false
    (has_bare_id_selection Dashboard_tools_query.compact_query)

let () =
  Alcotest.run "test_tui_graphql_sandboxes_and_tools"
    [ ( "sandboxes_and_dashboard_tools"
      , [ Alcotest.test_case
            "Query.sandboxes live roundtrip (Ready/Pending/Unavailable/RBAC)"
            `Quick test_sandboxes_live_roundtrip
        ; Alcotest.test_case "failed endpoint catalog keeps all declared assignments"
            `Quick test_failed_ssh_catalog
        ; Alcotest.test_case
            "Query.keeperSandbox live roundtrip (Found/NotFound/InvalidName/Pending/Unavailable/RBAC)"
            `Quick test_keeper_sandbox_live_roundtrip
        ; Alcotest.test_case
            "Query.dashboardTools live roundtrip (Ready/Warming/KeeperSurface/RBAC)"
            `Quick test_dashboard_tools_live_roundtrip
        ; Alcotest.test_case
            "GET URL budgets, operation metadata, and 0 bare id"
            `Quick test_operation_names_budgets_and_no_bare_id
        ] )
    ]
