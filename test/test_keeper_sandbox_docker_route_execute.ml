open Test_keeper_sandbox_docker_route_fixture

module Workspace = Masc.Workspace
module Keeper_meta_contract = Masc.Keeper_meta_contract
module Keeper_tool_execute_runtime = Masc.Keeper_tool_execute_runtime
module Keeper_workspace_ops = Masc.Keeper_workspace_ops

module Keeper_sandbox = Masc.Keeper_sandbox

module Keeper_alerting_path = Masc.Keeper_alerting_path
module Fs_compat = Fs_compat
module Json = Yojson.Safe.Util

let docker_log_has_container_execution log =
  String_util.contains_substring ("\n" ^ log) "\nrun "
  || String_util.contains_substring ("\n" ^ log) "\nexec "

let process_exit_code = function
  | Unix.WEXITED code -> code
  | Unix.WSIGNALED _ | Unix.WSTOPPED _ -> 255

let run_process_ok ~cwd prog argv =
  let original_cwd = Sys.getcwd () in
  let dev_null = Unix.openfile Filename.null [ Unix.O_WRONLY ] 0o600 in
  Fun.protect
    ~finally:(fun () ->
      Unix.close dev_null;
      Sys.chdir original_cwd)
    (fun () ->
      Sys.chdir cwd;
      let pid =
        Unix.create_process_env prog argv (Unix.environment ()) Unix.stdin
          dev_null dev_null
      in
      let _, status = Masc_test_deps.waitpid_nointr pid in
      let code = process_exit_code status in
      if code <> 0 then
        Alcotest.failf "command failed (%d): %s" code
          (String.concat " " (Array.to_list argv)))

let git_ok ~cwd args =
  run_process_ok ~cwd "git" (Array.of_list ("git" :: args))

let write_repositories_toml ~base_path ~repo_name ~url =
  let config_dir =
    Filename.concat (Filename.concat base_path Common.masc_dirname) "config"
  in
  ensure_dir config_dir;
  write_file
    (Filename.concat config_dir "repositories.toml")
    (Printf.sprintf
       "[repository.%s]\n\
        name = \"%s\"\n\
        url = \"%s\"\n\
        local_path = \"repos/%s\"\n\
        aliases = []\n\
        default_branch = \"main\"\n\
        keepers = []\n\
        status = \"Active\"\n\
        auto_sync = false\n\
        sync_interval = 300\n\
        created_at = 0\n\
        updated_at = 0\n"
       repo_name
       repo_name
       (String.escaped url)
       repo_name)

let setup_ready_repo_with_origin ~config ~repo_name ~repo =
  let base_path = config.Workspace.base_path in
  let remote = Filename.concat base_path (Printf.sprintf ".remote-%s.git" repo_name) in
  let seed = Filename.concat base_path (Printf.sprintf "seed-%s" repo_name) in
  git_ok ~cwd:base_path
    [ "init"; "--bare"; "-q"; "--initial-branch=main"; remote ];
  git_ok ~cwd:base_path [ "clone"; "-q"; remote; seed ];
  git_ok ~cwd:seed [ "config"; "user.email"; "test@example.com" ];
  git_ok ~cwd:seed [ "config"; "user.name"; "Test" ];
  write_file (Filename.concat seed "README.md") "v1\n";
  git_ok ~cwd:seed [ "add"; "README.md" ];
  git_ok ~cwd:seed [ "commit"; "-q"; "-m"; "init" ];
  git_ok ~cwd:seed [ "push"; "-q"; "origin"; "main" ];
  ensure_dir (Filename.dirname repo);
  git_ok ~cwd:(Filename.dirname repo) [ "clone"; "-q"; remote; repo ];
  write_repositories_toml ~base_path ~repo_name ~url:remote

let ensure_git_repo repo =
  ensure_dir repo;
  if not (Sys.file_exists (Filename.concat repo ".git")) then
    git_ok ~cwd:repo [ "init"; "-q" ]

let with_tool_policy_config f = f ()

(* A completed Execute records its route ([via], [requested_sandbox],
   [sandbox_profile]) in the ledger's execution evidence, not in the text the
   model reads (#39035). *)
let evidence_string_field (outcome : Masc.Keeper_tool_execution.t) field =
  Option.bind
    (Masc.Keeper_tool_call_log.execution_evidence_of_metadata outcome.metadata)
    (fun evidence -> Json.member field evidence |> Json.to_string_option)

let assert_docker_route_fires ~config ~meta ~playground =
  let rel_dir = "scratch" in
  let rel_path = Filename.concat rel_dir "demo.txt" in
  let host_path = Filename.concat playground rel_path in
  ensure_dir (Filename.dirname host_path);
  ignore (Fs_compat.save_file_atomic host_path "alpha\nbeta\ngamma\n");
  let cases =
    [
      ( "rg",
        `Assoc
          [
            ("op", `String "rg");
            ("pattern", `String "alpha");
            ("path", `String rel_dir);
          ] );
    ]
  in
  List.iter
    (fun (op, args) ->
      let raw =
        Keeper_workspace_ops.handle_tool_search_files ~turn_sandbox_factory:None ~config ~meta ~args
      in
      if not (response_mentions raw "error" "sandbox_image") then
        Alcotest.failf "unexpected %s docker-route response: %s" op raw)
    cases

(* ── Tests ───────────────────────────────────────────────────────── *)

let test_readonly_ops_route_through_docker () =
  setup_with_sandbox ~sandbox:Keeper_types_profile_sandbox.Docker
  @@ fun ~config ~meta ~playground ->
  assert_docker_route_fires ~config ~meta ~playground

let test_cat_legacy_keeper_skips_docker () =
  setup ~sandbox:Keeper_types_profile_sandbox.Remote_ssh
  @@ fun ~config ~meta ~playground ->
  let host_path = Filename.concat playground "scratch/x" in
  ensure_dir (Filename.dirname host_path);
  ignore (Fs_compat.save_file_atomic host_path "matrix");
  let raw =
    Keeper_workspace_ops.handle_tool_search_files ~turn_sandbox_factory:None ~config ~meta
      ~args:(`Assoc [ ("op", `String "cat"); ("path", `String host_path) ])
  in
  Alcotest.(check bool)
    "legacy keeper does not surface docker image error"
    false
    (response_mentions raw "error" "sandbox_image")

let fake_docker_bash_rg_no_match_script =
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
  case \"$*\" in\n\
    *rg*) exit 1 ;;\n\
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

let test_execute_without_catalog_image_fails_before_docker () =
  with_fake_docker
    "#!/bin/sh\n\
     printf '%s\\n' \"$*\" >> \"$MASC_KEEPER_TEST_DOCKER_LOG\"\n\
     exit 2\n"
  @@ fun () ->

  setup ~sandbox:Keeper_types_profile_sandbox.Docker
  @@ fun ~config ~meta ~playground ->
  let log_path = Filename.concat config.Workspace.base_path "docker.log" in
  with_env "MASC_KEEPER_TEST_DOCKER_LOG" log_path @@ fun () ->
  with_turn_sandbox_factory ~config ~meta @@ fun factory ->
  let raw =
    Keeper_tool_execute_runtime.handle_tool_execute ~result_projection:Tool_output.default_model_projection ~shell_ir_rewrite:Masc.Keeper_shell_tool_command.refuse_reserved_command ~turn_sandbox_factory:(Some factory) ~config ~meta
      ~args:(tool_execute_typed_exec_args ~cwd:playground "pwd" ~argv:[])
      ()
  in
  Alcotest.(check (option bool)) "Docker request did not run on Host" None
    (parse_bool_field raw "ok");
  Alcotest.(check bool) "missing Docker image is explicit" true
    (response_mentions raw "error" "sandbox_image_unresolved");

  Alcotest.(check (option string)) "no local fallback" None
    (parse_string_field raw "sandbox_fallback");
  Alcotest.(check bool) "Docker not started for an unresolved image" false
    (Sys.file_exists log_path)

let test_execute_legacy_skips_docker () =
  setup ~sandbox:Keeper_types_profile_sandbox.Remote_ssh
  @@ fun ~config ~meta ~playground:_ ->
  let outside_cwd = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir outside_cwd) @@ fun () ->
  let raw =
    Keeper_tool_execute_runtime.handle_tool_execute ~result_projection:Tool_output.default_model_projection ~shell_ir_rewrite:Masc.Keeper_shell_tool_command.refuse_reserved_command ~turn_sandbox_factory:None ~config ~meta
      ~args:(`Assoc [ ("cmd", `String "echo hello"); ("cwd", `String outside_cwd) ])
      ()
  in
  Alcotest.(check bool)
    "legacy Execute does not surface docker image error"
    false
    (response_mentions raw "error" "sandbox_image")

let test_execute_git_status_readonly () =
  with_fake_docker fake_docker_echo_script @@ fun () ->
  setup ~sandbox:Keeper_types_profile_sandbox.Docker
  @@ fun ~config ~meta ~playground ->
  Masc_test_deps.write_sandbox_image_catalog
    ~base_path:config.Workspace.base_path
    [ "base", "alpine:test" ];
  let meta = { meta with Keeper_meta_contract.sandbox_image = Some "base" } in
  with_turn_sandbox_factory ~config ~meta @@ fun factory ->
  let repo = Filename.concat (Filename.concat playground "repos") "masc" in
  setup_ready_repo_with_origin ~config ~repo_name:"masc" ~repo;
  let raw =
    Keeper_tool_execute_runtime.handle_tool_execute ~result_projection:Tool_output.default_model_projection
      ~shell_ir_rewrite:Masc.Keeper_shell_tool_command.refuse_reserved_command
      ~turn_sandbox_factory:(Some factory)
      ~config
      ~meta
      ~args:(tool_execute_typed_exec_args ~cwd:repo "git" ~argv:[ "status"; "--short" ])
      ()
  in
  Alcotest.(check (option bool)) "git status succeeds"
    (Some true)
    (parse_bool_field raw "ok");
  Alcotest.(check (option bool)) "typed response" (Some true)
    (parse_bool_field raw "typed")

let test_execute_git_routes_through_docker () =
  setup_with_sandbox ~sandbox:Keeper_types_profile_sandbox.Docker @@ fun ~config ~meta ~playground ->
  let repo = Filename.concat (Filename.concat playground "repos") "masc" in
  setup_ready_repo_with_origin ~config ~repo_name:"masc" ~repo;
  let raw =
    Keeper_tool_execute_runtime.handle_tool_execute ~result_projection:Tool_output.default_model_projection ~shell_ir_rewrite:Masc.Keeper_shell_tool_command.refuse_reserved_command ~turn_sandbox_factory:None ~config ~meta
      ~args:(tool_execute_typed_exec_args ~cwd:repo "git" ~argv:[ "status" ])
      ()
  in
  Alcotest.(check (option bool)) "Docker git did not run on Host" None
    (parse_bool_field raw "ok");
  Alcotest.(check bool) "missing factory is explicit" true
    (response_mentions raw "error" "requires a turn sandbox factory");
  Alcotest.(check (option string)) "no local fallback" None
    (parse_string_field raw "sandbox_fallback")

let test_execute_git_uses_turn_runtime () =
  with_fake_docker fake_docker_echo_script @@ fun () ->
  setup_with_sandbox ~sandbox:Keeper_types_profile_sandbox.Docker @@ fun ~config ~meta ~playground ->
  Masc_test_deps.write_sandbox_image_catalog
    ~base_path:config.Workspace.base_path
    [ "base", "alpine:test" ];
  let meta = { meta with Keeper_meta_contract.sandbox_image = Some "base" } in
  let repo = Filename.concat (Filename.concat playground "repos") "masc" in
  setup_ready_repo_with_origin ~config ~repo_name:"masc" ~repo;
  let log_path = Filename.concat config.Workspace.base_path "docker.log" in
  with_turn_sandbox_factory ~config ~meta @@ fun factory ->
  with_env "MASC_KEEPER_TEST_DOCKER_LOG" log_path @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_SECCOMP_PROFILE" "" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_ROOTLESS" "false" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_USERNS" "false" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_CLEANUP_ENABLED" "false" @@ fun () ->
  let raw =
    Keeper_tool_execute_runtime.handle_tool_execute ~result_projection:Tool_output.default_model_projection ~shell_ir_rewrite:Masc.Keeper_shell_tool_command.refuse_reserved_command ~turn_sandbox_factory:(Some factory) ~config ~meta
      ~args:(tool_execute_typed_exec_args ~cwd:repo "git" ~argv:[ "status" ])
      ()
  in
  (match parse_bool_field raw "ok" with
   | Some true -> ()
   | other ->
     Alcotest.failf
       "git bash succeeds through turn docker: ok=%s raw=%s"
       (match other with
        | Some true -> "Some true"
        | Some false -> "Some false"
        | None -> "None")
       raw);
  let log = read_file log_path in
  Alcotest.(check bool) "git started docker session" true
    (String_util.contains_substring log "run -d");
  Alcotest.(check bool) "git used docker exec" true
    (String_util.contains_substring log "\nexec ")

let test_execute_git_without_github_bundle_succeeds () =
  with_fake_docker fake_docker_echo_script @@ fun () ->
  setup_with_sandbox ~sandbox:Keeper_types_profile_sandbox.Docker @@ fun ~config ~meta ~playground ->
  Masc_test_deps.write_sandbox_image_catalog
    ~base_path:config.Workspace.base_path
    [ "base", "alpine:test" ];
  let meta = { meta with Keeper_meta_contract.sandbox_image = Some "base" } in
  let repo = Filename.concat (Filename.concat playground "repos") "masc" in
  setup_ready_repo_with_origin ~config ~repo_name:"masc" ~repo;
  let log_path = Filename.concat config.Workspace.base_path "docker.log" in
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
      ~args:(tool_execute_typed_exec_args ~cwd:repo "git" ~argv:[ "status" ])
      ()
  in
  Alcotest.(check (option bool)) "typed git succeeds without GH bundle" (Some true)
    (parse_bool_field raw "ok");
  let log = if Sys.file_exists log_path then read_file log_path else "" in
  Alcotest.(check bool) "typed git uses docker exec" true
    (String_util.contains_substring log "\nexec ");
  Alcotest.(check bool) "typed git has no failure class" true
    Yojson.Safe.Util.(member "failure_class" (Yojson.Safe.from_string raw) = `Null)

let test_execute_git_c_option_is_owned_by_cli () =
  with_fake_docker fake_docker_echo_script @@ fun () ->
  setup_with_sandbox ~sandbox:Keeper_types_profile_sandbox.Docker @@ fun ~config ~meta ~playground ->
  Masc_test_deps.write_sandbox_image_catalog
    ~base_path:config.Workspace.base_path
    [ "base", "alpine:test" ];
  let meta = { meta with Keeper_meta_contract.sandbox_image = Some "base" } in
  let log_path = Filename.concat config.Workspace.base_path "docker.log" in
  with_env "MASC_KEEPER_TEST_DOCKER_LOG" log_path @@ fun () ->
  with_turn_sandbox_factory ~config ~meta @@ fun factory ->
  let raw =
    Keeper_tool_execute_runtime.handle_tool_execute ~result_projection:Tool_output.default_model_projection ~shell_ir_rewrite:Masc.Keeper_shell_tool_command.refuse_reserved_command ~turn_sandbox_factory:(Some factory) ~config ~meta
      ~args:
        (tool_execute_typed_exec_args ~cwd:playground "git"
           ~argv:[ "-C"; "repos/masc/.worktrees/missing"; "status" ])
      ()
  in
  Alcotest.(check (option bool))
    "MASC does not reject product-specific CLI syntax"
    (Some true)
    (parse_bool_field raw "ok");
  Alcotest.(check bool) "opaque argv reaches the sandbox" true
    (Sys.file_exists log_path)

let test_execute_git_c_bare_worktrees_is_owned_by_cli () =
  with_fake_docker fake_docker_echo_script @@ fun () ->
  setup_with_sandbox ~sandbox:Keeper_types_profile_sandbox.Docker @@ fun ~config ~meta ~playground ->
  Masc_test_deps.write_sandbox_image_catalog
    ~base_path:config.Workspace.base_path
    [ "base", "alpine:test" ];
  let meta = { meta with Keeper_meta_contract.sandbox_image = Some "base" } in
  let repo = Filename.concat (Filename.concat playground "repos") "masc" in
  let worktree = Filename.concat repo ".worktrees/task-229" in
  ensure_dir worktree;
  git_ok ~cwd:repo [ "init"; "-q" ];
  git_ok ~cwd:worktree [ "init"; "-q" ];
  let log_path = Filename.concat config.Workspace.base_path "docker.log" in
  with_env "MASC_KEEPER_TEST_DOCKER_LOG" log_path @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_SECCOMP_PROFILE" "" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_ROOTLESS" "false" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_USERNS" "false" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_CLEANUP_ENABLED" "false" @@ fun () ->
  with_turn_sandbox_factory ~config ~meta @@ fun factory ->
  let raw =
    Keeper_tool_execute_runtime.handle_tool_execute ~result_projection:Tool_output.default_model_projection ~shell_ir_rewrite:Masc.Keeper_shell_tool_command.refuse_reserved_command ~turn_sandbox_factory:(Some factory) ~config ~meta
      ~args:
        (tool_execute_typed_exec_args ~cwd:playground "git"
           ~argv:[ "-C"; ".worktrees/task-229"; "status"; "-sb" ])
      ()
  in
  Alcotest.(check (option bool))
    "MASC does not infer repository semantics from argv"
    (Some true)
    (parse_bool_field raw "ok");
  Alcotest.(check bool) "opaque argv reaches the sandbox" true
    (Sys.file_exists log_path)

let test_execute_git_push_routes_docker () =
  with_fake_docker fake_docker_echo_script @@ fun () ->
  setup ~sandbox:Keeper_types_profile_sandbox.Docker
  @@ fun ~config ~meta ~playground ->
  Masc_test_deps.write_sandbox_image_catalog
    ~base_path:config.Workspace.base_path
    [ "base", "alpine:test" ];
  let meta = { meta with Keeper_meta_contract.sandbox_image = Some "base" } in
  let repo = Filename.concat (Filename.concat playground "repos") "masc" in
  ensure_dir repo;
  git_ok ~cwd:playground [ "init"; "-q" ];
  git_ok ~cwd:playground [ "config"; "user.email"; "test@example.com" ];
  git_ok ~cwd:playground [ "config"; "user.name"; "test" ];
  git_ok ~cwd:playground [ "commit"; "--allow-empty"; "-m"; "initial"; "-q" ];
  git_ok ~cwd:playground [ "branch"; "-m"; "main" ];
  git_ok ~cwd:repo [ "init"; "-q" ];
  git_ok ~cwd:repo [ "config"; "user.email"; "test@example.com" ];
  git_ok ~cwd:repo [ "config"; "user.name"; "test" ];
  git_ok ~cwd:repo [ "remote"; "add"; "origin"; playground ];
  git_ok ~cwd:repo [ "fetch"; "origin"; "-q" ];
  git_ok ~cwd:repo [ "branch"; "-m"; "main" ];
  git_ok ~cwd:repo [ "reset"; "--hard"; "origin/main" ];
  git_ok ~cwd:repo [ "branch"; "--set-upstream-to=origin/main"; "main" ];
  let log_path = Filename.concat config.Workspace.base_path "docker.log" in
  with_env "MASC_KEEPER_TEST_DOCKER_LOG" log_path @@ fun () ->
  with_turn_sandbox_factory ~config ~meta @@ fun factory ->
  let outcome =
    Keeper_tool_execute_runtime.handle_tool_execute_with_outcome ~result_projection:Tool_output.default_model_projection ~shell_ir_rewrite:Masc.Keeper_shell_tool_command.refuse_reserved_command ~turn_sandbox_factory:(Some factory) ~config ~meta
      ~args:
        (tool_execute_typed_exec_args ~cwd:repo "git"
           ~argv:[ "push"; "origin"; "feature/proof" ])
      ()
  in
  let raw = outcome.raw_output in
  Alcotest.(check (option bool)) "git push succeeds even without write access"
    (Some true)
    (parse_bool_field raw "ok");
  Alcotest.(check (option string)) "git push routes through docker" (Some "docker")
    (evidence_string_field outcome "via");
  let log = if Sys.file_exists log_path then read_file log_path else "" in
  Alcotest.(check bool) "docker container was invoked" true
    (docker_log_has_container_execution log)

let test_execute_git_push_routes_through_docker () =
  with_fake_docker fake_docker_echo_script @@ fun () ->
  setup_with_sandbox ~sandbox:Keeper_types_profile_sandbox.Docker @@ fun ~config ~meta ~playground ->
  Masc_test_deps.write_sandbox_image_catalog
    ~base_path:config.Workspace.base_path
    [ "base", "alpine:test" ];
  let meta = { meta with Keeper_meta_contract.sandbox_image = Some "base" } in
  let repo = Filename.concat (Filename.concat playground "repos") "masc" in
  setup_ready_repo_with_origin ~config ~repo_name:"masc" ~repo;
  let log_path = Filename.concat config.Workspace.base_path "docker.log" in
  with_env "MASC_KEEPER_TEST_DOCKER_LOG" log_path @@ fun () ->
  with_turn_sandbox_factory ~config ~meta @@ fun factory ->
  let outcome =
    Keeper_tool_execute_runtime.handle_tool_execute_with_outcome ~result_projection:Tool_output.default_model_projection ~shell_ir_rewrite:Masc.Keeper_shell_tool_command.refuse_reserved_command ~turn_sandbox_factory:(Some factory) ~config ~meta
      ~args:
        (tool_execute_typed_exec_args ~cwd:repo "git"
           ~argv:[ "push"; "origin"; "feature/proof" ])
      ()
  in
  let raw = outcome.raw_output in
  Alcotest.(check (option bool)) "push succeeds via fake docker" (Some true)
    (parse_bool_field raw "ok");
  Alcotest.(check (option string)) "push via docker" (Some "docker")
    (evidence_string_field outcome "via");
  let log = read_file log_path in
  Alcotest.(check bool) "git push started docker session" true
    (String_util.contains_substring log "run -d");
  Alcotest.(check bool) "git push used typed docker exec argv" true
    (String_util.contains_substring log "\nexec ")

let test_tool_search_files_repo_review_is_unsupported () =
  with_tool_policy_config @@ fun () ->
  setup ~sandbox:Keeper_types_profile_sandbox.Docker
  @@ fun ~config ~meta ~playground ->
  let raw =
    Keeper_workspace_ops.handle_tool_search_files
      ~turn_sandbox_factory:None ~config ~meta
      ~args:
        (`Assoc
           [ ("op", `String "gh")
           ; ("cmd", `String "pr review 123 --approve --body ok")
           ; ("cwd", `String playground)
           ])
  in
  (match parse_bool_field raw "ok" with
   | Some true -> Alcotest.failf "repo action unexpectedly succeeded: %s" raw
   | Some false | None -> ());
  Alcotest.(check bool)
    "repo action op fails closed with unsupported-op error"
    true
    (response_mentions raw "error" "does not support op");
  Alcotest.(check (option string))
    "handler preserves requested op, not rewritten to rg"
    (Some "gh")
    (parse_string_field raw "op")

let test_execute_fake_docker_executes () =
  with_fake_docker fake_docker_echo_script @@ fun () ->
  setup ~sandbox:Keeper_types_profile_sandbox.Docker
  @@ fun ~config ~meta ~playground ->
  Masc_test_deps.write_sandbox_image_catalog
    ~base_path:config.Workspace.base_path
    [ "base", "alpine:test" ];
  let meta = { meta with Keeper_meta_contract.sandbox_image = Some "base" } in
  with_turn_sandbox_factory ~config ~meta @@ fun factory ->
  let outcome =
    Keeper_tool_execute_runtime.handle_tool_execute_with_outcome ~result_projection:Tool_output.default_model_projection ~shell_ir_rewrite:Masc.Keeper_shell_tool_command.refuse_reserved_command ~turn_sandbox_factory:(Some factory) ~config ~meta
      ~args:(tool_execute_typed_exec_args ~cwd:playground "echo" ~argv:[ "hello" ])
      ()
  in
  let raw = outcome.raw_output in
  Alcotest.(check (option bool)) "bash via fake docker is ok" (Some true)
    (parse_bool_field raw "ok");
  Alcotest.(check (option string)) "bash via=docker" (Some "docker")
    (evidence_string_field outcome "via");
  Alcotest.(check bool) "bash output includes fake docker stdout" true
    (response_mentions raw "output" "stdout:")

let test_execute_allows_validator_safe_pipe_redirect_in_docker_route () =
  with_tool_policy_config @@ fun () ->
  with_fake_docker fake_docker_echo_script @@ fun () ->
  setup_with_sandbox ~sandbox:Keeper_types_profile_sandbox.Docker @@ fun ~config ~meta ~playground ->
  Masc_test_deps.write_sandbox_image_catalog
    ~base_path:config.Workspace.base_path
    [ "base", "alpine:test" ];
  let meta = { meta with Keeper_meta_contract.sandbox_image = Some "base" } in
  let log_path = Filename.concat config.Workspace.base_path "docker.log" in
  with_env "MASC_KEEPER_TEST_DOCKER_LOG" log_path @@ fun () ->
  with_turn_sandbox_factory ~config ~meta @@ fun factory ->
  let outcome =
    Keeper_tool_execute_runtime.handle_tool_execute_with_outcome ~result_projection:Tool_output.default_model_projection ~shell_ir_rewrite:Masc.Keeper_shell_tool_command.refuse_reserved_command ~turn_sandbox_factory:(Some factory) ~config ~meta
      ~args:
        (tool_execute_command_args ~cwd:playground "ls lib/ | head -20")
      ()
  in
  let raw = outcome.raw_output in
  Alcotest.(check (option bool)) "safe pipeline is allowed" (Some true)
    (parse_bool_field raw "ok");
  Alcotest.(check (option string))
    "safe pipeline routes through docker"
    (Some "docker")
    (evidence_string_field outcome "via");
  Alcotest.(check bool) "bash output includes fake docker stdout" true
    (response_mentions raw "output" "stdout:")

let test_execute_exit_one_remains_failure_in_docker_route () =
  with_fake_docker fake_docker_bash_rg_no_match_script @@ fun () ->
  setup_with_sandbox ~sandbox:Keeper_types_profile_sandbox.Docker @@ fun ~config ~meta ~playground ->
  Masc_test_deps.write_sandbox_image_catalog
    ~base_path:config.Workspace.base_path
    [ "base", "alpine:test" ];
  let meta = { meta with Keeper_meta_contract.sandbox_image = Some "base" } in
  let lib =
    Filename.concat
      (Filename.concat (Filename.concat playground "repos") "masc")
      "lib"
  in
  ensure_git_repo (Filename.dirname lib);
  ensure_dir lib;
  ignore (Fs_compat.save_file_atomic (Filename.concat lib "sample.ml") "alpha\n");
  let log_path = Filename.concat config.Workspace.base_path "docker.log" in
  with_env "MASC_KEEPER_TEST_DOCKER_LOG" log_path @@ fun () ->
  with_turn_sandbox_factory ~config ~meta @@ fun factory ->
  let raw =
    Keeper_tool_execute_runtime.handle_tool_execute ~result_projection:Tool_output.default_model_projection ~shell_ir_rewrite:Masc.Keeper_shell_tool_command.refuse_reserved_command ~turn_sandbox_factory:(Some factory) ~config ~meta
      ~args:
        (tool_execute_typed_exec_args ~cwd:playground "rg"
           ~argv:[ "missing_one|missing_two"; "repos/masc/lib" ])
      ()
  in
  Alcotest.(check (option bool)) "exit one is not success"
    (Some false)
    (parse_bool_field raw "ok");
  Alcotest.(check int) "rg keeps exit=1 status" 1
    (parse_status_exit_code raw)

let test_execute_blocks_file_redirect_before_docker () =
  with_fake_docker fake_docker_echo_script @@ fun () ->
  setup_with_sandbox ~sandbox:Keeper_types_profile_sandbox.Docker @@ fun ~config ~meta ~playground ->
  let log_path = Filename.concat config.Workspace.base_path "docker.log" in
  with_env "MASC_KEEPER_TEST_DOCKER_LOG" log_path @@ fun () ->
  let raw =
    Keeper_tool_execute_runtime.handle_tool_execute ~result_projection:Tool_output.default_model_projection ~shell_ir_rewrite:Masc.Keeper_shell_tool_command.refuse_reserved_command ~turn_sandbox_factory:None ~config ~meta
      ~args:
        (`Assoc
          [
            ("cmd", `String "echo hello > out.txt");
            ("cwd", `String playground);
          ])
      ()
  in
  (match parse_bool_field raw "ok" with
   | Some true -> Alcotest.failf "legacy cmd unexpectedly succeeded: %s" raw
   | Some false | None -> ());
  Alcotest.(check (option string))
    "typed boundary error"
    (Some
       "$.cmd is not a supported typed Execute field; accepted: argv, command, \
        shell, cwd, timeout_sec, intent, run_in_background, endpoint, \
        stdin_result")
    (parse_string_field raw "error");
  Alcotest.(check bool) "docker was not invoked" false
    (Sys.file_exists log_path)

let test_execute_repo_checks_routes_through_docker () =
  with_fake_docker fake_docker_echo_script @@ fun () ->
  setup_with_sandbox ~sandbox:Keeper_types_profile_sandbox.Docker @@ fun ~config ~meta ~playground ->
  Masc_test_deps.write_sandbox_image_catalog
    ~base_path:config.Workspace.base_path
    [ "base", "alpine:test" ];
  let meta = { meta with Keeper_meta_contract.sandbox_image = Some "base" } in
  let log_path = Filename.concat config.Workspace.base_path "docker.log" in
  with_env "MASC_KEEPER_TEST_DOCKER_LOG" log_path @@ fun () ->
  with_turn_sandbox_factory ~config ~meta @@ fun factory ->
  let outcome =
    Keeper_tool_execute_runtime.handle_tool_execute_with_outcome ~result_projection:Tool_output.default_model_projection ~shell_ir_rewrite:Masc.Keeper_shell_tool_command.refuse_reserved_command ~turn_sandbox_factory:(Some factory) ~config ~meta
      ~args:
        (tool_execute_typed_exec_args ~cwd:playground "gh"
           ~argv:[ "pr"; "checks"; "15659"; "--repo"; "jeong-sik/masc" ])
      ()
  in
  let raw = outcome.raw_output in
  Alcotest.(check (option bool)) "typed gh succeeds" (Some true)
    (parse_bool_field raw "ok");
  Alcotest.(check (option string))
    "typed gh routes through docker"
    (Some "docker")
    (evidence_string_field outcome "via");
  Alcotest.(check (option string))
    "no legacy shell next-tool bridge"
    None
    (parse_string_field raw "required_next_tool");
  let log = if Sys.file_exists log_path then read_file log_path else "" in
  Alcotest.(check bool) "docker container was invoked" true
    (docker_log_has_container_execution log)

let test_execute_rewrites_host_path_command_for_docker () =
  with_fake_docker fake_docker_echo_script @@ fun () ->
  setup ~sandbox:Keeper_types_profile_sandbox.Docker
  @@ fun ~config ~meta ~playground ->
  Masc_test_deps.write_sandbox_image_catalog
    ~base_path:config.Workspace.base_path
    [ "base", "alpine:test" ];
  let meta = { meta with Keeper_meta_contract.sandbox_image = Some "base" } in
  let container_root = Keeper_sandbox.container_root meta.name in
  ensure_git_repo (Filename.concat (Filename.concat playground "repos") "masc");
  with_turn_sandbox_factory ~config ~meta @@ fun factory ->
  let raw =
    Keeper_tool_execute_runtime.handle_tool_execute ~result_projection:Tool_output.default_model_projection ~shell_ir_rewrite:Masc.Keeper_shell_tool_command.refuse_reserved_command ~turn_sandbox_factory:(Some factory) ~config ~meta
      ~args:
        (tool_execute_typed_exec_args ~cwd:playground "ls"
           ~argv:
             [
               Printf.sprintf "%s/repos/masc"
                 (Keeper_alerting_path.strip_trailing_slashes playground);
             ])
      ()
  in
  Alcotest.(check (option bool)) "bash via fake docker is ok" (Some true)
    (parse_bool_field raw "ok");
  Alcotest.(check bool) "command uses container path" true
    (response_mentions raw "output"
       (Filename.concat container_root "repos/masc"));
  Alcotest.(check bool) "command no longer leaks host playground path" false
    (response_mentions raw "output" playground)

let suites =
  [ ( "docker_route_fires"
    , [ Alcotest.test_case
            "docker tool execute ops route through docker"
            `Quick test_readonly_ops_route_through_docker
      ; Alcotest.test_case
            "docker Execute refuses an unresolved image before startup"
            `Quick test_execute_without_catalog_image_fails_before_docker
      ; Alcotest.test_case
            "docker Execute git cmd routes through docker"
            `Quick test_execute_git_routes_through_docker
      ; Alcotest.test_case
            "docker Execute git uses turn runtime"
            `Quick test_execute_git_uses_turn_runtime
      ; Alcotest.test_case
            "docker Execute git works without credential bundle"
            `Quick test_execute_git_without_github_bundle_succeeds
      ; Alcotest.test_case
            "docker keeper leaves git -C syntax to the CLI"
            `Quick test_execute_git_c_option_is_owned_by_cli
      ; Alcotest.test_case
            "docker keeper does not infer repository cwd from argv"
            `Quick test_execute_git_c_bare_worktrees_is_owned_by_cli
      ; Alcotest.test_case
            "readonly keeper git status works"
            `Quick test_execute_git_status_readonly
      ; Alcotest.test_case
            "docker keeper git push routes through sandbox"
            `Quick test_execute_git_push_routes_docker
      ; Alcotest.test_case
            "docker keeper git push routes through docker"
            `Quick test_execute_git_push_routes_through_docker
      ; Alcotest.test_case
            "tool_search_files repo review is unsupported"
            `Quick test_tool_search_files_repo_review_is_unsupported
      ; Alcotest.test_case
            "docker Execute executes through fake docker"
            `Quick test_execute_fake_docker_executes
      ; Alcotest.test_case
            "docker Execute safe pipe redirect routes through docker"
            `Quick test_execute_allows_validator_safe_pipe_redirect_in_docker_route
      ; Alcotest.test_case
            "docker Execute exit one remains failure"
            `Quick test_execute_exit_one_remains_failure_in_docker_route
      ; Alcotest.test_case
            "docker Execute blocks file redirects before docker"
            `Quick test_execute_blocks_file_redirect_before_docker
      ; Alcotest.test_case
            "docker Execute routes repo checks through docker"
            `Quick test_execute_repo_checks_routes_through_docker
      ; Alcotest.test_case
            "docker Execute rewrites host paths before exec"
            `Quick test_execute_rewrites_host_path_command_for_docker
      ] )
  ; ( "docker_route_skipped"
    , [ Alcotest.test_case "legacy keeper skips docker route" `Quick
            test_cat_legacy_keeper_skips_docker
      ; Alcotest.test_case "legacy Execute skips docker route" `Quick
            test_execute_legacy_skips_docker
      ] )
  ]
