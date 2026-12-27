open Test_keeper_sandbox_docker_route_fixture

module Workspace = Masc.Workspace
module Keeper_meta_contract = Masc.Keeper_meta_contract
module Keeper_tool_execute_runtime = Masc.Keeper_tool_execute_runtime

module Keeper_sandbox = Masc.Keeper_sandbox

module Keeper_sandbox_factory = Masc.Keeper_sandbox_factory
module Keeper_sandbox_runtime = Masc.Keeper_sandbox_runtime
module Keeper_turn_sandbox_runtime = Masc.Keeper_turn_sandbox_runtime
module Keeper_github_identity = Masc.Keeper_github_identity

let env_file_path_from_docker_line line =
  let rec loop = function
    | "--env-file" :: path :: _ -> Some path
    | _ :: rest -> loop rest
    | [] -> None
  in
  loop (String.split_on_char ' ' line)

let mount_source_for_destination line destination =
  let suffix = ":" ^ destination ^ ":ro" in
  let rec loop = function
    | "-v" :: mount :: rest ->
      if String.ends_with ~suffix mount
      then Some (String.sub mount 0 (String.length mount - String.length suffix))
      else loop rest
    | _ :: rest -> loop rest
    | [] -> None
  in
  loop (String.split_on_char ' ' line)

let mount_sources_for_destination log destination =
  String.split_on_char '\n' log
  |> List.filter_map (fun line -> mount_source_for_destination line destination)
;;

(* Every host path a logged docker command mounts with [-v]. *)
let mount_sources log =
  let rec loop acc = function
    | "-v" :: spec :: rest ->
      (match String.index_opt spec ':' with
       | Some i -> loop (String.sub spec 0 i :: acc) rest
       | None -> loop acc rest)
    | _ :: rest -> loop acc rest
    | [] -> acc
  in
  String.split_on_char '\n' log
  |> List.concat_map (fun line -> List.rev (loop [] (String.split_on_char ' ' line)))
;;

(* Compared after links resolve: a temporary base path under /var is
   /private/var once a mount source is normalized. *)
let path_within ~dir path =
  let real p = try Unix.realpath p with Unix.Unix_error _ -> p in
  let dir = real dir and path = real path in
  String.equal path dir || String.starts_with ~prefix:(dir ^ "/") path

(* A sandboxed spawn is the Execute argv handed to a spawner instead of run,
   so what has to hold is that the argv is the container's: an [exec] against
   the running container, as the keeper's uid, with the container cwd. If this
   drifts from what [run_exec_observed] uses, a spawn and an Execute
   for the same command stop landing in the same place.

   This pins the construction. It does not run it -- see the PR note on what
   is left unproven. *)
let test_exec_argv_is_the_container_argv () =
  with_fake_docker fake_docker_echo_script @@ fun () ->
  setup ~sandbox:Keeper_types_profile_sandbox.Docker
  @@ fun ~config ~meta ~playground ->
  Masc_test_deps.write_sandbox_image_catalog
    ~base_path:config.Workspace.base_path
    [ "base", "alpine:test" ];
  let meta = { meta with Keeper_meta_contract.sandbox_image = Some "base" } in
  let log_path = Filename.concat config.Workspace.base_path "docker.log" in
  with_env "MASC_KEEPER_TEST_DOCKER_LOG" log_path @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_SECCOMP_PROFILE" "" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_ROOTLESS" "false" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_USERNS" "false" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_CLEANUP_ENABLED" "false" @@ fun () ->
  with_turn_sandbox_factory ~config ~meta
  @@ fun factory ->
  match Keeper_sandbox_factory.resolve_opt (Some factory) ~cwd:playground with
  | Keeper_sandbox_factory.No_factory | Keeper_sandbox_factory.Remote_ssh_profile ->
    Alcotest.fail "a docker keeper must resolve to a runtime"
  | Keeper_sandbox_factory.Runtime { runtime; _ } ->
    (match
       Keeper_turn_sandbox_runtime.exec_argv
         ~validate_cached_container:false
         runtime
         ~cwd:playground
         ~command_argv:[ "printf"; "hello" ]
     with
     | Error detail -> Alcotest.failf "exec_argv must build an argv: %s" detail
     | Ok argv ->
       let joined = String.concat " " argv in
       Alcotest.(check bool)
         (Printf.sprintf "it is a container exec: %s" joined)
         true
         (List.exists (String.equal "exec") argv);
       Alcotest.(check bool)
         "it runs as the keeper uid"
         true
         (List.exists (String.equal "--user") argv);
       Alcotest.(check bool)
         "it names the keeper container"
         true
         (List.exists
            (fun a -> String_util.contains_substring a "masc-keeper-")
            argv);
       Alcotest.(check bool)
         "the command is the tail"
         true
         (match List.rev argv with
          | "hello" :: "printf" :: _ -> true
          | _ -> false))
;;

(* A cwd outside the playground has no container spelling. The runtime
   answers with an error before any container starts; it does not run the
   command somewhere the caller did not name. *)
let test_exec_argv_refuses_a_cwd_outside_the_playground () =
  setup ~sandbox:Keeper_types_profile_sandbox.Docker
  @@ fun ~config ~meta ~playground:_ ->
  let runtime =
    Keeper_turn_sandbox_runtime.create ~config ~meta ~image:(Ok "alpine:test") ()
  in
  (match
     Keeper_turn_sandbox_runtime.exec_argv
       ~validate_cached_container:false
       runtime
       ~cwd:config.Workspace.base_path
       ~command_argv:[ "true" ]
   with
   | Error _ -> ()
   | Ok argv ->
     Alcotest.failf
       "a cwd outside the playground got a container argv: %s"
       (String.concat " " argv));
  match Keeper_turn_sandbox_runtime.For_testing.get_state runtime with
  | Keeper_turn_sandbox_runtime.Not_started -> ()
  | Keeper_turn_sandbox_runtime.Running { container_name } ->
    Alcotest.failf "container %s started for a cwd it cannot enter" container_name
;;

let test_turn_runtime_projects_keeper_secret_dir () =
  with_fake_docker fake_docker_echo_script @@ fun () ->
  setup ~sandbox:Keeper_types_profile_sandbox.Docker
  @@ fun ~config ~meta ~playground ->
  Masc_test_deps.write_sandbox_image_catalog
    ~base_path:config.Workspace.base_path
    [ "base", "alpine:test" ];
  let meta = { meta with Keeper_meta_contract.sandbox_image = Some "base" } in
  let secret_root =
    Filename.concat
      (Filename.concat (Filename.concat config.Workspace.base_path Common.masc_dirname) "secrets")
      (Workspace_utils.safe_filename meta.name)
  in
  let token_path = Filename.concat (Filename.concat secret_root "env") "GH_TOKEN" in
  let ssh_path =
    Filename.concat
      (Filename.concat secret_root "files")
      "home/keeper/.ssh/id_ed25519"
  in
  ensure_dir (Filename.dirname token_path);
  ensure_dir (Filename.dirname ssh_path);
  write_file token_path "projected-token\n";
  write_file ssh_path "PRIVATE KEY";
  let github_config_dir =
    match
      Keeper_github_identity.ensure_config_dir
        ~config
        ~keeper_name:meta.name
    with
    | Ok path -> path
    | Error message -> Alcotest.fail message
  in
  (* A configured identity is what makes the persistent container mount the
    stable directory; an unconfigured keeper mounts nothing. *)
  let hosts_path = Filename.concat github_config_dir "hosts.yml" in
  write_file hosts_path "github.com:\n  user: keeper-user\n  oauth_token: stable-token\n";
  Unix.chmod hosts_path 0o600;
  (* RFC a-secret-goes-only-where-its-reader-is §3: the install store holds
     the server's own values, so no mount of the container reaches it. *)
  let install_record =
    Masc.Install_secret_store.record_path
      ~base_path:config.Workspace.base_path
      Masc.Install_secret_store.Hive_usage
  in
  ensure_dir (Filename.dirname install_record);
  write_file install_record "install-store-usage-token\n";
  let log_path = Filename.concat config.Workspace.base_path "docker.log" in
  with_env "MASC_KEEPER_TEST_DOCKER_LOG" log_path @@ fun () ->
  let github_snapshot_path = ref None in
  with_turn_sandbox_factory ~config ~meta (fun factory ->
  let raw =
    Keeper_tool_execute_runtime.handle_tool_execute ~result_projection:Tool_output.default_model_projection
      ~shell_ir_rewrite:Masc.Keeper_shell_tool_command.refuse_reserved_command
      ~turn_sandbox_factory:(Some factory)
      ~config
      ~meta
      ~args:(tool_execute_typed_exec_args ~cwd:playground "echo" ~argv:[ "hello" ])
      ()
  in
  Alcotest.(check (option bool)) "bash via fake docker is ok" (Some true)
    (parse_bool_field raw "ok");
  let log = read_file log_path in
  Alcotest.(check bool) "projected raw token not in docker argv" false
    (String_util.contains_substring log "projected-token");
  let install_place = Masc.Install_secret_store.place ~base_path:config.Workspace.base_path in
  let sources = mount_sources log in
  Alcotest.(check bool) "the container mounts host paths" true (sources <> []);
  List.iter
    (fun source ->
       Alcotest.(check bool) (source ^ " and the install store are apart") false
         (path_within ~dir:source install_place || path_within ~dir:install_place source))
    sources;
  Alcotest.(check bool) "install store value not in docker argv" false
    (String_util.contains_substring log "install-store-usage-token");
  Alcotest.(check bool) "turn container uses env-file" true
    (String_util.contains_substring log "--env-file ");
  Alcotest.(check bool) "turn container mounts file read-only" true
    (String_util.contains_substring log
       (ssh_path ^ ":/home/keeper/.ssh/id_ed25519:ro"));
  let container_root = Keeper_sandbox.container_root meta.name in
  let container_masc_dir =
    Keeper_sandbox_runtime.container_masc_config_dir ~container_root
    |> Filename.dirname
  in
  let github_container_dir =
    Keeper_github_identity.container_config_dir
      ~container_masc_dir
      ~keeper_name:meta.name
  in
  (* The container is keeper-lifetime: it mounts the stable GitHub config
     directory itself, read-only, so a host login reaches a running
     container through the bind mount and no per-turn snapshot directory
     exists. *)
  (match mount_source_for_destination log github_container_dir with
   | None -> Alcotest.fail "missing stable Keeper GitHub config mount"
   | Some mount_source ->
     Alcotest.(check bool) "turn container mounts the stable identity dir" true
       (String.equal mount_source github_config_dir);
     github_snapshot_path := Some mount_source);
  (match env_file_path_from_docker_line log with
   | None -> Alcotest.fail "missing --env-file path in docker log"
   | Some env_file ->
     Alcotest.(check bool) "env-file cleaned after container start" false
       (Sys.file_exists env_file)));
  match !github_snapshot_path with
  | None -> Alcotest.fail "stable GitHub config mount was not recorded"
  | Some github_config_dir ->
    Alcotest.(check bool) "stable identity dir survives turn cleanup" true
      (Sys.file_exists github_config_dir)

let test_turn_runtime_redacts_the_stable_identity_mount () =
  with_fake_docker fake_docker_echo_script @@ fun () ->
  setup ~sandbox:Keeper_types_profile_sandbox.Docker
  @@ fun ~config ~meta ~playground ->
  Masc_test_deps.write_sandbox_image_catalog
    ~base_path:config.Workspace.base_path
    [ "base", "alpine:test" ];
  let meta = { meta with Keeper_meta_contract.sandbox_image = Some "base" } in
  let snapshot_token = "snapshot-token-before-central-rotation" in
  let rotated_token = "central-token-after-container-start" in
  let relogin_token = "central-token-after-relogin" in
  let github_config_dir =
    match
      Keeper_github_identity.ensure_config_dir
        ~config
        ~keeper_name:meta.name
    with
    | Ok path -> path
    | Error message -> Alcotest.fail message
  in
  let hosts_path = Filename.concat github_config_dir "hosts.yml" in
  let log_path = Filename.concat config.Workspace.base_path "docker.log" in
  write_file
    hosts_path
    ("github.com:\n  user: keeper-user\n  oauth_token: " ^ snapshot_token ^ "\n");
  Unix.chmod hosts_path 0o600;
  with_env "MASC_STREAM_EXECUTE_OUTPUT" "false" @@ fun () ->
  with_env "MASC_KEEPER_TEST_DOCKER_LOG" log_path @@ fun () ->
  let snapshots = ref [] in
  with_turn_sandbox_factory ~config ~meta (fun factory ->
  let execute value =
    Keeper_tool_execute_runtime.handle_tool_execute ~result_projection:Tool_output.default_model_projection
      ~shell_ir_rewrite:Masc.Keeper_shell_tool_command.refuse_reserved_command
      ~turn_sandbox_factory:(Some factory)
      ~config
      ~meta
      ~args:(tool_execute_typed_exec_args ~cwd:playground "echo" ~argv:[ value ])
      ()
  in
  (* Redaction tracks the live identity file: the token hosts.yml currently
     holds never reaches a response, and rotation reaches the running
     container through the mount with no per-turn snapshot to retire.
     Superseded tokens are no longer redacted -- that defense came from
     retired snapshot directories, and a persistent container has none. *)
  ignore (execute "hello");
  write_file
    hosts_path
    ("github.com:\n  user: keeper-user\n  oauth_token: " ^ rotated_token ^ "\n");
  Unix.chmod hosts_path 0o600;
  let rotated_raw = execute rotated_token in
  Alcotest.(check bool) "current token never reaches response" false
    (String_util.contains_substring rotated_raw rotated_token);
  if not (String_util.contains_substring rotated_raw "[REDACTED]")
  then Alcotest.failf "current token was not redacted: %s" rotated_raw;
  write_file hosts_path "{}\n";
  Unix.chmod hosts_path 0o600;
  write_file
    hosts_path
    ("github.com:\n  user: keeper-user\n  oauth_token: " ^ relogin_token ^ "\n");
  Unix.chmod hosts_path 0o600;
  let relogin_raw = execute relogin_token in
  Alcotest.(check bool) "re-login token never reaches response" false
    (String_util.contains_substring relogin_raw relogin_token);
  if not (String_util.contains_substring relogin_raw "[REDACTED]")
  then Alcotest.failf "re-login token was not redacted: %s" relogin_raw;
  (* The account in use has no token in the file, so the Keeper is not logged
     in here any more. The container still shows the file, and in it the token
     of the other account. *)
  let other_token = "central-token-of-the-other-account" in
  write_file
    hosts_path
    ("github.com:\n    users:\n        other-user:\n            oauth_token: "
     ^ other_token
     ^ "\n        keeper-user:\n    user: keeper-user\n");
  Unix.chmod hosts_path 0o600;
  let other_raw = execute other_token in
  Alcotest.(check bool) "the other account's token never reaches response" false
    (String_util.contains_substring other_raw other_token);
  if not (String_util.contains_substring other_raw "[REDACTED]")
  then Alcotest.failf "the other account's token was not redacted: %s" other_raw;
  let container_root = Keeper_sandbox.container_root meta.name in
  let container_masc_dir =
    Keeper_sandbox_runtime.container_masc_config_dir ~container_root
    |> Filename.dirname
  in
  let github_container_dir =
    Keeper_github_identity.container_config_dir
      ~container_masc_dir
      ~keeper_name:meta.name
  in
  (* One keeper-lifetime mount: rotation, logout, and re-login all happen on
     the host side of the stable directory and reach the running container
     through the bind mount. There is nothing per-turn to create or clean. *)
  snapshots :=
    mount_sources_for_destination (read_file log_path) github_container_dir
    |> List.sort_uniq String.compare;
  Alcotest.(check int) "one stable mount across the whole rotation" 1
    (List.length !snapshots);
  (match !snapshots with
   | [ stable ] ->
     Alcotest.(check bool) "the stable config dir is the mount" true
       (String.equal stable github_config_dir);
     Alcotest.(check bool) "stable identity dir survives turn cleanup" true
       (Sys.file_exists stable)
   | _ -> Alcotest.fail "expected exactly the stable identity mount"))

(* The server's own files for a container do not pass through the tree that
   the container writes: a link left there would choose where the server writes
   them, and what Docker mounts in their place. *)
let test_container_files_of_the_server_stay_out_of_the_tree () =
  with_fake_docker fake_docker_echo_script @@ fun () ->
  setup ~sandbox:Keeper_types_profile_sandbox.Docker
  @@ fun ~config ~meta ~playground ->
  let elsewhere = Filename.concat config.Workspace.base_path "elsewhere" in
  ensure_dir elsewhere;
  Unix.symlink elsewhere (Filename.concat playground ".docker-identity");
  let log_path = Filename.concat config.Workspace.base_path "docker.log" in
  with_env "MASC_KEEPER_TEST_DOCKER_LOG" log_path @@ fun () ->
  let runtime =
    Keeper_turn_sandbox_runtime.create ~config ~meta ~image:(Ok "fixture:identity") ()
  in
  (match
     Keeper_turn_sandbox_runtime.exec_argv ~validate_cached_container:true runtime
       ~cwd:playground ~command_argv:[ "printf"; "probe" ]
   with
   | Ok _ -> ()
   | Error detail -> Alcotest.fail detail);
  let log = read_file log_path in
  Alcotest.(check (array string)) "nothing is written where a link in the tree leads" [||]
    (Sys.readdir elsewhere);
  List.iter
    (fun destination ->
       match mount_sources_for_destination log destination with
       | [ source ] ->
         Alcotest.(check bool) (destination ^ " is not mounted from the tree") false
           (path_within ~dir:playground source);
         Alcotest.(check bool) (destination ^ " names the Keeper's user") true
           (String_util.contains_substring (read_file source) "\nkeeper:x:")
       | sources ->
         Alcotest.failf "%s has %d mounts" destination (List.length sources))
    [ "/etc/passwd"; "/etc/group" ]
;;

let test_docker_identity_mounts_reuse_existing_files () =
  setup ~sandbox:Keeper_types_profile_sandbox.Docker
  @@ fun ~config ~meta:_ ~playground:_ ->
  let base_path = config.Workspace.base_path in
  let uid = Unix.getuid () and gid = Unix.getgid () in
  let mount ~base_path =
    Keeper_sandbox_runtime.docker_user_identity_mount_args ~base_path ~uid ~gid
  in
  let mounts () =
    match mount ~base_path with
    | Ok args -> args
    | Error detail -> Alcotest.fail detail
  in
  let dir = Keeper_sandbox_runtime.docker_user_identity_dir ~base_path ~uid ~gid in
  let inodes () =
    List.map
      (fun name -> (Unix.stat (Filename.concat dir name)).Unix.st_ino)
      [ "passwd"; "group" ]
  in
  let first = mounts () in
  let before = inodes () in
  Alcotest.(check (list string)) "same mount sources" first (mounts ());
  Alcotest.(check (list int)) "neither mounted file was replaced" before (inodes ());
  Alcotest.(check bool) "a regular file cannot host the identity folder" true
    (Result.is_error (mount ~base_path:(Filename.concat dir "group")))
;;

let suites =
  [ ( "secrets and snapshots mounted"
    , [ Alcotest.test_case
            "turn runtime projects keeper secret directory"
            `Quick test_turn_runtime_projects_keeper_secret_dir
      ; Alcotest.test_case
            "turn runtime redacts its mounted GitHub snapshot"
            `Quick test_turn_runtime_redacts_the_stable_identity_mount
      ; Alcotest.test_case
            "the server's files for a container stay out of the tree"
            `Quick test_container_files_of_the_server_stay_out_of_the_tree
      ; Alcotest.test_case
            "a second Docker user mount leaves both files in place"
            `Quick test_docker_identity_mounts_reuse_existing_files
      ] )
  ; ( "exec argv"
    , [ Alcotest.test_case
            "exec_argv is the container argv"
            `Quick
            test_exec_argv_is_the_container_argv
      ; Alcotest.test_case
            "exec_argv refuses a cwd outside the playground"
            `Quick
            test_exec_argv_refuses_a_cwd_outside_the_playground
      ] )
  ]
