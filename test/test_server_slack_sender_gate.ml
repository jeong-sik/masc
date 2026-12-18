(* Who a Keeper answers through a Slack app (user decision 2026-12-14): the
   gateway against a real zone ({!Slack_sender_gate_rig}) on the turn path,
   the ambient path, the app's Messages tab and a tool approval button, its
   guests ({!Slack_guest_gateway_cases}), reactions on the bot's messages
   ({!Slack_reaction_turn_cases}), and the pure verdicts
   ({!Slack_sender_gate_verdict_cases}). A refusal is told apart by its
   receipt and by the notice its variant gives, never by the wording. *)

open Alcotest
open Masc
module Rig = Slack_sender_gate_rig
module Gate = Server_slack_sender_gate
module Access = Slack_sender_access
module A = Slack_tool_approval
module Gw = Slack_gateway_state

let told = Rig.told

let nothing_kept_of (rig : Rig.t) account =
  check bool (account ^ " was not looked up") false (List.mem account !(rig.looked_up));
  check (option string) (account ^ " has no name on disk") None (rig.remembered account)
;;

let named (rig : Rig.t) account =
  check (option string) (account ^ " is named on disk") (Some (Rig.display_name account))
    (rig.remembered account)
;;

(* ---- the turn path ---- *)

let an_unlinked_writer_is_told_to_ask_for_a_guest_code_and_no_turn_runs () =
  Rig.with_rig @@ fun rig ->
  check string "turned away" "sender_not_linked"
    (Rig.receipt_label (rig.submit (Rig.message ~user_id:"U0STRANGER" ~ts:"1710000000.000002" ())));
  rig.drain ();
  check int "no turn" 0 !(rig.turns);
  check (pair int int) "nothing of the message is kept" (0, 0) (rig.kept ());
  check (list string) "told to ask the Admin to be let in" [ told ~by_direct_message:false Access.Not_linked ]
    !(rig.ephemerals);
  nothing_kept_of rig "U0STRANGER"
;;

let a_linked_allowed_writer_reaches_a_turn () =
  Rig.with_rig @@ fun rig ->
  check string "admitted" "durable"
    (Rig.receipt_label (rig.submit (Rig.message ~user_id:"U0ADMIN1" ~ts:"1710000000.000003" ())));
  rig.drain ();
  check int "one turn" 1 !(rig.turns);
  check (list string) "no notice" [] !(rig.ephemerals);
  named rig "U0ADMIN1"
;;

(* Channel admission keeps a Slack turn under the name its workspace, channel
   and timestamp give it. The request carries that same name, so the receipt
   the gateway holds finds the turn when it takes its 👀 back. *)
let a_turn_is_asked_for_under_the_name_admission_keeps () =
  Rig.with_rig @@ fun rig ->
  check string "admitted" "durable"
    (Rig.receipt_label (rig.submit (Rig.message ~user_id:"U0ADMIN1" ~ts:"1710000000.000007" ())));
  rig.drain ();
  match !(rig.asked) with
  | [ { Rig.operation_id; delivery; _ } ] ->
    (match delivery.Gate_keeper_backend.continuation_channel, delivery.external_message_id with
     | Keeper_continuation_channel.Slack { team_id = Some team; channel_id; _ }, Some message ->
       check string "the turn's own name"
         (Keeper_fork_dialogue.slack_operation ~team ~channel:channel_id ~message)
         operation_id
     | Keeper_continuation_channel.Slack { team_id = None; _ }, (Some _ | None)
     | Keeper_continuation_channel.Slack { team_id = Some _; _ }, None ->
       fail "the Slack turn names no workspace or no message"
     | ( Keeper_continuation_channel.Dashboard _ | Discord _ | Telegram _ | Imessage _ | Gate _
       | Keeper _ | Unrouted _ ),
       (Some _ | None) ->
       fail "not a Slack turn")
  | [] | _ :: _ :: _ -> fail "expected one turn"
;;

let a_linked_writer_who_may_not_talk_is_told_so () =
  Rig.with_rig @@ fun rig ->
  check string "turned away" "sender_not_allowed"
    (Rig.receipt_label (rig.submit (Rig.message ~user_id:"U0MEMBER1" ~ts:"1710000000.000004" ())));
  rig.drain ();
  check int "no turn" 0 !(rig.turns);
  check (list string) "told to ask the Admin to be let in"
    [ told ~by_direct_message:false (Access.Guest_refused { linked = true; refusal = Authz_slack_guest.Not_a_guest }) ]
    !(rig.ephemerals);
  nothing_kept_of rig "U0MEMBER1"
;;

(* The account is one the gate admits, so only [bot_id] keeps the mention from
   a turn. Without it two Keepers' apps could go on answering each other. *)
let a_mention_a_bot_wrote_starts_no_turn () =
  Rig.with_rig @@ fun rig ->
  let mention ~ts extra =
    let payload =
      `Assoc
        ([ "type", `String "app_mention"; "channel", `String Rig.channel
         ; "user", `String "U0ADMIN1"; "user_team", `String Rig.team
         ; "text", `String "<@UBOT> done"; "ts", `String ts ]
         @ extra)
    in
    match
      Gw.decode_event ~bot_user_id:(Some "UBOT") ~team_id:(Some Rig.host_team)
        ~event_type:"app_mention" ~payload
    with
    | Ok event -> Rig.receipt_label (rig.submit event)
    | Error error -> fail error
  in
  check string "a bot's mention is dropped" "bot_echo"
    (mention ~ts:"1710000000.000021" [ "bot_id", `String "B0OTHER" ]);
  rig.drain ();
  check int "no turn" 0 !(rig.turns);
  check string "a person's mention is taken" "durable" (mention ~ts:"1710000000.000022" []);
  rig.drain ();
  check int "one turn" 1 !(rig.turns)
;;

(* A channel bound to no Keeper drops the event unread, so nobody's name is
   looked up for it. *)
let an_event_dropped_unread_names_nobody () =
  Rig.with_rig @@ fun rig ->
  check string "dropped" "unbound_channel"
    (Rig.receipt_label
       (rig.submit (Rig.message ~channel_id:"C999" ~user_id:"U0STRANGER" ~ts:"1710000000.000011" ())));
  nothing_kept_of rig "U0STRANGER"
;;

(* In a Slack Connect channel [team] and the wrapper name the host; the
   writer's own workspace is [user_team], and the link holds that one. A
   gateway that judged by the wrapper's team would find no link here. *)
let a_mention_is_judged_by_the_writers_own_workspace () =
  Rig.with_rig @@ fun rig ->
  let payload =
    `Assoc
      [ "type", `String "app_mention"; "channel", `String Rig.channel; "user", `String "U0ADMIN1"
      ; "text", `String "<@UBOT> hi"; "ts", `String "1710000000.000005"
      ; "user_team", `String Rig.team; "team", `String Rig.host_team ]
  in
  match
    Gw.decode_event ~bot_user_id:(Some "UBOT") ~team_id:(Some Rig.host_team)
      ~event_type:"app_mention" ~payload
  with
  | Error detail -> fail detail
  | Ok ev ->
    check string "admitted" "durable" (Rig.receipt_label (rig.submit ev));
    check int "one turn" 1 !(rig.turns)
;;

(* ---- the ambient path ---- *)

(* The writer's workspace each chat row of [account] keeps. *)
let kept_writer_workspaces account =
  match
    Keeper_chat_store.load_history_page_result ~base_dir:(Env_config_core.base_path ())
      ~keeper_name:Rig.keeper ()
  with
  | Error error -> fail (Keeper_chat_history_page.error_to_string error)
  | Ok page ->
    List.filter_map
      (fun (m : Keeper_chat_store.chat_message) ->
        match m.speaker with
        | Some { speaker_id = Some id; _ } when String.equal id account ->
          Some (Option.value m.sender_workspace_id ~default:"-")
        | Some _ | None -> None)
      page.Keeper_chat_store.history_messages
;;

(* The Admin's row also keeps the writer's workspace, which is not the
   workspace the delivery named, so a later read finds the Admin's link. *)
let ambient_writers_are_kept_only_when_admitted () =
  Rig.with_rig @@ fun rig ->
  let sat_in ~user_id ~ts = rig.ambient (Rig.message ~mentions_bot:false ~user_id ~ts ()) in
  check string "an unlinked writer" "sender_not_linked"
    (Rig.receipt_label (sat_in ~user_id:"U0STRANGER" ~ts:"1710000000.000006"));
  check string "a linked writer who may not talk" "sender_not_allowed"
    (Rig.receipt_label (sat_in ~user_id:"U0MEMBER1" ~ts:"1710000000.000007"));
  rig.drain ();
  check (pair int int) "no row and no stimulus" (0, 0) (rig.kept ());
  check (list string) "nobody is told" [] !(rig.ephemerals);
  nothing_kept_of rig "U0STRANGER";
  nothing_kept_of rig "U0MEMBER1";
  check string "the Admin" "durable"
    (Rig.receipt_label (sat_in ~user_id:"U0ADMIN1" ~ts:"1710000000.000008"));
  check (pair int int) "one row and one stimulus" (1, 1) (rig.kept ());
  check int "no turn" 0 !(rig.turns);
  check (list string) "the writer's workspace" [ Rig.team ] (kept_writer_workspaces "U0ADMIN1");
  named rig "U0ADMIN1"
;;

(* ---- the Messages tab ---- *)

(* The prompts name the Keeper's work, and the viewing context is the
   opener's: neither is offered or kept for someone the Keeper does not talk
   to. *)
let only_an_admitted_opener_gets_the_keepers_prompts () =
  Rig.with_rig @@ fun rig ->
  List.iter
    (fun user_id ->
      check string (user_id ^ " is acknowledged") "observational"
        (Rig.receipt_label (rig.open_home ~user_id)))
    [ "U0STRANGER"; "U0MEMBER1" ];
  rig.drain ();
  check int "no prompts for the turned away" 0 !(rig.prompts_sent);
  check int "no viewing context kept for them" 0 (Slack_context_cache.length rig.context_cache);
  check string "the Admin is acknowledged" "observational"
    (Rig.receipt_label (rig.open_home ~user_id:"U0ADMIN1"));
  rig.drain ();
  check int "the Admin gets the prompts" 1 !(rig.prompts_sent);
  check int "and their viewing context is kept" 1 (Slack_context_cache.length rig.context_cache)
;;

(* ---- a tool approval button ---- *)

(* No prompt is registered, so an authorized presser is told the request is
   over and a refused one why: the notice shows how the presser was judged.
   Whether the Keeper is an Operator Keeper comes from the zone. *)
let approval_click ?(channel_id = Rig.channel) ?(keeper_name = Rig.keeper) ~user_team_id () =
  Gw.Tool_approval_action
    { channel_id; message_ts = "1710000000.000100"; thread_ts = None; user_id = "U0ADMIN1"
    ; keeper_name; approval_id = "ap-none"; decision = A.Approve; team_id = Some Rig.host_team
    ; user_team_id }
;;

let refusal_notices =
  List.map Gate.approval_refusal_notice
    [ A.Not_an_operator_keeper; A.No_clicking_user; A.Presser_not_allowed "any"
    ; A.No_user_only_operator; A.Blank_user_only_operator
    ; A.Not_the_user_only_operator { clicking = "U0A"; operator_id = "U0B" } ]
;;

let a_presser_is_judged_by_their_link () =
  Rig.with_rig @@ fun rig ->
  let notice click =
    rig.ephemerals := [];
    check string "acknowledged" "observational" (Rig.receipt_label (rig.submit click));
    rig.drain ();
    match !(rig.ephemerals) with
    | [ text ] -> text
    | _ -> failf "expected one ephemeral, got %d" (List.length !(rig.ephemerals))
  in
  check bool "the linked Admin is authorized" false
    (List.mem (notice (approval_click ~user_team_id:(Some Rig.team) ())) refusal_notices);
  check string "the same id named by no workspace is not linked"
    (Gate.approval_refusal_notice (A.Presser_not_allowed (Access.decision_code Access.Not_linked)))
    (notice (approval_click ~user_team_id:None ()));
  check string "a Keeper that is no Operator Keeper is refused for the Keeper"
    (Gate.approval_refusal_notice A.Not_an_operator_keeper)
    (notice
       (approval_click ~channel_id:Rig.other_channel ~keeper_name:Rig.other_keeper
          ~user_team_id:(Some Rig.team) ()))
;;

(* ---- a zone that cannot be trusted ---- *)

(* Nobody is judged against a state the zone does not trust: each entry
   asks Slack to send the event again, and nothing is told or kept. *)
let an_uncertain_zone_turns_every_entry_into_a_retry () =
  Rig.with_rig @@ fun rig ->
  Rig.stop_the_log rig;
  check string "a turn" "retryable"
    (Rig.receipt_label (rig.submit (Rig.message ~user_id:"U0ADMIN1" ~ts:"1710000000.000009" ())));
  check string "a message sat in on" "retryable"
    (Rig.receipt_label
       (rig.ambient (Rig.message ~mentions_bot:false ~user_id:"U0ADMIN1" ~ts:"1710000000.000010" ())));
  check string "an approval click" "retryable"
    (Rig.receipt_label (rig.submit (approval_click ~user_team_id:(Some Rig.team) ())));
  rig.drain ();
  check int "no turn" 0 !(rig.turns);
  check (pair int int) "nothing kept" (0, 0) (rig.kept ());
  check (list string) "nobody is told" [] !(rig.ephemerals)
;;

let () =
  run
    "server_slack_sender_gate"
    [ "verdict", Slack_sender_gate_verdict_cases.cases
    ; ( "turn"
      , [ test_case "an unlinked writer" `Quick an_unlinked_writer_is_told_to_ask_for_a_guest_code_and_no_turn_runs
        ; test_case "a linked allowed writer" `Quick a_linked_allowed_writer_reaches_a_turn
        ; test_case "named as admission keeps it" `Quick
            a_turn_is_asked_for_under_the_name_admission_keeps
        ; test_case "a linked writer not allowed" `Quick a_linked_writer_who_may_not_talk_is_told_so
        ; test_case "the writer's own workspace" `Quick
            a_mention_is_judged_by_the_writers_own_workspace
        ; test_case "a mention a bot wrote" `Quick a_mention_a_bot_wrote_starts_no_turn
        ; test_case "an event dropped unread" `Quick an_event_dropped_unread_names_nobody
        ] )
    ; "reaction", Slack_reaction_turn_cases.cases
    ; "guest", Slack_guest_gateway_cases.cases
    ; "link code", Slack_link_code_gateway_cases.cases
    ; "guest code", Slack_guest_code_gateway_cases.cases
    ; "writer's workspace", Slack_sender_team_lookup_cases.cases
    ; "guest reply token", Slack_guest_gateway_cases.reply_token_cases
    ; ( "ambient"
      , [ test_case "kept only when admitted" `Quick ambient_writers_are_kept_only_when_admitted ] )
    ; ( "messages tab"
      , [ test_case "prompts only for an admitted opener" `Quick
            only_an_admitted_opener_gets_the_keepers_prompts
        ] )
    ; ( "tool approval"
      , [ test_case "the presser's link" `Quick a_presser_is_judged_by_their_link ] )
    ; ( "uncertain zone"
      , [ test_case "every entry is retried" `Quick an_uncertain_zone_turns_every_entry_into_a_retry ]
      )
    ]
;;
