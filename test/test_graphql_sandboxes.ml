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
  let rec rm path =
    if Sys.file_exists path then
      if Sys.is_directory path then begin
        Array.iter (fun name -> rm (Filename.concat path name)) (Sys.readdir path);
        Unix.rmdir path
      end
      else Unix.unlink path
  in
  try rm dir with Unix.Unix_error _ | Sys_error _ -> ()

let write_file path content =
  mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun ch -> Out_channel.output_string ch content)

let with_workspace f =
  Masc_test_deps.with_process_env "MASC_CONFIG_DIR" None @@ fun () ->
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
        f ~base_path ~config))

let exec_ok ~config ?(caller = Masc_test_deps.operator_caller ())
    ?authz_state ?variables_json query =
  let resp =
    Graphql_api.handle_query ~config ~caller ?authz_state ?variables_json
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
         && perm = Graphql_api.Holds Masc_domain.CanAdmin)
       Graphql_api.field_permissions);
  Alcotest.(check bool)
    "field_permissions declares Query.keeperSandbox with CanReadState"
    true
    (List.exists
       (fun (parent, field, perm) ->
         parent = "Query" && field = "keeperSandbox"
         && perm = Graphql_api.Holds Masc_domain.CanReadState)
       Graphql_api.field_permissions);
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
  (* Query.keeperSandbox fails closed when authz_state is absent. *)
  let no_authz =
    exec_ok ~config ~caller:admin_session
      "{ keeperSandbox(keeper: \"op-keeper\") { __typename } }"
  in
  Alcotest.(check (list string))
    "Query.keeperSandbox fails closed when authz_state is None"
    [ "Keeper authorization state is not configured" ]
    (error_messages no_authz);
  Alcotest.(check bool)
    "missing authz_state omits FORBIDDEN extension" true
    (Yojson.Safe.Util.member "extensions" (only_error no_authz) = `Null);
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
  check_forbidden
    "admin PAT with Effect_scope.all (not naming Manage_operator_keeper) denied operator keeper"
    (exec_ok ~config ~caller:admin_pat ~authz_state (keeper_query "op-keeper"));
  check_forbidden "admin PAT denied worker person keeper under Sandbox_or_stop"
    (exec_ok ~config ~caller:admin_pat ~authz_state
       (keeper_query "worker-keeper"));
  check_forbidden "player denied Query.keeperSandbox"
    (exec_ok ~config ~caller:player_session ~authz_state
       (keeper_query "worker-keeper"))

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
            toolMetrics24h { calls failures }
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

let sample_server_envelope_json : Yojson.Safe.t =
  `Assoc
    [ "ok", `Bool true
    ; ( "data"
      , `Assoc
          [ ( "probe_state"
            , `Assoc
                [ "kind", `String "fresh"
                ; "measured_at_unix", `Float 1700000123.5
                ; "error", `Null
                ] )
          ; ( "summary"
            , `Assoc
                [ "microvm_declared", `Int 1
                ; "microvm_running", `Int 1
                ; "microvm_sockets_present", `Int 1
                ; "microvm_shim_mismatch", `Int 0
                ; "ssh_pools", `Int 1
                ; "ssh_keepers", `Int 1
                ; "ssh_unbound_keepers", `Int 0
                ; "ssh_active_sessions", `Null
                ; "ssh_max_sessions", `Int 4
                ; "docker_keepers", `Int 0
                ] )
          ; ( "shim_parity"
            , `Assoc
                [ "status", `String "matched"
                ; "build_identity", `String "abc123def"
                ] )
          ; ( "microvm_guests"
            , `List
                [ `Assoc
                    [ "keeper", `String "mv-live"
                    ; "backend", `String "apple-container"
                    ; "guest_name", `String "masc-mv-live"
                    ; "presence", `String "running"
                    ; ( "agent_socket"
                      , `Assoc
                          [ "status", `String "socket_present"
                          ; "path_basename", `String "agent.sock"
                          ] )
                    ; ( "shim_parity"
                      , `Assoc
                          [ "status", `String "matched"
                          ; "build_identity", `String "abc123def"
                          ] )
                    ; "network_mode", `String "policy"
                    ; ( "guest_size"
                      , `Assoc [ "cpus", `Int 2; "memory_mib", `Int 2048 ] )
                    ; ( "volume"
                      , `Assoc
                          [ "status", `String "declared"
                          ; "name", `String "masc-work-mv-live"
                          ] )
                    ; ( "tool_metrics_24h"
                      , `Assoc
                          [ "calls", `Int 10
                          ; "deferred", `Int 1
                          ; "failures", `Int 2
                          ; "failure_unclassified", `Int 0
                          ; "p50_ms", `Float 12.5
                          ; "p95_ms", `Float 48.0
                          ; "max_ms", `Float 99.0
                          ; ( "failure_classes"
                            , `Assoc
                                [ "dependency_unavailable", `Int 1
                                ; "runtime_failure", `Int 1
                                ; "policy_rejection", `Int 0
                                ; "workflow_rejection", `Int 0
                                ; "operator_cancelled", `Int 0
                                ] )
                          ] )
                    ]
                ] )
          ; ( "ssh_pools"
            , `List
                [ `Assoc
                    [ "pool_name", `String "gpu-box"
                    ; "host", `String "10.0.0.7"
                    ; "port", `Int 2222
                    ; "unix_user", `String "masc"
                    ; "remote_root", `String "/srv/masc"
                    ; "note", `String "primary build host"
                    ; "private_home", `Bool true
                    ; "max_sessions", `Int 4
                    ; "active_sessions", `Null
                    ; ( "reachability"
                      , `Assoc
                          [ "status", `String "reachable"
                          ; "rtt_ms", `Float 3.2
                          ; "measured_at_unix", `Float 1700000120.0
                          ] )
                    ; ( "shim_probe"
                      , `Assoc
                          [ "status", `String "answered"
                          ; "protocol_major", `Int 2
                          ; "release", `String "v1.2.3"
                          ; "capabilities", `List [ `String "exec"; `String "stream" ]
                          ; "observed_at_unix", `Float 1700000110.0
                          ; "boot_change", `String "unchanged"
                          ] )
                    ; ( "last_dispatch"
                      , `Assoc
                          [ "kind", `String "payload_finished"
                          ; "at_unix", `Float 1700000115.0
                          ; "process_status", `String "exited"
                          ; "code", `Int 0
                          ] )
                    ; ( "accounts"
                      , `List
                          [ `Assoc
                              [ "unix_user", `String "masc"
                              ; "active_sessions", `Null
                              ; "max_sessions", `Int 4
                              ; "keepers", `List [ `String "ssh-live" ]
                              ]
                          ] )
                    ; ( "keeper_sessions"
                      , `List
                          [ `Assoc
                              [ "keeper", `String "ssh-live"
                              ; ( "last_dispatch"
                                , `Assoc
                                    [ "kind", `String "dispatch_failed"
                                    ; "at_unix", `Float 1700000118.0
                                    ; "failure", `String "remote_timeout"
                                    ; "detail", `String "timed out"
                                    ] )
                              ; ( "tool_metrics_24h"
                                , `Assoc
                                    [ "calls", `Int 3
                                    ; "deferred", `Int 0
                                    ; "failures", `Int 1
                                    ; "failure_unclassified", `Int 0
                                    ; "p50_ms", `Null
                                    ; "p95_ms", `Null
                                    ; "max_ms", `Float 1200.0
                                    ; ( "failure_classes"
                                      , `Assoc
                                          [ "dependency_unavailable", `Int 0
                                          ; "runtime_failure", `Int 1
                                          ; "policy_rejection", `Int 0
                                          ; "workflow_rejection", `Int 0
                                          ; "operator_cancelled", `Int 0
                                          ] )
                                    ] )
                              ]
                          ] )
                    ; ( "tool_metrics_24h"
                      , `Assoc
                          [ "calls", `Int 3
                          ; "deferred", `Int 0
                          ; "failures", `Int 1
                          ; "failure_unclassified", `Int 0
                          ; "p50_ms", `Null
                          ; "p95_ms", `Null
                          ; "max_ms", `Float 1200.0
                          ; ( "failure_classes"
                            , `Assoc
                                [ "dependency_unavailable", `Int 0
                                ; "runtime_failure", `Int 1
                                ; "policy_rejection", `Int 0
                                ; "workflow_rejection", `Int 0
                                ; "operator_cancelled", `Int 0
                                ] )
                          ] )
                    ]
                ] )
          ; "ssh_unbound_keepers", `List []
          ; "docker_keepers", `List []
          ; "volume_gc_report", `Assoc [ "reclaimed_volumes", `Int 2 ]
          ; "host_storage", `Assoc [ "level", `String "normal" ]
          ; ( "tool_metrics_24h"
            , `Assoc
                [ "calls", `Int 13
                ; "deferred", `Int 1
                ; "failures", `Int 3
                ; "failure_unclassified", `Int 0
                ; "p50_ms", `Float 12.5
                ; "p95_ms", `Float 48.0
                ; "max_ms", `Float 1200.0
                ; ( "failure_classes"
                  , `Assoc
                      [ "dependency_unavailable", `Int 1
                      ; "runtime_failure", `Int 2
                      ; "policy_rejection", `Int 0
                      ; "workflow_rejection", `Int 0
                      ; "operator_cancelled", `Int 0
                      ] )
                ] )
          ; "unobserved_reasons", `List []
          ] )
    ]

let test_server_reader_hook_states_and_decoding () =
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
       else Graphql_sandboxes.Server_snapshot sample_server_envelope_json))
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
  (* 3. Full server snapshot decoding *)
  Graphql_sandboxes.For_testing.with_server_fleet_reader
    (Some
       (fun ~base_path:_ ->
         Graphql_sandboxes.Server_snapshot sample_server_envelope_json))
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
              toolMetrics24h { calls failures failureClasses { dependencyUnavailable runtimeFailure } }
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
                port
                privateHome
                reachability { __typename ... on SandboxSshReachable { rttMs } }
                shimProbe { __typename ... on SandboxShimProbeAnswered { protocolMajor release capabilities bootChange } }
                lastDispatch { __typename ... on SandboxPayloadFinished { processStatus code } }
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
      Alcotest.(check string) "probe kind FRESH" "FRESH"
        (snap |> member "probeState" |> member "kind" |> to_string);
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
                    pool { poolName host }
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
      Alcotest.(check string) "ssh-live dispatch failure" "REMOTE_TIMEOUT"
        (sb |> member "session" |> member "lastDispatch" |> member "failure"
       |> to_string))

let () =
  Alcotest.run "test_graphql_sandboxes"
    [ ( "permissions_and_keeper_access"
      , [ Alcotest.test_case "field_permissions, CanAdmin, Sandbox_or_stop, PAT scopes"
            `Quick test_permissions_and_keeper_access_policy
        ] )
    ; ( "standalone_fallback"
      , [ Alcotest.test_case "warm fallback fleet snapshot and per-keeper lookups"
            `Quick test_standalone_fallback_fleet_and_keeper_lookup
        ] )
    ; ( "server_reader_hook"
      , [ Alcotest.test_case "pending, unavailable, and full server snapshot decoding"
            `Quick test_server_reader_hook_states_and_decoding
        ] )
    ]
