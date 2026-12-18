(* masc#29079 — the Slack connector's status must not read healthy while it is
   structurally unable to answer, and "connected" must mean one thing.

   Two defects are pinned here:

   - [available] ignored SLACK_BOT_TOKEN. Slack has two credentials with
     different failure modes: without SLACK_APP_TOKEN the Socket Mode gateway
     never starts, without SLACK_BOT_TOKEN it starts and receives but every
     reply fails for want of a bot token. Only the first was part of the
     verdict, so an operator
     saw a live card for a connector that could not reply.
   - [connected] had two definitions in one module: [status_json] folded
     startup and binding-store health into it, while the
     [Channel_gate_connector.S] export read the socket alone. Routing and the
     dashboard could disagree. *)

open Alcotest
open Masc
module State = Channel_gate_slack_state
module U = Yojson.Safe.Util

external unsetenv : string -> unit = "masc_test_unsetenv"

let with_env key value f =
  let previous = Sys.getenv_opt key in
  Fun.protect
    ~finally:(fun () ->
      match previous with
      | Some previous -> Unix.putenv key previous
      | None -> unsetenv key)
    (fun () ->
      Unix.putenv key value;
      f ())
;;

let without_env key f =
  let previous = Sys.getenv_opt key in
  Fun.protect
    ~finally:(fun () ->
      match previous with
      | Some previous -> Unix.putenv key previous
      | None -> unsetenv key)
    (fun () ->
      unsetenv key;
      f ())
;;

(* A private base path so the binding store reads cleanly and no test touches
   an operator's real .masc/connectors/slack. *)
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

let test_missing_bot_token_is_not_available () =
  with_env "SLACK_APP_TOKEN" "xapp-test" (fun () ->
    without_env "SLACK_BOT_TOKEN" (fun () ->
      status_of (fun status ->
        check bool "app token alone is not availability" false
          (bool_field status "available");
        check bool "app_token_present" true
          (bool_field status "app_token_present");
        check bool "bot_token_present" false
          (bool_field status "bot_token_present");
        check string "status uses connector vocabulary" "offline"
          (string_field status "status");
        (* The operator has to be able to read why. Before masc#29079 this
           field was empty whenever the socket was not in Disconnected. *)
        check bool "error names the missing credential" true
          (let error = string_field status "error" in
           let needle = "SLACK_BOT_TOKEN" in
           let n = String.length needle in
           let rec scan i =
             i + n <= String.length error
             && (String.equal (String.sub error i n) needle || scan (i + 1))
           in
           scan 0))))
;;

(* A server that sets neither shared token does not use the shared app; a
   Keeper-apps-only server, or one without Slack, reports nothing wrong. *)
let test_unused_shared_app_reports_no_error () =
  without_env "SLACK_APP_TOKEN" (fun () ->
    without_env "SLACK_BOT_TOKEN" (fun () ->
      status_of (fun status ->
        check bool "not available" false (bool_field status "available");
        check string "no error" "" (string_field status "error");
        let shared_row =
          status |> U.member "slack_apps" |> U.member "apps" |> U.to_list |> List.hd
        in
        check string "shared row not configured" "not_configured"
          (shared_row |> U.member "phase" |> U.to_string);
        check bool "shared row reports no error" true
          (U.member "error" shared_row = `Null))))
;;

(* One token set means the operator started configuring the shared app, so
   the missing one is named. *)
let test_bot_token_without_app_token_names_the_app_token () =
  without_env "SLACK_APP_TOKEN" (fun () ->
    with_env "SLACK_BOT_TOKEN" "xoxb-test" (fun () ->
      status_of (fun status ->
        check bool "not available" false (bool_field status "available");
        check string "error names the app token" "SLACK_APP_TOKEN is unset or empty"
          (string_field status "error"))))
;;

let test_both_tokens_present_is_available () =
  with_env "SLACK_APP_TOKEN" "xapp-test" (fun () ->
    with_env "SLACK_BOT_TOKEN" "xoxb-test" (fun () ->
      status_of (fun status ->
        check bool "available with both credentials" true
          (bool_field status "available");
        (* No socket runs in this suite, so the transport is honestly down and
           the card reads disconnected rather than offline. *)
        check bool "not connected" false (bool_field status "connected");
        check string "status" "disconnected" (string_field status "status");
        check string "no error to report" "" (string_field status "error"))))
;;

(* Narrow on purpose, and named for what it can actually decide.

   The interesting case for the unified definition is transport-up +
   startup/binding-store-down, where the two old definitions disagreed. This
   test does not reach it: it starts no socket, so the shared app's
   {!Slack_apps} entry stays disconnected. The divergence stays closed by
   construction (one function, [gateway_connected]) rather than by this
   assertion. What this does catch is a status field that stops tracking the
   registry export at all — a hardcoded value, or a fold that ignores the
   transport. *)
let test_connected_field_mirrors_registry_export_when_transport_is_down () =
  with_env "SLACK_APP_TOKEN" "xapp-test" (fun () ->
    with_env "SLACK_BOT_TOKEN" "xoxb-test" (fun () ->
      with_temp_base (fun () ->
        State.clear_startup_error ();
        Fun.protect
          ~finally:State.clear_startup_error
          (fun () ->
            check bool "agree when healthy" (State.connected ())
              (bool_field (State.status_json ()) "connected");
            State.record_startup_error "invalid Slack trigger policy";
            check bool "agree under a startup error" (State.connected ())
              (bool_field (State.status_json ()) "connected")))))
;;

let test_startup_error_still_offline_with_reason () =
  (* Regression guard for the behaviour masc#29078's suite depends on: a
     recorded startup error stays the whole message and keeps the card offline,
     even though credentials are now part of [available]. *)
  with_env "SLACK_APP_TOKEN" "xapp-test" (fun () ->
    with_env "SLACK_BOT_TOKEN" "xoxb-test" (fun () ->
      with_temp_base (fun () ->
        State.record_startup_error "invalid Slack trigger policy";
        Fun.protect
          ~finally:State.clear_startup_error
          (fun () ->
            let status = State.status_json () in
            check bool "not available" false (bool_field status "available");
            check string "status" "offline" (string_field status "status");
            check string "startup error is the whole message"
              "invalid Slack trigger policy" (string_field status "error")))))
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

let test_of_keeper_reach_tracks_own_app_lifecycle () =
  with_temp_base (fun () ->
    Fun.protect
      ~finally:(fun () -> Slack_apps.set_keeper_apps ~folder_problems:[] [])
      (fun () ->
         Slack_apps.begin_keeper_app_load ();
         (match State.of_keeper ~keeper_name:"sol" () with
          | Ok (State.Unreachable Slack_app.App_verifying) -> ()
          | _ -> fail "expected sol to be Unreachable App_verifying while discovery is pending");
         Slack_apps.set_keeper_apps ~folder_problems:[]
           [ "sol", Slack_apps.Starting { bot_token = "xoxb-sol" }
           ; ( "luna"
             , Slack_apps.Not_starting
                 (Slack_app.Refused (Slack_app.Missing_token Slack_app.Bot_token)) )
           ];
         (match State.of_keeper ~keeper_name:"sol" () with
          | Ok (State.Unreachable Slack_app.App_verifying) -> ()
          | _ -> fail "expected sol to be Unreachable App_verifying");
         let bot : Slack_app.bot_identity =
           { bot_user_id = "USOL"; team_id = "TSOL"; bot_app_id = "ASOL"; bot_name = None; team_name = None }
         in
         (match Slack_apps.claim_keeper_hello ~keeper_name:"sol" ~bot ~app_id:(Some "ASOL") with
          | Ok () -> ()
          | Error _ -> fail "expected hello claim to open sol");
         (match State.of_keeper ~keeper_name:"sol" () with
          | Ok (State.Through_own_app { team_id = "TSOL" }) -> ()
          | _ -> fail "expected sol to be Through_own_app TSOL");
         (match State.of_keeper ~keeper_name:"luna" () with
          | Ok (State.Through_rows { channels = []; direct_messages = []; app_not_started = Some _ }) -> ()
          | _ -> fail "expected luna to be Through_rows with app_not_started")))

(* A target chosen through a Keeper's own app keeps that app's token. When the
   app is removed after the target was chosen, the route becomes the shared
   app's, and the shared token must not stand in for the own app's. *)
let test_token_for_chosen_route_refuses_a_changed_route () =
  with_env "SLACK_BOT_TOKEN" "xoxb-shared" (fun () ->
    with_temp_base (fun () ->
      let previous = Env_config_slack.connector_state () in
      Fun.protect
        ~finally:(fun () ->
          Env_config_slack.configure_connector previous;
          Slack_apps.set_keeper_apps ~folder_problems:[] [])
        (fun () ->
           Env_config_slack.configure_connector Env_config_slack.Enabled;
           State.clear_startup_error ();
           Slack_apps.set_keeper_apps ~folder_problems:[]
             [ "sol", Slack_apps.Starting { bot_token = "xoxb-sol" } ];
           let bot : Slack_app.bot_identity =
             { bot_user_id = "USOL"; team_id = "TSOL"; bot_app_id = "ASOL"; bot_name = None; team_name = None }
           in
           (match Slack_apps.claim_keeper_hello ~keeper_name:"sol" ~bot ~app_id:(Some "ASOL") with
            | Ok () -> ()
            | Error _ -> fail "expected hello claim to open sol");
           let token ~chosen = Slack_apps.token_for_chosen_route ~keeper_name:"sol" ~chosen in
           (match token ~chosen:Slack_app.Own_app with
            | Ok "xoxb-sol" -> ()
            | _ -> fail "a target chosen through sol's own app gets sol's token");
           (match token ~chosen:Slack_app.Shared_rows with
            | Error Slack_apps.Route_changed -> ()
            | _ -> fail "a target chosen through the shared app gets no own-app token");
           Slack_apps.remove_keeper_app ~keeper_name:"sol";
           (match token ~chosen:Slack_app.Own_app with
            | Error Slack_apps.Route_changed -> ()
            | Ok _ -> fail "the shared token stood in for sol's removed app"
            | Error (Slack_apps.Token_unavailable _) -> fail "expected Route_changed");
           (match token ~chosen:Slack_app.Shared_rows with
            | Ok "xoxb-shared" -> ()
            | _ -> fail "a target chosen through the shared app gets the shared token"))))
;;

let test_keeper_app_only_server_is_available_and_lists_app_rows () =
  without_env "SLACK_APP_TOKEN" (fun () ->
    without_env "SLACK_BOT_TOKEN" (fun () ->
      with_temp_base (fun () ->
        State.clear_startup_error ();
        Slack_apps.set_keeper_apps
          ~folder_problems:[ Slack_apps.Stray_file "ghost.toml" ]
          [ "sol", Slack_apps.Starting { bot_token = "xoxb-sol" }
          ; ( "luna"
            , Slack_apps.Not_starting
                (Slack_app.Rows_remain
                   { channels = [ "C123" ]; direct_messages = [ "T123" ] }) )
          ];
        Fun.protect
          ~finally:(fun () ->
            State.clear_startup_error ();
            Slack_apps.set_keeper_apps ~folder_problems:[] [])
          (fun () ->
             let bot : Slack_app.bot_identity =
               { bot_user_id = "USOL"; team_id = "TSOL"; bot_app_id = "ASOL"
               ; bot_name = Some "sol-bot"; team_name = Some "Sol Labs" }
             in
             (match Slack_apps.claim_keeper_hello ~keeper_name:"sol" ~bot ~app_id:(Some "ASOL") with
              | Ok () -> ()
              | Error _ -> fail "expected hello claim to open sol");
             Slack_apps.set_connection (Slack_app.Keeper_app { keeper_name = "sol" })
               Slack_gateway_state.Connected;
             let status = State.status_json () in
             check bool "available with open Keeper app and no shared tokens" true
               (bool_field status "available");
             check bool "connected mirrors connected Keeper app" true
               (bool_field status "connected");
             check bool "State.connected agrees with status_json" true
               (State.connected ());
             check string "status is connected" "connected"
               (string_field status "status");
             let slack_apps = status |> U.member "slack_apps" in
             let apps = slack_apps |> U.member "apps" |> U.to_list in
             check int "shared + 2 keeper app rows" 3 (List.length apps);
             let shared_row = List.nth apps 0 in
             check string "shared kind" "shared"
               (shared_row |> U.member "kind" |> U.to_string);
             check string "shared phase" "not_configured"
               (shared_row |> U.member "phase" |> U.to_string);
             check bool "an unused shared app row reports no error" true
               (U.member "error" shared_row = `Null);
             let luna_row = List.nth apps 1 in
             check string "luna phase" "rows_remain"
               (luna_row |> U.member "phase" |> U.to_string);
             check (list string) "luna remaining channels" [ "C123" ]
               (luna_row |> U.member "remaining_channels" |> U.to_list |> List.map U.to_string);
             check (list string) "luna remaining DMs" [ "T123" ]
               (luna_row |> U.member "remaining_direct_messages" |> U.to_list |> List.map U.to_string);
             let sol_row = List.nth apps 2 in
             check string "sol phase" "open"
               (sol_row |> U.member "phase" |> U.to_string);
             check bool "sol connected" true
               (sol_row |> U.member "connected" |> U.to_bool);
             check string "sol bot_user_id" "USOL"
               (sol_row |> U.member "bot_user_id" |> U.to_string);
             check string "sol workspace_id" "TSOL"
               (sol_row |> U.member "workspace_id" |> U.to_string);
             check string "sol bot_name" "sol-bot"
               (sol_row |> U.member "bot_name" |> U.to_string);
             check string "sol workspace_name" "Sol Labs"
               (sol_row |> U.member "workspace_name" |> U.to_string);
             check (list string) "stray_files listed" [ "ghost.toml" ]
               (slack_apps |> U.member "stray_files" |> U.to_list |> List.map U.to_string)))))

let test_shared_app_phase_tracks_hello_and_closed_keeper_state () =
  with_env "SLACK_APP_TOKEN" "xapp-test" (fun () ->
    with_env "SLACK_BOT_TOKEN" "xoxb-test" (fun () ->
      with_temp_base (fun () ->
        Slack_apps.begin_keeper_app_load ();
        Slack_apps.set_connection Slack_app.Shared
          (Slack_gateway_state.Reconnect_pending
             { backoff_until_mono = 0.0; reason = "invalid_auth" });
        Slack_apps.set_keeper_apps ~folder_problems:[]
          [ "sol", Slack_apps.Starting { bot_token = "xoxb-sol" } ];
        Fun.protect
          ~finally:(fun () ->
            Slack_apps.begin_keeper_app_load ();
            Slack_apps.set_connection Slack_app.Shared Slack_gateway_state.Disconnected;
            Slack_apps.set_keeper_apps ~folder_problems:[] [])
          (fun () ->
             Slack_apps.set_connection (Slack_app.Keeper_app { keeper_name = "sol" })
               (Slack_gateway_state.Reconnect_pending
                  { backoff_until_mono = 0.0; reason = "ratelimited" });
             let before = State.status_json () in
             let apps_before =
               before |> U.member "slack_apps" |> U.member "apps" |> U.to_list
             in
             let shared_before = List.nth apps_before 0 in
             let sol_before = List.nth apps_before 1 in
             check string "shared verifying before first hello" "verifying"
               (shared_before |> U.member "phase" |> U.to_string);
             check (option string) "shared reconnect reason surfaced before hello"
               (Some "invalid_auth")
               (shared_before |> U.member "error" |> U.to_string_option);
             check string "keeper verifying before first hello" "verifying"
               (sol_before |> U.member "phase" |> U.to_string);
             check (option string) "keeper reconnect reason surfaced while verifying"
               (Some "ratelimited")
               (sol_before |> U.member "error" |> U.to_string_option);
             Slack_apps.set_connection (Slack_app.Keeper_app { keeper_name = "sol" })
               (Slack_gateway_state.Reconnect_pending
                  { backoff_until_mono = 0.0; reason = "   " });
             let sol_blank =
               List.nth
                 (State.status_json () |> U.member "slack_apps" |> U.member "apps"
                  |> U.to_list)
                 1
             in
             check (option string) "blank reconnect reason normalized to null"
               None
               (sol_blank |> U.member "error" |> U.to_string_option);
             let bot : Slack_app.bot_identity =
               { bot_user_id = "USOL"; team_id = "TSOL"; bot_app_id = "ASHARED"; bot_name = None; team_name = None }
             in
             (match Slack_apps.claim_keeper_hello ~keeper_name:"sol" ~bot ~app_id:(Some "ASHARED") with
              | Ok () -> ()
              | Error _ -> fail "expected hello claim to open sol before shared hello");
             let sol_opened =
               List.nth
                 (State.status_json () |> U.member "slack_apps" |> U.member "apps"
                  |> U.to_list)
                 1
             in
             check string "claim_keeper_hello atomically sets gateway_state connected"
               "connected"
               (sol_opened |> U.member "gateway_state" |> U.to_string);
             Slack_apps.claim_shared_hello ~app_id:(Some "ASHARED");
             let after = State.status_json () in
             let apps_after = after |> U.member "slack_apps" |> U.member "apps" |> U.to_list in
             let shared_after = List.nth apps_after 0 in
             let sol_after = List.nth apps_after 1 in
             check string "shared stays open across reconnect after hello" "open"
               (shared_after |> U.member "phase" |> U.to_string);
             check (option string) "shared error cleared once open" None
               (shared_after |> U.member "error" |> U.to_string_option);
             check string "colliding keeper closed" "closed"
               (sol_after |> U.member "phase" |> U.to_string);
             check string "closed keeper gateway_state is failed" "failed"
               (sol_after |> U.member "gateway_state" |> U.to_string);
             Slack_apps.begin_keeper_app_load ();
             check bool "begin_keeper_app_load clears stale keeper app entries" true
               ((Slack_apps.find (Slack_app.Keeper_app { keeper_name = "sol" }))
                  .Slack_apps.connection
                = Slack_gateway_state.Disconnected)))))

let test_upsert_and_remove_keeper_app_announces_and_resets_stale_state () =
  without_env "SLACK_APP_TOKEN" (fun () ->
    without_env "SLACK_BOT_TOKEN" (fun () ->
      let heard = ref 0 in
      Gate_connector_announce.install (fun ~connector_id ->
        if String.equal connector_id Channel_gate_slack_state.connector_id then incr heard);
      Fun.protect
        ~finally:(fun () ->
          Slack_apps.set_keeper_apps ~folder_problems:[] [];
          Slack_apps.set_connection (Slack_app.Keeper_app { keeper_name = "sol" })
            Slack_gateway_state.Disconnected;
          Gate_connector_announce.install (fun ~connector_id:_ -> ()))
        (fun () ->
           Slack_apps.set_keeper_apps ~folder_problems:[]
             [ "sol", Slack_apps.Starting { bot_token = "xoxb-sol-old" } ];
           let sol_app = Slack_app.Keeper_app { keeper_name = "sol" } in
           Slack_apps.set_connection sol_app
             (Slack_gateway_state.Failed Slack_app.Gateway_unavailable);
           let before_upsert = !heard in
           Slack_apps.upsert_keeper_app ~keeper_name:"sol"
             (Slack_apps.Starting { bot_token = "xoxb-sol-new" });
           check int "upsert announces connector change" (before_upsert + 1) !heard;
           (match Slack_apps.keeper_app ~keeper_name:"sol" with
            | Some (Slack_app.Started Slack_app.Verifying) -> ()
            | _ -> fail "expected upsert to reset keeper app entry to Verifying");
           (match (Slack_apps.find sol_app).connection with
            | Slack_gateway_state.Disconnected -> ()
            | _ -> fail "expected upsert to reset stale Failed connection to Disconnected");
           check bool "keeper route is Own_app" true
             (Slack_apps.keeper_route ~keeper_name:"sol" = Slack_app.Own_app);
           check bool "duplicate bot token detected for another keeper" true
             (Slack_apps.duplicate_bot_token_owner ~except_keeper:"luna"
                ~bot_token:"xoxb-sol-new" ()
              = Some (Slack_app.Keeper_app { keeper_name = "sol" }));
           check bool "self rotation is not flagged as duplicate" true
             (Option.is_none
                (Slack_apps.duplicate_bot_token_owner ~except_keeper:"sol"
                   ~bot_token:"xoxb-sol-new" ()));
           let before_remove = !heard in
           Slack_apps.remove_keeper_app ~keeper_name:"sol";
           check int "remove announces connector change" (before_remove + 1) !heard;
           check bool "keeper entry removed" true
             (Option.is_none (Slack_apps.keeper_app ~keeper_name:"sol"));
           check bool "keeper returns to Shared_rows" true
             (Slack_apps.keeper_route ~keeper_name:"sol" = Slack_app.Shared_rows);
           Slack_apps.remove_keeper_app ~keeper_name:"sol";
           check int "second remove does not announce again" (before_remove + 1) !heard)))

let test_write_and_delete_keeper_app_file_0600_and_redaction () =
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
    (fun () ->
       let app_token = "xapp-1-secret-atomic-test" in
       let bot_token = "xoxb-" ^ "secret-atomic-test" in
       (match
          Server_slack_keeper_apps.write_app_file ~base_path ~keeper_name:"sol"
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
       let empty_shared : Server_slack_keeper_apps.shared_tokens =
         { shared_app_token = None; shared_bot_token = None }
       in
       (match
          Server_slack_keeper_apps.find_duplicate_token ~base_path ~shared:empty_shared
            ~except_keeper:"luna"
            { Server_slack_keeper_apps.app_token; bot_token = "xoxb-" ^ "other-unique" }
        with
        | Ok (Some (Slack_app.Keeper_app { keeper_name = "sol" })) -> ()
        | _ -> fail "expected duplicate app_token on disk to name sol");
       (match
          Server_slack_keeper_apps.find_duplicate_token ~base_path ~shared:empty_shared
            ~except_keeper:"sol" { Server_slack_keeper_apps.app_token; bot_token }
        with
        | Ok None -> ()
        | _ -> fail "expected same keeper rotation to not conflict with itself");
       (match Server_slack_keeper_apps.delete_app_file ~base_path ~keeper_name:"sol" with
        | Ok true -> ()
        | Ok false -> fail "expected delete_app_file to report removal"
        | Error detail -> fail ("delete_app_file failed: " ^ detail));
       check bool "app file removed from disk" false (Sys.file_exists path);
       (match Server_slack_keeper_apps.delete_app_file ~base_path ~keeper_name:"sol" with
        | Ok false -> ()
        | Ok true -> fail "expected second delete_app_file to report absent"
        | Error detail -> fail ("second delete_app_file failed: " ^ detail)))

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
  without_env "SLACK_APP_TOKEN" (fun () ->
    without_env "SLACK_BOT_TOKEN" (fun () ->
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
                closing the shared app row while config_state stays invalid. *)
             State.record_startup_error "slack.enabled must be a boolean";
             let status = State.status_json () in
             let shared_row =
               status |> U.member "slack_apps" |> U.member "apps" |> U.to_list |> List.hd
             in
             check string "startup Invalid_configuration closes shared row" "closed"
               (shared_row |> U.member "phase" |> U.to_string);
             check_config_state "status Invalid_configuration (startup)" status
               ~expected_state:"invalid"
               ~expected_reason:(Some "slack.enabled must be a boolean");
             (* Trigger-policy rejection with Enabled config and no shared tokens. *)
             Env_config_slack.configure_connector Env_config_slack.Enabled;
             State.record_startup_error "invalid Slack trigger policy";
             let status = State.status_json () in
             check bool "trigger-policy rejection keeps enabled=true" true
               (bool_field status "enabled");
             check_config_state "status trigger-policy rejection" status
               ~expected_state:"invalid"
               ~expected_reason:(Some "invalid Slack trigger policy")))))
;;

let test_connector_credentials_store_0600_redaction_and_precedence () =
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
      Env_config_slack.configure_shared_file_tokens None;
      Env_config_discord.configure_connector prev_discord_state;
      Env_config_discord.configure_file_token None;
      Env_config_telegram.configure_connector prev_telegram_state;
      Env_config_telegram.configure_file_token None;
      Env_config_imessage.configure_connector prev_imessage_state;
      Env_config_imessage.configure_runtime_config prev_imessage_cfg;
      Slack_apps.set_keeper_apps ~folder_problems:[] [];
      Slack_apps.reset_shared_app ();
      rm_rf base_path)
    (fun () ->
       Env_config_slack.configure_connector Env_config_slack.Enabled;
       Env_config_discord.configure_connector Env_config_discord.Enabled;
       Env_config_telegram.configure_connector Env_config_telegram.Enabled;
       Env_config_imessage.configure_connector Env_config_imessage.Enabled;
       let discord_tok = "discord-secret-fixture-123456" in
       let telegram_tok = "987654:telegram-secret-fixture-abcdef" in
       let shared_app_tok = "xapp-1-shared-fixture-token" in
       let shared_bot_tok = "xoxb-" ^ "shared-fixture-token" in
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
       (match
          Server_connector_credentials.write_slack_shared_tokens
            ~base_path ~app_token:shared_app_tok ~bot_token:shared_bot_tok
        with
        | Ok () -> ()
        | Error err ->
          fail ("write_slack_shared_tokens failed: "
                ^ Server_connector_credentials.write_error_to_string err));
       List.iter
         (fun file ->
            let dir = Filename.dirname file in
            check int (dir ^ " is 0o700") 0o700 ((Unix.lstat dir).Unix.st_perm land 0o777);
            check int (file ^ " is 0o600") 0o600 ((Unix.lstat file).Unix.st_perm land 0o777))
         [ Server_connector_credentials.discord_credentials_file ~base_path
         ; Server_connector_credentials.telegram_credentials_file ~base_path
         ; Server_connector_credentials.slack_shared_credentials_file ~base_path
         ];
       check (result (option string) string) "discord read back" (Ok (Some discord_tok))
         (Server_connector_credentials.read_discord_bot_token ~base_path);
       check (option string) "Env_config_discord reads file token" (Some discord_tok)
         (Env_config_discord.bot_token_opt ());
       check (result (option string) string) "telegram read back" (Ok (Some telegram_tok))
         (Server_connector_credentials.read_telegram_bot_token ~base_path);
       check (option string) "Env_config_telegram reads file token" (Some telegram_tok)
         (Env_config_telegram.bot_token_opt ());
       check (option string) "Env_config_slack app_token reads shared file" (Some shared_app_tok)
         (Env_config_slack.app_token_opt ());
       check (option string) "Env_config_slack bot_token reads shared file" (Some shared_bot_tok)
         (Env_config_slack.bot_token_opt ());
       check string "Slack shared_credential_source is file" "file"
         (Env_config_slack.credential_source_to_string
            (Env_config_slack.shared_credential_source ()));
       let redaction =
         Masc.Keeper_secret_redaction.snapshot ~base_path ~keeper_name:"other"
       in
       let redacted =
         Masc.Keeper_secret_redaction.redact_text redaction
           (Printf.sprintf "d=%s t=%s sa=%s sb=%s"
              discord_tok telegram_tok shared_app_tok shared_bot_tok)
       in
       check string "all 0600 connector credential files are redacted"
         "d=[REDACTED] t=[REDACTED] sa=[REDACTED] sb=[REDACTED]" redacted;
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
       let keeper_app_tok = "xapp-1-keeper-only-token" in
       let keeper_bot_tok = "xoxb-" ^ "keeper-only-token" in
       (match
          Server_slack_keeper_apps.write_app_file ~base_path ~keeper_name:"sol"
            ~app_token:keeper_app_tok ~bot_token:keeper_bot_tok
        with
        | Ok () -> ()
        | Error err ->
          fail ("write_app_file failed: " ^ Server_slack_keeper_apps.write_error_to_string err));
       (match
          Server_slack_keeper_apps.find_keeper_app_duplicate_token ~base_path
            { Server_slack_keeper_apps.app_token = keeper_app_tok
            ; bot_token = "xoxb-" ^ "different-shared-bot"
            }
        with
        | Ok (Some (Slack_app.Keeper_app { keeper_name = "sol" })) -> ()
        | Ok (Some (Slack_app.Keeper_app { keeper_name = _ } | Slack_app.Shared))
        | Ok None
        | Error _ ->
          fail "expected shared token matching sol's app_token to conflict");
       check (result bool string) "first delete removes file" (Ok true)
         (Server_connector_credentials.delete_discord_bot_token ~base_path);
       check (result bool string) "second delete ignores ENOENT" (Ok false)
         (Server_connector_credentials.delete_discord_bot_token ~base_path);
       check (result bool string) "telegram delete removes file" (Ok true)
         (Server_connector_credentials.delete_telegram_bot_token ~base_path);
       check (result bool string) "slack shared delete removes file" (Ok true)
         (Server_connector_credentials.delete_slack_shared_tokens ~base_path);
       (* Resetting shared Slack app clears stale ready/workspace/app_id/shared_opened. *)
       Slack_apps.set_ready Slack_app.Shared
         { Channel_gate_connector.ready_bot_user_id = "U_OLD_SHARED"
         ; ready_at = "2026-01-01T00:00:00Z"
         };
       Slack_apps.set_workspace_id Slack_app.Shared (Some "T_OLD_SHARED");
       Slack_apps.claim_shared_hello ~app_id:(Some "A_OLD_SHARED");
       Slack_apps.reset_shared_app ();
       let snap = Slack_apps.snapshot () in
       check bool "reset_shared_app clears shared_opened" false snap.shared_opened;
       check bool "reset_shared_app clears shared ready" true (Option.is_none snap.shared.ready);
       check (option string) "reset_shared_app clears workspace_id" None snap.shared.workspace_id;
       check bool "reset_shared_app clears bot_of_another_app for retired shared bot" false
         (Slack_apps.bot_of_another_app (Slack_app.Keeper_app { keeper_name = "sol" })
            ~user_id:"U_OLD_SHARED");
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
  without_env "SLACK_APP_TOKEN" (fun () ->
    without_env "SLACK_BOT_TOKEN" (fun () ->
      with_temp_base (fun () ->
        State.clear_startup_error ();
        Slack_apps.set_keeper_apps ~folder_problems:[]
          [ "sol", Slack_apps.Starting { bot_token = "xoxb-sol" } ];
        let sol_app = Slack_app.Keeper_app { keeper_name = "sol" } in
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
             Slack_apps.set_granted_scopes sol_app
               (answered [ "X-OAuth-Scopes", "chat:write, channels:read,," ]);
             check (list string) "the scopes Slack named, in its order"
               [ "chat:write"; "channels:read" ] (scopes_of (sol_row ()));
             Slack_apps.set_connection sol_app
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
               (U.member "granted_scopes" (sol_row ()) = `Null)))))

(* The guest card of a Keeper's owner reads where the Keeper meets Slack:
   the workspace of the app that reaches it, and the channels that app's bot
   is in and the Keeper may name, by name. A Keeper the shared app reaches
   sees only its own channels, not another Keeper's, and a Keeper no row
   names is not reached at all. The operator's connector name store is not
   read. *)
let test_guest_reach_names_the_channels_the_keeper_may_name () =
  let engine keeper_name =
    match Authz_types.Engine_name.of_string keeper_name with
    | Ok engine_name -> engine_name
    | Error _ -> fail ("engine name refused: " ^ keeper_name)
  in
  let shown keeper_name =
    match Server_slack_guest_reach.of_keeper (engine keeper_name) with
    | Slack_guest_routes.Reached { team_id; channels } ->
      Authz_types.Slack_team_id.to_string team_id
      :: List.map
           (fun (channel_id, name) -> Authz_types.Slack_channel_id.to_string channel_id ^ "=" ^ name)
           channels
    | Slack_guest_routes.Not_reached -> [ "not reached" ]
    | Slack_guest_routes.Unreadable -> [ "unreadable" ]
  in
  let forget app =
    Keeper_slack_channel_names.learn ~app ~fetch_page:(fun ~types:_ ~cursor:_ ->
      Ok { Slack_rest_client.channels = []; next_cursor = None })
  in
  let own = "sol-guest-reach" in
  let shared = "luna-guest-reach" in
  let other = "mars-guest-reach" in
  with_temp_base (fun () ->
    Fun.protect
      ~finally:(fun () ->
        forget (Slack_app.Keeper_app { keeper_name = own });
        forget Slack_app.Shared;
        Slack_apps.set_workspace_id Slack_app.Shared None;
        Slack_apps.set_keeper_apps ~folder_problems:[] [])
      (fun () ->
         Keeper_connector_names.remember ~base_dir:(Env_config_core.base_path ())
           ~connector:State.channel ~scope:Keeper_connector_names.Channel ~id:"C9DECOY"
           ~name:"operator-only" ();
         Slack_apps.set_keeper_apps ~folder_problems:[]
           [ own, Slack_apps.Starting { bot_token = "xoxb-sol" } ];
         check (list string) "an own app still opening reaches nobody" [ "not reached" ] (shown own);
         let bot : Slack_app.bot_identity =
           { bot_user_id = "USOL"; team_id = "TSOL"; bot_app_id = "ASOL"; bot_name = None; team_name = None }
         in
         (match Slack_apps.claim_keeper_hello ~keeper_name:own ~bot ~app_id:(Some "ASOL") with
          | Ok () -> ()
          | Error _ -> fail "expected the hello to open the own app");
         let own_reader = Keeper_slack_channel_names.Own_app { keeper_name = own } in
         Keeper_slack_channel_names.remember ~reader:own_reader ~channel_id:"C2RANDOM" ~name:"random";
         Keeper_slack_channel_names.remember ~reader:own_reader ~channel_id:"C1DEV" ~name:"dev";
         check (list string) "the own app's workspace and every channel its bot is in, by name"
           [ "TSOL"; "C1DEV=dev"; "C2RANDOM=random" ] (shown own);
         Slack_apps.set_workspace_id Slack_app.Shared (Some "TSHARED");
         Keeper_slack_channel_names.remember
           ~reader:(Keeper_slack_channel_names.Shared_app_keeper { keeper_name = other })
           ~channel_id:"C4HR" ~name:"hr";
         check (list string) "a Keeper no row names is not reached, the shared workspace known or not"
           [ "not reached" ] (shown shared);
         (match State.bind ~channel_id:"C3OPS" ~keeper_name:shared ~actor_name:"test" with
          | Ok (_ : Yojson.Safe.t) -> ()
          | Error detail -> fail ("bind: " ^ detail));
         Keeper_slack_channel_names.learn ~app:Slack_app.Shared ~fetch_page:(fun ~types ~cursor:_ ->
           match types with
           | Slack_rest_client.Public_channel ->
             Ok { Slack_rest_client.channels = [ ("C3OPS", "ops"); ("C4HR", "hr") ]; next_cursor = None }
           | Slack_rest_client.Private_channel -> Ok { Slack_rest_client.channels = []; next_cursor = None });
         check (list string) "the shared app's workspace and only the channels bound to this Keeper"
           [ "TSHARED"; "C3OPS=ops" ] (shown shared);
         Keeper_slack_channel_names.remember ~reader:own_reader ~channel_id:"c5lower" ~name:"lower";
         check (list string) "a channel id that does not parse is said, not dropped" [ "unreadable" ]
           (shown own)))
;;

let () =
  run "channel_gate_slack_state"
    [ ( "availability"
      , [ test_case "missing bot token => offline with reason" `Quick
            test_missing_bot_token_is_not_available
        ; test_case "neither shared token => no error" `Quick
            test_unused_shared_app_reports_no_error
        ; test_case "bot token without app token => app token named" `Quick
            test_bot_token_without_app_token_names_the_app_token
        ; test_case "both credentials => available" `Quick
            test_both_tokens_present_is_available
        ; test_case "startup error => offline, error preserved" `Quick
            test_startup_error_still_offline_with_reason
        ; test_case "gateway enabled field tracks Env_config_slack.connector_state" `Quick
            test_gateway_enabled_tracks_connector_state
        ; test_case "connector credentials store enforces 0600, redaction, no echo, and keeper conflict check" `Quick
            test_connector_credentials_store_0600_redaction_and_precedence
        ] )
    ; ( "connected field tracks the registry export"
      , [ test_case
            "status field mirrors the registry export (transport down)" `Quick
            test_connected_field_mirrors_registry_export_when_transport_is_down
        ] )
    ; ( "announcements"
      , [ test_case "a changed startup error announces once" `Quick
            test_a_changed_startup_error_announces_once
        ] )
    ; ( "reach"
      , [ test_case "of_keeper tracks own app lifecycle and not-started reason" `Quick
            test_of_keeper_reach_tracks_own_app_lifecycle
        ; test_case "keeper-app-only server is available and reports per-app rows" `Quick
            test_keeper_app_only_server_is_available_and_lists_app_rows
        ; test_case "shared app phase tracks hello and closed keeper gateway state" `Quick
            test_shared_app_phase_tracks_hello_and_closed_keeper_state
        ; test_case "upsert and remove keeper app announce and reset stale state" `Quick
            test_upsert_and_remove_keeper_app_announces_and_resets_stale_state
        ; test_case "atomic 0o600 app file write/delete and immediate redaction" `Quick
            test_write_and_delete_keeper_app_file_0600_and_redaction
        ; test_case "an app row carries the scopes Slack named" `Quick
            test_an_app_row_carries_the_scopes_slack_named
        ; test_case "a token for a target refuses a route that changed since" `Quick
            test_token_for_chosen_route_refuses_a_changed_route
        ; test_case "the guest card names the channels the Keeper may name" `Quick
            test_guest_reach_names_the_channels_the_keeper_may_name
        ] )
    ]
;;
