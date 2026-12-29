(* A guest code sent to a Keeper's own app by direct message (user decision
   2026-12-18), against a real zone ({!Slack_sender_gate_rig}): a writer the
   Keeper does not answer becomes its guest, with the person who took the
   code as the author, and runs no turn. Their next message reaches the
   Keeper's queue. A reserved invitation never becomes conversational text. *)

open Alcotest
open Masc
module Rig = Slack_sender_gate_rig
module Codes = Slack_guest_codes
module Gw = Slack_gateway_state

let stranger = "U0STRANGER"

let welcomed =
  Server_slack_sender_gate.notice_text
    (Server_slack_sender_gate.Guest_by_code
       (Result.get_ok (Authz_types.Slack_guest_grant_id.of_string "grant-1")))
;;

let not_welcomed = Server_slack_sender_gate.guest_code_failed_notice

let check_single_ephemeral label ephemerals =
  check int (label ^ " count") 1 (List.length ephemerals);
  check bool (label ^ " non-empty") true (String.trim (List.hd ephemerals) <> "")
;;

let engine_name name =
  match Authz_types.Engine_name.of_string name with
  | Ok engine_name -> engine_name
  | Error (_ : Authz_id.error) -> fail ("not an engine name: " ^ name)
;;

let owner_link (rig : Rig.t) =
  Masc_test_rbac_fixture.slack_owner_link rig.fixture ~keeper:Rig.keeper
;;

(* The codes of the workspace the rig's gateway serves, opened anew each time
   as a server that just started opens them: nothing is kept between two calls.
   The zone of the rig's fixture lives under a base path of its own. *)
let codes () = Codes.in_workspace ~base_path:(Env_config_core.base_path ())

let kept = function
  | Ok value -> value
  | Error error -> fail (Codes.storage_error_to_string error)
;;

let take_invitation rig ?(keeper = Rig.keeper) ?(now = Ptime_clock.now ()) author =
  let owner_link = owner_link rig in
  match Codes.issue (codes ()) ~now ~owner_link ~author ~engine_name:(engine_name keeper) with
  | Ok issued -> issued
  | Error (Codes.Reference_refused error) -> fail (Authz_id.error_to_string error)
  | Error (Codes.Storage error) -> fail (Codes.storage_error_to_string error)
;;

let take_code rig ?keeper ?now author = (take_invitation rig ?keeper ?now author).code

(* Whether [code] of [keeper] is still live: spent here. *)
let still_live ?(keeper = Rig.keeper) code =
  Codes.redeem (codes ()) ~now:(Ptime_clock.now ()) ~engine_name:(engine_name keeper) code
  |> kept
  |> Option.is_some
;;

let direct ~user_id ~text ~ts =
  Rig.message ~channel_id:"D0GUESTCODE" ~thread_ts:None ~conversation:(Some Gw.Direct_message)
    ~team_id:(Some Rig.team) ~sender_team_id:(Some Rig.team) ~mentions_bot:false ~user_id ~text ~ts ()
;;

let sent (rig : Rig.t) ~user_id ~text ~ts = Rig.receipt_label (rig.own_app (direct ~user_id ~text ~ts))

let send_and_check_notice ~spent send =
  let heard = ref [] in
  Gate_connector_announce.install (fun ~connector_id -> heard := connector_id :: !heard);
  let receipt =
    Fun.protect ~finally:(fun () -> Gate_connector_announce.install (fun ~connector_id:_ -> ())) send
  in
  check (list string) "only a spent invitation refreshes the connector"
    (if spent then [Gate_connector_announce.slack] else []) !heard;
  receipt
;;

let guest_path_open () =
  Result.is_ok
    (Patchbay_connector_gate.follow_connector_message ~writer:Guest
       ~config:(Workspace.default_config (Env_config_core.base_path ()))
       ~keeper_name:Rig.keeper ~arrived:[])
;;

let a_lookup_failure_does_not_undo_the_grant () =
  Rig.with_rig ~on_lookup:(fun () -> raise End_of_file) @@ fun rig ->
  let code = take_code rig rig.fixture.admin_user_id in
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
  Rig.with_rig @@ fun rig ->
  let code = take_code rig rig.fixture.admin_user_id in
  check string "acknowledged, no turn" "guest_code_sent"
    (send_and_check_notice ~spent:true (fun () ->
       sent rig ~user_id:stranger ~text:("  " ^ code ^ "\n") ~ts:"1710000000.000801"));
  rig.drain ();
  check int "no turn" 0 !(rig.turns);
  check (list string) "told they are a guest" [ welcomed ] !(rig.ephemerals);
  check (option string) "named before their first message" (Some (Rig.display_name stranger))
    (Rig.guest_name rig stranger);
  check (option string) "guest name stays out of the shared directory" None (rig.remembered stranger);
  check (list string) "the welcome goes first" [ "chat.postEphemeral"; "users.info" ]
    (List.rev !(rig.slack_calls));
  check bool "the code is spent" false (still_live code);
  check bool "the Keeper's guest path is open" true (guest_path_open ());
  check string "the next message is a guest's" "durable"
    (sent rig ~user_id:stranger ~text:"안녕하세요" ~ts:"1710000000.000802");
  rig.drain ();
  check (list string) "a turn of the Keeper's queue" [ "안녕하세요" ]
    (List.map (fun (asked : Rig.asked) -> asked.content) !(rig.asked))
;;

(* A mention a guest writes reads by the names on record. Slack is not asked
   on a guest's account, so an id nobody has named stays an id. So does a
   channel: the app's bot may be where the guest is not. *)
let a_guest_s_mention_reads_by_the_names_on_record () =
  Rig.with_rig @@ fun rig ->
  let code = take_code rig rig.fixture.admin_user_id in
  check string "invited" "guest_code_sent"
    (sent rig ~user_id:stranger ~text:code ~ts:"1710000000.000820");
  rig.drain ();
  let book = Keeper_slack_channel_names.open_app ~keeper_name:Rig.keeper ~team_id:Rig.team in
  Fun.protect ~finally:(fun () -> Keeper_slack_channel_names.close book) @@ fun () ->
  List.iter
    (fun (channel_id, name) ->
       Keeper_slack_channel_names.remember book ~channel_id ~name)
    [ Rig.channel, "general"; "C0PRIVATE", "hiring" ];
  let asked_slack = !(rig.slack_calls) in
  check string "a mention in a channel" "durable"
    (Rig.receipt_label
       (rig.with_bot
          (Rig.message ~thread_ts:None ~conversation:(Some Gw.Public_channel) ~user_id:stranger
             ~text:"<@UOWNBOT> A &amp; B <@U0NOBODY> <#C0PRIVATE>" ~ts:"1710000000.000821" ())));
  rig.drain ();
  (match !(rig.asked) with
   | [ { Rig.content; delivery; operation_id = _ } ] ->
     check string "what the Keeper reads"
       ("@" ^ Rig.keeper ^ " A & B <@U0NOBODY> <#C0PRIVATE>") content;
     check (option string) "where" (Some "general")
       (match delivery.surface with
        | Surface_ref.Slack { channel_name; _ } -> channel_name
        | Surface_ref.Dashboard _ | Surface_ref.Discord _ | Surface_ref.Webhook _
        | Surface_ref.Agent | Surface_ref.Broadcast | Surface_ref.Gate _ -> fail "not a Slack turn")
   | [] | _ :: _ :: _ -> fail "expected one turn");
  check (list string) "Slack was not asked" asked_slack !(rig.slack_calls)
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
  let code = take_code rig rig.fixture.admin_user_id in
  check string "acknowledged, no turn" "guest_code_sent"
    (send_and_check_notice ~spent:true (fun () ->
       sent rig ~user_id:stranger ~text:code ~ts:"1710000000.000809"));
  rig.drain ();
  check (list string) "told it failed" [ not_welcomed ] !(rig.ephemerals);
  check string "still no guest" "sender_not_linked"
    (sent rig ~user_id:stranger ~text:"안녕하세요" ~ts:"1710000000.000810")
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
  let old_socket : Server_slack_gateway_app.gateway_app =
    { keeper_name = Rig.keeper; team_id = Rig.team; bot_token = "xoxb-fixture" }
  in
  check string "an in-flight lookup on the old socket cannot spend the invitation" "sender_not_allowed"
    (Rig.receipt_label
       (Server_slack_gateway_app.from_current_socket ~app:old_socket (fun () ->
          rig.own_app (direct ~user_id:stranger ~text:invite ~ts:"1710000000.000828"))));
  rig.drain ();
  check (list string) "no notice on the wrong installation" [] !(rig.ephemerals);
  check int "no turn" 0 !(rig.turns);
  check int "no guest turn" 0 (List.length !(rig.asked));
  Rig.install_apps ~workspace:Rig.team;
  check string "the original app can spend this exact code" "guest_code_sent"
    (sent rig ~user_id:stranger ~text:invite ~ts:"1710000000.000824");
  let welcome_current = Rig.notice_check rig in
  check bool "the welcome is authorized" true (welcome_current ());
  check string "a guest message is kept" "durable"
    (sent rig ~user_id:stranger ~text:"hello" ~ts:"1710000000.000825");
  rig.drain ();
  let route =
    match !(rig.asked) with
    | [ asked ] -> asked.delivery.continuation_channel
    | [] | _ :: _ :: _ -> fail "expected one guest message"
  in
  let deliver route =
    Keeper_chat_writer.of_route ~keeper_name:Rig.keeper (Some route)
    = Slack_turn_admission_laws.Guest
  in
  check bool "original guest may receive an answer" true (deliver route);
  Rig.install_apps ~workspace:Rig.host_team;
  check bool "queued welcome is no longer authorized" false (welcome_current ());
  check string "old grant does not admit a new message here" "sender_not_allowed"
    (moved ~user_id:stranger ~text:"hello again" ~ts:"1710000000.000826");
  check bool "no answer from the replacement app" false (deliver route);
  let prior =
    match route with
    | Keeper_continuation_channel.Slack
        { registration = Some reference; sender_team_id; user_id; channel_id; thread_ts; _ } ->
      let moved =
        Keeper_continuation_channel.slack_direct_message ~sender_team_id
          ~direct_messages_team_id:Rig.host_team ~team_id:(Some Rig.host_team)
          ~user_id ~channel_id ~thread_ts |> Result.get_ok
      in
      Keeper_continuation_channel.with_slack_registration moved reference |> Result.get_ok
    | _ -> fail "missing guest registration"
  in
  check bool "even a saved route naming the replacement is not authorized" false (deliver prior);
  Rig.install_apps ~workspace:Rig.team;
  check bool "the same grant works again on the original app" true (deliver route);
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
  rig.drain ();
  match !(rig.asked) with
  | [ asked ] ->
    let route = asked.delivery.continuation_channel in
    (match route with
     | Keeper_continuation_channel.Slack { team_id; sender_team_id; registration; _ } ->
       check (option string) "installation" (Some Rig.team) team_id;
       check (option string) "visitor" (Some Rig.host_team) sender_team_id;
       check bool "invitation recorded" true (Option.is_some registration)
     | _ -> fail "expected a Slack route");
    check bool "the registered workspace can answer" true
      (Keeper_chat_writer.of_route ~keeper_name:Rig.keeper (Some route)
       = Slack_turn_admission_laws.Guest)
  | [] | _ :: _ :: _ -> fail "expected one visitor message"
;;

let a_code_of_another_keeper_is_not_read () =
  Rig.with_rig @@ fun rig ->
  let code = take_code rig ~keeper:Rig.other_keeper rig.fixture.admin_user_id in
  check string "reserved invitation" "guest_code_sent"
    (send_and_check_notice ~spent:false (fun () ->
       sent rig ~user_id:stranger ~text:code ~ts:"1710000000.000803"));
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
    check int "no guest message" 0 (List.length !(rig.asked))
;;

let a_code_whose_taker_may_not_change_the_keeper_grants_nothing () =
  Rig.with_rig @@ fun rig ->
  (* Only an Admin changes the guests of the Operator Keeper. *)
  let code = take_code rig rig.fixture.player_user_id in
  check string "acknowledged, no turn" "guest_code_sent"
    (send_and_check_notice ~spent:true (fun () ->
       sent rig ~user_id:stranger ~text:code ~ts:"1710000000.000804"));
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
  check bool "the code is live" true (still_live code)
;;

let a_withdrawn_code_stays_private () =
  Rig.with_rig @@ fun rig ->
  let author = rig.fixture.admin_user_id in
  let issued = take_invitation rig author in
  check bool "owner withdrew the invitation" true
    (kept
       (Codes.withdraw (codes ()) ~now:(Ptime_clock.now ())
          ~owner_link:(owner_link rig) ~author ~engine_name:(engine_name Rig.keeper) issued.invitation.id));
  check string "consumed as a control message" "guest_code_sent"
    (sent rig ~user_id:stranger ~text:issued.code ~ts:"1710000000.000817");
  check string "still outside" "sender_not_linked"
    (sent rig ~user_id:stranger ~text:"안녕하세요" ~ts:"1710000000.000818");
  rig.drain ();
  check int "no turn" 0 !(rig.turns);
  check int "no queued message" 0 (List.length !(rig.asked));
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
    (sent rig ~user_id:stranger ~text:code ~ts:"1710000000.000807")
;;

let a_linked_writer_s_code_stays_private () =
  Rig.with_rig @@ fun rig ->
  let code = take_code rig rig.fixture.admin_user_id in
  check string "never published" "guest_code_sent" (sent rig ~user_id:"U0ADMIN1" ~text:code ~ts:"1710000000.000808");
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
  rig.drain ();
  check int "no turn" 0 !(rig.turns);
  check (list string) "no disclosure" [] !(rig.ephemerals);
  check bool "no path was created" false (guest_path_open ());
  Rig.install_apps ~workspace:Rig.team;
  check string "the original app still accepts the invitation" "guest_code_sent"
    (sent rig ~user_id:stranger ~text:code ~ts:"1710000000.000913");
  rig.drain ();
  check (list string) "the original code worked" [ welcomed ] !(rig.ephemerals)
;;

let a_previous_registration_cannot_open_a_guest_path () =
  Rig.with_rig @@ fun rig ->
  let owner = rig.fixture.admin_user_id in
  let code = take_code rig owner in
  let register app_id =
    ignore (Masc_test_rbac_fixture.register_slack_owner rig.fixture ~keeper:Rig.keeper
      ~owner ~team:Rig.team ~user:"U0ADMIN1" ~app_id)
  in
  register "AOTHERAPP";
  register "AOWN";
  check string "the old code stays private" "guest_code_sent"
    (sent rig ~user_id:stranger ~text:code ~ts:"1710000000.000914");
  rig.drain ();
  check (list string) "no grant" [ not_welcomed ] !(rig.ephemerals);
  check bool "no old invitation can open a path" false (guest_path_open ());
  check string "the guest still needs a new code" "sender_not_linked"
    (sent rig ~user_id:stranger ~text:"hello" ~ts:"1710000000.000915")
;;

let quoted_and_repeated_invitations () =
  Rig.with_rig @@ fun rig ->
  let code = take_code rig rig.fixture.admin_user_id in
  let send ts text =
    rig.ephemerals := [];
    check string "reserved" "guest_code_sent" (sent rig ~user_id:stranger ~text ~ts);
    rig.drain ();
    !(rig.ephemerals)
  in
  let quoted_reply = send "1710000000.000860" ("`" ^ code ^ "`") in
  check_single_ephemeral "no need to issue a second invitation" quoted_reply;
  check bool "the quoted code was neither taken nor spent" false
    (List.mem welcomed quoted_reply || List.mem not_welcomed quoted_reply);
  check (list string) "same invitation works" [ welcomed ] (send "1710000000.000861" code);
  let repeat_reply = send "1710000000.000862" code in
  check_single_ephemeral "no second grant needed" repeat_reply;
  check bool "a repeat neither welcomes again nor says it failed" false
    (List.mem welcomed repeat_reply || List.mem not_welcomed repeat_reply);
  check int "no turn" 0 !(rig.turns);
  check (pair int int) "kept private" (0, 0) (rig.kept ())
;;

(* The gateway cannot tell which codes are live, so it lets nobody in and does
   not call the code used up. The same code works once the file is back. *)
let a_code_waits_while_the_codes_cannot_be_read () =
  Rig.with_rig @@ fun rig ->
  let code = take_code rig rig.fixture.admin_user_id in
  let base_path = Env_config_core.base_path () and filename = "slack-guest-codes.json" in
  let write text =
    match Authz_local_operator.write_private_file ~base_path ~filename text with
    | Ok (_ : string) -> ()
    | Error error -> fail (Authz_local_operator.write_error_to_string error)
  in
  let saved =
    match Authz_local_operator.read_private_file ~base_path ~filename with
    | Ok (Some text) -> text
    | Ok None -> fail "the code was not saved"
    | Error detail -> fail detail
  in
  write {|{"invitations":[{"code":"unknown"}]}|};
  check string "never conversation" "guest_code_sent"
    (send_and_check_notice ~spent:false (fun () ->
       sent rig ~user_id:stranger ~text:code ~ts:"1710000000.000870"));
  rig.drain ();
  check_single_ephemeral "the writer is answered" !(rig.ephemerals);
  check bool "neither welcomed nor told to get a new code" false
    (List.mem welcomed !(rig.ephemerals) || List.mem not_welcomed !(rig.ephemerals));
  check string "still no guest" "sender_not_linked"
    (sent rig ~user_id:stranger ~text:"안녕하세요" ~ts:"1710000000.000871");
  write saved;
  rig.drain ();
  rig.ephemerals := [];
  check string "the same code" "guest_code_sent"
    (sent rig ~user_id:stranger ~text:code ~ts:"1710000000.000872");
  rig.drain ();
  check (list string) "lets the writer in" [ welcomed ] !(rig.ephemerals)
;;

let cases =
  [ test_case "a code waits while the codes cannot be read" `Quick
      a_code_waits_while_the_codes_cannot_be_read
  ; test_case "quoted and repeated invitations" `Quick quoted_and_repeated_invitations
  ; test_case "same workspace, different app" `Quick another_app_in_the_same_team_does_not_inherit_the_owner
  ; test_case "a prior registration cannot open a guest path" `Quick
      a_previous_registration_cannot_open_a_guest_path
  ; test_case "a stranger becomes a guest by sending a code" `Quick
      a_stranger_becomes_a_guest_by_sending_a_code
  ; test_case "a guest's mention reads by the names on record" `Quick
      a_guest_s_mention_reads_by_the_names_on_record
  ; test_case "name lookup failure preserves the grant" `Quick a_lookup_failure_does_not_undo_the_grant
  ; test_case "a replacement grant withdraws the original welcome" `Quick
      a_new_grant_withdraws_the_original_welcome
  ; test_case "workspace replacement suspends admission, invitations and replies" `Quick
      the_registered_workspace_controls_invites_and_delivery
  ; test_case "Slack Connect visitors keep their own sender team" `Quick
      slack_connect_preserves_the_visitors_team
  ; test_case "a code lets nobody in while the path is shut" `Quick
      a_code_lets_nobody_in_while_the_path_is_shut
  ; test_case "a code of another Keeper is not read" `Quick a_code_of_another_keeper_is_not_read
  ; test_case "an invitation with a native table" `Quick an_invitation_with_figures_uses_only_its_wire_text
  ; test_case "a code whose taker may not change the Keeper grants nothing" `Quick
      a_code_whose_taker_may_not_change_the_keeper_grants_nothing
  ; test_case "a code in a channel is not read" `Quick a_code_in_a_channel_is_not_read
  ; test_case "a withdrawn code stays private" `Quick a_withdrawn_code_stays_private
  ; test_case "a code past its day is not read" `Quick a_code_past_its_day_is_not_read
  ; test_case "a linked writer's code stays private" `Quick a_linked_writer_s_code_stays_private
  ; test_case "a turned-away writer is told whom to ask" `Quick a_turned_away_writer_is_told_whom_to_ask
  ]
;;
