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
  Eio.Switch.run @@ fun sw ->
  let failed = ref false in
  let failing =
    Server_slack_names.user_directory ~sw ~clock:rig.clock ~fetch:(fun ~user_id ->
      if !failed then
        Ok { Slack_rest_client.user_id; team_id = Some Rig.team; is_bot = Some false
           ; name = None; real_name = None; display_name = Some "Writer" }
      else (
        failed := true;
        Error (Slack_rest_client.Network
          (Masc_http_client.Request_failed (Masc_http_client.Pool.Exchange_failed "connection reset")))))
  in
  let event = no_workspace ~user_id:linked ~ts:"1710000000.000407" in
  (match rig.resolve (Some failing) event with
   | Error (Gw.Retryable_refusal (_ : string)) -> ()
   | Ok (_ : Gw.slack_event) -> fail "a failed lookup let the event through");
  check (option string) "no display retry inside the failure TTL" None
    (Slack_user_directory.display_label failing ~user_id:linked);
  check (option string) "the next identity check can recover" (Some Rig.team)
    (sender_team (resolved rig (Some failing) event))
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
  Server_slack_names.with_sender_team ~clock:rig.clock ~keeper_name:Rig.keeper ~user_directory:rig.user_directory event
    rig.submit
  |> Rig.receipt_label
;;

let with_delayed_profile test =
  let holding = ref false in
  let wait, respond = Eio.Promise.create () in
  let hold () = holding := true in
  let release () = ignore (Eio.Promise.try_resolve respond () : bool) in
  let on_lookup () = if !holding then Eio.Promise.await wait in
  Rig.with_rig ~on_lookup @@ fun rig ->
  Fun.protect ~finally:release (fun () -> test rig ~hold ~release)
;;

let a_missing_workspace_still_needs_an_answer () =
  with_delayed_profile @@ fun rig ~hold ~release ->
  hold ();
  let acks = ref [] in
  let event = no_workspace ~user_id:linked ~ts:"1710000000.000410" in
  let deliver id =
    Slack_socket_client.For_testing.deliver
      ~admit:(fun ev -> Server_slack_names.with_sender_team ~clock:rig.clock
        ~keeper_name:Rig.keeper ~user_directory:rig.user_directory ev rig.submit)
      ~send_ack:(fun id -> acks := id :: !acks) { envelope_id = Some id; event }
    |> Rig.receipt_label
  in
  let display () =
    let another = Rig.message ~user_id:linked ~ts:"1710000000.000420" () in
    Server_slack_names.with_sender_team ~clock:rig.clock ~keeper_name:Rig.keeper
      ~user_directory:rig.user_directory another (fun _ ->
        Ok (Slack_user_directory.display_label rig.user_directory ~user_id:linked))
  in
  let first, label = Eio.Fiber.pair (fun () -> deliver "first") display in
  check string "identity needed before acceptance" "retryable" first;
  check bool "the label alone can be skipped" true (label = Ok None);
  check (list string) "the two waits shared one pending profile" [linked] !(rig.looked_up);
  check (list string) "no premature acknowledgement" [] !acks;
  check (pair int int) "no attention or wake" (0, 0) (rig.kept ());
  Eio.Switch.run (fun sw ->
    let other = Server_slack_names.user_directory ~sw ~clock:rig.clock ~fetch:(fun ~user_id ->
      Ok { Slack_rest_client.user_id; team_id = Some Rig.host_team; is_bot = Some false
         ; name = None; real_name = None; display_name = Some "Other app" })
    in
    check (option string) "the same ID in another app reads its own workspace" (Some Rig.host_team)
      (sender_team (resolved rig (Some other) event)));
  release ();
  rig.drain ();
  check (pair int int) "a late profile cannot start the expired turn" (0, 0) (rig.kept ());
  check string "the original app can accept the retry" "durable" (deliver "retry");
  rig.drain ();
  check (list string) "only the retry is acknowledged" ["retry"] !acks;
  check (list string) "the checked profile serves the retry too" [linked] !(rig.looked_up);
  check int "delivered once" 1 !(rig.turns)
;;

let a_cancelled_waiter_leaves_the_other_profile_read_intact () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let exception Interrupted_read in
  let requests = ref 0 in
  let hold, resume = Eio.Promise.create () in
  let fetch ~user_id =
    incr requests;
    if !requests = 1 then raise Interrupted_read;
    Eio.Promise.await hold;
    Ok { Slack_rest_client.user_id; team_id = Some Rig.team; is_bot = Some false
       ; name = None; real_name = None; display_name = Some "Writer" }
  in
  let directory = Server_slack_names.user_directory ~sw ~clock:(Eio.Stdenv.clock env) ~fetch in
  let read () = Slack_user_directory.user_info directory ~user_id:linked in
  check_raises "the lookup exception reaches its waiter" Interrupted_read
    (fun () -> ignore (read () : Slack_user_directory.lookup_result));
  let context, signal = Eio.Promise.create () in
  let first = Eio.Fiber.fork_promise ~sw (fun () ->
    try
      Eio.Cancel.sub (fun cc ->
        Eio.Promise.resolve signal cc;
        ignore (read () : Slack_user_directory.lookup_result));
      false
    with Eio.Cancel.Cancelled _ -> true)
  in
  let cc = Eio.Promise.await context in
  let second = Eio.Fiber.fork_promise ~sw read in
  Eio.Fiber.yield ();
  Eio.Cancel.cancel cc Exit;
  Eio.Promise.resolve resume ();
  check bool "the first waiter leaves" true (Eio.Promise.await_exn first);
  (match Eio.Promise.await_exn second with
   | Ok profile -> check (option string) "the other waiter gets the workspace" (Some Rig.team) profile.team_id
   | Error _ -> fail "the other mandatory read lost its answer");
  check int "the failed read was retired, its replacement was shared" 2 !requests
;;

let display_names_share_the_time_left_for_a_message () =
  with_delayed_profile @@ fun rig ~hold ~release ->
  let known = "U0KNOWN" and missed = "U0NEW" in
  let local = Slack_user_directory.display_label rig.user_directory ~user_id:known in
  check (option string) "a cached mention" (Some (Rig.display_name known)) local;
  hold ();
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
  release ();
  let next = send "1710000000.000412" in
  check (list string) "only the previously skipped mention needs Slack"
    [known; linked; missed] (List.rev !(rig.looked_up));
  check string "a skipped name is eligible on the next message"
    ("@" ^ Rig.display_name known ^ " @" ^ Rig.display_name missed) next;
  check (option string) "the late writer was not cached as a failed account"
    (Some (Rig.display_name linked)) (rig.remembered linked)
;;

let an_app_mention_cannot_start_a_late_channel_read () =
  with_delayed_profile @@ fun rig ~hold ~release ->
  hold ();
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
    match Server_slack_names.with_sender_team ~clock ~keeper_name:Rig.keeper ~user_directory event (fun ev ->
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
  release ();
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
  ; test_case "one cancelled identity waiter leaves its peer and the app read intact" `Quick
      a_cancelled_waiter_leaves_the_other_profile_read_intact
  ; test_case "a message shares one deadline across author and mentions" `Quick
      display_names_share_the_time_left_for_a_message
  ; test_case "a mention shares its author's remaining time with the channel" `Quick
      an_app_mention_cannot_start_a_late_channel_read
  ]
;;
