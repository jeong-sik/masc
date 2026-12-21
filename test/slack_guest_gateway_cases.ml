(* A Keeper's Slack guests at the gateway (RFC
   a-keeper-answers-its-slack-guests §3.1, §3.2, §3.5, §3.6), against a real
   zone ({!Slack_sender_gate_rig}): what is written to the guest inbox, who
   is told what, which thread replies reach the inbox, and which bot token a
   guest's answer is posted with. *)

open Alcotest
open Masc
module Rig = Slack_sender_gate_rig
module Access = Slack_sender_access
module G = Server_slack_in_process_gateway
module Gw = Slack_gateway_state

let guest = "U0GUEST1"

let ok_or_fail = function
  | Ok value -> value
  | Error (_ : Authz_id.error) -> fail "not a Slack id"
;;

let guest_subject =
  Authz_slack_guest_event.Person
    { team_id = ok_or_fail (Authz_types.Slack_team_id.of_string Rig.team)
    ; slack_user_id = ok_or_fail (Authz_types.Slack_user_id.of_string guest)
    }
;;

let channel_subject ~team ~channel_id =
  Authz_slack_guest_event.Channel
    { team_id = ok_or_fail (Authz_types.Slack_team_id.of_string team)
    ; channel_id = ok_or_fail (Authz_types.Slack_channel_id.of_string channel_id)
    }
;;

let thread_label = function
  | Keeper_slack_guest_conversation.Thread root -> "thread " ^ root
  | Keeper_slack_guest_conversation.Direct_message -> "direct message"
;;

(* Everything a [received] row holds, in one line. *)
let row_label (row : Keeper_slack_guest_inbox_line.received) =
  let key = row.conversation in
  String.concat " | "
    [ key.engine_name
    ; key.team_id
    ; key.channel_id
    ; thread_label key.thread
    ; Authz_types.Slack_team_id.to_string key.sender.team
    ; Authz_types.Slack_user_id.to_string key.sender.user
    ; Authz_types.Slack_guest_grant_id.to_string row.grant_id
    ; row.text
    ; Keeper_slack_guest_inbox_line.Ts.to_string row.ts
    ]
;;

let rows (rig : Rig.t) = List.map row_label (rig.guest_rows ())

let threads (rig : Rig.t) =
  List.map
    (fun (row : Keeper_slack_guest_inbox_line.received) -> thread_label row.conversation.thread)
    (rig.guest_rows ())
;;

(* A reply in [root]'s thread that mentions nobody. *)
let reply (rig : Rig.t) ?(text = "and one more thing") ~root ~user_id ~ts () =
  Rig.receipt_label
    (rig.thread (Rig.message ~thread_ts:(Some root) ~mentions_bot:false ~text ~user_id ~ts ()))
;;

(* A guest writes to the Keeper's own app in a direct message: the message
   is written to the guest inbox, as the conversation of the whole direct
   message, and Slack is ACKed. Nothing reaches the Keeper's attention
   record or its queue, and the runner is woken once. *)
let a_guest_s_direct_message_lands_in_the_guest_inbox () =
  Rig.with_rig @@ fun rig ->
  let grant = Rig.grant_guest rig guest_subject in
  let dm =
    Rig.message ~channel_id:"D0GUEST" ~thread_ts:None ~conversation:(Some Gw.Direct_message)
      ~team_id:(Some Rig.team) ~mentions_bot:false ~user_id:guest ~ts:"1710000000.000201" ()
  in
  check string "acknowledged once written" "durable" (Rig.receipt_label (rig.own_app dm));
  rig.drain ();
  check (list string) "one row"
    [ String.concat " | "
        [ Rig.keeper; Rig.team; "D0GUEST"; "direct message"; Rig.team
        ; guest; grant; "wake the keeper"; "1710000000.000201" ] ]
    (rows rig);
  check (list string) "the runner is woken" [ Rig.keeper ] !(rig.woken);
  check int "no turn" 0 !(rig.turns);
  check (pair int int) "nothing in the Keeper's attention or queue" (0, 0) (rig.kept ());
  check (list string) "no notice" [] !(rig.ephemerals)
;;

(* The app's Messages tab is the guest's one conversation with the app, as
   a direct message is: a message in a thread there is not a conversation
   of its own. *)
let the_messages_tab_is_one_conversation () =
  Rig.with_rig @@ fun rig ->
  let (_ : string) = Rig.grant_guest rig guest_subject in
  let in_tab ~thread_ts ~ts =
    let submit = if Option.is_some thread_ts then rig.own_app_thread else rig.own_app in
    Rig.receipt_label
      (submit
         (Rig.message ~channel_id:"D0HOME" ~thread_ts ~conversation:(Some Gw.App_home_messages)
            ~team_id:(Some Rig.team) ~mentions_bot:(Option.is_none thread_ts) ~user_id:guest ~ts ()))
  in
  check string "a message" "durable" (in_tab ~thread_ts:None ~ts:"1710000000.000701");
  check string "one in a thread" "durable"
    (in_tab ~thread_ts:(Some "1710000000.000701") ~ts:"1710000000.000702");
  check (list string) "both in the one conversation" [ "direct message"; "direct message" ]
    (threads rig)
;;

(* A message without text, such as one that only carries a file, is not
   written: the guest is told, and Slack is ACKed. *)
let a_guest_s_message_without_text_is_not_written () =
  Rig.with_rig @@ fun rig ->
  let (_ : string) = Rig.grant_guest rig guest_subject in
  let blank =
    Rig.message ~channel_id:"D0GUEST" ~thread_ts:None ~conversation:(Some Gw.Direct_message)
      ~team_id:(Some Rig.team) ~text:" " ~mentions_bot:false ~user_id:guest ~ts:"1710000000.000202" ()
  in
  check string "acknowledged" "empty_message" (Rig.receipt_label (rig.own_app blank));
  rig.drain ();
  check (list string) "no row" [] (rows rig);
  check (list string) "nobody woken" [] !(rig.woken);
  check (list string) "told once, to write"
    [ Server_slack_guest_notice.text Server_slack_guest_notice.No_text ]
    !(rig.ephemerals)
;;

(* With no runner running, a guest's message is still written and ACKed:
   the row waits for the next runner start. The guest is told, once per
   row, that the Keeper cannot answer now. A running runner is woken
   instead, and nobody is told. *)
let a_guest_s_message_with_no_runner_running_is_kept_and_told () =
  Rig.with_rig @@ fun rig ->
  let (_ : string) = Rig.grant_guest rig guest_subject in
  let mention ~ts = Rig.message ~thread_ts:None ~user_id:guest ~ts () in
  let running = Atomic.get G.guest_runner in
  Atomic.set G.guest_runner G.Not_running;
  let first = mention ~ts:"1710000000.001101" in
  check string "acknowledged once written" "durable" (Rig.receipt_label (rig.submit first));
  check string "its second event" "durable" (Rig.receipt_label (rig.submit first));
  rig.drain ();
  check int "written" 1 (List.length (rig.guest_rows ()));
  check (list string) "nobody woken" [] !(rig.woken);
  check (list string) "told once that the Keeper cannot answer now"
    [ Server_slack_guest_notice.text Server_slack_guest_notice.Cannot_answer ]
    !(rig.ephemerals);
  Atomic.set G.guest_runner running;
  check string "with a runner running" "durable"
    (Rig.receipt_label (rig.submit (mention ~ts:"1710000000.001102")));
  rig.drain ();
  check int "written too" 2 (List.length (rig.guest_rows ()));
  check (list string) "the runner is woken" [ Rig.keeper ] !(rig.woken);
  check int "nobody told again" 1 (List.length !(rig.ephemerals))
;;

(* A guest's message longer than a connector message may be is dropped as
   the owner's is: not written, nobody woken, and, as on the owner's turn
   path, nothing told. *)
let a_guest_s_message_over_the_limit_is_not_written () =
  Rig.with_rig @@ fun rig ->
  let (_ : string) = Rig.grant_guest rig guest_subject in
  Masc_test_deps.with_process_env "MASC_CHANNEL_GATE_MAX_CONTENT_LENGTH" (Some "32") @@ fun () ->
  let long ~user_id ~ts =
    Rig.receipt_label
      (rig.submit (Rig.message ~thread_ts:None ~text:(String.make 64 'x') ~user_id ~ts ()))
  in
  check string "the owner's" "oversized_message" (long ~user_id:"U0ADMIN1" ~ts:"1710000000.000801");
  check string "the guest's" "oversized_message" (long ~user_id:guest ~ts:"1710000000.000802");
  rig.drain ();
  check (list string) "no row" [] (rows rig);
  check (list string) "nobody woken" [] !(rig.woken);
  check int "no turn" 0 !(rig.turns);
  check (list string) "nobody is told" [] !(rig.ephemerals)
;;

(* Slack sends a [message] and an [app_mention] for one mention, and sends
   an event again when the ACK was late: one row. Every ACK wakes the
   runner, since the write or the wake of an earlier one may have failed
   after its row landed. A channel message opens the conversation of the
   thread it roots. *)
let a_guest_s_message_is_written_once () =
  Rig.with_rig @@ fun rig ->
  let grant = Rig.grant_guest rig guest_subject in
  let ts = "1710000000.000203" in
  let mention = Rig.message ~thread_ts:None ~user_id:guest ~ts () in
  check string "the message" "durable" (Rig.receipt_label (rig.submit mention));
  check string "sent again" "durable" (Rig.receipt_label (rig.submit mention));
  check string "its app_mention" "durable"
    (Rig.receipt_label
       (rig.submit
          (Gw.App_mention
             { channel_id = Rig.channel; thread_ts = None; user_id = guest; user_name = None
             ; text = "wake the keeper"; ts; bot_id = None; files = []; team_id = Some Rig.host_team
             ; sender_team_id = Some Rig.team })));
  rig.drain ();
  check (list string) "one row"
    [ String.concat " | "
        [ Rig.keeper; Rig.host_team; Rig.channel; "thread " ^ ts; Rig.team; guest
        ; grant; "wake the keeper"; ts ] ]
    (rows rig);
  check (list string) "each ACK wakes the runner" [ Rig.keeper; Rig.keeper; Rig.keeper ]
    !(rig.woken);
  check int "no turn" 0 !(rig.turns)
;;

(* Both events of one mention name the workspace of their wrapper, which
   is not the gateway's own here: whichever is written first, the
   conversation is the same. *)
let both_events_of_a_mention_name_one_conversation () =
  Rig.with_rig @@ fun rig ->
  let (_ : string) = Rig.grant_guest rig guest_subject in
  let wrapper = "T0WRAPPER" in
  let ts = "1710000000.000901" in
  let decoded event_type extra =
    match
      Gw.decode_event ~bot_user_id:(Some "UBOT") ~team_id:(Some wrapper) ~event_type
        ~payload:
          (`Assoc
             ([ "type", `String event_type; "channel", `String Rig.channel
              ; "user", `String guest; "text", `String "wake the keeper"; "ts", `String ts
              ; "user_team", `String Rig.team ]
              @ extra))
    with
    | Ok event -> event
    | Error detail -> fail detail
  in
  check string "the app_mention first" "durable"
    (Rig.receipt_label (rig.submit (decoded "app_mention" [])));
  check string "then its message" "durable"
    (Rig.receipt_label (rig.submit (decoded "message" [ "channel_type", `String "channel" ])));
  check (list string) "one row, in the wrapper's workspace" [ wrapper ]
    (List.map
       (fun (row : Keeper_slack_guest_inbox_line.received) -> row.conversation.team_id)
       (rig.guest_rows ()))
;;

(* The gate and the turn judge one place (RFC
   a-slack-guest-speaks-in-the-keepers-chat-queue §3.1): a channel is named
   by the gateway's team, which the message's continuation carries. In a
   Slack Connect channel the event names another workspace; a grant of the
   channel in the gateway's team admits its writer at the gate, and the turn
   start reads the same guest from the continuation. *)
let the_gate_and_the_turn_judge_one_channel () =
  Rig.with_rig @@ fun rig ->
  let (_ : string) =
    Rig.grant_guest ~draw:"grant-channel" rig
      (channel_subject ~team:Rig.host_team ~channel_id:Rig.channel)
  in
  let stranger = "U0STRANGER" in
  let ts = "1710000000.001101" in
  check string "the gate, an event naming another workspace" "durable"
    (Rig.receipt_label
       (rig.submit
          (Rig.message ~thread_ts:None ~team_id:(Some "T0CONNECT") ~user_id:stranger ~ts ())));
  let route =
    match
      Keeper_continuation_channel.slack ~sender_team_id:(Some Rig.team)
        ~team_id:(Some Rig.host_team) ~channel_id:Rig.channel ~thread_ts:(Some ts)
        ~user_id:stranger
    with
    | Ok route -> route
    | Error detail -> fail detail
  in
  check bool "the turn start" true
    (match Keeper_turn_principal.chat_writer ~keeper_name:Rig.keeper (Some route) with
     | Slack_turn_admission_laws.Guest -> true
     | Slack_turn_admission_laws.Allowed _ | Slack_turn_admission_laws.Refused
     | Slack_turn_admission_laws.Zone_unreadable | Slack_turn_admission_laws.Links_off
     | Slack_turn_admission_laws.No_environment | Slack_turn_admission_laws.Not_slack -> false)
;;

(* A grant of a channel lets anyone writing in it in, through the gateway,
   and names no direct message, nor the app's Messages tab, even of the
   same id. *)
let a_channel_grant_admits_its_channel_and_no_direct_message () =
  Rig.with_rig @@ fun rig ->
  let in_channel =
    Rig.grant_guest ~draw:"grant-channel" rig
      (channel_subject ~team:Rig.host_team ~channel_id:Rig.channel)
  in
  let (_ : string) =
    Rig.grant_guest ~draw:"grant-dm" rig (channel_subject ~team:Rig.team ~channel_id:"D0GUEST")
  in
  let stranger = "U0STRANGER" in
  check string "a mention in the channel" "durable"
    (Rig.receipt_label (rig.submit (Rig.message ~thread_ts:None ~user_id:stranger ~ts:"1710000000.001001" ())));
  let to_app conversation ~ts =
    Rig.receipt_label
      (rig.own_app
         (Rig.message ~channel_id:"D0GUEST" ~thread_ts:None ~conversation:(Some conversation)
            ~team_id:(Some Rig.team) ~mentions_bot:false ~user_id:stranger ~ts ()))
  in
  check string "a direct message" "sender_not_linked"
    (to_app Gw.Direct_message ~ts:"1710000000.001002");
  check string "the Messages tab" "sender_not_linked"
    (to_app Gw.App_home_messages ~ts:"1710000000.001003");
  rig.drain ();
  check (list string) "one row, by the channel's grant" [ in_channel ]
    (List.map
       (fun (row : Keeper_slack_guest_inbox_line.received) ->
         Authz_types.Slack_guest_grant_id.to_string row.grant_id)
       (rig.guest_rows ()));
  check (list string) "both direct writers are told to ask for a guest code"
    [ Rig.told ~by_direct_message:true Access.Not_linked; Rig.told ~by_direct_message:true Access.Not_linked ]
    !(rig.ephemerals)
;;

(* A guest calls the Keeper once: their reply in that thread, which
   mentions nobody, is the next message of the same conversation. A reply
   in a thread no guest called stays ambient, where no guest is taken. *)
let a_thread_a_guest_called_is_joined () =
  Rig.with_rig @@ fun rig ->
  let (_ : string) = Rig.grant_guest rig guest_subject in
  let root = "1710000000.000301" in
  check string "the call" "durable"
    (Rig.receipt_label (rig.submit (Rig.message ~thread_ts:None ~user_id:guest ~ts:root ())));
  check string "the reply" "durable" (reply rig ~root ~user_id:guest ~ts:"1710000000.000302" ());
  check string "a reply where no guest called" "sender_not_linked"
    (reply rig ~root:"1710000000.000400" ~user_id:guest ~ts:"1710000000.000401" ());
  rig.drain ();
  check (list string) "both in the thread's conversation" [ "thread " ^ root; "thread " ^ root ]
    (threads rig);
  check (list string) "texts" [ "wake the keeper"; "and one more thing" ]
    (List.map (fun (row : Keeper_slack_guest_inbox_line.received) -> row.text) (rig.guest_rows ()));
  check int "no turn" 0 !(rig.turns);
  check (list string) "nobody is told" [] !(rig.ephemerals)
;;

(* A thread a guest called is joined for guests only. Everyone else's reply
   there keeps the ambient route, silently: an unlinked bystander is not
   told at each reply to ask for a guest code, a linked person the Keeper
   refuses is not told either, and the owner's reply wakes the Keeper
   without a turn. *)
let a_guest_called_thread_is_ambient_for_everyone_else () =
  Rig.with_rig @@ fun rig ->
  let (_ : string) = Rig.grant_guest rig guest_subject in
  let root = "1710000000.000501" in
  check string "the guest's call" "durable"
    (Rig.receipt_label (rig.submit (Rig.message ~thread_ts:None ~user_id:guest ~ts:root ())));
  check string "an unlinked bystander" "sender_not_linked"
    (reply rig ~root ~user_id:"U0STRANGER" ~ts:"1710000000.000502" ());
  check string "a linked person the Keeper refuses" "sender_not_allowed"
    (reply rig ~root ~user_id:"U0MEMBER1" ~ts:"1710000000.000503" ());
  check string "the owner" "durable" (reply rig ~root ~user_id:"U0ADMIN1" ~ts:"1710000000.000504" ());
  rig.drain ();
  check int "no turn" 0 !(rig.turns);
  check (pair int int) "the owner's reply is sat in on" (1, 1) (rig.kept ());
  check int "only the guest's call is in the guest inbox" 1 (List.length (rig.guest_rows ()));
  check (list string) "nobody is told" [] !(rig.ephemerals)
;;

(* A guest inbox that does not load holds back only a guest's reply: the
   owner's and a bystander's replies take the ambient route without
   reading it. *)
let an_inbox_that_does_not_load_holds_back_only_guests () =
  Rig.with_rig @@ fun rig ->
  let (_ : string) = Rig.grant_guest rig guest_subject in
  let base_path = Env_config_core.base_path () in
  let path = Keeper_slack_guest_inbox.path ~base_path ~engine_name:Rig.keeper in
  if Sys.command ("mkdir -p " ^ Filename.quote (Filename.dirname path)) <> 0 then
    fail "no inbox folder";
  Out_channel.with_open_gen [ Open_wronly; Open_creat; Open_trunc; Open_binary ] 0o600 path
    (fun channel -> output_string channel "{\"not\":\"a row\"}\n");
  let unreadable () =
    match Keeper_slack_guest_inbox.load ~base_path ~engine_name:Rig.keeper with
    | Error (_ : Keeper_slack_guest_inbox.error) -> ()
    | Ok (_ : Keeper_slack_guest_inbox.t) -> fail "the inbox loaded a row it cannot read"
  in
  unreadable ();
  let root = "1710000000.000601" in
  check string "the owner" "durable" (reply rig ~root ~user_id:"U0ADMIN1" ~ts:"1710000000.000602" ());
  check string "a bystander" "sender_not_linked"
    (reply rig ~root ~user_id:"U0STRANGER" ~ts:"1710000000.000603" ());
  check string "the guest is asked again" "retryable"
    (reply rig ~root ~user_id:guest ~ts:"1710000000.000604" ());
  unreadable ()
;;

(* ---- the bot token a guest's answer is posted with (§3.6) ---- *)

let token_label = function
  | Ok token -> "token " ^ token
  | Error Slack_app.Slack_disabled -> "slack disabled"
  | Error (Slack_app.Slack_config_invalid (_ : string)) -> "config invalid"
  | Error (Slack_app.App_unreachable Slack_app.No_app_file) -> "no app file"
  | Error (Slack_app.App_unreachable (Slack_app.App_not_started (_ : Slack_app.refusal))) ->
    "not started"
  | Error (Slack_app.App_unreachable Slack_app.App_verifying) -> "verifying"
  | Error (Slack_app.App_unreachable (Slack_app.App_closed Slack_app.Gateway_unavailable)) ->
    "closed, no gateway"
  | Error (Slack_app.App_unreachable (Slack_app.App_closed (Slack_app.Identity _))) ->
    "closed, identity"
  | Error (Slack_app.App_unreachable (Slack_app.App_closed (Slack_app.Rejected _))) ->
    "closed, rejected"
;;

let with_keeper_apps entries f =
  Fun.protect
    ~finally:(fun () -> Slack_apps.set_keeper_apps ~folder_problems:[] [])
    (fun () ->
      Slack_apps.set_keeper_apps ~folder_problems:[] entries;
      f ())
;;

let starting = [ Rig.keeper, Slack_apps.Starting { bot_token = "xoxb-own" } ]

let hello ~app_id =
  Slack_apps.claim_keeper_hello ~keeper_name:Rig.keeper
    ~bot:{ Slack_app.bot_user_id = "U0OWNBOT"; team_id = Rig.team; bot_app_id = "A0OWN"; bot_name = None; team_name = None }
    ~app_id:(Some app_id)
;;

(* A Keeper's app answers with its own token once its [hello] opened it: an
   app that closed, or a Keeper without an app file, posts nothing. *)
let each_app_answers_with_its_own_token () =
  Rig.with_temp_base @@ fun () ->
  Eio_main.run @@ fun env ->
  let token () = token_label (Slack_apps.bot_token_for ~keeper_name:Rig.keeper) in
  let posted () =
    match
      G.send_reply ~keeper_name:Rig.keeper ~clock:(Eio.Stdenv.clock env) ~channel_id:Rig.channel
        ~thread_ts:"1710000000.000001" ~text:"an answer"
    with
    | Error (G.Reply_app_unreachable error) -> "unreachable: " ^ token_label (Error error)
    | Error (G.Reply_not_sent (_ : Slack_rest_client.error)) -> "sent and failed"
    | Ok (_ : string) -> "sent"
  in
  with_keeper_apps starting (fun () ->
    check string "a Keeper app before its hello" "verifying" (token ());
    (match hello ~app_id:"A0OWN" with
     | Ok () -> ()
     | Error (_ : Slack_app.identity_rejection) -> fail "the hello did not open the app");
    check string "an open Keeper app" "token xoxb-own" (token ()));
  with_keeper_apps starting (fun () ->
    (match hello ~app_id:"A0SOMEONE" with
     | Error (_ : Slack_app.identity_rejection) -> ()
     | Ok () -> fail "a hello of another app id opened the app");
    check string "a closed Keeper app" "unreachable: closed, identity" (posted ()));
  with_keeper_apps [] (fun () ->
    check string "a Keeper without an app file" "unreachable: no app file" (posted ()))
;;

let cases =
  [ test_case "a direct message" `Quick a_guest_s_direct_message_lands_in_the_guest_inbox
  ; test_case "the Messages tab" `Quick the_messages_tab_is_one_conversation
  ; test_case "no text" `Quick a_guest_s_message_without_text_is_not_written
  ; test_case "no runner running" `Quick a_guest_s_message_with_no_runner_running_is_kept_and_told
  ; test_case "over the limit" `Quick a_guest_s_message_over_the_limit_is_not_written
  ; test_case "written once" `Quick a_guest_s_message_is_written_once
  ; test_case "one conversation per mention" `Quick both_events_of_a_mention_name_one_conversation
  ; test_case "a channel grant" `Quick a_channel_grant_admits_its_channel_and_no_direct_message
  ; test_case "the gate and the turn" `Quick the_gate_and_the_turn_judge_one_channel
  ; test_case "a thread the guest called" `Quick a_thread_a_guest_called_is_joined
  ; test_case "everyone else in that thread" `Quick a_guest_called_thread_is_ambient_for_everyone_else
  ; test_case "an inbox that does not load" `Quick an_inbox_that_does_not_load_holds_back_only_guests
  ]
;;

let reply_token_cases =
  [ test_case "each app's own token" `Quick each_app_answers_with_its_own_token ]
;;
