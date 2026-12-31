open Test_keeper_sandbox_docker_route_fixture

module Workspace = Masc.Workspace
module Keeper_meta_contract = Masc.Keeper_meta_contract
module Keeper_tool_execute_runtime = Masc.Keeper_tool_execute_runtime
module Keeper_workspace_ops = Masc.Keeper_workspace_ops

module Keeper_registry = Masc.Keeper_registry
module Keeper_sandbox_runtime_setup = Masc.Keeper_sandbox_runtime_setup
module Keeper_sandbox = Masc.Keeper_sandbox

module Keeper_sandbox_factory = Masc.Keeper_sandbox_factory

module Keeper_turn_sandbox_runtime = Masc.Keeper_turn_sandbox_runtime
module Keeper_github_identity = Masc.Keeper_github_identity

module Keeper_alerting_path = Masc.Keeper_alerting_path
module Fs_compat = Fs_compat

let with_cwd path f =
  let prior = Sys.getcwd () in
  Sys.chdir path;
  Fun.protect ~finally:(fun () -> Sys.chdir prior) f

let test_turn_sandbox_factory_ignores_mid_turn_registry_profile_drift () =
  setup ~sandbox:Keeper_types_profile_sandbox.Docker
  @@ fun ~config ~meta ~playground:_ ->
  let local_meta =
    { meta with
      Keeper_meta_contract.sandbox_profile = Keeper_types_profile_sandbox.Remote_ssh
    }
  in
  let factory = Keeper_sandbox_factory.create ~config ~meta () in
  ignore
    (Keeper_registry.For_testing.register
       ~base_path:config.Workspace.base_path
       meta.name
       local_meta);
  Fun.protect
    ~finally:(fun () ->
      Keeper_sandbox_factory.cleanup factory;
      Keeper_registry.For_testing.unregister ~base_path:config.Workspace.base_path meta.name)
  @@ fun () ->
  let docker_playground = Keeper_sandbox.host_root_abs_of_meta ~config meta in
  match Keeper_sandbox_factory.resolve factory ~cwd:docker_playground with
  | Runtime { runtime; _ } ->
    Alcotest.(check string)
      "runtime host root stays on the turn's Docker profile"
      (Keeper_alerting_path.normalize_path_for_check_stripped docker_playground)
      (Keeper_turn_sandbox_runtime.host_root runtime)
  | No_factory | Remote_ssh_profile ->
    Alcotest.fail "mid-turn registry drift must not change Docker dispatch to Local"

(* The leak this guard exists to stop: on 2026-08-29 ten persistent containers
   were found on the host daemon, named for temp base_paths whose owner pids
   were gone. Nothing reclaims those -- outliving the owner is normal for a
   persistent container between server restarts, so the sweep leaves it, and no
   teardown owns a workspace nobody reopens. *)
let test_guard_refuses_the_real_daemon_without_a_fake () =
  with_env "MASC_TEST_FAKE_DOCKER_PATH" "" @@ fun () ->
  with_env "MASC_TEST_ALLOW_REAL_DOCKER" "" @@ fun () ->
  match
    Keeper_sandbox_runtime_setup.refuse_real_daemon_under_test
      ~what:"start a persistent container"
  with
  | () -> Alcotest.fail "a test executable was allowed at the host daemon"
  | exception Failure message ->
    Alcotest.(check bool) "the refusal says how to fix it" true
      (message_mentions "MASC_TEST_FAKE_DOCKER_PATH" message)

(* A fake is the ordinary case and must stay silent, or every docker test in
   this file dies. It did, while the guard was only checking for a test
   executable. *)
let test_guard_is_silent_with_a_fake () =
  with_env "MASC_TEST_FAKE_DOCKER_PATH" "/tmp/does-not-need-to-exist" @@ fun () ->
  Keeper_sandbox_runtime_setup.refuse_real_daemon_under_test
    ~what:"start a persistent container"

(* And a test that means it can still reach the daemon. *)
let test_guard_yields_to_an_explicit_opt_in () =
  with_env "MASC_TEST_FAKE_DOCKER_PATH" "" @@ fun () ->
  with_env "MASC_TEST_ALLOW_REAL_DOCKER" "1" @@ fun () ->
  Keeper_sandbox_runtime_setup.refuse_real_daemon_under_test
    ~what:"start a persistent container"

let test_docker_command_skips_empty_path_segment () =
  let cwd = temp_dir () in
  let path_dir = temp_dir () in
  let cwd_docker = Filename.concat cwd "docker" in
  let path_docker = Filename.concat path_dir "docker" in
  write_file cwd_docker "#!/bin/sh\nexit 66\n";
  write_file path_docker "#!/bin/sh\nexit 0\n";
  Unix.chmod cwd_docker 0o755;
  Unix.chmod path_docker 0o755;
  Fun.protect
    ~finally:(fun () ->
      cleanup_dir cwd;
      cleanup_dir path_dir)
  @@ fun () ->
  with_cwd cwd @@ fun () ->
  with_env "MASC_TEST_FAKE_DOCKER_PATH" "" @@ fun () ->
  with_env "PATH" (":" ^ path_dir) @@ fun () ->
  Alcotest.(check string)
    "empty PATH segment skipped"
    path_docker
    (Masc.Keeper_sandbox_runtime.docker_command ())

let test_unknown_workspace_op_is_unsupported_before_docker () =
  setup ~sandbox:Keeper_types_profile_sandbox.Docker
  @@ fun ~config ~meta ~playground:_ ->
  let raw =
    Keeper_workspace_ops.handle_tool_search_files
      ~turn_sandbox_factory:None
      ~config ~meta
      ~args:
        (`Assoc
          [
            ("op", `String "future_repo_op");
            ("url", `String "https://github.com/jeong-sik/masc.git");
          ])
  in
  (match parse_bool_field raw "ok" with
   | Some true -> Alcotest.failf "unknown op unexpectedly succeeded: %s" raw
   | Some false | None -> ());
  Alcotest.(check bool)
    "non-rg op fails closed with unsupported-op error"
    true
    (response_mentions raw "error" "does not support op");
  Alcotest.(check (option string))
    "handler preserves requested op, not rewritten to rg"
    (Some "future_repo_op")
    (parse_string_field raw "op")

let tool_execute_typed_env_wrapper_args ~cwd =
  `Assoc
    [
      ("argv", `List [ `String "env"; `String "id" ]);
      ("cwd", `String cwd);
      ("timeout_sec", `Float 5.0);
    ]

(* A Remote_ssh caller resolves its endpoint from the keeper's declaration
   before the turn factory's profile is compared, so the Remote_ssh cases of
   the drift test need a declaration and an endpoint to resolve. The endpoint
   table comes from the typed record, as in test_keeper_ssh_secret_policy. *)
let declare_ssh_endpoint ~(config : Workspace.config) ~keeper_name =
  let config_dir =
    Filename.concat (Filename.concat config.base_path Common.masc_dirname) "config"
  in
  let keepers_dir = Filename.concat config_dir "keepers" in
  ensure_dir keepers_dir;
  write_file
    (Filename.concat keepers_dir (keeper_name ^ ".toml"))
    "[keeper]\n\
     instructions = \"factory profile drift test\"\n\
     sandbox_profile = \"remote_ssh\"\n\
     remote_endpoint = \"fixture\"\n";
  write_file
    (Filename.concat config_dir "runtime.toml")
    (Exec_ssh_endpoint.to_toml
       Exec_ssh_endpoint.
         { name = "fixture"
         ; host = "fixture.invalid"
         ; user = "masc"
         ; port = default_port
         ; identity_file = default_identity_file ~name:"fixture"
         ; known_hosts_file = default_known_hosts_file ~name:"fixture"
         ; remote_root = "/srv/masc/playground"
         ; connect_timeout_sec = 1
         ; max_concurrent_sessions = 2
         ; env_allowlist = [ "LANG" ]
         ; channel = Exec_ssh_endpoint.Shell; tenant = None
         ; private_home = false
         ; allowed_paths = []
         })

let test_execute_rejects_factory_profile_drift_in_every_direction () =
  setup ~sandbox:Keeper_types_profile_sandbox.Docker
  @@ fun ~config ~meta:docker ~playground:_ ->
  declare_ssh_endpoint ~config ~keeper_name:docker.name;
  let microvm =
    { docker with sandbox_profile = Keeper_types_profile_sandbox.Micro_vm }
  in
  let remote =
    { docker with sandbox_profile = Keeper_types_profile_sandbox.Remote_ssh }
  in
  let assert_mismatch ~factory_meta ~caller_meta =
    let cwd = Keeper_sandbox.host_root_abs_of_meta ~config caller_meta in
    let factory = Keeper_sandbox_factory.create ~config ~meta:factory_meta () in
    Fun.protect
      ~finally:(fun () -> Keeper_sandbox_factory.cleanup factory)
    @@ fun () ->
    let raw =
      Keeper_tool_execute_runtime.handle_tool_execute ~result_projection:Tool_output.default_model_projection
        ~shell_ir_rewrite:Masc.Keeper_shell_tool_command.refuse_reserved_command
        ~turn_sandbox_factory:(Some factory)
        ~config
        ~meta:caller_meta
        ~args:(tool_execute_typed_exec_args ~cwd "pwd" ~argv:[])
        ()
    in
    Alcotest.(check (option string))
      ("typed contract mismatch: " ^ raw)
      (Some "sandbox_profile_contract_mismatch")
      (parse_string_field raw "code")
  in
  assert_mismatch ~factory_meta:docker ~caller_meta:microvm;
  assert_mismatch ~factory_meta:microvm ~caller_meta:docker;
  assert_mismatch ~factory_meta:docker ~caller_meta:remote;
  assert_mismatch ~factory_meta:remote ~caller_meta:docker

let test_execute_typed_env_wrapper_target_allowed () =
  with_fake_docker fake_docker_echo_script @@ fun () ->
  setup ~sandbox:Keeper_types_profile_sandbox.Docker
  @@ fun ~config ~meta ~playground ->
  Masc_test_deps.write_sandbox_image_catalog
    ~base_path:config.Workspace.base_path
    [ "base", "alpine:test" ];
  let meta = { meta with Keeper_meta_contract.sandbox_image = Some "base" } in
  with_turn_sandbox_factory ~config ~meta @@ fun factory ->
  let raw =
    Keeper_tool_execute_runtime.handle_tool_execute ~result_projection:Tool_output.default_model_projection
      ~shell_ir_rewrite:Masc.Keeper_shell_tool_command.refuse_reserved_command
      ~turn_sandbox_factory:(Some factory)
      ~config
      ~meta
      ~args:(tool_execute_typed_env_wrapper_args ~cwd:playground)
      ()
  in
  Alcotest.(check (option bool)) "typed env wrapper succeeds" (Some true)
    (parse_bool_field raw "ok");
  Alcotest.(check (option bool)) "typed response" (Some true)
    (parse_bool_field raw "typed");
  Alcotest.(check int) "env wrapper exit status" 0 (parse_status_exit_code raw)

let test_execute_typed_repeated_executable_arg_is_preserved () =
  with_fake_docker fake_docker_echo_script @@ fun () ->
  setup ~sandbox:Keeper_types_profile_sandbox.Docker
  @@ fun ~config ~meta ~playground ->
  Masc_test_deps.write_sandbox_image_catalog
    ~base_path:config.Workspace.base_path
    [ "base", "alpine:test" ];
  let meta = { meta with Keeper_meta_contract.sandbox_image = Some "base" } in
  with_turn_sandbox_factory ~config ~meta @@ fun factory ->
  let raw =
    Keeper_tool_execute_runtime.handle_tool_execute ~result_projection:Tool_output.default_model_projection
      ~shell_ir_rewrite:Masc.Keeper_shell_tool_command.refuse_reserved_command
      ~turn_sandbox_factory:(Some factory)
      ~config
      ~meta
      ~args:
        (tool_execute_typed_exec_args
           ~cwd:playground
           ~argv:[ "echo"; "hello" ]
           "echo")
      ()
  in
  Alcotest.(check (option bool)) "repeated argv[0] remains valid" (Some true)
    (parse_bool_field raw "ok");
  Alcotest.(check (option bool)) "typed response" (Some true)
    (parse_bool_field raw "typed");
  Alcotest.(check int) "echo exit status" 0 (parse_status_exit_code raw);
  Alcotest.(check bool)
    "output preserves caller-authored argv"
    true
    (response_mentions raw "output" "echo hello")

let fake_docker_missing_image_script =
  "#!/bin/sh\n\
log_file=${MASC_KEEPER_TEST_DOCKER_LOG:-}\n\
if [ -n \"$log_file\" ]; then\n\
  printf '%s\\n' \"$*\" >> \"$log_file\"\n\
fi\n\
if [ \"$1\" = \"info\" ]; then\n\
  printf '[]\\n'\n\
  exit 0\n\
fi\n\
if [ \"$1\" = \"image\" ] && [ \"$2\" = \"inspect\" ]; then\n\
  printf 'Error: No such image: %s\\n' \"$3\" >&2\n\
  exit 1\n\
fi\n\
if [ \"$1\" = \"run\" ]; then\n\
  printf 'docker run should not execute when image inspect fails\\n' >&2\n\
  exit 2\n\
fi\n\
printf 'unexpected docker invocation: %s\\n' \"$1\" >&2\n\
exit 2\n"

(* A stopped daemon refuses every subcommand with the same message, including
   the container probes that run before [docker run]. *)
let fake_docker_daemon_down_script =
  "#!/bin/sh\n\
printf 'Cannot connect to the Docker daemon at unix:///var/run/docker.sock\n' >&2\n\
exit 1\n"

let test_replay_network_drift_rejected_before_always_allow () =
  with_fake_docker fake_docker_echo_script @@ fun () ->
  setup_with_sandbox ~sandbox:Keeper_types_profile_sandbox.Docker
  @@ fun ~config ~meta ~playground ->
  Masc_test_deps.write_sandbox_image_catalog
    ~base_path:config.Workspace.base_path [ "base", "alpine:test" ];
  let meta = { meta with Keeper_meta_contract.sandbox_image = Some "base";
    network_mode = Keeper_types_profile_sandbox.Network_none; always_allow = Some true } in
  let args = tool_execute_typed_exec_args ~cwd:playground "touch" ~argv:[ "mounted-file" ] in
  let approved = Masc.Keeper_tool_execute_gate_input.make
    ~stdin:None
    ~input:args ~cwd:playground ~sandbox_profile:"docker"
    ~sandbox_target:"docker:alpine:test"
    ~ssh_endpoint:None
    ~network_mode:Keeper_types_profile_sandbox.Network_none in
  let factory = Keeper_sandbox_factory.create ~config ~meta
    ~default_network_override:Keeper_types_profile_sandbox.Network_inherit () in
  let override = Keeper_tool_execute_runtime.For_testing.dispatch_override in
  let previous_override = !override in
  let dispatched = ref false in
  override := Some (fun () -> dispatched := true; failwith "unexpected dispatch");
  Fun.protect
    ~finally:(fun () -> override := previous_override; Keeper_sandbox_factory.cleanup factory)
    (fun () ->
      let outcome = Keeper_tool_execute_runtime.handle_tool_execute_with_outcome
        ~turn_sandbox_factory:(Some factory) ~config ~meta
        ~replay_gate_input:approved
        ~shell_ir_rewrite:Masc.Keeper_shell_tool_command.refuse_reserved_command
        ~result_projection:Tool_output.default_model_projection ~args () in
      Alcotest.(check bool) "changed factory network is rejected even under always allow" true
        (String_util.contains_substring outcome.raw_output "approval_input_drifted");
      Alcotest.(check bool) "no payload dispatch occurs" false !dispatched)
;;

let test_execute_guest_start_failure_reports_sandbox_and_conditions () =
  with_fake_docker fake_docker_daemon_down_script @@ fun () ->
  setup_with_sandbox ~sandbox:Keeper_types_profile_sandbox.Docker
  @@ fun ~config ~meta ~playground ->
  Masc_test_deps.write_sandbox_image_catalog
    ~base_path:config.Workspace.base_path [ "base", "alpine:test" ];
  let meta =
    { meta with
      Keeper_meta_contract.sandbox_image = Some "base"
    ; network_mode = Keeper_types_profile_sandbox.Network_inherit
    }
  in
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_ROOTLESS" "false" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_USERNS" "false" @@ fun () ->
  with_turn_sandbox_factory ~config ~meta @@ fun factory ->
  let raw =
    Keeper_tool_execute_runtime.handle_tool_execute
      ~result_projection:Tool_output.default_model_projection
      ~shell_ir_rewrite:Masc.Keeper_shell_tool_command.refuse_reserved_command
      ~turn_sandbox_factory:(Some factory) ~config ~meta
      ~args:(tool_execute_typed_exec_args ~cwd:playground "gh" ~argv:[ "auth"; "status" ])
      ()
  in
  let fields =
    match Yojson.Safe.from_string raw with
    | `Assoc fields -> fields
    | _ -> Alcotest.fail "Execute failure is not a JSON object"
  in
  Alcotest.(check int) "one error field" 1
    (List.length (List.filter (fun (name, _) -> String.equal name "error") fields));
  Alcotest.(check bool) "daemon detail is preserved" true
    (match List.assoc_opt "error" fields with
     | Some (`String message) ->
       String_util.contains_substring message "Cannot connect to the Docker daemon"
     | Some _ | None -> false);
  Alcotest.(check (option string)) "machine-readable failure code"
    (Some "sandbox_guest_unavailable")
    (match List.assoc_opt "code" fields with
     | Some (`String code) -> Some code
     | Some _ | None -> None);
  Alcotest.(check (option string)) "failure names the preparation stage"
    (Some "sandbox_guest_prepare")
    (match List.assoc_opt "failure_stage" fields with
     | Some (`String stage) -> Some stage
     | Some _ | None -> None);
  Alcotest.(check (option string)) "failure names the effective network mode"
    (Some "inherit")
    (match List.assoc_opt "network_mode" fields with
     | Some (`String mode) -> Some mode
     | Some _ | None -> None);
  Alcotest.(check bool) "Docker failure invents no microVM backend" false
    (List.mem_assoc "microvm_backend" fields)
;;

(* The guest's [gh] cannot reach github.com, reports its token as invalid and
   exits 1 (#32799). The command ran, so this is an observed result the model
   reads, not an Execute failure. *)
let fake_docker_gh_token_invalid_script =
  "#!/bin/sh\n\
if [ \"$1\" = \"info\" ]; then\n\
  printf '[]\\n'\n\
  exit 0\n\
fi\n\
if [ \"$1\" = \"image\" ] && [ \"$2\" = \"inspect\" ]; then\n\
  printf '[]\\n'\n\
  exit 0\n\
fi\n\
if [ \"$1\" = \"inspect\" ]; then\n\
  case \"$3\" in\n\
    *State.Running*) printf 'true\\n' ;;\n\
    *) printf 'fake-container-id\\n' ;;\n\
  esac\n\
  exit 0\n\
fi\n\
if [ \"$1\" = \"exec\" ]; then\n\
  if [ \"${2-}\" = \"-i\" ]; then cat >/dev/null; fi\n\
  case \"$*\" in\n\
    *\"gh auth status\"*)\n\
      printf 'The token in github.com is invalid.\\n' >&2\n\
      exit 1 ;;\n\
  esac\n\
  printf 'stdout:%s\\n' \"$*\"\n\
  exit 0\n\
fi\n\
if [ \"$1\" = \"rm\" ]; then\n\
  exit 0\n\
fi\n\
if [ \"$1\" = \"run\" ]; then\n\
  printf 'fake-container-id\\n'\n\
  exit 0\n\
fi\n\
printf 'unexpected docker invocation\\n' >&2\n\
exit 2\n"

(* A failed Execute names the network mode it would have run under; a command
   that ran must name it too, or a keeper in a guest without a network reads
   the [gh] line above as a token to renew (#32799). The two calls differ in
   network mode and in exit, so the value is each call's own. *)
let test_execute_ran_command_reports_its_network_mode () =
  List.iter
    (fun (network_mode, program, argv, exit_code) ->
      with_fake_docker fake_docker_gh_token_invalid_script @@ fun () ->
      setup ~sandbox:Keeper_types_profile_sandbox.Docker
      @@ fun ~config ~meta ~playground ->
      Masc_test_deps.write_sandbox_image_catalog
        ~base_path:config.Workspace.base_path [ "base", "alpine:test" ];
      let meta =
        { meta with Keeper_meta_contract.sandbox_image = Some "base"; network_mode }
      in
      with_turn_sandbox_factory ~config ~meta @@ fun factory ->
      let outcome =
        Keeper_tool_execute_runtime.handle_tool_execute_with_outcome
          ~result_projection:Tool_output.default_model_projection
          ~shell_ir_rewrite:Masc.Keeper_shell_tool_command.refuse_reserved_command
          ~turn_sandbox_factory:(Some factory) ~config ~meta
          ~args:(tool_execute_typed_exec_args ~cwd:playground program ~argv)
          ()
      in
      let raw = outcome.raw_output in
      let mode = Keeper_types_profile_sandbox.network_mode_to_string network_mode in
      Alcotest.(check bool) (program ^ " ran, so Execute completed") true
        (match outcome.disposition with
         | Tool_result.Completed () -> true
         | Tool_result.Failed _ | Tool_result.Deferred _ -> false);
      Alcotest.(check int) (program ^ " keeps its exit") exit_code
        (parse_status_exit_code raw);
      Alcotest.(check (option string))
        (program ^ " result names the network mode it ran under")
        (Some mode)
        (parse_string_field raw "network_mode");
      Alcotest.(check bool) (program ^ " Docker result invents no microVM backend")
        true
        (parse_field raw "microvm_backend" = `Null);
      let payload_fields =
        match Yojson.Safe.from_string raw with
        | `Assoc fields -> fields
        | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
          Alcotest.fail (program ^ " Docker Execute payload must be a JSON object")
      in
      Alcotest.(check bool)
        (program ^ " Docker payload omits empty shim_execution_evidence")
        false
        (List.mem_assoc "shim_execution_evidence" payload_fields);
      match Masc.Keeper_tool_call_log.execution_evidence_of_metadata outcome.metadata with
      | None -> Alcotest.fail (program ^ " Docker ledger metadata lost execution_evidence")
      | Some evidence ->
        Alcotest.(check (option string))
          (program ^ " Docker ledger retains shim_execution_evidence status")
          (Some "not_observed")
          (Json.member "shim_execution_evidence" evidence
           |> Json.member "status"
           |> Json.to_string_option))
    [ Keeper_types_profile_sandbox.Network_none, "gh", [ "auth"; "status" ], 1
    ; Keeper_types_profile_sandbox.Network_inherit, "echo", [ "hello" ], 0
    ]
;;

let test_shim_route_model_fields () =
  let module Receipts = Masc.Keeper_tool_execute_receipts in
  Alcotest.(check bool) "No_shim omits empty shim_execution_evidence" true
    (Receipts.model_fields ~shim_route:Receipts.No_shim [] = []);
  match Receipts.model_fields ~shim_route:Receipts.Shim_backed [] with
  | [ "shim_execution_evidence", evidence ] ->
    Alcotest.(check (option string))
      "Shim_backed keeps unexpected empty receipts visible"
      (Some "not_observed")
      (Json.member "status" evidence |> Json.to_string_option)
  | [] | [ _ ] | _ :: _ :: _ ->
    Alcotest.fail "Shim_backed with empty receipts must emit shim_execution_evidence"
;;

(* The hook rereads the keeper's meta on every tool call, so a TOML edit can
   name another microVM backend in the middle of a turn. The turn's guest
   still boots on the backend its factory froze, and a result names that one.
   A drifted replay is refused with the call's typed context after the route
   is bound and before anything starts the guest. *)
let test_execute_names_the_frozen_microvm_backend () =
  setup ~sandbox:Keeper_types_profile_sandbox.Micro_vm
  @@ fun ~config ~meta ~playground ->
  Masc_test_deps.write_sandbox_image_catalog
    ~store:
      (Masc.Keeper_sandbox_image_catalog.Microvm
         Masc.Keeper_microvm_backend.Apple_container)
    ~base_path:config.Workspace.base_path [ "base", "alpine:test" ];
  let frozen =
    { meta with
      Keeper_meta_contract.sandbox_image = Some "base"
    ; microvm_backend = Some Masc.Keeper_microvm_backend.Apple_container
    }
  in
  let caller =
    { frozen with microvm_backend = Some Masc.Keeper_microvm_backend.Microsandbox }
  in
  let args = tool_execute_typed_exec_args ~cwd:playground "pwd" ~argv:[] in
  let drifted =
    Masc.Keeper_tool_execute_gate_input.make
      ~stdin:None
      ~input:args ~cwd:playground ~sandbox_profile:"microvm"
      ~sandbox_target:"microvm:drifted" ~ssh_endpoint:None ~network_mode:frozen.network_mode
  in
  let factory = Keeper_sandbox_factory.create ~config ~meta:frozen () in
  let override = Keeper_tool_execute_runtime.For_testing.dispatch_override in
  let previous_override = !override in
  override := Some (fun () -> failwith "a drifted replay must not dispatch");
  Fun.protect
    ~finally:(fun () -> override := previous_override; Keeper_sandbox_factory.cleanup factory)
    (fun () ->
      let raw =
        (Keeper_tool_execute_runtime.handle_tool_execute_with_outcome
           ~turn_sandbox_factory:(Some factory) ~config ~meta:caller
           ~replay_gate_input:drifted
           ~shell_ir_rewrite:Masc.Keeper_shell_tool_command.refuse_reserved_command
           ~result_projection:Tool_output.default_model_projection ~args ())
          .raw_output
      in
      Alcotest.(check bool) ("the bound route answered: " ^ raw) true
        (String_util.contains_substring raw "approval_input_drifted");
      Alcotest.(check (option string)) "the result names the backend the guest boots on"
        (Some "apple_container")
        (parse_string_field raw "microvm_backend"))
;;

let test_execute_identity_failure_after_start_reports_identity_code () =
  with_fake_docker fake_docker_echo_script @@ fun () ->
  setup ~sandbox:Keeper_types_profile_sandbox.Docker
  @@ fun ~config ~meta ~playground ->
  Masc_test_deps.write_sandbox_image_catalog
    ~base_path:config.Workspace.base_path [ "base", "alpine:test" ];
  let meta = { meta with Keeper_meta_contract.sandbox_image = Some "base" } in
  let github_config_dir =
    match
      Keeper_github_identity.ensure_config_dir ~config ~keeper_name:meta.name
    with
    | Ok path -> path
    | Error message -> Alcotest.fail message
  in
  let hosts_path = Filename.concat github_config_dir "hosts.yml" in
  write_file hosts_path "github.com:\n  user: keeper-user\n  oauth_token: stable-token\n";
  Unix.chmod hosts_path 0o600;
  with_turn_sandbox_factory ~config ~meta @@ fun factory ->
  let execute () =
    Keeper_tool_execute_runtime.handle_tool_execute
      ~result_projection:Tool_output.default_model_projection
      ~shell_ir_rewrite:Masc.Keeper_shell_tool_command.refuse_reserved_command
      ~turn_sandbox_factory:(Some factory) ~config ~meta
      ~args:(tool_execute_typed_exec_args ~cwd:playground "echo" ~argv:[ "hello" ])
      ()
  in
  Alcotest.(check (option bool)) "guest starts with a valid identity" (Some true)
    (parse_bool_field (execute ()) "ok");
  (* The guest keeps running while its credential file becomes a directory.
     The guest is healthy, so the failure must name the identity. *)
  Sys.remove hosts_path;
  Unix.mkdir hosts_path 0o700;
  let raw = execute () in
  Alcotest.(check (option string)) "identity failure keeps its own code"
    (Some "github_identity_snapshot_unavailable")
    (parse_string_field raw "code");
  Alcotest.(check bool) "identity detail is preserved" true
    (response_mentions raw "error" "must be a regular file");
  Alcotest.(check (option string)) "identity failure is not a guest failure" None
    (parse_string_field raw "failure_stage")
;;

(* Both container starts read the Keeper's GitHub identity: creation mounts it
   and adoption refreshes the derived git config. A start that refuses the
   identity says so; it is not a sandbox failure. *)
let test_execute_identity_refused_at_container_creation_reports_identity_code () =
  with_fake_docker fake_docker_echo_script @@ fun () ->
  setup ~sandbox:Keeper_types_profile_sandbox.Docker
  @@ fun ~config ~meta ~playground ->
  Masc_test_deps.write_sandbox_image_catalog
    ~base_path:config.Workspace.base_path [ "base", "alpine:test" ];
  let meta = { meta with Keeper_meta_contract.sandbox_image = Some "base" } in
  let github_config_dir =
    match
      Keeper_github_identity.ensure_config_dir ~config ~keeper_name:meta.name
    with
    | Ok path -> path
    | Error message -> Alcotest.fail message
  in
  (* The credential file is a directory before any container exists. *)
  Unix.mkdir (Filename.concat github_config_dir "hosts.yml") 0o700;
  with_turn_sandbox_factory ~config ~meta @@ fun factory ->
  let raw =
    Keeper_tool_execute_runtime.handle_tool_execute
      ~result_projection:Tool_output.default_model_projection
      ~shell_ir_rewrite:Masc.Keeper_shell_tool_command.refuse_reserved_command
      ~turn_sandbox_factory:(Some factory) ~config ~meta
      ~args:(tool_execute_typed_exec_args ~cwd:playground "echo" ~argv:[ "hello" ])
      ()
  in
  Alcotest.(check (option string)) "creation that refuses the identity keeps the identity code"
    (Some "github_identity_snapshot_unavailable")
    (parse_string_field raw "code");
  Alcotest.(check bool) "identity detail is preserved" true
    (response_mentions raw "error" "must be a regular file");
  Alcotest.(check (option string)) "it is not a guest failure" None
    (parse_string_field raw "failure_stage")
;;

let test_execute_identity_refused_at_container_adoption_reports_identity_code () =
  with_fake_docker fake_docker_echo_script @@ fun () ->
  setup ~sandbox:Keeper_types_profile_sandbox.Docker
  @@ fun ~config ~meta ~playground ->
  Masc_test_deps.write_sandbox_image_catalog
    ~base_path:config.Workspace.base_path [ "base", "alpine:test" ];
  let meta = { meta with Keeper_meta_contract.sandbox_image = Some "base" } in
  let github_config_dir =
    match
      Keeper_github_identity.ensure_config_dir ~config ~keeper_name:meta.name
    with
    | Ok path -> path
    | Error message -> Alcotest.fail message
  in
  let hosts_path = Filename.concat github_config_dir "hosts.yml" in
  write_file hosts_path "github.com:\n  user: keeper-user\n  oauth_token: stable-token\n";
  Unix.chmod hosts_path 0o600;
  let execute factory =
    Keeper_tool_execute_runtime.handle_tool_execute
      ~result_projection:Tool_output.default_model_projection
      ~shell_ir_rewrite:Masc.Keeper_shell_tool_command.refuse_reserved_command
      ~turn_sandbox_factory:(Some factory) ~config ~meta
      ~args:(tool_execute_typed_exec_args ~cwd:playground "echo" ~argv:[ "hello" ])
      ()
  in
  (with_turn_sandbox_factory ~config ~meta @@ fun factory ->
   Alcotest.(check (option bool)) "the first runtime creates the container" (Some true)
     (parse_bool_field (execute factory) "ok"));
  (* A new runtime finds that container running and adopts it. By then the
     credential file is a directory. *)
  Sys.remove hosts_path;
  Unix.mkdir hosts_path 0o700;
  with_turn_sandbox_factory ~config ~meta @@ fun factory ->
  let raw = execute factory in
  Alcotest.(check (option string)) "adoption that refuses the identity keeps the identity code"
    (Some "github_identity_snapshot_unavailable")
    (parse_string_field raw "code");
  Alcotest.(check bool) "identity detail is preserved" true
    (response_mentions raw "error" "must be a regular file");
  Alcotest.(check (option string)) "it is not a guest failure" None
    (parse_string_field raw "failure_stage")
;;

let test_execute_missing_image_without_factory_fails_closed () =
  with_fake_docker fake_docker_missing_image_script @@ fun () ->
  setup ~sandbox:Keeper_types_profile_sandbox.Docker
  @@ fun ~config ~meta ~playground ->
  Masc_test_deps.write_sandbox_image_catalog
    ~base_path:config.Workspace.base_path
    [ "base", "missing:test" ];
  let meta = { meta with Keeper_meta_contract.sandbox_image = Some "base" } in
  let log_path = Filename.concat config.Workspace.base_path "docker.log" in
  with_env "MASC_KEEPER_TEST_DOCKER_LOG" log_path @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_SECCOMP_PROFILE" "" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_ROOTLESS" "false" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_USERNS" "false" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_CLEANUP_ENABLED" "false" @@ fun () ->
  let raw =
    Keeper_tool_execute_runtime.handle_tool_execute ~result_projection:Tool_output.default_model_projection
      ~shell_ir_rewrite:Masc.Keeper_shell_tool_command.refuse_reserved_command
      ~turn_sandbox_factory:None
      ~config
      ~meta
      ~args:(tool_execute_command_args ~cwd:playground "ls lib/ | head -20")
      ()
  in
  Alcotest.(check (option bool)) "Docker request did not run on Host" None
    (parse_bool_field raw "ok");
  Alcotest.(check bool) "missing factory is explicit" true
    (response_mentions raw "error" "requires a turn sandbox factory");
  Alcotest.(check (option string)) "no local fallback" None
    (parse_string_field raw "sandbox_fallback");
  let log = if Sys.file_exists log_path then read_file log_path else "" in
  Alcotest.(check bool) "image inspect skipped without factory" false
    (String_util.contains_substring log "image inspect missing:test");
  Alcotest.(check bool) "docker run skipped" false
    (String_util.contains_substring log "\nrun ")

let test_execute_outside_playground_rejects_before_image_preflight () =
  with_fake_docker fake_docker_missing_image_script @@ fun () ->
  setup ~sandbox:Keeper_types_profile_sandbox.Docker
  @@ fun ~config ~meta ~playground:_ ->
  Masc_test_deps.write_sandbox_image_catalog
    ~base_path:config.Workspace.base_path
    [ "base", "missing:test" ];
  let meta = { meta with Keeper_meta_contract.sandbox_image = Some "base" } in
  let log_path = Filename.concat config.Workspace.base_path "docker.log" in
  let cwd = Filename.concat config.Workspace.base_path "outside-playground" in
  ensure_dir cwd;
  with_env "MASC_KEEPER_TEST_DOCKER_LOG" log_path @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_SECCOMP_PROFILE" "" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_ROOTLESS" "false" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_USERNS" "false" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_CLEANUP_ENABLED" "false" @@ fun () ->
  with_turn_sandbox_factory ~config ~meta @@ fun factory ->
  let raw =
    Keeper_tool_execute_runtime.handle_tool_execute ~result_projection:Tool_output.default_model_projection
      ~shell_ir_rewrite:Masc.Keeper_shell_tool_command.refuse_reserved_command
      ~turn_sandbox_factory:(Some factory)
      ~config
      ~meta
      ~args:(tool_execute_command_args ~cwd "ls lib/ | head -20")
      ()
  in
  Alcotest.(check (option bool)) "legacy ok omitted" None
    (parse_bool_field raw "ok");
  Alcotest.(check (option string)) "typed path rejection"
    (Some "cwd_outside_sandbox")
    (parse_string_field raw "code");
  Alcotest.(check (option string)) "docker not requested" None
    (parse_string_field raw "requested_sandbox");
  let log = if Sys.file_exists log_path then read_file log_path else "" in
  Alcotest.(check bool) "image inspect skipped" false
    (String_util.contains_substring log "image inspect missing:test");
  Alcotest.(check bool) "docker run skipped" false
    (String_util.contains_substring log "\nrun ")

(* Leaving the name out is how a caller asks for every Keeper's containers. A
   name sent empty names no Keeper, and docker is asked for none. *)
let test_an_empty_name_stops_no_container () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let log_path = Filename.concat base "docker.log" in
  with_fake_docker
    (Printf.sprintf "#!/bin/sh\nprintf '%%s\\n' \"$*\" >> %s\n" (Filename.quote log_path))
  @@ fun () ->
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Process_eio.init
    ~cwd_default:Eio.Path.(Eio.Stdenv.fs env / Sys.getcwd ())
    ~proc_mgr:(Eio.Stdenv.process_mgr env)
    ~clock:(Eio.Stdenv.clock env);
  Fun.protect ~finally:Process_eio.reset_for_testing @@ fun () ->
  let ctx : _ Masc.Keeper_tool_surface.context =
    { config = Workspace.default_config base
    ; agent_name = "test-agent"
    ; sw
    ; clock = Eio.Stdenv.clock env
    ; proc_mgr = None
    ; net = None
    ; publication_recovery_provider =
        Masc_test_deps.non_runtime_publication_recovery_provider
    }
  in
  let stops fields =
    match
      Masc.Keeper_tool_surface.dispatch
        ~keeper_caller:Masc.Keeper_access.Operator_keeper_turn ctx
        ~name:"masc_keeper_sandbox_stop"
        ~args:(`Assoc (("timeout_sec", `Float 5.0) :: fields))
    with
    | Some result -> Tool_result.is_success result
    | None -> Alcotest.fail "masc_keeper_sandbox_stop is not dispatched"
  in
  Alcotest.(check bool) "an empty name is refused" false (stops [ "name", `String "" ]);
  Alcotest.(check bool) "docker was not asked" false (Sys.file_exists log_path);
  Alcotest.(check bool) "a call without a name is for every Keeper" true (stops []);
  Alcotest.(check bool) "docker was asked" true (Sys.file_exists log_path)
;;

let suites =
  [ ( "docker_route_contract"
    , [ Alcotest.test_case "unknown workspace op is unsupported before docker" `Quick
            test_unknown_workspace_op_is_unsupported_before_docker
      ; Alcotest.test_case
            "turn sandbox factory ignores mid-turn registry profile drift"
            `Quick test_turn_sandbox_factory_ignores_mid_turn_registry_profile_drift
      ; Alcotest.test_case
            "docker command skips empty PATH segment"
            `Quick test_docker_command_skips_empty_path_segment
      ; Alcotest.test_case
            "an empty Keeper name stops no container"
            `Quick test_an_empty_name_stops_no_container
      ; Alcotest.test_case
            "guard refuses the real daemon without a fake"
            `Quick test_guard_refuses_the_real_daemon_without_a_fake
      ; Alcotest.test_case
            "guard is silent with a fake"
            `Quick test_guard_is_silent_with_a_fake
      ; Alcotest.test_case
            "guard yields to an explicit opt-in"
            `Quick test_guard_yields_to_an_explicit_opt_in
      ; Alcotest.test_case
            "tool_execute typed env wrapper target executes"
            `Quick test_execute_typed_env_wrapper_target_allowed
      ; Alcotest.test_case
            "tool_execute typed repeated executable arg is preserved"
            `Quick test_execute_typed_repeated_executable_arg_is_preserved
      ; Alcotest.test_case
            "tool_execute rejects factory profile drift in every direction"
            `Quick test_execute_rejects_factory_profile_drift_in_every_direction
      ; Alcotest.test_case "tool_execute missing image without factory fails closed" `Quick
            test_execute_missing_image_without_factory_fails_closed
      ; Alcotest.test_case
            "tool_execute outside playground rejects before image preflight"
            `Quick
            test_execute_outside_playground_rejects_before_image_preflight
      ; Alcotest.test_case
            "replay network drift rejects even always allow"
            `Quick test_replay_network_drift_rejected_before_always_allow
      ; Alcotest.test_case
            "Execute guest start failure reports sandbox and conditions"
            `Quick test_execute_guest_start_failure_reports_sandbox_and_conditions
      ; Alcotest.test_case
            "Execute that ran names its network mode"
            `Quick test_execute_ran_command_reports_its_network_mode
      ; Alcotest.test_case
            "shim route decides empty shim_execution_evidence visibility"
            `Quick test_shim_route_model_fields
      ; Alcotest.test_case
            "Execute names the microVM backend its factory froze"
            `Quick test_execute_names_the_frozen_microvm_backend
      ; Alcotest.test_case
            "Execute identity failure after start keeps the identity code"
            `Quick test_execute_identity_failure_after_start_reports_identity_code
      ; Alcotest.test_case
            "Execute identity refused at container creation keeps the identity code"
            `Quick test_execute_identity_refused_at_container_creation_reports_identity_code
      ; Alcotest.test_case
            "Execute identity refused at container adoption keeps the identity code"
            `Quick test_execute_identity_refused_at_container_adoption_reports_identity_code
      ] )
  ]
