open Masc
open Test_server_runtime_bootstrap_fixture

module Types = Masc_domain

let local_runtime_toml = "# local runtime seed\n"

(* [create_server_state] binds the process-wide Board backend to its workspace
   ([Board_dispatch.init_jsonl]), and the binding refuses a different workspace
   while one is bound. Each server-state test runs in its own temporary
   workspace, so it starts with no Board bound and leaves none behind. *)
let with_server_state_dir prefix f =
  with_temp_dir prefix (fun dir ->
      let unbind () =
        Board.reset_global_for_test ();
        Board_dispatch.reset_for_test ()
      in
      unbind ();
      Fun.protect ~finally:unbind (fun () -> f dir))

let make_config_root root =
  let config = Filename.concat root "config" in
  mkdir_p (Filename.concat config "prompts");
  mkdir_p (Filename.concat config "keepers");
  write_file (Filename.concat root "agent-core-models.toml") "legacy full catalog must be ignored";
  write_file (Filename.concat config "runtime.toml") repo_runtime_toml;
  write_file (Filename.concat config "prompts/keeper.md") "prompt";
  write_example_keeper config;
  config

let test_config_load_failure_diagnostic_attributes_to_config () =
  let output =
    Server_runtime_bootstrap.config_load_failure_diagnostic
      ~detail:
        "/ws/.masc/config/runtime.toml: model entry \"m\" contains unknown \
         field(s): supports_extended_thinking"
  in
  Alcotest.(check bool)
    "names the configuration class, not a connection problem"
    true
    (String_util.contains_substring output "not a model connection problem");
  Alcotest.(check bool)
    "carries the config file path verbatim"
    true
    (String_util.contains_substring output "runtime.toml");
  Alcotest.(check bool)
    "names the next action"
    true
    (String_util.contains_substring output "masc runtime-verify <RUNTIME_ID>");
  Alcotest.(check bool)
    "never claims a model connection failure"
    false
    (String_util.contains_substring output "Model connection failed")

let test_bootstrap_base_path_config_root_copies_shared_seed_but_not_keepers () =
  with_temp_dir "startup-config-bootstrap" (fun dir ->
      let repo = Filename.concat dir "repo" in
      mkdir_p repo;
      ignore (make_config_root repo);
      let base_path = Filename.concat dir "base" in
      mkdir_p base_path;
      with_cwd repo @@ fun () ->
      (match Server_bootstrap_maintenance.with_initial_configuration ~base_path ~fresh_root:Server_bootstrap_maintenance.Seeded
         (fun ~runtime_config_path:_ ->
           Server_runtime_bootstrap.bootstrap_base_path_config_root ~base_path) with
       | Ok () -> () | Error detail -> Alcotest.fail detail);
      let config_root = Filename.concat base_path ".masc/config" in
      Alcotest.(check bool) "config root created" true (Sys.is_directory config_root);
      Alcotest.(check string) "runtime copied" repo_runtime_toml
        (read_file (Filename.concat config_root "runtime.toml"));
      Alcotest.(check bool)
        "legacy full model catalog not copied"
        false
        (Sys.file_exists (Filename.concat config_root "agent-core-models.toml"));
      Alcotest.(check bool) "prompt copied" true
        (Sys.file_exists
           (Filename.concat config_root "prompts/keeper.md"));
      Alcotest.(check bool) "keepers dir created" true
        (Sys.file_exists (Filename.concat config_root "keepers"));
      Alcotest.(check bool) "repo keeper TOML not copied" false
        (Sys.file_exists (Filename.concat config_root "keepers/example.toml")))

let test_created_root_populated_before_lock_is_not_fresh_seeded () =
  with_temp_dir "startup-populated-created-root" (fun dir ->
    let repo = Filename.concat dir "repo" in
    mkdir_p repo;
    let seed = make_config_root repo in
    (* Only the whole fresh seed copies this; a refill adds prompts and
       runtime.toml alone. *)
    write_file (Filename.concat seed "fresh-seed-only.toml") "[fresh]";
    let base_path = Filename.concat dir "base" in
    let config_root = Filename.concat base_path ".masc/config" in
    mkdir_p (Filename.dirname config_root);
    Unix.mkdir config_root 0o755;
    let runtime_path = Filename.concat config_root "runtime.toml" in
    (* Startup created the directory, but another writer populated it before
       startup acquired the configuration lock. The old created flag alone
       must not turn this into a full fresh install. *)
    write_file runtime_path "# operator configuration";
    with_cwd repo @@ fun () ->
    (match Runtime_config_file.with_config_lock ~runtime_config_path:runtime_path (fun () ->
       Server_runtime_config_root_bootstrap.bootstrap_initial_config_root ~base_path ~created:true;
       Ok ()) with
     | Ok () -> () | Error detail -> Alcotest.fail detail);
    Alcotest.(check string) "competing writer bytes survive" "# operator configuration" (read_file runtime_path);
    Alcotest.(check bool) "populated root does not receive the fresh seed" false
      (Sys.file_exists (Filename.concat config_root "fresh-seed-only.toml")))

(* Neither kind of fresh root declares a Keeper: the first one is made on the
   Patchbay. A definition under any name fails the case. *)
let test_fresh_config_root_is_filled_as_asked () =
  with_temp_dir "startup-fresh-root-as-asked" (fun dir ->
    let repo = Filename.concat dir "repo" in
    mkdir_p repo;
    ignore (make_config_root repo : string);
    with_cwd repo @@ fun () ->
    let definitions_after fresh_root name =
      let base_path = Filename.concat dir name in
      mkdir_p base_path;
      (match Server_bootstrap_maintenance.with_initial_configuration ~base_path ~fresh_root
         (fun ~runtime_config_path:_ -> ()) with
       | Ok () -> () | Error detail -> Alcotest.fail detail);
      let config_root = Filename.concat base_path ".masc/config" in
      Alcotest.(check bool) (name ^ ": the Keeper definitions directory is made") true
        (Sys.file_exists (Filename.concat config_root "keepers"));
      Alcotest.(check bool) (name ^ ": the prompt of the seed is there") true
        (Sys.file_exists (Filename.concat config_root "prompts/keeper.md"));
      List.sort String.compare
        (Array.to_list (Sys.readdir (Filename.concat config_root "keepers")))
    in
    Alcotest.(check (list string)) "a seeded root receives no Keeper definition" []
      (definitions_after Server_bootstrap_maintenance.Seeded "seeded");
    Alcotest.(check (list string)) "a refilled root receives no Keeper definition" []
      (definitions_after Server_bootstrap_maintenance.Refilled "refilled"))

let test_bootstrap_base_path_config_root_backfills_missing_prompts () =
  with_temp_dir "startup-config-preserve" (fun dir ->
      let repo = Filename.concat dir "repo" in
      mkdir_p repo;
      ignore (make_config_root repo);
      let base_path = Filename.concat dir "base" in
      let config_root = Filename.concat base_path ".masc/config" in
      mkdir_p config_root;
      write_file (Filename.concat config_root "runtime.toml") local_runtime_toml;
      with_cwd repo @@ fun () ->
      Server_runtime_bootstrap.bootstrap_base_path_config_root ~base_path;
      Alcotest.(check string) "existing runtime preserved" local_runtime_toml
        (read_file (Filename.concat config_root "runtime.toml"));
      Alcotest.(check bool) "keepers dir scaffolded" true
        (Sys.is_directory (Filename.concat config_root "keepers"));
      Alcotest.(check bool) "prompts dir scaffolded" true
        (Sys.is_directory (Filename.concat config_root "prompts"));
      Alcotest.(check bool) "versioned keeper not resurrected" false
        (Sys.file_exists (Filename.concat config_root "keepers/example.toml"));
      Alcotest.(check bool) "versioned prompt backfilled" true
        (Sys.file_exists
           (Filename.concat config_root "prompts/keeper.md"));
      Alcotest.(check string) "backfilled prompt content" "prompt"
        (read_file (Filename.concat config_root "prompts/keeper.md"));
      Alcotest.(check bool)
        "legacy full model catalog not backfilled"
        false
        (Sys.file_exists (Filename.concat config_root "agent-core-models.toml"));
      ())

let test_startup_config_resolution_defaults_to_bootstrapped_root () =
  with_temp_dir "startup-config-activate" (fun dir ->
      let base_path = Filename.concat dir "base" in
      let config_root = Filename.concat base_path ".masc/config" in
      mkdir_p (Filename.concat config_root "prompts");
      mkdir_p (Filename.concat config_root "keepers");
      write_file (Filename.concat config_root "runtime.toml") "";
      let resolution =
        Server_runtime_bootstrap.startup_config_resolution ~base_path
      in
      let expected = config_root in
      Alcotest.(check string) "returns base-path config root" expected
        resolution.Config_dir_resolver.config_root.path)

let test_bootstrap_base_path_config_root_collapses_masc_input () =
  with_temp_dir "startup-config-collapse" (fun dir ->
      let repo = Filename.concat dir "repo" in
      mkdir_p repo;
      ignore (make_config_root repo);
      let base_path = Filename.concat dir "base" in
      mkdir_p (Filename.concat base_path Common.masc_dirname);
      with_cwd repo @@ fun () ->
      Server_runtime_bootstrap.bootstrap_base_path_config_root
        ~base_path:(Filename.concat base_path Common.masc_dirname);
      Alcotest.(check bool) "config root created under parent .masc" true
        (Sys.file_exists (Filename.concat base_path ".masc/config/runtime.toml"));
      Alcotest.(check bool) "nested .masc/.masc config not created" false
        (Sys.file_exists
           (Filename.concat base_path ".masc/.masc/config/runtime.toml")))

let test_config_bootstrap_mode_parses_env () =
  let check expected value =
    with_env "MASC_CONFIG_BOOTSTRAP" value @@ fun () ->
    Alcotest.(check string) (Printf.sprintf "mode for %s" (Option.value ~default:"<unset>" value))
      expected
      (match Server_runtime_config_root_bootstrap.config_bootstrap_mode () with
       | `Auto -> "auto" | `Empty -> "empty" | `Skip -> "skip")
  in
  check "auto" None;
  check "auto" (Some "");
  check "auto" (Some "auto");
  check "auto" (Some "AUTO");
  check "empty" (Some "empty");
  check "empty" (Some "EMPTY");
  check "skip" (Some "skip");
  check "skip" (Some "SKIP");
  (* A misspelled mode seeds nothing. *)
  check "skip" (Some "emptyy")

let test_bootstrap_empty_mode_creates_scaffold_without_files () =
  with_temp_dir "startup-empty-mode" (fun dir ->
      let repo = Filename.concat dir "repo" in
      mkdir_p repo;
      ignore (make_config_root repo);
      let base_path = Filename.concat dir "base" in
      mkdir_p base_path;
      with_env "MASC_CONFIG_BOOTSTRAP" (Some "empty") @@ fun () ->
      with_cwd repo @@ fun () ->
      Server_runtime_bootstrap.bootstrap_base_path_config_root ~base_path;
      let config_root = Filename.concat base_path ".masc/config" in
      Alcotest.(check bool) "config root created" true (Sys.is_directory config_root);
      Alcotest.(check bool) "keepers dir scaffolded" true
        (Sys.is_directory (Filename.concat config_root "keepers"));
      Alcotest.(check bool) "prompts dir scaffolded" true
        (Sys.is_directory (Filename.concat config_root "prompts"));
      Alcotest.(check bool) "runtime not copied" false
        (Sys.file_exists (Filename.concat config_root "runtime.toml"));
      Alcotest.(check bool) "keeper not copied" false
        (Sys.file_exists (Filename.concat config_root "keepers/example.toml")))

let test_bootstrap_skip_mode_creates_nothing () =
  with_temp_dir "startup-skip-mode" (fun dir ->
      let repo = Filename.concat dir "repo" in
      mkdir_p repo;
      ignore (make_config_root repo);
      let base_path = Filename.concat dir "base" in
      mkdir_p base_path;
      with_env "MASC_CONFIG_BOOTSTRAP" (Some "skip") @@ fun () ->
      with_cwd repo @@ fun () ->
      Server_runtime_bootstrap.bootstrap_base_path_config_root ~base_path;
      let config_root = Filename.concat base_path ".masc/config" in
      Alcotest.(check bool) "config root not created" false
        (Sys.file_exists config_root))

let test_constructor_is_pure () =
  with_temp_dir "startup-pure" (fun dir ->
      let agents_dir = Workspace.agents_dir (Workspace.default_config dir) in
      Fs_compat.mkdir_p agents_dir;
      write_file (Filename.concat agents_dir "alice.json") "{}";
      let state = Mcp_server.For_testing.create_state ~base_path:dir in
      Alcotest.(check int) "constructor does not restore persisted sessions" 0
        (List.length (Session.connected_agents state.Mcp_server.session_registry)))

let test_restore_persisted_sessions_uses_flat_agents_dir () =
  with_temp_dir "startup-scope" (fun dir ->
      let state = Mcp_server.For_testing.create_state ~base_path:dir in
      let agents = Workspace.agents_dir (Mcp_server.workspace_config state) in
      Fs_compat.mkdir_p agents;
      write_file (Filename.concat agents "test-agent.json") "{}";
      Server_runtime_bootstrap.restore_persisted_sessions state;
      let restored =
        Session.connected_agents state.Mcp_server.session_registry |> List.sort String.compare
      in
      Alcotest.(check (list string))
        "restore uses flat agents dir"
        [ "test-agent" ] restored)

let test_keeper_paths_use_masc_root () =
  with_temp_dir "startup-masc-root" (fun dir ->
      let config = Workspace.default_config dir in
      let keeper_dir = Keeper_fs.keeper_dir config in
      Alcotest.(check bool) "keeper dir under <base>/.masc" true
        (String.starts_with ~prefix:(Filename.concat dir Common.masc_dirname) keeper_dir))

let test_keeper_tool_call_log_uses_masc_root () =
  with_temp_dir "startup-tool-call-root" (fun dir ->
      Keeper_tool_call_log.reset_for_testing ();
      Fun.protect
        ~finally:Keeper_tool_call_log.reset_for_testing
        (fun () ->
          Keeper_tool_call_log.init ~base_path:dir ();
          Keeper_tool_call_log.log_call
            ~keeper_name:"oracle" ~tool_name:"keeper_tasks_list"
            ~input:(`Assoc []) ~output_text:"ok"
            ~wire_outcome:Tool_result.Ok ~duration_ms:1.0 ();
          let expected_dir =
            Filename.concat (Filename.concat dir Common.masc_dirname) "tool_calls"
          in
          Alcotest.(check bool) "tool_calls dir under <base>/.masc" true
            (Sys.file_exists expected_dir && Sys.is_directory expected_dir);
          Alcotest.(check int) "tool_call row readable"
            1
            (match Keeper_tool_call_log.read_recent ~n:10 () with
             | Ok rows -> List.length rows
             | Error (Keeper_tool_call_log.Index_unavailable detail) ->
               Alcotest.fail detail)))

let test_workspace_init_bootstraps_keeper_runtime_dirs () =
  with_temp_dir "startup-keeper-dirs" (fun dir ->
      let config = Workspace.default_config dir in
      ignore (Workspace.init config ~agent_name:None);
      let root_dir = Workspace.masc_dir config in
      let keeper_dir = Filename.concat root_dir "keepers" in
      let traces_dir = Filename.concat root_dir "traces" in
      Alcotest.(check bool) "keeper dir exists" true
        (Sys.file_exists keeper_dir && Sys.is_directory keeper_dir);
      Alcotest.(check bool) "traces dir exists" true
        (Sys.file_exists traces_dir && Sys.is_directory traces_dir))

let test_manual_keeper_failure_health ~paused ~failing ~reason
    ~expected_config_count ~expected_blocker () =
  with_temp_dir "manual-keeper-health" (fun dir ->
    let config = Workspace.default_config dir in
    let meta =
      { (make_keeper_meta ~name:"manual-health" ~paused ()) with
        activation_mode = Keeper_activation_mode.Manual }
    in
    with_running_keeper_metas ~owner_inventory:false config [ meta ] (fun () ->
      Keeper_registry.set_failure_reason ~base_path:dir meta.name (Some reason);
      if failing then mark_keeper_failing config meta;
      let snapshot = Server_routes_http_runtime_fleet_scan.keeper_phase_snapshot ~base_path:dir () in
      let executable_names = if paused then [] else [ meta.name ] in
      let json = Server_routes_http_runtime_fleet_scan.keeper_fleet_safety_health_json ~meta_reading:None
          ~base_path:dir ~bootable_names:[ meta.name ]
          ~autoboot_scan:{ autoboot_names = []; read_errors = [] }
          ~phase_snapshot:snapshot ~phase_counts:snapshot.counts
          ~execution_snapshot:{ owners = []; executable_names }
          ~paused_keepers_json:(`Assoc [ "count", `Int (if paused then 1 else 0) ]) () in
      (* Reuse this actual synthetic producer JSON in the browser regression. *)
      Printf.printf "MANUAL_CONFIG_FLEET %s\n%!" (Yojson.Safe.to_string json);
      let open Yojson.Safe.Util in
      let count key = json |> member key |> to_int in
      Alcotest.(check int) "manual Keeper is not an autoboot target" 0
        (count "autoboot_enabled_keeper_count");
      Alcotest.(check int) "target-scoped configuration count remains zero" 0
        (count "configuration_blocked_keeper_count");
      Alcotest.(check bool) "empty target set is not wholly configuration blocked" false
        (json |> member "all_target_keepers_configuration_blocked" |> to_bool);
      Alcotest.(check int) "unscoped current configuration observation" expected_config_count
        (count "turn_configuration_error_keeper_count");
      Alcotest.(check (list string)) "configuration count retains its name"
        (if expected_config_count = 0 then [] else [ meta.name ])
        (json |> member "turn_configuration_error_keeper_names" |> to_list |> List.map to_string);
      Alcotest.(check int) "execution projection is preserved" (List.length executable_names)
        (count "executable_keeper_fiber_count");
      Alcotest.(check int) "paused inventory remains separate" (if paused then 1 else 0)
        (count "paused_keeper_count");
      Alcotest.(check string) "operator health uses current cause, not target membership"
        (if Option.is_some expected_blocker then "degraded" else "ok")
        (json |> member "status" |> to_string);
      Alcotest.(check bool) "explicit operator action agrees with health"
        (Option.is_some expected_blocker)
        (json |> member "operator_action_required" |> to_bool);
      Alcotest.(check bool) "exact cause is preserved" true
        ((json |> member "blocker") = Json_encode.string_opt expected_blocker)))

let test_startup_state_json_includes_runtime_resolution () =
  Server_startup_state.reset ();
  let path_diagnostics =
    `Assoc
      [
        ("effective_base_path", `String "/tmp/runtime-root");
        ("effective_masc_root", `String "/tmp/runtime-root/.masc");
      ]
  in
  let config_resolution =
    `Assoc
      [
        ( "config_root",
          `Assoc
            [
              ("path", `String "/tmp/runtime-root/.masc/config");
              ("exists", `Bool true);
              ("source", `String "local_masc");
            ] );
      ]
  in
  Server_startup_state.note_runtime_resolution ~path_diagnostics
    ~config_resolution;
  let json = Server_startup_state.to_yojson () in
  let open Yojson.Safe.Util in
  Alcotest.(check string) "startup path diagnostics surfaced"
    "/tmp/runtime-root"
    (json |> member "path_diagnostics" |> member "effective_base_path"
   |> to_string);
  Alcotest.(check string) "startup config resolution surfaced"
    "/tmp/runtime-root/.masc/config"
    (json |> member "config_resolution" |> member "config_root" |> member "path"
   |> to_string)

(* What the kernel is told to do with a quiet connection, as another program
   reads it from the same socket: probe or not, the seconds before the first
   probe, the seconds between two, and how many may go unanswered. *)
let keepalive_of socket =
  let script =
    {|
import socket
peer = socket.socket(fileno=0)
tcp = socket.IPPROTO_TCP
# macOS calls it TCP_KEEPALIVE, a name that Python has only since 3.10.
quiet = getattr(socket, "TCP_KEEPIDLE", 0x10)
print(int(peer.getsockopt(socket.SOL_SOCKET, socket.SO_KEEPALIVE) != 0),
      peer.getsockopt(tcp, quiet),
      peer.getsockopt(tcp, socket.TCP_KEEPINTVL),
      peer.getsockopt(tcp, socket.TCP_KEEPCNT))
|}
  in
  let program = "python3" in
  let answer, stdout = Unix.pipe ~cloexec:true () in
  let pid =
    Eio_unix.Fd.use_exn "keepalive_of" (Option.get (Eio_unix.Resource.fd_opt socket))
      (fun stdin ->
         Unix.create_process program [| program; "-c"; script |] stdin stdout Unix.stderr)
  in
  Unix.close stdout;
  let line = In_channel.input_all (Unix.in_channel_of_descr answer) in
  ignore (Unix.waitpid [] pid : int * Unix.process_status);
  Scanf.sscanf line "%d %d %d %d" (fun probed quiet_s interval_s probes ->
    probed = 1, quiet_s, interval_s, probes)

(* A model that is thinking and one that can no longer be reached are both
   silent. Only a probed connection ends for the second, and it has to end
   before the bound on a silent stream does it for both. *)
let test_runtime_net_probes_a_quiet_connection () =
  with_temp_dir "runtime-net" @@ fun dir ->
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let _clock, _mono_clock, net, _domain_mgr, _proc_mgr, _fs =
    Server_runtime_bootstrap.init_runtime_context env
  in
  let connect address =
    let listener = Eio.Net.listen ~sw ~backlog:1 (Eio.Stdenv.net env) address in
    Eio.Net.connect ~sw net (Eio.Net.listening_addr listener)
  in
  let probed, quiet_s, interval_s, probes =
    keepalive_of (connect (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0)))
  in
  Alcotest.(check bool) "a quiet connection is probed" true probed;
  Alcotest.(check bool) "it ends before the bound on a silent stream" true
    (quiet_s > 0 && interval_s > 0
     && float_of_int (quiet_s + (probes * interval_s))
        < Keeper_runtime_resolved.stream_idle_timeout_sec ());
  (* A Unix socket has no such options and still opens. *)
  Eio.Resource.close (connect (`Unix (Filename.concat dir "peer.sock")))

let test_create_server_state_records_runtime_resolution () =
  with_server_state_dir "startup-create-state" (fun dir ->
      let repo = Filename.concat dir "repo" in
      mkdir_p repo;
      ignore (make_config_root repo);
      with_cwd repo @@ fun () ->
      Eio_main.run @@ fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      let clock, mono_clock, net, _domain_mgr, proc_mgr, fs =
        Server_runtime_bootstrap.init_runtime_context env
      in
      Eio.Switch.run @@ fun sw ->
      Server_startup_state.reset ();
      ignore
        (Server_runtime_bootstrap.create_server_state ~sw ~base_path:dir ~clock
           ~mono_clock ~net ~proc_mgr ~fs ());
      let json = Server_startup_state.to_yojson () in
      let open Yojson.Safe.Util in
      Alcotest.(check string) "create_server_state records config root"
        (Filename.concat dir ".masc/config")
        (json |> member "config_resolution" |> member "config_root" |> member "path"
       |> to_string);
      Alcotest.(check string) "create_server_state records effective masc root"
        (Unix.realpath (Filename.concat dir Common.masc_dirname))
        (json |> member "path_diagnostics" |> member "effective_masc_root"
       |> to_string))

let test_create_server_state_preserves_raw_input_base_path () =
  with_server_state_dir "startup-create-state-raw-input" (fun dir ->
      let repo = Filename.concat dir "repo" in
      let raw_input = Filename.concat dir Common.masc_dirname in
      mkdir_p repo;
      mkdir_p raw_input;
      ignore (make_config_root repo);
      Adopted_workspace.with_adopted None @@ fun () ->
      with_cwd repo @@ fun () ->
      Eio_main.run @@ fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      let clock, mono_clock, net, _domain_mgr, proc_mgr, fs =
        Server_runtime_bootstrap.init_runtime_context env
      in
      Eio.Switch.run @@ fun sw ->
      Server_startup_state.reset ();
      ignore
        (Server_runtime_bootstrap.create_server_state ~sw ~base_path:raw_input
           ~clock ~mono_clock ~net ~proc_mgr ~fs ());
      let json = Server_startup_state.to_yojson () in
      let open Yojson.Safe.Util in
      Alcotest.(check string) "raw input base path preserved in diagnostics"
        raw_input
        (json |> member "path_diagnostics" |> member "input_base_path"
       |> to_string);
      Alcotest.(check (option string)) "health and dashboard read the same spelling"
        (Some raw_input) (Server_startup_state.input_base_path ());
      Alcotest.(check (option string)) "the adopted workspace is the effective root"
        (Some dir) (Adopted_workspace.root ()))

let test_prompt_markdown_dir_ignores_repo_seed_prompts () =
  with_temp_dir "startup-prompts" (fun dir ->
      let config_root = Filename.concat dir "config" in
      let repo_prompts = Filename.concat config_root "prompts" in
      let expected = Filename.concat dir ".masc/config/prompts" in
      Fs_compat.mkdir_p repo_prompts;
      Fs_compat.mkdir_p expected;
      write_file (Filename.concat config_root "runtime.toml") "";
      (* Select this fixture explicitly: installer evidence may have a saved
         workspace, which correctly takes precedence over the current cwd. *)
      Adopted_workspace.with_adopted (Some dir) @@ fun () ->
      with_cwd dir @@ fun () ->
      Config_dir_resolver.reset ();
      let resolved =
        Fun.protect
          ~finally:(fun () -> Config_dir_resolver.reset ())
          (fun () ->
             Prompt_defaults.resolve_prompt_markdown_dir ~base_path:dir)
      in
      Alcotest.(check string) "repo seed prompts are not active config"
        (canonical_path expected) (canonical_path resolved))

(* The twin of the case above, before masc#35146: same body, same fixture,
   different name. Both asserted about whatever workspace the process was
   sitting in, so neither measured the directory it had just built. This one
   now measures what its name promises -- no repo seed at all -- and runs from
   an unrelated cwd, which is the part the old body could not distinguish. *)
let test_prompt_markdown_dir_without_repo_seed_answers_for_the_given_base () =
  with_temp_dir "startup-prompts-no-opt-in" (fun dir ->
      let expected = Filename.concat dir ".masc/config/prompts" in
      Fs_compat.mkdir_p expected;
      with_temp_dir "startup-prompts-elsewhere" (fun elsewhere ->
          (* Select this fixture explicitly: installer evidence may have a saved
             workspace, which correctly takes precedence over the current cwd. *)
          Adopted_workspace.with_adopted (Some dir) @@ fun () ->
          with_cwd elsewhere @@ fun () ->
          Config_dir_resolver.reset ();
          let resolved =
            Fun.protect
              ~finally:(fun () -> Config_dir_resolver.reset ())
              (fun () ->
                 Prompt_defaults.resolve_prompt_markdown_dir ~base_path:dir)
          in
          Alcotest.(check string)
            "the given base path answers, not the cwd"
            (canonical_path expected) (canonical_path resolved)))

(* F-06 / D6-11: the 24h maintenance block runs one archive-first task-only
   GC pass, so the backlog shrinks without an operator running the manual
   masc_gc tool. The pass archives terminal tasks past the retention window
   and must leave recent completions, non-terminal obligations and old
   workspace messages untouched. *)
let test_periodic_task_gc_archives_only_stale_terminal_tasks () =
  with_temp_dir "periodic-task-gc" (fun dir ->
    let config = Workspace.default_config dir in
    ignore (Workspace.init config ~agent_name:None);
    let ancient = "2020-01-01T00:00:00Z" in
    let recent =
      Masc_domain.iso8601_of_unix_seconds (Time_compat.now ())
    in
    let stale_done =
      make_task
        ~id:"task-701"
        ~status:(Types.Done { assignee = "claude"; completed_at = ancient; notes = None })
        ()
    in
    let fresh_done =
      make_task
        ~id:"task-702"
        ~status:(Types.Done { assignee = "claude"; completed_at = recent; notes = None })
        ()
    in
    let stale_open =
      make_task
        ~id:"task-703"
        ~status:(Types.InProgress { assignee = "claude"; started_at = ancient })
        ()
    in
    Workspace.write_backlog config
      { Types.tasks = [ stale_done; fresh_done; stale_open ]
      ; patchbay_task_inputs = Masc_domain.empty_patchbay_task_inputs; task_creation_receipts = []; task_deletion_receipts = []
      ; pending_completion_approvals = []
      ; pending_completion_rejections = []; delivered_completion_rejections = []
      ; last_updated = recent
      ; version = 2
      };
    (* An old message the full [Workspace.gc] would delete: ancient, and its
       content names no open task. The task-only pass must leave it alone. *)
    let messages_dir = Workspace.messages_dir config in
    mkdir_p messages_dir;
    let sentinel = Filename.concat messages_dir "task-gc-sentinel.json" in
    let oc = open_out_bin sentinel in
    output_string oc
      ("{\"timestamp\": \"2020-01-01T00:00:00Z\", \
        \"content\": \"task-gc sentinel\"}");
    close_out oc;
    Server_bootstrap_maintenance.run_periodic_task_gc config ~days:30;
    let backlog_ids =
      List.map (fun (t : Types.task) -> t.id) (Workspace.read_backlog config).tasks
    in
    let archive_ids =
      Yojson.Safe.Util.(
        Workspace_utils_ops.read_json config
          (Workspace_utils_paths_backend.archive_path config)
        |> member "tasks"
        |> to_list
        |> List.map (fun row -> row |> member "id" |> to_string))
    in
    Alcotest.(check bool) "stale done task left the live backlog"
      false (List.mem "task-701" backlog_ids);
    Alcotest.(check bool) "stale done task reached the archive"
      true (List.mem "task-701" archive_ids);
    Alcotest.(check bool) "recent completion stays in the live backlog"
      true (List.mem "task-702" backlog_ids);
    Alcotest.(check bool) "recent completion is not archived"
      false (List.mem "task-702" archive_ids);
    Alcotest.(check bool) "old non-terminal task stays in the live backlog"
      true (List.mem "task-703" backlog_ids);
    Alcotest.(check bool) "old non-terminal task is never archived"
      false (List.mem "task-703" archive_ids);
    Alcotest.(check bool) "old message survives the task-only pass"
      true (Sys.file_exists sentinel))
;;

(* The credential fixture builds loop links ([path] at itself) that only the
   cleanup has to finish once the fixture's own unlink step is gone. Both shapes
   are exercised here: a link at a path and a link at a directory, plus a second
   process-wide loop, and the outside target is checked to survive (#26648). *)
let test_rm_rf_unlinks_symlinks () =
  let fresh_dir prefix =
    let path = Filename.temp_file prefix "" in
    Sys.remove path;
    Unix.mkdir path 0o755;
    path
  in
  let dir = fresh_dir "bootstrap-rm-rf" in
  let kept_dir = fresh_dir "bootstrap-rm-rf-kept" in
  Fun.protect
    ~finally:(fun () ->
      rm_rf dir;
      rm_rf kept_dir)
  @@ fun () ->
  let kept = Filename.concat kept_dir "kept" in
  write_file kept "kept";
  let loop = Filename.concat dir "loop" in
  Unix.symlink loop loop;
  let root = Filename.concat dir "root" in
  Unix.mkdir root 0o755;
  Unix.symlink kept_dir (Filename.concat root "live_link");
  Unix.symlink (Filename.concat dir "gone") (Filename.concat root "dangling");
  rm_rf dir;
  Alcotest.(check bool) "the tree is gone" false (Sys.file_exists dir);
  Alcotest.(check bool) "the link target survived" true (Sys.file_exists kept);
  Alcotest.(check string) "the link target kept its contents" "kept" (read_file kept)

let suites =
  [ ( "temp directory cleanup"
    , [ Alcotest.test_case "rm_rf unlinks loop, live and dangling links" `Quick
            test_rm_rf_unlinks_symlinks
      ] )
  ; ( "periodic task gc"
    , [ Alcotest.test_case "archives only stale terminal tasks" `Quick
            test_periodic_task_gc_archives_only_stale_terminal_tasks
      ] )
  ; ( "manual configuration health",
        let configuration = Keeper_registry.Turn_configuration_error
            { code = "synthetic-config"; field = None; detail = "synthetic configuration error" } in
        [ Alcotest.test_case "active manual configuration failure needs action" `Quick
            (test_manual_keeper_failure_health ~paused:false ~failing:true
               ~reason:configuration ~expected_config_count:1
               ~expected_blocker:(Some "turn_configuration_error"))
        ; Alcotest.test_case "paused configuration failure is excluded" `Quick
            (test_manual_keeper_failure_health ~paused:true ~failing:true
               ~reason:configuration ~expected_config_count:0 ~expected_blocker:None)
        ; Alcotest.test_case "Running previous configuration cause is excluded" `Quick
            (test_manual_keeper_failure_health ~paused:false ~failing:false
               ~reason:configuration ~expected_config_count:0 ~expected_blocker:None)
        ; Alcotest.test_case "ordinary manual retry does not need operator action" `Quick
            (test_manual_keeper_failure_health ~paused:false ~failing:true
               ~reason:(Keeper_registry.Turn_consecutive_failures 1)
               ~expected_config_count:0 ~expected_blocker:None)
        ] )
  ; ( "config root"
    , [ Alcotest.test_case
            "config load failure diagnostic attributes to config"
            `Quick test_config_load_failure_diagnostic_attributes_to_config
      ; Alcotest.test_case
            "bootstrap base-path config copies shared seed only"
            `Quick
            test_bootstrap_base_path_config_root_copies_shared_seed_but_not_keepers
      ; Alcotest.test_case
            "bootstrap base-path config backfills prompts"
            `Quick
            test_bootstrap_base_path_config_root_backfills_missing_prompts
      ; Alcotest.test_case
            "startup config resolution defaults to bootstrapped root"
            `Quick test_startup_config_resolution_defaults_to_bootstrapped_root
      ; Alcotest.test_case
            "bootstrap base-path config collapses .masc input path"
            `Quick test_bootstrap_base_path_config_root_collapses_masc_input
      ; Alcotest.test_case "config_bootstrap_mode parses env var" `Quick
            test_config_bootstrap_mode_parses_env
      ; Alcotest.test_case
            "bootstrap empty mode creates scaffold without files"
            `Quick test_bootstrap_empty_mode_creates_scaffold_without_files
      ; Alcotest.test_case "bootstrap skip mode creates nothing" `Quick
            test_bootstrap_skip_mode_creates_nothing
      ; Alcotest.test_case "constructors stay pure" `Quick
            test_constructor_is_pure
      ; Alcotest.test_case "restore_persisted_sessions uses flat agents dir"
            `Quick test_restore_persisted_sessions_uses_flat_agents_dir
      ; Alcotest.test_case "keeper paths use the masc root" `Quick
            test_keeper_paths_use_masc_root
      ; Alcotest.test_case "keeper tool call log uses the masc root" `Quick
            test_keeper_tool_call_log_uses_masc_root
      ; Alcotest.test_case "workspace init bootstraps keeper runtime dirs" `Quick
            test_workspace_init_bootstraps_keeper_runtime_dirs
      ; Alcotest.test_case "startup json includes runtime resolution" `Quick
            test_startup_state_json_includes_runtime_resolution
      ; Alcotest.test_case "created root populated before lock is not fresh seeded" `Quick
            test_created_root_populated_before_lock_is_not_fresh_seeded
      ; Alcotest.test_case "fresh config root is filled as asked" `Quick
            test_fresh_config_root_is_filled_as_asked
      ; Alcotest.test_case
            "the runtime network probes a quiet connection"
            `Quick test_runtime_net_probes_a_quiet_connection
      ; Alcotest.test_case
            "create_server_state records runtime resolution"
            `Quick test_create_server_state_records_runtime_resolution
      ; Alcotest.test_case
            "create_server_state preserves raw input base path"
            `Quick test_create_server_state_preserves_raw_input_base_path
      ; Alcotest.test_case
            "prompt markdown dir ignores repo seed prompts"
            `Quick test_prompt_markdown_dir_ignores_repo_seed_prompts
      ; Alcotest.test_case
            "prompt markdown dir without a repo seed answers for the given base"
            `Quick test_prompt_markdown_dir_without_repo_seed_answers_for_the_given_base
      ] )
  ]
