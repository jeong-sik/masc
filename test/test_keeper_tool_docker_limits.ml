(* The explicit live Docker series owns this fixture. Its containers and
   workspace are fresh. Read only resource settings from Docker. *)
module Docker = Masc.Keeper_sandbox_runtime
module Turn = Masc.Keeper_turn_sandbox_runtime
module Factory = Masc.Keeper_sandbox_factory
module Managed = Masc.Keeper_sandbox_control
module Limits = Env_config_sandbox.Hardening
module Json = Yojson.Safe.Util

type limits =
  { memory : string
  ; bytes : int
  ; pids : int
  ; nofile : int
  ; tmpfs : string
  }

let defaults =
  { memory = "2g"; bytes = 2_147_483_648; pids = 128; nofile = 245_760; tmpfs = "256m" }

let changed =
  { memory = "512m"; bytes = 536_870_912; pids = 96; nofile = 4096; tmpfs = "64m" }

(* This executable has no configuration boot. Its setting readers use the
   test process environment and the shipped defaults. *)
let with_limits requested f =
  let set = Masc_test_deps.with_process_env in
  let value project = Option.map project requested in
  set Limits.memory_env (value (fun limits -> limits.memory)) @@ fun () ->
  set Limits.pids_limit_env (value (fun limits -> string_of_int limits.pids)) @@ fun () ->
  set Limits.nofile_limit_env (value (fun limits -> string_of_int limits.nofile)) @@ fun () ->
  set Limits.tmpfs_size_env (value (fun limits -> limits.tmpfs)) f
;;

let or_fail = function Ok value -> value | Error detail -> Alcotest.fail detail

let inspect ~cwd ~timeout_sec expected name =
  let format =
    {|[{{json .Id}},{{json .State.Running}},{{json .HostConfig.Memory}},|}
    ^ {|{{json .HostConfig.PidsLimit}},{{json .HostConfig.Ulimits}},|}
    ^ {|{{json (index .HostConfig.Tmpfs "/tmp")}}]|}
  in
  let argv = Docker.docker_command_argv () @ [ "inspect"; "--format"; format; name ] in
  let status, out = Process_eio.run_argv_with_status ~cwd ~timeout_sec argv in
  if status <> Unix.WEXITED 0 then Alcotest.fail ("Docker resource inspection failed: " ^ out);
  match Yojson.Safe.from_string out with
  | `List [ `String id; `Bool true; `Int bytes; `Int pids; `List ulimits; `String tmpfs ] ->
    Alcotest.(check int) "memory in bytes" expected.bytes bytes;
    Alcotest.(check int) "process limit" expected.pids pids;
    let nofile = List.filter (fun item -> Json.member "Name" item = `String "nofile") ulimits in
    (match nofile with
     | [ limit ] ->
       List.iter (fun field ->
         Alcotest.(check int) field expected.nofile (Json.member field limit |> Json.to_int))
         [ "Soft"; "Hard" ]
     | [] | _ :: _ :: _ -> Alcotest.fail "expected one nofile limit");
    Alcotest.(check bool) "size of /tmp" true
      (List.mem ("size=" ^ expected.tmpfs) (String.split_on_char ',' tmpfs));
    id
  | _ -> Alcotest.fail ("expected the resource fields of a running container: " ^ out)
;;

let run ~(config : Masc.Workspace.config) ~(meta : Masc.Keeper_meta_contract.keeper_meta)
    ~playground =
  with_limits None @@ fun () ->
  let timeout_sec = Env_config_sandbox.Shell_timeout.timeout_sec ~bucket:Io () in
  let inspect = inspect ~cwd:playground ~timeout_sec in
  let inventory () =
    Docker.list_containers ~base_path:config.base_path ~keeper_name:meta.name ~timeout_sec ()
    |> or_fail
  in
  let check_empty () =
    Alcotest.(check int) "no workspace guests" 0 (List.length (inventory ()))
  in
  check_empty ();
  Masc_test_deps.with_fixture_sandbox ~config ~meta (fun () ->
    Eio.Switch.run @@ fun sw ->
    let factory () =
      let turn = Factory.create ~config ~meta () in
      Eio.Switch.on_release sw (fun () -> Factory.cleanup turn);
      turn
    in
    let runtime turn cwd =
      match Factory.resolve turn ~cwd with
      | Factory.Runtime { runtime; _ } -> runtime
      | Factory.No_factory | Factory.Remote_ssh_profile -> Alcotest.fail "expected a Docker runtime"
    in
    let fresh () = runtime (factory ()) playground in
    let execute turn limits =
      (match Turn.run_exec_observed ~timeout_sec turn ~cwd:playground
               ~command_argv:[ "cat"; "workspace-marker" ] |> or_fail with
       | Process_eio.Child_status (Unix.WEXITED 0), output, _, _ ->
         Alcotest.(check string) "the same mounted file" "retained" output
       | _, _, detail, _ -> Alcotest.fail ("could not read the workspace marker: " ^ detail));
      match Turn.For_testing.get_state turn with
      | Turn.Not_started -> Alcotest.fail "the turn has no running guest"
      | Turn.Running { container_name } -> inspect limits container_name
    in
    let first_turn = factory () in
    let old = runtime first_turn playground in
    let first = execute old defaults in
    with_limits (Some changed) (fun () ->
      let second = execute (fresh ()) changed in
      Alcotest.(check bool) "changed limits select a new ID" false (first = second);
      Alcotest.(check string) "next turn adopts changed limits" second (execute (fresh ()) changed);
      let other = runtime first_turn config.base_path in
      Alcotest.(check bool) "separate working-directory binding" false (old == other);
      Alcotest.(check string) "same turn, different binding" first (execute other defaults);
      Alcotest.(check string) "old turn still runs" first (execute old defaults));
    Alcotest.(check string) "restore selects the old ID" first (execute (fresh ()) defaults));
  check_empty ();
  Eio.Switch.run (fun sw ->
    Eio.Switch.on_release sw (fun () ->
      let stopped =
        Managed.stop_containers ~keeper_name:meta.name ~scope:Managed.Stop_managed
          ~config ~timeout_sec ()
      in
      Alcotest.(check (list string)) "stopped both managed guests" [] stopped.errors);
    let start ~create limits =
      let reply =
        Managed.start_managed_container ~config ~meta ~network_mode:Keeper_types_profile_sandbox.Network_none
          ~ttl_sec:0. ~timeout_sec () |> or_fail
      in
      Alcotest.(check bool) "manual start created" create (Json.member "started" reply |> Json.to_bool);
      let id =
        if create then Json.member "container_id" reply |> Json.to_string
        else Json.member "container" reply |> Json.member "id" |> Json.to_string
      in
      Alcotest.(check string) "manual start returned the inspected ID" id (inspect limits id);
      id
    in
    let first = start ~create:true defaults in
    with_limits (Some changed) (fun () ->
      let second = start ~create:true changed in
      Alcotest.(check bool) "manual start after a change" false (first = second);
      Alcotest.(check string) "manual adoption" second (start ~create:false changed));
    Alcotest.(check string) "manual restore" first (start ~create:false defaults);
    Alcotest.(check int) "both managed configurations remain visible" 2 (List.length (inventory ())));
  check_empty ()
;;
