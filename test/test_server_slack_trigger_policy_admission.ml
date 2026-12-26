open Alcotest
open Masc
open Test_server_slack_trigger_policy_fixture

module State = Channel_gate_slack_state

let test_an_app_message_queues_exact_slack_ts () =
  try
    with_temp_base (fun () ->
      Eio_main.run @@ fun env ->
      Eio.Switch.run @@ fun sw ->
      remember_test_channels ~base_dir:(Env_config_core.base_path ());
      let observed, resolve_observed = Eio.Promise.create () in
      let ingress =
        Connector_ingress_lane.create ~sw
          ~on_failure:(fun failure ->
            Eio.Promise.resolve resolve_observed failure)
          ()
      in
      let accepted_before_delivery = ref false in
      let observed_delivery = ref None in
      let dispatch ~channel ~channel_user_id:_ ~channel_user_name:_
          ~channel_workspace_id:_ ~keeper_name ~idempotency_key ~metadata:_
          ~content:_ =
        accepted_before_delivery := true;
        queued_receipt ~channel ~keeper_name ~idempotency_key
      in
      let dispatch_for_delivery delivery =
        observed_delivery := Some delivery;
        dispatch
      in
      Server_slack_event_intake.submit_event ~context_cache:(fresh_context_cache ()) ~app:luna_app
        ~team_id:"T123" ~bot_user_id:"B123"
        ~deliver:(fun () ->
          if not !accepted_before_delivery then
            failwith "delivery ran before durable accept";
          failwith "observe Slack ingress identity")
        ingress ~dispatch_for_delivery
        ~clock:(Eio.Stdenv.clock env)
        ~base_dir:(Env_config_core.base_path ())
        (slack_message ~conversation:(Some Slack_gateway_state.Public_channel)
           ~ts:"1710000000.123456" ())
      |> expect_ingress;
      check bool "accept completed before handoff" true !accepted_before_delivery;
      (match !observed_delivery with
       | Some
           { continuation_channel =
               Keeper_continuation_channel.Slack
                 { channel_id; user_id; team_id; thread_ts }
           ; surface =
               Surface_ref.Slack
                 { team_id = surface_team_id
                 ; channel_id = surface_channel_id
                 ; thread_ts = surface_thread_ts
                 }
           ; conversation_id
           ; external_message_id
           ; workspace_id
           ; fork_candidate
           } ->
         check string "Slack delivery channel" "C123" channel_id;
         check string "Slack delivery actor" "U123" user_id;
         check (option string) "Slack delivery team" (Some "T123") team_id;
         check (option string) "Slack delivery workspace identity"
           (Some "T123") workspace_id;
         check (option string) "Slack reply thread"
           (Some "1710000000.123456") thread_ts;
         check string "Slack surface channel" "C123" surface_channel_id;
         check (option string) "Slack surface team" (Some "T123") surface_team_id;
         check (option string) "Slack surface preserves reply thread"
           (Some "1710000000.123456") surface_thread_ts;
         check (option string) "Slack conversation identity"
           (Some "slack:channel:C123") conversation_id;
         check (option string) "Slack external event identity"
           (Some "1710000000.123456") external_message_id;
         (match fork_candidate with
          | Some address ->
            check string "Slack fork workspace" "T123" address.Keeper_fork_dialogue.workspace;
            check string "Slack fork channel" "C123" address.channel;
            check string "Slack fork speaker" "U123" address.speaker;
            check string "Slack fork receiver" "B123" address.receiver;
            check string "Slack fork message" "1710000000.123456" address.message;
            (match address.route with
             | Keeper_fork_dialogue.Slack { root; sender_team } ->
               check string "Slack fork thread root" "1710000000.123456" root;
               check (option string) "Slack fork sender team" None sender_team
             | Keeper_fork_dialogue.Discord _ ->
               fail "Slack leaf emitted the wrong fork route")
          | None -> fail "Slack leaf did not supply its authenticated fork candidate")
       | Some _ -> fail "Slack leaf emitted another connector projection"
       | None -> fail "Slack leaf did not emit a delivery projection");
      let failure = Eio.Promise.await observed in
      check string "exact Slack event ts" "1710000000.123456"
        failure.Connector_ingress_lane.event_id.opaque_id;
      check string "typed source" "slack_triggered"
        failure.event_id.source;
      let (Connector_ingress_lane.Keeper_lane keeper_name) = failure.lane in
      check string "resolved Keeper lane" "luna" keeper_name;
      Eio.Switch.fail sw Exit)
  with Exit -> ()
;;

module Gw = Slack_gateway_state

let test_transport_refusal_and_exception_withhold_ack () =
  let delivery : Gw.delivery = {envelope_id=Some "original-envelope";
    event=slack_message ~ts:"1710000001.000001" ()} in
  let attempts = ref 0 and acks = ref [] in
  let send_ack id = acks := id :: !acks in
  let admit event =
    incr attempts;
    (match event with
     | Gw.Message_create {ts;_} -> check string "original source on retry" "1710000001.000001" ts
     | Gw.App_mention _ | Gw.Reaction_added _ | Gw.Agent_session_stopped _
     | Gw.Feedback_given _ | Gw.Question_submitted _ | Gw.Tool_approval_action _ | Gw.App_home_opened _
     | Gw.App_context_changed _ | Gw.Agent_session_title_changed _
     | Gw.Ignored_event _ -> fail "changed original event");
    if !attempts=1 then Error (Gw.Retryable_refusal "host storage refused")
    else Ok Gw.Durable_accepted
  in
  (match Slack_socket_client.For_testing.deliver ~admit ~send_ack delivery with
   | Error (Gw.Retryable_refusal _) -> () | Ok _ -> fail "refusal became ACK success");
  check (list string) "no ACK before acceptance" [] !acks;
  expect_ingress (Slack_socket_client.For_testing.deliver ~admit ~send_ack delivery);
  check int "same refused event reaches host again" 2 !attempts;
  check (list string) "only original envelope ACK" ["original-envelope"] !acks;
  let before = !acks in
  (match Slack_socket_client.For_testing.deliver
    ~admit:(fun _ -> failwith "host callback failed") ~send_ack delivery with
   | Error (Gw.Retryable_refusal _) -> () | Ok _ -> fail "exception became ACK success");
  check (list string) "exception adds no ACK" before !acks

let ambient_delivery ts : Gw.delivery =
  {envelope_id=Some ("envelope-" ^ ts); event=slack_message ~ts ()}

let test_ambient_original_survives_lost_ack_and_consumption () =
  with_luna_app @@ fun env sw base ->
  let ambient = ambient_admit env sw base in
  let delivery = ambient_delivery "1710000002.000001" in
  let admit = ambient ~team_id:"T123" in
  (match Slack_socket_client.For_testing.deliver ~admit
    ~send_ack:(fun _ -> raise Exit) delivery with
   | exception Exit -> ()
   | Ok _ | Error _ -> fail "lost ACK was not exercised");
  let attention () = Keeper_external_attention.load_events ~base_path:base ~keeper_name:"luna" in
  let chat () = Keeper_chat_store.load_all ~base_dir:base ~keeper_name:"luna" in
  check int "host attention committed before lost ACK" 1 (List.length (attention ()));
  let original_rows = chat () in
  check int "host user row committed before lost ACK" 1 (List.length original_rows);
  check int "host queue committed before lost ACK" 1 (List.length (pending_queue base));
  let acks = ref [] in
  let send_ack id = acks := id :: !acks in
  expect_ingress (Slack_socket_client.For_testing.deliver ~admit ~send_ack delivery);
  check int "duplicate attention is same original" 1 (List.length (attention ()));
  check (list string) "duplicate reuses exact transcript row" (List.map (fun row -> row.Keeper_chat_store.id) original_rows)
    (List.map (fun row -> row.Keeper_chat_store.id) (chat ()));
  check int "duplicate queue source is not multiplied" 1 (List.length (pending_queue base));
  let state = Keeper_registry_event_queue.durable_state_result ~base_path:base "luna" |> expect_value in
  let selection = match Keeper_event_queue_state.pending_selections state with
    | [selection] -> selection | _ -> fail "expected one original pending selection" in
  let _ = Keeper_registry_event_queue.terminalize_pending_turn_completed_result
    ~base_path:base "luna" ~applied_at:(Unix.gettimeofday ()) ~selection |> expect_value in
  check int "actual terminal source consumed" 0 (List.length (pending_queue base));
  expect_ingress (Slack_socket_client.For_testing.deliver ~admit ~send_ack delivery);
  check int "late producer retry does not recreate consumed source" 0 (List.length (pending_queue base));
  check int "late producer retry does not append chat" 1 (List.length (chat ()))

let test_partial_ambient_failure_retains_original_without_ack () =
  with_luna_app @@ fun env sw base ->
  let ambient = ambient_admit env sw base in
  let path = Keeper_chat_store.chat_path ~base_dir:base ~keeper_name:"luna" in
  Fs_compat.mkdir_p path;
  let delivery = ambient_delivery "1710000003.000001" in
  let acks = ref [] in
  let send_ack id = acks := id :: !acks in
  (match Slack_socket_client.For_testing.deliver
    ~admit:(ambient ~team_id:"T123")
    ~send_ack delivery with
   | Error (Gw.Retryable_refusal _) -> () | Ok _ -> fail "failed transcript append authorized ACK");
  check (list string) "no ACK on partial storage" [] !acks;
  check int "original attention remains retained" 1
    (List.length (Keeper_external_attention.load_events ~base_path:base ~keeper_name:"luna"));
  check int "no queue before required transcript append" 0 (List.length (pending_queue base));
  Unix.rmdir path;
  let retry ?user_id text =
    { delivery with event = slack_message ?user_id ~text ~ts:"1710000003.000001" () } in
  let deliver = Slack_socket_client.For_testing.deliver ~admit:(ambient ?team_id:None) ~send_ack in
  (match deliver (retry ~user_id:"U456" "") with
   | Error (Gw.Retryable_refusal _) -> ()
   | Ok _ -> fail "another sender could finish the first observation");
  check (list string) "no ACK for a different author" [] !acks;
  (* Today's auth.test metadata and body are absent. The stored source
     must still reach the transcript and the queue. *)
  expect_ingress (deliver (retry ""));
  expect_ingress (deliver (retry (String.make (Channel_gate.max_content_length () + 1) 'x')));
  check int "both redeliveries recover the first message" 2 (List.length !acks);
  (match Keeper_chat_store.load_all ~base_dir:base ~keeper_name:"luna" with
   | [{surface=Some (Surface_ref.Slack {team_id;_});_}] ->
     check (option string) "stored source workspace preserved" (Some "T123") team_id
   | _ -> fail "missing original Slack transcript surface");
  (match pending_queue base with
   | [{payload=Keeper_event_queue.Connector_attention {channel=Keeper_continuation_channel.Slack {team_id;_};_};_}] ->
     check (option string) "queue keeps original workspace" (Some "T123") team_id
   | _ -> fail "missing original Slack queue source");
  let before = !acks in
  (match Slack_socket_client.For_testing.deliver
    ~admit:(ambient ~team_id:"OTHER") ~send_ack delivery with
   | Error (Gw.Retryable_refusal _) -> () | Ok _ -> fail "old source authorized a different Slack workspace");
  check (list string) "workspace mismatch adds no ACK" before !acks

let test_triggered_unproven_dispatch_withholds_ack () =
  with_luna_app @@ fun env sw base ->
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let dispatch ~channel:_ ~channel_user_id:_ ~channel_user_name:_ ~channel_workspace_id:_
    ~keeper_name:_ ~idempotency_key:_ ~metadata:_ ~content:_ =
    Gate_protocol.Reply {content="looks successful";structured=None;stats=None;message_request=None} in
  let acks = ref [] in
  let delivery = ambient_delivery "1710000004.000001" in
  let admit = Server_slack_event_intake.submit_event ~context_cache:(fresh_context_cache ()) ~app:luna_app ~team_id:"T123" ~deliver:(fun () -> fail "no notice before durable proof")
    ingress ~dispatch_for_delivery:(fun _ -> dispatch) ~clock:(Eio.Stdenv.clock env) ~base_dir:base in
  (match Slack_socket_client.For_testing.deliver ~admit ~send_ack:(fun id -> acks:=id :: !acks) delivery with
   | Error (Gw.Retryable_refusal _) -> () | Ok _ -> fail "unproven reply authorized ACK");
  check (list string) "no ACK for a success-shaped reply" [] !acks

let test_policy_changed_retry_preserves_original_ambient () =
  with_luna_app @@ fun env sw base ->
  let delivery = ambient_delivery "1710000005.000001" in
  let ambient = ambient_admit env sw base in
  expect_ingress (Slack_socket_client.For_testing.deliver ~admit:(ambient ~team_id:"T123") ~send_ack:(fun _ -> ()) delivery);
  let state = Keeper_registry_event_queue.durable_state_result ~base_path:base "luna" |> expect_value in
  let selection = match Keeper_event_queue_state.pending_selections state with
    | [selection] -> selection | _ -> fail "missing original ambient source" in
  let _ = Keeper_registry_event_queue.terminalize_pending_turn_completed_result
    ~base_path:base "luna" ~applied_at:(Unix.gettimeofday ()) ~selection |> expect_value in
  let attention_path = Keeper_external_attention.attention_path ~base_path:base ~keeper_name:"luna" in
  let before_padding = (Unix.stat attention_path).Unix.st_size in
  let _ = record_external_attention ~base_dir:base ~keeper_name:"luna"
    ~team_id:(Some "T123") ~channel_id:"C123" ~channel_name:None ~thread_ts:None
    ~ts:"1710000099.000001" ~user_id:"U123" ~user_name:(Some "operator")
    ~content:(String.make (Keeper_external_attention.dedup_window_bytes + 1) 'x')
    ~mentions_bot:false ~route:"ambient" ~urgency:Keeper_external_attention.Ambient |> expect_value in
  check bool "actual appended bytes exceed producer tail window" true
    ((Unix.stat attention_path).Unix.st_size - before_padding > Keeper_external_attention.dedup_window_bytes);
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let dispatch ~channel:_ ~channel_user_id:_ ~channel_user_name:_ ~channel_workspace_id:_
    ~keeper_name:_ ~idempotency_key:_ ~metadata:_ ~content:_ = fail "policy change minted a new triggered operation" in
  let triggered = Server_slack_event_intake.submit_event ~context_cache:(fresh_context_cache ()) ~app:luna_app ~team_id:"T123" ~deliver:(fun () -> ()) ingress
    ~dispatch_for_delivery:(fun _ -> dispatch) ~clock:(Eio.Stdenv.clock env) ~base_dir:base in
  expect_ingress (Slack_socket_client.For_testing.deliver ~admit:triggered ~send_ack:(fun _ -> ()) delivery);
  check int "consumed ambient source stays consumed after policy change" 0 (List.length (pending_queue base));
  check int "no second chat producer" 1 (List.length (Keeper_chat_store.load_all ~base_dir:base ~keeper_name:"luna"))

let test_policy_changed_retry_preserves_original_operation () =
  with_luna_app @@ fun env sw base ->
  let store_ok = function Ok value -> value | Error error -> fail (Keeper_chat_operation_store.error_to_string error) in
  let store = Keeper_chat_operation_store.open_or_create ~path:(Filename.concat base "original-operation.sqlite") |> store_ok in
  Fun.protect ~finally:(fun () -> Keeper_chat_operation_store.close store |> store_ok) @@ fun () ->
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let dispatch ~channel ~channel_user_id ~channel_user_name:_ ~channel_workspace_id
    ~keeper_name ~idempotency_key ~metadata:_ ~content =
    let operation_id = Keeper_chat_operation.Operation_id.of_string idempotency_key |> expect_value in
    let source = `Assoc ["channel",`String channel;"user",`String channel_user_id;"workspace",`String channel_workspace_id] in
    let _ = Keeper_chat_operation_queue.submit store ~now:(Unix.gettimeofday ()) ~operation_id ~source ~input:(`String content) |> store_ok in
    queued_receipt ~channel ~keeper_name ~idempotency_key in
  let delivery = ambient_delivery "1710000006.000001" in
  let triggered = Server_slack_event_intake.submit_event ~context_cache:(fresh_context_cache ()) ~app:luna_app ~team_id:"T123" ~deliver:(fun () -> ()) ingress
    ~dispatch_for_delivery:(fun _ -> dispatch) ~clock:(Eio.Stdenv.clock env) ~base_dir:base in
  (match Slack_socket_client.For_testing.deliver ~admit:triggered ~send_ack:(fun _ -> raise Exit) delivery with
   | exception Exit -> () | Ok _ | Error _ -> fail "lost ACK not exercised");
  let ambient = Server_slack_event_intake.submit_ambient_event ~app:luna_app ~team_id:"T123" ingress
    ~dispatch_for_delivery:(fun _ -> dispatch) ~clock:(Eio.Stdenv.clock env) ~base_dir:base in
  expect_ingress (Slack_socket_client.For_testing.deliver ~admit:ambient ~send_ack:(fun _ -> ()) delivery);
  let inventory = Keeper_chat_operation_store.inventory store |> store_ok in
  check int "one actual durable operation after policy change" 1 inventory.Keeper_chat_operation_store.queued_count;
  check int "original triggered source does not become ambient queue" 0 (List.length (pending_queue base));
  check int "no extra ambient transcript writer" 0 (List.length (Keeper_chat_store.load_all ~base_dir:base ~keeper_name:"luna"))

let test_unknown_original_route_refuses_ack () =
  with_luna_app @@ fun env sw base ->
  let original = record_external_attention ~base_dir:base ~keeper_name:"luna"
    ~team_id:(Some "T123") ~channel_id:"C123" ~channel_name:None ~thread_ts:None
    ~ts:"1710000007.000001" ~user_id:"U123" ~user_name:(Some "operator") ~content:"wake the keeper"
    ~mentions_bot:true ~route:"unknown-route" ~urgency:Keeper_external_attention.Ambient |> expect_value in
  let ambient = ambient_admit env sw base in
  let acks = ref [] in
  (match Slack_socket_client.For_testing.deliver ~admit:(ambient ~team_id:"T123")
    ~send_ack:(fun id -> acks := id :: !acks) (ambient_delivery "1710000007.000001") with
   | Error (Gw.Retryable_refusal _) -> () | Ok _ -> fail "unknown original route fell through to current policy");
  check (list string) "no ACK for unknown original route" [] !acks;
  check int "no unknown-route queue admission" 0 (List.length (pending_queue base));
  check string "retained original kept" original.Keeper_external_attention.event_id
    (match Keeper_external_attention.load_events ~base_path:base ~keeper_name:"luna" with
     | [Keeper_external_attention.Recorded item] -> item.event_id | _ -> fail "original lost")

let test_unreadable_original_history_is_not_absence () =
  with_luna_app @@ fun env sw base ->
  let _ = record_external_attention ~base_dir:base ~keeper_name:"luna"
    ~team_id:(Some "T123") ~channel_id:"C123" ~channel_name:None ~thread_ts:None
    ~ts:"1710000008.000001" ~user_id:"U123" ~user_name:(Some "operator") ~content:"wake the keeper"
    ~mentions_bot:true ~route:"ambient" ~urgency:Keeper_external_attention.Ambient |> expect_value in
  let path = Keeper_external_attention.attention_path ~base_path:base ~keeper_name:"luna" in
  Fs_compat.save_file path (Fs_compat.load_file path ^ "{invalid-complete-row}\n");
  let ambient = ambient_admit env sw base in
  let acks = ref [] in
  (match Slack_socket_client.For_testing.deliver ~admit:(ambient ~team_id:"T123")
    ~send_ack:(fun id -> acks:=id :: !acks) (ambient_delivery "1710000008.000001") with
   | Error (Gw.Retryable_refusal _) -> () | Ok _ -> fail "unreadable original history became absence/success");
  let blank = { (ambient_delivery "1710000008.000001") with
    event = slack_message ~ts:"1710000008.000001" ~text:"" () } in
  (match Slack_socket_client.For_testing.deliver ~admit:(ambient ~team_id:"T123")
     ~send_ack:(fun id -> acks:=id :: !acks) blank with
   | Error (Gw.Retryable_refusal _) -> () | Ok _ -> fail "empty retry hid unreadable history");
  check (list string) "strict original read failure adds no ACK" [] !acks;
  check int "no admission from malformed original history" 0 (List.length (pending_queue base))

let test_personal_keeper_records_ambient_without_waking () =
  with_luna_app @@ fun env sw base ->
  let module Fixture = Masc_test_rbac_fixture in
  Fixture.with_fixture @@ fun fixture ->
  let owner = fixture.worker_user_id and keeper_name = luna_app.keeper_name in
  Fixture.create_person_keeper fixture ~owner ~keeper_id:"keeper-w" ~engine_name:keeper_name;
  ignore (Fixture.register_slack_owner fixture ~app_id:"ALUNA" ~keeper:keeper_name ~owner ~team:"T123" ~user:"U123");
  let previous = Env_config_slack.connector_state () in
  Fun.protect ~finally:(fun () ->
      Slack_apps.set_keeper_apps ~folder_problems:[] [];
      Env_config_slack.configure_connector previous) @@ fun () ->
  Env_config_slack.configure_connector Env_config_slack.Enabled;
  let bot : Slack_app.bot_identity =
    { bot_app_id = "ALUNA"; team_id = luna_app.team_id; bot_user_id = "UBOT"
    ; bot_name = None; team_name = None }
  in
  Slack_apps.set_keeper_apps ~folder_problems:[]
    [ keeper_name, Bot_checked { bot_token = luna_app.bot_token; bot } ];
  Slack_apps.claim_keeper_hello ~keeper_name ~bot ~app_id:(Some bot.bot_app_id) |> Result.get_ok;
  let dispatched = ref 0 in
  let reply, mention = thread_lanes env sw base ~dispatched in
  let event = thread_reply ~sender_team_id:"T123" ~thread_ts:"1710000300.000001" "1710000300.000002" in
  expect_ingress (reply event);
  expect_ingress (reply event);
  check int "one durable observation after redelivery" 1
    (List.length (Keeper_external_attention.load_events ~base_path:base ~keeper_name));
  (match Keeper_chat_store.load_all ~base_dir:base ~keeper_name with
   | [row] -> check (option string) "transcript keeps the verified workspace" (Some "T123")
       row.sender_workspace_id
   | _ -> fail "expected one ambient transcript line");
  check int "no ambient operation" 0 !dispatched;
  check int "no autonomous wake" 0 (List.length (pending_queue base));
  expect_ingress (mention (slack_message ~sender_team_id:"T123" ~ts:"1710000302.000001" ()));
  check int "explicit owner mention still starts a turn" 1 !dispatched;
  List.iter (fun app_id ->
      ignore (Fixture.register_slack_owner fixture ~app_id ~keeper:keeper_name ~owner ~team:"T123" ~user:"U123"))
    [ "AREPLACEMENT"; "ALUNA" ];
  check bool "old personal observation cannot be readmitted after A-B-A" true
    (reply event = Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed));
  check int "no new transcript row on the stale retry" 1
    (List.length (Keeper_chat_store.load_all ~base_dir:base ~keeper_name));
  check int "no stale turn" 1 !dispatched

let test_an_unreadable_attention_log_withholds_the_thread_ack () =
  with_luna_app @@ fun env sw base ->
  let _ = record_external_attention ~base_dir:base ~keeper_name:"luna"
    ~team_id:(Some "T123") ~channel_id:"C123" ~channel_name:None ~thread_ts:None
    ~ts:"1710000500.000001" ~user_id:"U123" ~user_name:(Some "operator") ~content:"wake the keeper"
    ~mentions_bot:true ~route:"triggered" ~urgency:Keeper_external_attention.Mention |> expect_value in
  let path = Keeper_external_attention.attention_path ~base_path:base ~keeper_name:"luna" in
  Fs_compat.save_file path (Fs_compat.load_file path ^ "{invalid-complete-row}\n");
  let log_before = Fs_compat.load_file path in
  let dispatched = ref 0 in
  let reply, _ = thread_lanes env sw base ~dispatched in
  let acks = ref [] in
  (match Slack_socket_client.For_testing.deliver ~admit:reply
    ~send_ack:(fun id -> acks := id :: !acks)
    { envelope_id = Some "envelope-thread"
    ; event = thread_reply ~thread_ts:"1710000500.000001" "1710000500.000002" } with
   | Error (Gw.Retryable_refusal _) -> ()
   | Ok _ -> fail "an unreadable attention log decided the thread");
  check (list string) "no ACK" [] !acks;
  check int "no turn" 0 !dispatched;
  (* Either lane would append its own row before refusing; the refusal comes
     before both. *)
  check string "the log is left as it was" log_before (Fs_compat.load_file path);
  check int "no ambient admission" 0 (List.length (pending_queue base))

(* Only a profile that confirms the mentioned user's team can recall a
   name. Neither the receiving app's team nor a bare legacy id suffices. *)
let test_ambient_mentions_read_by_names_seen_before () =
  with_luna_app @@ fun env sw base ->
  Keeper_connector_names.remember ~base_dir:base ~connector:State.channel
    ~scope:Keeper_connector_names.Person ~id:"U111" ~name:"legacy" ();
  let known team user_id name =
    ignore (Keeper_connector_names.slack_person_name ~base_dir:base
      ~team_id:(Some team) ~user_id (Some name))
  in
  known "T123" "U111" "no evidence";
  known "T123" "U999" "local";
  known "T999" "U999" "Ada";
  let learn body =
    Keeper_slack_usergroup_names.learn ~base_dir:base ~keeper_name:"luna"
      ~fetch:(fun () -> Slack_rest_client.parse_usergroups_list_response ~status:200 ~body)
  in
  learn {|{"ok":true,"usergroups":[{"id":"S999","handle":"fe-crew","name":"FE"}]}|};
  learn {|{"ok":false,"error":"missing_scope"}|};
  let directory =
    Slack_user_directory.create ~success_ttl_sec:3600. ~failure_ttl_sec:300.
      ~fetch:(fun ~user_id ->
        if String.equal user_id "U999" then
          Ok { Slack_rest_client.user_id; team_id = Some "T999"; is_bot = Some false
             ; display_name = None; name = None; real_name = None }
        else Error (Slack_rest_client.refusal_of_code "ratelimited"))
      ~now:(fun () -> 0.) ()
  in
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  expect_ingress
    (Server_slack_event_intake.submit_ambient_event
       ~app:luna_app ~team_id:"T123" ~user_directory:directory ingress
       ~dispatch_for_delivery:(fun _ -> fail "ambient work must not dispatch")
       ~clock:(Eio.Stdenv.clock env) ~base_dir:base
       (Gw.Message_create
          { channel_id = "C123"; thread_ts = None; user_id = "U123"
          ; user_name = Some "operator"; text = "<@U999> <!subteam^S999> <@U111>"
          ; blocks = Slack_block_text.none; ts = "1710000011.000001"; parent_user_id = None
          ; mentioned_user_ids = [ "U999"; "U111" ]; mentions_bot = false; bot_id = None
          ; files = []; conversation = None; team_id = None; sender_team_id = None
          ; context_entities = [] }));
  check (list string) "stored name, group handle, and an unknown id as written"
    [ "@Ada @fe-crew <@U111>" ]
    (Keeper_external_attention.load_events ~base_path:base ~keeper_name:"luna"
     |> List.map (fun (Keeper_external_attention.Recorded item) ->
          item.Keeper_external_attention.content_preview))

(* The Keeper reads a "[file]" line per file. The timeline shows the files
   themselves, so both lanes also record what was written without those lines. *)
let test_both_lanes_record_the_files_of_a_message () =
  with_luna_app @@ fun env sw base ->
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let clock = Eio.Stdenv.clock env in
  let message ts =
    slack_message ~ts
      ~files:
        [ { Gw.if_id = "F_PDF"; if_name = Some "guide.pdf"
          ; if_mimetype = Some "application/pdf"; if_size = Some 40
          ; if_permalink = None; if_access = Some Gw.Visible
          ; if_url_private = None; if_url_private_download = None; if_preview_url = None } ]
      ()
  in
  let dispatch, _ = recording_dispatch () in
  expect_ingress
    (Server_slack_event_intake.submit_event ~context_cache:(fresh_context_cache ()) ~app:luna_app ~team_id:"T123" ~deliver:(fun () -> ())
       ingress ~dispatch_for_delivery:(fun _ -> dispatch) ~clock ~base_dir:base
       (message "1710000020.000001"));
  expect_ingress
    (Server_slack_event_intake.submit_ambient_event ~app:luna_app ~team_id:"T123" ingress
       ~dispatch_for_delivery:(fun _ -> fail "ambient work must not dispatch")
       ~clock ~base_dir:base (message "1710000020.000002"));
  let recorded =
    Keeper_external_attention.load_events ~base_path:base ~keeper_name:"luna"
    |> List.map (fun (Keeper_external_attention.Recorded item) ->
         ( Keeper_external_attention.activity_text item
         , Option.map
             (List.map (fun (file : Keeper_external_attention.attachment) ->
                file.name, file.bytes))
             item.Keeper_external_attention.attachments ))
  in
  let written = "wake the keeper", Some [ Some "guide.pdf", Some 40 ] in
  check
    (list (pair string (option (list (pair (option string) (option int))))))
    "a mention and an ambient message keep the text and the file apart"
    [ written; written ] recorded

let test_only_authored_mentions_survive_enrichment_and_retry () =
  with_luna_app @@ fun env sw base ->
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let clock = Eio.Stdenv.clock env in
  let dispatch, _ = recording_dispatch () in
  let names ids = List.map Keeper_identity.Keeper_id.to_string ids in
  let captures = ref [] in
  let dispatch_for_delivery (d : Gate_keeper_backend.connector_delivery) =
    (match d.mention_source with
     | Recorded_mentions ids -> captures := names ids :: !captures
     | Message_body -> fail "Slack must reuse the original mention decision");
    dispatch
  in
  let trigger = Server_slack_event_intake.submit_event ~context_cache:(fresh_context_cache ())
      ~app:luna_app ~team_id:"T123" ~deliver:(fun () -> ()) ingress
      ~dispatch_for_delivery ~clock ~base_dir:base in
  let file =
    { Gw.if_id = "F_PDF"; if_name = Some "@filename"
    ; if_mimetype = Some "application/pdf"; if_size = Some 40
    ; if_permalink = None; if_access = Some Gw.Visible
    ; if_url_private = None; if_url_private_download = None; if_preview_url = None }
  in
  let blocks =
    Slack_block_text.of_message
      (Yojson.Safe.from_string
         {|{"blocks":[{"type":"section","text":{"type":"plain_text","text":"차트 값 @caption"}}]}|})
  in
  let message ~ts text = slack_message ~ts ~text ~blocks ~files:[file] () in
  let first = message ~ts:"1710000020.000101" in
  expect_ingress (trigger (first "안녕 @teammate"));
  expect_ingress (trigger (first "retry @someone"));
  check (list (list string)) "the retry cannot change who was addressed"
    [ ["teammate"]; ["teammate"] ] !captures;
  let ambient = ambient_admit env sw base ~team_id:"T123" in
  expect_ingress (ambient (message ~ts:"1710000020.000102" "안녕 @teammate"));
  expect_ingress (ambient (message ~ts:"1710000020.000103" ""));
  let rows = Keeper_chat_store.load_all ~base_dir:base ~keeper_name:"luna" in
  check (list (list string)) "captions and filenames can never create a mention"
    [ ["teammate"]; [] ] (List.map (fun row -> names row.Keeper_chat_store.mentions) rows);
  List.iter (fun (row : Keeper_chat_store.chat_message) ->
    check bool "the caption remains readable" true
      (String_util.contains_substring row.content "@caption")) rows

let test_message_and_mention_keep_the_first_admission () =
  with_luna_app @@ fun env sw base ->
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let seen = ref [] in
  let dispatch_for_delivery delivery ~channel ~channel_user_id:_ ~channel_user_name:_
      ~channel_workspace_id:_ ~keeper_name ~idempotency_key ~metadata ~content =
    seen := (delivery, metadata, content) :: !seen;
    queued_receipt ~channel ~keeper_name ~idempotency_key
  in
  let submit event =
    Server_slack_event_intake.submit_event ~app:luna_app ~context_cache:(fresh_context_cache ())
      ~team_id:"T123" ~bot_user_id:"UBOT" ~deliver:ignore ingress ~dispatch_for_delivery
      ~clock:(Eio.Stdenv.clock env) ~base_dir:base event |> expect_ingress
  in
  let mention ts = Gw.App_mention
      { channel_id = "C123"; thread_ts = None; user_id = "U123"; user_name = None; text = "<@UBOT> help"
      ; blocks = Slack_block_text.none; ts; bot_id = None; files = []; team_id = Some "T123"; sender_team_id = None } in
  let message ts = slack_message ~ts ~conversation:(Some Gw.Public_channel) () in
  let check_pair ts first second expected =
    seen := [];
    submit (first ts);
    submit (second ts);
    match !seen with
    | [ ((_, metadata, _) as retry); initial ] ->
      check bool "a second envelope cannot change delivery or metadata" true (initial = retry);
      check (option string) "the first event determines is_app_mention" (Some expected)
        (List.assoc_opt "slack.is_app_mention" metadata)
    | [] | _ :: _ -> fail "the two envelopes were not both admitted"
  in
  check_pair "1710000021.000002" message mention "false";
  check_pair "1710000021.000003" mention message "true"

let test_an_older_file_receipt_is_verified_without_dispatch () =
  with_slack_owners @@ fun env sw base ->
  let module Payload = Keeper_chat_operation_payload in
  let module Attention = Keeper_external_attention in
  let keeper_name = "luna" and channel_id = "C123" and user_id = "U123" in
  let team_id = Some "T123" and ts = "1710000021.000004" in
  let body = "[file] older.pdf" in
  let template =
    record_external_attention ~base_dir:(Filename.concat base "template")
      ~keeper_name ~team_id ~channel_id ~channel_name:(Some "general") ~thread_ts:None
      ~ts ~user_id ~user_name:(Some "operator") ~content:body ~mentions_bot:true
      ~route:"triggered" ~urgency:Attention.Mention |> expect_value
  in
  let name = Some "older.pdf" and mimetype = Some "application/pdf" in
  let old_file = Attention.attachment ~name ~media_type:mimetype ~bytes:None in
  ignore (Attention.record_original ~base_path:base
    { template with attachments = Some [old_file] } |> expect_value);
  let thread_ts = Some ts in
  let continuation_channel = Keeper_continuation_channel.slack ~sender_team_id:team_id
      ~team_id ~channel_id ~thread_ts ~user_id |> expect_value in
  let source = Payload.source_to_json
      ~submitted_by:(Gate_keeper_backend.agent_name_for_channel_actor ~channel:"slack"
        ~channel_workspace_id:"T123" ~channel_user_id:user_id)
      ~thread_id:(Ag_ui.keeper_thread_id keeper_name) ~continuation_channel
      ~surface:(Surface_ref.Slack { team_id; channel_id; channel_name = Some "general"; thread_ts })
      ~channel:"slack" ~channel_user_id:user_id ~channel_user_name:"operator" ~channel_workspace_id:"T123"
      ~conversation_id:(Some template.conversation.conversation_id) ~external_message_id:(Some ts)
      ~workspace_id:team_id ~extra_mentions:[] ~sender_keeper:None
      ~user_row_origin:Keeper_chat_store.Needs_append |> expect_value in
  let source = Payload.with_connector_attachments ~source
      [Payload.Slack_file { file_id = "F0123ABCD"; name; mimetype; size = None }]
      |> expect_value in
  let input = Payload.input_to_json ~message:body ~user_blocks:[] ~turn_instructions:None
      ~surface_context:None ~attachments:[] in
  let id = Keeper_fork_dialogue.slack_message_operation ~team:team_id ~channel:channel_id ~message:ts in
  let operation_id = Keeper_chat_operation.Operation_id.of_string id |> expect_value in
  Keeper_owner_registry.submit_operation ~base_path:base ~keeper_name ~operation_id ~source ~input
  |> Result.map_error Keeper_owner_registry.command_error_to_string |> expect_value |> ignore;
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let trigger event = Server_slack_event_intake.submit_event ~app:luna_app ~team_id:"T123"
      ~context_cache:(fresh_context_cache ()) ~deliver:ignore ingress
      ~dispatch_for_delivery:(fun _ -> fail "a committed file was redispatched")
      ~clock:(Eio.Stdenv.clock env) ~base_dir:base event in
  let retry sender_team_id = slack_message ~ts ~sender_team_id ~text:"" () in
  let ambient = ambient_admit env sw base ~team_id:"T123" in
  (match ambient (retry "T456") with
   | Error (Gw.Retryable_refusal _) -> ()
   | Ok _ -> fail "a changed writer acknowledged a prior operation");
  expect_ingress (ambient (retry "T123"));
  expect_ingress (trigger (retry "T123"));
  check (list string) "a prior file receipt remains the only operation" [ id ] (queued_ids base ~keeper_name)

let test_an_older_ambient_receipt_needs_both_commits () =
  with_luna_app @@ fun env sw base ->
  let module Chat = Keeper_chat_store in
  let keeper_name = "luna" and channel_id = "C123" and user_id = "U123" in
  let team_id = Some "T123" and ts = "1710000021.000005" in
  let original = record_external_attention ~base_dir:base ~keeper_name
      ~team_id ~channel_id ~channel_name:(Some "general") ~thread_ts:None ~ts ~user_id
      ~user_name:(Some "operator") ~content:"old admission" ~mentions_bot:false
      ~route:"ambient" ~urgency:Keeper_external_attention.Ambient |> expect_value in
  let event_id = original.event_id in
  let delivery_key = Keeper_chat_delivery_identity.Connector_message
      (Keeper_chat_delivery_identity.Request_id.of_string event_id |> expect_value) in
  let ambient = ambient_admit env sw base ~team_id:"T123" in
  let retry sender_team_id = ambient (slack_message ~ts ~sender_team_id ~text:"" ()) in
  let refused writer =
    match retry writer with
    | Error (Gw.Retryable_refusal _) -> ()
    | Ok _ -> fail "unproven ambient replay was acknowledged"
  in
  refused "T123";
  ignore (Chat.append_user_message_once ~base_dir:base ~keeper_name ~delivery_key
      ~content:original.content_preview ~sender_workspace_id:"T123"
      ~surface:original.conversation.surface ~conversation_id:original.conversation.conversation_id
      ~external_message_id:ts ~speaker:{ speaker_id = Some user_id; speaker_name = Some "operator"
                                       ; speaker_authority = Chat.External } () |> expect_value);
  refused "T123";
  let channel = Keeper_continuation_channel.slack ~team_id ~channel_id ~thread_ts:None
      ~user_id ~sender_team_id:None |> expect_value in
  (match Server_connector_attention_delivery.deliver ~base_path:base ~keeper_name ~event_id ~channel
         |> expect_value with
   | Server_connector_attention_delivery.Enqueued -> ()
   | Already_present -> fail "the first delivery found its event in the queue");
  refused "T456";
  expect_ingress (retry "T123");
  check int "one original chat row" 1 (List.length (Chat.load_all ~base_dir:base ~keeper_name));
  check int "one original wake" 1 (List.length (pending_queue base))

let test_slack_file_payload_roundtrip () =
  let module Payload = Keeper_chat_operation_payload in
  let route =
    Keeper_continuation_channel.slack ~sender_team_id:None ~team_id:(Some "T123")
      ~channel_id:"C123" ~thread_ts:(Some "1700000000.000100") ~user_id:"U123"
    |> expect_value
  in
  let slack_source ~external_message_id =
    Payload.source_to_json ~submitted_by:"slack-user" ~thread_id:"keeper:luna"
      ~continuation_channel:route
      ~surface:
        (Surface_ref.Slack
           { team_id = Some "T123"
           ; channel_id = "C123"
           ; channel_name = None
           ; thread_ts = Some "1700000000.000100"
           })
      ~channel:"slack" ~channel_user_id:"U123" ~channel_user_name:"alice"
      ~channel_workspace_id:"T123" ~conversation_id:None ~external_message_id
      ~workspace_id:(Some "T123") ~extra_mentions:[] ~sender_keeper:None
      ~user_row_origin:Keeper_chat_store.Needs_append
    |> expect_value
  in
  let file =
    Payload.Slack_file
      { file_id = "F0123ABCD"
      ; name = Some "notes.md"
      ; mimetype = Some "text/markdown"
      ; size = Some 42
      }
  in
  let bare =
    Payload.Slack_file
      { file_id = "F0123ABCE"; name = None; mimetype = None; size = None }
  in
  let message = Some "1700000000.000100" in
  let encoded =
    Payload.with_connector_attachments ~source:(slack_source ~external_message_id:message)
      [ file; bare ]
    |> expect_value
  in
  (match Payload.source_of_json encoded with
   | Ok decoded ->
     check bool "a Slack file and its missing fields round-trip" true
       (decoded.connector_attachments = [ file; bare ])
   | Error detail -> fail detail);
  check bool "rejects a Slack file without external_message_id" true
    (Result.is_error
       (Payload.with_connector_attachments ~source:(slack_source ~external_message_id:None)
          [ file ]));
  check bool "rejects a blank file id" true
    (Result.is_error
       (Payload.with_connector_attachments ~source:(slack_source ~external_message_id:message)
          [ Payload.Slack_file
              { file_id = " "; name = None; mimetype = None; size = None } ]));
  check bool "rejects a duplicate file id" true
    (Result.is_error
       (Payload.with_connector_attachments ~source:(slack_source ~external_message_id:message)
          [ file; file ]));
  check bool "rejects Discord_file on Slack source" true
    (Result.is_error
       (Payload.with_connector_attachments ~source:(slack_source ~external_message_id:message)
          (Payload.discord_files [ "100005" ])));
  let legacy_url_shape =
    match encoded with
    | `Assoc fields ->
      `Assoc
        (List.map
           (fun (key, value) ->
              if String.equal key "connector_attachments" then
                ( key
                , `List
                    [ `Assoc
                        [ "kind", `String "slack_file"
                        ; "file_id", `String "F0123ABCD"
                        ; "name", `String "notes.md"
                        ; "mimetype", `String "text/markdown"
                        ; "size", `Int 42
                        ; "url", `String "https://files.slack.com/files-pri/T123-F0123ABCD/download/notes.md"
                        ]
                    ] )
              else (key, value))
           fields)
    | _ -> fail "encoded source is not an object"
  in
  check bool "refuses legacy Slack attachment carrying a url field" true
    (Result.is_error (Payload.source_of_json legacy_url_shape));
  (* Hard cut: an operation queued before this build kept a stored image
     ID; the reader refuses it rather than reading it another way. *)
  let old_shape =
    match encoded with
    | `Assoc fields ->
      `Assoc
        (List.map
           (fun (key, value) ->
              if String.equal key "connector_attachments" then
                ( key
                , `List
                    [ `Assoc
                        [ "kind", `String "slack_image"
                        ; "attachment_id", `String ("att_" ^ String.make 64 'a')
                        ]
                    ] )
              else (key, value))
           fields)
    | _ -> fail "encoded source is not an object"
  in
  check bool "refuses the old slack_image attachment" true
    (Result.is_error (Payload.source_of_json old_shape))

let test_inbound_slack_files_ride_the_operation () =
  with_luna_app @@ fun env sw base ->
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let clock = Eio.Stdenv.clock env in
  let download_url = "https://files.slack.com/files-pri/T123-F0123ABCD/download/shot.png" in
  let event =
    Gw.Message_create
      { channel_id = "C123"
      ; thread_ts = None
      ; user_id = "U123"
      ; user_name = Some "alice"
      ; text = "look at this"
      ; blocks = Slack_block_text.none
      ; ts = "1765400100.000100"
      ; parent_user_id = None
      ; mentioned_user_ids = [ "U_BOT" ]
      ; mentions_bot = true
      ; bot_id = None
      ; files =
          [ { Gw.if_id = "F0123ABCD"
            ; if_name = Some "shot.png"
            ; if_mimetype = Some "image/png"
            ; if_size = Some 68
            ; if_permalink = Some "https://team.slack.com/files/F0123ABCD"
            ; if_access = Some Gw.Visible
            ; if_url_private = Some "https://files.slack.com/files-pri/T123-F0123ABCD/shot.png"
            ; if_url_private_download = Some download_url; if_preview_url = None
            }
          ; { Gw.if_id = "F0123ABCE"
            ; if_name = None
            ; if_mimetype = None
            ; if_size = None
            ; if_permalink = None
            ; if_access = None
            ; if_url_private = None
            ; if_url_private_download = None; if_preview_url = None
            }
          ]
      ; conversation = Some Gw.Public_channel
      ; team_id = Some "T123"; sender_team_id = None
      ; context_entities = []
      }
  in
  let observed = ref None in
  let fork_candidate = ref None in
  let submit event =
    Server_slack_event_intake.submit_event ~context_cache:(fresh_context_cache ()) ~app:luna_app ~deliver:(fun () -> ())
      ~team_id:"T123" ~bot_user_id:"B123" ingress
      ~dispatch_for_delivery:(fun (delivery : Gate_keeper_backend.connector_delivery)
          ~channel ~channel_user_id:_ ~channel_user_name:_ ~channel_workspace_id:_
          ~keeper_name ~idempotency_key ~metadata:_ ~content ->
        observed := Some (delivery.attachments, content);
        fork_candidate := delivery.fork_candidate;
        queued_receipt ~channel ~keeper_name ~idempotency_key)
      ~clock ~base_dir:base event
  in
  expect_ingress (submit event);
  (match !observed with
   | Some (attachments, content) ->
     check bool "each file rides the operation as Slack named it" true
       (attachments
        = [ Keeper_chat_operation_payload.Slack_file
              { file_id = "F0123ABCD"
              ; name = Some "shot.png"
              ; mimetype = Some "image/png"
              ; size = Some 68
              }
          ; Keeper_chat_operation_payload.Slack_file
              { file_id = "F0123ABCE"; name = None; mimetype = None; size = None }
          ]);
     check bool "the text keeps its file line" true
       (Astring.String.is_infix ~affix:"[file] shot.png" content)
   | None -> fail "the message was not dispatched");
  check bool "a message with files is not a text-only fork" true (!fork_candidate = None);
  let original = !observed in
  let replacement =
    { Gw.if_id = "F_REPLACEMENT"; if_name = Some "new.wav"; if_mimetype = Some "audio/wav"
    ; if_size = Some 123; if_permalink = None; if_access = Some Gw.Visible
    ; if_url_private = None; if_url_private_download = None; if_preview_url = None } in
  let repeated = { replacement with Gw.if_id = "F0123ABCD" } in
  let replay ~ts files =
    observed := None;
    expect_ingress
      (submit (slack_message ~ts ~conversation:(Some Gw.Public_channel) ~text:"" ~files ()))
  in
  List.iter
    (fun files ->
       replay ~ts:"1765400100.000100" files;
       check bool "first file IDs, metadata and text survive a changed retry" true
         (!observed = original);
       check bool "a retry without a file cannot become a fork" true (!fork_candidate = None))
    [ []; [ replacement; repeated; repeated ] ];
  let ts = "1765400100.000101" in
  expect_ingress
    (submit (slack_message ~ts ~conversation:(Some Gw.Public_channel) ~text:"original" ()));
  check bool "text-only fork is available" true (Option.is_some !fork_candidate);
  replay ~ts [ replacement ];
  check bool "the extra file never becomes input" true (!observed = Some ([], "original"));
  check bool "the original fork remains available" true (Option.is_some !fork_candidate);
  let ts = "1765400100.000103" in
  let legacy =
    record_external_attention ~base_dir:(Filename.concat base "old") ~keeper_name:"luna"
      ~team_id:(Some "T123") ~channel_id:"C123" ~channel_name:None ~thread_ts:None
      ~ts ~user_id:"U123" ~user_name:(Some "operator") ~content:"older file"
      ~mentions_bot:true ~route:"triggered" ~urgency:Keeper_external_attention.Mention
    |> expect_value in
  let legacy_file = Keeper_external_attention.attachment ~name:(Some "old.pdf")
      ~media_type:(Some "application/pdf") ~bytes:None in
  ignore (Keeper_external_attention.record_original ~base_path:base
      { legacy with attachments = Some [legacy_file] } |> expect_value);
  observed := None;
  (match submit (slack_message ~ts ~files:[replacement] ()) with
   | Error (Gw.Retryable_refusal _) -> ()
   | Ok _ -> fail "a row without its original admission cannot authorize a new turn");
  check bool "an unproven file cannot borrow a new ID or become text-only" true (!observed = None);
  let ts = "1765400100.000102" in
  replay ~ts [ replacement; replacement ];
  match !observed with
  | Some ([ Keeper_chat_operation_payload.Slack_file { file_id = "F_REPLACEMENT"; _ } ], _) -> ()
  | Some _ | None -> fail "queued the same file more than once"

let suites =
  [ ( "admission and receipts"
    , [ test_case "strict original history failure withholds ACK" `Quick test_unreadable_original_history_is_not_absence
      ; test_case "policy change beyond tail window keeps original ambient admission" `Quick test_policy_changed_retry_preserves_original_ambient
      ; test_case "policy change keeps original durable operation" `Quick test_policy_changed_retry_preserves_original_operation
      ; test_case "unknown original route refuses ACK" `Quick test_unknown_original_route_refuses_ack
      ; test_case "an unreadable attention log withholds the thread ACK" `Quick
            test_an_unreadable_attention_log_withholds_the_thread_ack
      ; test_case "transport refusal and exception withhold ACK" `Quick test_transport_refusal_and_exception_withhold_ack
      ; test_case "a personal Keeper records ambient messages without waking" `Quick
            test_personal_keeper_records_ambient_without_waking
      ; test_case "ambient original survives lost ACK and consumption" `Quick test_ambient_original_survives_lost_ack_and_consumption
      ; test_case "ambient mentions read by names seen before" `Quick test_ambient_mentions_read_by_names_seen_before
      ; test_case "partial ambient failure keeps original without ACK" `Quick test_partial_ambient_failure_retains_original_without_ack
      ; test_case "triggered unproven reply withholds ACK" `Quick test_triggered_unproven_dispatch_withholds_ack
      ; test_case "an app's message retains exact Slack ts" `Quick
            test_an_app_message_queues_exact_slack_ts
      ; test_case "both lanes record a message's files" `Quick
            test_both_lanes_record_the_files_of_a_message
      ; test_case "only the original author's words produce mentions" `Quick
            test_only_authored_mentions_survive_enrichment_and_retry
      ; test_case "message and app_mention keep the original admission" `Quick
            test_message_and_mention_keep_the_first_admission
      ; test_case "a previous file receipt is confirmed without dispatch" `Quick
            test_an_older_file_receipt_is_verified_without_dispatch
      ; test_case "a previous ambient receipt needs both commits" `Quick
            test_an_older_ambient_receipt_needs_both_commits
      ; test_case "Slack file operation payload roundtrip, validation, hard cut" `Quick
            test_slack_file_payload_roundtrip
      ; test_case "inbound Slack files ride the operation without a download" `Quick
            test_inbound_slack_files_ride_the_operation
      ] )
  ]
