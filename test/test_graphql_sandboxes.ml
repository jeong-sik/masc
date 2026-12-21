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

let test_rest_inventory () =
  with_workspace @@ fun ~base_path ~config:_ ->
  let module Server = Server_dashboard_http_infra_sandboxes in
  let module Inventory = Keeper_microvm_guest_inventory in
  let open Yojson.Safe.Util in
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
  let runtime = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
  write_file runtime {|[exec.ssh.endpoints.dev]
host = "builder.local"
user = "guest"
remote_root = "/srv/guest"
note = "selected"
|};
  seed_keeper_toml ~base_path ~name:"remote" ~profile:"remote_ssh" ~remote_endpoint:"dev" ();
  let lookup name rows =
    List.find (fun row -> member "keeper" row |> to_string = name) rows
  in
  let now = 1234. in
  let warm = Server.build_snapshot_json ~base_path ~now () |> member "data" in
  let guests = member "microvm_guests" warm |> to_list in
  let apple_row row =
    `Assoc [ "id", member "guest_name" row; "status", `Assoc [ "state", `String "running" ] ]
  in
  let inventory =
    match Inventory.For_testing.inventory_of_apple_json
            (Yojson.Safe.to_string (`List (List.map apple_row guests))) with
    | Ok inv -> inv
    | Error error -> Alcotest.fail (Inventory.error_message error)
  in
  let reachable = Server.Ssh_reachable { rtt_ms = 7.; measured_at = now } in
  let data =
    Server.build_snapshot_json ~base_path ~now ~probe_state:(Server.Probe_error "refresh")
      ~apple_inventory:(Some (Ok inventory)) ~ssh_reachability:[ "dev", reachable ] ()
    |> member "data"
  in
  Alcotest.(check int) "Apple observations count only Apple guests" 1
    (member "summary" data |> member "microvm_running" |> to_int);
  let presence name =
    member "microvm_guests" data |> to_list |> lookup name |> member "presence" |> to_string
  in
  Alcotest.(check string) "observed Apple" "running" (presence "apple");
  Alcotest.(check string) "other inventory unknown" "unavailable" (presence "another");
  Alcotest.(check string) "probe error retained" "refresh"
    (member "probe_state" data |> member "error" |> to_string);
  let pool = member "ssh_pools" data |> to_list |> List.hd in
  Alcotest.(check string) "endpoint note" "selected" (member "note" pool |> to_string);
  Alcotest.(check string) "endpoint reachability" "reachable"
    (member "reachability" pool |> member "status" |> to_string);
  let get keeper =
    match Server.get_keeper_json ~base_path ~now ~keeper () with
    | Ok response -> member "data" response |> member "sandbox"
    | Error (_, err) -> Alcotest.fail (Yojson.Safe.to_string err)
  in
  Alcotest.(check bool) "guest row and detail agree" true
    (Yojson.Safe.equal (lookup "apple" guests) (get "apple"));
  let remote = get "remote" in
  let warm_pool = member "ssh_pools" warm |> to_list |> List.hd in
  Alcotest.(check bool) "bound detail has its declared pool" true
    (Yojson.Safe.equal warm_pool (member "pool" remote));
  Alcotest.(check bool) "bound detail has the corresponding session" true
    (Yojson.Safe.equal (member "keeper_sessions" warm_pool |> to_list |> lookup "remote")
       (member "session" remote));
  write_file runtime "[exec.ssh.endpoints.dev]\nhost = 42\n";
  let detail = get "remote" in
  Alcotest.(check string) "REST retains the endpoint on catalog failure" "dev"
    (member "remote_endpoint" detail |> to_string);
  Alcotest.(check string) "REST distinguishes catalog failure from a missing name"
    "catalog_unavailable" (member "binding_state" detail |> to_string)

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
    ; sp_remote_root = "/srv/masc"; sp_note = Some "primary build host"
    ; sp_private_home = true; sp_max_sessions = 4; sp_active_sessions = None
    ; sp_reachability = Ssh_reachable { rtt_ms = 3.2; measured_at = 1700000120. }
    ; sp_shim_probe =
        Spr_answered
          { protocol_major = 2; release = Some "v1.2.3"; capabilities = [ "exec"; "stream" ]
          ; observed_at_unix = 1700000110.; boot_change = Bc_unchanged }
    ; sp_last_dispatch =
        Some (Dr_payload_finished
                { at_unix = 1700000115.; process_status = Proc_exited; code = Some 0 })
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
    let metric =
      Server_dashboard_http_infra_sandboxes.build_snapshot_json
        ~base_path ~now:probe.measured_at ~probe_state:probe.phase ~tool_series ()
      |> member "data" |> member "microvm_guests" |> to_list
      |> List.find (fun row -> member "keeper" row |> to_string = "mv-live")
      |> member "tool_metrics_24h"
    in
    Alcotest.(check string) "REST reason" (String.lowercase_ascii expected)
      (metric |> member "reason" |> to_string);
    Alcotest.(check bool) "REST has no fabricated zero" false
      (List.mem_assoc "calls" (to_assoc metric));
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
  (* 3. Full server snapshot selection *)
  Graphql_sandboxes.For_testing.with_server_fleet_reader
    (Some
       (fun ~base_path:_ ->
         Graphql_sandboxes.Server_snapshot sample_server_snapshot))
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
    [ ( "usage"
      , [ Alcotest.test_case "availability, ownership and missing caller identity"
            `Quick test_sandbox_usage ] )
    ; ( "permissions_and_keeper_access"
      , [ Alcotest.test_case "field_permissions, CanAdmin, Sandbox_or_stop, PAT scopes"
            `Quick test_permissions_and_keeper_access_policy
        ] )
    ; ( "standalone_fallback"
      , [ Alcotest.test_case "warm fallback fleet snapshot and per-keeper lookups"
            `Quick test_standalone_fallback_fleet_and_keeper_lookup
        ] )
    ; ( "rest_inventory"
      , [ Alcotest.test_case "observations stay with their backend and detail"
            `Quick test_rest_inventory
        ] )
    ; ( "server_reader_hook"
      , [ Alcotest.test_case "pending, unavailable, and full server snapshot selection"
            `Quick test_server_reader_hook_states_and_selection
        ] )
    ]
