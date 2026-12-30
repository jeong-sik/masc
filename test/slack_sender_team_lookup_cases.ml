(* A message or mention that names no writer's workspace (#60466),
   against a real zone ({!Slack_sender_gate_rig}): every socket event passes
   {!Server_slack_names.with_sender_team} before its
   path, and it asks [users.info] for the workspace. A linked person's
   message then reaches a turn instead of being turned away as a stranger. *)

open Alcotest
module Rig = Slack_sender_gate_rig
module Gw = Slack_gateway_state
module Guest = Slack_guest_gateway_cases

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
        Ok { Slack_rest_client.user_id; team_id = Some Rig.team; is_bot = Some false; profile_bot_id = None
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
      Ok { Slack_rest_client.user_id; team_id = Some Rig.host_team; is_bot = Some false; profile_bot_id = None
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
    Ok { Slack_rest_client.user_id; team_id = Some Rig.team; is_bot = Some false; profile_bot_id = None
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

let partial_bot_mention ?(user = Rig.robot) ?(channel = Rig.channel)
    ?(bot = "B0PARTNER") ?(extra = []) ?(ts = "1710000000.000431") envelope =
  let event = `Assoc
    ([ "type", `String "app_mention"; "channel", `String channel; "user", `String user
     ; "bot_id", `String bot; "ts", `String ts; "thread_ts", `String "1710000000.000430"
     ; "text", `String "<@UOWNBOT> please review" ] @ extra)
  in
  let payload = `Assoc
    [ "type", `String "event_callback"; "team_id", `String Rig.team; "event", event ]
  in
  let wire = `Assoc
    [ "type", `String "events_api"; "envelope_id", `String envelope; "payload", payload ]
  in
  match Gw.parse_envelope ~bot_user_id:(Some Rig.own_bot) wire with
  | Ok { envelope_id; event = Some event; _ } -> Gw.{ envelope_id; event }
  | Ok _ -> fail "expected a Slack envelope with an event"
  | Error detail -> fail detail
;;

let deliver_bot (rig : Rig.t) acks delivery =
  Slack_socket_client.For_testing.deliver
    ~admit:(fun ev -> Server_slack_names.with_sender_team ~clock:rig.clock
      ~keeper_name:Rig.keeper ~user_directory:rig.user_directory ev rig.with_bot)
    ~send_ack:(fun id -> acks := id :: !acks) delivery
  |> Rig.receipt_label
;;

let a_listed_bot_recovers_a_missing_workspace () =
  let calls = ref 0 and channels = ref 0 in
  let read_profile ~user_id:_ =
    incr calls;
    if !calls = 1 then Error (Slack_rest_client.Http_status { code = 429; body = "" })
    else Slack_rest_client.parse_users_info_response ~status:200
      ~body:{|{"ok":true,"user":{"id":"U0ROBOT","team_id":"T0TEAM1","is_bot":true,
        "profile":{"bot_id":"B0PARTNER","display_name":"Partner"}}}|}
  in
  let read_mention_channel ~channel_id =
    incr channels;
    Ok { Slack_rest_client.channel_id; channel_name = None; is_im = Some false; is_mpim = Some false }
  in
  Rig.with_rig ~read_profile ~read_mention_channel @@ fun rig ->
  Guest.mention_patch rig ~enabled:true ~selection:"writer:guest;slack_mention:C123:U0ROBOT";
  let acks = ref [] in
  let send id = deliver_bot rig acks (partial_bot_mention id) in
  check string "a rate limit leaves the event for Slack" "retryable" (send "first");
  check (list string) "no early ACK" [] !acks;
  check int "no channel read before identity" 0 !channels;
  check (pair int int) "nothing recorded or queued" (0, 0) (rig.kept ());
  check string "the same event can recover" "durable" (send "retry");
  rig.drain ();
  check (list string) "one guest turn" ["guest"] (Guest.judged_at_turn_start rig);
  let route = (List.hd !(rig.asked)).delivery.continuation_channel in
  (match route with
   | Slack { sender_team_id; thread_ts; user_id; _ } ->
     check (option string) "verified workspace saved" (Some Rig.team) sender_team_id;
     check string "same bot user" Rig.robot user_id;
     check (option string) "original thread" (Some "1710000000.000430") thread_ts
   | _ -> fail "expected a Slack reply route");
  let may post = post (Runtime_account_access.keeper_access_environment ())
      ~keeper:Rig.keeper ~app_workspace:(Some Rig.team) route in
  check bool "only the guest answer can be sent" true (may Masc.Slack_sender_access.may_post_guest_reply);
  check bool "no ordinary post" false (may Masc.Slack_sender_access.may_post_reply);
  check string "a duplicate reuses its receipt" "durable" (send "duplicate");
  check string "another bot turn in the thread stays blocked" "bot_thread_reserved"
    (deliver_bot rig acks (partial_bot_mention ~ts:"1710000000.000432" "next"));
  rig.drain ();
  check (list string) "no ACK on the first failure" ["next"; "duplicate"; "retry"] !acks;
  check (pair int int) "only the failed profile read was repeated" (2, 1) (!calls, !channels);
  check int "one saved original" 1 (fst (rig.kept ()));
  check int "one operation id" 1 (List.length (List.sort_uniq String.compare
    (List.map (fun (asked : Rig.asked) -> asked.operation_id) !(rig.asked))))
;;

let a_lookup_cannot_repair_a_conflicting_or_unlisted_bot () =
  Rig.with_rig @@ fun rig ->
  let acks = ref [] in
  let send event = deliver_bot rig acks event in
  let call = partial_bot_mention in
  check string "no patch" "bot_echo" (send (call "no-list"));
  Guest.mention_patch rig ~enabled:true ~selection:"writer:guest;slack_mention:C123:U0ROBOT,UOWNBOT";
  List.iter (fun event -> check string "ineligible" "bot_echo" (send event))
    [ call ~user:Rig.own_bot "self"; call ~user:"UOTHER" "not listed"
    ; call ~channel:Rig.other_channel "outside"; call ~bot:"not an id" "invalid"
    ; call ~extra:["channel_type", `String "mpim"] "group dm" ];
  List.iter (fun extra ->
    check string "conflicting evidence" "observational" (send (call ~extra "conflict")))
    [ ["bot_profile", `Assoc ["id", `String "BOTHER"]]
    ; ["bot_profile", `Assoc ["team_id", `Null]]
    ; ["user_team", `String Rig.team; "user_team", `String Rig.host_team]
    ; ["user", `String "UOTHER"] ];
  check (list string) "no untrusted lookup" [] !(rig.looked_up);
  check string "directory bot and message bot must agree" "bot_echo"
    (send (call ~bot:"BOTHER" "different"));
  check (list string) "one profile check" [Rig.robot] !(rig.looked_up);
  check (pair int int) "no thread reserved" (0, 0) (rig.kept ());
  check (list string) "no invitation notice" [] !(rig.ephemerals)
;;

let the_envelope_cannot_supply_a_bot_identity () =
  let read_profile ~user_id =
    let profile : Slack_rest_client.user_info_ok =
      { user_id; name = None; real_name = None; display_name = None
      ; team_id = Some Rig.team; is_bot = Some true; profile_bot_id = Some "B0PARTNER" }
    in
    match user_id with
    | "UFOREIGN" -> Ok { profile with team_id = Some Rig.host_team }
    | "UHUMAN" -> Ok { profile with is_bot = Some false }
    | "UMISSING" -> Ok { profile with profile_bot_id = None }
    | "UNOTEAM" -> Ok { profile with team_id = None }
    | "UWRONG" -> Ok { profile with user_id = Rig.robot }
    | "UDENIED" -> Slack_rest_client.parse_users_info_response ~status:200
        ~body:{|{"ok":false,"error":"missing_scope"}|}
    | _ -> fail "unexpected profile read"
  in
  Rig.with_rig ~read_profile @@ fun rig ->
  let users = ["UFOREIGN"; "UHUMAN"; "UMISSING"; "UNOTEAM"; "UWRONG"; "UDENIED"] in
  Guest.mention_patch rig ~enabled:true
    ~selection:("writer:guest;slack_mention:C123:" ^ String.concat "," users);
  let acks = ref [] in
  List.iter (fun user ->
    check string "not a verified local bot" "bot_echo"
      (deliver_bot rig acks (partial_bot_mention ~user user))) users;
  check (list string) "each was independently verified" users (List.rev !(rig.looked_up));
  check (list string) "permanent refusals do not ask Slack for retries" users (List.rev !acks);
  check (pair int int) "no original or wake" (0, 0) (rig.kept ())
;;

let a_bot_lookup_cannot_outlive_the_list () =
  let revoke = ref (fun () -> fail "no lookup expected") in
  Rig.with_rig ~on_lookup:(fun () -> !revoke ()) @@ fun rig ->
  let save enabled =
    Guest.mention_patch rig ~enabled ~selection:"writer:guest;slack_mention:C123:U0ROBOT"
  in
  save true;
  revoke := (fun () -> save false);
  check string "the changed list wins" "bot_echo"
    (deliver_bot rig (ref []) (partial_bot_mention "disabled"));
  check (list string) "revoked during the lookup" [Rig.robot] !(rig.looked_up);
  check (pair int int) "no receipt under the expired list" (0, 0) (rig.kept ())
;;

let cases =
  [ test_case "a linked writer whose message names no workspace reaches a turn" `Quick
      a_linked_writer_whose_message_names_no_workspace_reaches_a_turn
  ; test_case "a listed bot recovers missing team and channel on redelivery" `Quick
      a_listed_bot_recovers_a_missing_workspace
  ; test_case "no profile substitution for conflicting or unlisted bots" `Quick
      a_lookup_cannot_repair_a_conflicting_or_unlisted_bot
  ; test_case "a receiving workspace cannot identify a bot" `Quick
      the_envelope_cannot_supply_a_bot_identity
  ; test_case "disabling the list during a bot lookup stops admission" `Quick
      a_bot_lookup_cannot_outlive_the_list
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
