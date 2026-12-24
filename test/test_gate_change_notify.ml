(* RFC-0480 §3.4: a connector's recording functions announce what a status
   read would show differently, and stay quiet when a poll only moves its
   offset or cursor. *)

open Alcotest

let with_counter f =
  let notified = ref 0 in
  Gate_connector_announce.install (fun ~connector_id:_ -> incr notified);
  Fun.protect ~finally:(fun () -> Gate_connector_announce.install (fun ~connector_id:_ -> ())) (fun () ->
    f notified)
;;

let test_telegram_polls_announce_only_a_new_bot () =
  with_counter @@ fun notified ->
  Channel_gate_telegram_state.record_poll_ok ~bot_user_id:7L ~next_offset:None;
  check int "the first poll announces" 1 !notified;
  Channel_gate_telegram_state.record_poll_ok ~bot_user_id:7L ~next_offset:(Some 42L);
  check int "a moved offset does not" 1 !notified;
  Channel_gate_telegram_state.record_error "network unreachable";
  check int "a degraded poll announces" 2 !notified;
  Channel_gate_telegram_state.record_error "network unreachable";
  check int "the same error on the next attempt does not" 2 !notified;
  Channel_gate_telegram_state.record_error "HTTP 401";
  check int "another error does" 3 !notified;
  Channel_gate_telegram_state.record_poll_ok ~bot_user_id:7L ~next_offset:(Some 43L);
  check int "polling again announces" 4 !notified;
  Channel_gate_telegram_state.record_not_configured ();
  Channel_gate_telegram_state.record_not_configured ();
  check int "a missing token announces once" 5 !notified
;;

let test_imessage_polls_announce_only_a_state_change () =
  with_counter @@ fun notified ->
  Channel_gate_imessage_state.record_poll_error "chat.db locked";
  check int "a poll error announces" 1 !notified;
  Channel_gate_imessage_state.record_poll_error "chat.db locked";
  check int "the same error on the next poll does not" 1 !notified;
  Channel_gate_imessage_state.record_poll_ok ~cursor_rowid:10;
  check int "recovering announces" 2 !notified;
  Channel_gate_imessage_state.record_poll_ok ~cursor_rowid:11;
  check int "a moved cursor does not" 2 !notified;
  Channel_gate_imessage_state.record_startup_error "no Full Disk Access";
  Channel_gate_imessage_state.record_startup_error "no Full Disk Access";
  check int "a startup error announces once" 3 !notified;
  Channel_gate_imessage_state.clear_startup_error ();
  Channel_gate_imessage_state.clear_startup_error ();
  check int "clearing it announces once" 4 !notified
;;

(* A Keeper app's workspace is recorded from its bot's identity; only a
   different id is a change. *)
let test_slack_workspace_id_announces_only_a_new_id () =
  Slack_apps.set_keeper_apps ~folder_problems:[]
    [ "notify-keeper", Slack_apps.Starting { bot_token = "xoxb-notify" } ];
  Fun.protect ~finally:(fun () -> Slack_apps.set_keeper_apps ~folder_problems:[] [])
  @@ fun () ->
  with_counter @@ fun notified ->
  let record id = Slack_apps.set_workspace_id ~keeper_name:"notify-keeper" id in
  record (Some "T01");
  check int "a first id announces" 1 !notified;
  record (Some "T01");
  check int "the same id from the next hello does not" 1 !notified;
  record (Some "T02");
  check int "another workspace does" 2 !notified;
  record None;
  check int "clearing it does" 3 !notified
;;

let test_a_new_trigger_policy_is_a_connector_change () =
  with_counter @@ fun notified ->
  let slack = Connector_policy_in_force.slack () in
  let discord = Connector_policy_in_force.discord () in
  Fun.protect
    ~finally:(fun () ->
      Connector_policy_in_force.set_slack slack;
      Connector_policy_in_force.set_discord discord)
  @@ fun () ->
  Connector_policy_in_force.set_slack Slack_gateway_state.All;
  Connector_policy_in_force.set_discord Discord_gateway_state.All;
  check int "each new policy announces" 2 !notified;
  Connector_policy_in_force.set_slack Slack_gateway_state.All;
  check int "the policy in force again does not" 2 !notified
;;

let () =
  run "gate_change_notify"
    [ ( "polls"
      , [ test_case "Telegram announces only a new bot" `Quick
            test_telegram_polls_announce_only_a_new_bot
        ; test_case "iMessage announces only a state change" `Quick
            test_imessage_polls_announce_only_a_state_change
        ; test_case "Slack announces only a new workspace id" `Quick
            test_slack_workspace_id_announces_only_a_new_id
        ; test_case "a new trigger policy is a connector change" `Quick
            test_a_new_trigger_policy_is_a_connector_change
        ] )
    ]
;;
