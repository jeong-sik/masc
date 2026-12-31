(* A Docker Keeper's settings change while its container is up. These cases use
   the real daemon: what must be gone, and what must stay, are containers. *)

open Masc
module Docker = Keeper_sandbox_runtime
module Factory = Keeper_sandbox_factory
module Turn = Keeper_turn_sandbox_runtime
module Superseded = Keeper_superseded_docker_containers

let keeper = "alpha"
let neighbour = "beta"
let stopped_server_flag = "--a-server-that-stops-in-a-turn"
let or_fail = function Ok value -> value | Error detail -> Alcotest.fail detail
let timeout_sec () = Env_config_sandbox.Shell_timeout.timeout_sec ~bucket:Io ()

let with_processes f =
  Eio_main.run @@ fun env ->
  let fs = Eio.Stdenv.fs env in
  Fs_compat.set_fs fs;
  Process_eio.init
    ~cwd_default:Eio.Path.(fs / Sys.getcwd ())
    ~proc_mgr:(Eio.Stdenv.process_mgr env)
    ~clock:(Eio.Stdenv.clock env);
  Fun.protect
    ~finally:(fun () ->
      Process_eio.reset_for_testing ();
      Fs_compat.clear_fs ())
    f
;;

let declare ~(config : Workspace.config) ~network name =
  let path =
    Config_dir_resolver.keeper_toml_path_for_base_path ~base_path:config.base_path name
  in
  Fs_compat.mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun out ->
    Printf.fprintf
      out
      "[keeper]\n\
       instructions = \"fixture instructions\"\n\
       sandbox_profile = \"docker\"\n\
       sandbox_image = \"base\"\n\
       network_mode = \"%s\"\n"
      network)
;;

let effective_meta ~config name =
  match Keeper_meta_store.read_effective_meta config name |> or_fail with
  | Some meta -> meta
  | None -> Alcotest.failf "no stored meta for %s" name
;;

let add_keeper ~config ~network name =
  declare ~config ~network name;
  let stored =
    Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String name ]) |> or_fail
  in
  let path = Keeper_types_profile.keeper_meta_path config name in
  Fs_compat.mkdir_p (Filename.dirname path);
  Yojson.Safe.to_file path (Keeper_meta_json.meta_to_json stored);
  Fs_compat.mkdir_p (Keeper_sandbox.host_root_abs_of_meta ~config (effective_meta ~config name))
;;

(* One workspace with its Keepers. Whatever containers they still have at the
   end are removed. *)
let with_workspace keepers f =
  let base = Filename.temp_dir "superseded-docker-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) @@ fun () ->
  let config = Workspace.default_config base in
  Masc_test_deps.write_sandbox_image_catalog
    ~base_path:base
    [ "base", Masc_test_deps.live_sandbox_image_tag ];
  List.iter (fun (name, network) -> add_keeper ~config ~network name) keepers;
  let guarded =
    List.fold_left
      (fun body (name, _) ->
         let meta = effective_meta ~config name in
         fun () -> Masc_test_deps.with_fixture_sandbox ~config ~meta body)
      (fun () -> f config)
      keepers
  in
  guarded ()
;;

type turn =
  { factory : Factory.t
  ; runtime : Turn.t
  ; playground : string
  }

let turn_with ~config ~meta factory =
  let playground = Keeper_sandbox.host_root_abs_of_meta ~config meta in
  match Factory.resolve factory ~cwd:playground with
  | Factory.Runtime { runtime; _ } -> { factory; runtime; playground }
  | Factory.No_factory | Factory.Remote_ssh_profile -> Alcotest.fail "expected a Docker runtime"
;;

let begin_turn ~config name =
  let meta = effective_meta ~config name in
  turn_with ~config ~meta (Factory.create ~config ~meta ())
;;

let run_command ?(argv = [ "true" ]) turn =
  let completion, _, stderr, _ =
    Turn.run_exec_observed
      ~timeout_sec:(timeout_sec ())
      turn.runtime
      ~cwd:turn.playground
      ~command_argv:argv
    |> or_fail
  in
  match completion with
  | Process_eio.Child_status (Unix.WEXITED 0) -> ()
  | _ -> Alcotest.fail ("a command of the turn failed: " ^ stderr)
;;

let end_turn turn = Factory.cleanup turn.factory

(* A turn that ran one command and ended. *)
let whole_turn ~config name =
  let turn = begin_turn ~config name in
  Fun.protect ~finally:(fun () -> end_turn turn) (fun () -> run_command turn)
;;

(* The ID and the network of each persistent container of the Keeper. *)
let containers ~(config : Workspace.config) name =
  Docker.list_containers
    ~keeper_name:name
    ~container_kind:Docker.persistent_container_kind
    ~base_path:config.base_path
    ~timeout_sec:(timeout_sec ())
    ()
  |> or_fail
  |> List.map (fun (c : Docker.live_container) ->
    if c.running <> Some true then Alcotest.failf "%s is not running" c.name;
    c.id, Option.value c.network_label ~default:"no network label")
;;

let only label = function
  | [ row ] -> row
  | rows -> Alcotest.failf "%s: expected one container, found %d" label (List.length rows)
;;

let rows = Alcotest.(slist (pair string string) compare)

let sweep ~config =
  let report = Superseded.sweep ~config ~timeout_sec:(timeout_sec ()) |> or_fail in
  Alcotest.(check (list string))
    "nothing failed"
    []
    (List.map (fun (f : Superseded.failure) -> f.detail) report.failures);
  List.length report.removed, List.length report.in_use
;;

let removed_and_in_use = Alcotest.(pair int int)

let live f () =
  if not (Env_config_core.real_docker_allowed_under_test ()) then Alcotest.skip ();
  with_processes f
;;

let test_the_running_turn_keeps_its_container () =
  with_workspace [ keeper, "inherit"; neighbour, "inherit" ] @@ fun config ->
  with_workspace [ keeper, "inherit" ] @@ fun other_workspace ->
  whole_turn ~config neighbour;
  whole_turn ~config:other_workspace keeper;
  let neighbours = containers ~config neighbour in
  let elsewhere = containers ~config:other_workspace keeper in
  let turn = begin_turn ~config keeper in
  run_command turn;
  let old = containers ~config keeper in
  Alcotest.(check string) "the first container has internet" "bridge" (snd (only "before" old));
  Alcotest.check removed_and_in_use "nothing is superseded yet" (0, 0) (sweep ~config);
  declare ~config ~network:"none" keeper;
  Alcotest.check removed_and_in_use "the turn still uses it" (0, 1) (sweep ~config);
  run_command turn;
  Alcotest.check rows "the turn goes on in its container" old (containers ~config keeper);
  end_turn turn;
  Alcotest.check removed_and_in_use "removed with no next turn" (1, 0) (sweep ~config);
  Alcotest.check rows "the container with internet is gone" [] (containers ~config keeper);
  Alcotest.check rows "the other Keeper's stays" neighbours (containers ~config neighbour);
  Alcotest.check
    rows
    "the other workspace's stays"
    elsewhere
    (containers ~config:other_workspace keeper)
;;

let test_the_current_container_stays () =
  with_workspace [ keeper, "inherit" ] @@ fun config ->
  whole_turn ~config keeper;
  declare ~config ~network:"none" keeper;
  whole_turn ~config keeper;
  Alcotest.(check int) "old and new are both up" 2 (List.length (containers ~config keeper));
  Alcotest.check removed_and_in_use "one is superseded" (1, 0) (sweep ~config);
  let current = containers ~config keeper in
  Alcotest.(check string) "the closed one stays" "none" (snd (only "after" current));
  Alcotest.check removed_and_in_use "and stays" (0, 0) (sweep ~config);
  whole_turn ~config keeper;
  Alcotest.check rows "the next turn adopts it" current (containers ~config keeper)
;;

exception Interrupted

(* The turn is stopped while one of its commands runs, and nothing calls
   [Factory.cleanup]: only the end of its switch is left to free the
   container. *)
let test_an_interrupted_turn_frees_its_container () =
  with_workspace [ keeper, "inherit" ] @@ fun config ->
  let meta = effective_meta ~config keeper in
  (match
     Eio.Switch.run (fun sw ->
       let turn = turn_with ~config ~meta (Factory.create_for_switch ~sw ~config ~meta) in
       run_command turn;
       declare ~config ~network:"none" keeper;
       Alcotest.check removed_and_in_use "the turn still uses it" (0, 1) (sweep ~config);
       Eio.Fiber.both
         (fun () -> run_command ~argv:[ "sleep"; "60" ] turn)
         (fun () -> raise Interrupted))
   with
   | () -> Alcotest.fail "the turn was not interrupted"
   | exception Interrupted -> ());
  Alcotest.check removed_and_in_use "removed after the interruption" (1, 0) (sweep ~config);
  Alcotest.check rows "nothing is left" [] (containers ~config keeper)
;;

(* Passes every command on to the real CLI and refuses [rm]. *)
let with_refused_removal ~(config : Workspace.config) f =
  let path = Filename.concat config.base_path "docker-without-rm" in
  Out_channel.with_open_bin path (fun out ->
    Printf.fprintf
      out
      "if [ \"$1\" = rm ]; then echo 'removal refused by the test' >&2; exit 1; fi\nexec %s \"$@\"\n"
      (Filename.quote (Docker.docker_command ())));
  Masc_test_deps.with_process_env "MASC_TEST_FAKE_DOCKER_PATH" (Some path) f
;;

let test_a_failed_removal_is_tried_again () =
  with_workspace [ keeper, "inherit" ] @@ fun config ->
  whole_turn ~config keeper;
  let old = containers ~config keeper in
  declare ~config ~network:"none" keeper;
  let server = Server_superseded_docker_containers.create ~config in
  (* The switch waits for the pass that the pulse started. *)
  let pulse () =
    Eio.Switch.run (fun sw -> Server_superseded_docker_containers.pulse ~sw server)
  in
  with_refused_removal ~config (fun () ->
    let report = Superseded.sweep ~config ~timeout_sec:(timeout_sec ()) |> or_fail in
    Alcotest.(check int) "the refusal is reported" 1 (List.length report.failures);
    pulse ());
  Alcotest.check rows "it is still there" old (containers ~config keeper);
  pulse ();
  Alcotest.check rows "the next pass removes it" [] (containers ~config keeper)
;;

(* Another process: its turn runs a command, and the process ends before the
   turn does. *)
let stop_in_a_turn base =
  with_processes (fun () ->
    run_command (begin_turn ~config:(Workspace.default_config base) keeper))
;;

let test_a_restarted_server_removes_it () =
  with_workspace [ keeper, "inherit" ] @@ fun config ->
  let status, output =
    Process_eio.run_argv_with_status
      ~env:(Unix.environment ())
      [ Sys.executable_name; stopped_server_flag; config.base_path ]
  in
  if status <> Unix.WEXITED 0 then Alcotest.fail ("the first server failed: " ^ output);
  Alcotest.(check string)
    "it left a container with internet"
    "bridge"
    (snd (only "left" (containers ~config keeper)));
  declare ~config ~network:"none" keeper;
  Alcotest.check removed_and_in_use "the next server removes it" (1, 0) (sweep ~config);
  Alcotest.check rows "nothing is left" [] (containers ~config keeper)
;;

let () =
  match Sys.argv with
  | [| _; flag; base |] when String.equal flag stopped_server_flag -> stop_in_a_turn base
  | _ ->
    Alcotest.run
      "keeper_superseded_docker_containers"
      [ ( "real Docker"
        , [ Alcotest.test_case
              "a turn keeps its container; the end of the turn frees it"
              `Slow
              (live test_the_running_turn_keeps_its_container)
          ; Alcotest.test_case
              "the container of the current settings stays"
              `Slow
              (live test_the_current_container_stays)
          ; Alcotest.test_case
              "a turn that is interrupted frees its container"
              `Slow
              (live test_an_interrupted_turn_frees_its_container)
          ; Alcotest.test_case
              "a removal that failed is tried again"
              `Slow
              (live test_a_failed_removal_is_tried_again)
          ; Alcotest.test_case
              "a server that restarted removes what the one before left"
              `Slow
              (live test_a_restarted_server_removes_it)
          ] )
      ]
;;
