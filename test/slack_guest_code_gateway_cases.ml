(* A guest code sent to a Keeper's own app by direct message (user decision
   2026-12-18), against a real zone ({!Slack_sender_gate_rig}): a writer the
   Keeper does not answer becomes its guest, with the person who took the
   code as the author, and runs no turn; their next message is a turn of
   the Keeper's chat queue. A code of another Keeper, a code in a channel, a code past
   its day and a code from a writer the Keeper answers are judged as any
   other message, and a code whose taker may not change the Keeper is spent
   and grants nothing. A writer the Keeper turns away is told whom to ask
   for a code. *)

open Alcotest
open Masc
module Rig = Slack_sender_gate_rig
module Codes = Slack_guest_codes
module Gw = Slack_gateway_state

let stranger = "U0STRANGER"
let welcomed = "이 Keeper의 손님이 됐어요. 이제 하고 싶은 말을 보내 주세요."
let not_welcomed = "손님이 되지 못했어요. 코드를 준 분에게 새 코드를 받아 다시 보내 주세요."

let engine_name name =
  match Authz_types.Engine_name.of_string name with
  | Ok engine_name -> engine_name
  | Error (_ : Authz_id.error) -> fail ("not an engine name: " ^ name)
;;

let take_code ?(keeper = Rig.keeper) ?(now = Ptime_clock.now ()) author =
  Codes.issue Server_slack_guest_codes.store ~now ~author ~engine_name:(engine_name keeper)
;;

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

let a_lookup_failure_does_not_undo_the_grant () =
  Rig.with_open_app ~on_lookup:(fun () -> raise End_of_file) @@ fun rig ->
  let code = take_code rig.fixture.admin_user_id in
  check string "invitation acknowledged" "guest_code_sent"
    (sent rig ~user_id:stranger ~text:code ~ts:"1710000000.000899");
  rig.drain ();
  check (list string) "one welcome, then one failed lookup" [ "chat.postEphemeral"; "users.info" ]
    (List.rev !(rig.slack_calls));
  check (list string) "a single welcome" [ welcomed ] !(rig.ephemerals);
  check (option string) "permission without a display name" None (Rig.guest_name rig stranger);
  check int "no invitation turn" 0 !(rig.turns)
;;

let a_stranger_becomes_a_guest_by_sending_a_code () =
  Rig.with_open_app @@ fun rig ->
  let code = take_code rig.fixture.admin_user_id in
  check string "acknowledged, no turn" "guest_code_sent"
    (sent rig ~user_id:stranger ~text:("  " ^ code ^ "\n") ~ts:"1710000000.000801");
  rig.drain ();
  check int "no turn" 0 !(rig.turns);
  check (list string) "told they are a guest" [ welcomed ] !(rig.ephemerals);
  check (option string) "named before their first message" (Some (Rig.display_name stranger))
    (Rig.guest_name rig stranger);
  check (option string) "not in the shared directory" None (rig.remembered stranger);
  check (list string) "told first, then named" [ "chat.postEphemeral"; "users.info" ]
    (List.rev !(rig.slack_calls));
  check bool "the code is spent" false (still_live code);
  check bool "the Keeper's guest path is open" true
    (match
       Patchbay_runtime.follow_connector_message ~writer:Guest
         ~config:(Workspace.default_config (Env_config_core.base_path ()))
         ~keeper_name:Rig.keeper ~arrived:[]
     with
     | Ok () -> true
     | Error (_ : Patchbay_runtime.connector_path_shut) -> false);
  check string "the next message is a guest's" "durable"
    (sent rig ~user_id:stranger ~text:"안녕하세요" ~ts:"1710000000.000802");
  rig.drain ();
  check (list string) "a turn of the Keeper's queue" [ "안녕하세요" ]
    (List.map (fun (asked : Rig.asked) -> asked.content) !(rig.asked))
;;

(* The path is opened before the grant is written. A patch nobody can read may
   be the path, so none is made and nobody is let in. *)
let a_code_lets_nobody_in_while_the_path_is_shut () =
  Rig.with_rig @@ fun rig ->
  let patches =
    Filename.concat
      (Config_dir_resolver.config_root_path_for_base_path ~base_path:(Env_config_core.base_path ()))
      "patches"
  in
  Fs_compat.mkdir_p patches;
  (match Fs_compat.save_file_atomic (Filename.concat patches "unread.toml") "[patch" with
   | Ok () -> ()
   | Error detail -> fail detail);
  let code = take_code rig.fixture.admin_user_id in
  check string "acknowledged, no turn" "guest_code_sent"
    (sent rig ~user_id:stranger ~text:code ~ts:"1710000000.000809");
  rig.drain ();
  check (list string) "told it failed" [ not_welcomed ] !(rig.ephemerals);
  check string "still no guest" "sender_not_linked"
    (sent rig ~user_id:stranger ~text:"안녕하세요" ~ts:"1710000000.000810")
;;

let a_code_of_another_keeper_is_not_read () =
  Rig.with_rig @@ fun rig ->
  let code = take_code ~keeper:Rig.other_keeper rig.fixture.admin_user_id in
  check string "turned away" "sender_not_linked"
    (sent rig ~user_id:stranger ~text:code ~ts:"1710000000.000803");
  check bool "the code is live for its Keeper" true (still_live ~keeper:Rig.other_keeper code)
;;

let a_code_whose_taker_may_not_change_the_keeper_grants_nothing () =
  Rig.with_rig @@ fun rig ->
  (* Only an Admin changes the guests of the Operator Keeper. *)
  let code = take_code rig.fixture.player_user_id in
  check string "acknowledged, no turn" "guest_code_sent"
    (sent rig ~user_id:stranger ~text:code ~ts:"1710000000.000804");
  rig.drain ();
  check (list string) "told it failed" [ not_welcomed ] !(rig.ephemerals);
  check (option string) "no name of a writer who is no guest is kept" None (rig.remembered stranger);
  check bool "the code is spent" false (still_live code);
  check string "still no guest" "sender_not_linked"
    (sent rig ~user_id:stranger ~text:"안녕하세요" ~ts:"1710000000.000805")
;;

let a_code_in_a_channel_is_not_read () =
  Rig.with_rig @@ fun rig ->
  let code = take_code rig.fixture.admin_user_id in
  check string "turned away" "sender_not_linked"
    (Rig.receipt_label (rig.submit (Rig.message ~user_id:stranger ~text:code ~ts:"1710000000.000806" ())));
  check bool "the code is live" true (still_live code)
;;

let a_code_past_its_day_is_not_read () =
  Rig.with_rig @@ fun rig ->
  let a_day_and_a_second_ago =
    match Ptime.sub_span (Ptime_clock.now ()) (Ptime.Span.of_int_s ((24 * 60 * 60) + 1)) with
    | Some instant -> instant
    | None -> fail "the clock is before the epoch"
  in
  let code = take_code ~now:a_day_and_a_second_ago rig.fixture.admin_user_id in
  check string "turned away" "sender_not_linked"
    (sent rig ~user_id:stranger ~text:code ~ts:"1710000000.000807")
;;

let a_linked_writer_s_code_is_a_turn () =
  Rig.with_rig @@ fun rig ->
  let code = take_code rig.fixture.admin_user_id in
  check string "admitted" "durable" (sent rig ~user_id:"U0ADMIN1" ~text:code ~ts:"1710000000.000808");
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
  let mention ?(channel_id = Rig.channel) ?(sender_team_id = Some Rig.team) ~ts () =
    Rig.message ~channel_id ~thread_ts:None ~sender_team_id ~user_id:stranger ~ts ()
  in
  let ask givers ~by_direct_message = Server_slack_sender_gate.ask_notice { Server_slack_sender_gate.givers; by_direct_message } in
  check string "in a channel, no direct message reaches the Keeper"
    (ask Rig.keeper_givers ~by_direct_message:false)
    (told rig.submit (mention ~ts:"1710000000.000901" ()));
  check string "from another workspace"
    (ask (Slack_sender_access.Granters []) ~by_direct_message:false)
    (told rig.submit (mention ~sender_team_id:(Some "T0ELSEWHERE") ~ts:"1710000000.000902" ()));
  check string "to a Keeper no one may grant on"
    (ask Slack_sender_access.No_one_grants ~by_direct_message:false)
    (told rig.submit_other (mention ~channel_id:Rig.other_channel ~ts:"1710000000.000903" ()));
  check string "in a direct message to the Keeper's own app"
    (ask Rig.keeper_givers ~by_direct_message:true)
    (told rig.own_app (direct ~user_id:stranger ~text:"안녕하세요" ~ts:"1710000000.000904"));
  Slack_apps.set_keeper_apps ~folder_problems:[]
    [ Rig.keeper, Slack_apps.Starting { bot_token = "xoxb-fixture" } ];
  Fun.protect ~finally:(fun () -> Slack_apps.set_keeper_apps ~folder_problems:[] [])
  @@ fun () ->
  let bot : Slack_app.bot_identity =
    { bot_user_id = Rig.own_bot; team_id = Rig.host_team; bot_app_id = "AOWN"
    ; bot_name = None; team_name = None }
  in
  (match Slack_apps.claim_keeper_hello ~keeper_name:Rig.keeper ~bot ~app_id:(Some "AOWN") with
   | Ok () -> ()
   | Error (_ : Slack_app.identity_rejection) -> fail "the Keeper's app did not open");
  check string "in a channel, once the Keeper's own app is open"
    (ask Rig.keeper_givers ~by_direct_message:true)
    (told rig.submit (mention ~ts:"1710000000.000905" ()))
;;

let cases =
  [ test_case "a stranger becomes a guest by sending a code" `Quick
      a_stranger_becomes_a_guest_by_sending_a_code
  ; test_case "name lookup failure preserves the grant" `Quick a_lookup_failure_does_not_undo_the_grant
  ; test_case "a code lets nobody in while the path is shut" `Quick
      a_code_lets_nobody_in_while_the_path_is_shut
  ; test_case "a code of another Keeper is not read" `Quick a_code_of_another_keeper_is_not_read
  ; test_case "a code whose taker may not change the Keeper grants nothing" `Quick
      a_code_whose_taker_may_not_change_the_keeper_grants_nothing
  ; test_case "a code in a channel is not read" `Quick a_code_in_a_channel_is_not_read
  ; test_case "a code past its day is not read" `Quick a_code_past_its_day_is_not_read
  ; test_case "a linked writer's code is a turn" `Quick a_linked_writer_s_code_is_a_turn
  ; test_case "a turned-away writer is told whom to ask" `Quick a_turned_away_writer_is_told_whom_to_ask
  ]
;;
