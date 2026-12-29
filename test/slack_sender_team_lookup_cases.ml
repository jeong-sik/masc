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

let app_mention ~ts ~sender_team_id =
  Gw.App_mention
    { conversation = None; channel_id = Rig.channel; thread_ts = None; user_id = linked; user_name = None
    ; text = "look at this"; blocks = Slack_block_text.none
    ; ts; bot_id = None; files = []; team_id = Some Rig.host_team; sender_team_id }
;;

let a_mention_that_names_no_workspace_gets_it_too () =
  Rig.with_rig @@ fun rig ->
  let mention = app_mention ~ts:"1710000000.000403" ~sender_team_id:None in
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

let receive (rig : Rig.t) event =
  Server_slack_names.with_sender_team ~clock:rig.clock ~user_directory:rig.user_directory event
    rig.submit
  |> Rig.receipt_label
;;

let pause_once pending () =
  if !pending then (
    pending := false;
    Eio.Fiber.await_cancel ())
;;

let a_missing_workspace_still_needs_an_answer () =
  let pending = ref true in
  Rig.with_rig ~on_lookup:(pause_once pending) @@ fun rig ->
  let event = no_workspace ~user_id:linked ~ts:"1710000000.000410" in
  check string "the writer was not identified by the deadline" "retryable" (receive rig event);
  check (pair int int) "no attention or wake" (0, 0) (rig.kept ());
  check string "a redelivery has its own deadline" "durable" (receive rig event);
  rig.drain ();
  check int "delivered once" 1 !(rig.turns)
;;

let display_names_share_the_time_left_for_a_message () =
  let pending = ref false in
  Rig.with_rig ~on_lookup:(pause_once pending) @@ fun rig ->
  let known = "U0KNOWN" and missed = "U0NEW" in
  let local = Slack_user_directory.display_label rig.user_directory ~user_id:known in
  check (option string) "a cached mention" (Some (Rig.display_name known)) local;
  pending := true;
  let send ts =
    let text = Printf.sprintf "<@%s> <@%s>" known missed in
    let event = Rig.message ~user_id:linked ~text ~ts () in
    check string "display names cannot withhold the receipt" "durable" (receive rig event);
    rig.drain ();
    match !(rig.asked) with
    | { Rig.content; _ } :: _ -> content
    | [] -> fail "missing Slack turn"
  in
  let first = send "1710000000.000411" in
  check (list string) "no new request per mention after the writer's name ran late"
    [ known; linked ] (List.rev !(rig.looked_up));
  check string "the cached name and the unresolved ID reach the Keeper"
    ("@" ^ Rig.display_name known ^ " <@" ^ missed ^ ">") first;
  let next = send "1710000000.000412" in
  check string "a skipped name is eligible on the next message"
    ("@" ^ Rig.display_name known ^ " @" ^ Rig.display_name missed) next;
  check (option string) "the late writer was not cached as a failed account"
    (Some (Rig.display_name linked)) (rig.remembered linked)
;;

let an_app_mention_cannot_start_a_late_channel_read () =
  Rig.with_rig ~on_lookup:(pause_once (ref true)) @@ fun rig ->
  let clock = rig.clock and user_directory = rig.user_directory in
  let calls = ref 0 in
  let read ~timeout_sec =
    incr calls;
    check bool "a positive HTTP timeout" true (timeout_sec > 0.);
    { Slack_rest_client.channel_id = Rig.channel; channel_name = Some "updates"
    ; is_im = Some false; is_mpim = Some false }
  in
  let label ts =
    let event = app_mention ~ts ~sender_team_id:(Some Rig.team) in
    match Server_slack_names.with_sender_team ~clock ~user_directory event (fun ev ->
      ignore (Server_slack_names.resolve_event_identity ~user_directory ev : Gw.slack_event);
      Ok (Server_slack_names.channel_before_ack ~clock read))
    with
    | Ok (Some info) -> info.channel_name
    | Ok None -> None
    | Error (Gw.Retryable_refusal detail) -> fail detail
  in
  check (option string) "only the ID when the author used the time" None
    (label "1710000000.000413");
  check int "no HTTP request" 0 !calls;
  check (option string) "the next event can read its channel" (Some "updates")
    (label "1710000000.000414");
  check int "one channel lookup" 1 !calls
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
  ; test_case "a required workspace lookup can be retried" `Quick
      a_missing_workspace_still_needs_an_answer
  ; test_case "a message shares one deadline across author and mentions" `Quick
      display_names_share_the_time_left_for_a_message
  ; test_case "a mention shares its author's remaining time with the channel" `Quick
      an_app_mention_cannot_start_a_late_channel_read
  ]
;;
