open Alcotest
open Masc

let write_file path content =
  Fs_compat.mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun channel -> output_string channel content)
;;

let write_keeper_toml ~base_path ~name ~autoboot_enabled =
  let path =
    Filename.concat
      (Config_dir_resolver.keepers_dir_for_base_path ~base_path)
      (name ^ ".toml")
  in
  write_file
    path
    (Printf.sprintf
       "[keeper]\nname = %S\ninstructions = \"test keeper\"\nactivation_mode = %S\nsandbox_profile = \"docker\"\nsandbox_image = \"base\"\n"
       name
       (if autoboot_enabled then "autonomous" else "manual"))
;;

let with_temp_dir prefix f =
  let path = Filename.temp_dir prefix ".workspace" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree path) (fun () -> f path)
;;

let make_meta ?(paused = false) name =
  let json =
    `Assoc
      [ "name", `String name
      ; "trace_id", `String ("trace-" ^ name)
      ]
  in
  match Masc_test_deps.meta_of_json_fixture json with
  | Ok meta -> { meta with paused }
  | Error error -> fail ("meta_of_json failed: " ^ error)
;;

let write_meta_exn config meta =
  match Keeper_meta_store.replace_snapshot config meta with
  | Ok () -> ()
  | Error error -> fail ("write_meta failed: " ^ error)
;;

let test_delegate_dispatch_does_not_autoboot_configured_peer () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  with_temp_dir "masc-autoboot-owner-" @@ fun base_path ->
  let config = Workspace.default_config base_path in
  let peer = "autoboot-peer" in
  write_keeper_toml ~base_path ~name:peer ~autoboot_enabled:true;
  ignore (Workspace.init config ~agent_name:None);
  Fun.protect
    ~finally:(fun () ->
      ignore (Workspace.reset config);
      Keeper_registry.For_testing.clear ();
      Keeper_runtime.reset_test_state base_path)
    (fun () ->
      Eio.Switch.run @@ fun sw ->
      let ctx : _ Keeper_types_profile.context =
        { config
        ; agent_name = "test-caller"
        ; sw
        ; clock = Eio.Stdenv.clock env
        ; proc_mgr = Some (Eio.Stdenv.process_mgr env)
        ; net = Some (Eio.Stdenv.net env)
        ; publication_recovery_provider =
            Masc_test_deps.non_runtime_publication_recovery_provider
        }
      in
      let result =
        Keeper_tool_surface.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn
          ctx
          ~name:"masc_keeper_delegate"
          ~args:
            (`Assoc
               [ "target", `String "missing-target"
               ; "capability", `String "invoke_turn"
               ; "prompt", `String "hello"
               ])
      in
      check bool "delegate request reaches its handler" true (Option.is_some result);
      check bool
        "tool dispatch does not start an unrelated configured keeper"
        false
        (Keeper_registry.is_registered ~base_path peer))
;;

let test_configured_keeper_names_use_workspace_base_path () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  with_temp_dir "masc-autoboot-config-a-" @@ fun base_a ->
  with_temp_dir "masc-autoboot-config-b-" @@ fun base_b ->
  let config_a = Workspace.default_config base_a in
  let config_b = Workspace.default_config base_b in
  write_keeper_toml ~base_path:base_a ~name:"alpha" ~autoboot_enabled:true;
  write_keeper_toml ~base_path:base_a ~name:"shared" ~autoboot_enabled:true;
  write_keeper_toml ~base_path:base_b ~name:"bravo" ~autoboot_enabled:true;
  write_keeper_toml ~base_path:base_b ~name:"shared" ~autoboot_enabled:false;
  check
    (list string)
    "configured roster remains scoped to workspace A"
    [ "alpha"; "shared" ]
    (Keeper_meta_store.configured_keeper_names config_a);
  check
    (list string)
    "configured roster remains scoped to workspace B"
    [ "bravo"; "shared" ]
    (Keeper_meta_store.configured_keeper_names config_b);
  check
    (list string)
    "autoboot policy remains scoped to workspace A"
    [ "alpha"; "shared" ]
    (Keeper_runtime.bootable_keeper_names config_a);
  check
    (list string)
    "autoboot policy remains scoped to workspace B"
    [ "bravo" ]
    (Keeper_runtime.bootable_keeper_names config_b)
;;

let test_operator_paused_keeper_is_not_bootable () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  with_temp_dir "masc-autoboot-paused-" @@ fun base_path ->
  let config = Workspace.default_config base_path in
  let keeper_name = "manual-only" in
  Fun.protect
    ~finally:(fun () ->
      ignore (Workspace.reset config);
      Keeper_registry.For_testing.clear ();
      Keeper_runtime.reset_test_state base_path)
    (fun () ->
      write_keeper_toml ~base_path ~name:keeper_name ~autoboot_enabled:true;
      ignore (Workspace.init config ~agent_name:None);
      write_meta_exn config (make_meta ~paused:true keeper_name);
      check
        bool
        "paused keeper remains configured"
        true
        (List.mem keeper_name (Keeper_meta_store.configured_keeper_names config));
      check
        bool
        "operator pause excludes keeper from server-owned autoboot"
        false
        (List.mem keeper_name (Keeper_runtime.bootable_keeper_names config));
      match Keeper_runtime.autoboot_exclusion_reason config keeper_name with
      | Some Keeper_runtime.Paused -> ()
      | Some reason ->
        failf
          "paused keeper had the wrong exclusion reason: %s"
          (Keeper_runtime.autoboot_exclusion_reason_to_string reason)
      | None -> fail "paused keeper had no typed autoboot exclusion")
;;

(* 2026-11-23: a manual keeper that was down took four dashboard messages into
   its queue and nothing ran them. The chat route now refuses a message for a
   keeper this names. It must not name a keeper the boot path is about to
   start, a paused one, or a manual one an operator already started. *)
let test_only_a_manual_keeper_that_is_down_awaits_an_operator_start () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  with_temp_dir "masc-awaits-operator-start-" @@ fun base_path ->
  let config = Workspace.default_config base_path in
  let manual = "manual-down" in
  let admitted = "admitted-not-booted" in
  let paused = "manual-paused" in
  Fun.protect
    ~finally:(fun () ->
      ignore (Workspace.reset config);
      Keeper_registry.For_testing.clear ();
      Keeper_runtime.reset_test_state base_path)
    (fun () ->
      write_keeper_toml ~base_path ~name:manual ~autoboot_enabled:false;
      write_keeper_toml ~base_path ~name:admitted ~autoboot_enabled:true;
      write_keeper_toml ~base_path ~name:paused ~autoboot_enabled:false;
      ignore (Workspace.init config ~agent_name:None);
      let manual_meta = make_meta manual in
      write_meta_exn config manual_meta;
      write_meta_exn config (make_meta admitted);
      write_meta_exn config (make_meta ~paused:true paused);
      check
        bool
        "a manual keeper that is down waits for an operator"
        true
        (Keeper_runtime.awaits_operator_start config manual);
      check
        bool
        "a keeper the boot path admits is not refused before it boots"
        false
        (Keeper_runtime.awaits_operator_start config admitted);
      check
        bool
        "a paused keeper is resumed, not started"
        false
        (Keeper_runtime.awaits_operator_start config paused);
      let audited () =
        Keeper_tool_keeper_audit.handle
          ~caller:Keeper_access.Operator_keeper_turn
          ~config
          (`Assoc [ "name", `String manual ])
        |> Tool_result.data
        |> Yojson.Safe.Util.member "items"
        |> Yojson.Safe.Util.index 0
      in
      let reported_stopped () =
        Yojson.Safe.Util.(member "issues" (audited ()) |> to_list |> filter_string)
        |> List.mem "keepalive_not_running"
      in
      check
        bool
        "the audit reads the mode the keeper declares"
        false
        Yojson.Safe.Util.(member "autoboot_enabled" (audited ()) |> to_bool);
      check bool "a manual keeper nobody started is not reported" false (reported_stopped ());
      ignore (Keeper_registry.For_testing.register ~base_path manual manual_meta);
      check
        bool
        "a manual keeper an operator started is up"
        false
        (Keeper_runtime.awaits_operator_start config manual);
      check bool "a running manual keeper is not reported" false (reported_stopped ());
      (match
         Keeper_registry.dispatch_event
           ~base_path
           manual
           (Keeper_state_machine.Fiber_terminated { outcome = "test" })
       with
       | Ok _ -> ()
       | Error _ -> fail "the registry refused the crash");
      check bool "a manual keeper that crashed is reported" true (reported_stopped ()))
;;

let test_sweep_observation () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  with_temp_dir "masc-sweep-observation-" @@ fun base_path ->
  Masc_test_deps.with_workspace base_path @@ fun () ->
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:None);
  let read () = Keeper_runtime.supervisor_observation ~base_path in
  Fun.protect ~finally:(fun () ->
    Keeper_runtime.reset_test_state base_path;
    ignore (Workspace.reset config)) @@ fun () ->
  check bool "no sweep" true (read () = Not_registered);
  Eio.Switch.run (fun sw ->
    let ctx : _ Keeper_types_profile.context =
      { config; agent_name = "test-caller"; sw; clock = Eio.Stdenv.clock env
      ; proc_mgr = None; net = None
      ; publication_recovery_provider = Masc_test_deps.non_runtime_publication_recovery_provider
      }
    in
    Keeper_runtime.start_supervisor_sweep ctx;
    check bool "the supervisor, not its launcher, is running" true
      (match read () with
       | Sweeping _ -> true
       | Launching | Not_registered | Sweep_stopped _ -> false));
  check bool "the owner's switch ended" true
    (match read () with
     | Sweep_stopped _ -> true
     | Launching | Not_registered | Sweeping _ -> false)
;;

let () =
  Masc_test_deps.with_file_owned_values [] @@ fun () ->
  run
    "keeper autoboot single owner"
    [ ( "behavior"
      , [ test_case
            "delegate dispatch does not autoboot a configured peer"
            `Quick
            test_delegate_dispatch_does_not_autoboot_configured_peer
        ; test_case "actual supervisor lifetime" `Quick test_sweep_observation
        ; test_case
            "configured roster uses workspace base path"
            `Quick
            test_configured_keeper_names_use_workspace_base_path
        ; test_case
            "operator pause survives restart admission"
            `Quick
            test_operator_paused_keeper_is_not_bootable
        ; test_case
            "only a manual keeper that is down awaits an operator start"
            `Quick
            test_only_a_manual_keeper_that_is_down_awaits_an_operator_start
        ] )
    ]
;;
