(* A link code sent to a Keeper's own app by direct message (RFC
   a-keeper-app-links-its-owners-slack-account, D2 and D6), against a real
   zone ({!Slack_sender_gate_rig}): a writer whose account no live link names
   links it to the person who took the code, and runs no turn. A misplaced, spent or inapplicable
   code is still control traffic and never becomes a conversation. *)

open Alcotest
open Masc
module Rig = Slack_sender_gate_rig
module Codes = Slack_account.Link_codes
module Gw = Slack_gateway_state

let stranger = "U0STRANGER"

let slack_id of_string text =
  match of_string text with
  | Ok value -> value
  | Error (_ : Authz_id.error) -> fail ("not a Slack id: " ^ text)
;;

let team_id = slack_id Authz_types.Slack_team_id.of_string Rig.team

let take_code person =
  Codes.issue Server_slack_link_codes.store ~now:(Ptime_clock.now ()) ~person
;;

(* Whether [code] is still live: spent here, by an account no test links. *)
let still_live code =
  Option.is_some
    (Codes.redeem
       Server_slack_link_codes.store
       ~now:(Ptime_clock.now ())
       ~team_id
       ~slack_user_id:(slack_id Authz_types.Slack_user_id.of_string "U0PROBE")
       code)
;;

let owner (rig : Rig.t) user_id =
  match Authz_zone.read rig.fixture.zone with
  | Error (_ : Authz_zone.uncertain) -> fail "the zone does not trust its state"
  | Ok trusted ->
    (match
       Authz_slack_link.owner trusted ~team_id
         ~slack_user_id:(slack_id Authz_types.Slack_user_id.of_string user_id)
     with
     | Ok person -> Some (Authz_types.User_id.to_string person)
     | Error (_ : Authz_slack_link.owner_refusal) -> None)
;;

let direct ?(sender_team_id = Some Rig.team) ~user_id ~text ~ts () =
  Rig.message ~channel_id:"D0LINK" ~thread_ts:None ~conversation:(Some Gw.Direct_message)
    ~team_id:(Some Rig.team) ~sender_team_id ~mentions_bot:false ~user_id ~text ~ts ()
;;

let linked_notice person =
  "이 Slack 계정을 MASC 사용자 "
  ^ Authz_types.User_id.to_string person
  ^ "에 연결했어요. Keeper와 대화하려면 해당 Keeper의 주인 인증 또는 손님 초대가 필요해요."
;;

let an_unlinked_writer_links_by_sending_a_code () =
  Rig.with_rig @@ fun rig ->
  let player = rig.fixture.player_user_id in
  let code = take_code player in
  check string "acknowledged, no turn" "link_code_sent"
    (Rig.receipt_label
       (rig.own_app (direct ~user_id:stranger ~text:("  " ^ code ^ "\n") ~ts:"1710000000.000301" ())));
  rig.drain ();
  check int "no turn" 0 !(rig.turns);
  check (pair int int) "nothing of the message is kept" (0, 0) (rig.kept ());
  check (list string) "told who the account now speaks as" [ linked_notice player ] !(rig.ephemerals);
  check (option string) "the link" (Some (Authz_types.User_id.to_string player)) (owner rig stranger);
  check bool "the code is spent" false (still_live code)
;;

let relinking_the_same_person_withdraws_the_original_notice () =
  Rig.with_open_app @@ fun rig ->
  let person = rig.fixture.player_user_id in
  let code = take_code person in
  check string "link code handled" "link_code_sent"
    (Rig.receipt_label (rig.own_app (direct ~user_id:stranger ~text:code ~ts:"1710000000.000307" ())));
  let zone = rig.fixture.zone in
  let trusted = Result.get_ok (Authz_zone.read zone) in
  let slack_user_id = slack_id Authz_types.Slack_user_id.of_string stranger in
  let link_id, _ = Result.get_ok (Authz_slack_link.active_link trusted ~team_id ~slack_user_id) in
  Rig.check_replaced_notice rig ~replace:(fun () ->
    Result.get_ok (Authz_slack_link.unlink zone ~person link_id);
    ignore (Result.get_ok (Rig.link rig.fixture ~person ~account:stranger)))
;;

let a_spent_code_is_still_control () =
  Rig.with_rig @@ fun rig ->
  let code = take_code rig.fixture.player_user_id in
  check bool "spent before it is sent" true (still_live code);
  check string "reserved code" "link_code_sent"
    (Rig.receipt_label (rig.own_app (direct ~user_id:stranger ~text:code ~ts:"1710000000.000302" ())));
  rig.drain ();
  check int "no turn" 0 !(rig.turns);
  check (pair int int) "no content kept" (0, 0) (rig.kept ());
  check (option string) "no link" None (owner rig stranger)
;;

let a_code_in_a_channel_is_not_read () =
  Rig.with_rig @@ fun rig ->
  let code = take_code rig.fixture.player_user_id in
  check string "reserved code" "link_code_sent"
    (Rig.receipt_label (rig.submit (Rig.message ~user_id:stranger ~text:code ~ts:"1710000000.000303" ())));
  check (option string) "no link" None (owner rig stranger);
  check bool "the code is live" true (still_live code)
;;

let a_linked_writer_s_code_is_private () =
  Rig.with_rig @@ fun rig ->
  let code = take_code rig.fixture.player_user_id in
  check string "no admission" "link_code_sent"
    (Rig.receipt_label (rig.own_app (direct ~user_id:"U0ADMIN1" ~text:code ~ts:"1710000000.000304" ())));
  rig.drain ();
  check int "no turn" 0 !(rig.turns);
  check (pair int int) "nothing of the message is kept" (0, 0) (rig.kept ());
  check (option string) "the link stays the Admin's"
    (Some (Authz_types.User_id.to_string rig.fixture.admin_user_id))
    (owner rig "U0ADMIN1");
  check bool "the code is live" true (still_live code)
;;

let a_guest_links_by_sending_a_code () =
  Rig.with_rig @@ fun rig ->
  let guest = "U0GUEST1" in
  let (_ : string) =
    Rig.grant_guest rig
      (Authz_slack_guest_event.Person
         { team_id; slack_user_id = slack_id Authz_types.Slack_user_id.of_string guest })
  in
  let player = rig.fixture.player_user_id in
  let code = take_code player in
  check string "acknowledged, not a guest message" "link_code_sent"
    (Rig.receipt_label (rig.own_app (direct ~user_id:guest ~text:code ~ts:"1710000000.000305" ())));
  check int "no turn" 0 !(rig.turns);
  check (option string) "the link" (Some (Authz_types.User_id.to_string player)) (owner rig guest)
;;

let a_code_without_the_writer_s_workspace_is_not_read () =
  Rig.with_rig @@ fun rig ->
  let code = take_code rig.fixture.player_user_id in
  check string "reserved code" "link_code_sent"
    (Rig.receipt_label
       (rig.own_app (direct ~sender_team_id:None ~user_id:stranger ~text:code ~ts:"1710000000.000306" ())));
  check bool "the code is live" true (still_live code)
;;

let mixed_text_keeps_the_link_code_live () =
  Rig.with_rig @@ fun rig ->
  let code = take_code rig.fixture.player_user_id in
  let send ts text =
    rig.ephemerals := [];
    check string "reserved" "link_code_sent"
      (Rig.receipt_label (rig.own_app (direct ~user_id:stranger ~text ~ts ())));
    rig.drain ();
    !(rig.ephemerals)
  in
  let alone = [ "설명이나 서식을 빼고 코드만 이 앱의 DM으로 보내 주세요." ] in
  check (list string) "bold" alone (send "1710000000.000310" ("*" ^ code ^ "*"));
  check (list string) "prose" alone (send "1710000000.000311" ("여기 " ^ code));
  check (option string) "neither changed the account" None (owner rig stranger);
  check (list string) "same code works" [ linked_notice rig.fixture.player_user_id ]
    (send "1710000000.000312" code);
  check (list string) "a repeat does not contradict the link"
    [ "이 Slack 계정은 이미 MASC에 연결돼 있어요." ] (send "1710000000.000313" code);
  check int "no model turn" 0 !(rig.turns);
  check (pair int int) "no control text in history" (0, 0) (rig.kept ())
;;

let cases =
  [ test_case "pasted and repeated link codes" `Quick mixed_text_keeps_the_link_code_live
  ; test_case "an unlinked writer links by sending a code" `Quick an_unlinked_writer_links_by_sending_a_code
  ; test_case "relinking the same person withdraws the original notice" `Quick
      relinking_the_same_person_withdraws_the_original_notice
  ; test_case "a spent code is still control traffic" `Quick a_spent_code_is_still_control
  ; test_case "a code in a channel is not read" `Quick a_code_in_a_channel_is_not_read
  ; test_case "a linked writer's code is private" `Quick a_linked_writer_s_code_is_private
  ; test_case "a guest links by sending a code" `Quick a_guest_links_by_sending_a_code
  ; test_case
      "a code without the writer's workspace is not read"
      `Quick
      a_code_without_the_writer_s_workspace_is_not_read
  ]
;;
