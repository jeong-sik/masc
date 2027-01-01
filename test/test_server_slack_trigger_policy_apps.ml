open Alcotest
open Masc
open Test_server_slack_trigger_policy_fixture

module State = Channel_gate_slack_state

let test_only_granted_directories_are_read_at_open () =
  with_luna_app @@ fun _env _sw base_dir ->
  let keeper_name = luna_app.keeper_name and team_id = luna_app.team_id in
  let identity : Slack_app.bot_identity =
    { bot_app_id = "A"; bot_user_id = "U"; team_id; bot_name = None; team_name = None }
  in
  let group_id = "SDEV" in
  let open_app granted_scopes =
    let channel_reads = ref [] and group_reads = ref 0 in
    let fetch_page ~types ~cursor:_ =
      let kind = match types with
        | Slack_rest_client.Public_channel -> "public"
        | Slack_rest_client.Private_channel -> "private"
      in
      channel_reads := kind :: !channel_reads;
      Ok { Slack_rest_client.channels = []; next_cursor = None }
    in
    let fetch_groups () =
      incr group_reads;
      Ok [ { Slack_rest_client.usergroup_id = group_id; handle = Some "dev"; group_name = None } ]
    in
    Eio.Switch.run (fun sw ->
      let directory =
        Server_slack_names.open_directories ~sw ~base_dir ~keeper_name ~checked:{ identity; granted_scopes }
          ~fetch_page ~fetch_groups
      in
      check bool "the app still has a local cache" true
        (Option.exists (fun current -> current == directory)
           (Keeper_slack_channel_names.for_app ~keeper_name ~team_id)));
    check bool "the cache closes with this app" true
      (Option.is_none (Keeper_slack_channel_names.for_app ~keeper_name ~team_id));
    List.rev !channel_reads, !group_reads
  in
  let reads = check (pair (list string) int) in
  reads "no header starts no background scans" ([], 0) (open_app None);
  reads "message history does not grant directory access" ([], 0)
    (open_app (Some [ "channels:history"; "groups:history"; "mpim:read" ]));
  reads "public names only" ([ "public" ], 0) (open_app (Some [ "channels:read" ]));
  reads "a private channel is independent of a user group" ([ "private" ], 0)
    (open_app (Some [ "groups:read" ]));
  reads "user group names can be read without any channels" ([], 1)
    (open_app (Some [ "usergroups:read" ]));
  reads "an empty grant on reopen cannot reuse the old grant" ([], 0) (open_app (Some []));
  check (option string) "skipping a list preserves an already learned group" (Some "dev")
    (Keeper_slack_usergroup_names.recall ~base_dir ~usergroup_id:group_id)
;;

let test_a_channel_name_belongs_to_the_receiving_workspace () =
  with_luna_app @@ fun env _sw base_dir ->
  let module Channels = Keeper_slack_channel_names in
  let channel_id = "C4SCOPED" in
  let other = { sol_app with team_id = "T4OTHER" } in
  let read writer app =
    Server_slack_original_messages.resolve_channel_name ~writer ~conversation:None ~clock:(Eio.Stdenv.clock env)
      ~base_dir ~app ~channel_id
  in
  let resolve = read Server_slack_keeper_queue_entry.Owner_message in
  let guest = read Server_slack_keeper_queue_entry.Guest_message in
  Keeper_connector_names.remember ~base_dir ~connector:State.channel
    ~scope:Keeper_connector_names.Channel ~id:channel_id ~name:"old-global" ();
  Keeper_connector_names.remember_slack_channels ~base_dir ~team_id:luna_app.team_id
    [ channel_id, "general" ];
  Keeper_connector_names.remember_slack_channels ~base_dir ~team_id:other.team_id
    [ channel_id, "design" ];
  let book = Channels.open_app ~keeper_name:luna_app.keeper_name ~team_id:luna_app.team_id in
  Fun.protect ~finally:(fun () -> Channels.close book) @@ fun () ->
  check (option string) "a guest does not query the workspace directory" None (guest luna_app);
  check (option string) "the current workspace" (Some "general") (resolve luna_app);
  check (option string) "the app already knows the conversation" (Some "general")
    (guest luna_app);
  check (option string) "a guest from the old workspace cannot see this app's names" None
    (guest { luna_app with team_id = other.team_id });
  check (option string) "the other workspace" (Some "design") (resolve other);
  check (option string) "a later arrival from the old workspace" (Some "design")
    (resolve { luna_app with team_id = other.team_id });
  check (option string) "only the receiving app learned its own label" (Some "general")
    (Channels.lookup book ~channel_id);
  Channels.remember book ~channel_id ~name:"new-name";
  check (option string) "the current app has a fresher name" (Some "new-name")
    (resolve luna_app)

let test_a_name_seen_once_is_remembered () =
  with_temp_base (fun () ->
      Eio_main.run @@ fun env ->
      Eio.Switch.run @@ fun sw ->
      remember_test_channels ~base_dir:(Env_config_core.base_path ());
      let ingress =
        Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) ()
      in
      let dispatch ~channel ~channel_user_id:_ ~channel_user_name:_
          ~channel_workspace_id:_ ~keeper_name ~idempotency_key
          ~metadata:_ ~content:_ =
        queued_receipt ~channel ~keeper_name ~idempotency_key
      in
      let submit ~sender_team_id ~user_name ~ts =
        Server_slack_event_intake.submit_event ~context_cache:(fresh_context_cache ()) ~app:luna_app ~deliver:(fun () -> ())
          ingress ~dispatch_for_delivery:(fun _ -> dispatch)
          ~clock:(Eio.Stdenv.clock env)
          ~base_dir:(Env_config_core.base_path ())
          (slack_message ?sender_team_id ~user_name ~ts ()) |> expect_ingress
      in
      (* The installation stays the same. Only the writer's workspace
         distinguishes these accounts on a shared channel. *)
      let writer = Some luna_app.team_id in
      let other = Some "T4OTHER" in
      submit ~sender_team_id:writer ~user_name:(Some "Vincent") ~ts:"1710000000.000001";
      submit ~sender_team_id:writer ~user_name:None ~ts:"1710000000.000002";
      submit ~sender_team_id:other ~user_name:None ~ts:"1710000000.000003";
      submit ~sender_team_id:other ~user_name:(Some "Ada") ~ts:"1710000000.000004";
      submit ~sender_team_id:None ~user_name:None ~ts:"1710000000.000005";
      submit ~sender_team_id:writer ~user_name:None ~ts:"1710000000.000006";
      submit ~sender_team_id:other ~user_name:None ~ts:"1710000000.000007";
      let names =
        Keeper_external_attention.load_events
          ~base_path:(Env_config_core.base_path ())
          ~keeper_name:"luna"
        |> List.filter_map (function
             | Keeper_external_attention.Recorded item -> Some item)
        |> List.map (fun item ->
             item.Keeper_external_attention.actor
               .Keeper_external_attention.display_name)
      in
      check (list (option string))
        "a missing name is recalled only for the same known writer team"
        [ Some "Vincent"; Some "Vincent"; None; Some "Ada"; None; Some "Vincent"; Some "Ada" ]
        names)
;;

let test_a_missing_author_name_is_not_replaced_by_the_id () =
  with_temp_base (fun () ->
      Eio_main.run @@ fun env ->
      Eio.Switch.run @@ fun sw ->
      remember_test_channels ~base_dir:(Env_config_core.base_path ());
      let ingress =
        Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) ()
      in
      let dispatch ~channel ~channel_user_id:_ ~channel_user_name:_
          ~channel_workspace_id:_ ~keeper_name ~idempotency_key
          ~metadata:_ ~content:_ =
        queued_receipt ~channel ~keeper_name ~idempotency_key
      in
      Server_slack_event_intake.submit_event ~context_cache:(fresh_context_cache ()) ~app:luna_app
        ~deliver:(fun () -> ())
        ingress
        ~dispatch_for_delivery:(fun _ -> dispatch)
        ~clock:(Eio.Stdenv.clock env)
        ~base_dir:(Env_config_core.base_path ())
        (slack_message ~user_name:None ~ts:"1710000000.999999" ()) |> expect_ingress;
      match
        Keeper_external_attention.load_events
          ~base_path:(Env_config_core.base_path ())
          ~keeper_name:"luna"
        |> List.filter_map (function
             | Keeper_external_attention.Recorded item -> Some item)
      with
      | [] -> fail "no attention recorded for the app's message"
      | item :: _ ->
        check (option string) "the id is not offered as a name" None
          item.Keeper_external_attention.actor
            .Keeper_external_attention.display_name;
        (* The id itself is still carried: an author nobody named is still a
           particular author. *)
        check (option string) "and the author is still identified" (Some "U123")
          item.Keeper_external_attention.actor
            .Keeper_external_attention.actor_id)
;;

module Gw = Slack_gateway_state

let reaction_delivery : Gw.delivery =
  { envelope_id = Some "reaction"
  ; event =
      Gw.Reaction_added
        { channel_id = "C123"; message_ts = "1710000000.000100"; user_id = "U123"; reaction = "+1"
        ; message_author_id = Some "UBOT"; conversation = None; event_ts = "1710000001.000100"
        ; team_id = Some "T123" } }

let message_delivery : Gw.delivery =
  { envelope_id = Some "message"; event = slack_message ~ts:"1710000002.000100" () }

let test_a_reaction_being_read_holds_up_no_message () =
  Eio_main.run @@ fun _env ->
  let acks = ref [] in
  let send_ack id = acks := id :: !acks in
  Eio.Switch.run (fun sw ->
    let slack_answered, answer = Eio.Promise.create () in
    let admit = function
      | Gw.Reaction_added _ ->
        Eio.Promise.await slack_answered;
        Ok Gw.Durable_accepted
      | Gw.Message_create _ | Gw.App_mention _ | Gw.Agent_session_stopped _
      | Gw.Feedback_given _ | Gw.Question_submitted _ | Gw.Tool_approval_action _ | Gw.App_home_opened _
      | Gw.App_context_changed _ | Gw.Agent_session_title_changed _
      | Gw.Ignored_event _ -> Ok Gw.Durable_accepted
    in
    let hand_over =
      Slack_socket_client.For_testing.hand_over ~sw ~slots:(Eio.Semaphore.make 1)
        ~admit ~send_ack ~refused:fail
    in
    hand_over reaction_delivery;
    check (list string) "no ACK before the reaction is taken" [] !acks;
    hand_over message_delivery;
    check (list string) "the message behind it is taken" [ "message" ] !acks;
    Eio.Promise.resolve answer ());
  check (list string) "then the reaction" [ "reaction"; "message" ] !acks

let stop_delivery : Gw.delivery =
  { envelope_id = Some "stop"
  ; event = Gw.Agent_session_stopped
      { user_id = "U123"; channel_id = "C123"; thread_ts = "1710000000.000100"
      ; event_ts = "1710000001.000100"; team_id = Some "T123" } }

let test_a_stop_waits_for_identity_without_blocking_messages () =
  Eio_main.run @@ fun _ ->
  let slots = Eio.Semaphore.make 1 and acks = ref [] in
  Eio.Switch.run (fun sw ->
    let waiting, answer = Eio.Promise.create () in
    let admit = function
      | Gw.Agent_session_stopped _ -> Eio.Promise.await waiting; Ok Gw.Durable_accepted
      | _ -> Ok Gw.Durable_accepted
    in
    let hand_over =
      Slack_socket_client.For_testing.hand_over ~sw ~slots ~admit
        ~send_ack:(fun id -> acks := id :: !acks) ~refused:fail
    in
    let dispatched = Eio.Fiber.fork_promise ~sw (fun () -> hand_over stop_delivery) in
    check bool "the socket can read the next event" true (Eio.Promise.is_resolved dispatched);
    hand_over message_delivery;
    check (list string) "no premature stop ACK" [ "message" ] !acks;
    let pending = Eio.Fiber.fork_promise ~sw (fun () -> hand_over reaction_delivery) in
    check bool "the next read waits for capacity" false (Eio.Promise.is_resolved pending);
    Eio.Promise.resolve answer ());
  check (list string) "the switch waited for both reads" [ "reaction"; "stop"; "message" ] !acks;
  check int "the slot was released" 1 (Eio.Semaphore.get_value slots)

let test_socket_shutdown_cancels_a_pending_stop () =
  Eio_main.run @@ fun _ ->
  let slots = Eio.Semaphore.make 1 and entered = ref false and reports = ref [] in
  let report value = reports := value :: !reports in
  (try Eio.Switch.run (fun sw ->
     Eio.Fiber.fork ~sw (fun () ->
       Slack_socket_client.For_testing.hand_over ~sw ~slots
         ~admit:(fun _ -> entered := true; Eio.Fiber.await_cancel ())
         ~send_ack:report ~refused:report stop_delivery);
     Eio.Switch.fail sw Exit)
   with Exit -> ());
  check bool "the stop was being read" true !entered;
  check int "shutdown released its slot" 1 (Eio.Semaphore.get_value slots);
  check (list string) "shutdown sent no ACK or refusal" [] !reports

(* The fiber runs on the gateway's switch, which a raise would fail. *)
let test_a_reactions_failed_ack_leaves_the_gateway_running () =
  Eio_main.run @@ fun _env ->
  let refused = ref 0 and acks = ref [] in
  let slots = Eio.Semaphore.make 1 in
  Eio.Switch.run (fun sw ->
    let hand_over send_ack =
      Slack_socket_client.For_testing.hand_over ~sw ~slots
        ~admit:(fun _ -> Ok Gw.Durable_accepted)
        ~send_ack
        ~refused:(fun _ -> incr refused)
    in
    hand_over (fun _ -> raise Exit) reaction_delivery;
    hand_over (fun id -> acks := id :: !acks) message_delivery);
  check int "the failed ACK released its slot" 1 (Eio.Semaphore.get_value slots);
  check int "the failure is told" 1 !refused;
  check (list string) "the next event is taken" [ "message" ] !acks

(* RFC a-keeper-has-its-own-slack-app §3.3: a boot-time blip no longer leaves
   an app without its bot identity until restart. The call is tried
   again with the reconnect backoff while the failure may pass, and a
   rejected token stops at once. *)
let test_checked_slack_app_has_one_first_url () =
  let module Open = Server_slack_open_call in
  let module Check = Server_slack_app_token_check in
  let calls = ref [] in
  let record label = calls := label :: !calls in
  let observe _ = record "scopes" in
  let auth : Slack_rest_client.auth_test_ok =
    { user_id = "U"; team_id = Some "T"; bot_id = Some "B"
    ; team_name = Some "Workspace"; granted_scopes = Some [ "users:read" ] }
  in
  let bots_info ~bot_id =
    record "bots.info";
    check string "bot from auth.test" "B" bot_id;
    Ok { Slack_rest_client.app_id = "A" }
  in
  let profile : Slack_rest_client.user_info_ok =
    { user_id = "U"; name = Some "keeper_bot"; real_name = Some "Shown Name"; display_name = None
    ; team_id = Some "T"; is_bot = Some true; profile_bot_id = None }
  in
  let identify ?(profile = Ok profile) auth =
    Open.identify ~on_scopes:observe ~auth_test:(fun () -> record "auth.test"; Ok auth) ~bots_info
      ~users_info:(fun ~user_id ->
        record "users.info";
        check string "the bot user from auth.test" "U" user_id;
        profile)
  in
  let tokens = { Server_slack_keeper_apps.app_token = "app"; bot_token = "bot" } in
  let check_with ask_app =
    let api : Check.slack =
      { ask_bot = (fun ~bot_token:_ -> identify auth); ask_app }
    in
    Check.check api ~keeper_name:"here" tokens
  in
  let save () = check_with (fun ~app_token:_ -> record "open"; Ok "first") in
  let reset () = Slack_apps.set_keeper_apps ~folder_problems:[] [] in
  reset ();
  Fun.protect ~finally:reset (fun () ->
    check bool "no app ID without bot" true (Result.is_error (identify { auth with bot_id = None }));
    check (list string) "stop at missing bot" [ "auth.test"; "scopes" ] (List.rev !calls);
    calls := [];
    check bool "empty team cannot reserve an app" true
      (Result.is_error (identify { auth with team_id = Some " " }));
    calls := [];
    let name profile = (Result.get_ok (identify ~profile auth)).Open.identity.bot_name in
    check (option string) "the name Slack shows, not the handle" (Some "Shown Name") (name (Ok profile));
    check (option string) "another account's name is not the bot's" None
      (name (Ok { profile with user_id = "U2" }));
    check (option string) "a bot whose name was not read still opens" None
      (name (Error Slack_rest_client.Delivery_withdrawn));
    calls := [];
    let checked = Result.get_ok (save ()) in
    let next () =
      Slack_socket_client.For_testing.next_url (Some checked.opening)
        ~fetch:(fun () -> record "reconnect"; Ok "later") |> Result.get_ok
    in
    check string "use the opening once" "first" (next ());
    check string "reconnect needs a fresh URL" "later" (next ());
    check (list string) "each request once"
      [ "auth.test"; "scopes"; "bots.info"; "users.info"; "open"; "reconnect" ] (List.rev !calls);
    let bot = checked.bot.identity in
    let publish () =
      Slack_apps.upsert_keeper_app ~keeper_name:"other" (Bot_checked { bot_token = "different"; bot })
    in
    let expect_conflict = function
      | Error (Check.Already_assigned "other") -> ()
      | Ok _ | Error (Already_assigned _ | Token _ | Identification_pending) ->
        fail "a second assignment was accepted"
    in
    expect_conflict (check_with (fun ~app_token:_ -> publish (); Ok "late"));
    calls := [];
    expect_conflict (save ());
    check (list string) "no socket request with a known duplicate"
      [ "auth.test"; "scopes"; "bots.info"; "users.info" ] (List.rev !calls);
    check bool "preparation cannot authorize traffic" false
      (Slack_apps.connected_for_keeper ~keeper_name:"other");
    check (option string) "a Keeper can rotate its own token" None
      (Slack_apps.app_claimant ~except_keeper:"other" ~app_id:"A");
    let changed = { bot with Slack_app.bot_user_id = "different" } in
    check bool "hello cannot replace the verified identity" true
      (Result.is_error (Slack_apps.claim_keeper_hello ~keeper_name:"other" ~bot:changed ~app_id:(Some "A")));
    publish ();
    check bool "matching hello" true
      (Result.is_ok (Slack_apps.claim_keeper_hello ~keeper_name:"other" ~bot ~app_id:(Some "A")));
    expect_conflict (save ());
    Slack_apps.remove_keeper_app ~keeper_name:"other";
    check bool "app released" true (Result.is_ok (save ())))

let test_a_failed_handshake_releases_only_the_provisional_app_id () =
  let module Check = Server_slack_app_token_check in
  let keeper_name = "file" and bot_token = "file-token" in
  let bot : Slack_app.bot_identity =
    { bot_app_id = "A"; bot_user_id = "U"; team_id = "T"; bot_name = None; team_name = None }
  in
  let api : Check.slack =
    { ask_bot = (fun ~bot_token:_ -> Ok { identity = bot; granted_scopes = None })
    ; ask_app = (fun ~app_token:_ -> Ok "new-opening") }
  in
  let save () =
    Check.check api ~keeper_name:"other" { bot_token = "new-bot"; app_token = "new-app" }
  in
  let expect_reserved () =
    check bool "another Keeper cannot save this app" true
      (save () = Error (Check.Already_assigned keeper_name))
  in
  let verify () =
    Slack_apps.set_keeper_apps ~folder_problems:[] [ keeper_name, Starting { bot_token } ];
    Slack_apps.verify_file_bot ~keeper_name ~bot_token
      ~identify:(fun ~bot_token:_ ~on_scopes:_ -> Ok bot)
    |> Option.get |> Result.get_ok |> ignore
  in
  Fun.protect ~finally:(fun () -> Slack_apps.set_keeper_apps ~folder_problems:[] []) @@ fun () ->
  List.iter (fun (app_id, expected) ->
    verify ();
    expect_reserved ();
    check bool "the unconfirmed socket is closed" true
      (Slack_apps.claim_keeper_hello ~keeper_name ~bot ~app_id = Error expected);
    check bool "no traffic through the refused pair" true
      (Option.is_none (Slack_apps.open_keeper_bot ~keeper_name));
    check (option string) "the literal token still belongs to the file"
      (Some keeper_name) (Slack_apps.duplicate_bot_token_owner ~bot_token ());
    check bool "another pair can now save the bot's app" true (Result.is_ok (save ())))
    [ Some "B", Slack_app.App_id_mismatch; None, Slack_app.Hello_without_app_id ];
  verify ();
  Slack_apps.claim_keeper_hello ~keeper_name ~bot ~app_id:(Some "A") |> Result.get_ok;
  check bool "a failed reconnect closes an established socket" true
    (Slack_apps.claim_keeper_hello ~keeper_name ~bot ~app_id:(Some "B")
     = Error Slack_app.App_id_mismatch);
  expect_reserved ()

let test_file_bot_reserves_app_before_hello_and_after_failure () =
  let module Check = Server_slack_app_token_check in
  let bot : Slack_app.bot_identity =
    { bot_app_id = "A"; bot_user_id = "U"; team_id = "T"; bot_name = None; team_name = None }
  in
  let scopes = Some [ "users:read" ] in
  let api : Check.slack =
    { ask_bot = (fun ~bot_token:_ -> Ok { identity = bot; granted_scopes = scopes })
    ; ask_app = (fun ~app_token:_ -> fail "opened a second socket for a registered app") }
  in
  let keeper_name = "file" in
  let bot_token = "file-token" in
  let attempt_save () =
    let tokens = { Server_slack_keeper_apps.app_token = "new-app"; bot_token = "new-bot" } in
    match Check.check api ~keeper_name:"live" tokens with
    | Error (Check.Already_assigned "file") ->
      check bool "the live app stays connected" true (Slack_apps.connected_for_keeper ~keeper_name:"live")
    | Ok _ | Error (Already_assigned _ | Token _ | Identification_pending) ->
      fail "the file's registration was lost"
  in
  Slack_apps.set_keeper_apps ~folder_problems:[]
    [ keeper_name, Starting { bot_token }; "live", Starting { bot_token = "live-token" } ];
  Fun.protect ~finally:(fun () -> Slack_apps.set_keeper_apps ~folder_problems:[] []) @@ fun () ->
  Slack_apps.claim_keeper_hello ~keeper_name:"live" ~bot:{ bot with bot_app_id = "B" } ~app_id:(Some "B")
  |> Result.get_ok;
  let _, opening_scopes =
    Slack_apps.verify_file_bot ~keeper_name ~bot_token
      ~identify:(fun ~bot_token:_ ~on_scopes -> on_scopes scopes; Ok bot)
    |> Option.get |> Result.get_ok
  in
  check (option (list string)) "file startup has this token's grants" scopes opening_scopes;
  Slack_apps.set_connection ~keeper_name Gw.Awaiting_hello;
  check bool "waiting for hello cannot authorize traffic" false (Slack_apps.connected_for_keeper ~keeper_name);
  let snapshot = (Slack_apps.snapshot ()).keepers |> List.find (fun row -> row.Slack_apps.keeper_name = keeper_name) in
  check (option (list string)) "checking the bot preserves scopes" scopes snapshot.granted_scopes;
  attempt_save ();
  Slack_apps.set_connection ~keeper_name (Gw.Failed (Slack_app.Rejected Slack_app.Call_withdrawn));
  attempt_save ();
  Slack_apps.upsert_keeper_app ~keeper_name (Bot_checked { bot_token; bot });
  Slack_apps.claim_keeper_hello ~keeper_name ~bot ~app_id:(Some "A") |> Result.get_ok;
  Slack_apps.set_connection ~keeper_name (Gw.Failed Slack_app.Gateway_unavailable);
  attempt_save ();
  Slack_apps.remove_keeper_app ~keeper_name;
  check (option string) "removal releases the app" None
    (Slack_apps.app_claimant ~except_keeper:"live" ~app_id:"A")

let test_reservations_cover_identification_and_legacy_rotations () =
  let module Check = Server_slack_app_token_check in
  let bot id : Slack_app.bot_identity =
    { bot_app_id = id; bot_user_id = "U"; team_id = "T"; bot_name = None; team_name = None }
  in
  let starts =
    [ "known", Slack_apps.Starting { bot_token = "old" }
    ; "legacy", Slack_apps.Starting { bot_token = "legacy" }
    ; "slow", Slack_apps.Starting { bot_token = "slow" } ]
  in
  let load () =
    Slack_apps.set_keeper_apps ~reservations:[ "known", "A" ] ~folder_problems:[] starts
  in
  let calls = ref 0 in
  let save ?(other_reservations = []) keeper_name bot_token id =
    let slack : Check.slack =
      { ask_bot = (fun ~bot_token:_ -> Ok { identity = bot id; granted_scopes = None })
      ; ask_app = (fun ~app_token:_ -> incr calls; Ok "url") }
    in
    Check.check ~other_reservations slack ~keeper_name { app_token = "app"; bot_token }
  in
  let identify keeper_name bot_token id =
    Slack_apps.verify_file_bot ~keeper_name ~bot_token
      ~identify:(fun ~bot_token:_ ~on_scopes:_ -> Ok (bot id))
  in
  load ();
  Fun.protect ~finally:(fun () -> Slack_apps.set_keeper_apps ~folder_problems:[] []) @@ fun () ->
  check bool "previous save blocks a different pair before auth.test" true
    (save "new" "new-token" "A" = Error (Check.Already_assigned "known"));
  check bool "orphan reserves an ID without a live slot" true
    (save ~other_reservations:[ "orphan", "D" ] "new" "new-token" "D"
     = Error (Check.Already_assigned "orphan"));
  check bool "legacy file prevents new assignment before identity" true
    (save "new" "new-token" "B" = Error Check.Identification_pending);
  check int "no socket request for a duplicate or unknown assignment" 0 !calls;
  check bool "an unrelated slow file permits known rotation" true
    (Result.is_ok (save "known" "new-token" "A"));
  check bool "an unchanged legacy bot can replace its socket token" true
    (Result.is_ok (save "legacy" "legacy" "B"));
  check bool "legacy token cannot stand in for another app" true
    (save "legacy" "other" "B" = Error Check.Identification_pending);
  check bool "mismatched file is not launched" true (Option.is_none (identify "known" "old" "C"));
  check bool "mismatch closes the app" true
    (Slack_apps.closed_by_other ~keeper_name:"known" = Some Slack_app.App_id_mismatch);
  check bool "mismatch retains the original reservation" true
    (save "new" "new-token" "A" = Error (Check.Already_assigned "known"));
  check bool "verified legacy file" true (Option.is_some (identify "legacy" "legacy" "B"));
  check bool "legacy file now blocks the exact ID" true
    (save "new" "new-token" "B" = Error (Check.Already_assigned "legacy"));
  Slack_apps.set_connection ~keeper_name:"slow" (Gw.Failed Slack_app.Gateway_unavailable);
  check bool "a terminal unidentified file no longer blocks a new app" true
    (Result.is_ok (save "new" "new-token" "C"));
  load ();
  check bool "saved identity alone cannot send" true
    (Option.is_none (Slack_apps.open_keeper_bot ~keeper_name:"known"));
  check bool "matching ID can proceed" true (Option.is_some (identify "known" "old" "A"));
  check bool "wrong hello rejects the identified saved ID" true
    (Slack_apps.claim_keeper_hello ~keeper_name:"known" ~bot:(bot "A") ~app_id:(Some "C")
     = Error Slack_app.App_id_mismatch);
  check bool "wrong socket does not release a saved app ID" true
    (save "new" "new-token" "A" = Error (Check.Already_assigned "known"));
  load ();
  check bool "saved ID can reconnect with corrected tokens" true
    (Option.is_some (identify "known" "old" "A"));
  check bool "matching ID and hello open the socket" true
    (Result.is_ok (Slack_apps.claim_keeper_hello ~keeper_name:"known" ~bot:(bot "A") ~app_id:(Some "A")))

let test_an_opening_call_retries_only_what_may_pass () =
  let waits : Slack_gateway_state.reconnect_waits =
    { first_wait_sec = 1.0; max_wait_sec = 30.0 }
  in
  let sleeps = ref [] in
  let sleep seconds = sleeps := seconds :: !sleeps in
  let answers answers =
    let left = ref answers in
    fun () ->
      match !left with
      | answer :: rest -> left := rest; answer
      | [] -> fail "called after it settled"
  in
  (match
     Server_slack_open_call.until_settled ~what:"auth.test" ~waits ~sleep
       ~call:(answers
                [ Error
                    (Slack_rest_client.Network
                       (Masc_http_client.Request_failed
                          (Masc_http_client.Pool.Exchange_failed "reset")))
                ; Error (Slack_rest_client.refusal_of_code "ratelimited")
                ; Ok "U0BOT" ])
   with
   | Ok id -> check string "the third answer" "U0BOT" id
   | Error _ -> fail "two passing failures then success settles on success");
  check (list (float 0.)) "backoff 1 s then 2 s" [ 1.0; 2.0 ] (List.rev !sleeps);
  sleeps := [];
  (match
     Server_slack_open_call.until_settled ~what:"auth.test" ~waits ~sleep
       ~call:(answers [ Error (Slack_rest_client.refusal_of_code "invalid_auth") ])
   with
   | Error (Slack_app.Slack_api (Slack_app.Auth_rejected "invalid_auth")) -> ()
   | Ok _ | Error _ -> fail "a rejected token settles as rejected");
  check (list (float 0.)) "no wait before giving up" [] !sleeps

(* RFC a-keeper-has-its-own-slack-app §3.4, §3.8: a Keeper's own app gives
   every event it receives to that Keeper, whatever the channel, and its DM
   carries the DM field so the reply stream opens in the DM. *)
let test_a_keeper_app_event_reaches_its_keeper_from_any_channel () =
  with_temp_base @@ fun () ->
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let base = Env_config_core.base_path () in
  (* A local label stays with its DM, without changing the reply address. *)
  Keeper_connector_names.remember_slack_channels ~base_dir:base ~team_id:"TAPP"
    [ "C900", "engineering"; "D900", "direct-inbox" ];
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let reached = ref [] in
  let candidates = ref [] in
  let dispatch_for_delivery (delivery : Gate_keeper_backend.connector_delivery) ~channel
      ~channel_user_id:_ ~channel_user_name:_ ~channel_workspace_id:_ ~keeper_name ~idempotency_key
      ~metadata:_ ~content:_ =
    let dm =
      match delivery.continuation_channel with
      | Keeper_continuation_channel.Slack { direct_messages_team_id; _ } -> direct_messages_team_id
      | _ -> fail "a Slack event got another connector's continuation"
    in
    let name =
      match delivery.surface with
      | Surface_ref.Slack { channel_name; _ } -> channel_name
      | Surface_ref.Dashboard _ | Surface_ref.Discord _ | Surface_ref.Webhook _
      | Surface_ref.Agent | Surface_ref.Broadcast | Surface_ref.Gate _ ->
        fail "expected a Slack delivery"
    in
    reached := (keeper_name, dm, name) :: !reached;
    candidates := delivery.fork_candidate :: !candidates;
    queued_receipt ~channel ~keeper_name ~idempotency_key
  in
  let app : Server_slack_gateway_app.gateway_app = { Server_slack_gateway_app.keeper_name = "luna"; team_id = "TAPP"; bot_token = "xoxb-test" } in
  let submit ~channel_id ~conversation ~ts =
    Server_slack_event_intake.submit_event ~context_cache:(fresh_context_cache ()) ~app ~bot_user_id:"BAPP" ~deliver:(fun () -> ()) ingress
      ~dispatch_for_delivery ~clock:(Eio.Stdenv.clock env) ~base_dir:base
      (Slack_gateway_state.Message_create
         { channel_id; thread_ts = None; user_id = "U123"; user_name = Some "operator"
         ; text = "wake the keeper"; blocks = Slack_block_text.none; ts; parent_user_id = None; mentioned_user_ids = []
         ; mentions_bot = true; bot_id = None; files = []; conversation = Some conversation
         ; team_id = Some "TAPP"; sender_team_id = None; context_entities = [] })
    |> expect_ingress
  in
  submit ~channel_id:"C900" ~conversation:Slack_gateway_state.Public_channel ~ts:"1710000900.000001";
  submit ~channel_id:"D900" ~conversation:Slack_gateway_state.Direct_message ~ts:"1710000900.000002";
  submit ~channel_id:"D900" ~conversation:Slack_gateway_state.App_home_messages ~ts:"1710000900.000003";
  check (list (triple string (option string) (option string)))
    "both direct surfaces retain the workspace and the local label"
    [ "luna", None, Some "engineering"
    ; "luna", Some "TAPP", Some "direct-inbox"
    ; "luna", Some "TAPP", Some "direct-inbox" ]
    (List.rev !reached);
  (match List.rev !candidates with
   | [ Some _; None; None ] -> ()
   | _ -> fail "only the public channel should supply a fork candidate")

(* A fork answers in a channel thread. A group DM, the app's Home tab and a
   message whose channel_type is absent stay ordinary turns; an app_mention,
   which Slack never sends for a DM, is a channel. *)
let test_only_a_channel_message_is_a_slack_fork_candidate () =
  with_temp_base @@ fun () ->
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let base = Env_config_core.base_path () in
  let channels = [ "C910"; "G911"; "G912"; "D913"; "D914"; "C915"; "C916" ] in
  Keeper_connector_names.remember_slack_channels ~base_dir:base ~team_id:"TAPP"
    (List.map (fun id -> id, id) channels);
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let candidates = ref [] in
  let dispatch_for_delivery (delivery : Gate_keeper_backend.connector_delivery) ~channel
      ~channel_user_id:_ ~channel_user_name:_ ~channel_workspace_id:_ ~keeper_name ~idempotency_key
      ~metadata:_ ~content:_ =
    let channel_id =
      match delivery.surface with
      | Surface_ref.Slack { channel_id; _ } -> channel_id
      | Surface_ref.Dashboard _ | Surface_ref.Discord _ | Surface_ref.Webhook _
      | Surface_ref.Agent | Surface_ref.Broadcast | Surface_ref.Gate _ ->
        fail "a Slack event got another connector's surface"
    in
    candidates := (channel_id, Option.is_some delivery.fork_candidate) :: !candidates;
    queued_receipt ~channel ~keeper_name ~idempotency_key
  in
  let app : Server_slack_gateway_app.gateway_app = { Server_slack_gateway_app.keeper_name = "luna"; team_id = "TAPP"; bot_token = "xoxb-test" } in
  let submit event =
    Server_slack_event_intake.submit_event ~context_cache:(fresh_context_cache ()) ~app ~bot_user_id:"BAPP" ~deliver:(fun () -> ()) ingress
      ~dispatch_for_delivery ~clock:(Eio.Stdenv.clock env) ~base_dir:base event
    |> expect_ingress
  in
  let message ~channel_id ~conversation ~ts =
    Slack_gateway_state.Message_create
      { channel_id; thread_ts = None; user_id = "U123"; user_name = Some "operator"
      ; text = "wake the keeper"; blocks = Slack_block_text.none; ts; parent_user_id = None; mentioned_user_ids = []
      ; mentions_bot = true; bot_id = None; files = []; conversation
      ; team_id = Some "TAPP"; sender_team_id = None; context_entities = [] }
  in
  submit (message ~channel_id:"C910" ~conversation:(Some Slack_gateway_state.Public_channel)
            ~ts:"1710000910.000001");
  submit (message ~channel_id:"G911" ~conversation:(Some Slack_gateway_state.Private_channel)
            ~ts:"1710000911.000001");
  submit (message ~channel_id:"G912" ~conversation:(Some Slack_gateway_state.Group_direct_message)
            ~ts:"1710000912.000001");
  submit (message ~channel_id:"D913" ~conversation:(Some Slack_gateway_state.App_home_messages)
            ~ts:"1710000913.000001");
  submit (message ~channel_id:"D914" ~conversation:(Some Slack_gateway_state.Direct_message)
            ~ts:"1710000914.000001");
  submit (message ~channel_id:"C915" ~conversation:None ~ts:"1710000915.000001");
  submit
    (Slack_gateway_state.App_mention
       { conversation = None; channel_id = "C916"; thread_ts = None; user_id = "U123"; user_name = None
       ; text = "<@BAPP> wake"
       ; blocks = Slack_block_text.none
       ; ts = "1710000916.000001"; bot_id = None; files = []; team_id = Some "TAPP"; sender_team_id = None });
  check (list (pair string bool)) "a fork candidate only from a channel or an app mention"
    [ ("C910", true); ("G911", true); ("G912", false); ("D913", false); ("D914", false)
    ; ("C915", false); ("C916", true) ]
    (List.rev !candidates)

let test_stdio_discovery_settles_without_a_socket () =
  with_temp_dir @@ fun base_path ->
  Masc_test_deps.with_workspace base_path @@ fun () ->
  let previous = Env_config_slack.connector_state () in
  let keeper_name = "resuming" in
  Fun.protect
    ~finally:(fun () ->
      Slack_apps.set_keeper_apps ~folder_problems:[] [];
      Slack_apps.set_connection ~keeper_name Gw.Disconnected;
      Env_config_slack.configure_connector previous)
  @@ fun () ->
  Env_config_slack.configure_connector Env_config_slack.Enabled;
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let state = Mcp_server.For_testing.create_state ~base_path in
  let config = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  Fs_compat.mkdir_p config;
  write_file (Filename.concat config (keeper_name ^ ".toml"))
    "[keeper]\nname = \"resuming\"\ninstructions = \"test keeper\"\nactivation_mode = \"manual\"\n";
  let path = Slack_apps.app_file ~base_path ~keeper_name in
  Fs_compat.mkdir_p (Filename.dirname path);
  write_file path "app_token = \"test-app\"\nbot_token = \"test-bot\"\n";
  Slack_apps.begin_keeper_app_load ();
  Server_slack_in_process_gateway.prepare_without_gateway ~state;
  Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 5. @@ fun () ->
  check bool "stdio cannot verify an app, so the Keeper writes nothing" true
    (Slack_apps.await_delivery_token ~clock:(Eio.Stdenv.clock env) ~keeper_name =
     Error (Slack_app.App_unreachable (Slack_app.App_closed Slack_app.Gateway_unavailable)));
  check bool "a Keeper without an app file settles at once" true
    (Slack_apps.await_delivery_token ~clock:(Eio.Stdenv.clock env) ~keeper_name:"nobody" =
     Error (Slack_app.App_unreachable Slack_app.No_app_file))

(* A queued Slack reply may resume before the gateway has even read the
   app files. It waits until the Keeper's own app opens, closes, or turns
   out to be missing; a failed delivery does not win this race. *)
let test_resumed_slack_reply_waits_for_its_app () =
  let keeper_name = "resuming" in
  let bot = { Slack_app.bot_user_id = "UTEST"; team_id = "T1"; bot_app_id = "ATEST"; bot_name = None; team_name = None } in
  let previous = Env_config_slack.connector_state () in
  Fun.protect
    ~finally:(fun () ->
      Slack_apps.set_keeper_apps ~folder_problems:[] [];
      Slack_apps.set_startup_error None;
      Slack_apps.set_connection ~keeper_name Slack_gateway_state.Disconnected;
      Env_config_slack.configure_connector previous)
  @@ fun () ->
  Env_config_slack.configure_connector Env_config_slack.Enabled;
  Eio_main.run @@ fun env ->
  Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 5. @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  let resume () =
    Eio.Fiber.fork_promise ~sw (fun () -> Slack_apps.await_delivery_token ~clock:(Eio.Stdenv.clock env) ~keeper_name)
  in
  let check_pending reason result =
    Eio.Fiber.yield ();
    check bool reason false (Eio.Promise.is_resolved result)
  in
  let start () =
    Slack_apps.set_keeper_apps ~folder_problems:[]
      [ keeper_name, Slack_apps.Starting { bot_token = "own-test" } ]
  in
  let no_app_file = Error (Slack_app.App_unreachable Slack_app.No_app_file) in
  Slack_apps.begin_keeper_app_load ();
  check bool "discovery is pending while loading" true (Slack_apps.discovery_pending ());
  let first = resume () in
  check_pending "the app inventory is unknown, so the reply waits" first;
  start ();
  check bool "discovery settles after set_keeper_apps" false (Slack_apps.discovery_pending ());
  check_pending "a verifying app has no terminal reply yet" first;
  Slack_apps.set_connection ~keeper_name Slack_gateway_state.Awaiting_hello;
  check_pending "a socket alone does not open the app" first;
  (match Slack_apps.claim_keeper_hello ~keeper_name ~bot ~app_id:(Some bot.bot_app_id) with
   | Ok () -> ()
   | Error _ -> fail "test app did not open");
  check bool "the waiting reply uses this Keeper's app" true
    (Eio.Promise.await_exn first = Ok "own-test");
  start ();
  let stopped = resume () in
  check_pending "a later run waits too" stopped;
  Slack_apps.set_connection ~keeper_name (Slack_gateway_state.Failed Slack_app.Gateway_unavailable);
  check bool "an exited gateway releases its waiter" true
    (Eio.Promise.await_exn stopped =
     Error (Slack_app.App_unreachable (Slack_app.App_closed Slack_app.Gateway_unavailable)));
  Slack_apps.begin_keeper_app_load ();
  let failed = resume () in
  Slack_apps.set_startup_error (Some "test startup error");
  check bool "startup error settles discovery_pending" false (Slack_apps.discovery_pending ());
  check bool "startup failure is terminal" true
    (Eio.Promise.await_exn failed = Error (Slack_app.Slack_config_invalid "Slack gateway startup failed"));
  Slack_apps.begin_keeper_app_load ();
  let unread = resume () in
  Slack_apps.set_keeper_apps ~folder_problems:[ Slack_apps.Folder_unread "test read failed" ] [];
  check bool "an unread app folder leaves the Keeper with no app file" true
    (Eio.Promise.await_exn unread = no_app_file);
  Slack_apps.begin_keeper_app_load ();
  let cancelled = Eio.Fiber.first
    (fun () -> ignore (Slack_apps.await_delivery_token ~clock:(Eio.Stdenv.clock env) ~keeper_name); false)
    (fun () -> Eio.Fiber.yield (); true)
  in
  check bool "the wait can be cancelled without a connection event" true cancelled;
  Slack_apps.begin_keeper_app_load ();
  let waiting = resume () in
  Slack_apps.set_keeper_apps ~folder_problems:[] [];
  check bool "a completed inventory without the Keeper settles as no app file" true
    (Eio.Promise.await_exn waiting = no_app_file)

(* RFC a-keeper-has-its-own-slack-app §3.8: one function picks the bot token
   a Keeper writes with: its own app's token, once [hello] opened the app.
   A Keeper whose app did not start, or that has no app file, writes
   nothing. *)
let test_a_keeper_writes_with_its_own_apps_token () =
  Slack_apps.set_keeper_apps ~folder_problems:[]
    [ ("terra", Slack_apps.Starting { bot_token = "xoxb-terra" })
    ; ("luna", Slack_apps.Not_starting (Slack_app.Missing_token Slack_app.Bot_token))
    ];
  Fun.protect
    ~finally:(fun () ->
      Slack_apps.set_keeper_apps ~folder_problems:[] [];
      Slack_apps.set_connection ~keeper_name:"terra" Slack_gateway_state.Disconnected)
  @@ fun () ->
  let token keeper_name =
    match Slack_apps.bot_token_for ~keeper_name with
    | Ok token -> token
    | Error error -> "error: " ^ Slack_app.token_error_to_string error
  in
  check string "a verifying app writes nothing" "error: the Keeper's Slack app is not verified yet"
    (token "terra");
  let bot = { Slack_app.bot_user_id = "UTOKEN"; team_id = "T1"; bot_app_id = "A-TOKEN-TEST"; bot_name = None; team_name = None } in
  (match Slack_apps.claim_keeper_hello ~keeper_name:"terra" ~bot ~app_id:(Some "A-TOKEN-TEST") with
   | Ok () -> ()
   | Error _ -> fail "the app did not open");
  check string "an open app writes with its own token" "xoxb-terra" (token "terra");
  check string "a Keeper whose app did not start writes nothing"
    "error: the Keeper's Slack app did not start: the app file has no bot_token" (token "luna");
  check string "nor does a Keeper with no app file"
    "error: the Keeper has no Slack app of its own" (token "nobody");
  Slack_apps.set_connection ~keeper_name:"terra"
    (Slack_gateway_state.Failed (Slack_app.Rejected (Slack_app.Network "down")));
  check string "a closed app writes nothing"
    "error: the Keeper's Slack app is closed: refused: network: down" (token "terra")

(* RFC a-keeper-has-its-own-slack-app §3.1: an app file holds both tokens
   as non-empty TOML strings. *)
let test_an_app_file_needs_both_tokens () =
  let module K = Server_slack_keeper_apps in
  let refusal_of content =
    with_temp_toml content (fun path ->
      match K.read_app_file path with
      | Ok _ -> "read"
      | Error (Slack_app.Missing_token Slack_app.App_token) -> "missing app_token"
      | Error (Slack_app.Missing_token Slack_app.Bot_token) -> "missing bot_token"
      | Error (Slack_app.Invalid_file _) -> "invalid"
      | Error (Slack_app.Same_token_as _) -> "unexpected")
  in
  check string "both tokens" "read"
    (refusal_of "app_token = \"xapp-1\"\nbot_token = \"xoxb-1\"\n");
  check string "blank saved ID cannot bypass reservations" "invalid"
    (refusal_of "app_token = \"xapp-1\"\nbot_token = \"xoxb-1\"\napp_id = \" \"\n");
  check string "no bot token" "missing bot_token" (refusal_of "app_token = \"xapp-1\"\n");
  check string "an empty app token" "missing app_token"
    (refusal_of "app_token = \"\"\nbot_token = \"xoxb-1\"\n");
  check string "a number" "invalid" (refusal_of "app_token = 1\nbot_token = \"xoxb-1\"\n");
  check string "a number too large to read" "invalid"
    (refusal_of "app_token = 99999999999999999999999\nbot_token = \"xoxb-1\"\n");
  check string "a blank app token" "missing app_token"
    (refusal_of "app_token = \"  \"\nbot_token = \"xoxb-1\"\n");
  check (option string) "a token is trimmed" (Some "xoxb-1")
    (with_temp_toml "app_token = \"xapp-1\"\nbot_token = \" xoxb-1 \"\n" (fun path ->
       match K.read_app_file path with
       | Ok { K.bot_token; _ } -> Some bot_token
       | Error _ -> None));
  check string "not TOML" "invalid" (refusal_of "app_token = [\n");
  let detail =
    with_temp_toml "xoxb-pasted\n" (fun path ->
      match K.read_app_file path with
      | Error (Slack_app.Invalid_file detail) -> detail
      | Ok _ | Error (Slack_app.Missing_token _ | Slack_app.Same_token_as _) -> "unexpected")
  in
  let quotes_the_token =
    List.exists
      (fun start -> String.equal (String.sub detail start 4) "xoxb")
      (List.init (max 0 (String.length detail - 3)) Fun.id)
  in
  check bool "a token alone on a line is not quoted back" false quotes_the_token;
  check bool "the refusal still says where" true (not (String.equal detail "unexpected"))

(* RFC a-keeper-has-its-own-slack-app §3.3 step 1 and §3.7: a file that
   could not be read keeps its refusal, and two files that share either
   token are both refused, each naming the other. *)
let test_app_files_decide_which_apps_start () =
  let module K = Server_slack_keeper_apps in
  let tokens app bot = Ok { K.app_token = app; bot_token = bot } in
  let decisions =
    K.decide ~reservations:[ "saved-a", "A"; "saved-b", "A"; "terra", "B" ]
      [ ("broken", Error (Slack_app.Missing_token Slack_app.Bot_token))
      ; ("garbled", Error (Slack_app.Invalid_file "not TOML"))
      ; ("twin-a", tokens "xapp-twin-a" "xoxb-twin")
      ; ("twin-b", tokens "xapp-twin-b" "xoxb-twin")
      ; ("pair-a", tokens "xapp-pair" "xoxb-pair-a")
      ; ("pair-b", tokens "xapp-pair" "xoxb-pair-b")
      ; ("saved-a", tokens "xapp-saved-a" "xoxb-saved-a")
      ; ("saved-b", tokens "xapp-saved-b" "xoxb-saved-b")
      ; ("terra", tokens "xapp-terra" "xoxb-terra")
      ]
  in
  let label = function
    | K.Starts { K.bot_token; _ } -> "starts with " ^ bot_token
    | K.Refused (Slack_app.Missing_token _) -> "missing token"
    | K.Refused (Slack_app.Invalid_file _) -> "invalid file"
    | K.Refused (Slack_app.Same_token_as { keeper_name }) -> "same token as " ^ keeper_name
  in
  check (list (pair string string)) "each file's entry"
    [ ("broken", "missing token")
    ; ("garbled", "invalid file")
    ; ("twin-a", "same token as twin-b")
    ; ("twin-b", "same token as twin-a")
    ; ("pair-a", "same token as pair-b")
    ; ("pair-b", "same token as pair-a")
    ; ("saved-a", "invalid file")
    ; ("saved-b", "invalid file")
    ; ("terra", "starts with xoxb-terra")
    ]
    (List.map (fun (name, decision) -> (name, label decision)) decisions)

let test_a_thread_reply_is_a_turn_only_in_a_joined_thread () =
  with_luna_app @@ fun env sw base ->
  let dispatched = ref 0 in
  let reply, mention = thread_lanes env sw base ~dispatched in
  expect_ingress (reply (thread_reply ~thread_ts:"1710000300.000001" "1710000300.000002"));
  check int "a thread the Keeper never joined is ambient" 0 !dispatched;
  check int "the ambient reply reaches the queue" 1 (List.length (pending_queue base));
  expect_ingress
    (reply (thread_reply ~parent_user_id:"UBOT" ~thread_ts:"1710000301.000001" "1710000301.000002"));
  check int "a thread this bot opened is a turn" 1 !dispatched;
  expect_ingress (mention (slack_message ~ts:"1710000302.000001" ()));
  check int "a mention starts a turn" 2 !dispatched;
  expect_ingress (reply (thread_reply ~thread_ts:"1710000302.000001" "1710000302.000002"));
  check int "the thread under that turn is joined" 3 !dispatched

(* RFC a-keeper-has-its-own-slack-app §3.5: in a thread the Keeper joined, a
   reply that mentions another open app's bot is for that app's Keeper; for
   this one it is ambient. *)
let test_a_reply_to_another_apps_bot_is_ambient () =
  with_luna_app @@ fun env sw base ->
  Slack_apps.set_keeper_apps ~folder_problems:[] [ ("terra", Slack_apps.Starting { bot_token = "xoxb-terra" }) ];
  Fun.protect ~finally:(fun () -> Slack_apps.set_keeper_apps ~folder_problems:[] []) @@ fun () ->
  let other_bot = { Slack_app.bot_user_id = "UTERRA"; team_id = "T123"; bot_app_id = "ATERRA"; bot_name = None; team_name = None } in
  (match Slack_apps.claim_keeper_hello ~keeper_name:"terra" ~bot:other_bot ~app_id:(Some "ATERRA") with
   | Ok () -> ()
   | Error _ -> fail "the other Keeper's app did not open");
  let dispatched = ref 0 in
  let reply, _mention = thread_lanes env sw base ~dispatched in
  let to_other : Gw.slack_event =
    Gw.Message_create { channel_id = "C123"; thread_ts = Some "1710000700.000001"; user_id = "U123"
      ; user_name = Some "operator"; text = "<@UTERRA> 봐 주세요"; blocks = Slack_block_text.none; ts = "1710000700.000002"
      ; parent_user_id = Some "UBOT"; mentioned_user_ids = [ "UTERRA" ]; mentions_bot = false
      ; bot_id = None; files = []; conversation = None; team_id = None; sender_team_id = None
      ; context_entities = [] } in
  expect_ingress (reply to_other);
  check int "a reply to the other app's bot starts no turn here" 0 !dispatched;
  check int "it still wakes this Keeper" 1 (List.length (pending_queue base));
  expect_ingress
    (reply (thread_reply ~parent_user_id:"UBOT" ~thread_ts:"1710000700.000001" "1710000700.000003"));
  check int "a reply that mentions no bot is still a turn" 1 !dispatched

(* A mention the gate drops as too long still leaves its triggered row, so the
   thread is joined in this process as it would be after a restart. *)
let test_a_dropped_mention_still_joins_its_thread () =
  with_luna_app @@ fun env sw base ->
  let dispatched = ref 0 in
  let reply, mention = thread_lanes env sw base ~dispatched in
  (* Loads the table, so the last answer comes from it and not the log. *)
  expect_ingress (reply (thread_reply ~thread_ts:"1710000600.000001" "1710000600.000002"));
  let long_mention : Gw.slack_event =
    Gw.Message_create { channel_id = "C123"; thread_ts = None; user_id = "U123"
      ; user_name = Some "operator"; text = String.make 64 'x'; blocks = Slack_block_text.none; ts = "1710000601.000001"
      ; parent_user_id = None; mentioned_user_ids = [ "UBOT" ]; mentions_bot = true
      ; bot_id = None; files = []; conversation = None; team_id = None; sender_team_id = None
      ; context_entities = [] } in
  (match
     Masc_test_deps.with_saved_value "MASC_CHANNEL_GATE_MAX_CONTENT_LENGTH" "32" (fun () ->
       mention long_mention)
   with
   | Ok (Gw.Intentionally_ignored Gw.Oversized_message) -> ()
   | Ok _ | Error _ -> fail "a mention over the limit is dropped");
  check int "the dropped mention started no turn" 0 !dispatched;
  expect_ingress (reply (thread_reply ~thread_ts:"1710000601.000001" "1710000601.000002"));
  check int "its thread is joined all the same" 1 !dispatched

let test_a_joined_thread_is_read_back_from_the_attention_log () =
  with_luna_app @@ fun env sw base ->
  let record ?thread_ts ~route ~urgency ts =
    record_external_attention ~base_dir:base
      ~channel_id:"C123" ~channel_name:None ~thread_ts ~ts
      ~user_id:"U123" ~user_name:(Some "operator") ~content:"wake the keeper"
      ~mentions_bot:true ~route ~urgency
    |> expect_value |> ignore in
  (* Rows a previous process wrote; this process has seen no turn. *)
  record ~route:"triggered" ~urgency:Keeper_external_attention.Mention "1710000400.000001";
  record ~route:"ambient" ~urgency:Keeper_external_attention.Ambient "1710000401.000001";
  (* A mention made inside a thread: its root is the thread, not itself. *)
  record ~thread_ts:"1710000402.000001" ~route:"triggered" ~urgency:Keeper_external_attention.Mention
    "1710000402.000005";
  let dispatched = ref 0 in
  let reply, _ = thread_lanes env sw base ~dispatched in
  expect_ingress (reply (thread_reply ~thread_ts:"1710000400.000001" "1710000400.000002"));
  check int "a thread with a recorded turn is a turn" 1 !dispatched;
  expect_ingress (reply (thread_reply ~thread_ts:"1710000401.000001" "1710000401.000002"));
  check int "a thread with only ambient rows is not joined" 1 !dispatched;
  expect_ingress (reply (thread_reply ~thread_ts:"1710000402.000001" "1710000402.000006"));
  check int "a mention inside a thread joins that thread" 2 !dispatched

(* #28401: the workspace calls the bot "KinoBot", and the app is luna's. A
   Keeper that read "@KinoBot 듄" took it for another bot and refused the
   turn. The bot's own mention -- bare or with Slack's label -- reads as the
   app's Keeper on both lanes; other people keep their names, and without a
   known bot id every mention renders as before. *)
let test_own_bot_mention_reads_as_its_keeper () =
  with_luna_app @@ fun env sw base ->
  let directory =
    Slack_user_directory.create
      ~success_ttl_sec:3600.0 ~failure_ttl_sec:300.0
      ~fetch:(fun ~user_id ->
        let named display_name =
          Ok { Slack_rest_client.user_id; name = None; real_name = None
             ; display_name = Some display_name; team_id = None; is_bot = Some false; profile_bot_id = None } in
        match user_id with
        | "UBOT" -> named "KinoBot"
        | "U999" -> named "Vincent"
        | _ -> Error (Slack_rest_client.refusal_of_code "user_not_found"))
      ~now:(fun () -> 0.0) ()
  in
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let delivered = ref [] in
  let dispatch ~channel ~channel_user_id:_ ~channel_user_name:_ ~channel_workspace_id:_
      ~keeper_name ~idempotency_key ~metadata:_ ~content =
    delivered := content :: !delivered;
    queued_receipt ~channel ~keeper_name ~idempotency_key in
  let clock = Eio.Stdenv.clock env in
  let triggered ?bot_user_id event =
    Server_slack_event_intake.submit_event ~context_cache:(fresh_context_cache ()) ~app:luna_app ~deliver:(fun () -> ())
      ~user_directory:directory ?bot_user_id ingress
      ~dispatch_for_delivery:(fun _ -> dispatch) ~clock ~base_dir:base event
    |> expect_ingress in
  let text = "<@UBOT> 듄 <@UBOT|KinoBot> <@U999>" in
  let message ts : Gw.slack_event =
    Gw.Message_create { channel_id = "C123"; thread_ts = None; user_id = "U123"
      ; user_name = Some "operator"; text; blocks = Slack_block_text.none; ts; parent_user_id = None
      ; mentioned_user_ids = [ "UBOT"; "U999" ]; mentions_bot = true; bot_id = None
      ; files = []; conversation = None; team_id = None; sender_team_id = None; context_entities = [] } in
  triggered ~bot_user_id:"UBOT" (message "1710000010.000001");
  triggered ~bot_user_id:"UBOT"
    (Gw.App_mention { conversation = None; channel_id = "C123"; thread_ts = None; user_id = "U123"; user_name = None; text
      ; blocks = Slack_block_text.none
      ; ts = "1710000010.000002"; bot_id = None; files = []; team_id = None; sender_team_id = None });
  triggered (message "1710000010.000003");
  check (list string) "the Keeper reads its own mention as itself"
    [ "@luna 듄 @luna @Vincent"; "@luna 듄 @luna @Vincent"
    ; "@KinoBot 듄 @KinoBot @Vincent" ]
    (List.rev !delivered);
  let with_table ~event_type ~ts =
    let payload =
      `Assoc [ "channel", `String "C123"; "user", `String "U123"; "ts", `String ts;
               "text", `String "notification";
               "blocks", Yojson.Safe.from_string
                 {|[{"type":"section","text":{"type":"mrkdwn","text":"&lt;summary&gt;"}},
                   {"type":"data_table","caption":"<@U999>","rows":[[{"type":"raw_text","text":"A"}],
                     [{"type":"raw_text","text":"<test>"}]]},
                   {"type":"table","rows":[[{"type":"raw_text","text":"private"}],
                     [{"type":"raw_text","text":"masc-link-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"}]]}]|} ] in
    match Gw.decode_event ~bot_user_id:(Some "UBOT") ~team_id:None ~event_type ~payload with
    | Ok event -> event
    | Error detail -> fail detail in
  let expected = {wire|<summary>

<@U999>

| A |
| --- |
| \<test\> ||wire} in
  List.iter (fun (event_type, ts) ->
    triggered ~bot_user_id:"UBOT" (with_table ~event_type ~ts);
    check string "wire rendering leaves table data intact" expected (List.hd !delivered))
    ["message", "1710000010.000005"; "app_mention", "1710000010.000006"];
  let record_ambient event = expect_ingress
    (Server_slack_event_intake.submit_ambient_event ~app:luna_app ~user_directory:directory
       ~bot_user_id:"UBOT" ingress
       ~dispatch_for_delivery:(fun _ -> fail "ambient work must not dispatch")
       ~clock ~base_dir:base event) in
  record_ambient (message "1710000010.000004");
  record_ambient (with_table ~event_type:"message" ~ts:"1710000010.000007");
  let ambient =
    Keeper_external_attention.load_events ~base_path:base ~keeper_name:"luna"
    |> List.filter_map (fun (Keeper_external_attention.Recorded item) ->
         match item.Keeper_external_attention.external_message with
         | Some { Keeper_external_attention.message_id = ("1710000010.000004" | "1710000010.000007"); _ } ->
           Some item.Keeper_external_attention.content_preview
         | Some _ | None -> None)
  in
  check (list string) "the ambient record reads it the same way"
    [ "@luna 듄 @luna @Vincent"; expected ] ambient

(* RFC a-slack-app-is-one-keepers-agent §3.1-3.2: every person's DM with the
   app is its own channel. The app is one Keeper's, so every DM with it is
   that Keeper's: the message starts a turn without a mention, and its
   attention row says it was addressed to the Keeper. Driven through
   [submit_event], the handler that picks the urgency. *)
let direct_message ?(conversation = Gw.Direct_message) ~team_id ~channel_id ~ts ()
  : Gw.slack_event =
  Gw.Message_create { channel_id; thread_ts = None; user_id = "U123"
    ; user_name = Some "operator"; text = "오늘 일정 알려줘"; blocks = Slack_block_text.none; ts
    ; parent_user_id = None; mentioned_user_ids = []
    ; mentions_bot = false; bot_id = None; files = []
    ; conversation = Some conversation
    ; team_id = Some team_id; sender_team_id = None; context_entities = [] }

let submit_direct_message ?conversation env sw base ~team_id ~channel_id ~ts =
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let dispatch, dispatched = recording_dispatch () in
  let receipt =
    Server_slack_event_intake.submit_event ~context_cache:(fresh_context_cache ()) ~app:luna_app ~deliver:(fun () -> ()) ingress
      ~dispatch_for_delivery:(fun _ -> dispatch) ~clock:(Eio.Stdenv.clock env)
      ~base_dir:base (direct_message ?conversation ~team_id ~channel_id ~ts ()) in
  receipt, dispatched ()

let attention_urgencies base ~keeper_name =
  Keeper_external_attention.load_events ~base_path:base ~keeper_name
  |> List.map (fun (Keeper_external_attention.Recorded item) ->
       Keeper_external_attention.urgency_to_string
         item.Keeper_external_attention.urgency)

let check_activity_team ~base_path ~keeper ~team_id ~room =
  let readers = Option.to_list (External_activity.keeper keeper) in
  match External_activity.page ~base_path ~readers ~before:None with
  | Error _ -> fail "could not read Slack activity"
  | Ok page ->
      let open Yojson.Safe.Util in
      match External_activity_message.enrich_page ~base_path page |> member "entries" |> to_list with
      | [row] ->
          check string "the app's workspace is visible" team_id (row |> member "tenant_id" |> to_string);
          let message = member "message" row in
          check (pair string string) "the row shows its own message"
            ("operator", "오늘 일정 알려줘")
            (message |> member "author" |> to_string, message |> member "text" |> to_string);
          check bool "no DM or channel address in activity" true
            (member "channel_id" row = `Null);
          check (option string) "the conversation shows by its written-down name" (Some room)
            (row |> member "label" |> to_string_option)
      | _ -> fail "expected a single Slack receipt"

let test_a_direct_message_reaches_the_apps_keeper () =
  with_luna_app @@ fun env sw base ->
  let receipt, dispatched =
    submit_direct_message env sw base ~team_id:"T123" ~channel_id:"D777"
      ~ts:"1710000020.000001" in
  expect_ingress receipt;
  check (list string) "the app's Keeper takes the turn" [ "luna" ] dispatched;
  check_activity_team ~base_path:base ~keeper:"luna" ~team_id:"T123" ~room:"dm-operator";
  let receipt, dispatched =
    submit_direct_message ~conversation:Gw.App_home_messages env sw base ~team_id:"T123"
      ~channel_id:"D777" ~ts:"1710000020.000002" in
  expect_ingress receipt;
  check (list string) "the Messages tab reaches the app's Keeper" [ "luna" ] dispatched;
  check (list string) "both direct surfaces have direct attention without a mention"
    [ "direct_message"; "direct_message" ] (attention_urgencies base ~keeper_name:"luna")

(* RFC a-slack-app-is-one-keepers-agent §3.1 (layer 2b): a turn a DM
   started posts back into that DM with [keeper_surface_post]. Driven from
   [submit_event]: the delivery's continuation is what the turn carries to
   the post. A channel's turn posts back into its channel, and a Keeper
   whose app is closed posts nowhere. *)
let test_a_dms_turn_posts_back_into_its_dm () =
  with_luna_app @@ fun env sw base ->
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let dispatch, _ = recording_dispatch () in
  let continuations = ref [] in
  let submit event =
    expect_ingress
      (Server_slack_event_intake.submit_event ~context_cache:(fresh_context_cache ()) ~app:luna_app ~deliver:(fun () -> ()) ingress
         ~dispatch_for_delivery:(fun (delivery : Gate_keeper_backend.connector_delivery) ->
           continuations := delivery.continuation_channel :: !continuations;
           dispatch)
         ~clock:(Eio.Stdenv.clock env) ~base_dir:base event)
  in
  submit (direct_message ~team_id:"T123" ~channel_id:"D777" ~ts:"1710000022.000001" ());
  submit
    (direct_message ~conversation:Gw.Public_channel ~team_id:"T123" ~channel_id:"C123"
       ~ts:"1710000022.000002" ());
  let dm_turn, channel_turn =
    match List.rev !continuations with
    | [ dm_turn; channel_turn ] -> dm_turn, channel_turn
    | _ -> fail "expected one delivery per message"
  in
  let open_app = Channel_gate_slack_state.Through_own_app { team_id = "T123" } in
  let post_target ?(slack_reach = open_app) continuation_channel =
    match
      Keeper_surface_post.resolve_target ~surface:"slack" ~channel_id:None
        ~continuation_channel ~slack_reach ()
    with
    | Ok (Keeper_surface_post.To_slack { channel_id; _ }) -> Ok channel_id
    | Ok Keeper_surface_post.(To_native _ | To_dashboard | To_discord _) ->
      Error "not a Slack target"
    | Error message -> Error message
  in
  check (result string string) "the DM's turn posts back into the DM" (Ok "D777")
    (post_target dm_turn);
  check (result string string) "the channel's turn posts back into its channel" (Ok "C123")
    (post_target channel_turn);
  check bool "a closed app posts nowhere" true
    (Result.is_error
       (post_target
          ~slack_reach:
            (Channel_gate_slack_state.Unreachable
               (Slack_app.App_closed Slack_app.Gateway_unavailable))
          dm_turn))

(* RFC a-keeper-has-its-own-slack-app §3.6: a Keeper with its own open Slack
   app posts to any channel or past DM by id, refuses channel names, and
   fails closed while verifying or closed. *)
let test_own_app_keeper_posts_by_id_and_refuses_names () =
  let own_reach = Channel_gate_slack_state.Through_own_app { team_id = "T999" } in
  let post ?channel_id ?continuation_channel slack_reach =
    match
      Keeper_surface_post.resolve_target ~surface:"slack" ~channel_id
        ?continuation_channel ~slack_reach ()
    with
    | Ok (Keeper_surface_post.To_slack { channel_id; _ }) -> Ok channel_id
    | Ok Keeper_surface_post.(To_native _ | To_dashboard | To_discord _) ->
      Error "not a Slack target"
    | Error message -> Error message
  in
  check (result string string) "own app posts to any past DM by id" (Ok "D888")
    (post ~channel_id:"D888" own_reach);
  check (result string string) "own app posts to any channel by id" (Ok "C999")
    (post ~channel_id:"C999" own_reach);
  check bool "own app refuses channel name with hash" true
    (Result.is_error (post ~channel_id:"#general" own_reach));
  check bool "own app refuses bare channel name" true
    (Result.is_error (post ~channel_id:"general" own_reach));
  check bool "own app requires channel_id without Slack continuation" true
    (Result.is_error (post own_reach));
  check bool "verifying own app refuses post" true
    (Result.is_error
       (post ~channel_id:"D888"
          (Channel_gate_slack_state.Unreachable Slack_app.App_verifying)))

(* The retry is an ambient event under the actual trigger policy. The
   Owner compares the full source and input, including the DM workspace,
   original file and context. A matching operation key alone is insufficient. *)
let test_a_recovered_direct_message_stays_a_direct_message () =
  with_slack_owner_config @@ fun env sw base config ->
  let module Payload = Keeper_chat_operation_payload in
  let clock = Eio.Stdenv.clock env in
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let context_cache = fresh_context_cache () in
  let ts = "1710000021.000001" and channel_id = "D777" in
  let writer = Some "T123" in
  let set_context channel_id =
    Slack_context_cache.update context_cache ~keeper_name:"luna" ~team_id:writer ~user_id:"U123"
      [ Gw.Channel_context { channel_id; team_id = writer } ]
  in
  let file =
    { Gw.if_id = "F0123ABCD"; if_name = Some "guide.pdf"; if_mimetype = Some "application/pdf"
    ; if_size = Some 40; if_permalink = None; if_access = Some Gw.Visible
    ; if_url_private = Some "https://files.slack.com/files-pri/T123-F0123ABCD/guide.pdf"
    ; if_url_private_download = None; if_creator = None; if_preview_url = None }
  in
  let message ?(user_id = "U123") ?(sender_team_id = writer) ?(team_id = Some "T123")
      ?conversation ?(files = []) ?(text = "") ?(context_entities = []) () =
    Gw.Message_create
      { channel_id; thread_ts = None; user_id; user_name = Some "operator"; text; blocks = Slack_block_text.none; ts
      ; parent_user_id = None; mentioned_user_ids = []; mentions_bot = false; bot_id = None
      ; files; conversation; team_id; sender_team_id; context_entities }
  in
  let original = message ~conversation:Gw.Direct_message ~files:[file] () in
  let envelope event : Gw.delivery = { envelope_id = Some "slack-dm"; event } in
  let dispatch_for_delivery delivery = Gate_keeper_backend.accept_connector ~delivery ~clock ~config in
  let triggered ~dispatch_for_delivery event =
    Server_slack_event_intake.submit_event ~app:luna_app ~context_cache ~deliver:ignore ingress
      ~dispatch_for_delivery ~clock ~base_dir:base event
  in
  let ambient ?(app = luna_app) event =
    Server_slack_event_intake.submit_ambient_event ~app ingress
      ~dispatch_for_delivery ~clock ~base_dir:base event
  in
  let socket = Slack_socket_client.For_testing.deliver in
  let no_ack _ = fail "ACK before proving the original admission" in
  let refused ~admit event =
    match socket ~admit ~send_ack:no_ack (envelope event) with
    | Error (Gw.Retryable_refusal _) -> ()
    | Ok _ -> fail "an unproven delivery was acknowledged"
  in
  let first = ref None in
  let interrupt delivery =
    first := Some delivery;
    raise Exit
  in
  set_context "C111";
  refused ~admit:(triggered ~dispatch_for_delivery:interrupt) original;
  check (list string) "attention survived interruption before dispatch" [ "direct_message" ]
    (attention_urgencies base ~keeper_name:"luna");
  check bool "reached the dispatch boundary" true (Option.is_some !first);
  set_context "C222";
  refused ~admit:(ambient ?app:None) (message ~user_id:"U456" ());
  refused ~admit:(ambient ?app:None) (message ~sender_team_id:(Some "T456") ());
  refused ~admit:(ambient ?app:None) (message ~sender_team_id:None ());
  refused ~admit:(ambient ?app:None) (message ~team_id:(Some "T456") ());
  refused ~admit:(ambient ~app:{ luna_app with team_id = "T456" }) (message ());
  refused ~admit:(triggered ~dispatch_for_delivery)
    (message ~conversation:Gw.Direct_message ~sender_team_id:(Some "T456") ());
  check (list string) "a different account or workspace cannot finish the turn" []
    (queued_ids base ~keeper_name:"luna");
  let policy : Gw.config =
    { trigger_policy = Mention_or_thread; bot_user_id = Some "UBOT"
    ; reconnect_waits = { first_wait_sec = 1.; max_wait_sec = 30. } }
  in
  let state, _ = Gw.step (Gw.create ~config:policy) ~now_mono:0. Gw.Connect_requested in
  let state, _ = Gw.step state ~now_mono:0. (Gw.Envelope_received
      { kind = Hello_env { app_id = None }; envelope_id = None; event = None }) in
  let retry =
    let _, effects = Gw.step state ~now_mono:0. (Gw.Envelope_received
        { kind = Events_api_env; envelope_id = Some "slack-dm"; event = Some (message ()) }) in
    let ambient = function
      | Gw.Emit_ambient delivery -> Some delivery
      | Apps_connections_open | Open_wss _ | Close_wss | Send_ack _ | Emit_event _
      | Emit_thread_message _ | Report_invalid_bot_identity _ | Schedule_backoff _ | Log _ -> None
    in
    match List.filter_map ambient effects with
    | [ delivery ] -> delivery
    | [] | _ :: _ -> fail "a retry with no channel_type must exercise ambient recovery"
  in
  let admit = ambient ?app:None in
  (match socket ~admit ~send_ack:(fun _ -> raise Exit) retry with
   | exception Exit -> ()
   | Ok _ | Error _ -> fail "lost ACK after durable Owner submission not exercised");
  let queued () =
    match Keeper_owner_registry.list_queued_operations ~base_path:base ~keeper_name:"luna"
        ~after_sequence:None ~limit:2 |> Result.map_error Keeper_owner_registry.command_error_to_string
        |> expect_value with
    | [ operation ] -> operation
    | [] | _ :: _ -> fail "expected exactly one durable Keeper operation"
  in
  let operation = queued () in
  let source = Payload.source_of_json operation.source |> expect_value in
  let input = match operation.input with
    | Some json -> Payload.input_of_json json |> expect_value
    | None -> fail "queued Slack DM has no input"
  in
  (match source.continuation_channel with
   | Keeper_continuation_channel.Slack route ->
     check (option string) "original DM app workspace" (Some "T123") route.direct_messages_team_id;
     check (option string) "original writer" writer route.sender_team_id;
     check (option string) "original message owns the reply thread" (Some ts) route.thread_ts
   | Dashboard _ | Discord _ | Telegram _ | Imessage _ | Gate _ | Keeper _ | Unrouted _ ->
     fail "lost Slack continuation");
  check bool "the original file travels without its private URL" true
    (source.connector_attachments =
       [ Payload.Slack_file { file_id = file.if_id; name = file.if_name; mimetype = file.if_mimetype
                            ; size = file.if_size } ]);
  check string "file-only body" (Gw.text_with_files ~text:"" ~files:[file]) input.message;
  check bool "the first viewing context survived the cache change" true
    (Option.equal Yojson.Safe.equal input.surface_context
       (Gate_keeper_backend.surface_context_for_metadata ~channel:State.channel
          ["viewing_context", "channel:C111(team:T123)"]));
  Slack_context_cache.clear context_cache;
  expect_ingress (socket ~admit ~send_ack:ignore retry);
  expect_ingress (admit (message ~text:(String.make (Channel_gate.max_content_length () + 1) 'x') ()));
  expect_ingress (triggered ~dispatch_for_delivery (message ~conversation:Gw.Direct_message
    ~context_entities:[Gw.Channel_context { channel_id = "C333"; team_id = writer }] ()));
  let replay = queued () in
  check bool "one unchanged admission after ACK loss" true
    (operation.source = replay.source && operation.input = replay.input
     && String.equal operation.admission_digest replay.admission_digest);
  check int "no ambient wake for an admitted DM" 0 (List.length (pending_queue base))

(* ---- a post that calls the owner ----
   RFC a-cable-brings-the-posts-that-call-the-owner. [UCOLLEAGUE] is nobody
   the Keeper answers, and calls [U0OPERATOR], whom luna's app is
   registered to. *)

let calls_patch base =
  let config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path:base in
  Patchbay_toml.patch_file_path ~config_root ~id:"calls"

let wire_owner_calls base ?(enabled = true) ?(gate = "") channels =
  let path = calls_patch base in
  Fs_compat.mkdir_p (Filename.dirname path);
  write_file path
    (Printf.sprintf
       {|[patch]
name = "Calls"
operator_authority = true
enabled = %b
[[cables]]
id = "owner-called"
from = "keeper:luna.out.owner_mention"
to = "keeper:luna.in.inbox"
wake = "now"
when = %S
%s
|}
       enabled ("channel:" ^ channels) gate)

let call_of_the_owner ?(user_id = "UCOLLEAGUE") ?channel_id ?thread_ts ?(mentions_bot = false)
    ?(mentioned_user_ids = [ "U0OPERATOR" ]) ?bot_id ?(conversation = Some Gw.Public_channel) ts =
  slack_message ~user_id ~sender_team_id:"T123" ~user_name:(Some "Colleague") ~conversation
    ~text:"<@U0OPERATOR> when does it ship?" ?channel_id ?thread_ts ~mentions_bot
    ~mentioned_user_ids ?bot_id ~ts ()

let observed base = Keeper_external_attention.load_events ~base_path:base ~keeper_name:"luna"

let owner_call_passages ?revisions base =
  let ({ newest; total = _ } : Patchbay_passage_store.cable_lines) =
    Patchbay_passage_store.cable_lines
      ~masc_root:(Workspace.masc_dir (Workspace.default_config base))
      ~now:(Unix.gettimeofday ()) ~patch_id:"calls" ~cable_id:"owner-called" ~limit:10
    |> expect_value
  in
  Option.iter (fun expected ->
    check (list (option string)) "owner mentions retain the selected configuration"
      (List.map Option.some expected)
      (List.rev_map (fun (line : Patchbay_passage.t) ->
         Option.map Agent_core_sha256.to_hex line.patch_revision) newest)) revisions;
  List.rev_map
    (fun (line : Patchbay_passage.t) ->
       Patchbay_signal.trigger_fact_to_string line.envelope.fact ^ " "
       ^ (match line.outcome with
          | Patchbay_passage.Delivered { row_id = Some _ } -> "delivered"
          | Already_held _ -> "already held"
          | Not_delivered reason -> Patchbay_passage.not_delivered_to_string reason
          | _ -> "another outcome"))
    newest

(* [UCOLLEAGUE] has no masc account. The answer is the sender gate's own, as
   for any post it turns away. *)
let ignored label = function
  | Ok (Gw.Intentionally_ignored Gw.Sender_not_linked) -> ()
  | Ok (Gw.Intentionally_ignored _) -> fail (label ^ ": ignored for another reason")
  | Ok Gw.Durable_accepted -> fail (label ^ ": taken")
  | Error (Gw.Retryable_refusal detail) -> fail (label ^ ": " ^ detail)

let test_a_call_of_the_owner_follows_its_cable () =
  with_control_owner @@ fun env sw base ->
  let ambient = ambient_admit env sw base in
  let root = "1710000500.000001" in
  ignored "no cable" (ambient (call_of_the_owner root));
  wire_owner_calls base ~enabled:false "C123";
  ignored "a patch that is off" (ambient (call_of_the_owner root));
  wire_owner_calls base "C999";
  ignored "another channel's cable" (ambient (call_of_the_owner root));
  wire_owner_calls base ~gate:{|gate = "false"|} "C123";
  let saved () =
    match Patchbay_toml.parse_stored ~id:"calls" (Fs_compat.load_file (calls_patch base)) with
    | Ok doc -> Patchbay_toml.revision doc |> Agent_core_sha256.to_hex
    | Error why -> fail (Patchbay_toml.parse_error_to_string why)
  in
  let closed = saved () in
  ignored "a cable whose gate is shut" (ambient (call_of_the_owner root));
  check (list string) "the record says why" [ "owner_mentioned gate_shut" ]
    (owner_call_passages base);
  wire_owner_calls base "C123";
  let opened = saved () in
  (* An open cable is not sufficient. A post on a displaced socket must
     leave the wake available to the current socket for the same event. *)
  let displaced (app : Server_slack_gateway_app.gateway_app) =
    match ambient_admit ~app env sw base (call_of_the_owner root) with
    | Ok (Gw.Intentionally_ignored _) -> ()
    | Ok Gw.Durable_accepted -> fail "an old socket woke the owner"
    | Error (Gw.Retryable_refusal detail) -> fail detail
  in
  displaced { luna_app with bot_token = "displaced-test" };
  displaced { luna_app with team_id = "T0OTHER" };
  ignored "a post that calls nobody" (ambient (call_of_the_owner ~mentioned_user_ids:[] root));
  ignored "a post that calls someone else"
    (ambient (call_of_the_owner ~mentioned_user_ids:[ "UOTHER" ] root));
  ignored "a post that calls the Keeper too" (ambient (call_of_the_owner ~mentions_bot:true root));
  ignored "a group DM"
    (ambient (call_of_the_owner ~conversation:(Some Gw.Group_direct_message) root));
  (match ambient (call_of_the_owner ~bot_id:"BOTHER" root) with
   | Ok (Gw.Intentionally_ignored _) -> ()
   | Ok Gw.Durable_accepted | Error _ -> fail "a bot's post was not left alone");
  check int "nothing of them is kept" 0 (List.length (observed base));
  check int "and nobody is woken" 0 (List.length (pending_queue base));
  let post = call_of_the_owner root in
  expect_ingress (ambient post);
  expect_ingress (ambient post);
  let reply = "1710000501.000001" in
  expect_ingress (ambient (call_of_the_owner ~thread_ts:root reply));
  check int "a post sent twice is one observation" 2 (List.length (observed base));
  (match Keeper_chat_store.load_all ~base_dir:base ~keeper_name:"luna" with
   | [ first; _ ] ->
     check (option string) "the transcript names who wrote it" (Some "UCOLLEAGUE")
       (Option.bind first.speaker (fun (speaker : Keeper_chat_store.speaker) -> speaker.speaker_id))
   | rows -> failf "expected two transcript lines, got %d" (List.length rows));
  let owner_registration = control_registration "luna" in
  let answers =
    List.map
      (fun (stimulus : Keeper_event_queue.stimulus) ->
         match stimulus.payload with
         | Keeper_event_queue.Connector_attention
             { channel =
                 Keeper_continuation_channel.Slack
                   { channel_id; thread_ts; user_id; sender_team_id; registration; _ }
             ; _
             } ->
           check (option string) "it answers under the owner's registration"
             (Some owner_registration) registration;
           check (option string) "an observation has no sender" None sender_team_id;
           String.concat " " [ channel_id; Option.value thread_ts ~default:"no thread"; user_id ]
         | _ -> "another wake")
      (pending_queue base)
  in
  check (list string) "one wake each, answered in the thread"
    [ "C123 " ^ root ^ " U0OPERATOR"; "C123 " ^ root ^ " U0OPERATOR" ]
    answers;
  check (list string) "one line for each delivery"
    [ "owner_mentioned gate_shut"; "owner_mentioned delivered"; "owner_mentioned already held"
    ; "owner_mentioned delivered"
    ]
    (owner_call_passages ~revisions:[closed; opened; opened; opened] base);
  (* The owner's own post keeps its own road, whatever the cable says. *)
  expect_ingress (ambient (call_of_the_owner ~user_id:"U0OPERATOR" "1710000502.000001"));
  check int "the owner's post leaves no line on the cable" 4
    (List.length (owner_call_passages base))

let test_a_call_of_the_owner_waits_for_readable_patches () =
  with_control_owner @@ fun env sw base ->
  let ambient = ambient_admit env sw base in
  wire_owner_calls base "any";
  write_file (Filename.concat (Filename.dirname (calls_patch base)) "broken.toml") "[[cables]\n";
  (match ambient (call_of_the_owner "1710000510.000001") with
   | Error (Gw.Retryable_refusal _) -> ()
   | Ok _ -> fail "a post was acknowledged although its cable is unknown");
  ignored "a post that calls nobody needs no patch"
    (ambient (call_of_the_owner ~mentioned_user_ids:[] "1710000510.000002"));
  check int "nothing is kept" 0 (List.length (observed base))

(* The turn reads the cable again: the post waited in the queue. *)
let test_a_waiting_call_of_the_owner_checks_its_cable_again () =
  with_control_owner @@ fun env sw base ->
  let ambient = ambient_admit env sw base in
  wire_owner_calls base "C123";
  expect_ingress (ambient (call_of_the_owner "1710000520.000001"));
  let stimulus =
    match pending_queue base with
    | [ stimulus ] -> stimulus
    | _ -> fail "expected one wake"
  in
  let meta =
    match Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String "luna" ]) with
    | Ok meta -> meta
    | Error detail -> fail detail
  in
  let module Intake = Keeper_heartbeat_stimulus_intake in
  let ctx : _ Keeper_types_profile.context =
    { config = Workspace.default_config base; agent_name = "owner-mention-test"; sw
    ; clock = Eio.Stdenv.clock env; proc_mgr = None; net = None
    ; publication_recovery_provider = Masc_test_deps.non_runtime_publication_recovery_provider
    }
  in
  let read () = Intake.observe_single_heartbeat_stimulus ~ctx ~meta_after_triage:meta stimulus in
  (match read () with
   | Intake.Stimulus_observed
       [ { event_kind = Keeper_world_observation.External_attention { writers; _ }; _ } ] ->
     check bool "the turn's record names the account that wrote it" true
       (writers = [ Outside_text_laws.Slack_account (Some "T123", "UCOLLEAGUE") ])
   | Intake.Stimulus_observed _ -> fail "the turn did not get the post"
   | Intake.Stimulus_owner_mention_withdrawn _ -> fail "the cable was read as gone"
   | Intake.Stimulus_owner_mention_cable_unread _ -> fail "the cable was not read"
   | Intake.Stimulus_connector_missing _ -> fail "the recorded post was not found"
   | _ -> fail "the post was read as something else");
  let withdrawn label =
    match read () with
    | Intake.Stimulus_owner_mention_withdrawn _ -> ()
    | _ -> fail (label ^ ": the post still opens a turn")
  in
  wire_owner_calls base "C999";
  withdrawn "the channel was taken out";
  wire_owner_calls base ~enabled:false "C123";
  withdrawn "the patch is off";
  write_file (calls_patch base) "[[cables]\n";
  match read () with
  | Intake.Stimulus_owner_mention_cable_unread _ -> ()
  | _ -> fail "an unread cable must keep the post waiting"

let suites =
  [ ( "apps and routing"
    , [ test_case "a post that calls the owner follows its cable" `Quick
            test_a_call_of_the_owner_follows_its_cable
      ; test_case "a post that calls the owner waits for readable patches" `Quick
            test_a_call_of_the_owner_waits_for_readable_patches
      ; test_case "a waiting post that calls the owner reads its cable again" `Quick
            test_a_waiting_call_of_the_owner_checks_its_cable_again
      ; test_case "one app assignment and one first URL per save" `Quick
            test_checked_slack_app_has_one_first_url
      ; test_case "a checked file blocks duplicate saves before hello and after failure" `Quick
            test_file_bot_reserves_app_before_hello_and_after_failure
      ; test_case "only a failed first handshake releases a provisional app ID" `Quick
            test_a_failed_handshake_releases_only_the_provisional_app_id
      ; test_case "saved and legacy Slack apps during restart" `Quick
            test_reservations_cover_identification_and_legacy_rotations
      ; test_case "an opening call retries only what may pass" `Quick
            test_an_opening_call_retries_only_what_may_pass
      ; test_case "a Keeper app's event reaches its Keeper from any channel" `Quick
            test_a_keeper_app_event_reaches_its_keeper_from_any_channel
      ; test_case "only a channel message is a Slack fork candidate" `Quick
            test_only_a_channel_message_is_a_slack_fork_candidate
      ; test_case "stdio settles discovery without a socket" `Quick
            test_stdio_discovery_settles_without_a_socket
      ; test_case "a restored reply waits for app discovery and verification" `Quick
            test_resumed_slack_reply_waits_for_its_app
      ; test_case "a Keeper writes with its own app's token" `Quick
            test_a_keeper_writes_with_its_own_apps_token
      ; test_case "an app file needs both tokens" `Quick test_an_app_file_needs_both_tokens
      ; test_case "app files decide which apps start" `Quick
            test_app_files_decide_which_apps_start
      ; test_case "a thread reply is a turn only in a joined thread" `Quick
            test_a_thread_reply_is_a_turn_only_in_a_joined_thread
      ; test_case "a reply to another app's bot is ambient" `Quick
            test_a_reply_to_another_apps_bot_is_ambient
      ; test_case "a dropped mention still joins its thread" `Quick
            test_a_dropped_mention_still_joins_its_thread
      ; test_case "a joined thread is read back from the attention log" `Quick
            test_a_joined_thread_is_read_back_from_the_attention_log
      ; test_case "a reaction being read holds up no message" `Quick test_a_reaction_being_read_holds_up_no_message
      ; test_case "a stop waits for a bounded identity read" `Quick
            test_a_stop_waits_for_identity_without_blocking_messages
      ; test_case "socket shutdown cancels a pending stop" `Quick
            test_socket_shutdown_cancels_a_pending_stop
      ; test_case "a reaction's failed ACK leaves the gateway running" `Quick test_a_reactions_failed_ack_leaves_the_gateway_running
      ; test_case "a missing author name is not replaced by the id" `Quick
            test_a_missing_author_name_is_not_replaced_by_the_id
      ; test_case "a name seen once is remembered" `Quick
            test_a_name_seen_once_is_remembered
      ; test_case "a channel name belongs to the receiving workspace" `Quick
            test_a_channel_name_belongs_to_the_receiving_workspace
      ; test_case "only granted directories are read at open" `Quick
            test_only_granted_directories_are_read_at_open
      ; test_case "own bot mention reads as its Keeper" `Quick
            test_own_bot_mention_reads_as_its_keeper
      ; test_case "a DM reaches the app's Keeper" `Quick
            test_a_direct_message_reaches_the_apps_keeper
      ; test_case "a DM recovered from the ambient lane stays a DM" `Quick
            test_a_recovered_direct_message_stays_a_direct_message
      ; test_case "a DM's turn posts back into its DM" `Quick
            test_a_dms_turn_posts_back_into_its_dm
      ; test_case "a Keeper's own app posts by id and refuses names" `Quick
            test_own_app_keeper_posts_by_id_and_refuses_names
      ] )
  ]
