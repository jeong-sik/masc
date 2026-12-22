(* An owner code sent to a Keeper's own app by direct message (user decision
   2026-12-22), against a real zone ({!Slack_sender_gate_rig}). [Rig.other_keeper]
   has no owner here and its app is open in [Rig.host_team], where the
   server's Slack sign-in proves no account: the account that sends the code
   there becomes the owner, for the manager who took it, and runs no turn. A
   misplaced code is still control traffic and stays live. *)

open Alcotest
module Rig = Slack_sender_gate_rig
module Codes = Slack_account.Owner_codes
module Gw = Slack_gateway_state

let sender = "U0HOSTADMIN"

let slack_id of_string text =
  match of_string text with
  | Ok value -> value
  | Error (_ : Authz_id.error) -> fail ("not an id: " ^ text)
;;

let engine_name name = slack_id Authz_types.Engine_name.of_string name
let host_team_id = slack_id Authz_types.Slack_team_id.of_string Rig.host_team

(* The app that [Rig.other_keeper] has open. *)
let open_app () = Option.get (Server_slack_link_codes.installation (engine_name Rig.other_keeper))

let take_code ?(keeper = Rig.other_keeper) ?(app = open_app ()) manager =
  Codes.issue Server_slack_link_codes.owners ~now:(Ptime_clock.now ()) ~manager
    ~engine_name:(engine_name keeper) ~app
;;

(* Whether [code] of [keeper] is still live: spent here, by an account no test registers. *)
let still_live ?(keeper = Rig.other_keeper) ?(app = open_app ()) code =
  Option.is_some
    (Codes.redeem Server_slack_link_codes.owners ~now:(Ptime_clock.now ())
       ~engine_name:(engine_name keeper) ~app
       ~slack_user_id:(slack_id Authz_types.Slack_user_id.of_string "U0PROBE")
       code)
;;

(* The registered owner of [keeper]: the person and the account. *)
let owner ?(keeper = Rig.other_keeper) (rig : Rig.t) =
  match Authz_zone.read rig.fixture.zone with
  | Error (_ : Authz_zone.uncertain) -> fail "the zone does not trust its state"
  | Ok trusted ->
    Authz_state.slack_owner (trusted :> Authz_zone.snapshot).state (engine_name keeper)
    |> Option.map (fun ((_ : Authz_types.Slack_link_id.t), (link : Authz_slack_link_state.link)) ->
      ( Authz_types.User_id.to_string link.owner
      , Authz_types.Slack_team_id.to_string link.team_id
        ^ "/"
        ^ Authz_types.Slack_user_id.to_string link.slack_user_id ))
;;

let owned_by = option (pair string string)

let direct ?(sender_team_id = Some Rig.host_team) ?(user_id = sender) ~text ~ts () =
  Rig.message ~channel_id:"D0OWNERCODE" ~thread_ts:None ~conversation:(Some Gw.Direct_message)
    ~sender_team_id ~mentions_bot:false ~user_id ~text ~ts ()
;;

(* The second Keeper of the rig, registered but owned by nobody. *)
let with_ownerless f =
  Rig.with_open_app @@ fun rig ->
  Masc_test_rbac_fixture.register_operator_keeper rig.fixture Rig.other_keeper;
  f rig
;;

let registered_notice person =
  "이 Slack 계정을 MASC 사용자 "
  ^ Authz_types.User_id.to_string person
  ^ "의 계정으로 이 Keeper의 주인에 등록했어요. 이제 하고 싶은 말을 보내 주세요."
;;

let the_account_that_sends_the_code_becomes_the_owner () =
  with_ownerless @@ fun rig ->
  let admin = rig.fixture.admin_user_id in
  check string "nobody is answered before" "sender_not_linked"
    (Rig.receipt_label (rig.submit_other (direct ~text:"안녕하세요" ~ts:"1710000000.000401" ())));
  rig.drain ();
  rig.ephemerals := [];
  let code = take_code admin in
  check string "acknowledged, no turn" "owner_code_sent"
    (Rig.receipt_label
       (rig.submit_other (direct ~text:("  " ^ code ^ "\n") ~ts:"1710000000.000402" ())));
  rig.drain ();
  check int "no turn" 0 !(rig.turns);
  check (list string) "told whose account it now is" [ registered_notice admin ] !(rig.ephemerals);
  check owned_by "the owner"
    (Some (Authz_types.User_id.to_string admin, Rig.host_team ^ "/" ^ sender))
    (owner rig);
  check bool "the code is spent" false (still_live code);
  rig.ephemerals := [];
  check string "Slack sends the same message again" "owner_code_sent"
    (Rig.receipt_label
       (rig.submit_other (direct ~text:("  " ^ code ^ "\n") ~ts:"1710000000.000402" ())));
  rig.drain ();
  check (list string) "the owner is not told that it failed"
    [ "이 Slack 계정은 이미 이 Keeper의 주인이에요." ] !(rig.ephemerals);
  check string "the next message is the owner's" "durable"
    (Rig.receipt_label (rig.submit_other (direct ~text:"안녕하세요" ~ts:"1710000000.000403" ())));
  rig.drain ();
  check int "a turn" 1 !(rig.turns)
;;

let an_unlinked_owner_withdraws_the_notice () =
  with_ownerless @@ fun rig ->
  let person = rig.fixture.admin_user_id in
  check string "handled" "owner_code_sent"
    (Rig.receipt_label
       (rig.submit_other (direct ~text:(take_code person) ~ts:"1710000000.000404" ())));
  let zone = rig.fixture.zone in
  let trusted = Result.get_ok (Authz_zone.read zone) in
  let slack_user_id = slack_id Authz_types.Slack_user_id.of_string sender in
  let link_id, _ =
    Result.get_ok (Authz_slack_link.active_link trusted ~team_id:host_team_id ~slack_user_id)
  in
  Rig.check_replaced_notice rig ~replace:(fun () ->
    Result.get_ok (Authz_slack_link.unlink zone ~person link_id))
;;

(* Only a manager's code registers. The code is spent all the same, and the
   writer is told why a new one would not help. *)
let a_code_of_a_person_who_does_not_manage_the_keeper_registers_nobody () =
  with_ownerless @@ fun rig ->
  let code = take_code rig.fixture.player_user_id in
  check string "handled" "owner_code_sent"
    (Rig.receipt_label (rig.submit_other (direct ~text:code ~ts:"1710000000.000405" ())));
  rig.drain ();
  check (list string) "told it failed"
    [ "주인으로 등록하지 못했어요. 이 Keeper에 이미 다른 주인이 있거나, 코드를 받은 사람이 이 Keeper를 관리하지 \
       않아요."
    ]
    !(rig.ephemerals);
  check owned_by "no owner" None (owner rig);
  check bool "the code is spent" false (still_live code)
;;

(* Each of these leaves the code live, so its taker can still use it. *)
let a_misplaced_code_registers_nobody_and_stays_live () =
  with_ownerless @@ fun rig ->
  let admin = rig.fixture.admin_user_id in
  let refused ?app label submit event ~code ~keeper =
    check string label "owner_code_sent" (Rig.receipt_label (submit event));
    rig.drain ();
    check int (label ^ ": no turn") 0 !(rig.turns);
    check owned_by (label ^ ": no owner") None (owner rig);
    check bool (label ^ ": the code is live") true (still_live ~keeper ?app code)
  in
  let code = take_code ~keeper:Rig.keeper admin in
  refused "another Keeper's code" rig.submit_other
    (direct ~text:code ~ts:"1710000000.000406" ())
    ~code ~keeper:Rig.keeper;
  let app = { (open_app ()) with app_id = "A0REPLACED" } in
  let code = take_code ~app admin in
  refused "a code of the app before this one" rig.submit_other ~app
    (direct ~text:code ~ts:"1710000000.000409" ())
    ~code ~keeper:Rig.other_keeper;
  let code = take_code admin in
  refused "a writer of another workspace" rig.submit_other
    (direct ~sender_team_id:(Some Rig.team) ~text:code ~ts:"1710000000.000407" ())
    ~code ~keeper:Rig.other_keeper;
  let code = take_code admin in
  refused "a channel" rig.submit_other
    (Rig.message ~channel_id:Rig.other_channel ~sender_team_id:(Some Rig.host_team) ~user_id:sender
       ~text:code ~ts:"1710000000.000408" ())
    ~code ~keeper:Rig.other_keeper
;;

let cases =
  [ test_case "the account that sends the code becomes the owner" `Quick
      the_account_that_sends_the_code_becomes_the_owner
  ; test_case "an owner whose account is unlinked withdraws the notice" `Quick
      an_unlinked_owner_withdraws_the_notice
  ; test_case "a code of a person who does not manage the Keeper registers nobody" `Quick
      a_code_of_a_person_who_does_not_manage_the_keeper_registers_nobody
  ; test_case "a misplaced code registers nobody and stays live" `Quick
      a_misplaced_code_registers_nobody_and_stays_live
  ]
;;
