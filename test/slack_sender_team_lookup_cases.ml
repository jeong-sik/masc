(* A person's message or mention that names no writer's workspace (#60466),
   against a real zone ({!Slack_sender_gate_rig}): every socket event passes
   {!Server_slack_names.with_sender_team} before its
   path, and it asks [users.info] for the workspace. A linked person's
   message then reaches a turn instead of being turned away as a stranger. *)

open Alcotest
module Rig = Slack_sender_gate_rig
module Gw = Slack_gateway_state

let linked = "U0ADMIN1"

let sender_team (ev : Gw.slack_event) =
  match ev with
  | Gw.Message_create { sender_team_id; _ } | Gw.App_mention { sender_team_id; _ } ->
    sender_team_id
  | Gw.Reaction_added _ | Gw.Agent_session_stopped _ | Gw.Feedback_given _
  | Gw.Question_submitted _ | Gw.Tool_approval_action _ | Gw.App_home_opened _ | Gw.App_context_changed _
  | Gw.Agent_session_title_changed _ | Gw.Ignored_event _ ->
    fail "not a person's message"
;;

let resolved (rig : Rig.t) directory ev =
  match rig.resolve directory ev with
  | Ok ev -> ev
  | Error (Gw.Retryable_refusal detail) -> failf "the lookup was refused: %s" detail
;;

let no_workspace ~user_id ~ts = Rig.message ~sender_team_id:None ~user_id ~ts ()

let a_linked_writer_whose_message_names_no_workspace_reaches_a_turn () =
  Rig.with_rig @@ fun rig ->
  check bool "as it came, the writer is a stranger" false
    (String.equal "durable"
       (Rig.receipt_label (rig.submit (no_workspace ~user_id:linked ~ts:"1710000000.000401"))));
  let ev = resolved rig (Some rig.user_directory) (no_workspace ~user_id:linked ~ts:"1710000000.000402") in
  check (option string) "users.info named the workspace" (Some Rig.team) (sender_team ev);
  check bool "users.info was asked" true (List.mem linked !(rig.looked_up));
  check string "admitted" "durable" (Rig.receipt_label (rig.submit ev));
  rig.drain ();
  check int "one turn" 1 !(rig.turns)
;;

let a_mention_that_names_no_workspace_gets_it_too () =
  Rig.with_rig @@ fun rig ->
  let mention =
    Gw.App_mention
      { channel_id = Rig.channel; thread_ts = None; user_id = linked; user_name = None
      ; text = "look at this"
      ; blocks = Slack_block_text.none
      ; ts = "1710000000.000403"; bot_id = None; files = []; team_id = Some Rig.host_team
      ; sender_team_id = None }
  in
  check (option string) "users.info named the workspace" (Some Rig.team)
    (sender_team (resolved rig (Some rig.user_directory) mention))
;;

let a_message_that_names_its_workspace_asks_nothing () =
  Rig.with_rig @@ fun rig ->
  let ev = Rig.message ~user_id:linked ~ts:"1710000000.000404" () in
  check (option string) "the event's own workspace" (Some Rig.team)
    (sender_team (resolved rig (Some rig.user_directory) ev));
  check bool "users.info was not asked" false (List.mem linked !(rig.looked_up))
;;

let an_answer_without_a_workspace_or_from_a_bot_leaves_none () =
  Rig.with_rig @@ fun rig ->
  List.iter
    (fun user_id ->
      check (option string) (user_id ^ " has no workspace") None
        (sender_team
           (resolved rig (Some rig.user_directory) (no_workspace ~user_id ~ts:"1710000000.000405"))))
    [ Rig.of_no_workspace; Rig.robot ]
;;

let without_a_directory_the_event_goes_on_as_it_came () =
  Rig.with_rig @@ fun rig ->
  check (option string) "nothing could be asked" None
    (sender_team (resolved rig None (no_workspace ~user_id:linked ~ts:"1710000000.000406")))
;;

(* A failed answer is asked again by Slack's redelivery instead of turning a
   linked person away. *)
let a_failed_lookup_is_a_retryable_refusal () =
  Rig.with_rig @@ fun rig ->
  let failing =
    Slack_user_directory.create
      ~success_ttl_sec:3600.0 ~failure_ttl_sec:300.0
      ~fetch:(fun ~user_id:_ -> Error
          (Slack_rest_client.Network
             (Masc_http_client.Request_failed
                (Masc_http_client.Pool.Exchange_failed "connection reset"))))
      ~now:(fun () -> 0.0) ()
  in
  match rig.resolve (Some failing) (no_workspace ~user_id:linked ~ts:"1710000000.000407") with
  | Error (Gw.Retryable_refusal (_ : string)) -> ()
  | Ok (_ : Gw.slack_event) -> fail "a failed lookup let the event through"
;;

let a_profile_for_another_person_does_not_supply_a_workspace () =
  Rig.with_rig ~profile_id:(fun _ -> "U0MEMBER1") @@ fun rig ->
  let event = no_workspace ~user_id:linked ~ts:"1710000000.000408" in
  let received = resolved rig (Some rig.user_directory) event in
  check (option string) "no borrowed workspace" None (sender_team received);
  ignore (rig.submit received : Rig.receipt);
  rig.drain ();
  check int "an unverified writer cannot start a turn" 0 !(rig.turns)
;;

let cases =
  [ test_case "a linked writer whose message names no workspace reaches a turn" `Quick
      a_linked_writer_whose_message_names_no_workspace_reaches_a_turn
  ; test_case "a mention that names no workspace gets it too" `Quick
      a_mention_that_names_no_workspace_gets_it_too
  ; test_case "a message that names its workspace asks nothing" `Quick
      a_message_that_names_its_workspace_asks_nothing
  ; test_case "an answer without a workspace, or from a bot, leaves none" `Quick
      an_answer_without_a_workspace_or_from_a_bot_leaves_none
  ; test_case "without a directory the event goes on as it came" `Quick
      without_a_directory_the_event_goes_on_as_it_came
  ; test_case "a failed lookup is a retryable refusal" `Quick a_failed_lookup_is_a_retryable_refusal
  ; test_case "a workspace lookup must identify the writer" `Quick
      a_profile_for_another_person_does_not_supply_a_workspace
  ]
;;
