(* An owner code sent to a Keeper's own app by direct message (user decision
   2026-12-22), against a real zone ({!Slack_sender_gate_rig}). [Rig.other_keeper]
   has no owner here and its app is open in [Rig.host_team], where the
   server's Slack sign-in proves no account: the account that sends the code
   there becomes the owner, for the manager who took it, and runs no turn. A
   misplaced code is still control traffic. It stays live, unless a channel
   showed it to others. *)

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

(* A person of the fixture and the session they are signed in with. *)
let admin (rig : Rig.t) =
  rig.fixture.admin_user_id, Authz_browser_session.Cookie.session_id rig.fixture.admin_session
;;

let player (rig : Rig.t) =
  rig.fixture.player_user_id, Authz_browser_session.Cookie.session_id rig.fixture.player_session
;;

let take_code ?(keeper = Rig.other_keeper) ?(app = open_app ()) (manager, session) =
  Codes.issue Server_slack_link_codes.owners ~now:(Ptime_clock.now ()) ~manager ~session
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
    |> Option.map (fun ((_ : Authz_slack_link_state.binding), (link : Authz_slack_link_state.link)) ->
      ( Authz_types.User_id.to_string link.owner
      , Authz_types.Slack_team_id.to_string link.team_id
        ^ "/"
        ^ Authz_types.Slack_user_id.to_string link.slack_user_id ))
;;

let owned_by = option (pair string string)

(* [team_id] is the workspace that received the message, where the app is
   installed. *)
let direct ?(team_id = Some Rig.host_team) ?(sender_team_id = Some Rig.host_team) ?(user_id = sender)
    ~text ~ts () =
  Rig.message ~channel_id:"D0OWNERCODE" ~thread_ts:None ~conversation:(Some Gw.Direct_message)
    ~team_id ~sender_team_id ~mentions_bot:false ~user_id ~text ~ts ()
;;

(* The second Keeper of the rig, registered but owned by nobody. *)
let with_ownerless f =
  Rig.with_rig @@ fun rig ->
  Masc_test_rbac_fixture.register_operator_keeper rig.fixture Rig.other_keeper;
  f rig
;;

let registered_notice person =
  "이 Slack 계정을 MASC 사용자 "
  ^ Authz_types.User_id.to_string person
  ^ "의 계정으로 이 Keeper의 주인에 등록했어요. 이제 하고 싶은 말을 보내 주세요."
;;

let not_the_manager_or_owner =
  "주인으로 등록하지 못했어요. 이 Keeper에 주인을 등록한 적이 있으면 그때의 MASC 사용자와 Slack 계정으로만 다시 등록할 수 있어요. \
   처음 등록하는 거라면 코드를 받은 사람이 이 Keeper를 관리하는지 확인해 주세요."
;;

let the_account_that_sends_the_code_becomes_the_owner () =
  with_ownerless @@ fun rig ->
  let person = rig.fixture.admin_user_id in
  check string "nobody is answered before" "sender_not_linked"
    (Rig.receipt_label (rig.submit_other (direct ~text:"안녕하세요" ~ts:"1710000000.000401" ())));
  rig.drain ();
  rig.ephemerals := [];
  let code = take_code (admin rig) in
  check string "acknowledged, no turn" "owner_code_sent"
    (Rig.receipt_label
       (rig.submit_other (direct ~text:(" " ^ code ^ "\n") ~ts:"1710000000.000402" ())));
  rig.drain ();
  check int "no turn" 0 !(rig.turns);
  check (list string) "told whose account it now is" [ registered_notice person ] !(rig.ephemerals);
  check owned_by "the owner"
    (Some (Authz_types.User_id.to_string person, Rig.host_team ^ "/" ^ sender))
    (owner rig);
  check bool "the code is spent" false (still_live code);
  rig.ephemerals := [];
  check string "Slack sends the same message again" "owner_code_sent"
    (Rig.receipt_label
       (rig.submit_other (direct ~text:(" " ^ code ^ "\n") ~ts:"1710000000.000402" ())));
  rig.drain ();
  check (list string) "the owner is not told that it failed"
    [ "이미 이 Keeper의 주인이에요." ]
    !(rig.ephemerals);
  check string "the next message is the owner's" "durable"
    (Rig.receipt_label (rig.submit_other (direct ~text:"안녕하세요" ~ts:"1710000000.000403" ())));
  rig.drain ();
  check int "a turn" 1 !(rig.turns)
;;

let sender_link zone =
  let trusted = Result.get_ok (Authz_zone.read zone) in
  let slack_user_id = slack_id Authz_types.Slack_user_id.of_string sender in
  fst (Result.get_ok (Authz_slack_link.active_link trusted ~team_id:host_team_id ~slack_user_id))
;;

let an_unlinked_owner_withdraws_the_notice () =
  with_ownerless @@ fun rig ->
  let person = rig.fixture.admin_user_id in
  check string "handled" "owner_code_sent"
    (Rig.receipt_label
       (rig.submit_other (direct ~text:(take_code (admin rig)) ~ts:"1710000000.000404" ())));
  let zone = rig.fixture.zone in
  let link_id = sender_link zone in
  Rig.check_replaced_notice rig ~replace:(fun () ->
    Result.get_ok (Authz_slack_link.unlink zone ~person link_id))
;;

let the_same_account_cannot_answer_an_earlier_tool_prompt () =
  with_ownerless @@ fun rig ->
  let module Approval = Slack_tool_approval in
  let module Registry = Masc.Keeper_tool_approval_registry in
  let keeper_name = Rig.other_keeper and person = rig.fixture.admin_user_id in
  let zone = rig.fixture.zone and team_id = Some Rig.host_team in
  let register ts =
    let message = direct ~text:(take_code (admin rig)) ~ts () in
    check string "owner code received" "owner_code_sent" (Rig.receipt_label (rig.submit_other message));
    rig.drain ();
    check owned_by "same manager and Slack account"
      (Some (Authz_types.User_id.to_string person, Rig.host_team ^ "/" ^ sender)) (owner rig);
    Rig.F.slack_owner_link rig.fixture ~keeper:keeper_name |> Authz_record.Hash.to_hex
  in
  let registration = register "1710000000.000450" in
  let approval_id = "ap-before-relink" and channel_id = "D0OWNERCODE" in
  let tool_call_id = "tc-before-relink" and tool_name = "keeper_shell" in
  let message_ts = "1710000000.000451" in
  let now () = Eio.Time.now rig.clock in
  Fun.protect ~finally:(fun () -> Approval.remove_prompt ~approval_id) @@ fun () ->
  let prompt () = Option.get (Approval.find_prompt ~approval_id ~now:(now ())) in
  let refuse decision =
    let before = prompt () in
    rig.notice_checks := [];
    let click = Gw.Tool_approval_action
      { channel_id; message_ts; thread_ts = None; user_id = sender; keeper_name; approval_id
      ; decision; team_id; user_team_id = team_id }
    in
    check string "earlier button refused" "sender_not_allowed" (Rig.receipt_label (rig.submit_other click));
    check bool "the current owner can receive the explanation" true (Rig.notice_check rig ());
    check bool "the click did not settle the prompt" true (prompt () = before)
  in
  (* The timer starts only after publication. The first click therefore
     reaches a gateway with a live waiter, the second one a timed-out prompt. *)
  let on_registered () =
    Approval.register_prompt ~registration ~approval_id ~keeper_name ~channel_id ~message_ts
      ~tool_call_id ~tool_call_name:tool_name ~now:(now ()) ();
    Result.get_ok (Authz_slack_link.unlink zone ~person (sender_link zone));
    check owned_by "link ended" None (owner rig);
    let current = register "1710000000.000452" in
    check bool "a new registration for the same app" false (String.equal registration current);
    refuse Approval.Approve
  in
  let on_timed_out () =
    ignore (Approval.mark_timed_out ~approval_id ~now:(now ()) ~ttl_sec:Masc.Keeper_late_approval.ttl_sec)
  in
  let outcome =
    Registry.await_reviewed ~base_path:(Env_config_core.base_path ()) rig.other_approvals
      ~clock:rig.clock ~on_registered ~on_timed_out ~timeout_sec:0.
      ~check_reviewer:(fun _ -> fail "the previous button must stop before checking the reviewer")
      ~keeper_name ~tool_call_id ~approval_id ~tool_name ~args:"{}" ~question:"Allow?" ~because:"policy"
  in
  check bool "no decision recorded" true (outcome = (Registry.Timed_out, None));
  (match (prompt ()).settlement with
   | Approval.Timed_out_pending_late _ -> ()
   | Open | Settled_via_slack _ -> fail "expected a prompt waiting for a late answer");
  refuse Approval.Deny;
  check int "no turn" 0 !(rig.turns)
;;

(* Messages through an app that replaced the registered one are not read. An
   owner code is, since it is how the owner registers that app. *)
let the_owner_registers_the_app_that_replaced_theirs () =
  Rig.with_rig @@ fun rig ->
  let owner_account = "U0ADMIN1" in
  let person = Authz_types.User_id.to_string rig.fixture.admin_user_id in
  let bot : Slack_app.bot_identity =
    { bot_user_id = "UNEWBOT"; team_id = Rig.team; bot_app_id = "AREPLACED"; bot_name = None; team_name = None }
  in
  Slack_apps.upsert_keeper_app ~keeper_name:Rig.keeper (Slack_apps.Starting { bot_token = "xoxb-fixture" });
  (match Slack_apps.claim_keeper_hello ~keeper_name:Rig.keeper ~bot ~app_id:(Some bot.bot_app_id) with
   | Ok () -> ()
   | Error (_ : Slack_app.identity_rejection) -> fail "the replacing app did not open");
  let app = Option.get (Server_slack_link_codes.installation (engine_name Rig.keeper)) in
  let take () = take_code ~keeper:Rig.keeper ~app (admin rig) in
  let sent ~user_id ~text ~ts =
    rig.ephemerals := [];
    let team = Some Rig.team in
    let receipt = Rig.receipt_label (rig.own_app (direct ~team_id:team ~sender_team_id:team ~user_id ~text ~ts ())) in
    rig.drain ();
    receipt
  in
  check string "the new app is not the owner's yet" "sender_not_allowed"
    (sent ~user_id:owner_account ~text:"안녕하세요" ~ts:"1710000000.000413");
  check string "another account sends a code" "owner_code_sent"
    (sent ~user_id:sender ~text:(take ()) ~ts:"1710000000.000414");
  check (list string) "told that the first account stays the owner" [ not_the_manager_or_owner ] !(rig.ephemerals);
  check string "the owner sends one" "owner_code_sent"
    (sent ~user_id:owner_account ~text:(take ()) ~ts:"1710000000.000415");
  check (list string) "told" [ registered_notice rig.fixture.admin_user_id ] !(rig.ephemerals);
  check owned_by "the same owner" (Some (person, Rig.team ^ "/" ^ owner_account)) (owner ~keeper:Rig.keeper rig);
  check string "the next message is the owner's" "durable"
    (sent ~user_id:owner_account ~text:"안녕하세요" ~ts:"1710000000.000416");
  check int "a turn" 1 !(rig.turns)
;;

(* Only a manager's code registers. The code is spent all the same, and the
   writer is told why a new one would not help. *)
let a_code_of_a_person_who_does_not_manage_the_keeper_registers_nobody () =
  with_ownerless @@ fun rig ->
  let code = take_code (player rig) in
  check string "handled" "owner_code_sent"
    (Rig.receipt_label (rig.submit_other (direct ~text:code ~ts:"1710000000.000405" ())));
  rig.drain ();
  check (list string) "told it failed" [ not_the_manager_or_owner ] !(rig.ephemerals);
  check owned_by "no owner" None (owner rig);
  check bool "the code is spent" false (still_live code)
;;

(* The first owner cannot be replaced, so a code left behind by a login that
   ended must not make one. *)
let a_code_whose_login_ended_registers_nobody () =
  with_ownerless @@ fun rig ->
  let ((user_id, session) as login) = admin rig in
  let code = take_code login in
  (match Authz_browser_session.sign_out rig.fixture.zone ~user_id session with
   | Ok () -> ()
   | Error error -> fail (Authz_browser_session.error_to_string error));
  check string "handled" "owner_code_sent"
    (Rig.receipt_label (rig.submit_other (direct ~text:code ~ts:"1710000000.000410" ())));
  rig.drain ();
  check (list string) "told to take a new one while signed in"
    [ "주인으로 등록하지 못했어요. 코드를 받은 로그인이 끝났어요. masc 대시보드에 로그인한 상태로 새 코드를 받아 보내 주세요." ]
    !(rig.ephemerals);
  check owned_by "no owner" None (owner rig)
;;

(* Each of these leaves the code live, so its taker can still use it. *)
let a_misplaced_code_registers_nobody_and_stays_live () =
  with_ownerless @@ fun rig ->
  let admin = admin rig in
  let where_it_works =
    "이 주인 등록 코드를 확인하지 못했어요. 코드를 만든 Keeper의 앱에, 그 앱을 설치한 워크스페이스의 계정으로 보냈는지 확인해 주세요. \
     맞다면 MASC에서 새 코드를 받아 주세요."
  in
  let refused ?app ?(told = where_it_works) label submit event ~code ~keeper =
    rig.ephemerals := [];
    check string label "owner_code_sent" (Rig.receipt_label (submit event));
    rig.drain ();
    check (list string) (label ^ ": told how to send it") [ told ] !(rig.ephemerals);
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
  refused "a message to another workspace" rig.submit_other
    (direct ~team_id:(Some Rig.team) ~text:code ~ts:"1710000000.000417" ())
    ~code ~keeper:Rig.other_keeper;
  let code = take_code admin in
  refused "among other words" rig.submit_other
    (direct ~text:("코드예요 " ^ code) ~ts:"1710000000.000411" ())
    ~told:"설명이나 서식을 빼고 코드만 이 앱의 DM으로 보내 주세요."
    ~code ~keeper:Rig.other_keeper
;;

(* Anyone in the channel could send the code they read there. *)
let a_code_shown_in_a_channel_is_ended () =
  with_ownerless @@ fun rig ->
  let ended =
    [ "채널에 올린 주인 등록 코드는 다른 사람도 볼 수 있어서 더는 쓸 수 없어요. MASC에서 새 코드를 받아 이 앱의 DM으로 보내 주세요."
    ]
  in
  let code = take_code (admin rig) in
  check string "handled" "owner_code_sent"
    (Rig.receipt_label
       (rig.submit_other
          (Rig.message ~channel_id:Rig.other_channel ~team_id:(Some Rig.host_team)
             ~sender_team_id:(Some Rig.host_team)
             ~user_id:sender ~text:("코드예요 " ^ code) ~ts:"1710000000.000408" ())));
  rig.drain ();
  check (list string) "told to take another" ended !(rig.ephemerals);
  check string "another member sends it by direct message" "owner_code_sent"
    (Rig.receipt_label
       (rig.submit_other (direct ~user_id:"U0READER" ~text:code ~ts:"1710000000.000412" ())));
  rig.drain ();
  check owned_by "no owner" None (owner rig);
  (* The owner of the Keeper whose app read it, with a code of another. *)
  let code = take_code (admin rig) in
  rig.ephemerals := [];
  check string "an owner shows another Keeper's code" "owner_code_sent"
    (Rig.receipt_label
       (rig.submit (Rig.message ~user_id:"U0ADMIN1" ~text:code ~ts:"1710000000.000418" ())));
  rig.drain ();
  check (list string) "told that it ended, not to send it on" ended !(rig.ephemerals);
  check bool "it did end" false (still_live code)
;;

let cases =
  [ test_case "the account that sends the code becomes the owner" `Quick
      the_account_that_sends_the_code_becomes_the_owner
  ; test_case "an owner whose account is unlinked withdraws the notice" `Quick
      an_unlinked_owner_withdraws_the_notice
  ; test_case "relinking the same account cannot revive a tool approval button" `Quick
      the_same_account_cannot_answer_an_earlier_tool_prompt
  ; test_case "the owner registers the app that replaced theirs" `Quick
      the_owner_registers_the_app_that_replaced_theirs
  ; test_case "a code of a person who does not manage the Keeper registers nobody" `Quick
      a_code_of_a_person_who_does_not_manage_the_keeper_registers_nobody
  ; test_case "a code whose login ended registers nobody" `Quick
      a_code_whose_login_ended_registers_nobody
  ; test_case "a misplaced code registers nobody and stays live" `Quick
      a_misplaced_code_registers_nobody_and_stays_live
  ; test_case "a code shown in a channel is ended" `Quick a_code_shown_in_a_channel_is_ended
  ]
;;
