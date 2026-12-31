(** A Docker keeper is shown container paths, never the host path.

    Pins the typed Execute response and the base prompt, so a refactor cannot
    silently echo the host absolute path.

    Background: PR #11080 removed [sandbox_host_root] / [playground_path] from
    [execution_context], but sibling [cwd] response fields still echoed the
    host absolute path. *)

open Alcotest
open Masc

let temp_dir prefix =
  let dir = Filename.temp_file prefix "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir

let make_docker_meta ~name : Keeper_meta_contract.keeper_meta =
  let json =
    `Assoc
      [
        ("name", `String name);
        ("trace_id", `String ("trace-" ^ name));
      ]
  in
  match Masc_test_deps.meta_of_json_fixture json with
  | Ok meta ->
    { meta with
      sandbox_profile = Keeper_types_profile_sandbox.Docker
    }
  | Error e -> Alcotest.fail e

let test_unresolved_ssh_location_is_unavailable () =
  let base = temp_dir "shell_docker_cwd_resp_" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base)
    (fun () ->
      let config = Workspace.default_config base in
      let explicit_cwd =
        Keeper_sandbox_repo_path.normalize_path
          (Filename.concat base "explicit-local-allowed")
      in
      Unix.mkdir explicit_cwd 0o755;
      let ssh_meta =
        { (make_docker_meta ~name:"ssh-unresolved-path") with
          sandbox_profile = Keeper_types_profile_sandbox.Remote_ssh
        }
      in
      let response =
        Keeper_tool_execute_route.location_fields
          ~remote_workspace_root:None ~config ~meta:ssh_meta
          ~args:(`Assoc [ "cwd", `String explicit_cwd ]) ~cwd:explicit_cwd
      in
      let location =
        match List.assoc_opt "execution_location" response with
        | Some (`Assoc fields) -> fields
        | _ -> fail "unresolved SSH must retain its typed location evidence"
      in
      check bool "unresolved SSH location is unavailable" true
        (List.assoc_opt "scope" location = Some (`String "unavailable"));
      check bool "unresolved SSH names its namespace failure" true
        (List.assoc_opt "reason" location = Some (`String "remote_ssh_namespace_unresolved"));
      List.iter (fun field ->
        check bool ("unresolved SSH explicitly returns null " ^ field) true
          (List.assoc_opt field location = Some `Null))
        [ "cwd"; "playground_root"; "repo_root"; "relative_cwd" ])

let test_typed_execute_response_cwd_uses_container_path () =
  Eio_main.run @@ fun _env ->
  let base = temp_dir "typed_exec_docker_cwd_resp_" in
  let config = Workspace.default_config base in
  let meta = make_docker_meta ~name:"typed-exec-cwd-pin" in
  let factory = Keeper_sandbox_factory.create ~config ~meta () in
  Fun.protect
    ~finally:(fun () ->
      Keeper_sandbox_factory.cleanup factory;
      Fs_compat.remove_tree base)
    (fun () ->
       let host_root = Keeper_sandbox.host_root_abs_of_meta ~config meta in
      let host_cwd =
        Filename.concat host_root "repos/masc/.worktrees/task-cwd-pin"
      in
      let visible_root =
        Keeper_sandbox.container_root meta.name
      in
      let prompt =
        match
          Keeper_run_context.build_base_system_prompt
            ~config
            ~profile_defaults:
              Keeper_types_profile_defaults.empty_keeper_profile_defaults
            ~meta
        with
        | Ok (_, prompt) -> prompt
        | Error error -> fail (Keeper_run_context.base_prompt_error_to_string error)
      in
      check bool "Docker prompt does NOT contain host base" false
        (Astring.String.is_infix ~affix:base prompt);
      check bool "Docker prompt contains Keeper-visible sandbox root" true
        (Astring.String.is_infix ~affix:visible_root prompt);
      let response_fields =
        Keeper_tool_execute_route.location_fields ~remote_workspace_root:None
          ~config
          ~meta
          ~args:(`Assoc [ "argv", `List [ `String "find"; `String "." ] ])
          ~cwd:host_cwd
      in
      let full_response = `Assoc response_fields in
      let json_str = Yojson.Safe.to_string full_response in
      check bool "typed Execute cwd JSON does NOT contain host base" false
        (Astring.String.is_infix ~affix:base json_str);
       check bool "typed Execute cwd JSON does NOT contain host cwd" false
         (Astring.String.is_infix ~affix:host_cwd json_str);
      let response_cwd =
        full_response
        |> Yojson.Safe.Util.member "execution_location"
        |> Yojson.Safe.Util.member "cwd"
        |> Yojson.Safe.Util.to_string
      in
      check string
        "typed Execute cwd is projected from the host sandbox root"
        (Filename.concat visible_root "repos/masc/.worktrees/task-cwd-pin")
        response_cwd;
      let error_raw =
        Keeper_tool_execute_runtime.handle_tool_execute ~result_projection:Tool_output.default_model_projection
          ~shell_ir_rewrite:Masc.Keeper_shell_tool_command.refuse_reserved_command
          ~turn_sandbox_factory:(Some factory)
          ~config
          ~meta
          ~args:(`Assoc [ "argv", `List []; "cwd", `String "." ])
          ()
      in
      check bool "Docker validation error does NOT contain host base" false
        (Astring.String.is_infix ~affix:base error_raw);
      let error_response = Yojson.Safe.from_string error_raw in
      let error_location_cwd =
        error_response
        |> Yojson.Safe.Util.member "execution_location"
        |> Yojson.Safe.Util.member "cwd"
        |> Yojson.Safe.Util.to_string
      in
      check string "Docker error location cwd uses visible root"
        visible_root
        error_location_cwd;
      let missing_relative = "missing-relative" in
      let missing_raw =
        Keeper_tool_execute_runtime.handle_tool_execute ~result_projection:Tool_output.default_model_projection
          ~shell_ir_rewrite:Masc.Keeper_shell_tool_command.refuse_reserved_command
          ~turn_sandbox_factory:(Some factory)
          ~config
          ~meta
          ~args:
            (`Assoc
              [ "argv", `List [ `String "pwd" ]
              ; "cwd", `String missing_relative
              ])
          ()
      in
      check bool "Docker missing-cwd error does NOT contain host base" false
        (Astring.String.is_infix ~affix:base missing_raw);
      let missing_response = Yojson.Safe.from_string missing_raw in
      let missing_code =
        missing_response
        |> Yojson.Safe.Util.member "code"
        |> Yojson.Safe.Util.to_string
      in
      let missing_error =
        missing_response
        |> Yojson.Safe.Util.member "error"
        |> Yojson.Safe.Util.to_string
      in
      let missing_location_cwd =
        missing_response
        |> Yojson.Safe.Util.member "execution_location"
        |> Yojson.Safe.Util.member "cwd"
        |> Yojson.Safe.Util.to_string
      in
      check string "Docker missing-cwd code is actionable"
        "cwd_missing"
        missing_code;
      check string "Docker missing-cwd location path is visible"
        (Filename.concat visible_root missing_relative)
        missing_location_cwd;
      let not_directory = "not-directory" in
      let host_file = Filename.concat host_root not_directory in
      let oc = open_out host_file in
      close_out oc;
      let not_directory_raw =
        Keeper_tool_execute_runtime.handle_tool_execute ~result_projection:Tool_output.default_model_projection
          ~shell_ir_rewrite:Masc.Keeper_shell_tool_command.refuse_reserved_command
          ~turn_sandbox_factory:(Some factory)
          ~config
          ~meta
          ~args:
            (`Assoc
              [ "argv", `List [ `String "pwd" ]
              ; "cwd", `String not_directory
              ])
          ()
      in
      check bool "Docker non-directory error does NOT contain host base" false
        (Astring.String.is_infix ~affix:base not_directory_raw);
      let not_directory_response = Yojson.Safe.from_string not_directory_raw in
      let not_directory_code =
        not_directory_response
        |> Yojson.Safe.Util.member "code"
        |> Yojson.Safe.Util.to_string
      in
      let not_directory_error =
        not_directory_response
        |> Yojson.Safe.Util.member "error"
        |> Yojson.Safe.Util.to_string
      in
      let not_directory_location_cwd =
        not_directory_response
        |> Yojson.Safe.Util.member "execution_location"
        |> Yojson.Safe.Util.member "cwd"
        |> Yojson.Safe.Util.to_string
      in
      check string "Docker non-directory code is actionable"
        "cwd_not_directory"
        not_directory_code;
      check bool "Docker cwd errors keep distinct public messages" false
        (String.equal missing_error not_directory_error);
      check string "Docker non-directory location path is visible"
        (Filename.concat visible_root not_directory)
        not_directory_location_cwd)

let test_prompt_keeps_caller_owned_workspace_generation () =
  let admitted_base = temp_dir "keeper_prompt_admitted_" in
  let divergent_base = temp_dir "keeper_prompt_divergent_" in
  Fun.protect
    ~finally:(fun () ->
      Workspace.reset_default_config_cache ();
      Fs_compat.remove_tree admitted_base;
      Fs_compat.remove_tree divergent_base)
    (fun () ->
      Adopted_workspace.with_adopted None @@ fun () ->
      Workspace.reset_default_config_cache ();
      let config = Workspace.default_config admitted_base in
      let meta =
        { (make_docker_meta ~name:"caller-config-pin") with
          sandbox_profile = Keeper_types_profile_sandbox.Remote_ssh
        }
      in
      let declare base remote_root =
        let dir = Filename.concat (Common.masc_dir_from_base_path ~base_path:base) "config" in
        Fs_compat.mkdir_p dir;
        Fs_compat.save_file_atomic (Filename.concat dir "runtime.toml")
          (Printf.sprintf "[exec.ssh.endpoints.proof]\nhost = \"fixture.invalid\"\nuser = \"masc\"\nidentity_file = \"key\"\nknown_hosts_file = \"pins\"\nremote_root = %S\n" remote_root)
        |> function Ok () -> () | Error detail -> fail detail
      in
      declare admitted_base "/srv/admitted";
      declare divergent_base "/srv/divergent";
      let profile_defaults = { Keeper_types_profile_defaults.empty_keeper_profile_defaults with
        remote_endpoint = Some "proof" } in
      let expected_root = "/srv/admitted/caller-config-pin" in
      let divergent_root = "/srv/divergent/caller-config-pin" in
      Masc_test_deps.with_workspace divergent_base @@ fun () ->
      Workspace.reset_default_config_cache ();
      let prompt =
        match
          Keeper_run_context.build_base_system_prompt
            ~config
            ~profile_defaults
            ~meta
        with
        | Ok (_, prompt) -> prompt
        | Error error -> fail (Keeper_run_context.base_prompt_error_to_string error)
      in
      check bool "prompt uses the admitted config sandbox root" true
        (Astring.String.is_infix ~affix:expected_root prompt);
      check bool "prompt does not resolve a second workspace generation" false
        (Astring.String.is_infix ~affix:divergent_root prompt))

let test_resolved_location_omits_null_repo_fields () =
  let base = temp_dir "shell_docker_cwd_repo_fields_" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base)
    (fun () ->
      let config = Workspace.default_config base in
      let meta = make_docker_meta ~name:"repo-fields-pin" in
      let host_root = Keeper_sandbox.host_root_abs_of_meta ~config meta in
      let visible_root = Keeper_sandbox.container_root meta.name in
      let fields_of cwd =
        match
          Keeper_sandbox_repo_path.execution_location_json
            ~remote_workspace_root:None ~config ~meta ~args:(`Assoc []) ~cwd
        with
        | `Assoc fields -> fields
        | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
          fail "execution_location must be a JSON object"
      in
      let at_root = fields_of host_root in
      check bool "playground root omits repo_name key" false
        (List.mem_assoc "repo_name" at_root);
      check bool "playground root omits repo_root key" false
        (List.mem_assoc "repo_root" at_root);
      check bool "playground root keeps scope" true
        (List.assoc_opt "scope" at_root = Some (`String "playground_root"));
      let in_repo = fields_of (Filename.concat host_root "repos/masc/lib") in
      check bool "repo subpath includes repo_name" true
        (List.assoc_opt "repo_name" in_repo = Some (`String "masc"));
      check bool "repo subpath includes projected repo_root" true
        (List.assoc_opt "repo_root" in_repo
         = Some (`String (Filename.concat visible_root "repos/masc"))))

let () =
  run "keeper_sandbox_docker_cwd_response"
    [
      ( "translation"
      , [
          test_case
            "an unresolved SSH location has no cwd"
            `Quick test_unresolved_ssh_location_is_unavailable
        ; test_case
            "resolved location omits null repo fields outside repositories"
            `Quick test_resolved_location_omits_null_repo_fields
        ; test_case
            "typed Execute Docker cwd response does not leak host"
            `Quick test_typed_execute_response_cwd_uses_container_path
        ; test_case
            "Keeper prompt keeps caller-owned workspace generation"
            `Quick test_prompt_keeps_caller_owned_workspace_generation
        ] )
    ]
