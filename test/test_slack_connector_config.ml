open Alcotest
module Config = Server_slack_connector_config
module Env = Env_config_slack
module State = Channel_gate_slack_state

(* One open Keeper app, so the connector switch alone decides whether its
   bot token is handed out. *)
let with_open_keeper_app f =
  Slack_apps.set_keeper_apps ~folder_problems:[]
    [ "sol", Slack_apps.Starting { bot_token = "xoxb-test-disabled" } ];
  Fun.protect
    ~finally:(fun () -> Slack_apps.set_keeper_apps ~folder_problems:[] [])
    (fun () ->
       let bot : Slack_app.bot_identity =
         { bot_user_id = "USOL"; team_id = "TSOL"; bot_app_id = "ASOL"
         ; bot_name = None; team_name = None }
       in
       (match Slack_apps.claim_keeper_hello ~keeper_name:"sol" ~bot ~app_id:(Some "ASOL") with
        | Ok () -> ()
        | Error _ -> fail "expected sol's hello to open its app");
       f ())
;;

let with_config contents f =
  let config_root = Filename.temp_file "slack-connector-config-" "" in
  Sys.remove config_root;
  Unix.mkdir config_root 0o700;
  let path = Filename.concat config_root "runtime.toml" in
  let previous = Env.connector_state () in
  Fun.protect
    ~finally:(fun () ->
      Env.configure_connector previous;
      if Sys.file_exists path then Sys.remove path;
      Unix.rmdir config_root)
    (fun () ->
       Option.iter
         (fun text ->
            let channel = open_out_bin path in
            Fun.protect
              ~finally:(fun () -> close_out channel)
              (fun () -> output_string channel text))
         contents;
       with_open_keeper_app (fun () -> f ~config_root ~path))
;;

let check_tokens expected =
  check bool "Keeper app bot token access" expected
    (Result.is_ok (Slack_apps.bot_token_for ~keeper_name:"sol"))
;;

let test_default_enabled () =
  List.iter
    (fun contents ->
       with_config contents (fun ~config_root ~path:_ ->
         Config.configure ~config_root;
         check bool "enabled" true (Env.connector_state () = Env.Enabled);
         check_tokens true))
    [ None; Some "[slack]\ntrigger_policy = \"all\"\n" ]
;;

let test_disabled_blocks_outbound () =
  with_config
    (Some "[slack]\nenabled = false\ntrigger_policy = \"all\"\n")
    (fun ~config_root ~path:_ ->
       Config.configure ~config_root;
       check bool "disabled" true (Env.connector_state () = Env.Disabled);
       check_tokens false;
       check
         (option string)
         "operator reason"
         (Some "Slack connector disabled by [slack] enabled=false")
         (Env.unavailable_reason ());
       (* The bindings are read under the adopted workspace, so
          adopt this test's root. *)
       let status =
         Adopted_workspace.with_adopted (Some config_root)
           (fun () -> State.status_json ())
       in
       let field key = Yojson.Safe.Util.member key status in
       check
         string
         "existing offline status vocabulary"
         "offline"
         (Yojson.Safe.Util.to_string (field "status"));
       check
         bool
         "unavailable"
         false
         (Yojson.Safe.Util.to_bool (field "available"));
       check
         bool
         "disabled status emits enabled=false"
         false
         (Yojson.Safe.Util.to_bool (field "enabled"));
       check
         string
         "disabled status leaves error empty"
         ""
         (Yojson.Safe.Util.to_string (field "error")))
;;

let test_true_restores_enabled () =
  with_config (Some "[slack]\nenabled = true\n") (fun ~config_root ~path:_ ->
    Env.configure_connector Env.Disabled;
    Config.configure ~config_root;
    check_tokens true;
    check (option string) "no config error" None (Env.unavailable_reason ()))
;;

let test_invalid_enabled () =
  List.iter
    (fun contents ->
       with_config (Some contents) (fun ~config_root ~path ->
         (match Config.load ~path with
          | Error (Config.Invalid_enabled _) -> ()
          | _ -> fail "present non-boolean must be a typed error");
         Config.configure ~config_root;
         check_tokens false;
         check
           (option string)
           "safe error detail"
           (Some ("slack.enabled must be a boolean in " ^ path))
           (Env.unavailable_reason ())))
    [ "[slack]\nenabled = \"xoxb-do-not-log\"\n"; "slack = \"not a table\"\n" ]
;;

let test_invalid_toml () =
  with_config (Some "[slack\nxoxb-do-not-log") (fun ~config_root ~path ->
    (match Config.load ~path with
     | Error (Config.Invalid_toml _) -> ()
     | _ -> fail "malformed TOML must be a typed error");
    Config.configure ~config_root;
    check_tokens false;
    check
      (option string)
      "parse error omits source contents"
      (Some ("Slack connector configuration is invalid TOML: " ^ path))
      (Env.unavailable_reason ()))
;;

let test_unreadable_target () =
  with_config None (fun ~config_root ~path ->
    (* A broken explicit symlink is not an absent optional configuration. *)
    Unix.symlink (Filename.concat config_root "missing-target") path;
    Fun.protect
      ~finally:(fun () -> Unix.unlink path)
      (fun () ->
         (match Config.load ~path with
          | Error (Config.Unreadable _) -> ()
          | _ -> fail "unreadable existing config must not enable connector");
         Config.configure ~config_root;
         check_tokens false))
;;

let () =
  run
    "slack connector configuration"
    [ ( "master switch"
      , [ test_case
            "missing policy preserves enabled behavior"
            `Quick
            test_default_enabled
        ; test_case
            "disabled suppresses tokens and outbound effects"
            `Quick
            test_disabled_blocks_outbound
        ; test_case "true restores enabled behavior" `Quick test_true_restores_enabled
        ; test_case "wrong type disables with safe error" `Quick test_invalid_enabled
        ; test_case "invalid TOML disables with safe error" `Quick test_invalid_toml
        ; test_case "unreadable target disables" `Quick test_unreadable_target
        ] )
    ]
;;
