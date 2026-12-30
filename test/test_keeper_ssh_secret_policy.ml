open Alcotest
open Masc

let with_env key value f =
  let previous = Sys.getenv_opt key in
  Unix.putenv key value;
  Fun.protect
    ~finally:(fun () -> Unix.putenv key (Option.value previous ~default:""))
    f
;;

let temp_dir () =
  let path = Filename.temp_file "masc-ssh-secret-policy-" "" in
  Sys.remove path;
  Unix.mkdir path 0o700;
  path
;;

let rec ensure_dir path =
  if path = "" || path = "." || path = "/" || Sys.file_exists path
  then ()
  else (
    ensure_dir (Filename.dirname path);
    Unix.mkdir path 0o700)
;;

let write_file path content =
  ensure_dir (Filename.dirname path);
  let oc = open_out_bin path in
  Fun.protect ~finally:(fun () -> close_out oc) (fun () -> output_string oc content)
;;

let make_meta name =
  match Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String name ]) with
  | Error error -> fail error
  | Ok meta ->
    { meta with
      Keeper_meta_contract.sandbox_profile = Keeper_types_profile_sandbox.Remote_ssh
    ; always_allow = Some true
    }
;;

let setup f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Process_eio.init
    ~cwd_default:Eio.Path.(Eio.Stdenv.fs env / Sys.getcwd ())
    ~proc_mgr:(Eio.Stdenv.process_mgr env)
    ~clock:(Eio.Stdenv.clock env);
  Fun.protect ~finally:Process_eio.reset_for_testing (fun () ->
    let base_path = temp_dir () in
    let config = Workspace.default_config base_path in
    let keeper_name = "remote-secret-test" in
    let meta = make_meta keeper_name in
    let playground = Keeper_sandbox.host_root_abs_of_meta ~config meta in
    ensure_dir playground;
    write_file
      (Filename.concat base_path ".masc/config/keepers/remote-secret-test.toml")
      {|[keeper]
instructions = "remote secret policy test"
sandbox_profile = "remote_ssh"
remote_endpoint = "fixture"
|};
    (* The endpoint resolver reads .masc/config/runtime.toml — the
       live layout — not the .masc root this fixture used to write to. *)
        write_file
      (Filename.concat base_path ".masc/config/runtime.toml")
(* R00: derive the fixture table from the typed record via
         Exec_ssh_endpoint.to_toml, the strict decoder mirror, so the
         fixture cannot drift from what Runtime_toml accepts. *)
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
           });
    f ~config ~meta ~playground)
;;

let args ~cwd =
  `Assoc
    [ "argv", `List [ `String "echo"; `String "ok" ]
    ; "cwd", `String cwd
    ; "timeout_sec", `Float 2.0
    ]
;;

let with_dispatch_override f =
  Keeper_tool_execute_runtime.For_testing.dispatch_override :=
    Some
      (fun () ->
        Ok
          { output_files = None; Masc_exec.Exec_dispatch.status = Masc_exec.Exec_dispatch.Target_status (Unix.WEXITED 0)
          ; stdout = "ok"
          ; stderr = ""
          });
  Fun.protect
    ~finally:(fun () ->
      Keeper_tool_execute_runtime.For_testing.dispatch_override := None)
    f
;;

let test_remote_ssh_keeper_reaches_ssh_dispatch_branch () =
  with_env "MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED" "false" @@ fun () ->
  setup @@ fun ~config ~meta ~playground ->
  with_dispatch_override @@ fun () ->
  let outcome =
    Keeper_tool_execute_runtime.handle_tool_execute_with_outcome ~result_projection:Tool_output.default_model_projection ~shell_ir_rewrite:Masc.Keeper_shell_tool_command.refuse_reserved_command ~turn_sandbox_factory:None
      ~config ~meta ~args:(args ~cwd:playground) ()
  in
  let raw = outcome.raw_output in
  let fields =
    match Yojson.Safe.from_string raw with
    | `Assoc fields -> fields
    | _ -> fail ("execute response is not an object: " ^ raw)
  in
  let evidence_fields =
    match Keeper_tool_call_log.execution_evidence_of_metadata outcome.metadata with
    | Some (`Assoc fields) -> fields
    | Some _ | None -> fail ("completed Execute carried no execution evidence: " ^ raw)
  in
  check bool "remote_ssh keeper dispatches" true
    (List.assoc_opt "ok" fields = Some (`Bool true));
  check bool "dispatch went through the SSH branch" true
    (List.assoc_opt "via" evidence_fields = Some (`String "remote_ssh"));
  check bool "the route label is evidence, not model text" true
    (List.assoc_opt "via" fields = None)
;;

let () =
  run "keeper_ssh_secret_policy"
    [ ( "dispatch"
      , [ test_case "remote_ssh keeper reaches SSH dispatch branch" `Quick
            test_remote_ssh_keeper_reaches_ssh_dispatch_branch
        ] )
    ]
