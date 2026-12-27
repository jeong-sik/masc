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

let cgroup_command = [ "cat"; "/sys/fs/cgroup/memory.max"; "/sys/fs/cgroup/pids.max" ]

let check_cgroup expected text =
  match String.split_on_char '\n' (String.trim text) with
  | [ bytes; pids ] ->
    Alcotest.(check (option int)) "kernel memory limit" (Some expected.bytes) (int_of_string_opt bytes);
    Alcotest.(check (option int)) "kernel PID limit" (Some expected.pids) (int_of_string_opt pids)
  | _ -> Alcotest.fail "expected memory.max and pids.max from the guest"
;;

let with_profile meta =
  let profile =
    Keeper_toml_loader.parse_toml
      {|[keeper]
sandbox_profile = "docker"
sandbox_image = "base"
docker_memory = "512m"
docker_pids_limit = 96
docker_nofile_limit = 4096
docker_tmpfs_size = "64m"
|}
    |> or_fail |> Masc.Keeper_types_profile.profile_defaults_of_toml |> or_fail
  in
  Masc.Keeper_meta_contract.effective_meta_of_profile_defaults profile meta |> or_fail
;;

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
    let args = Docker.docker_command_argv () @ [ "exec"; id ] @ cgroup_command in
    let status, output = Process_eio.run_argv_with_status ~cwd ~timeout_sec args in
    if status <> Unix.WEXITED 0 then Alcotest.fail "could not read the cgroup of the inspected guest";
    check_cgroup expected output;
    id
  | _ -> Alcotest.fail ("expected the resource fields of a running container: " ^ out)
;;

let run ~(config : Masc.Workspace.config) ~(meta : Masc.Keeper_meta_contract.keeper_meta)
    ~playground ~other_keeper =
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
    let factory meta =
      let turn = Factory.create ~config ~meta () in
      Eio.Switch.on_release sw (fun () -> Factory.cleanup turn);
      turn
    in
    let runtime turn cwd =
      match Factory.resolve turn ~cwd with
      | Factory.Runtime { runtime; _ } -> runtime
      | Factory.No_factory | Factory.Remote_ssh_profile -> Alcotest.fail "expected a Docker runtime"
    in
    let fresh () = runtime (factory meta) playground in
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
    let first_turn = factory meta in
    let old = runtime first_turn playground in
    let first = execute old defaults in
    let changed_id = with_limits (Some changed) (fun () ->
      let second = execute (fresh ()) changed in
      Alcotest.(check bool) "changed limits select a new ID" false (first = second);
      Alcotest.(check string) "next turn adopts changed limits" second (execute (fresh ()) changed);
      let other = runtime first_turn config.base_path in
      Alcotest.(check bool) "separate working-directory binding" false (old == other);
      Alcotest.(check string) "same turn, different binding" first (execute other defaults);
      Alcotest.(check string) "old turn still runs" first (execute old defaults);
      second)
    in
    let overridden = runtime (factory (with_profile meta)) playground in
    Alcotest.(check string) "the same effective limits reuse the existing guest"
      changed_id (execute overridden changed);
    Alcotest.(check string) "restore selects the old ID" first (execute (fresh ()) defaults));
  check_empty ();
  let read_limits meta expected =
    let max_bytes = 128 in
    Masc.Keeper_sandbox_read_backend.run_command ~config ~meta ~command_argv:cgroup_command
      ~max_bytes ~timeout_sec () |> or_fail |> check_cgroup expected
  in
  let other = with_profile other_keeper in
  read_limits other changed;
  read_limits meta defaults;
  Eio.Switch.run (fun sw ->
    let cleanup (keeper : Masc.Keeper_meta_contract.keeper_meta) =
      let stopped =
        Managed.stop_containers ~keeper_name:keeper.name ~scope:Managed.Stop_managed
          ~config ~timeout_sec ()
      in
      Alcotest.(check (list string)) "managed guest cleanup" [] stopped.errors
    in
    Eio.Switch.on_release sw (fun () -> cleanup meta);
    Eio.Switch.on_release sw (fun () -> cleanup other);
    let start ~meta ~create limits =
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
    let first = start ~meta ~create:true defaults in
    let peer = start ~meta:other ~create:true changed in
    Alcotest.(check bool) "two Keepers in one workspace have different guests" false (first = peer);
    Alcotest.(check string) "the first Keeper still uses workspace limits" first
      (start ~meta ~create:false defaults);
    with_limits (Some changed) (fun () ->
      let second = start ~meta ~create:true changed in
      Alcotest.(check bool) "manual start after a change" false (first = second);
      Alcotest.(check string) "manual adoption" second (start ~meta ~create:false changed));
    Alcotest.(check string) "manual restore" first (start ~meta ~create:false defaults);
    Alcotest.(check string) "the other Keeper retains its settings" peer (start ~meta:other ~create:false changed);
    Alcotest.(check int) "both managed configurations remain visible" 2 (List.length (inventory ())));
  check_empty ();
  let remaining = Docker.list_containers ~base_path:config.base_path ~timeout_sec () |> or_fail in
  Alcotest.(check int) "no guests of either Keeper remain" 0 (List.length remaining)
;;
