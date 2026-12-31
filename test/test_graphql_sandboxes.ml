(** Tests for standalone [Graphql_sandboxes] ([Query.sandboxes], [Query.keeperSandbox]). *)

open Masc

let temp_dir () =
  let dir = Filename.temp_file "test_graphql_sandboxes_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir

let rec mkdir_p path =
  if Sys.file_exists path then ()
  else begin
    mkdir_p (Filename.dirname path);
    try Unix.mkdir path 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ()
  end

let cleanup_dir dir =
  try Fs_compat.remove_tree dir with Unix.Unix_error _ | Sys_error _ -> ()

let write_file path content =
  mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun ch -> Out_channel.output_string ch content)

let with_workspace_env f =
  Config_dir_resolver.reset ();
  Graphql_sandboxes.For_testing.clear_caches ();
  let base_path = temp_dir () in
  let config = Workspace.default_config base_path in
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  ignore (Workspace.init config ~agent_name:None);
  Fun.protect
    ~finally:(fun () ->
      ignore (Workspace.reset config);
      Graphql_sandboxes.For_testing.clear_caches ();
      Config_dir_resolver.reset ();
      Fs_compat.clear_fs ();
      cleanup_dir base_path)
    (fun () ->
      Graphql_sandboxes.For_testing.with_server_fleet_reader None (fun () ->
        f ~base_path ~config env))

let with_workspace f = with_workspace_env (fun ~base_path ~config _ -> f ~base_path ~config)

let exec_ok ~config ?(caller = Masc_test_deps.operator_caller ())
    ?authz_state ?variables_json query =
  let resp =
    Masc_test_graphql.handle_query ~config ~caller ?authz_state ?variables_json
      ~allow_mutations:false ~query ()
  in
  (match resp.status with
   | `OK -> ()
   | `Bad_request ->
       Alcotest.failf "expected HTTP 200 OK, got 400: %s" resp.body);
  Yojson.Safe.from_string resp.body

let error_messages json =
  let open Yojson.Safe.Util in
  match json |> member "errors" with
  | `Null -> []
  | errs -> List.map (fun e -> e |> member "message" |> to_string) (to_list errs)

let only_error json =
  let open Yojson.Safe.Util in
  match json |> member "errors" |> to_list with
  | [ error ] -> error
  | _ -> Alcotest.failf "expected one error, got %s" (Yojson.Safe.to_string json)

let check_forbidden label json =
  let open Yojson.Safe.Util in
  Alcotest.(check string) label "FORBIDDEN"
    (only_error json |> member "extensions" |> member "code" |> to_string)

let auth_session_caller ?(access = Route_access.Read_auth) ~trusted
    ~(fx : Masc_test_rbac_fixture.t) cookie =
  let req : Auth_gate.request =
    { credentials =
        { authorization = []
        ; internal_token = []
        ; session_cookies = [ Authz_browser_session.Cookie.to_value cookie ]
        ; query_credential = false
        }
    ; method_ = Authz_browser_request.Safe
    ; origin = Authz_browser_request.No_origin
    ; csrf = None
    }
  in
  match Auth_gate.decide trusted ~now_ms:(fx.now_ms ()) access req with
  | Ok (Auth_gate.Authenticated caller) -> caller
  | Ok (Auth_gate.Anonymous | Auth_gate.Judged_by_route) | Error _ ->
      Alcotest.fail "fixture session cookie refused by Auth_gate"

let auth_pat_caller ~trusted ~(fx : Masc_test_rbac_fixture.t) pat =
  let req : Auth_gate.request =
    { credentials =
        { authorization = [ "Bearer " ^ Authz_credential_token.Pat.to_string pat ]
        ; internal_token = []
        ; session_cookies = []
        ; query_credential = false
        }
    ; method_ = Authz_browser_request.Safe
    ; origin = Authz_browser_request.No_origin
    ; csrf = None
    }
  in
  match Auth_gate.decide trusted ~now_ms:(fx.now_ms ()) Route_access.Read_auth req with
  | Ok (Auth_gate.Authenticated caller) -> caller
  | Ok (Auth_gate.Anonymous | Auth_gate.Judged_by_route) | Error _ ->
      Alcotest.fail "fixture PAT refused by Auth_gate"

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

let test_permissions_and_keeper_access_policy () =
  with_workspace @@ fun ~base_path ~config ->
  Alcotest.(check bool)
    "field_permissions declares Query.sandboxes with CanAdmin"
    true
    (List.exists
       (fun (parent, field, perm) ->
         parent = "Query" && field = "sandboxes"
         && perm = Graphql_field_permissions.Holds Masc_domain.CanAdmin)
       Graphql_field_permissions.field_permissions);
  Alcotest.(check bool)
    "field_permissions declares Query.keeperSandbox with CanReadState"
    true
    (List.exists
       (fun (parent, field, perm) ->
         parent = "Query" && field = "keeperSandbox"
         && perm = Graphql_field_permissions.Holds Masc_domain.CanReadState)
       Graphql_field_permissions.field_permissions);
  Masc_test_rbac_fixture.with_fixture ~base_path
    ~operator_keepers:[ "op-keeper" ]
  @@ fun fx ->
  Masc_test_rbac_fixture.create_person_keeper fx ~owner:fx.worker_user_id
    ~keeper_id:"worker-keeper" ~engine_name:"worker-keeper";
  let trusted =
    match Authz_zone.read fx.zone with
    | Ok snapshot -> snapshot
    | Error _ -> Alcotest.fail "Authz_zone.read failed"
  in
  let authz_state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
  let admin_session = auth_session_caller ~trusted ~fx fx.admin_session in
  let worker_session = auth_session_caller ~trusted ~fx fx.worker_session in
  let player_session =
    auth_session_caller ~access:(Route_access.Permission Masc_domain.CanPlayMachine)
      ~trusted ~fx fx.player_session
  in
  let admin_pat = auth_pat_caller ~trusted ~fx fx.admin_pat in
  let worker_pat = auth_pat_caller ~trusted ~fx fx.worker_pat in
  let read_only_worker_pat =
    { worker_pat with
      Auth_gate.pat_binding =
        Authz_types.Pat_binding.Pat
          { Authz_types.Pat_scope.scope =
              { Authz_types.Authorization_scope.runtimes =
                  Authz_types.Runtime_scope.all
              ; channels = Authz_types.Channel_scope.all
              ; allowed_effects =
                  Authz_types.Effect_scope.only
                    (Authz_types.Effect.Set.singleton
                       Authz_types.Effect.Read_state)
              }
          ; expires_at = None
          }
    }
  in
  seed_keeper_toml ~base_path ~name:"op-keeper" ~profile:"docker" ();
  seed_keeper_toml ~base_path ~name:"worker-keeper" ~profile:"docker" ();
  (* Query.sandboxes requires CanAdmin: Worker and Player denied, Admin allowed. *)
  check_forbidden "worker denied Query.sandboxes"
    (exec_ok ~config ~caller:worker_session ~authz_state
       "{ sandboxes { __typename } }");
  check_forbidden "player denied Query.sandboxes"
    (exec_ok ~config ~caller:player_session ~authz_state
       "{ sandboxes { __typename } }");
  Alcotest.(check (list string))
    "admin session allowed Query.sandboxes" []
    (error_messages
       (exec_ok ~config ~caller:admin_session ~authz_state
          "{ sandboxes { __typename } }"));
  (* Invalid keeper name returns KeeperSandboxInvalidName. *)
  let open Yojson.Safe.Util in
  let invalid_resp =
    exec_ok ~config ~caller:admin_session ~authz_state
      "{ keeperSandbox(keeper: \"../bad\") { __typename ... on KeeperSandboxInvalidName { keeper message } } }"
  in
  Alcotest.(check (list string)) "invalid name has no GraphQL error" []
    (error_messages invalid_resp);
  Alcotest.(check string) "invalid name typename" "KeeperSandboxInvalidName"
    (invalid_resp |> member "data" |> member "keeperSandbox" |> member "__typename"
   |> to_string);
  (* Sandbox_or_stop per-keeper access control. *)
  let keeper_query name =
    Printf.sprintf
      "{ keeperSandbox(keeper: %S) { __typename ... on KeeperSandboxFound { keeper sandbox { __typename } } } }"
      name
  in
  let admin_on_op =
    exec_ok ~config ~caller:admin_session ~authz_state (keeper_query "op-keeper")
  in
  Alcotest.(check string) "admin session reads operator keeper sandbox"
    "KeeperSandboxFound"
    (admin_on_op |> member "data" |> member "keeperSandbox" |> member "__typename"
   |> to_string);
  let admin_on_person =
    exec_ok ~config ~caller:admin_session ~authz_state
      (keeper_query "worker-keeper")
  in
  Alcotest.(check string) "admin session reads person keeper sandbox"
    "KeeperSandboxFound"
    (admin_on_person |> member "data" |> member "keeperSandbox"
   |> member "__typename" |> to_string);
  let worker_on_own =
    exec_ok ~config ~caller:worker_session ~authz_state
      (keeper_query "worker-keeper")
  in
  Alcotest.(check string) "worker session reads own person keeper sandbox"
    "KeeperSandboxFound"
    (worker_on_own |> member "data" |> member "keeperSandbox"
   |> member "__typename" |> to_string);
  let worker_pat_on_own =
    exec_ok ~config ~caller:worker_pat ~authz_state
      (keeper_query "worker-keeper")
  in
  Alcotest.(check string)
    "worker PAT with Manage_own_keeper reads own person keeper sandbox"
    "KeeperSandboxFound"
    (worker_pat_on_own |> member "data" |> member "keeperSandbox"
   |> member "__typename" |> to_string);
  check_forbidden "worker session denied operator keeper sandbox"
    (exec_ok ~config ~caller:worker_session ~authz_state
       (keeper_query "op-keeper"));
  check_forbidden "worker session denied unknown keeper sandbox"
    (exec_ok ~config ~caller:worker_session ~authz_state
       (keeper_query "unregistered-keeper"));
  check_forbidden
    "worker read-only PAT lacking Manage_own_keeper denied own keeper sandbox"
    (exec_ok ~config ~caller:read_only_worker_pat ~authz_state
       (keeper_query "worker-keeper"));
  check_forbidden "the same PAT is denied the Keeper's tools"
    (exec_ok ~config ~caller:read_only_worker_pat ~authz_state
       "{ dashboardTools(keeper: \"worker-keeper\") { __typename } }");
  check_forbidden
    "admin PAT with Effect_scope.all (not naming Manage_operator_keeper) denied operator keeper"
    (exec_ok ~config ~caller:admin_pat ~authz_state (keeper_query "op-keeper"));
  check_forbidden "admin PAT denied worker person keeper under Sandbox_or_stop"
    (exec_ok ~config ~caller:admin_pat ~authz_state
       (keeper_query "worker-keeper"));
  check_forbidden "player denied Query.keeperSandbox"
    (exec_ok ~config ~caller:player_session ~authz_state
       (keeper_query "worker-keeper"))

(* A caller who may not read the Keeper is not told that the name is malformed. *)
let test_the_right_is_asked_before_the_name () =
  let malformed = "not a name" in
  let ask allowed =
    Graphql_keeper_access.readable ~reads_keeper:(Fun.const allowed) malformed
  in
  Alcotest.(check bool) "an unreadable name is refused" true
    (ask false = Error (Graphql_keeper_access.refused Keeper_access.Denied_access));
  Alcotest.(check bool) "a readable name that is no Keeper name is an error" true
    (ask true
     = Error
         (Gql_field_error.Failed (Keeper_config.invalid_name_error malformed)))

let test_standalone_fallback_fleet_and_keeper_lookup () =
  with_workspace @@ fun ~base_path ~config ->
  let runtime_path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
  Fs_compat.mkdir_p (Filename.dirname runtime_path);
  Fs_compat.save_file runtime_path "# Empty SSH endpoint catalog\n";
  Masc_test_rbac_fixture.with_fixture ~base_path
    ~operator_keepers:[ "k-docker"; "k-microvm"; "k-ssh-unbound"; "k-ssh-missing"; "k-no-toml" ]
  @@ fun fx ->
  let trusted =
    match Authz_zone.read fx.zone with
    | Ok snapshot -> snapshot
    | Error _ -> Alcotest.fail "Authz_zone.read failed"
  in
  let authz_state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
  let admin_session = auth_session_caller ~trusted ~fx fx.admin_session in
  write_file (Config_dir_resolver.keeper_toml_path_for_base_path ~base_path "omitted")
    {|[keeper]
activation_mode = "manual"
instructions = "No profile."
|};
  write_file (Config_dir_resolver.keeper_toml_path_for_base_path ~base_path "no-image")
    {|[keeper]
activation_mode = "manual"
sandbox_profile = "docker"
instructions = "No image."
|};
  seed_keeper_toml ~base_path ~name:"k-docker" ~profile:"docker" ();
  seed_keeper_toml ~base_path ~name:"k-microvm" ~profile:"microvm" ();
  seed_keeper_toml ~base_path ~name:"k-ssh-unbound" ~profile:"remote_ssh" ();
  seed_keeper_toml ~base_path ~name:"k-ssh-missing" ~profile:"remote_ssh"
    ~remote_endpoint:"unknown-pool" ();
  let open Yojson.Safe.Util in
  let fleet_query =
    {|{
      sandboxes {
        __typename
        ... on SandboxFleetSnapshot {
          probeState { kind measuredAtUnix error }
          summary {
            microvmDeclared
            microvmRunning
            microvmSocketsPresent
            microvmShimMismatch
            sshPools
            sshKeepers
            sshUnboundKeepers
            sshActiveSessions
            sshMaxSessions
            dockerKeepers
          }
          shimParity { __typename }
          microvmGuests {
            keeper
            backend
            guestName
            presence
            agentSocket { __typename ... on SandboxSocketAbsent { pathBasename } }
            networkMode
            volume { __typename ... on SandboxWorkVolumeDeclared { name } }
          }
          sshUnboundKeepers {
            keeper
            backend
            bindingState
            remoteEndpoint
          }
          dockerKeepers {
            keeper
            backend
            networkMode
            toolMetrics24h {
              __typename
              ... on SandboxToolMeasurement { coverage stats { callCount deferredCount failureCount } }
              ... on SandboxToolUnobserved { reason }
            }
          }
          hostStorageJson
          unobservedReasons { scope reason }
        }
      }
    }|}
  in
  let resp = exec_ok ~config ~caller:admin_session ~authz_state fleet_query in
  Alcotest.(check (list string)) "fallback fleet has no errors" []
    (error_messages resp);
  let fleet = resp |> member "data" |> member "sandboxes" in
  Alcotest.(check string) "fleet typename" "SandboxFleetSnapshot"
    (fleet |> member "__typename" |> to_string);
  Alcotest.(check string) "fallback probe kind is WARMING" "WARMING"
    (fleet |> member "probeState" |> member "kind" |> to_string);
  let sum = fleet |> member "summary" in
  Alcotest.(check int) "dockerKeepers count" 1
    (sum |> member "dockerKeepers" |> to_int);
  Alcotest.(check int) "microvmDeclared count" 1
    (sum |> member "microvmDeclared" |> to_int);
  Alcotest.(check int) "sshUnboundKeepers count" 2
    (sum |> member "sshUnboundKeepers" |> to_int);
  Alcotest.(check bool) "hostStorageJson populated" true
    (match fleet |> member "hostStorageJson" with
     | `String s -> String.length s > 2
     | _ -> false);
  let reasons =
    fleet |> member "unobservedReasons" |> to_list
    |> List.map (fun r -> r |> member "scope" |> to_string)
  in
  Alcotest.(check bool) "remote_ssh_sessions unobserved reason present" true
    (List.mem "remote_ssh_sessions" reasons);
  Alcotest.(check bool) "missing profile reported for this declaration" true
    (List.mem "keeper:omitted" reasons);
  Alcotest.(check bool) "missing image reported for this declaration" true
    (List.mem "keeper:no-image" reasons);
  let docker = fleet |> member "dockerKeepers" |> to_list |> List.hd in
  Alcotest.(check string) "only the declared docker Keeper is counted" "k-docker"
    (docker |> member "keeper" |> to_string);
  Alcotest.(check string) "declared docker default" "NONE"
    (docker |> member "networkMode" |> to_string);
  (* Per-keeper lookups across all fallback profiles + NotFound. *)
  let check_keeper name expected_union expected_sandbox_typename =
    let q =
      Printf.sprintf
        "{ keeperSandbox(keeper: %S) { __typename \
           ... on KeeperSandboxFound { keeper probeState { kind } sandbox { __typename \
             ... on SandboxSshUnboundKeeper { bindingState remoteEndpoint } \
             ... on SandboxMicrovmGuest { presence } \
             ... on SandboxDockerKeeper { backend } } } \
           ... on KeeperSandboxNotFound { keeper message } } }"
        name
    in
    let r = exec_ok ~config ~caller:admin_session ~authz_state q in
    Alcotest.(check (list string)) ("no error for " ^ name) [] (error_messages r);
    let node = r |> member "data" |> member "keeperSandbox" in
    Alcotest.(check string) (name ^ " result typename") expected_union
      (node |> member "__typename" |> to_string);
    Option.iter
      (fun sb_type ->
        Alcotest.(check string) (name ^ " sandbox typename") sb_type
          (node |> member "sandbox" |> member "__typename" |> to_string))
      expected_sandbox_typename;
    node
  in
  ignore (check_keeper "k-docker" "KeeperSandboxFound" (Some "SandboxDockerKeeper"));
  let mv =
    check_keeper "k-microvm" "KeeperSandboxFound" (Some "SandboxMicrovmGuest")
  in
  Alcotest.(check string) "microvm fallback presence" "PROBE_PENDING"
    (mv |> member "sandbox" |> member "presence" |> to_string);
  let unbound =
    check_keeper "k-ssh-unbound" "KeeperSandboxFound"
      (Some "SandboxSshUnboundKeeper")
  in
  Alcotest.(check string) "ssh unbound bindingState" "UNBOUND"
    (unbound |> member "sandbox" |> member "bindingState" |> to_string);
  let missing_ep =
    check_keeper "k-ssh-missing" "KeeperSandboxFound"
      (Some "SandboxSshUnboundKeeper")
  in
  Alcotest.(check string) "ssh missing endpoint bindingState" "ENDPOINT_UNKNOWN"
    (missing_ep |> member "sandbox" |> member "bindingState" |> to_string);
  Alcotest.(check string) "ssh missing endpoint name" "unknown-pool"
    (missing_ep |> member "sandbox" |> member "remoteEndpoint" |> to_string);
  ignore (check_keeper "k-no-toml" "KeeperSandboxNotFound" None)

(* A change of internet access shows on the next read, before anything is
   measured again. *)
let test_internet_access_is_read_from_the_file () =
  with_workspace @@ fun ~base_path ~config:_ ->
  let open Sandbox_fleet_types in
  let path keeper = Config_dir_resolver.keeper_toml_path_for_base_path ~base_path keeper in
  let write keeper ~sandbox network_mode =
    write_file (path keeper)
      (Printf.sprintf {|[keeper]
activation_mode = "manual"
instructions = "Guest."
sandbox_image = "base"
network_mode = %S
%s
|} network_mode sandbox)
  in
  let docker = {|sandbox_profile = "docker"|} in
  let guest backend =
    Printf.sprintf "sandbox_profile = \"microvm\"\nmicrovm_backend = %S" backend in
  let apple = guest "apple_container" and firecracker = guest "firecracker" in
  write "dock" ~sandbox:docker "none";
  write "moved" ~sandbox:docker "none";
  write "apple" ~sandbox:apple "none";
  write "broken" ~sandbox:apple "none";
  write "fire" ~sandbox:firecracker "none";
  let firecracker_inventory () =
    let running : Sandbox_fleet.firecracker_observation =
      { guest_name = "vm-fire"; network_mode = Network_none; presence = Gp_running
      ; socket = Sock_unreadable; size = { gs_cpus = None; gs_memory_mib = None } } in
    Ok [ "fire", running ] in
  let held =
    Sandbox_fleet.build ~base_path ~probe:{ phase = Probe_fresh; measured_at = 1234. }
      ~endpoints:(Ok []) ~firecracker_inventory ()
  in
  write "dock" ~sandbox:docker "inherit";
  write "moved" ~sandbox:apple "inherit";
  write "apple" ~sandbox:apple "inherit";
  write_file (path "broken") "[keeper";
  write "fire" ~sandbox:firecracker "inherit";
  let shows label expected =
    let now = Sandbox_fleet.current ~base_path held in
    List.map (fun guest -> guest.mg_keeper, guest.mg_network_mode) now.fs_microvm_guests
    @ List.map (fun keeper -> keeper.dk_keeper, keeper.dk_network_mode) now.fs_docker_keepers
    |> List.map (fun (keeper, mode) ->
      keeper, Keeper_types_profile_sandbox.network_mode_to_string mode)
    |> List.sort compare
    |> Alcotest.(check (list (pair string string))) label expected;
    let detail = function
      | Ks_microvm guest -> guest.mg_keeper, guest.mg_network_mode
      | Ks_docker row -> row.dk_keeper, row.dk_network_mode
      | Ks_ssh_bound _ | Ks_ssh_unbound _ -> Alcotest.fail "unexpected remote"
    in
    List.filter_map (fun (keeper, _) ->
      Option.map (fun row -> held.fs_probe_state, row)
        (Sandbox_fleet.find_keeper_sandbox ~keeper held)) expected
    |> Sandbox_fleet.current_details ~base_path
    |> List.map (fun (reading, row) ->
        Alcotest.(check (float 0.)) "individual measurement age is unchanged" 1234. reading.measured_at;
        let name, mode = detail row in
        name, Keeper_types_profile_sandbox.network_mode_to_string mode)
    |> Alcotest.(check (list (pair string string))) "same access for individual results" expected
  in
  shows "the file's own access, and what was measured where it does not tell this sandbox's"
    [ "apple", "inherit"; "broken", "none"; "dock", "inherit"; "fire", "none"; "moved", "none" ];
  (* A link to itself cannot be followed, whoever runs the test. *)
  let folder = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  Fs_compat.remove_tree folder;
  Unix.symlink (Filename.basename folder) folder;
  Fun.protect ~finally:(fun () -> Unix.unlink folder) @@ fun () ->
  shows "what was measured where the folder cannot be read"
    [ "apple", "none"; "broken", "none"; "dock", "none"; "fire", "none"; "moved", "none" ]

let test_individual_measurement_route () =
  let open Alcotest in
  let request = Admin_route_fixture.request in
  with_workspace_env @@ fun ~base_path:base ~config env ->
  Masc_test_rbac_fixture.with_fixture ~base_path:base ~operator_keepers:["selected"; "missing"] @@ fun fx ->
  Eio.Switch.run (fun sw ->
    let state = Mcp_server.For_testing.create_state ~base_path:base in
    let admin_post =
      Masc_test_rbac_fixture.admin_headers ~origin:"http://localhost:8935" ~unsafe:true fx
    in
    let previous = Server_auth.For_testing.snapshot_server_state () in
    Eio.Switch.on_release sw (fun () -> Server_auth.For_testing.restore_server_state previous);
    Server_auth.publish_server_state state;
    let router = Server_dashboard_http_infra_sandboxes.add_routes ~sw ~transport_sw:sw
      ~clock:(Eio.Stdenv.clock env) (Http_server_eio.Router.create ()) in
    let all = "/api/v1/infra/sandboxes/probe" in
    let named = "/api/v1/infra/sandboxes/keeper-probe" in
    List.iter (fun path ->
      let denied headers = request router ~headers ~method_:"POST" ~path ~body:"{}" in
      check string "anonymous denied" "401" (denied []);
      check string "worker denied" "403" (denied (Masc_test_rbac_fixture.pat_headers fx.worker_pat));
      check string "admin PAT cannot measure" "403" (denied (Masc_test_rbac_fixture.pat_headers fx.admin_pat));
      check string "player denied" "403"
        (denied (Masc_test_rbac_fixture.player_credential_headers fx.player_credential))) [all; named];
    let probe path body = request router ~headers:admin_post ~method_:"POST" ~path ~body in
    List.iter (fun body -> check string "ambiguous scope cannot start the fleet" "400" (probe all body))
      ["{"; "{}"; {|{"scope":{"keeper":"selected"}}|}; {|{"scope":"all","scope":"all"}|};
       {|{"scope":"all","keeper":"selected"}|}; {|{"scope":null}|}];
    List.iter (fun body -> check string "require one exact Keeper" "400" (probe named body))
      ["{}"; {|{"keeper":" selected"}|}; {|{"keeper":null}|}; {|{"scope":"all"}|};
       {|{"keeper":"selected","keeper":"missing"}|}; {|{"keeper":"selected","extra":true}|}];
    check string "wrong workspace before measuring" "409" (probe named
      {|{"keeper":"selected","expected_workspace":{"base_path":"/other","masc_root":"/other/.masc"}}|});
    seed_keeper_toml ~base_path:base ~name:"selected" ~profile:"docker" ();
    check string "unconfigured operator Keeper has no result" "404"
      (probe named {|{"keeper":"missing"}|});
    check string "the next request can measure its own Keeper" "200"
      (probe named {|{"keeper":"selected"}|});
    let trusted = match Authz_zone.read fx.zone with
      | Ok trusted -> trusted
      | Error _ -> fail "missing authorization state" in
    let authz_state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
    let caller = auth_session_caller ~trusted ~fx fx.admin_session in
    let read () =
      let open Yojson.Safe.Util in
      exec_ok ~config ~caller ~authz_state
        {|{keeperSandbox(keeper:"selected"){... on KeeperSandboxFound {
            keeper probeState { measuredAtUnix } sandbox { __typename } }}}|}
      |> member "data" |> member "keeperSandbox"
    in
    let open Yojson.Safe.Util in
    let observed = read () in
    check string "saved the selected detail" "selected" (observed |> member "keeper" |> to_string);
    let at row = row |> member "probeState" |> member "measuredAtUnix" |> to_number in
    check bool "has a measurement" true (at observed > 0.);
    let file = Config_dir_resolver.keeper_toml_path_for_base_path ~base_path:base "selected" in
    write_file file "[keeper";
    check string "unreadable declaration refused" "503" (probe named {|{"keeper":"selected"}|});
    check (float 0.) "failed probe did not evict its last measurement" (at observed) (at (read ())))

let test_individual_observation_stays_selected () =
  with_workspace @@ fun ~base_path ~config:_ ->
  let open Sandbox_fleet_types in
  let runtime = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
  write_file runtime {|[exec.ssh.endpoints.shared]
host = "shared.local"
user = "guest"
remote_root = "/srv/guest"

[exec.ssh.endpoints.unrelated]
host = "unrelated.local"
user = "guest"
remote_root = "/srv/other"
|};
  List.iter (fun (name, remote_endpoint) ->
    seed_keeper_toml ~base_path ~name ~profile:"remote_ssh" ~remote_endpoint ())
    ["first", "shared"; "second", "shared"; "third", "unrelated"];
  seed_keeper_toml ~base_path ~name:"local" ~profile:"docker" ();
  write_file (Config_dir_resolver.keeper_toml_path_for_base_path ~base_path "vm")
    {|[keeper]
activation_mode = "manual"
instructions = "Guest."
sandbox_profile = "microvm"
sandbox_image = "base"
microvm_backend = "firecracker"
|};
  let measured = ref [] in
  let observe (endpoint : Exec_ssh_endpoint.t) =
    measured := endpoint.name :: !measured;
    Ssh_unreachable { detail = "fixture"; measured_at = 100. }
  in
  let guests = ref 0 in
  let probe keeper = Sandbox_fleet.observe_keeper ~base_path ~keeper ~observe ~now:100.
      ~apple_inventory:(fun () -> Alcotest.fail "unrelated Apple inventory requested")
      ~firecracker_inventory:(fun () -> incr guests; Ok [])
  in
  (match probe "absent" with
   | Error Sandbox_fleet.Missing_keeper -> ()
   | Error (Sandbox_fleet.Unreadable_profile _ | Sandbox_fleet.Backend_unavailable _) | Ok _ ->
       Alcotest.fail "no fallback to a different Keeper");
  let observed keeper =
    match probe keeper with
    | Error Sandbox_fleet.Missing_keeper -> Alcotest.fail ("missing " ^ keeper)
    | Error (Sandbox_fleet.Unreadable_profile reason) -> Alcotest.fail reason
    | Error (Sandbox_fleet.Backend_unavailable { detail; _ }) -> Alcotest.fail detail
    | Ok detail ->
        Alcotest.(check string) "the selected Keeper" keeper (Sandbox_fleet.keeper_of_detail detail);
        detail
  in
  ignore (observed "local");
  Alcotest.(check (list string)) "local and missing use no remote checks" [] !measured;
  (match observed "second" with
   | Ks_ssh_bound { sbk_pool; _ } ->
       Alcotest.(check (list string)) "the assigned pool retains both members"
         ["first"; "second"] (List.map (fun row -> row.sks_keeper) sbk_pool.sp_keeper_sessions);
       Alcotest.(check bool) "the selected pool records the failed observation" true
         (match sbk_pool.sp_reachability with
          | Ssh_unreachable _ -> true
          | Ssh_reachable _ | Ssh_probe_pending -> false)
   | Ks_ssh_unbound _ | Ks_microvm _ | Ks_docker _ -> Alcotest.fail "missing declared endpoint");
  Alcotest.(check int) "other backends do not ask for guests" 0 !guests;
  ignore (observed "vm");
  Alcotest.(check int) "one backend for the selected VM" 1 !guests;
  (match Sandbox_fleet.observe_keeper ~base_path ~keeper:"vm" ~observe ~now:102.
           ~apple_inventory:(fun () -> Alcotest.fail "cross-backend probe")
           ~firecracker_inventory:(fun () -> Error "VM list unavailable") with
   | Error (Sandbox_fleet.Backend_unavailable { backend; detail }) ->
       Alcotest.(check string) "reason reaches the caller" "VM list unavailable" detail;
       Alcotest.(check string) "failed backend" "firecracker" backend
   | Error (Sandbox_fleet.Unreadable_profile _ | Sandbox_fleet.Missing_keeper) | Ok _ ->
       Alcotest.fail "missing inventory is not a successful observation");
  Alcotest.(check (list string)) "only the assigned endpoint is contacted" ["shared"] !measured

let test_observations_join_their_own_backend () =
  with_workspace @@ fun ~base_path ~config:_ ->
  let open Sandbox_fleet_types in
  let module Inventory = Keeper_microvm_guest_inventory in
  let declare keeper backend =
    write_file (Config_dir_resolver.keeper_toml_path_for_base_path ~base_path keeper)
      (Printf.sprintf {|[keeper]
activation_mode = "manual"
instructions = "Guest."
sandbox_profile = "microvm"
sandbox_image = "base"
microvm_backend = %S
|} backend)
  in
  declare "apple" "apple_container";
  declare "another" "microsandbox";
  declare "fc-first" "firecracker";
  declare "fc-second" "firecracker";
  let runtime = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
  write_file runtime {|[exec.ssh.endpoints.dev]
host = "builder.local"
user = "guest"
remote_root = "/srv/guest"
note = "selected"
|};
  seed_keeper_toml ~base_path ~name:"remote" ~profile:"remote_ssh" ~remote_endpoint:"dev" ();
  let now = 1234. in
  let fleet ?apple_inventory ?firecracker_inventory ?(phase = Probe_warming) reachability =
    let endpoints = Sandbox_fleet.endpoints ~base_path ~observe:(fun _ -> reachability) in
    Sandbox_fleet.build ~base_path ~probe:{ phase; measured_at = now } ~endpoints
      ?apple_inventory ?firecracker_inventory ()
  in
  let warm = fleet Ssh_probe_pending in
  let inventory =
    let running (guest : microvm_guest) =
      `Assoc
        [ "id", `String guest.mg_guest_name
        ; "status", `Assoc [ "state", `String "running" ]
        ]
    in
    match Inventory.For_testing.inventory_of_apple_json
            (Yojson.Safe.to_string (`List (List.map running warm.fs_microvm_guests))) with
    | Ok inventory -> inventory
    | Error error -> Alcotest.fail (Inventory.error_message error)
  in
  let probed =
    fleet ~apple_inventory:(fun () -> Ok inventory) ~phase:(Probe_error "refresh")
      (Ssh_reachable { rtt_ms = 7.; measured_at = now })
  in
  let guest = List.find (fun row -> row.mg_keeper = "fc-first") warm.fs_microvm_guests in
  let calls = ref 0 in
  let firecracker_inventory () =
    incr calls;
    let actual : Sandbox_fleet.firecracker_observation =
      { guest_name = "previous-network-guest"; network_mode = Network_inherit
      ; presence = Gp_running; socket = Sock_present "vsock"
      ; size = { gs_cpus = Some 2; gs_memory_mib = Some 512 } } in
    Ok [guest.mg_keeper, actual] in
  let observed = fleet ~firecracker_inventory Ssh_probe_pending in
  let selected name = List.find (fun row -> row.mg_keeper = name) observed.fs_microvm_guests in
  Alcotest.(check int) "one provider read for both Keepers" 1 !calls;
  Alcotest.(check bool) "only Firecracker knows its running generation" true
    ((selected "fc-first").mg_presence = Gp_running &&
     (selected "fc-first").mg_agent_socket = Sock_present "vsock" &&
     (selected "fc-first").mg_guest_name = "previous-network-guest" &&
     (selected "fc-first").mg_network_mode = Network_inherit &&
     (selected "fc-first").mg_guest_size.gs_cpus = Some 2 &&
     (selected "fc-second").mg_presence = Gp_absent &&
     (selected "apple").mg_presence = Gp_probe_pending);
  Alcotest.(check int) "Apple observations count only Apple guests" 1
    probed.fs_summary.sum_microvm_running;
  let presence name =
    (List.find (fun (guest : microvm_guest) -> String.equal guest.mg_keeper name)
       probed.fs_microvm_guests).mg_presence
  in
  Alcotest.(check bool) "observed Apple" true (presence "apple" = Gp_running);
  Alcotest.(check bool) "other inventory unknown" true (presence "another" = Gp_unavailable);
  (match probed.fs_probe_state.phase with
   | Probe_error detail -> Alcotest.(check string) "probe error retained" "refresh" detail
   | Probe_fresh | Probe_warming | Probe_stale -> Alcotest.fail "the probe error was lost");
  (match probed.fs_ssh_pools with
   | [ pool ] ->
     Alcotest.(check (option string)) "endpoint note" (Some "selected") pool.sp_note;
     Alcotest.(check bool) "endpoint reachability" true
       (pool.sp_reachability = Ssh_reachable { rtt_ms = 7.; measured_at = now })
   | pools -> Alcotest.failf "expected one pool, got %d" (List.length pools));
  (match Sandbox_fleet.find_keeper_sandbox ~keeper:"remote" warm, warm.fs_ssh_pools with
   | Some (Ks_ssh_bound bound), [ pool ] ->
     Alcotest.(check string) "a bound Keeper has its declared pool" pool.sp_pool_name
       bound.sbk_pool.sp_pool_name;
     Alcotest.(check string) "and its own session" "remote" bound.sbk_session.sks_keeper
   | _ -> Alcotest.fail "the SSH Keeper is not bound to its pool");
  write_file runtime "[exec.ssh.endpoints.dev]\nhost = 42\n";
  match Sandbox_fleet.find_keeper_sandbox ~keeper:"remote" (fleet Ssh_probe_pending) with
  | Some (Ks_ssh_unbound unbound) ->
    Alcotest.(check (option string)) "a catalog failure keeps the endpoint's name"
      (Some "dev") (Sandbox_fleet.remote_endpoint unbound);
    Alcotest.(check bool) "and is not a missing name" true
      (Sandbox_fleet.binding_state unbound = Sb_catalog_unavailable)
  | Some (Ks_microvm _ | Ks_ssh_bound _ | Ks_docker _) | None ->
    Alcotest.fail "the Keeper's endpoint was not reported unavailable"

let observed_calls ?(max_callers = None) callers =
  let module S = Tool_metrics_series in
  let window = Result.get_ok
      (S.window ~since:3600. ~until:90000. ~width:S.Hour ~utc_offset_min:0)
  in
  let builder = S.builder window in
  List.iteri (fun i (caller, disposition) ->
    S.add builder { ts = 4200.; caller; disposition; tool_name = "Execute"
                  ; duration_ms = float_of_int i; result_bytes = None; failure_class = None }
    |> Result.get_ok) callers;
  S.finish ~max_callers builder
;;

let test_sandbox_usage () =
  let open Sandbox_tool_metrics in
  let open Tool_metrics_series in
  let unavailable reason actual =
    Alcotest.(check bool) "no made-up count" true (actual = Unobserved reason)
  in
  let measured coverage calls = function
    | Unobserved _ -> Alcotest.fail "missing measurement"
    | Measured measurement ->
      Alcotest.(check bool) "attribution" true (measurement.coverage = coverage);
      Alcotest.(check int) "observed calls" calls measurement.stats.call_count
  in
  List.iter (fun (read, reason) ->
    let observation = source read in
    List.iter (unavailable reason)
      [fleet observation; keeper observation "a"; pool observation []; pool observation ["a"]])
    [None, Not_requested; Some (Error "unavailable"), Read_failed];
  let observation ?max_callers rows = source (Some (Ok (observed_calls ?max_callers rows))) in
  let quiet = observation [] in
  measured All_recorded 0 (fleet quiet);
  measured All_recorded 0 (keeper quiet "a");
  let rows = [ Some "a", Failed; Some "b", Completed; None, Deferred ] in
  let partial = observation rows in
  measured All_recorded 3 (fleet partial);
  measured Attributed_only 1 (keeper partial "a");
  measured Attributed_only 0 (keeper partial "c");
  let group = pool partial ["b"; "a"; "a"] in
  measured Attributed_only 2 group;
  (match group with
   | Measured { stats; _ } ->
     Alcotest.(check bool) "pool preserves counts but cannot combine ranks" true
       (stats.failure_count = 1 && stats.p50_ms = None && stats.p95_ms = None
        && stats.max_ms = Some 1.)
   | Unobserved _ -> Alcotest.fail "missing pool");
  let limited = observation ~max_callers:(Some 1) rows in
  measured All_recorded 3 (fleet limited);
  measured Attributed_only 1 (keeper limited "a");
  unavailable Caller_omitted (keeper limited "b");
  unavailable Caller_omitted (pool limited ["a"; "b"]);
  (* Each small increment rounds away near max_float. Grouping by caller
     first makes beta's combined duration large enough to overflow. *)
  let window = Result.get_ok (window ~since:3600. ~until:90000. ~width:Hour ~utc_offset_min:0) in
  let builder = builder window in
  let record caller duration_ms =
    add builder { ts = 4200.; caller = Some caller; disposition = Completed; tool_name = "Execute"
                ; duration_ms; result_bytes = None; failure_class = None }
    |> Result.get_ok
  in
  record "alpha" Float.max_float;
  let small = Float.ldexp 1. 969 in
  record "beta" small;
  record "beta" small;
  let series = source (Some (Ok (finish builder))) in
  measured All_recorded 3 (fleet series);
  measured All_recorded 1 (keeper series "alpha");
  measured All_recorded 2 (keeper series "beta");
  unavailable Read_failed (pool series ["alpha"; "beta"])
;;

let sample_server_snapshot =
  let open Sandbox_fleet_types in
  let parity = Shim_matched { build_identity = "abc123def" } in
  let module Usage = Sandbox_tool_metrics in
  let events name dispositions = List.map (fun outcome -> Some name, outcome) dispositions in
  let usage =
    let open Tool_metrics_series in
    observed_calls
      (events "mv-live" (Deferred :: Failed :: Failed :: List.init 7 (fun _ -> Completed))
       @ events "ssh-live" [Completed; Failed; Completed])
    |> fun series -> Usage.source (Some (Ok series))
  in
  let guest =
    { mg_keeper = "mv-live"; mg_backend = "apple-container"; mg_guest_name = "masc-mv-live"
    ; mg_presence = Gp_running; mg_agent_socket = Sock_present "agent.sock"
    ; mg_shim_parity = parity; mg_network_mode = Keeper_types_profile_sandbox.Network_policy
    ; mg_guest_size = { gs_cpus = Some 2; gs_memory_mib = Some 2048 }
    ; mg_volume = Vol_declared "masc-work-mv-live"; mg_tool_metrics_24h = Usage.keeper usage "mv-live"
    }
  in
  let session =
    { sks_keeper = "ssh-live"
    ; sks_last_dispatch =
        Some (Dr_dispatch_failed
                { at_unix = 1700000118.; failure = Df_remote_timeout; detail = "timed out" })
    ; sks_tool_metrics_24h = Usage.keeper usage "ssh-live"
    }
  in
  let pool =
    { sp_pool_name = "gpu-box"; sp_host = "10.0.0.7"; sp_port = 2222; sp_unix_user = "masc"
    ; sp_channel = Exec_ssh_endpoint.Firecracker_pool { default_for_new_keepers = true; internet = false; guest_start_timeout_sec = 20 }
    ; sp_remote_root = "/masc-work"; sp_note = Some "offline workspace pool"
    ; sp_private_home = false; sp_max_sessions = 4; sp_active_sessions = None
    ; sp_reachability = Ssh_reachable { rtt_ms = 3.2; measured_at = 1700000120. }
    ; sp_shim_probe =
        Spr_answered
          { protocol_major = 2; release = Some "v1.2.3"; capabilities = [ "exec"; "stream" ]
          ; observed_at_unix = 1700000110.; boot_change = Bc_unchanged
          ; shim_parity = Shim_mismatch { shim = "0ther/clean"; server = Some "th1s/clean" } }
    ; sp_accounts =
        [ { sa_unix_user = "masc"; sa_active_sessions = None; sa_max_sessions = 4
          ; sa_keepers = [ session.sks_keeper ] } ]
    ; sp_keeper_sessions = [ session ]; sp_tool_metrics_24h = Usage.pool usage [session.sks_keeper]
    }
  in
  { fs_probe_state = { phase = Probe_fresh; measured_at = 1700000123.5 }
  ; fs_summary =
      { sum_microvm_declared = 1; sum_microvm_running = 1; sum_microvm_sockets_present = 1
      ; sum_microvm_shim_mismatch = 0; sum_ssh_pools = 1; sum_ssh_keepers = 1
      ; sum_ssh_unbound_keepers = 0; sum_ssh_active_sessions = None
      ; sum_ssh_max_sessions = 4; sum_docker_keepers = 0 }
  ; fs_shim_parity = parity; fs_microvm_guests = [ guest ]; fs_ssh_pools = [ pool ]
  ; fs_ssh_shims_not_placed =
      [ { snp_folder = "box"; snp_reason = "the new shim refuses its config" } ]
  ; fs_ssh_unbound_keepers = []; fs_docker_keepers = []
  ; fs_volume_gc_report_json = `Assoc [ "reclaimed_volumes", `Int 2 ]
  ; fs_host_storage_json = `Assoc [ "level", `String "normal" ]
  ; fs_tool_metrics_24h = Usage.fleet usage
  ; fs_unobserved_reasons = []
  }

let test_server_reader_hook_states_and_selection () =
  with_workspace @@ fun ~base_path ~config ->
  Masc_test_rbac_fixture.with_fixture ~base_path
    ~operator_keepers:[ "mv-live"; "ssh-live" ]
  @@ fun fx ->
  let trusted =
    match Authz_zone.read fx.zone with
    | Ok snapshot -> snapshot
    | Error _ -> Alcotest.fail "Authz_zone.read failed"
  in
  let authz_state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
  let admin_session = auth_session_caller ~trusted ~fx fx.admin_session in
  let open Yojson.Safe.Util in
  (* A single-Keeper measurement answers only this selection. The fleet
     and other Keepers are still waiting on the full inventory. *)
  seed_keeper_toml ~base_path ~name:"ssh-live" ~profile:"remote_ssh" ();
  let probe : Sandbox_fleet_types.probe_state = { phase = Probe_fresh; measured_at = 120. } in
  let detail =
    let view = Sandbox_fleet.build ~base_path ~probe ~endpoints:(Ok []) () in
    match Sandbox_fleet.find_keeper_sandbox ~keeper:"ssh-live" view with
    | Some detail -> detail
    | None -> Alcotest.fail "missing named test observation"
  in
  let fleet_calls = ref 0 in
  Graphql_sandboxes.For_testing.with_server_fleet_reader
    ~keepers:(fun ~base_path:_ -> [probe, detail])
    (Some (fun ~base_path:_ -> incr fleet_calls; Graphql_sandboxes.Server_probe_pending))
    (fun () ->
      let read query =
        exec_ok ~config ~caller:admin_session ~authz_state query |> member "data" in
      let picked = read {|{ keeperSandbox(keeper:"ssh-live") {
        ... on KeeperSandboxFound { keeper probeState { measuredAtUnix } } } }|}
        |> member "keeperSandbox" in
      Alcotest.(check string) "cached detail names the right Keeper" "ssh-live"
        (picked |> member "keeper" |> to_string);
      Alcotest.(check (float 0.)) "selected measurement time" 120.
        (picked |> member "probeState" |> member "measuredAtUnix" |> to_number);
      Alcotest.(check int) "reading the result does not start the full inventory" 0 !fleet_calls;
      let rest = read {|{ sandboxes { __typename } keeperSandbox(keeper:"mv-live") { __typename } }|} in
      Alcotest.(check string) "the fleet stays pending" "SandboxFleetPending"
        (rest |> member "sandboxes" |> member "__typename" |> to_string);
      Alcotest.(check string) "another detail stays pending" "KeeperSandboxPending"
        (rest |> member "keeperSandbox" |> member "__typename" |> to_string);
      Alcotest.(check int) "the two other reads share one inventory" 1 !fleet_calls);
  (* 1. Pending observation *)
  Graphql_sandboxes.For_testing.with_server_fleet_reader
    (Some (fun ~base_path:_ -> Graphql_sandboxes.Server_probe_pending))
    (fun () ->
      let fleet =
        exec_ok ~config ~caller:admin_session ~authz_state
          "{ sandboxes { __typename ... on SandboxFleetPending { pending } } }"
      in
      Alcotest.(check string) "pending fleet typename" "SandboxFleetPending"
        (fleet |> member "data" |> member "sandboxes" |> member "__typename"
       |> to_string);
      Alcotest.(check bool) "pending flag true" true
        (fleet |> member "data" |> member "sandboxes" |> member "pending"
       |> to_bool);
      let keeper =
        exec_ok ~config ~caller:admin_session ~authz_state
          "{ keeperSandbox(keeper: \"mv-live\") { __typename ... on KeeperSandboxPending { keeper message } } }"
      in
      Alcotest.(check string) "pending keeper typename" "KeeperSandboxPending"
        (keeper |> member "data" |> member "keeperSandbox" |> member "__typename"
       |> to_string));
  (* 2. Unavailable observation *)
  Graphql_sandboxes.For_testing.with_server_fleet_reader
    (Some
       (fun ~base_path:_ ->
         Graphql_sandboxes.Server_unavailable "probe store down"))
    (fun () ->
      let fleet =
        exec_ok ~config ~caller:admin_session ~authz_state
          "{ sandboxes { __typename ... on SandboxFleetUnavailable { message } } }"
      in
      Alcotest.(check string) "unavailable fleet typename"
        "SandboxFleetUnavailable"
        (fleet |> member "data" |> member "sandboxes" |> member "__typename"
       |> to_string);
      Alcotest.(check string) "unavailable fleet message" "probe store down"
        (fleet |> member "data" |> member "sandboxes" |> member "message"
       |> to_string);
      let keeper =
        exec_ok ~config ~caller:admin_session ~authz_state
          "{ keeperSandbox(keeper: \"mv-live\") { __typename ... on KeeperSandboxUnavailable { message } } }"
      in
      Alcotest.(check string) "unavailable keeper typename"
        "KeeperSandboxUnavailable"
        (keeper |> member "data" |> member "keeperSandbox" |> member "__typename"
       |> to_string));
  (* A completed refresh becomes visible on the next request, including when
     the first and second selections name different fields. *)
  let reads = ref 0 in
  Graphql_sandboxes.For_testing.with_server_fleet_reader
    (Some (fun ~base_path:_ ->
       incr reads;
       if !reads = 1 then Graphql_sandboxes.Server_probe_pending
       else Graphql_sandboxes.Server_snapshot sample_server_snapshot))
    (fun () ->
      let query () =
        exec_ok ~config ~caller:admin_session ~authz_state
          {|{
              sandboxes { __typename }
              named: keeperSandbox(keeper: "mv-live") { __typename }
            }|}
        |> member "data"
      in
      let first = query () in
      Alcotest.(check int) "one reading per request" 1 !reads;
      Alcotest.(check string) "detail shares pending inventory" "KeeperSandboxPending"
        (first |> member "named" |> member "__typename" |> to_string);
      let second = query () in
      Alcotest.(check string) "next request sees completed refresh" "KeeperSandboxFound"
        (second |> member "named" |> member "__typename" |> to_string);
      Alcotest.(check int) "separate requests retain distinct readings" 2 !reads);
  Graphql_sandboxes.For_testing.with_server_fleet_reader
    (Some (fun ~base_path:_ -> Graphql_sandboxes.Server_snapshot sample_server_snapshot))
    (fun () ->
      let fleet =
        exec_ok ~config ~caller:admin_session ~authz_state
          {|{ sandboxes { ... on SandboxFleetSnapshot {
                sshPools { shimProbe { ... on SandboxShimProbeAnswered {
                  shimParity { ... on SandboxShimMismatch { shimIdentity serverIdentity } } } } }
                sshShimsNotPlaced { folder reason }
             } } }|}
        |> member "data" |> member "sandboxes"
      in
      let same label expected actual =
        Alcotest.(check string) label (Yojson.Safe.to_string expected)
          (Yojson.Safe.to_string actual)
      in
      same "an SSH machine's shim is compared by the source it names"
        (`Assoc [ "shimIdentity", `String "0ther/clean"; "serverIdentity", `String "th1s/clean" ])
        (fleet |> member "sshPools" |> index 0 |> member "shimProbe" |> member "shimParity");
      same "and a machine that kept its old shim is listed with the reason"
        (`List
           [ `Assoc
               [ "folder", `String "box"; "reason", `String "the new shim refuses its config" ] ])
        (fleet |> member "sshShimsNotPlaced"));
  let before_gc =
    { sample_server_snapshot with
      fs_volume_gc_report_json = Server_sandbox_volume_gc_report.envelope_json ~base_path ()
    ; fs_host_storage_json = `Null }
  in
  Graphql_sandboxes.For_testing.with_server_fleet_reader
    (Some (fun ~base_path:_ -> Graphql_sandboxes.Server_snapshot before_gc))
    (fun () ->
      let fields =
        exec_ok ~config ~caller:admin_session ~authz_state
          "{ sandboxes { ... on SandboxFleetSnapshot { volumeGcReportJson hostStorageJson } } }"
        |> member "data" |> member "sandboxes" |> to_assoc
      in
      List.iter (fun name ->
          Alcotest.(check bool) ("unavailable " ^ name) true
            (List.assoc name fields = `Null))
        [ "volumeGcReportJson"; "hostStorageJson" ]);
  let module F = Sandbox_fleet_types in
  let open Tool_metrics_series in
  let cases =
    [ None, "NOT_REQUESTED"
    ; Some (Error "metrics unavailable"), "READ_FAILED"
    ; Some (Ok (observed_calls ~max_callers:(Some 0) [Some "mv-live", Completed])),
      "CALLER_OMITTED" ]
  in
  seed_keeper_toml ~base_path ~name:"mv-live" ~profile:"microvm" ();
  List.iter (fun (tool_series, expected) ->
    let probe = { F.phase = Probe_fresh; measured_at = 90001. } in
    let view = Sandbox_fleet.build ~base_path ~probe ~endpoints:(Ok []) ?tool_series () in
    Graphql_sandboxes.For_testing.with_server_fleet_reader
      (Some (fun ~base_path:_ -> Graphql_sandboxes.Server_snapshot view))
      (fun () ->
         let result = exec_ok ~config ~caller:admin_session ~authz_state
           {|{ keeperSandbox(keeper:"mv-live") {
                  ... on KeeperSandboxFound { sandbox {
                    ... on SandboxMicrovmGuest { toolMetrics24h {
                       __typename ... on SandboxToolUnobserved { reason }
                       ... on SandboxToolMeasurement { stats { callCount } }
                    } }
                  } }
              } }|} in
         Alcotest.(check (list string)) "absence is queryable" [] (error_messages result);
         let metric = result |> member "data" |> member "keeperSandbox"
                       |> member "sandbox" |> member "toolMetrics24h" in
         Alcotest.(check string) "GraphQL reason" expected (metric |> member "reason" |> to_string);
         Alcotest.(check bool) "no GraphQL stats" false (List.mem_assoc "stats" (to_assoc metric))))
    cases;
  (* 3. Encode each channel from the same arbitrary endpoint name. *)
  let check_channel (channel : Exec_ssh_endpoint.channel) expected_channel =
  let snapshot =
    { sample_server_snapshot with
      fs_ssh_pools =
        List.map
          (fun (pool : Sandbox_fleet_types.ssh_pool) -> { pool with sp_channel = channel })
          sample_server_snapshot.fs_ssh_pools }
  in
  Graphql_sandboxes.For_testing.with_server_fleet_reader
    (Some
       (fun ~base_path:_ ->
         Graphql_sandboxes.Server_snapshot snapshot))
    (fun () ->
      let fleet_q =
        {|{
          sandboxes {
            __typename
            ... on SandboxFleetSnapshot {
              probeState { kind measuredAtUnix }
              summary { microvmRunning sshPools sshKeepers sshMaxSessions }
              shimParity { __typename ... on SandboxShimMatched { buildIdentity } }
              volumeGcReportJson
              hostStorageJson
              toolMetrics24h {
                __typename
                ... on SandboxToolMeasurement {
                  coverage stats { callCount deferredCount failureCount failureUnclassifiedCount
                    totalMs maxMs failureClasses { dependencyUnavailable runtimeFailure } }
                }
                ... on SandboxToolUnobserved { reason }
              }
              microvmGuests {
                keeper
                presence
                networkMode
                guestSize { cpus memoryMib }
                agentSocket { __typename ... on SandboxSocketPresent { pathBasename } }
                volume { __typename ... on SandboxWorkVolumeDeclared { name } }
              }
              sshPools {
                poolName
                channel
                port
                privateHome
                reachability { __typename ... on SandboxSshReachable { rttMs } }
                shimProbe { __typename ... on SandboxShimProbeAnswered { protocolMajor release capabilities bootChange } }
              }
            }
          }
        }|}
      in
      let fleet_resp =
        exec_ok ~config ~caller:admin_session ~authz_state fleet_q
      in
      Alcotest.(check (list string)) "server snapshot fleet has no errors" []
        (error_messages fleet_resp);
      let snap = fleet_resp |> member "data" |> member "sandboxes" in
      let usage = snap |> member "toolMetrics24h" in
      Alcotest.(check string) "observed calls" "SandboxToolMeasurement"
        (usage |> member "__typename" |> to_string);
      Alcotest.(check string) "complete fleet" "ALL_RECORDED"
        (usage |> member "coverage" |> to_string);
      let stats = usage |> member "stats" in
      Alcotest.(check (list int)) "fleet call outcomes" [13; 1; 3; 3]
        (List.map (fun field -> stats |> member field |> to_int)
           ["callCount"; "deferredCount"; "failureCount"; "failureUnclassifiedCount"]);
      Alcotest.(check (list (float 0.))) "fleet latencies" [78.; 12.]
        (List.map (fun field -> stats |> member field |> to_float) ["totalMs"; "maxMs"]);
      Alcotest.(check string) "probe kind FRESH" "FRESH"
        (snap |> member "probeState" |> member "kind" |> to_string);
      Alcotest.(check string) "the channel is independent of the name" expected_channel
        (snap |> member "sshPools" |> index 0 |> member "channel" |> to_string);
      Alcotest.(check string) "shimParity matched buildIdentity" "abc123def"
        (snap |> member "shimParity" |> member "buildIdentity" |> to_string);
      Alcotest.(check string) "volumeGcReportJson preserved"
        {|{"reclaimed_volumes":2}|}
        (snap |> member "volumeGcReportJson" |> to_string);
      Alcotest.(check string) "hostStorageJson preserved"
        {|{"level":"normal"}|}
        (snap |> member "hostStorageJson" |> to_string);
      let ssh_keeper_resp =
        exec_ok ~config ~caller:admin_session ~authz_state
          {|{
            keeperSandbox(keeper: "ssh-live") {
              __typename
              ... on KeeperSandboxFound {
                keeper
                probeState { kind }
                sandbox {
                  __typename
                  ... on SandboxSshBoundKeeper {
                    keeper
                    backend
                    pool { poolName host channel }
                    session {
                      keeper
                      lastDispatch {
                        __typename
                        ... on SandboxDispatchFailed { failure detail }
                      }
                    }
                  }
                }
              }
            }
          }|}
      in
      Alcotest.(check (list string)) "ssh-live lookup has no errors" []
        (error_messages ssh_keeper_resp);
      let sb =
        ssh_keeper_resp |> member "data" |> member "keeperSandbox"
        |> member "sandbox"
      in
      Alcotest.(check string) "ssh-live bound typename" "SandboxSshBoundKeeper"
        (sb |> member "__typename" |> to_string);
      Alcotest.(check string) "ssh-live poolName" "gpu-box"
        (sb |> member "pool" |> member "poolName" |> to_string);
      Alcotest.(check string) "the assigned Keeper sees the same channel" expected_channel
        (sb |> member "pool" |> member "channel" |> to_string);
      Alcotest.(check string) "ssh-live dispatch failure" "REMOTE_TIMEOUT"
        (sb |> member "session" |> member "lastDispatch" |> member "failure"
       |> to_string))
  in
  check_channel Shell "SHELL";
  List.iter
    (fun default_for_new_keepers ->
      check_channel (Firecracker_pool { default_for_new_keepers; internet = false; guest_start_timeout_sec = 20 })
        (if default_for_new_keepers then "FIRECRACKER_DEFAULT" else "FIRECRACKER_POOL"))
    [false; true]

let () =
  Alcotest.run "test_graphql_sandboxes"
    [ ( "usage"
      , [ Alcotest.test_case "availability, ownership and missing caller identity"
            `Quick test_sandbox_usage ] )
    ; ( "permissions_and_keeper_access"
      , [ Alcotest.test_case "field_permissions, CanAdmin, Sandbox_or_stop, PAT scopes"
            `Quick test_permissions_and_keeper_access_policy
        ; Alcotest.test_case "the right is asked before the name" `Quick
            test_the_right_is_asked_before_the_name
        ] )
    ; ( "standalone_fallback"
      , [ Alcotest.test_case "warm fallback fleet snapshot and per-keeper lookups"
            `Quick test_standalone_fallback_fleet_and_keeper_lookup
        ] )
    ; ( "inventory"
      , [ Alcotest.test_case "the measurement route publishes a selected detail and preserves it on failure"
            `Quick test_individual_measurement_route
        ; Alcotest.test_case "one measurement selects its declared backend and endpoint"
            `Quick test_individual_observation_stays_selected
        ; Alcotest.test_case "observations stay with their backend and detail"
            `Quick test_observations_join_their_own_backend
        ; Alcotest.test_case "internet access is read from the Keeper's file"
            `Quick test_internet_access_is_read_from_the_file
        ] )
    ; ( "server_reader_hook"
      , [ Alcotest.test_case "pending, unavailable, and full server snapshot selection"
            `Quick test_server_reader_hook_states_and_selection
        ] )
    ]
