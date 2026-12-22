(* A guest code sent to a Keeper's own app by direct message (user decision
   2026-12-18), against a real zone ({!Slack_sender_gate_rig}): a writer the
   Keeper does not answer becomes its guest, with the person who took the
   code as the author, and runs no turn; their next message reaches the
   guest inbox. A reserved invitation never becomes conversational text. *)

open Alcotest
open Masc
module Rig = Slack_sender_gate_rig
module Codes = Slack_guest_codes
module Gw = Slack_gateway_state

let stranger = "U0STRANGER"
let welcomed = "이 Keeper의 손님이 됐어요. 이제 하고 싶은 말을 보내 주세요."
let not_welcomed = "손님이 되지 못했어요. 코드를 준 분에게 새 코드를 받아 다시 보내 주세요."
let already_answered = "이 Keeper와는 이미 대화할 수 있어요. 코드 없이 하고 싶은 말을 보내 주세요."
let not_passed_on = "코드가 든 글은 Keeper에게 전하지 않았어요. "
let send_it_alone = not_passed_on ^ "Keeper 앱의 DM에 코드만 적어 보내 주세요."
let no_good_here =
  "손님이 되지 못했어요. 코드는 초대받은 Keeper의 앱에서만 쓸 수 있어요. 앱이 맞으면 코드를 준 분에게 새 코드를 받아 보내 주세요."
let not_allowed = "이 Slack 계정에 연결된 masc 계정은 이 Keeper와 대화할 수 없습니다."

let engine_name name =
  match Authz_types.Engine_name.of_string name with
  | Ok engine_name -> engine_name
  | Error (_ : Authz_id.error) -> fail ("not an engine name: " ^ name)
;;

let owner_link (rig : Rig.t) =
  Masc_test_rbac_fixture.slack_owner_link rig.fixture ~keeper:Rig.keeper
;;

let take_invitation rig ?(keeper = Rig.keeper) ?(now = Ptime_clock.now ()) author =
  let owner_link = owner_link rig in
  match Codes.issue Server_slack_guest_codes.store ~now ~owner_link ~author ~engine_name:(engine_name keeper) with
  | Ok issued -> issued
  | Error error -> fail (Authz_id.error_to_string error)
;;

let take_code rig ?keeper ?now author = (take_invitation rig ?keeper ?now author).code

(* Whether [code] of [keeper] is still live: spent here. *)
let still_live ?(keeper = Rig.keeper) code =
  Option.is_some
    (Codes.redeem
       Server_slack_guest_codes.store
       ~now:(Ptime_clock.now ())
       ~engine_name:(engine_name keeper)
       code)
;;

let direct ~user_id ~text ~ts =
  Rig.message ~channel_id:"D0GUESTCODE" ~thread_ts:None ~conversation:(Some Gw.Direct_message)
    ~team_id:(Some Rig.team) ~sender_team_id:(Some Rig.team) ~mentions_bot:false ~user_id ~text ~ts ()
;;

let sent (rig : Rig.t) ~user_id ~text ~ts = Rig.receipt_label (rig.own_app (direct ~user_id ~text ~ts))

let a_stranger_becomes_a_guest_by_sending_a_code () =
  Rig.with_rig @@ fun rig ->
  let code = take_code rig rig.fixture.admin_user_id in
  check string "acknowledged, no turn" "guest_code_sent"
    (sent rig ~user_id:stranger ~text:("  " ^ code ^ "\n") ~ts:"1710000000.000801");
  rig.drain ();
  check int "no turn" 0 !(rig.turns);
  check int "the code is not a guest message" 0 (List.length (rig.guest_rows ()));
  check (list string) "told they are a guest" [ welcomed ] !(rig.ephemerals);
  check bool "the code is spent" false (still_live code);
  rig.ephemerals := [];
  check string "Slack sends the same message again" "guest_code_sent"
    (sent rig ~user_id:stranger ~text:("  " ^ code ^ "\n") ~ts:"1710000000.000801");
  rig.drain ();
  check (list string) "the guest is not told that it failed" [ already_answered ] !(rig.ephemerals);
  check string "the next message is a guest's" "durable"
    (sent rig ~user_id:stranger ~text:"안녕하세요" ~ts:"1710000000.000802");
  check (list string) "in the guest inbox" [ "안녕하세요" ]
    (List.map (fun (row : Keeper_slack_guest_inbox_line.received) -> row.text) (rig.guest_rows ()))
;;

let a_new_grant_withdraws_the_original_welcome () =
  Rig.with_rig @@ fun rig ->
  let author = rig.fixture.admin_user_id in
  check string "invitation handled" "guest_code_sent"
    (sent rig ~user_id:stranger ~text:(take_code rig author) ~ts:"1710000000.000810");
  let zone = rig.fixture.zone in
  let trusted = Result.get_ok (Authz_zone.read zone) in
  let team_id = Result.get_ok (Authz_types.Slack_team_id.of_string Rig.team) in
  let slack_user_id = Result.get_ok (Authz_types.Slack_user_id.of_string stranger) in
  let grant =
    Result.get_ok
      (Authz_slack_guest.admits trusted ~engine_name:(engine_name Rig.keeper) ~team_id ~slack_user_id)
  in
  Rig.check_replaced_notice rig ~replace:(fun () ->
    Result.get_ok (Authz_slack_guest.revoke zone ~author grant);
    ignore (Rig.grant_guest rig (Authz_slack_guest_event.Person { team_id; slack_user_id })))
;;

(* Reinstalling the same app id elsewhere is not a transfer. Keep the same
   code, guest and sender across the change so that only the receiver varies. *)
let the_registered_workspace_controls_invites_and_delivery () =
  Rig.with_rig @@ fun rig ->
  let invite = take_code rig rig.fixture.admin_user_id in
  let message ~team ~user_id ~text ~ts =
    Rig.message ~channel_id:"D0GUESTCODE" ~thread_ts:None ~conversation:(Some Gw.Direct_message)
      ~team_id:(Some team) ~sender_team_id:(Some Rig.team) ~mentions_bot:false ~user_id ~text ~ts ()
  in
  let moved ~user_id ~text ~ts =
    Rig.receipt_label (rig.reinstalled (message ~team:Rig.host_team ~user_id ~text ~ts))
  in
  Rig.install_apps ~workspace:Rig.host_team;
  check string "owner cannot start a turn on the replacement" "sender_not_allowed"
    (moved ~user_id:"U0ADMIN1" ~text:"hello" ~ts:"1710000000.000821");
  check string "no redemption on the replacement" "sender_not_allowed"
    (moved ~user_id:stranger ~text:invite ~ts:"1710000000.000822");
  check string "an old envelope cannot override the new socket" "sender_not_allowed"
    (Rig.receipt_label (rig.reinstalled (direct ~user_id:stranger ~text:invite ~ts:"1710000000.000823")));
  let module Gateway = Server_slack_in_process_gateway in
  let old_socket : Gateway.gateway_app =
    { keeper_name = Rig.keeper; team_id = Rig.team; bot_token = "xoxb-fixture" }
  in
  check string "an in-flight lookup on the old socket cannot spend the invitation" "sender_not_allowed"
    (Rig.receipt_label
       (Gateway.For_testing.from_current_socket ~app:old_socket (fun () ->
          rig.own_app (direct ~user_id:stranger ~text:invite ~ts:"1710000000.000828"))));
  rig.drain ();
  check (list string) "no notice on the wrong installation" [] !(rig.ephemerals);
  check int "no turn" 0 !(rig.turns);
  check int "no guest row" 0 (List.length (rig.guest_rows ()));
  Rig.install_apps ~workspace:Rig.team;
  check string "the original app can spend this exact code" "guest_code_sent"
    (sent rig ~user_id:stranger ~text:invite ~ts:"1710000000.000824");
  let welcome_current = Rig.notice_check rig in
  check bool "the welcome is authorized" true (welcome_current ());
  check string "a guest message is kept" "durable"
    (sent rig ~user_id:stranger ~text:"hello" ~ts:"1710000000.000825");
  let row =
    match rig.guest_rows () with
    | [ row ] -> row
    | [] | _ :: _ :: _ -> fail "expected one guest message"
  in
  let deliver row =
    match Server_slack_guest_host.recheck row with
    | Server_slack_guest_message.Still_admitted -> true
    | Refused { notice = None; _ } -> false
    | Refused { notice = Some _; _ } -> fail "the wrong app must not send a refusal notice"
    | Undecided detail -> fail detail
  in
  check bool "original guest may receive an answer" true (deliver row);
  Rig.install_apps ~workspace:Rig.host_team;
  check bool "queued welcome is no longer authorized" false (welcome_current ());
  check string "old grant does not admit a new message here" "sender_not_allowed"
    (moved ~user_id:stranger ~text:"hello again" ~ts:"1710000000.000826");
  check bool "no answer from the replacement app" false (deliver row);
  let conversation =
    let original = row.conversation in
    match Keeper_slack_guest_conversation.key ~engine_name:original.engine_name
            ~team_id:Rig.host_team ~channel_id:original.channel_id
            ~thread:original.thread ~sender:original.sender with
    | Ok key -> key
    | Error error -> fail (Keeper_slack_guest_conversation.key_error_to_string error)
  in
  let prior = { row with conversation } in
  check bool "even a stored row naming the replacement is not authorized" false (deliver prior);
  Rig.install_apps ~workspace:Rig.team;
  check bool "the same grant works again on the original app" true (deliver row);
  check string "the original owner can speak again" "durable"
    (sent rig ~user_id:"U0ADMIN1" ~text:"hello" ~ts:"1710000000.000827")
;;

let slack_connect_preserves_the_visitors_team () =
  Rig.with_rig @@ fun rig ->
  let code = take_code rig rig.fixture.admin_user_id in
  let visitor ~conversation ~channel_id ~ts ~text =
    let message =
      Rig.message ~channel_id ~thread_ts:None ~conversation:(Some conversation)
        ~team_id:(Some Rig.team) ~sender_team_id:(Some Rig.host_team)
        ~user_id:stranger ~ts ~text ()
    in
    Rig.receipt_label (rig.submit message)
  in
  check string "personal invitation to a visitor" "guest_code_sent"
    (visitor ~conversation:Gw.Direct_message ~channel_id:"D0GUESTCODE" ~ts:"1710000000.000831" ~text:code);
  check string "visitor reaches a shared channel as a guest" "durable"
    (visitor ~conversation:Gw.Public_channel ~channel_id:Rig.channel ~ts:"1710000000.000832" ~text:"hello");
  check string "the same user id on the local team holds no grant" "sender_not_linked"
    (sent rig ~user_id:stranger ~text:"hello" ~ts:"1710000000.000833");
  match rig.guest_rows () with
  | [ row ] ->
    check string "installation" Rig.team row.conversation.team_id;
    check string "visitor" Rig.host_team (Authz_types.Slack_team_id.to_string row.conversation.sender.team);
    check bool "the registered workspace can answer" true
      (Server_slack_guest_host.recheck row = Server_slack_guest_message.Still_admitted)
  | [] | _ :: _ :: _ -> fail "expected one visitor message"
;;

let a_code_of_another_keeper_is_not_read () =
  Rig.with_rig @@ fun rig ->
  let code = take_code rig ~keeper:Rig.other_keeper rig.fixture.admin_user_id in
  check string "reserved invitation" "guest_code_sent"
    (sent rig ~user_id:stranger ~text:code ~ts:"1710000000.000803");
  rig.drain ();
  check (list string) "told which app reads it, not to send it here again" [ no_good_here ] !(rig.ephemerals);
  check bool "the code is live for its Keeper" true (still_live ~keeper:Rig.other_keeper code)
;;

let an_invitation_with_figures_uses_only_its_wire_text () =
  Rig.with_rig @@ fun rig ->
  let code = take_code rig rig.fixture.admin_user_id in
  let payload =
    `Assoc [ "channel", `String "D0GUESTCODE"; "channel_type", `String "im";
             "user", `String stranger; "user_team", `String Rig.team;
             "text", `String code; "ts", `String "1710000000.000809";
             "blocks", Yojson.Safe.from_string
               {|[{"type":"data_table","rows":[[{"type":"raw_text","text":"A"}],
                   [{"type":"raw_text","text":"<@UBOT>"}]]}]|} ] in
  match Gw.decode_event ~bot_user_id:(Some "UBOT") ~team_id:(Some Rig.team)
          ~event_type:"message" ~payload with
  | Error detail -> fail detail
  | Ok event ->
    check string "accepted invitation" "guest_code_sent" (Rig.receipt_label (rig.own_app event));
    check bool "only the code was redeemed" false (still_live code);
    check int "no turn" 0 !(rig.turns);
    check int "no guest message" 0 (List.length (rig.guest_rows ()))
;;

let a_code_whose_taker_may_not_change_the_keeper_grants_nothing () =
  Rig.with_rig @@ fun rig ->
  (* Only an Admin changes the guests of the Operator Keeper. *)
  let code = take_code rig rig.fixture.player_user_id in
  check string "acknowledged, no turn" "guest_code_sent"
    (sent rig ~user_id:stranger ~text:code ~ts:"1710000000.000804");
  check bool "a refusal needs no grant" true (Rig.notice_check rig ());
  check (list string) "told it failed" [ not_welcomed ] !(rig.ephemerals);
  check bool "the code is spent" false (still_live code);
  check string "still no guest" "sender_not_linked"
    (sent rig ~user_id:stranger ~text:"안녕하세요" ~ts:"1710000000.000805")
;;

let a_code_in_a_channel_is_not_read () =
  Rig.with_rig @@ fun rig ->
  let code = take_code rig rig.fixture.admin_user_id in
  check string "reserved invitation" "guest_code_sent"
    (Rig.receipt_label (rig.submit (Rig.message ~user_id:stranger ~text:code ~ts:"1710000000.000806" ())));
  rig.drain ();
  check (list string) "told where to send it" [ send_it_alone ] !(rig.ephemerals);
  check bool "the code is live" true (still_live code)
;;

let a_code_in_a_sentence_works_once_sent_alone () =
  Rig.with_rig @@ fun rig ->
  let code = take_code rig rig.fixture.admin_user_id in
  check string "reserved invitation" "guest_code_sent"
    (sent rig ~user_id:stranger ~text:("안녕하세요, " ^ code ^ " 입니다") ~ts:"1710000000.000819");
  rig.drain ();
  check (list string) "told how to send it, not to get another" [ send_it_alone ] !(rig.ephemerals);
  rig.ephemerals := [];
  check string "the same code alone, set as code" "guest_code_sent"
    (sent rig ~user_id:stranger ~text:("`" ^ code ^ "`") ~ts:"1710000000.000820");
  rig.drain ();
  check (list string) "a guest" [ welcomed ] !(rig.ephemerals)
;;

let an_account_no_code_lets_in_is_not_sent_for_one () =
  Rig.with_rig @@ fun rig ->
  (match Rig.link rig.fixture ~person:rig.fixture.player_user_id ~account:stranger with
   | Ok _ -> ()
   | Error error -> fail (Authz_slack_link.error_to_string error));
  let code = take_code rig rig.fixture.admin_user_id in
  check string "reserved invitation" "guest_code_sent"
    (sent rig ~user_id:stranger ~text:code ~ts:"1710000000.000838");
  rig.drain ();
  check (list string) "told that this account is refused" [ not_allowed ] !(rig.ephemerals);
  check bool "the code is live" true (still_live code)
;;

let a_withdrawn_code_stays_private () =
  Rig.with_rig @@ fun rig ->
  let author = rig.fixture.admin_user_id in
  let issued = take_invitation rig author in
  check bool "owner withdrew the invitation" true
    (Codes.withdraw Server_slack_guest_codes.store ~now:(Ptime_clock.now ())
       ~owner_link:(owner_link rig) ~author ~engine_name:(engine_name Rig.keeper) issued.invitation.id);
  check string "consumed as a control message" "guest_code_sent"
    (sent rig ~user_id:stranger ~text:issued.code ~ts:"1710000000.000817");
  rig.drain ();
  check (list string) "told that it is no good" [ no_good_here ] !(rig.ephemerals);
  check string "still outside" "sender_not_linked"
    (sent rig ~user_id:stranger ~text:"안녕하세요" ~ts:"1710000000.000818");
  rig.drain ();
  check int "no turn" 0 !(rig.turns);
  check int "no inbox record" 0 (List.length (rig.guest_rows ()));
  check bool "no welcome" false (List.mem welcomed !(rig.ephemerals))
;;

let a_code_past_its_day_is_not_read () =
  Rig.with_rig @@ fun rig ->
  let a_day_and_a_second_ago =
    match Ptime.sub_span (Ptime_clock.now ()) (Ptime.Span.of_int_s ((24 * 60 * 60) + 1)) with
    | Some instant -> instant
    | None -> fail "the clock is before the epoch"
  in
  let code = take_code rig ~now:a_day_and_a_second_ago rig.fixture.admin_user_id in
  check string "reserved invitation" "guest_code_sent"
    (sent rig ~user_id:stranger ~text:code ~ts:"1710000000.000807");
  rig.drain ();
  check (list string) "sent for another, not to send it again" [ no_good_here ] !(rig.ephemerals)
;;

let a_linked_writer_s_code_stays_private () =
  Rig.with_rig @@ fun rig ->
  let code = take_code rig rig.fixture.admin_user_id in
  check string "never published" "guest_code_sent" (sent rig ~user_id:"U0ADMIN1" ~text:code ~ts:"1710000000.000808");
  rig.drain ();
  check (list string) "told that they need no code" [ already_answered ] !(rig.ephemerals);
  rig.ephemerals := [];
  check string "a question with the code in it" "guest_code_sent"
    (sent rig ~user_id:"U0ADMIN1" ~text:("이 코드 뭐야? " ^ code) ~ts:"1710000000.000829");
  rig.drain ();
  check int "no turn" 0 !(rig.turns);
  check (list string) "told that the question did not go through" [ not_passed_on ^ already_answered ]
    !(rig.ephemerals);
  check bool "the code is live" true (still_live code)
;;

(* A turned-away writer is told to ask the people who may grant the
   Keeper's guests, by the accounts they linked in the writer's own
   workspace: the Admin, for the Operator Keeper. A writer of another
   workspace is told to ask its owner, unnamed, and a writer to a Keeper no
   one may grant on is asked nothing. A guest code is asked for only where
   a direct message to the app reaches the Keeper: a direct message, or a
   channel once the Keeper's own app is open. *)
let a_turned_away_writer_is_told_whom_to_ask () =
  Rig.with_rig @@ fun rig ->
  let told send message =
    check string "turned away" "sender_not_linked" (Rig.receipt_label (send message));
    rig.drain ();
    match !(rig.ephemerals) with
    | newest :: (_ : string list) -> newest
    | [] -> fail "nothing was told"
  in
  let mention ?(channel_id = Rig.channel) ?(sender_team_id = Some Rig.team)
      ?(team_id = Some Rig.team) ~ts () =
    Rig.message ~channel_id ~thread_ts:None ~sender_team_id ~team_id ~user_id:stranger ~ts ()
  in
  let ask givers ~by_direct_message = Server_slack_sender_gate.ask_notice { Server_slack_sender_gate.givers; by_direct_message } in
  check string "in a channel, direct messages reach the open app"
    (ask Rig.keeper_givers ~by_direct_message:true)
    (told rig.submit (mention ~ts:"1710000000.000901" ()));
  check string "from another workspace"
    (ask (Slack_sender_access.Granters []) ~by_direct_message:true)
    (told rig.submit (mention ~sender_team_id:(Some "T0ELSEWHERE") ~ts:"1710000000.000902" ()));
  check string "to a Keeper no one may grant on"
    (ask Slack_sender_access.No_one_grants ~by_direct_message:true)
    (told rig.submit_other
       (mention ~channel_id:Rig.other_channel ~team_id:(Some Rig.host_team) ~ts:"1710000000.000903" ()));
  check string "in a direct message to the Keeper's own app"
    (ask Rig.keeper_givers ~by_direct_message:true)
    (told rig.own_app (direct ~user_id:stranger ~text:"안녕하세요" ~ts:"1710000000.000904"));
  Slack_apps.set_keeper_apps ~folder_problems:[] [];
  let before = !(rig.ephemerals) in
  check string "no live app" "sender_not_allowed"
    (Rig.receipt_label (rig.submit (mention ~ts:"1710000000.000905" ())));
  rig.drain ();
  check (list string) "no notice without a verified app" before !(rig.ephemerals)
;;

let another_app_in_the_same_team_does_not_inherit_the_owner () =
  Rig.with_rig @@ fun rig ->
  let code = take_code rig rig.fixture.admin_user_id in
  let bot : Slack_app.bot_identity =
    { bot_user_id = "UNEWBOT"; team_id = Rig.team; bot_app_id = "AOTHERAPP"
    ; bot_name = None; team_name = None }
  in
  Slack_apps.upsert_keeper_app ~keeper_name:Rig.keeper
    (Slack_apps.Starting { bot_token = "xoxb-fixture" });
  ignore (Result.get_ok
    (Slack_apps.claim_keeper_hello ~keeper_name:Rig.keeper ~bot ~app_id:(Some bot.bot_app_id)));
  check string "owner" "sender_not_allowed"
    (sent rig ~user_id:"U0ADMIN1" ~text:"hello" ~ts:"1710000000.000911");
  check string "guest" "sender_not_allowed"
    (sent rig ~user_id:stranger ~text:code ~ts:"1710000000.000912");
  check bool "the other app did not spend the code" true (still_live code);
  rig.drain ();
  check int "no turn" 0 !(rig.turns);
  check (list string) "no disclosure" [] !(rig.ephemerals)
;;

let cases =
  [ test_case "same workspace, different app" `Quick another_app_in_the_same_team_does_not_inherit_the_owner
  ; test_case "a stranger becomes a guest by sending a code" `Quick
      a_stranger_becomes_a_guest_by_sending_a_code
  ; test_case "a replacement grant withdraws the original welcome" `Quick
      a_new_grant_withdraws_the_original_welcome
  ; test_case "workspace replacement suspends admission, invitations and replies" `Quick
      the_registered_workspace_controls_invites_and_delivery
  ; test_case "Slack Connect visitors keep their own sender team" `Quick
      slack_connect_preserves_the_visitors_team
  ; test_case "a code of another Keeper is not read" `Quick a_code_of_another_keeper_is_not_read
  ; test_case "an invitation with a native table" `Quick an_invitation_with_figures_uses_only_its_wire_text
  ; test_case "a code whose taker may not change the Keeper grants nothing" `Quick
      a_code_whose_taker_may_not_change_the_keeper_grants_nothing
  ; test_case "a code in a channel is not read" `Quick a_code_in_a_channel_is_not_read
  ; test_case "a code in a sentence works once sent alone" `Quick
      a_code_in_a_sentence_works_once_sent_alone
  ; test_case "an account no code lets in is not sent for one" `Quick
      an_account_no_code_lets_in_is_not_sent_for_one
  ; test_case "a withdrawn code stays private" `Quick a_withdrawn_code_stays_private
  ; test_case "a code past its day is not read" `Quick a_code_past_its_day_is_not_read
  ; test_case "a linked writer's code stays private" `Quick a_linked_writer_s_code_stays_private
  ; test_case "a turned-away writer is told whom to ask" `Quick a_turned_away_writer_is_told_whom_to_ask
  ]
;;
