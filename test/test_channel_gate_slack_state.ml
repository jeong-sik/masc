(* The Slack connector's status is the sum of the Keeper apps
   ({!Slack_apps}), and "connected" means one thing. A Keeper
   reaches Slack only through its own app, so a Keeper without one is
   unreachable, with the reason typed. *)

open Alcotest
open Masc
module State = Channel_gate_slack_state
module U = Yojson.Safe.Util

(* A private base path so no test touches an operator's real
   .masc/connectors/slack. *)
let with_temp_base f =
  let base_path =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf
         "masc-slack-state-%d-%d"
         (Unix.getpid ())
         (Random.bits ()))
  in
  Masc_test_deps.with_workspace base_path f
;;

let status_of f =
  with_temp_base (fun () ->
    State.clear_startup_error ();
    Fun.protect ~finally:State.clear_startup_error (fun () -> f (State.status_json ())))
;;

let string_field status key = status |> U.member key |> U.to_string
let bool_field status key = status |> U.member key |> U.to_bool

let sol_bot : Slack_app.bot_identity =
  { bot_user_id = "USOL"; team_id = "TSOL"; bot_app_id = "ASOL"
  ; bot_name = Some "sol-bot"; team_name = Some "Sol Labs" }

(* The app table with [apps], Slack enabled, and no startup error; reset
   afterwards. *)
let with_apps apps f =
  with_temp_base (fun () ->
    let previous = Env_config_slack.connector_state () in
    Env_config_slack.configure_connector Env_config_slack.Enabled;
    State.clear_startup_error ();
    Slack_apps.set_keeper_apps ~folder_problems:[] apps;
    Fun.protect
      ~finally:(fun () ->
        Env_config_slack.configure_connector previous;
        State.clear_startup_error ();
        Slack_apps.set_keeper_apps ~folder_problems:[] [])
      f)
;;

let open_sol () =
  match Slack_apps.claim_keeper_hello ~keeper_name:"sol" ~bot:sol_bot ~app_id:(Some "ASOL") with
  | Ok () -> ()
  | Error _ -> fail "expected hello claim to open sol"
;;

let test_no_keeper_app_is_not_available () =
  with_apps [] (fun () ->
    let status = State.status_json () in
    check bool "not available" false (bool_field status "available");
    check bool "not connected" false (bool_field status "connected");
    check string "offline" "offline" (string_field status "status");
    check string "no error" "" (string_field status "error"))
;;

(* RFC slack-reaches-a-keeper-only-through-its-own-app §6: the status has
   the connector's fields and one row per Keeper app, and nothing else: no
   token presence, no credential source and no binding row. *)
let test_status_json_has_only_keeper_app_fields () =
  with_apps [ "sol", Slack_apps.Starting { bot_token = "xoxb-sol" } ] (fun () ->
    open_sol ();
    let keys json = U.keys json |> List.sort String.compare in
    let status_keys =
      [ "available"; "capabilities"; "channel"; "config_state"; "connected"; "enabled"
      ; "error"; "gateway_state"; "pid"; "slack_apps"; "status"; "status_source"
      ; "trigger_policy"; "updated_at"; "workspace_ids" ]
    in
    check (list string) "status_json keys" status_keys (keys (State.status_json ()));
    check (list string) "connector_json keys"
      (List.sort String.compare ("connector_id" :: "display_name" :: status_keys))
      (keys (State.connector_json ()));
    check (list string) "slack_apps keys" [ "apps"; "folder_error"; "stray_files" ]
      (keys (State.status_json () |> U.member "slack_apps"));
    List.iter
      (fun row ->
         check (list string) "app row keys"
           [ "bot_name"; "bot_user_id"; "connected"; "error"; "gateway_state"
           ; "granted_scopes"; "keeper_name"; "phase"; "workspace_id"; "workspace_name" ]
           (keys row))
      (State.status_json () |> U.member "slack_apps" |> U.member "apps" |> U.to_list))
;;

let test_keeper_app_only_server_is_available_and_lists_app_rows () =
  with_temp_base (fun () ->
    State.clear_startup_error ();
    Slack_apps.set_keeper_apps
      ~folder_problems:[ Slack_apps.Stray_file "ghost.toml" ]
      [ "sol", Slack_apps.Starting { bot_token = "xoxb-sol" }
      ; "luna", Slack_apps.Not_starting (Slack_app.Missing_token Slack_app.Bot_token)
      ];
    Fun.protect
      ~finally:(fun () ->
        State.clear_startup_error ();
        Slack_apps.set_keeper_apps ~folder_problems:[] [])
      (fun () ->
         open_sol ();
         Slack_apps.set_connection ~keeper_name:"sol" Slack_gateway_state.Connected;
         let status = State.status_json () in
         check bool "available with an open Keeper app" true (bool_field status "available");
         check bool "connected mirrors the connected Keeper app" true
           (bool_field status "connected");
         check bool "State.connected agrees with status_json" true (State.connected ());
         check string "status is connected" "connected" (string_field status "status");
         check (list string) "the open apps' workspaces" [ "TSOL" ]
           (status |> U.member "workspace_ids" |> U.to_list |> List.map U.to_string);
         let slack_apps = status |> U.member "slack_apps" in
         let apps = slack_apps |> U.member "apps" |> U.to_list in
         check int "one row per Keeper app" 2 (List.length apps);
         let luna_row = List.nth apps 0 in
         check string "luna keeper" "luna" (luna_row |> U.member "keeper_name" |> U.to_string);
         check string "luna phase" "refused" (luna_row |> U.member "phase" |> U.to_string);
         check string "luna says why" "the app file has no bot_token"
           (luna_row |> U.member "error" |> U.to_string);
         let sol_row = List.nth apps 1 in
         check string "sol phase" "open" (sol_row |> U.member "phase" |> U.to_string);
         check bool "sol connected" true (sol_row |> U.member "connected" |> U.to_bool);
         check string "sol bot_user_id" "USOL" (sol_row |> U.member "bot_user_id" |> U.to_string);
         check string "sol workspace_id" "TSOL"
           (sol_row |> U.member "workspace_id" |> U.to_string);
         check string "sol bot_name" "sol-bot" (sol_row |> U.member "bot_name" |> U.to_string);
         check string "sol workspace_name" "Sol Labs"
           (sol_row |> U.member "workspace_name" |> U.to_string);
         check (list string) "stray_files listed" [ "ghost.toml" ]
           (slack_apps |> U.member "stray_files" |> U.to_list |> List.map U.to_string)))
;;

let test_connected_field_mirrors_registry_export () =
  with_apps [ "sol", Slack_apps.Starting { bot_token = "xoxb-sol" } ] (fun () ->
    check bool "agree before hello" (State.connected ())
      (bool_field (State.status_json ()) "connected");
    open_sol ();
    Slack_apps.set_connection ~keeper_name:"sol" Slack_gateway_state.Connected;
    check bool "agree while connected" (State.connected ())
      (bool_field (State.status_json ()) "connected");
    Slack_apps.set_connection ~keeper_name:"sol"
      (Slack_gateway_state.Reconnect_pending { backoff_until_mono = 0.0; reason = "refresh" });
    check bool "agree while reconnecting" (State.connected ())
      (bool_field (State.status_json ()) "connected"))
;;

let test_startup_error_still_offline_with_reason () =
  with_apps [ "sol", Slack_apps.Starting { bot_token = "xoxb-sol" } ] (fun () ->
    open_sol ();
    State.record_startup_error "invalid Slack trigger policy";
    let status = State.status_json () in
    check bool "not available" false (bool_field status "available");
    check string "status" "offline" (string_field status "status");
    check string "startup error is the whole message" "invalid Slack trigger policy"
      (string_field status "error"))
;;

(* RFC slack-reaches-a-keeper-only-through-its-own-app §6: the connector's
   startup failure lives on the connector, and still refuses a Keeper app's
   token. *)
let test_a_startup_failure_refuses_keeper_app_tokens () =
  with_apps [ "sol", Slack_apps.Starting { bot_token = "xoxb-sol" } ] (fun () ->
    open_sol ();
    let open_bot () = Option.is_some (Slack_apps.open_keeper_bot ~keeper_name:"sol") in
    check bool "verified bot is available" true (open_bot ());
    let permit token =
      Slack_apps.permits_delivery ~keeper_name:"sol" ~token
        (fun ~app_workspace -> String.equal app_workspace sol_bot.team_id)
    in
    check bool "a stale token cannot deliver" false (permit "old-token");
    check bool "the current app's token can deliver" true (permit "xoxb-sol");
    Env_config_slack.configure_connector Env_config_slack.Disabled;
    check bool "disabled connector hides the open bot" false (open_bot ());
    Env_config_slack.configure_connector (Env_config_slack.Invalid_configuration "invalid fixture");
    check bool "invalid configuration hides the open bot" false (open_bot ());
    Env_config_slack.configure_connector Env_config_slack.Enabled;
    check bool "the same bot is available again" true (open_bot ());
    check (result string string) "an open app gives its token" (Ok "xoxb-sol")
      (Slack_apps.bot_token_for ~keeper_name:"sol"
       |> Result.map_error Slack_app.token_error_to_string);
    State.record_startup_error "invalid Slack trigger policy";
    check (option string) "the connector keeps the failure" (Some "invalid Slack trigger policy")
      (Slack_apps.startup_error ());
    (match Slack_apps.bot_token_for ~keeper_name:"sol" with
     | Error (Slack_app.Slack_config_invalid _) -> ()
     | Ok _ -> fail "a startup failure gave out a Keeper app's token"
     | Error (Slack_app.Slack_disabled | Slack_app.App_unreachable _) ->
       fail "expected Slack_config_invalid");
    check bool "a startup error hides the open bot" false (open_bot ());
    check bool "a startup failure suspends delivery" false (permit "xoxb-sol"))
;;

let test_installation_changes () =
  with_apps [] (fun () ->
    Eio_main.run @@ fun _ ->
    Eio.Switch.run @@ fun sw ->
    let heard = ref 0 in
    Eio.Fiber.fork_daemon ~sw (fun () ->
      Slack_apps.watch_installations (fun () -> incr heard));
    let change label ~expected write =
      let before = !heard in
      write ();
      check int "a writer never calls the reader" before !heard;
      Eio.Fiber.yield ();
      check int label (if expected then before + 1 else before) !heard
    in
    let keeper_name = "sol" in
    let install () =
      Slack_apps.upsert_keeper_app ~keeper_name (Slack_apps.Starting { bot_token = "xoxb-sol" })
    in
    change "installed" ~expected:true install;
    change "hello opens an app" ~expected:true open_sol;
    change "same app reconnects" ~expected:false (fun () ->
      Slack_apps.set_connection ~keeper_name Disconnected;
      Slack_apps.set_connection ~keeper_name Connected);
    change "scope observation" ~expected:false (fun () ->
      Slack_apps.set_granted_scopes ~keeper_name (Some ["chat:write"]));
    change "startup error hides the app" ~expected:true (fun () ->
      Slack_apps.set_startup_error (Some "unavailable"));
    change "startup recovers" ~expected:true (fun () -> Slack_apps.set_startup_error None);
    let close () = Slack_apps.set_connection ~keeper_name (Failed Slack_app.Gateway_unavailable) in
    change "failure closes the app" ~expected:true close;
    change "reinstallation opens the app" ~expected:true (fun () -> install (); open_sol ());
    change "a rapid close and reopen still refreshes readers" ~expected:true (fun () ->
      close (); install (); open_sol ());
    change "app removed" ~expected:true (fun () -> Slack_apps.remove_keeper_app ~keeper_name))
;;

(* A startup error decides availability, so a change of it tells readers and a
   repeat does not (RFC-0480 §3.4). *)
let test_a_changed_startup_error_announces_once () =
  let heard = ref 0 in
  Gate_connector_announce.install (fun ~connector_id ->
    if String.equal connector_id Channel_gate_slack_state.connector_id then incr heard);
  Fun.protect
    ~finally:(fun () ->
      Channel_gate_slack_state.clear_startup_error ();
      Gate_connector_announce.install (fun ~connector_id:_ -> ()))
  @@ fun () ->
  Channel_gate_slack_state.clear_startup_error ();
  let before = !heard in
  Channel_gate_slack_state.record_startup_error "fixture: app token missing";
  check int "a new startup error announces" (before + 1) !heard;
  Channel_gate_slack_state.record_startup_error "fixture: app token missing";
  check int "the same error again announces nothing" (before + 1) !heard;
  Channel_gate_slack_state.clear_startup_error ();
  check int "clearing it announces" (before + 2) !heard

let reach_label = function
  | State.Through_own_app { team_id } -> "through own app " ^ team_id
  | State.Unreachable Slack_app.No_app_file -> "no app file"
  | State.Unreachable (Slack_app.App_not_started refusal) ->
    "not started: " ^ Slack_app.refusal_to_string refusal
  | State.Unreachable Slack_app.App_verifying -> "verifying"
  | State.Unreachable (Slack_app.App_closed reason) ->
    "closed: " ^ Slack_app.close_reason_to_string reason

let test_of_keeper_reach_tracks_own_app_lifecycle () =
  with_apps [] (fun () ->
    Slack_apps.begin_keeper_app_load ();
    check string "every Keeper waits while discovery is pending" "verifying"
      (reach_label (State.of_keeper ~keeper_name:"sol"));
    Slack_apps.set_keeper_apps ~folder_problems:[]
      [ "sol", Slack_apps.Starting { bot_token = "xoxb-sol" }
      ; "luna", Slack_apps.Not_starting (Slack_app.Missing_token Slack_app.Bot_token)
      ];
    check string "a started app verifies first" "verifying"
      (reach_label (State.of_keeper ~keeper_name:"sol"));
    open_sol ();
    check string "an open app is the Keeper's way to Slack" "through own app TSOL"
      (reach_label (State.of_keeper ~keeper_name:"sol"));
    check string "an app that did not start says why" "not started: the app file has no bot_token"
      (reach_label (State.of_keeper ~keeper_name:"luna"));
    Slack_apps.set_connection ~keeper_name:"sol"
      (Slack_gateway_state.Failed Slack_app.Gateway_unavailable);
    check string "a closed app reaches nothing"
      ("closed: " ^ Slack_app.close_reason_to_string Slack_app.Gateway_unavailable)
      (reach_label (State.of_keeper ~keeper_name:"sol")))
;;

(* RFC slack-reaches-a-keeper-only-through-its-own-app §6. *)
let test_a_keeper_without_an_app_file_is_unreachable () =
  with_apps [ "sol", Slack_apps.Starting { bot_token = "xoxb-sol" } ] (fun () ->
    open_sol ();
    check string "a Keeper with no app file" "no app file"
      (reach_label (State.of_keeper ~keeper_name:"nobody"));
    (match Slack_apps.bot_token_for ~keeper_name:"nobody" with
     | Error (Slack_app.App_unreachable Slack_app.No_app_file) -> ()
     | Ok _ -> fail "another Keeper's token stood in"
     | Error
         ( Slack_app.Slack_disabled | Slack_app.Slack_config_invalid _
         | Slack_app.App_unreachable
             (Slack_app.App_not_started _ | Slack_app.App_verifying | Slack_app.App_closed _) ) ->
       fail "expected App_unreachable No_app_file"))
;;

let sol_gateway_state () =
  (Slack_apps.snapshot ()).keepers
  |> List.find_map (fun (k : Slack_apps.keeper_app_snapshot) ->
    if String.equal k.keeper_name "sol" then Some k.gateway_state else None)

let test_keeper_app_rows_track_hello_and_closed_state () =
  with_apps [ "sol", Slack_apps.Starting { bot_token = "xoxb-sol" }
            ; "terra", Slack_apps.Starting { bot_token = "xoxb-terra" } ]
    (fun () ->
       let sol_row () =
         State.status_json () |> U.member "slack_apps" |> U.member "apps" |> U.to_list
         |> List.find (fun row -> U.member "keeper_name" row = `String "sol")
       in
       Slack_apps.set_connection ~keeper_name:"sol"
         (Slack_gateway_state.Reconnect_pending
            { backoff_until_mono = 0.0; reason = "ratelimited" });
       check string "verifying before the first hello" "verifying"
         (sol_row () |> U.member "phase" |> U.to_string);
       check (option string) "the reconnect reason shows while verifying" (Some "ratelimited")
         (sol_row () |> U.member "error" |> U.to_string_option);
       Slack_apps.set_connection ~keeper_name:"sol"
         (Slack_gateway_state.Reconnect_pending { backoff_until_mono = 0.0; reason = "   " });
       check (option string) "a blank reason is no reason" None
         (sol_row () |> U.member "error" |> U.to_string_option);
       open_sol ();
       check string "the hello opens it connected" "connected"
         (sol_row () |> U.member "gateway_state" |> U.to_string);
       let terra_bot = { sol_bot with Slack_app.bot_user_id = "UTERRA" } in
       ignore
         (Slack_apps.claim_keeper_hello ~keeper_name:"terra" ~bot:terra_bot
            ~app_id:(Some "ASOL")
          : (unit, Slack_app.identity_rejection) result);
       check string "another Keeper's hello on the same app closes it" "closed"
         (sol_row () |> U.member "phase" |> U.to_string);
       check string "a closed app's gateway_state is failed" "failed"
         (sol_row () |> U.member "gateway_state" |> U.to_string);
       Slack_apps.begin_keeper_app_load ();
       check bool "begin_keeper_app_load clears every Keeper app" true
         (Option.is_none (sol_gateway_state ())))
;;

let test_upsert_and_remove_keeper_app_announces_and_resets_stale_state () =
  let heard = ref 0 in
  Gate_connector_announce.install (fun ~connector_id ->
    if String.equal connector_id Channel_gate_slack_state.connector_id then incr heard);
  Fun.protect
    ~finally:(fun () -> Gate_connector_announce.install (fun ~connector_id:_ -> ()))
    (fun () ->
       with_apps [ "sol", Slack_apps.Starting { bot_token = "xoxb-sol-old" } ] (fun () ->
         Slack_apps.set_connection ~keeper_name:"sol"
           (Slack_gateway_state.Failed Slack_app.Gateway_unavailable);
         let before_upsert = !heard in
         Slack_apps.upsert_keeper_app ~keeper_name:"sol"
           (Slack_apps.Starting { bot_token = "xoxb-sol-new" });
         check int "upsert announces connector change" (before_upsert + 1) !heard;
         (match Slack_apps.keeper_app ~keeper_name:"sol" with
          | Some (Slack_app.Started Slack_app.Verifying) -> ()
          | _ -> fail "expected upsert to reset keeper app entry to Verifying");
         (match sol_gateway_state () with
          | Some Slack_gateway_state.Disconnected -> ()
          | _ -> fail "expected upsert to reset stale Failed connection to Disconnected");
         check string "a new app verifies" "verifying"
           (reach_label (State.of_keeper ~keeper_name:"sol"));
         check (option string) "duplicate bot token detected for another keeper" (Some "sol")
           (Slack_apps.duplicate_bot_token_owner ~except_keeper:"luna"
              ~bot_token:"xoxb-sol-new" ());
         check (option string) "self rotation is not flagged as duplicate" None
           (Slack_apps.duplicate_bot_token_owner ~except_keeper:"sol"
              ~bot_token:"xoxb-sol-new" ());
         let before_remove = !heard in
         Slack_apps.remove_keeper_app ~keeper_name:"sol";
         check int "remove announces connector change" (before_remove + 1) !heard;
         check bool "keeper entry removed" true
           (Option.is_none (Slack_apps.keeper_app ~keeper_name:"sol"));
         check string "the Keeper no longer reaches Slack" "no app file"
           (reach_label (State.of_keeper ~keeper_name:"sol"));
         Slack_apps.remove_keeper_app ~keeper_name:"sol";
         check int "second remove does not announce again" (before_remove + 1) !heard))
;;

let with_app_directory f =
  let base_path =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc-slack-app-crud-%d-%d" (Unix.getpid ()) (Random.bits ()))
  in
  Unix.mkdir base_path 0o755;
  let rec rm_rf path =
    match Unix.lstat path with
    | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()
    | st ->
      if st.Unix.st_kind = Unix.S_DIR then (
        Sys.readdir path |> Array.iter (fun name -> rm_rf (Filename.concat path name));
        Unix.rmdir path)
      else Unix.unlink path
  in
  Fun.protect
    ~finally:(fun () ->
      Slack_apps.set_keeper_apps ~folder_problems:[] [];
      rm_rf base_path)
    (fun () -> f base_path)

let app_config base_path : Workspace_utils.config =
  { base_path; workspace_path = base_path; lock_expiry_minutes = 2
  ; backend_config = Workspace_utils.backend_config_for base_path
  ; backend = Workspace_utils.Memory (Backend.Memory.create ()) }

let test_write_and_delete_keeper_app_file_0600_and_redaction () =
  with_app_directory (fun base_path ->
       let app_token = "xapp-1-secret-atomic-test" in
       let bot_token = "xoxb-" ^ "secret-atomic-test" in
       (match
          Server_slack_keeper_apps.write_app_file ~base_path ~keeper_name:"sol" ~app_id:"ASOL"
            ~app_token ~bot_token
        with
        | Ok () -> ()
        | Error err ->
          fail ("write_app_file failed: " ^ Server_slack_keeper_apps.write_error_to_string err));
       let dir = Slack_apps.apps_dir ~base_path in
       let path = Slack_apps.app_file ~base_path ~keeper_name:"sol" in
       let dir_perm = (Unix.lstat dir).Unix.st_perm land 0o777 in
       let file_perm = (Unix.lstat path).Unix.st_perm land 0o777 in
       check int "apps dir is 0o700" 0o700 dir_perm;
       check int "app file is 0o600" 0o600 file_perm;
       (match Server_slack_keeper_apps.read_app_file path with
        | Ok { Server_slack_keeper_apps.app_token = a; bot_token = b } ->
          check string "read back app_token" app_token a;
          check string "read back bot_token" bot_token b
        | Error _ -> fail "expected written app file to parse cleanly");
       let redaction =
         Masc.Keeper_secret_redaction.snapshot ~base_path ~keeper_name:"other"
       in
       let redacted =
         Masc.Keeper_secret_redaction.redact_text redaction
           (Printf.sprintf "leaked %s and %s" app_token bot_token)
       in
       check string "newly written app file tokens are immediately redacted"
         "leaked [REDACTED] and [REDACTED]" redacted;
       (match
          Server_slack_keeper_apps.check_files ~base_path ~except_keeper:"luna"
            { Server_slack_keeper_apps.app_token; bot_token = "xoxb-" ^ "other-unique" }
        with
        | Ok (Token_conflict "sol") -> ()
        | Ok (Token_conflict _ | Other_reservations _) | Error _ ->
          fail "expected duplicate app_token on disk to name sol");
       (match
          Server_slack_keeper_apps.check_files ~base_path ~except_keeper:"sol"
            { Server_slack_keeper_apps.app_token; bot_token }
        with
        | Ok (Other_reservations []) -> ()
        | Ok (Token_conflict _ | Other_reservations (_ :: _)) | Error _ ->
          fail "expected same keeper rotation to not conflict with itself");
       (match
          Server_slack_keeper_apps.check_files ~base_path ~except_keeper:"luna"
            { app_token = "rotated-app"; bot_token = "rotated-bot" }
        with
        | Ok (Other_reservations [ "sol", "ASOL" ]) -> ()
        | Ok (Token_conflict _ | Other_reservations _) | Error _ ->
          fail "saved app ID must survive both tokens rotating");
       let config = app_config base_path in
       let remove keeper_name =
         Server_slack_keeper_apps.delete_app_file ~config ~keeper_name ~removal:Orphan_only
       in
       let unsafe name = check bool ("refuse " ^ name) true (remove name = Ok false) in
       let write_file name contents =
         Out_channel.with_open_bin (Filename.concat dir name) (fun oc -> output_string oc contents)
       in
       write_file "unknown.toml" "unrelated = true";
       Unix.symlink path (Filename.concat dir "link.toml");
       Unix.mkfifo (Filename.concat dir "pipe.toml") 0o600;
       Unix.mkdir (Filename.concat dir "folder.toml") 0o700;
       List.iter unsafe [ "Sol"; "../sol"; "."; ".."; "link"; "pipe"; "folder"; "unknown" ];
       check bool "links and FIFOs do not interfere with token rotation" true
         (Server_slack_keeper_apps.check_files ~base_path ~except_keeper:"sol" { app_token; bot_token }
          = Ok (Other_reservations []));
       check bool "unrecognized file still present" true (Sys.file_exists (Filename.concat dir "unknown.toml"));
       check bool "symlink still present" true ((Unix.lstat (Filename.concat dir "link.toml")).st_kind = Unix.S_LNK);
       check bool "real file still present" true (Sys.file_exists path);
       (match remove "sol" with
        | Ok true -> ()
        | Ok false -> fail "expected delete_app_file to report removal"
        | Error _ -> fail "delete_app_file failed");
       check bool "app file removed from disk" false (Sys.file_exists path);
       (match remove "sol" with
        | Ok false -> ()
        | Ok true -> fail "expected second delete_app_file to report absent"
        | Error _ -> fail "second delete_app_file failed"))

let test_orphan_inventory_uses_declared_keeper_names () =
  with_app_directory @@ fun base_path ->
  let config = app_config base_path in
  let module Apps = Server_slack_keeper_apps in
  let keeper_name = "ghost" in
  Apps.write_app_file ~base_path ~keeper_name ~app_id:"A" ~app_token:"xapp-fixture"
    ~bot_token:"xoxb-fixture" |> Result.get_ok;
  let orphans () = Apps.orphan_apps ~config |> Result.get_ok in
  let files = orphans () in
  check (list (pair string string)) "canonical orphan" [ "ghost", "ghost.toml" ] files;
  let stale_request () = Apps.delete_app_file ~config ~keeper_name ~removal:Orphan_only in
  let lease =
    Keeper_lifecycle_reservation.acquire ~base_path ~keeper_name ~purpose:Configuration_removal
    |> Result.get_ok
  in
  Fun.protect
    ~finally:(fun () -> ignore (Keeper_lifecycle_reservation.release lease))
    (fun () -> check bool "reserved lifecycle refuses cleanup" true
       (stale_request () = Error Apps.Keeper_conflict));
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  Fs_compat.mkdir_p keepers_dir;
  Out_channel.with_open_bin (Filename.concat keepers_dir "ghost.toml") (fun out ->
    output_string out "[keeper]\ninstructions = \"restored\"\n");
  check (list (pair string string)) "TOML-only Keeper is no longer an orphan" [] (orphans ());
  check bool "restored Keeper keeps the app" true (stale_request () = Error Apps.Keeper_conflict);
  let loaded = Apps.load ~config |> Result.get_ok in
  check (list (pair string string)) "one discovery snapshot includes its reservation"
    [ keeper_name, "A" ] loaded.reservations;
  Slack_apps.set_keeper_apps ~folder_problems:[ Stray_file "ghost.toml"; Stray_file "other" ] [];
  Slack_apps.remove_keeper_app ~keeper_name;
  check (list string) "clears only the removed file's warning" [ "other" ]
    (Slack_apps.snapshot ()).stray_files

let test_gateway_enabled_tracks_connector_state () =
  let previous = Env_config_slack.connector_state () in
  let check_config_state label json ~expected_state ~expected_reason =
    let cs = json |> U.member "config_state" in
    check string (label ^ " config_state.state") expected_state
      (cs |> U.member "state" |> U.to_string);
    match expected_reason with
    | None ->
      check bool (label ^ " config_state has no reason") true
        (U.member "reason" cs = `Null)
    | Some expected ->
      check string (label ^ " config_state.reason") expected
        (cs |> U.member "reason" |> U.to_string)
  in
      Fun.protect
        ~finally:(fun () ->
          Env_config_slack.configure_connector previous;
          State.clear_startup_error ())
        (fun () ->
           status_of (fun _ ->
             Env_config_slack.configure_connector Env_config_slack.Enabled;
             let status = State.status_json () in
             let connector = State.connector_json () in
             check bool "status_json emits enabled=true when Enabled" true
               (bool_field status "enabled");
             check bool "connector_json emits enabled=true when Enabled" true
               (bool_field connector "enabled");
             check_config_state "status Enabled" status
               ~expected_state:"enabled" ~expected_reason:None;
             check_config_state "connector Enabled" connector
               ~expected_state:"enabled" ~expected_reason:None;
             Env_config_slack.configure_connector Env_config_slack.Disabled;
             let status = State.status_json () in
             let connector = State.connector_json () in
             check bool "status_json emits enabled=false when Disabled" false
               (bool_field status "enabled");
             check bool "connector_json emits enabled=false when Disabled" false
               (bool_field connector "enabled");
             check_config_state "status Disabled" status
               ~expected_state:"disabled" ~expected_reason:None;
             check_config_state "connector Disabled" connector
               ~expected_state:"disabled" ~expected_reason:None;
             (* Stdio path: Invalid_configuration without a recorded startup error. *)
             Env_config_slack.configure_connector
               (Env_config_slack.Invalid_configuration "slack.enabled must be a boolean");
             let status = State.status_json () in
             let connector = State.connector_json () in
             check bool "status_json emits enabled=false when Invalid_configuration" false
               (bool_field status "enabled");
             check_config_state "status Invalid_configuration (stdio)" status
               ~expected_state:"invalid"
               ~expected_reason:(Some "slack.enabled must be a boolean");
             check_config_state "connector Invalid_configuration (stdio)" connector
               ~expected_state:"invalid"
               ~expected_reason:(Some "slack.enabled must be a boolean");
             (* Startup path: Invalid_configuration also records startup_error,
                and config_state stays invalid. *)
             State.record_startup_error "slack.enabled must be a boolean";
             let status = State.status_json () in
             check_config_state "status Invalid_configuration (startup)" status
               ~expected_state:"invalid"
               ~expected_reason:(Some "slack.enabled must be a boolean");
             (* Trigger-policy rejection with Enabled config. *)
             Env_config_slack.configure_connector Env_config_slack.Enabled;
             State.record_startup_error "invalid Slack trigger policy";
             let status = State.status_json () in
             check bool "trigger-policy rejection keeps enabled=true" true
               (bool_field status "enabled");
             check_config_state "status trigger-policy rejection" status
               ~expected_state:"invalid"
               ~expected_reason:(Some "invalid Slack trigger policy")))
;;

let test_connector_credentials_store_0600_redaction_and_no_echo () =
  let base_path =
    let p = Filename.temp_file "connector-creds-test-" "" in
    Sys.remove p;
    Unix.mkdir p 0o700;
    p
  in
  let rec rm_rf path =
    if Sys.file_exists path then
      if Sys.is_directory path then (
        Array.iter (fun n -> rm_rf (Filename.concat path n)) (Sys.readdir path);
        Unix.rmdir path)
      else Sys.remove path
  in
  let prev_slack_state = Env_config_slack.connector_state () in
  let prev_discord_state = Env_config_discord.connector_state () in
  let prev_telegram_state = Env_config_telegram.connector_state () in
  let prev_imessage_state = Env_config_imessage.connector_state () in
  let prev_imessage_cfg = Env_config_imessage.runtime_config () in
  Fun.protect
    ~finally:(fun () ->
      Env_config_slack.configure_connector prev_slack_state;
      Env_config_discord.configure_connector prev_discord_state;
      Env_config_discord.configure_file_token None;
      Env_config_telegram.configure_connector prev_telegram_state;
      Env_config_telegram.configure_file_token None;
      Env_config_imessage.configure_connector prev_imessage_state;
      Env_config_imessage.configure_runtime_config prev_imessage_cfg;
      Slack_apps.set_keeper_apps ~folder_problems:[] [];
      rm_rf base_path)
    (fun () ->
       Env_config_slack.configure_connector Env_config_slack.Enabled;
       Env_config_discord.configure_connector Env_config_discord.Enabled;
       Env_config_telegram.configure_connector Env_config_telegram.Enabled;
       Env_config_imessage.configure_connector Env_config_imessage.Enabled;
       let discord_tok = "discord-secret-fixture-123456" in
       let telegram_tok = "987654:telegram-secret-fixture-abcdef" in
       (match
          Server_connector_credentials.write_discord_bot_token ~base_path ~bot_token:discord_tok
        with
        | Ok () -> ()
        | Error err ->
          fail ("write_discord_bot_token failed: "
                ^ Server_connector_credentials.write_error_to_string err));
       (match
          Server_connector_credentials.write_telegram_bot_token ~base_path ~bot_token:telegram_tok
        with
        | Ok () -> ()
        | Error err ->
          fail ("write_telegram_bot_token failed: "
                ^ Server_connector_credentials.write_error_to_string err));
       List.iter
         (fun file ->
            let dir = Filename.dirname file in
            check int (dir ^ " is 0o700") 0o700 ((Unix.lstat dir).Unix.st_perm land 0o777);
            check int (file ^ " is 0o600") 0o600 ((Unix.lstat file).Unix.st_perm land 0o777))
         [ Server_connector_credentials.discord_credentials_file ~base_path
         ; Server_connector_credentials.telegram_credentials_file ~base_path
         ];
       check (result (option string) string) "discord read back" (Ok (Some discord_tok))
         (Server_connector_credentials.read_discord_bot_token ~base_path);
       check (option string) "Env_config_discord reads file token" (Some discord_tok)
         (Env_config_discord.bot_token_opt ());
       check (result (option string) string) "telegram read back" (Ok (Some telegram_tok))
         (Server_connector_credentials.read_telegram_bot_token ~base_path);
       check (option string) "Env_config_telegram reads file token" (Some telegram_tok)
         (Env_config_telegram.bot_token_opt ());
       let redaction =
         Masc.Keeper_secret_redaction.snapshot ~base_path ~keeper_name:"other"
       in
       let redacted =
         Masc.Keeper_secret_redaction.redact_text redaction
           (Printf.sprintf "d=%s t=%s" discord_tok telegram_tok)
       in
       check string "all 0600 connector credential files are redacted"
         "d=[REDACTED] t=[REDACTED]" redacted;
       let bad_discord_path = Server_connector_credentials.discord_credentials_file ~base_path in
       let raw_secret = "super-secret-unparseable-token-999" in
       let oc = open_out_bin bad_discord_path in
       Fun.protect ~finally:(fun () -> close_out oc) (fun () -> output_string oc raw_secret);
       (match Server_connector_credentials.read_discord_bot_token ~base_path with
        | Ok _ -> fail "expected corrupt credentials.toml to fail parsing"
        | Error detail ->
          let contains_substr ~needle s =
            let n = String.length needle and h = String.length s in
            let rec at i =
              i + n <= h && (String.equal (String.sub s i n) needle || at (i + 1))
            in
            n = 0 || at 0
          in
          check bool "parse error never echoes raw token" false
            (contains_substr ~needle:raw_secret detail));
       check (result bool string) "first delete removes file" (Ok true)
         (Server_connector_credentials.delete_discord_bot_token ~base_path);
       check (result bool string) "second delete ignores ENOENT" (Ok false)
         (Server_connector_credentials.delete_discord_bot_token ~base_path);
       check (result bool string) "telegram delete removes file" (Ok true)
         (Server_connector_credentials.delete_telegram_bot_token ~base_path);
       (* iMessage runtime.toml parser rejects control chars consistently with HTTP route. *)
       let bad_imessage_toml =
         Otoml.Parser.from_string "[imessage]\nchat_db_path = \"/tmp/bad\\npath\"\n"
       in
       check bool "parse_imessage_runtime_config rejects newline in chat_db_path" true
         (Result.is_error
            (Server_connector_credentials.parse_imessage_runtime_config bad_imessage_toml));
       (* iMessage connector_json masks self_chat_guid PII and exposes self_chat_guid_configured. *)
       let prev_im_cfg = Env_config_imessage.runtime_config () in
       let raw_guid = "iMessage;-;+821077776666" in
       Fun.protect
         ~finally:(fun () -> Env_config_imessage.configure_runtime_config prev_im_cfg)
         (fun () ->
            Env_config_imessage.configure_runtime_config
              { Env_config_imessage.empty_runtime_config with
                self_chat_guid = Some raw_guid
              };
            (* The iMessage connector reads its binding file under the global
               base path, which is not this test's base path. *)
            let json_str =
              Masc_test_deps.with_workspace base_path (fun () ->
                Yojson.Safe.to_string (Channel_gate_imessage_state.connector_json ()))
            in
            let contains_substr ~needle s =
              let n = String.length needle and h = String.length s in
              let rec at i =
                i + n <= h && (String.equal (String.sub s i n) needle || at (i + 1))
              in
              n = 0 || at 0
            in
            check bool "imessage connector_json masks raw self_chat_guid" false
              (contains_substr ~needle:"+821077776666" json_str);
            check bool "imessage connector_json sets self_chat_guid_configured=true" true
              (contains_substr ~needle:"\"self_chat_guid_configured\":true" json_str)))
;;

(* RFC a-slack-app-shows-the-scopes-it-lacks-and-learns-its-channel-names D1:
   the scopes Slack names in the auth.test answer reach the app's row, a
   closed app keeps them, an answer without the header leaves them unknown,
   and a new token starts with none. *)
let test_an_app_row_carries_the_scopes_slack_named () =
      with_temp_base (fun () ->
        State.clear_startup_error ();
        Slack_apps.set_keeper_apps ~folder_problems:[]
          [ "sol", Slack_apps.Starting { bot_token = "xoxb-sol" } ];
        Fun.protect
          ~finally:(fun () -> Slack_apps.set_keeper_apps ~folder_problems:[] [])
          (fun () ->
             let answered headers =
               match
                 Slack_rest_client.parse_auth_test_response ~status:200 ~headers
                   ~body:{|{"ok":true,"user_id":"USOL","team_id":"TSOL","bot_id":"BSOL"}|}
               with
               | Ok auth -> auth.Slack_rest_client.granted_scopes
               | Error _ -> fail "expected auth.test to answer"
             in
             let sol_row () =
               State.status_json ()
               |> U.member "slack_apps" |> U.member "apps" |> U.to_list
               |> List.find (fun row -> U.member "keeper_name" row = `String "sol")
             in
             let scopes_of row =
               row |> U.member "granted_scopes" |> U.to_list |> List.map U.to_string
             in
             check bool "an app that has not opened shows no scopes" true
               (U.member "granted_scopes" (sol_row ()) = `Null);
             Slack_apps.set_granted_scopes ~keeper_name:"sol"
               (answered [ "X-OAuth-Scopes", "chat:write, channels:read,," ]);
             check (list string) "the scopes Slack named, in its order"
               [ "chat:write"; "channels:read" ] (scopes_of (sol_row ()));
             Slack_apps.set_connection ~keeper_name:"sol"
               (Slack_gateway_state.Failed Slack_app.Gateway_unavailable);
             check string "the app closed" "closed"
               (sol_row () |> U.member "phase" |> U.to_string);
             check (list string) "a closed app still shows what its token holds"
               [ "chat:write"; "channels:read" ] (scopes_of (sol_row ()));
             check bool "an answer without the header is unknown, not empty" true
               (Option.is_none (answered [ "Content-Type", "application/json" ]));
             Slack_apps.upsert_keeper_app ~keeper_name:"sol"
               (Slack_apps.Starting { bot_token = "xoxb-sol-new" });
             check bool "a new token starts with no scopes" true
               (U.member "granted_scopes" (sol_row ()) = `Null)))

let () =
  run "channel_gate_slack_state"
    [ ( "availability"
      , [ test_case "no Keeper app => offline, no error" `Quick
            test_no_keeper_app_is_not_available
        ; test_case "status JSON has only Keeper app fields" `Quick
            test_status_json_has_only_keeper_app_fields
        ; test_case "keeper-app-only server is available and reports per-app rows" `Quick
            test_keeper_app_only_server_is_available_and_lists_app_rows
        ; test_case "startup error => offline, error preserved" `Quick
            test_startup_error_still_offline_with_reason
        ; test_case "a startup failure refuses Keeper app tokens" `Quick
            test_a_startup_failure_refuses_keeper_app_tokens
        ; test_case "gateway enabled field tracks Env_config_slack.connector_state" `Quick
            test_gateway_enabled_tracks_connector_state
        ; test_case "connector credentials store enforces 0600, redaction and no echo" `Quick
            test_connector_credentials_store_0600_redaction_and_no_echo
        ] )
    ; ( "connected field tracks the registry export"
      , [ test_case "status field mirrors the registry export" `Quick
            test_connected_field_mirrors_registry_export
        ] )
    ; ( "announcements"
      , [ test_case "a changed startup error announces once" `Quick
            test_a_changed_startup_error_announces_once
        ; test_case "installation readers see app changes, including a rapid reopen" `Quick
            test_installation_changes
        ] )
    ; ( "reach"
      , [ test_case "of_keeper tracks own app lifecycle and not-started reason" `Quick
            test_of_keeper_reach_tracks_own_app_lifecycle
        ; test_case "a Keeper without an app file is unreachable" `Quick
            test_a_keeper_without_an_app_file_is_unreachable
        ; test_case "keeper app rows track hello and closed state" `Quick
            test_keeper_app_rows_track_hello_and_closed_state
        ; test_case "upsert and remove keeper app announce and reset stale state" `Quick
            test_upsert_and_remove_keeper_app_announces_and_resets_stale_state
        ; test_case "atomic 0o600 app file write/delete and immediate redaction" `Quick
            test_write_and_delete_keeper_app_file_0600_and_redaction
        ; test_case "orphan app inventory and restoration" `Quick
            test_orphan_inventory_uses_declared_keeper_names
        ; test_case "an app row carries the scopes Slack named" `Quick
            test_an_app_row_carries_the_scopes_slack_named
        ] )
    ]
;;
