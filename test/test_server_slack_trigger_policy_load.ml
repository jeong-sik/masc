open Alcotest
open Masc
open Test_server_slack_trigger_policy_fixture

module State = Channel_gate_slack_state

let ps p = Slack_gateway_state.trigger_policy_to_string p

let default_str = ps (Server_slack_trigger_policy.default_trigger_policy ())

let load_error_to_string error = Server_slack_trigger_policy.trigger_policy_load_error_to_string error

let test_with_env_restores_unset () =
  let key = "MASC_TEST_WITH_ENV_RESTORE_PROBE" in
  unsetenv key;
  with_env key "all" (fun () ->
    check (option string) "set inside scope" (Some "all") (Sys.getenv_opt key));
  check (option string) "restored unset" None (Sys.getenv_opt key)
;;

(* -- resolved_trigger_policy: runtime.toml > default -- *)

(* [base_path]'s runtime.toml, in the config root of that workspace. *)
let write_policy base_path raw =
  let path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
  Fs_compat.mkdir_p (Filename.dirname path);
  write_file path (Printf.sprintf "[slack]\ntrigger_policy = %S\n" raw)
;;

let test_valid_values_parse_through () =
  (* Each valid form resolves to exactly what the strict grammar yields, so the
     config boundary delegates rather than re-implementing the grammar. *)
  List.iter
    (fun raw ->
      let expected =
        match Slack_gateway_state.parse_trigger_policy raw with
        | Ok p -> ps p
        | Error msg -> failf "strict grammar rejected %S: %s" raw msg
      in
      with_temp_dir @@ fun dir ->
      write_policy dir raw;
      Masc_test_deps.with_workspace dir @@ fun () ->
      match Server_slack_trigger_policy.resolved_trigger_policy () with
      | Ok p ->
        check string (Printf.sprintf "%S resolves through" raw) expected (ps p)
      | Error e ->
        failf "expected %S to resolve, got error: %s" raw
          (load_error_to_string e))
    [ "mention_only"; "mention_or_thread"; "all" ]
;;

let test_invalid_value_is_load_error () =
  (* A typo must not resolve. Before masc#29078 this logged a WARN and returned
     Mention_or_thread, quietly widening the trigger surface. *)
  with_temp_dir @@ fun dir ->
  write_policy dir "mention_ony";
  Masc_test_deps.with_workspace dir @@ fun () ->
  match Server_slack_trigger_policy.resolved_trigger_policy () with
  | Error (Server_slack_trigger_policy.Trigger_policy_invalid _) -> ()
  | Error e -> failf "expected policy_invalid, got: %s" (load_error_to_string e)
  | Ok p -> failf "invalid value must not resolve, got %s" (ps p)
;;

let test_policy_that_names_a_person_is_load_error () =
  (* One Slack id cannot be the owner of every Keeper's app. A file that still
     names one stops the gateway: falling back would answer more people than
     the operator wrote down. *)
  with_temp_dir @@ fun dir ->
  write_policy dir "user_only:U123";
  Masc_test_deps.with_workspace dir @@ fun () ->
  match Server_slack_trigger_policy.resolved_trigger_policy () with
  | Error (Server_slack_trigger_policy.Trigger_policy_invalid _) -> ()
  | Error e -> failf "expected policy_invalid, got: %s" (load_error_to_string e)
  | Ok p -> failf "a policy that names a person must not resolve, got %s" (ps p)
;;

let test_blank_value_is_unset () =
  with_temp_dir @@ fun dir ->
  write_policy dir "   ";
  Masc_test_deps.with_workspace dir @@ fun () ->
  match Server_slack_trigger_policy.resolved_trigger_policy () with
  | Ok p -> check string "blank value is unset" default_str (ps p)
  | Error e -> failf "expected default, got error: %s" (load_error_to_string e)
;;

let test_all_unset_is_default () =
  with_temp_dir @@ fun dir ->
  Masc_test_deps.with_workspace dir @@ fun () ->
  match Server_slack_trigger_policy.resolved_trigger_policy () with
  | Ok p -> check string "default when nothing configured" default_str (ps p)
  | Error e -> failf "expected default, got error: %s" (load_error_to_string e)
;;

(* -- load_trigger_policy_from_toml: the TOML plane in isolation -- *)

let test_missing_runtime_toml_is_typed_missing () =
  let path = Filename.temp_file "masc-slack-trigger-policy-missing-" ".toml" in
  Sys.remove path;
  match Server_slack_trigger_policy.load_trigger_policy_from_toml ~path with
  | Ok Server_slack_trigger_policy.Runtime_toml_missing -> ()
  | Ok Server_slack_trigger_policy.Trigger_policy_missing ->
    fail "expected missing runtime.toml, got missing key"
  | Ok (Server_slack_trigger_policy.Trigger_policy_loaded policy) ->
    failf "expected missing runtime.toml, got policy %s" (ps policy)
  | Error error ->
    failf "expected typed missing, got %s" (load_error_to_string error)
;;

let test_dangling_runtime_toml_symlink_is_unreadable () =
  let link_path = Filename.temp_file "masc-slack-trigger-policy-link-" ".toml" in
  Sys.remove link_path;
  let missing_target = link_path ^ ".missing" in
  Unix.symlink missing_target link_path;
  Fun.protect
    ~finally:(fun () -> try Sys.remove link_path with Sys_error _ -> ())
    (fun () ->
       match Server_slack_trigger_policy.load_trigger_policy_from_toml ~path:link_path with
       | Error (Server_slack_trigger_policy.Runtime_toml_unreadable _) -> ()
       | Error error ->
         failf "expected unreadable dangling symlink, got %s" (load_error_to_string error)
       | Ok _ -> fail "dangling runtime.toml symlink must not enable fallback")
;;

let test_missing_key_is_deliberate_no_config () =
  with_temp_toml "[server]\nport = 8935\n" (fun path ->
    match Server_slack_trigger_policy.load_trigger_policy_from_toml ~path with
    | Ok Server_slack_trigger_policy.Trigger_policy_missing -> ()
    | Ok Server_slack_trigger_policy.Runtime_toml_missing -> fail "runtime.toml should exist"
    | Ok (Server_slack_trigger_policy.Trigger_policy_loaded policy) ->
      failf "expected missing Slack key, got policy %s" (ps policy)
    | Error error ->
      failf "expected missing Slack key, got %s" (load_error_to_string error))
;;

let test_malformed_runtime_toml_is_error () =
  with_temp_toml "[slack\ntrigger_policy = \"all\"\n" (fun path ->
    match Server_slack_trigger_policy.load_trigger_policy_from_toml ~path with
    | Error (Server_slack_trigger_policy.Runtime_toml_invalid _) -> ()
    | Error error ->
      failf "expected invalid TOML, got %s" (load_error_to_string error)
    | Ok _ -> fail "malformed runtime.toml must fail closed")
;;

let test_valid_runtime_toml_loads_policy () =
  with_temp_toml "[slack]\ntrigger_policy = \"all\"\n" (fun path ->
    match Server_slack_trigger_policy.load_trigger_policy_from_toml ~path with
    | Ok (Server_slack_trigger_policy.Trigger_policy_loaded policy) ->
      check string "policy" "all" (ps policy)
    | Ok Server_slack_trigger_policy.Runtime_toml_missing -> fail "runtime.toml should exist"
    | Ok Server_slack_trigger_policy.Trigger_policy_missing -> fail "trigger policy should be present"
    | Error error ->
      failf "expected valid policy, got %s" (load_error_to_string error))
;;

let test_wrong_type_runtime_toml_is_error () =
  with_temp_toml "[slack]\ntrigger_policy = 42\n" (fun path ->
    match Server_slack_trigger_policy.load_trigger_policy_from_toml ~path with
    | Error (Server_slack_trigger_policy.Trigger_policy_invalid _) -> ()
    | Error error ->
      failf "expected invalid policy type, got %s" (load_error_to_string error)
    | Ok _ -> fail "wrong trigger-policy type must fail closed")
;;

let test_wrong_type_slack_parent_is_error () =
  with_temp_toml "slack = \"not-a-table\"\n" (fun path ->
    match Server_slack_trigger_policy.load_trigger_policy_from_toml ~path with
    | Error (Server_slack_trigger_policy.Trigger_policy_invalid _) -> ()
    | Error error ->
      failf "expected invalid Slack table, got %s" (load_error_to_string error)
    | Ok _ -> fail "wrong Slack parent type must fail closed")
;;

let test_invalid_runtime_toml_policy_is_error () =
  with_temp_toml "[slack]\ntrigger_policy = \"mention_ony\"\n" (fun path ->
    match Server_slack_trigger_policy.load_trigger_policy_from_toml ~path with
    | Error (Server_slack_trigger_policy.Trigger_policy_invalid _) -> ()
    | Error error ->
      failf "expected invalid policy value, got %s" (load_error_to_string error)
    | Ok _ -> fail "invalid trigger-policy value must fail closed")
;;

let test_startup_error_is_operator_visible () =
  with_temp_base (fun () ->
    State.record_startup_error "invalid Slack trigger policy";
    Fun.protect
      ~finally:State.clear_startup_error
      (fun () ->
         let status = State.status_json () in
         check bool "not available" false
           Yojson.Safe.Util.(status |> member "available" |> to_bool);
         check bool "not connected" false
           Yojson.Safe.Util.(status |> member "connected" |> to_bool);
         check string "status uses connector vocabulary" "offline"
           Yojson.Safe.Util.(status |> member "status" |> to_string);
         check string "error" "invalid Slack trigger policy"
           Yojson.Safe.Util.(status |> member "error" |> to_string)))
;;

module Gw = Slack_gateway_state

(* -- the policy in force ------------------------------------------ *)

let installed_policy () = ps (Connector_policy_in_force.slack ())

let test_start_without_transport_publishes_configured_policy () =
  with_temp_dir @@ fun base_path ->
  write_policy base_path "all";
  Masc_test_deps.with_workspace base_path @@ fun () ->
  let previous_connector = Env_config_slack.connector_state () in
  Fun.protect
    ~finally:(fun () ->
      Env_config_slack.configure_connector previous_connector;
      State.clear_startup_error ();
      Connector_policy_in_force.set_slack Gw.Mention_or_thread)
    (fun () ->
      Eio_main.run @@ fun env ->
      Eio.Switch.run @@ fun sw ->
      let state = Mcp_server.For_testing.create_state ~base_path in
      List.iter (fun connector ->
        Env_config_slack.configure_connector connector;
        Connector_policy_in_force.set_slack Gw.Mention_or_thread;
        Server_slack_in_process_gateway.start ~sw ~env ~state;
        check string "start without transport reports the file's policy"
          (ps Gw.All)
          Yojson.Safe.Util.(State.status_json () |> member "trigger_policy" |> to_string);
        check bool "transport remains disconnected" false (State.connected ()))
        [Env_config_slack.Enabled; Env_config_slack.Disabled])
;;

let test_start_without_token_preserves_policy_error () =
  with_temp_dir @@ fun base_path ->
  write_policy base_path "mention_ony";
  Masc_test_deps.with_workspace base_path @@ fun () ->
  let previous_connector = Env_config_slack.connector_state () in
  Fun.protect
    ~finally:(fun () ->
      Env_config_slack.configure_connector previous_connector;
      State.clear_startup_error ();
      Connector_policy_in_force.set_slack Gw.Mention_or_thread)
    (fun () ->
      Env_config_slack.configure_connector Env_config_slack.Enabled;
      Connector_policy_in_force.set_slack Gw.All;
      let expected_error = match Server_slack_trigger_policy.resolved_trigger_policy () with
        | Error error ->
          Connector_trigger_policy.gateway_left_off
            (Server_slack_trigger_policy.trigger_policy_load_error_to_string error)
        | Ok _ -> fail "fixture must reject its invalid configured policy" in
      Eio_main.run @@ fun env ->
      Eio.Switch.run @@ fun sw ->
      let state = Mcp_server.For_testing.create_state ~base_path in
      Server_slack_in_process_gateway.start ~sw ~env ~state;
      check string "strict policy error is authoritative without a token"
        expected_error
        Yojson.Safe.Util.(State.status_json () |> member "error" |> to_string);
      check string "invalid configuration did not publish a fallback"
        (ps Gw.All) (installed_policy ());
      check bool "invalid policy did not start transport" false (State.connected ()))
;;

let suites =
  [ ( "resolved_trigger_policy (env > TOML > default)"
    , [ test_case "with_env restores unset" `Quick test_with_env_restores_unset
      ; test_case "valid values resolve through strict grammar" `Quick
            test_valid_values_parse_through
      ; test_case "invalid value => load error (no silent default)" `Quick
            test_invalid_value_is_load_error
      ; test_case "a policy that names a person => load error" `Quick
            test_policy_that_names_a_person_is_load_error
      ; test_case "blank value => unset" `Quick test_blank_value_is_unset
      ; test_case "all unset => default" `Quick test_all_unset_is_default
      ] )
  ; ( "runtime.toml loading"
    , [ test_case "missing file => typed missing" `Quick
            test_missing_runtime_toml_is_typed_missing
      ; test_case "dangling symlink => unreadable" `Quick
            test_dangling_runtime_toml_symlink_is_unreadable
      ; test_case "missing key => deliberate no-config" `Quick
            test_missing_key_is_deliberate_no_config
      ; test_case "malformed file => error" `Quick
            test_malformed_runtime_toml_is_error
      ; test_case "valid file => configured policy" `Quick
            test_valid_runtime_toml_loads_policy
      ; test_case "wrong field type => error" `Quick
            test_wrong_type_runtime_toml_is_error
      ; test_case "wrong Slack table type => error" `Quick
            test_wrong_type_slack_parent_is_error
      ; test_case "invalid policy value => error" `Quick
            test_invalid_runtime_toml_policy_is_error
      ; test_case "startup error => offline with error" `Quick
            test_startup_error_is_operator_visible
      ] )
  ; ( "policy_in_force"
    , [ test_case "start without transport puts the file's policy in force" `Quick
            test_start_without_transport_publishes_configured_policy
      ; test_case "start without token keeps the strict policy error" `Quick
            test_start_without_token_preserves_policy_error
      ] )
  ]
