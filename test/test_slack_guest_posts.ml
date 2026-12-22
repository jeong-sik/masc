(* What a Keeper writes itself into a Slack conversation (RFC
   connector-requests-and-human-approval §3.5), on a real zone where
   one writer is the Keeper's guest and another is a person it answers. The
   guest's conversation takes no post, no thread title and no question, a turn
   woken from it is not told to post there, and a post to somewhere else does
   not end the guest's turn. The same call in the other's conversation goes on
   to the Gate, which holds every one for the operator, so nothing is ever
   sent. No network. *)

open Alcotest
open Masc
module F = Masc_test_rbac_fixture
module Route = Keeper_continuation_channel
module Tool = Keeper_tool_in_process_runtime

let keeper_name = "luna"
let team = "T0TEAM1"
let app_id = "A0LUNA1"
let guest = "U0GUEST1"
let admin = "U0ADMIN1"
let room = "C0ROOM1"
let thread = "1710000000.000100"
let another_thread = "1710000000.000200"

let get = function
  | Ok value -> value
  | Error _ -> fail "a fixture value was refused"
;;

let require to_string = function
  | Ok value -> value
  | Error error -> fail (to_string error)
;;

(* ---- the two writers ---- *)

let client_id = "fixture-client.slack"
let nonce = "nonce-of-this-link"
let token_now_s = 1_797_206_400

(* A link names the account an ID token proves. *)
let link (fx : F.t) ~person ~account =
  let claims =
    [ "iss", `String Oidc_slack.issuer
    ; "aud", `String client_id
    ; "nonce", `String nonce
    ; "iat", `Int token_now_s
    ; "exp", `Int (token_now_s + 3600)
    ; "https://slack.com/team_id", `String team
    ; "https://slack.com/user_id", `String account
    ]
  in
  let now =
    match Ptime.of_float_s (Float.of_int token_now_s) with
    | Some now -> now
    | None -> fail "the clock left the range of Ptime"
  in
  let identity =
    Oidc_slack.verify ~jwks:(Slack_id_token_fixture.jwks ()) ~now ~client_id ~nonce
      (Slack_id_token_fixture.sign claims)
    |> require Oidc_slack.error_to_string
  in
  Authz_slack_link.link fx.zone ~person
    ~draw:(fun () -> "link-" ^ String.lowercase_ascii account)
    (Slack_account.of_id_token identity)
;;

let grant (fx : F.t) =
  let subject =
    Authz_slack_guest_event.By_code
      { owner_link = F.slack_owner_link fx ~keeper:keeper_name
      ; team_id = get (Authz_types.Slack_team_id.of_string team)
      ; slack_user_id = get (Authz_types.Slack_user_id.of_string guest)
      }
  in
  Authz_slack_guest.grant fx.zone ~author:fx.admin_user_id
    ~engine_name:(get (Authz_types.Engine_name.of_string keeper_name))
    ~subject ~draw:(fun () -> "grant-guest")
  |> require Authz_slack_guest.error_to_string
;;

(* ---- the Keeper ---- *)

(* Keep the registration that admitted each writer even after a revocation. *)
type writer = { user_id : string; registration : string }

let writer (fx : F.t) user_id =
  let _, registration =
    Slack_sender_access.decide_with_registration
      (Runtime_account_access.Multi_account_zone fx.zone)
      ~keeper:keeper_name ~sender_team_id:(Some team) ~sender_user_id:user_id
      ~place:(Direct_message (Some team))
  in
  match registration with
  | Some registration -> { user_id; registration }
  | None -> fail "the fixture writer was not admitted"
;;

type keeper =
  { config : Workspace.config
  ; meta : Keeper_meta_contract.keeper_meta
  ; fx : F.t
  ; owner : writer
  ; guest : writer
  ; let_in : Authz_types.Slack_guest_grant_id.t  (* The grant of the guest. *)
  }

(* The Keeper's Slack app is open without Slack, and the Gate holds every
   outward call. *)
let with_calls_held config f =
  let previous = Env_config_slack.connector_state () in
  let clear () =
    Slack_apps.set_keeper_apps ~folder_problems:[] [];
    Keeper_approval_queue.For_testing.reset_runtime_state ()
  in
  clear ();
  Fun.protect ~finally:(fun () -> clear (); Env_config_slack.configure_connector previous) (fun () ->
    Env_config_slack.configure_connector Env_config_slack.Enabled;
    (match Keeper_approval_queue.install_persistence ~base_path:config.Workspace.base_path with
     | Ok _ -> ()
     | Error _ -> fail "the approval queue did not open");
    (match Keeper_gate_mode.set config ~actor:"test" Keeper_gate_mode.Manual with
     | Ok _ -> ()
     | Error detail -> fail detail);
    Slack_apps.set_keeper_apps ~folder_problems:[]
      [ keeper_name, Slack_apps.Starting { bot_token = "test-bot-token" } ];
    let bot : Slack_app.bot_identity =
      { bot_user_id = "U0LUNABOT"; team_id = team; bot_app_id = app_id; bot_name = None
      ; team_name = None }
    in
    match Slack_apps.claim_keeper_hello ~keeper_name ~bot ~app_id:(Some bot.bot_app_id) with
    | Ok () -> f ()
    | Error _ -> fail "the fixture's Slack app did not open")
;;

let with_keeper f =
  let base_path = Filename.temp_dir "slack-guest-posts" "" in
  Fun.protect
    ~finally:(fun () ->
      Fs_compat.clear_fs ();
      Fs_compat.remove_tree base_path)
    (fun () ->
      Eio_main.run
      @@ fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      F.with_fixture ~base_path ~operator_keepers:[ keeper_name ]
      @@ fun fx ->
      let (_ : Authz_types.Slack_link_id.t) =
        F.register_slack_owner fx ~keeper:keeper_name ~owner:fx.admin_user_id
          ~team ~user:admin ~app_id
      in
      let let_in = grant fx in
      let config = Workspace.default_config base_path in
      let (_ : string) = Workspace.init config ~agent_name:(Some "test-operator") in
      let meta =
        Masc_test_deps.meta_of_json_fixture
          (`Assoc [ "name", `String keeper_name; "activation_mode", `String "manual" ])
        |> require Fun.id
      in
      Keeper_meta_store.replace_snapshot config meta |> require Fun.id;
      let (_ : Keeper_registry.registry_entry) =
        Keeper_registry.register_offline ~base_path keeper_name meta
      in
      Fun.protect
        ~finally:(fun () -> Keeper_registry.For_testing.unregister ~base_path keeper_name)
        (fun () -> with_calls_held config (fun () ->
          f { config; meta; fx; let_in; owner = writer fx admin; guest = writer fx guest })))
;;

(* ---- where they talk ---- *)

let bind registration route =
  Route.with_slack_registration (require Fun.id route) registration |> require Fun.id
;;

let direct_message { user_id; registration } =
  Route.slack_direct_message ~sender_team_id:(Some team) ~direct_messages_team_id:team
    ~team_id:(Some team) ~channel_id:("D" ^ user_id) ~thread_ts:(Some thread) ~user_id
  |> bind registration
;;

let in_the_room { user_id; registration } =
  Route.slack ~sender_team_id:(Some team) ~team_id:(Some team) ~channel_id:room
    ~thread_ts:(Some thread) ~user_id
  |> bind registration
;;

(* A channel message that did not call the Keeper: its route names no workspace
   of the writer. *)
let overheard { user_id; registration } =
  Route.slack ~sender_team_id:None ~team_id:(Some team) ~channel_id:room
    ~thread_ts:(Some thread) ~user_id
  |> bind registration
;;

(* ---- what the Keeper calls ---- *)

let publication_recovery : Keeper_publication_recovery_availability.turn_context =
  { provider = Keeper_publication_recovery_availability.non_runtime_provider; keeper_name }
;;

let refused = "refused"
let held = "held for the operator"

let ended (execution : Keeper_tool_execution.t) =
  match execution.disposition with
  | Tool_result.Deferred () -> held
  | Tool_result.Completed () -> "sent"
  | Tool_result.Failed _ ->
    (match execution.failure_effect_disposition with
     | Tool_result.Proven_pre_effect -> refused
     | Tool_result.Proven_post_effect | Tool_result.Effect_outcome_unknown -> "may have been sent")
;;

let strings fields = List.map (fun (name, value) -> name, `String value) fields

let post ?(to_ = []) keeper conversation =
  Tool.handle_surface_post_with_outcome ~config:keeper.config ~meta:keeper.meta
    ~continuation_channel:conversation
    ~args:(`Assoc (strings ([ "surface", "slack"; "content", "hello" ] @ to_)))
    ()
  |> ended
;;

let thread_session keeper conversation fields =
  Tool.handle_surface_slack_session_with_outcome ~config:keeper.config ~meta:keeper.meta
    ~continuation_channel:conversation ~args:(`Assoc (strings fields)) ()
  |> ended
;;

(* [masc_ask] as a turn of this conversation calls it: what became of the post
   that shows the question there. The question is on record either way. *)
let question_shown keeper conversation =
  let ask =
    Keeper_tools_agent_core_handler.make_keeper_tool_handler ~principal:None
      ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
      ~name:"masc_ask" ~input_schema:Tool_schemas_operator_surface.ask.Masc_domain.input_schema
      ~config:keeper.config ~meta:keeper.meta ~publication_recovery
      ~ctx_snapshot:(Keeper_context_runtime.create ~eio:false ~system_prompt:"Ask fixture")
      ~keeper_turn_id:(fun () -> Some 1)
      ~source_context:(fun () -> None)
      ~continuation_channel:conversation ()
  in
  let question =
    `Assoc
      [ "header", `String "lunch"
      ; "prompt", `String "Lunch now?"
      ; "mode", `String "single"
      ; "choices", `List [ `Assoc (strings [ "label", "yes" ]); `Assoc (strings [ "label", "no" ]) ]
      ]
  in
  let result = ask (`Assoc [ "questions", `List [ question ] ]) in
  check bool "the question is recorded" true (Tool_result.is_success result);
  Yojson.Safe.Util.(
    Tool_result.message result
    |> Yojson.Safe.from_string
    |> member "slack_post"
    |> member "state"
    |> to_string)
;;

let post_tool tools =
  match
    List.find_opt
      (fun (tool : Agent_core.Tool.t) -> String.equal tool.schema.name "keeper_surface_post")
      tools
  with
  | Some tool -> tool
  | None -> fail "the turn has no post tool"
;;

let tell_the_operator tools =
  let words = strings [ "surface", "dashboard"; "content", "Someone asks for you." ] in
  match Agent_core.Tool.execute (post_tool tools) (`Assoc words) with
  | Ok _ -> ()
  | Error error -> fail error.Agent_core.Types.message
;;

(* A post to somewhere else that the operator let through, and that went out
   while the turn waited: what the turn finds when it goes on. *)
let sent_while_it_waited keeper ~content conversation =
  let base_path = keeper.config.base_path in
  let tool_name = "connector_post" in
  let input =
    `Assoc
      (strings [ "connector", "discord"; "channel_id", "D-elsewhere"; "content", content ]
       @ [ "mention_user_ids", `List [] ])
  in
  let submission =
    Keeper_approval_queue.submit_pending ~origin:Keeper_approval_origin.unavailable ~keeper_name
      ~tool_name ~call_summary:None ~input ~base_path ()
    |> require Keeper_approval_queue_result.storage_error_to_string
  in
  let id = submission.approval_id in
  (match
     Keeper_approval_queue.resolve_with_policy ~base_path ~id
       ~decision:Keeper_approval_queue_rules_types.Decision.Approve
       ~source:Keeper_approval_queue_rules_types.Human_operator ()
   with
   | Ok _ -> ()
   | Error error -> fail (Keeper_approval_queue.resolve_error_to_string error));
  (match
     Keeper_approval_queue.consume_approved_resolution ~base_path ~id ~keeper_name ~tool_name
       ~input
     |> require Keeper_approval_queue_result.grant_error_to_string
   with
   | Keeper_approval_queue_result.Consumption_committed _ -> ()
   | Keeper_approval_queue_result.Consumption_already_committed
   | Keeper_approval_queue_result.Consumption_not_matching -> fail "the approval was not used once");
  let artifact_ref =
    Tool_blob_store.put_durable
      (Tool_blob_store.create ~base_path)
      ~bytes:(Keeper_surface_post.ok_json ~surface:"discord" ())
      ~mime:"application/json"
  in
  (match
     Keeper_approval_queue.record_consumed_resolution_replay ~base_path ~id
       ~outcome:
         (Keeper_approval_queue_result.Replay_applied { artifact_ref; retained_artifacts = [] })
   with
   | Ok _ -> ()
   | Error error -> fail (Keeper_approval_queue_result.grant_error_to_string error));
  Keeper_hitl_resolution_batch.singleton
    { Keeper_event_queue.approval_id = id
    ; decision = Keeper_event_queue.Hitl_approved
    ; channel = conversation
    }
;;

(* Whether a turn of this conversation is over once [work] has used its tools.
   Agent Core reads the post tool's contract, and the host the state. *)
let over ?hitl_resolutions keeper conversation work =
  let bundle =
    Keeper_tools_agent_core_bundle.For_testing.make_tool_bundle ~config:keeper.config
      ~meta:keeper.meta ~publication_recovery
      ~ctx_snapshot:(Keeper_context_runtime.create ~eio:false ~system_prompt:"Post fixture")
      ~continuation_channel:conversation ?hitl_resolutions
      ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
      ()
  in
  Fun.protect ~finally:bundle.cleanup (fun () ->
    work bundle.tools;
    let by_contract =
      match Agent_core.Tool.completion (post_tool bundle.tools) with
      | Agent_core.Tool_contract.Terminal_after_success _ -> true
      | Agent_core.Tool_contract.Continue_after_success -> false
    in
    let by_state =
      match bundle.terminal_effect_state () with
      | Keeper_tools_agent_core.Terminal_effect_open -> false
      | Keeper_tools_agent_core.Terminal_effect_completed
          (Keeper_tool_execution.Surface_post_completed _) -> true
      | Keeper_tools_agent_core.Terminal_effect_completed
          (Keeper_tool_execution.Receipt_wait_requested _)
      | Keeper_tools_agent_core.Deferred_tool_result
      | Keeper_tools_agent_core.External_effect_deferred
      | Keeper_tools_agent_core.Terminal_effect_failed _ -> fail "the post did not go out"
    in
    check bool "the contract and the state agree" by_contract by_state;
    by_state)
;;

(* ---- the cases ---- *)

(* The channel the guest writes in counts whole, whichever thread the call
   names. Another channel is outside the conversation. *)
let a_guest_s_conversation_takes_no_post () =
  with_keeper (fun keeper ->
    let case where ~at ?(to_ = []) to_the_guest =
      check string (where ^ ", to the guest") to_the_guest (post ~to_ keeper (at keeper.guest));
      check string (where ^ ", to the person it answers") held (post ~to_ keeper (at keeper.owner))
    in
    case "a direct message" ~at:direct_message refused;
    case "another thread of the direct message" ~at:direct_message
      ~to_:[ "thread_ts", another_thread ] refused;
    case "a thread of a channel" ~at:in_the_room refused;
    case "the same thread, named" ~at:in_the_room
      ~to_:[ "channel_id", room; "thread_ts", thread ] refused;
    case "another thread of the channel" ~at:in_the_room ~to_:[ "thread_ts", another_thread ]
      refused;
    case "another channel" ~at:direct_message ~to_:[ "channel_id", "C0ELSE1" ] held)
;;

let nor_a_thread_title () =
  with_keeper (fun keeper ->
    let title = [ "action", "rename"; "title", "Lunch plans" ] in
    check string "a title the guest would read" refused
      (thread_session keeper (direct_message keeper.guest) title);
    check string "one the person it answers reads" held
      (thread_session keeper (direct_message keeper.owner) title);
    check string "closing the guest's thread writes nothing" held
      (thread_session keeper (direct_message keeper.guest) [ "action", "close" ]))
;;

let nor_a_question () =
  with_keeper (fun keeper ->
    ignore (Masc_test_deps.init_unified_tool_registry ());
    let open_questions () =
      Keeper_ask_store.open_ask_count ~base_path:keeper.config.base_path ~keeper_name
    in
    check string "the guest is not shown it" "not_posted"
      (question_shown keeper (direct_message keeper.guest));
    check int "the operator has it to answer" 1 (open_questions ());
    check string "the person it answers is, once the operator lets the post go"
      "waiting_for_approval"
      (question_shown keeper (direct_message keeper.owner));
    check int "and the operator has both" 2 (open_questions ()))
;;

let told_to_post_there conversation =
  Keeper_wake_reply_delivery.render
    ~origin_channel:(Some (Keeper_wake_reply_delivery.origin ~keeper_name conversation))
  |> Astring.String.is_infix ~affix:"keeper_surface_post"
;;

let a_turn_woken_from_there_is_not_told_to_post () =
  with_keeper (fun keeper ->
    check bool "a guest's conversation" false (told_to_post_there (direct_message keeper.guest));
    check bool "that of the person it answers" true (told_to_post_there (direct_message keeper.owner));
    Authz_slack_guest.revoke keeper.fx.zone ~author:keeper.fx.admin_user_id keeper.let_in
    |> require Authz_slack_guest.error_to_string;
    check bool "a guest let out since" false (told_to_post_there (direct_message keeper.guest));
    check string "who is not written to either" refused (post keeper (direct_message keeper.guest)))
;;

(* The message wakes a turn whose only way to answer is a post. No guest is
   there: a guest's message always names the account that lets them in. *)
let a_message_overheard_in_a_channel_is_answered_by_a_post () =
  with_keeper (fun keeper ->
    check string "a post in its thread" held (post keeper (overheard keeper.owner));
    check bool "which the turn is told of" true (told_to_post_there (overheard keeper.owner)))
;;

(* Two writers' registrations never give a wake a shared destination, even
   in the same thread. Two rows of the same writer retain that writer's limits. *)
let a_turn_woken_by_a_guest_s_work_and_another_s_posts_nothing_there () =
  with_keeper (fun keeper ->
    let answered channel = Keeper_event_queue.Ask_answered { ask_id = "ask-1"; channel } in
    let heard = Keeper_event_queue.Connector_attention { event_id = "heard-1"; channel = overheard keeper.owner } in
    let case what woken_by outcome =
      match
        Keeper_unified_turn.continuation_channel_of_wake ~keeper_name
          (Keeper_registry.Woken woken_by)
      with
      | None -> check (option string) what outcome None
      | Some conversation ->
        check (option string) what outcome (Some (post keeper conversation));
        check bool (what ^ ": the turn is told so") (outcome = Some held) (told_to_post_there conversation)
    in
    case "the guest's, then a message overheard" [ answered (in_the_room keeper.guest); heard ] None;
    case "a message overheard, then the guest's" [ heard; answered (in_the_room keeper.guest) ] None;
    case "the guest's, then the person's it answers"
      [ answered (in_the_room keeper.guest); answered (in_the_room keeper.owner) ] None;
    case "only the guest" [ answered (in_the_room keeper.guest) ] (Some refused);
    case "none of them the guest's" [ answered (in_the_room keeper.owner); heard ] (Some held))
;;

(* A post elsewhere cannot replace the guest's reply on the answer cable.
   A direct post may itself complete an owner's request. *)
let a_post_to_somewhere_else_does_not_end_a_guest_s_turn () =
  with_keeper (fun keeper ->
    let case who conversation ends =
      check bool (who ^ ": the post goes out at once") ends
        (over keeper conversation tell_the_operator);
      check bool (who ^ ": it went out while the turn waited") ends
        (over keeper conversation ignore
           ~hitl_resolutions:(sent_while_it_waited keeper ~content:who conversation))
    in
    case "a guest" (direct_message keeper.guest) false;
    case "the person it answers" (direct_message keeper.owner) true)
;;

(* A record the read-only log does not take stops the log, and the zone answers
   for no one until the process starts again. The superuser writes whatever the
   mode is. *)
let nobody_is_written_to_while_the_zone_cannot_be_read () =
  if Unix.geteuid () = 0 then skip ();
  with_keeper (fun keeper ->
    let log = keeper.fx.log_path in
    Unix.chmod log 0o400;
    Fun.protect
      ~finally:(fun () -> Unix.chmod log 0o600)
      (fun () ->
        match link keeper.fx ~person:keeper.fx.player_user_id ~account:"U0PLAYER1" with
        | Ok (_ : Authz_types.Slack_link_id.t) -> fail "the read-only log took the link"
        | Error (_ : Authz_slack_link.error) -> ());
    check string "the person it answered" refused (post keeper (direct_message keeper.owner));
    check bool "nor is a turn told to" false (told_to_post_there (direct_message keeper.owner)))
;;

let () =
  run "slack_guest_posts"
    [ ( "conversation"
      , [ test_case "a guest's conversation takes no post" `Quick
            a_guest_s_conversation_takes_no_post
        ; test_case "nor a thread title" `Quick nor_a_thread_title
        ; test_case "nor a question" `Quick nor_a_question
        ; test_case "a turn woken from there is not told to post" `Quick
            a_turn_woken_from_there_is_not_told_to_post
        ; test_case "a message overheard in a channel is answered by a post" `Quick
            a_message_overheard_in_a_channel_is_answered_by_a_post
        ; test_case "a turn woken by a guest's work and another's posts nothing there" `Quick
            a_turn_woken_by_a_guest_s_work_and_another_s_posts_nothing_there
        ; test_case "a post to somewhere else does not end a guest's turn" `Quick
            a_post_to_somewhere_else_does_not_end_a_guest_s_turn
        ; test_case "nobody is written to while the zone cannot be read" `Quick
            nobody_is_written_to_while_the_zone_cannot_be_read
        ] )
    ]
;;
