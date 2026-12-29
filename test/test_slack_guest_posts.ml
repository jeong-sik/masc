(* What a Keeper writes itself into a Slack conversation, on a real zone where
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

let grant ?(id = "grant-guest") (fx : F.t) =
  let subject =
    Authz_slack_guest_event.By_code
      { owner_link = F.slack_owner_link fx ~keeper:keeper_name
      ; team_id = get (Authz_types.Slack_team_id.of_string team)
      ; slack_user_id = get (Authz_types.Slack_user_id.of_string guest)
      }
  in
  Authz_slack_guest.grant fx.zone ~author:fx.admin_user_id
    ~engine_name:(get (Authz_types.Engine_name.of_string keeper_name))
    ~subject ~draw:(fun () -> id)
  |> require Authz_write.error_to_string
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
  ; owner_link : Authz_types.Slack_link_id.t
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

let with_keeper_clock f =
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
      let owner_link =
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
          f (Eio.Stdenv.clock env)
            { config; meta; fx; let_in; owner_link; owner = writer fx admin; guest = writer fx guest })))
;;

let with_keeper f = with_keeper_clock (fun _ keeper -> f keeper)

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

(* The answer cable is asked right before a text goes, and no text here gets
   past the Gate. *)
let release_post _ ~draft:_ = fail "a post that was not going out asked its answer cable"

let post ?(to_ = []) keeper conversation =
  Keeper_surface_post_tool.surface_post_with_outcome ~config:keeper.config ~meta:keeper.meta ~release_post
    ~continuation_channel:conversation
    ~args:(`Assoc (strings ([ "surface", "slack"; "content", "hello" ] @ to_)))
    ()
  |> ended
;;

let thread_session keeper conversation fields =
  Keeper_surface_slack_session_tool.handle_surface_slack_session_with_outcome ~config:keeper.config ~meta:keeper.meta
    ~release_post ~continuation_channel:conversation ~args:(`Assoc (strings fields)) ()
  |> ended
;;

(* [masc_ask] as a turn of this conversation calls it: what became of the post
   that shows the question there. The question is on record either way. *)
let question_shown keeper conversation =
  let ask =
    Keeper_tools_agent_core_handler.make_keeper_tool_handler ~principal:None ~release_post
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

(* Tool approval is asked on the dashboard, independently of which messages
   may leave for Slack. Settle from the publication callback, when the exact
   wait is visible, or let it time out without a wall-clock delay. *)
module Waits = Keeper_tool_approval_registry
module Late = Keeper_late_approval
module Approval = Keeper_tool_approval_gate

let approval ~clock ~late_approvals keeper conversation ~answer =
  let registry = Waits.create () in
  let base_path = keeper.config.base_path in
  let settlement = ref None in
  let publish = function
    | Keeper_chat_events.Tool_approval_requested { tool_call_id; approval_id; _ } ->
      let waiting = Waits.pending ~base_path registry in
      Option.iter
        (fun (decision, expected) ->
          let settle person =
            Waits.settle_reviewed ~base_path ~reviewer:(Outside_text_laws.Masc_person person)
              ~claim:(fun () -> true) registry ~keeper_name ~tool_call_id ~approval_id decision
          in
          check bool "another account cannot use the owner's question" true
            (settle keeper.fx.worker_user_id = Waits.Reviewer_unauthorized);
          check bool "the dashboard checks the original invitation" true
            (settle keeper.fx.admin_user_id = expected))
        (answer ~waiting ~approval_id)
    | Keeper_chat_events.Tool_approval_settled { outcome; _ } -> settlement := Some outcome
    | _ -> ()
  in
  let gate =
    Approval.create ~occurrence_for:(Fun.const None) ~origin:(Approval.origin_of_channel ~keeper_name conversation)
      ~registry ~late_approvals ~publish ~redact_text:Fun.id ~clock ~base_path ~keeper_name
      ~timeout_sec:(fun () -> Some 0.)
  in
  let invocation =
    Agent_core.Tool_contract.Invocation.create ~tool_use_id:"guest-call" ~turn:1
      ~schedule:{ planned_index = 0; batch_index = 0; batch_size = 1; execution_mode = Serial }
      ~completion:Continue_after_success
  in
  let result =
    gate.tool_approval
      { invocation; prompt = { question = "Proceed?"; because = "operator review" }
      ; tool_name = "Write"; input = `Assoc [ "path", `String "report" ] }
  in
  check int "no orphaned wait" 0 (List.length (Waits.pending ~base_path registry));
  result, !settlement
;;

let replace_guest keeper =
  Authz_slack_guest.revoke keeper.fx.zone ~author:keeper.fx.admin_user_id keeper.let_in
  |> require Authz_write.error_to_string;
  ignore (grant ~id:"replacement-grant" keeper.fx);
  direct_message (writer keeper.fx guest)
;;

let dashboard_approval_does_not_grant_slack_posts () =
  with_keeper_clock (fun clock keeper ->
    let conversation = direct_message keeper.guest in
    let ask = approval ~clock ~late_approvals:(Late.create ()) keeper conversation in
    let result = ask ~answer:(fun ~waiting ~approval_id:_ ->
      check int "a guest's request is visible to the Admin" 1 (List.length waiting);
      Some (Waits.Approve, Waits.Settled))
    in
    check bool "the approved call may run" true
      (result = (Agent_core.Hooks.Approved, Some Keeper_chat_events.Answered_approve));
    check bool "no approval details to the guest" false
      (Slack_sender_access.may_post_approval (Runtime_account_access.Multi_account_zone keeper.fx.zone)
         ~keeper:keeper_name ~app_workspace:(Some team) conversation);
    check string "the tool cannot post directly to the guest" refused (post keeper conversation);
    let result = ask ~answer:(fun ~waiting:_ ~approval_id:_ ->
      ignore (replace_guest keeper);
      Some (Waits.Approve, Waits.Question_obsolete))
    in
    check bool "rejoining while the Admin decides cancels the original approval" true
      (result = (Agent_core.Hooks.Denied, Some Keeper_chat_events.Cancelled));
    let result = ask ~answer:(fun ~waiting:_ ~approval_id:_ -> fail "stale route was published") in
    check bool "the original turn cannot ask again" true (result = (Agent_core.Hooks.Denied, None)))
;;

let with_late_guest_approval f =
  with_keeper_clock (fun clock keeper ->
    let late_approvals = Late.create () in
    let ask = approval ~clock ~late_approvals keeper in
    let original = direct_message keeper.guest in
    let timed_out = ref None in
    let result = ask original ~answer:(fun ~waiting:_ ~approval_id ->
      timed_out := Some approval_id;
      None)
    in
    check bool "the first call timed out" true
      (result = (Agent_core.Hooks.Timed_out, Some Keeper_chat_events.Timed_out));
    let approval_id = match !timed_out with Some id -> id | None -> fail "missing question" in
    let remember person =
      Late.remember_late late_approvals ~now:(Eio.Time.now clock)
        ~reviewer:(Outside_text_laws.Masc_person person)
        ~base_path:keeper.config.base_path ~keeper_name ~tool_call_id:"guest-call"
        ~approval_id ~actor:(Authz_types.User_id.to_string person) Waits.Approve ()
    in
    check bool "a non-owner cannot spend the expired question" true
      (remember keeper.fx.worker_user_id = Late.Reviewer_unauthorized);
    (match remember keeper.fx.admin_user_id with
     | Late.Remembered _ -> ()
     | Late.Reviewer_unauthorized -> fail "the registered owner was refused"
     | Late.Review_pending -> fail "the owner's registration is verified"
     | Late.No_matching_ask -> fail "the owner answered a known question");
    f keeper ask original)
;;

let guest_late_approval_cannot_follow_a_new_invitation () =
  with_late_guest_approval (fun keeper ask original ->
    let replacement = replace_guest keeper in
    let result = ask original ~answer:(fun ~waiting:_ ~approval_id:_ -> fail "stale retry") in
    check bool "the previous grant cannot spend the approval" true
      (result = (Agent_core.Hooks.Denied, None));
    let result = ask replacement ~answer:(fun ~waiting ~approval_id:_ ->
      check int "the identical call on the new grant needs its own approval" 1 (List.length waiting);
      Some (Waits.Deny, Waits.Settled))
    in
    check bool "the new decision wins" true
      (result = (Agent_core.Hooks.Denied, Some Keeper_chat_events.Answered_deny)))
;;

let guest_late_approval_rechecks_the_grant_on_retry () =
  with_late_guest_approval (fun keeper ask original ->
    let result = ask original ~answer:(fun ~waiting ~approval_id:_ ->
      check int "using a remembered answer opens no new wait" 0 (List.length waiting);
      ignore (replace_guest keeper);
      None)
    in
    check bool "revocation while publishing the retry cancels the effect" true
      (result = (Agent_core.Hooks.Denied,
                 Some (Keeper_chat_events.Stopped_after_approval (Stored_answer, Recheck_denied)))))
;;

(* The external effect Gate is independent from the tool question above.
   Exercise the real durable queue, with only the Slack transport replaced. *)
let resolve_post ?(source = Keeper_approval_queue_rules_types.Human_operator)
      ?reviewer keeper route =
  let base_path = keeper.config.base_path in
  Keeper_approval_queue.For_testing.reset_runtime_state ();
  ignore (Keeper_approval_queue.install_persistence ~base_path
          |> require Keeper_approval_queue_result.install_error_to_string);
  let pending =
    match Keeper_approval_queue.list_pending_entries_for_workspace ~base_path with
    | Ok [ entry ] -> entry
    | Ok _ | Error _ -> fail "expected one pending post"
  in
  check bool "the request kept the original grant" true
    (Route.same_route route pending.continuation_channel);
  let created_by = Option.value reviewer ~default:keeper.fx.admin_user_id |> Authz_types.User_id.to_string in
  let id = pending.id in
  ignore
    (Keeper_approval_queue.resolve_with_policy ~base_path ~id ~source ~created_by
       ~decision:Keeper_approval_queue_rules_types.Decision.Approve ()
     |> require Keeper_approval_queue.resolve_error_to_string);
  let post = Keeper_connector_post_replay.connector_post_replay_of_gate_input pending.input |> require Fun.id in
  let grant () =
    match Keeper_gate.cycle_grant_of_resolution { approval_id = id; decision = Hitl_approved; channel = route } with
    | Some grant -> grant
    | None -> fail "the approval has no grant"
  in
  let sent = ref [] in
  let replay ?(origin = route) ?(change = Fun.id) () =
    Keeper_surface_post_send.For_testing.replay_connector_post_with_senders ~config:keeper.config ~meta:keeper.meta
      ~continuation_channel:origin ~gate_grant:(grant ())
      ~slack_send:(fun ~thread_ts:_ ~channel ~content ~blocks:_ ~mention_user_ids:_ ->
        sent := (channel, content) :: !sent;
        Ok (Some thread))
      (change post)
    |> ended
  in
  replay, sent
;;

let reviewed_post ?source ?reviewer keeper =
  let route = direct_message keeper.guest in
  check string "another channel needs a Gate decision" held
    (post ~to_:[ "channel_id", "C0ELSE1" ] keeper route);
  resolve_post ?source ?reviewer keeper route
;;

let even_an_approved_post_cannot_replace_the_guest_answer () =
  with_keeper (fun keeper ->
    let route = direct_message keeper.guest in
    (* Simulate a request already held when the channel restriction came
       into effect. Its exact approved target is the guest's conversation. *)
    let input =
      Keeper_connector_post_replay.connector_post_gate_input ~connector:"slack"
        ~channel_id:("D" ^ keeper.guest.user_id) ~thread_ts:another_thread ~content:"hello"
        ~mention_user_ids:[] ~blocks:[] ()
    in
    ignore
      (Keeper_approval_queue.submit_pending ~origin:Keeper_approval_origin.unavailable
         ~keeper_name ~tool_name:Keeper_gate.connector_post_gate_operation ~input
         ~call_summary:None ~base_path:keeper.config.base_path ~continuation_channel:route ()
       |> require Keeper_approval_queue_result.storage_error_to_string);
    let replay, sent = resolve_post keeper route in
    check string "another thread in the guest's DM is still the guest's DM" refused (replay ());
    check int "a reviewed answer is still required" 0 (List.length !sent))
;;

let an_approved_guest_post_is_one_exact_effect () =
  with_keeper (fun keeper ->
    let replay, sent = reviewed_post keeper in
    check string "approved post" "sent" (replay ());
    ignore (Keeper_gate_mode.set keeper.config ~actor:"test" Keeper_gate_mode.Always_allow
            |> require Fun.id);
    check string "a duplicate wake cannot use standing permission" refused (replay ());
    check (list (pair string string)) "one exact delivery" [ "C0ELSE1", "hello" ] !sent)
;;

let stale_guest_posts_are_spent_without_sending () =
  let denied label ?source ?reviewer change =
    with_keeper (fun keeper ->
      let replay, sent = reviewed_post ?source ?reviewer:(Option.map (fun f -> f keeper.fx) reviewer) keeper in
      let origin = change keeper in
      check string label refused (replay ~origin ());
      check int "transport not reached" 0 (List.length !sent))
  in
  let original keeper = direct_message keeper.guest in
  denied "revoked before delivery" (fun keeper ->
    Authz_slack_guest.revoke keeper.fx.zone ~author:keeper.fx.admin_user_id keeper.let_in
    |> require Authz_write.error_to_string;
    original keeper);
  denied "same writer, another grant" replace_guest;
  denied "a wake cannot substitute its owner" (fun keeper -> direct_message keeper.owner);
  denied "the approver disconnected" (fun keeper ->
    ignore (get (Authz_slack_link.unlink keeper.fx.zone ~person:keeper.fx.admin_user_id keeper.owner_link));
    original keeper);
  denied "a different reviewer" ~reviewer:(fun fx -> fx.worker_user_id) original;
  denied "automated resolutions convey no human authority"
    ~source:Keeper_approval_queue_rules_types.Auto_judge original
;;

let a_reviewed_destination_cannot_be_swapped () =
  let denied label change =
    with_keeper (fun keeper ->
      let replay, sent = reviewed_post keeper in
      let change = function
        | Keeper_connector_post_replay.Replay_slack_post post ->
          let channel_id, content = change keeper in
          Keeper_connector_post_replay.Replay_slack_post { post with channel_id; content }
        | Replay_discord_post _ | Replay_discord_ask_post _ | Replay_native_post _ ->
          fail "expected an approved Slack post"
      in
      check string label refused (replay ~change ());
      check int "changed post not sent" 0 (List.length !sent))
  in
  denied "different target" (fun _ -> "C0OTHER1", "hello");
  denied "back into the guest's own conversation" (fun keeper -> "D" ^ keeper.guest.user_id, "hello");
  denied "unreviewed content" (fun _ -> "C0ELSE1", "changed")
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
    case "another channel" ~at:direct_message ~to_:[ "channel_id", "C0ELSE1" ] held;
    let lookup =
      Keeper_surface_post_tool.surface_post_with_outcome ~config:keeper.config ~meta:keeper.meta ~release_post
        ~continuation_channel:(direct_message keeper.guest)
        ~args:(`Assoc [ "surface", `String "slack"; "channel_id", `String "C0ELSE1"
                     ; "content", `String "hello"; "mention_user_ids", `List [ `String "U0SILENT" ] ])
        ()
    in
    check bool "a guest has no access to another channel's members" true
      (lookup.disposition = Tool_result.Failed Tool_result.Policy_rejection
       && lookup.failure_effect_disposition = Tool_result.Proven_pre_effect))
;;

(* [<@ID>] in the text of a post is a mention, as it is in an answer: the
   operator is shown who is called, and an id the channel's people cannot
   vouch for stops the post instead of going out as text. *)
let a_person_called_in_the_text_is_mentioned () =
  with_keeper (fun keeper ->
    let channel_id = "C0ELSE2" and colleague = "U0COLLEAGUE" in
    let post writer content =
      Keeper_surface_post_tool.surface_post_with_outcome ~config:keeper.config ~meta:keeper.meta
        ~release_post ~continuation_channel:(direct_message writer)
        ~args:(`Assoc (strings [ "surface", "slack"; "channel_id", channel_id; "content", content ]))
        ()
    in
    let waiting () =
      Keeper_approval_queue.list_pending_dashboard_json_for_workspace
        ~base_path:keeper.config.base_path
      |> require Keeper_approval_queue_result.storage_error_to_string
    in
    Fun.protect ~finally:Keeper_surface_post.For_testing.clear_observed_slack_channel_users
      (fun () ->
        Keeper_surface_post.For_testing.clear_observed_slack_channel_users ();
        Keeper_surface_post.record_observed_slack_channel_users ~keeper_name ~channel_id
          [ colleague ];
        let unknown = post keeper.guest "<@U0SILENT> 님, 확인해 주세요." in
        check bool "an id nobody can look up is not posted as text" true
          (unknown.disposition = Tool_result.Failed Tool_result.Policy_rejection
           && unknown.failure_effect_disposition = Tool_result.Proven_pre_effect);
        check int "nor sent for approval" 0 (List.length (waiting ()));
        let content = Printf.sprintf "<@%s> 님, 확인해 주세요." colleague in
        check string "a person of the channel" held (ended (post keeper.owner content));
        match waiting () with
        | [ entry ] ->
          let open Yojson.Safe.Util in
          let input = entry |> member "input" in
          check (list string) "the operator sees who is called" [ colleague ]
            (input |> member "mention_user_ids" |> to_list |> List.map to_string);
          check (list (pair string string)) "the message calls them where the text does"
            [ "markdown", content ]
            (input |> member "blocks" |> to_list
             |> List.map (fun block ->
               block |> member "type" |> to_string, block |> member "text" |> to_string))
        | other -> failf "expected one waiting post, got %d" (List.length other)))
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
    |> require Authz_write.error_to_string;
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
        | Error (_ : Authz_write.error) -> ());
    check string "the person it answered" refused (post keeper (direct_message keeper.owner));
    check bool "nor is a turn told to" false (told_to_post_there (direct_message keeper.owner)))
;;

let () =
  run "slack_guest_posts"
    [ ( "approval"
      , [ test_case "dashboard approval conveys no right to post or to outlive a grant" `Quick
            dashboard_approval_does_not_grant_slack_posts
        ; test_case "a new invitation cannot inherit a late approval" `Quick
            guest_late_approval_cannot_follow_a_new_invitation
        ; test_case "a remembered approval is rechecked on retry" `Quick
            guest_late_approval_rechecks_the_grant_on_retry
        ; test_case "the owner can approve one post elsewhere" `Quick
            an_approved_guest_post_is_one_exact_effect
        ; test_case "no direct post even when a guest-channel operation is approved" `Quick
            even_an_approved_post_cannot_replace_the_guest_answer
        ; test_case "original guest and reviewer are rechecked" `Quick
            stale_guest_posts_are_spent_without_sending
        ; test_case "the approval binds the exact post" `Quick
            a_reviewed_destination_cannot_be_swapped ] )
    ; ( "conversation"
      , [ test_case "a guest's conversation takes no post" `Quick
            a_guest_s_conversation_takes_no_post
        ; test_case "a person called in the text of a post is mentioned" `Quick
            a_person_called_in_the_text_is_mentioned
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
