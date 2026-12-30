open Alcotest
open Masc
open Test_server_slack_trigger_policy_fixture

module Gw = Slack_gateway_state

let test_viewing_context_metadata_and_observational_agent_events () =
  with_luna_app @@ fun env sw base ->
  let context_cache = Slack_context_cache.create ~max_entries:16 () in
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let seen_metadata = ref [] in
  let dispatch ~channel ~channel_user_id:_ ~channel_user_name:_
      ~channel_workspace_id:_ ~keeper_name ~idempotency_key ~metadata ~content:_ =
    seen_metadata := metadata :: !seen_metadata;
    queued_receipt ~channel ~keeper_name ~idempotency_key
  in
  let submit ev =
    Server_slack_event_intake.submit_event ~app:luna_app ~deliver:(fun () -> ())
      ~context_cache ingress
      ~dispatch_for_delivery:(fun _ -> dispatch)
      ~clock:(Eio.Stdenv.clock env) ~base_dir:base ev
  in
  let dm_with_context =
    Gw.Message_create
      { channel_id = "D777"; thread_ts = None; user_id = "U123"
      ; user_name = Some "operator"; text = "이 채널 봐줘"; blocks = Slack_block_text.none; ts = "1710000033.000001"
      ; parent_user_id = None; mentioned_user_ids = []
      ; mentions_bot = false; bot_id = None; files = []
      ; conversation = Some Gw.Direct_message; team_id = Some "T123"; sender_team_id = None
      ; context_entities =
          [ Gw.Channel_context { channel_id = "C999"; team_id = Some "T123" } ]
      }
  in
  expect_ingress (submit dm_with_context);
  (match !seen_metadata with
   | [ metadata ] ->
     check (option string) "viewing context propagated to slack metadata"
       (Some "channel:C999(team:T123)")
       (List.assoc_opt "slack.viewing_context" metadata);
     check (option string) "viewing context propagated to connector-neutral metadata"
       (Some "channel:C999(team:T123)")
       (List.assoc_opt "viewing_context" metadata);
     (match Gate_keeper_backend.surface_context_for_metadata ~channel:"slack" metadata with
      | Some surface_ctx ->
        (match Keeper_turn.surface_context_to_instructions surface_ctx with
         | Some text ->
           check bool "surface_context renders viewing context into Keeper instructions" true
             (let needle = "channel:C999(team:T123)" in
              let nlen = String.length needle in
              let hlen = String.length text in
              let rec scan i =
                if i + nlen > hlen then false
                else if String.sub text i nlen = needle then true
                else scan (i + 1)
              in
              scan 0)
         | None -> fail "expected Keeper_turn.surface_context_to_instructions output")
      | None -> fail "expected Gate_keeper_backend.surface_context_for_metadata output")
   | _ -> fail "expected one dispatch with viewing context");
  List.iter
    (fun (name, ev) ->
       match submit ev with
       | Ok (Gw.Intentionally_ignored Gw.Observational_event) -> ()
       | Ok _ | Error _ -> fail (name ^ " must be ACKed as Observational_event"))
    [ ( "app_home_opened"
      , Gw.App_home_opened
          { channel_id = "D777"; user_id = "U123"; tab = "messages"
          ; context_entities = []; team_id = Some "T123" } )
    ; ( "app_context_changed"
      , Gw.App_context_changed
          { user_id = None
          ; context_entities =
              [ Gw.Channel_context { channel_id = "C999"; team_id = Some "T123" } ]
          ; team_id = Some "T123" } )
    ; ( "agent_session_title_changed"
      , Gw.Agent_session_title_changed
          { channel_id = "D777"; thread_ts = "1710000033.000001"
          ; title = "채널 검토"; team_id = Some "T123" } )
    ]

let test_viewing_context_cache_populated_and_consulted_on_inbound () =
  with_luna_app @@ fun env sw base ->
  let context_cache = Slack_context_cache.create ~max_entries:16 () in
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let latest_metadata = ref None in
  let dispatch ~channel ~channel_user_id:_ ~channel_user_name:_
      ~channel_workspace_id:_ ~keeper_name ~idempotency_key ~metadata ~content:_ =
    latest_metadata := Some metadata;
    queued_receipt ~channel ~keeper_name ~idempotency_key
  in
  let submit ev =
    Server_slack_event_intake.submit_event ~app:luna_app ~deliver:(fun () -> ())
      ~context_cache ingress
      ~dispatch_for_delivery:(fun _ -> dispatch)
      ~clock:(Eio.Stdenv.clock env) ~base_dir:base ev
  in
  let expect_observed label ev =
    match submit ev with
    | Ok (Gw.Intentionally_ignored Gw.Observational_event) -> ()
    | Ok _ | Error _ -> fail (label ^ " must ACK as Observational_event")
  in
  let send_dm ~user_id ~ts ?(sender_team_id = Some "T123") ?(context_entities = []) () =
    latest_metadata := None;
    expect_ingress
      (submit
         (Gw.Message_create
            { channel_id = "D777"; thread_ts = None; user_id
            ; user_name = Some "operator"; text = "확인해줘"; blocks = Slack_block_text.none; ts
            ; parent_user_id = None; mentioned_user_ids = []
            ; mentions_bot = false; bot_id = None; files = []
            ; conversation = Some Gw.Direct_message; team_id = Some "T123"; sender_team_id
            ; context_entities
            }));
    match !latest_metadata with
    | Some metadata -> metadata
    | None -> fail "expected dispatch metadata"
  in
  expect_observed "unattributed app_context_changed"
    (Gw.App_context_changed
       { user_id = None
       ; context_entities = [ Gw.Channel_context { channel_id = "C111"; team_id = Some "T123" } ]
       ; team_id = Some "T123"
       });
  let m1 = send_dm ~user_id:"U123" ~ts:"1710000040.000001" () in
  check (option string) "unattributed viewing_context is omitted"
    None (List.assoc_opt "viewing_context" m1);
  check (option string) "unattributed slack.viewing_context is omitted"
    None (List.assoc_opt "slack.viewing_context" m1);
  expect_observed "app_home_opened updates per-user cache"
    (Gw.App_home_opened
       { channel_id = "D777"; user_id = "U123"; tab = "messages"
       ; context_entities = [ Gw.Channel_context { channel_id = "C222"; team_id = Some "T123" } ]
       ; team_id = Some "T123"
       });
  let m2 = send_dm ~user_id:"U123" ~ts:"1710000040.000002" () in
  check (option string) "matching user receives their own context"
    (Some "channel:C222(team:T123)") (List.assoc_opt "viewing_context" m2);
  expect_observed "app_home_opened on home tab preserves cached viewing context"
    (Gw.App_home_opened
       { channel_id = "D777"; user_id = "U123"; tab = "home"
       ; context_entities = []; team_id = Some "T123"
       });
  let m2_after_home = send_dm ~user_id:"U123" ~ts:"1710000040.000025" () in
  check (option string) "home tab with empty entities does not wipe user viewing_context"
    (Some "channel:C222(team:T123)") (List.assoc_opt "viewing_context" m2_after_home);
  latest_metadata := None;
  expect_ingress
    (submit
       (Gw.Message_create
          { channel_id = "C123"; thread_ts = None; user_id = "U123"
          ; user_name = Some "operator"; text = "공개 채널 질문"; blocks = Slack_block_text.none; ts = "1710000040.000026"
          ; parent_user_id = None; mentioned_user_ids = [ "UBOT" ]
          ; mentions_bot = true; bot_id = None; files = []
          ; conversation = Some Gw.Public_channel; team_id = Some "T123"; sender_team_id = None
          ; context_entities = []
          }));
  let pub_meta =
    match !latest_metadata with
    | Some metadata -> metadata
    | None -> fail "expected public channel dispatch metadata"
  in
  check (option string) "public channel message never inherits cached DM viewing_context"
    None (List.assoc_opt "viewing_context" pub_meta);
  check (option string) "public channel message never inherits cached slack.viewing_context"
    None (List.assoc_opt "slack.viewing_context" pub_meta);
  let m3 = send_dm ~user_id:"U999" ~ts:"1710000040.000003" () in
  check (option string) "another user has no viewing context"
    None (List.assoc_opt "viewing_context" m3);
  let other_team =
    send_dm ~user_id:"U123" ~sender_team_id:(Some "T456") ~ts:"1710000040.000027" ()
  in
  check (option string) "the app's workspace cannot substitute for the sender's"
    None (List.assoc_opt "viewing_context" other_team);
  let m4 =
    send_dm ~user_id:"U123" ~ts:"1710000040.000004"
      ~context_entities:[ Gw.Channel_context { channel_id = "C333"; team_id = Some "T123" } ]
      ()
  in
  check (option string) "explicit message context_entities overrides cache"
    (Some "channel:C333(team:T123)") (List.assoc_opt "viewing_context" m4);
  expect_observed "empty user app_context_changed clears user slot"
    (Gw.App_context_changed { user_id = Some "U123"; context_entities = []; team_id = Some "T123" });
  let m5 = send_dm ~user_id:"U123" ~ts:"1710000040.000005" () in
  check (option string) "cleared cache emits no viewing_context" None
    (List.assoc_opt "viewing_context" m5)

(* The continuation and the surface name the same channel and thread: the
   payload refuses a Slack operation whose two differ. *)
let queue_slack_work base ~keeper_name ~user_id ~id ~channel_id ~thread_ts ~continuation
    ~posted_at =
  let source =
    Keeper_chat_operation_payload.source_to_json ~submitted_by:"slack-user"
      ~thread_id:("keeper:" ^ keeper_name) ~continuation_channel:continuation
      ~surface:(Surface_ref.Slack
                  { team_id = Some "T123"; channel_id; channel_name = None
                  ; thread_ts = Some thread_ts })
      ~channel:"slack" ~channel_user_id:user_id ~channel_user_name:"operator"
      ~channel_workspace_id:"T123" ~conversation_id:None
      ~external_message_id:(Some posted_at) ~workspace_id:(Some "T123")
      ~extra_mentions:[] ~sender_keeper:None
      ~user_row_origin:Keeper_chat_store.Needs_append
    |> expect_value
  in
  let input =
    Keeper_chat_operation_payload.input_to_json ~message:"오늘 일정 알려줘"
      ~user_blocks:[] ~turn_instructions:None ~surface_context:None ~attachments:[]
  in
  let operation_id = Keeper_chat_operation.Operation_id.of_string id |> expect_value in
  Keeper_owner_registry.submit_operation ~base_path:base ~keeper_name ~operation_id
    ~source ~input
  |> Result.map_error Keeper_owner_registry.command_error_to_string
  |> expect_value |> ignore

let bind_control registration channel =
  Keeper_continuation_channel.with_slack_registration channel registration |> expect_value

(* The stop event names a user and the receiving team. Only users.info
   supplies the actor's own team, which can differ on Slack Connect. *)
let stop_directory ?(identify = Fun.id) team_id =
  Slack_user_directory.create ~success_ttl_sec:3600. ~failure_ttl_sec:300.
    ~fetch:(fun ~user_id ->
      Ok { Slack_rest_client.user_id = identify user_id; team_id; name = None
         ; display_name = None; real_name = None; is_bot = Some false; profile_bot_id = None })
    ~now:(fun () -> 0.) ()

let submit_stop ~clock ~base_dir ~ingress ~user_directory ~event_ts ~user_id ~app ~channel_id
    ~thread_ts ~team_id =
  Server_slack_event_intake.submit_event ~context_cache:(fresh_context_cache ()) ~app ?user_directory
    ~deliver:(fun () -> fail "a stop delivers nothing") ingress
    ~dispatch_for_delivery:(fun _ -> fun ~channel:_ ~channel_user_id:_
      ~channel_user_name:_ ~channel_workspace_id:_ ~keeper_name:_
      ~idempotency_key:_ ~metadata:_ ~content:_ -> fail "a stop starts no turn")
    ~clock ~base_dir
    (Gw.Agent_session_stopped { user_id; channel_id; thread_ts; event_ts; team_id })

let guest_registration ~keeper ~user_id ~sender_team_id ~channel_id =
  match Slack_sender_access.decide_with_registration
          (Runtime_account_access.keeper_access_environment ()) ~keeper
          ~sender_team_id ~sender_user_id:user_id
          ~place:(Channel { team_id = Some "T123"; channel_id }) with
  | Guest _, Some registration -> registration
  | _ -> fail "expected a verified invitation"

let test_the_stop_button_stops_only_its_threads_work () =
  with_control_owner @@ fun env sw base ->
  let dm_thread = "1765400000.000100" and pressed = "1765400010.000000" in
  let queue_dm ~user_id ~sender_team_id ~id ~thread_ts ~posted_at =
    queue_slack_work base ~keeper_name:"sol" ~user_id ~id ~channel_id:"D777" ~thread_ts
      ~continuation:
        (Keeper_continuation_channel.slack_direct_message ~sender_team_id ~direct_messages_team_id:"T123"
           ~team_id:(Some "T123") ~channel_id:"D777" ~thread_ts:(Some thread_ts)
           ~user_id
         |> expect_value |> bind_control (control_registration "sol"))
      ~posted_at
  in
  let user_id = "U0OPERATOR" in
  let sender_team_id = Some "T123" in
  let queue_owner = queue_dm ~user_id ~sender_team_id in
  queue_owner ~id:"kmsg-asked-before-stop" ~thread_ts:dm_thread ~posted_at:dm_thread;
  queue_owner ~id:"kmsg-another-thread" ~thread_ts:"1765400000.000200"
    ~posted_at:"1765400000.000200";
  (* Posted in the same thread after the button was pressed: a stop Slack
     delivers late must not reach it. *)
  queue_owner ~id:"kmsg-asked-after-stop" ~thread_ts:dm_thread
    ~posted_at:"1765400020.000000";
  queue_dm ~user_id:"UOTHER" ~sender_team_id ~id:"kmsg-other-user"
    ~thread_ts:dm_thread ~posted_at:dm_thread;
  queue_dm ~user_id ~sender_team_id:(Some "T456") ~id:"kmsg-other-team"
    ~thread_ts:dm_thread ~posted_at:dm_thread;
  queue_dm ~user_id ~sender_team_id:None ~id:"kmsg-unknown-team"
    ~thread_ts:dm_thread ~posted_at:dm_thread;
  let channel_thread = "1765400000.000300" in
  queue_slack_work base ~keeper_name:"luna" ~user_id ~id:"kmsg-channel-thread"
    ~channel_id:"C123" ~thread_ts:channel_thread
    ~continuation:
      (Keeper_continuation_channel.slack ~sender_team_id ~team_id:(Some "T123") ~channel_id:"C123"
         ~thread_ts:(Some channel_thread) ~user_id
       |> expect_value |> bind_control (control_registration "luna"))
    ~posted_at:channel_thread;
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let stop = submit_stop ~clock:(Eio.Stdenv.clock env) ~base_dir:base ~ingress
      ~event_ts:pressed ~user_directory:(Some (stop_directory sender_team_id))
  in
  let original = queued_ids base ~keeper_name:"sol" in
  List.iter (fun (app, user_id, team_id) ->
    (match stop ~app ~user_id ~team_id ~channel_id:"D777" ~thread_ts:dm_thread with
     | Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed) -> ()
     | Ok _ | Error _ -> fail "a stop requires the current app, team and owner");
    check (list string) "an unrelated stop leaves the queue intact" original
      (queued_ids base ~keeper_name:"sol"))
    [ sol_app, "UUNKNOWN", sender_team_id; sol_app, user_id, None
    ; sol_app, user_id, Some "T456"; { sol_app with bot_token = "retired" }, user_id, sender_team_id ];
  expect_ingress (stop ~app:sol_app ~user_id:"UOTHER" ~team_id:sender_team_id
                    ~channel_id:"D777" ~thread_ts:dm_thread);
  check (list string) "a guest cannot stop work with the owner's registration" original
    (queued_ids base ~keeper_name:"sol");
  let after_read authorize =
    Server_slack_session_stop.stop ~base_path:base ~keeper_name:"sol"
      ~registration:(control_registration "sol")
      ~team_id:"T123" ~sender_team_id:"T123" ~user_id ~authorize ~channel_id:"D777" ~thread_ts:dm_thread
      ~pressed_at:pressed
  in
  (match after_read (fun () -> Ok false), after_read (fun () -> Error "uncertain") with
   | Ok { interrupted = false; cancelled = 0 }, Error _ -> ()
   | _ -> fail "a stop must recheck before cancelling and surface an uncertain read");
  check (list string) "losing access leaves the queue intact" original
    (queued_ids base ~keeper_name:"sol");
  let stop = stop ~user_id in
  expect_ingress (stop ~app:sol_app ~channel_id:"D777" ~thread_ts:dm_thread ~team_id:(Some "T123"));
  let survivors =
    [ "kmsg-another-thread"; "kmsg-asked-after-stop"; "kmsg-other-user"
    ; "kmsg-other-team"; "kmsg-unknown-team" ]
  in
  check (list string) "only the owner's earlier work is cancelled" survivors
    (queued_ids base ~keeper_name:"sol");
  check (list string) "the channel Keeper's work is untouched"
    [ "kmsg-channel-thread" ] (queued_ids base ~keeper_name:"luna");
  expect_ingress (stop ~app:luna_app ~channel_id:"C123" ~thread_ts:channel_thread ~team_id:(Some "T123"));
  check (list string) "a channel thread stops through the app that received the press" []
    (queued_ids base ~keeper_name:"luna");
  expect_ingress (stop ~app:luna_app ~channel_id:"D777" ~thread_ts:dm_thread ~team_id:(Some "T123"));
  check (list string) "another Keeper's app does not stop sol's DM"
    survivors
    (queued_ids base ~keeper_name:"sol")

let test_a_guest_stops_only_their_own_invitation () =
  with_control_fixture @@ fun env sw base fixture ->
  let keeper_name = "sol" and channel_id = "C123" and user_id = "UCONNECT" in
  let sender_team_id = Some "T456" and team_id = Some "T123" in
  let thread_ts = "1765400000.000100" and other = "1765400000.000200" in
  let author = fixture.admin_user_id in
  let grant id =
    let owner_link = Masc_test_rbac_fixture.slack_owner_link fixture ~keeper:keeper_name in
    let engine_name = Authz_types.Engine_name.of_string keeper_name |> Result.get_ok in
    let team_id = Authz_types.Slack_team_id.of_string "T456" |> Result.get_ok in
    let slack_user_id = Authz_types.Slack_user_id.of_string user_id |> Result.get_ok in
    Authz_slack_guest.grant fixture.zone ~author ~engine_name ~draw:(fun () -> id)
      ~subject:(By_code { team_id; slack_user_id; owner_link }) |> Result.get_ok
  in
  let queue ~user_id ~sender_team_id ~thread_ts ~registration id =
    let continuation =
      Keeper_continuation_channel.slack ~sender_team_id ~team_id ~channel_id
        ~thread_ts:(Some thread_ts) ~user_id |> expect_value |> bind_control registration
    in
    queue_slack_work base ~keeper_name ~user_id ~id ~channel_id ~thread_ts ~continuation
      ~posted_at:thread_ts
  in
  let invite = grant "grant-before-stop" in
  let registration () = guest_registration ~keeper:keeper_name ~user_id ~sender_team_id ~channel_id in
  queue ~user_id ~sender_team_id ~thread_ts ~registration:(registration ()) "kmsg-former";
  Authz_slack_guest.revoke fixture.zone ~author invite |> Result.get_ok;
  ignore (grant "grant-current-stop");
  let registration = registration () in
  queue ~user_id ~sender_team_id ~thread_ts ~registration "kmsg-visitor";
  queue ~user_id ~sender_team_id ~thread_ts:other ~registration "kmsg-other-thread";
  queue ~user_id ~sender_team_id:team_id ~thread_ts ~registration "kmsg-wrong-team";
  queue ~user_id:"U0OPERATOR" ~sender_team_id:team_id ~thread_ts
    ~registration:(control_registration keeper_name) "kmsg-owner";
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let stop user_directory =
    submit_stop ~clock:(Eio.Stdenv.clock env) ~base_dir:base ~ingress ~user_directory
      ~event_ts:"1765400010.000000" ~user_id ~app:sol_app ~channel_id ~thread_ts ~team_id
  in
  let original = queued_ids base ~keeper_name in
  List.iter (fun directory ->
    match stop directory with
    | Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed) -> ()
    | _ -> fail "the host team or an unverified actor cannot identify the guest")
    [ None; Some (stop_directory None); Some (stop_directory team_id)
    ; Some (stop_directory ~identify:(fun _ -> "UOTHER") sender_team_id) ];
  let unavailable =
    Slack_user_directory.create ~success_ttl_sec:3600. ~failure_ttl_sec:300.
      ~fetch:(fun ~user_id:_ -> Error (Slack_rest_client.refusal_of_code "ratelimited"))
      ~now:(fun () -> 0.) ()
  in
  (match stop (Some unavailable) with
   | Error (Gw.Retryable_refusal _) -> ()
   | Ok _ -> fail "a temporary directory failure must allow Slack to retry");
  check (list string) "unverified presses leave the queue intact" original (queued_ids base ~keeper_name);
  expect_ingress (stop (Some (stop_directory sender_team_id)));
  check (list string) "only the same visitor, invitation and thread stopped"
    [ "kmsg-former"; "kmsg-other-thread"; "kmsg-wrong-team"; "kmsg-owner" ]
    (queued_ids base ~keeper_name)

(* Admit both messages before the runner claims anything. The Owner freezes
   the real batch and the runner holds the slot until interrupted or released
   after deferral. *)
let with_slack_stop_batch f =
  let module Op = Keeper_chat_operation in
  let owner_ok result = Result.map_error Keeper_owner_error.error_to_string result |> expect_value in
  let ready = Atomic.make false in
  let started, start = Eio.Promise.create () and release, finish = Eio.Promise.create () in
  let operation_runner : Keeper_operation_runner.operation_runner =
    { ready = (fun ~keeper_name:_ -> Atomic.get ready)
    ; execute = (fun ~sw:_ ~keeper_name:_ ~claim ->
        Atomic.set ready false;
        Eio.Promise.resolve start (claim ());
        Eio.Promise.await release;
        Keeper_operation_runner.Operation_deferred)
    ; on_execution_settled = (fun ~keeper_name:_ ~claimed_operation_id:_ ~operations:_ ~execution:_ -> ())
    ; on_queued_operation_cancelled = (fun ~keeper_name:_ ~operations:_ -> ())
    ; on_interrupted_by_restart = (fun ~keeper_name:_ ~operations:_ -> ())
    }
  in
  with_slack_owner_config ~operation_runner @@ fun _env _sw base _config ->
  let keeper_name = "sol" and user_id = "U0OPERATOR" and channel_id = "D777" in
  let thread_ts = "1765400000.000100" and later = "1765400020.000000" in
  let registration = String.make 64 'a' in
  let continuation = Keeper_continuation_channel.slack_direct_message
      ~sender_team_id:(Some "T123") ~direct_messages_team_id:"T123"
      ~team_id:(Some "T123") ~channel_id ~thread_ts:(Some thread_ts) ~user_id
    |> expect_value |> bind_control registration in
  let queue id posted_at =
    queue_slack_work base ~keeper_name ~user_id ~id ~channel_id ~thread_ts ~continuation ~posted_at
  in
  queue "kmsg-before-stop" thread_ts;
  queue "kmsg-after-stop" later;
  let owner = Keeper_owner_registry.get ~base_path:base ~keeper_name
    |> Result.map_error Keeper_owner_registry.lookup_error_to_string |> expect_value in
  Atomic.set ready true;
  Keeper_owner.wake_operation_drain owner |> owner_ok;
  let operation = Eio.Promise.await started |> owner_ok |> Option.get in
  let members () = Keeper_owner.batch_operations owner operation.operation_id |> owner_ok in
  let check_members state =
    let batch = members () in
    check (list string) "both messages share the execution" ["kmsg-before-stop"; "kmsg-after-stop"]
      (List.map (fun (op : Op.t) -> Op.Operation_id.to_string op.operation_id) batch);
    List.iter (fun (op : Op.t) ->
      check bool "member shares the expected state" true (Op.state_name op.state = state)) batch
  in
  let defer () =
    let checkpoint = Keeper_checkpoint_ref.of_persisted
        ~trace_id:(Keeper_id.Trace_id.of_string "slack-stop" |> Result.get_ok) ~turn_count:1
        ~sha256:(Agent_core_sha256.digest_string "stop checkpoint") |> Result.get_ok in
    let continuation = Keeper_semantic_execution.runtime_retry ~not_before:None
        ~checkpoint ~assignment_id:"original-lane" ~failed_runtime_id:"primary.test_model"
        ~next_runtime_id:"alternate.test_model" ~later_runtime_ids:[] |> expect_value in
    Keeper_owner.defer_direct_runtime_retry owner ~operation_id:operation.operation_id
      ~execution_digest:operation.execution_digest ~continuation |> owner_ok |> ignore;
    check (list string) "only the requeued leader is visible" ["kmsg-before-stop"]
      (queued_ids base ~keeper_name);
    fun () -> Eio.Promise.resolve finish ()
  in
  let stop ~pressed_at ~authorize =
    Server_slack_session_stop.stop ~base_path:base ~keeper_name ~team_id:"T123" ~sender_team_id:"T123" ~user_id
      ~channel_id ~thread_ts ~pressed_at ~registration ~authorize
  in
  check_members Op.State_name.Running;
  f ~owner ~stop ~defer ~check_members

let test_a_stop_checks_every_frozen_member () =
  with_slack_stop_batch @@ fun ~owner:_ ~stop ~defer ~check_members ->
  let stop pressed_at = stop ~pressed_at ~authorize:(fun () -> Ok true) |> expect_value in
  let before_later () =
    match stop "1765400010.000000" with
    | { Server_slack_session_stop.interrupted = false; cancelled = 0 } -> ()
    | _ -> fail "a later batch member was stopped"
  in
  before_later ();
  check_members Keeper_chat_operation.State_name.Running;
  let finish = defer () in
  finish ();
  before_later ();
  check_members Keeper_chat_operation.State_name.Queued;
  (match stop "1765400030.000000" with
   | { interrupted = false; cancelled = 1 } -> ()
   | _ -> fail "the later stop should cancel one shared execution");
  check_members Keeper_chat_operation.State_name.Cancelled

let test_a_stop_rechecks_before_interrupting () =
  with_slack_stop_batch @@ fun ~owner ~stop ~defer:_ ~check_members ->
  let token = Keeper_owner.chat_control_token owner in
  let stop authorize = stop ~pressed_at:"1765400030.000000" ~authorize in
  (match stop (fun () -> Ok false), stop (fun () -> Error "uncertain") with
   | Ok { Server_slack_session_stop.interrupted = false; cancelled = 0 }, Error _ -> ()
   | _ -> fail "a running stop requires a current grant");
  check string "a refused interrupt leaves control intact" token (Keeper_owner.chat_control_token owner);
  check_members Keeper_chat_operation.State_name.Running;
  (match stop (fun () -> Ok true) |> expect_value with
   | { interrupted = true; cancelled = 0 } -> ()
   | _ -> fail "the current grant should interrupt the execution");
  check_members Keeper_chat_operation.State_name.Failed

let test_a_stop_rechecks_after_the_publisher_finishes () =
  with_slack_stop_batch @@ fun ~owner ~stop ~defer ~check_members ->
  let finish = defer () in
  let pending () =
    let grant = Atomic.make (Ok true) in
    let ticket = Keeper_owner.begin_operation_stop owner ~matches:(fun _ -> true)
        ~authorize:(fun () -> Atomic.get grant)
      |> Result.map_error Keeper_owner_error.error_to_string |> expect_value in
    grant, ticket
  in
  let revoked, first = pending () and uncertain, second = pending () in
  Atomic.set revoked (Ok false);
  Atomic.set uncertain (Error "uncertain");
  finish ();
  (match Keeper_owner.await_operation_stop first, Keeper_owner.await_operation_stop second with
   | Ok (Keeper_owner.Stopped_operations { interrupted = false; cancelled = 0 }),
     Ok (Keeper_owner.Stop_unconfirmed _) -> ()
   | _ -> fail "a deferred cancellation used stale authority");
  check_members Keeper_chat_operation.State_name.Queued;
  (match stop ~pressed_at:"1765400030.000000" ~authorize:(fun () -> Ok true) |> expect_value with
   | { Server_slack_session_stop.interrupted = false; cancelled = 1 } -> ()
   | _ -> fail "a retry should cancel the requeued execution");
  check_members Keeper_chat_operation.State_name.Cancelled

(* RFC a-slack-app-is-one-keepers-agent §3.5: a feedback click is counted
   under the Keeper that answered and its rating. It starts no turn and
   delivers nothing. A click naming a Keeper other than the one whose app
   received it is not counted. *)
let test_a_feedback_click_is_counted () =
  with_control_owner @@ fun env sw base ->
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let turn = Ids.Turn_ref.make ~trace_id:"trace-7" ~absolute_turn:3 in
  let count ?(keeper_name = "sol") rating =
    Otel_metric_store_core.metric_value_or_zero
      Otel_transport_metric_names.metric_slack_feedback
      ~labels:[ ("keeper", keeper_name); ("rating", Slack_feedback.rating_label rating) ]
      ()
  in
  let click ?(keeper_name = "sol") ?(app = sol_app) ?(user_id = "U0OPERATOR")
      ?(team_id = Some "T123") ?(user_team_id = Some "T123") rating =
    Server_slack_event_intake.submit_event ~context_cache:(fresh_context_cache ()) ~app ~deliver:(fun () -> fail "a rating delivers nothing")
      ingress
      ~dispatch_for_delivery:(fun _ -> fun ~channel:_ ~channel_user_id:_
        ~channel_user_name:_ ~channel_workspace_id:_ ~keeper_name:_
        ~idempotency_key:_ ~metadata:_ ~content:_ -> fail "a rating starts no turn")
      ~clock:(Eio.Stdenv.clock env) ~base_dir:base
      (Gw.Feedback_given
         { feedback = { keeper_name; turn; rating }
         ; channel_id = "D777"
         ; message_ts = "1765400020.000100"
         ; user_id; user_team_id; team_id
         })
  in
  let good = count Slack_feedback.Good and bad = count Slack_feedback.Bad in
  List.iter (function
    | Ok (Gw.Intentionally_ignored Gw.Observational_event) -> ()
    | Ok _ | Error _ -> fail "a refused rating is acknowledged")
    [ click ~app:{ sol_app with bot_token = "retired" } Slack_feedback.Good
    ; click ~user_id:"UOTHER" Slack_feedback.Good
    ; click ~user_team_id:None Slack_feedback.Good
    ; click ~user_team_id:(Some "T456") Slack_feedback.Good
    ; click ~team_id:(Some "T456") Slack_feedback.Good ];
  check (float 0.) "refused ratings do not count" good (count Slack_feedback.Good);
  (match click Slack_feedback.Good with
   | Ok (Gw.Intentionally_ignored Gw.Observational_event) -> ()
   | Ok _ | Error _ -> fail "a click is acknowledged as observed");
  check (float 0.) "a good click counts once" (good +. 1.) (count Slack_feedback.Good);
  check (float 0.) "a good click is not a bad one" bad (count Slack_feedback.Bad);
  let luna = count ~keeper_name:"luna" Slack_feedback.Good in
  (match click ~keeper_name:"luna" Slack_feedback.Good with
   | Ok (Gw.Intentionally_ignored Gw.Observational_event) -> ()
   | Ok _ | Error _ -> fail "a click for another Keeper is acknowledged");
  check (float 0.) "sol's app does not rate luna" luna
    (count ~keeper_name:"luna" Slack_feedback.Good)

let drain_keeper_lane ingress ~keeper_name =
  let done_p, done_r = Eio.Promise.create () in
  (match
     Connector_ingress_lane.submit ingress
       ~lane:(Connector_ingress_lane.Keeper_lane keeper_name)
       ~event_id:{ Connector_ingress_lane.source = "test_barrier"; opaque_id = "drain" }
       (fun () -> Eio.Promise.resolve done_r ())
   with
   | Ok () -> Eio.Promise.await done_p
   | Error error ->
     fail (Connector_ingress_lane.submit_error_to_string error))

let contains_substring haystack needle =
  let hlen = String.length haystack and nlen = String.length needle in
  let rec scan i =
    if i + nlen > hlen then false
    else if String.sub haystack i nlen = needle then true
    else scan (i + 1)
  in
  scan 0

let unused_approval_dispatch _ =
  fun ~channel:_ ~channel_user_id:_ ~channel_user_name:_ ~channel_workspace_id:_
      ~keeper_name:_ ~idempotency_key:_ ~metadata:_ ~content:_ ->
    fail "tool approval clicks start no turn"

let test_controls_stay_with_the_original_registration () =
  with_control_fixture @@ fun env sw base fixture ->
  let keeper_name = "luna" and user_id = "U0OPERATOR" and channel_id = "D777" in
  let team_id = Some "T123" and thread_ts = "1765400000.000100" in
  let clock = Eio.Stdenv.clock env in
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let original = control_registration keeper_name in
  let route =
    Keeper_continuation_channel.slack_direct_message ~sender_team_id:team_id
      ~direct_messages_team_id:"T123" ~team_id ~channel_id ~thread_ts:(Some thread_ts)
      ~user_id |> expect_value
  in
  let queue id continuation =
    queue_slack_work base ~keeper_name ~user_id ~id ~channel_id ~thread_ts
      ~continuation ~posted_at:thread_ts
  in
  queue "kmsg-legacy" route;
  queue "kmsg-before-replacement" (bind_control original route);
  let permitted ?(keeper_name = keeper_name) channel =
    match Keeper_tool_approval_gate.origin_of_channel ~keeper_name channel with
    | Keeper_tool_approval_gate.Slack { authorize; _ } -> authorize
    | Non_slack -> fail "the Slack source must remain scoped"
  in
  let before = permitted (bind_control original route) in
  check bool "the owner can answer the original request" true (before ());
  let observation user_id =
    Keeper_continuation_channel.slack ~sender_team_id:None ~team_id ~channel_id:"C123"
      ~thread_ts:(Some thread_ts) ~user_id |> expect_value |> bind_control original
  in
  let owner_observation = observation user_id in
  let observed = permitted owner_observation in
  check bool "a registered owner observation may ask on the dashboard" true (observed ());
  check bool "the observation receives no approval buttons" false
    (Slack_sender_access.may_post_approval (Runtime_account_access.keeper_access_environment ())
       ~keeper:keeper_name ~app_workspace:team_id owner_observation);
  check bool "someone else's channel observation cannot ask" false
    (permitted (observation "UOTHER") ());
  let unknown_dm =
    Keeper_continuation_channel.slack_direct_message ~sender_team_id:None
      ~direct_messages_team_id:"T123" ~team_id ~channel_id ~thread_ts:(Some thread_ts)
      ~user_id |> expect_value |> bind_control original
  in
  check bool "an unknown DM is not an observation" false (permitted unknown_dm ());
  let register app_id =
    ignore (Masc_test_rbac_fixture.register_slack_owner fixture ~keeper:keeper_name
        ~app_id ~owner:fixture.admin_user_id ~team:"T123" ~user:user_id)
  in
  register "ALUNA";
  check bool "renewing the same live registration preserves the request" true (before ());
  (* Even returning to the same verified app and account starts a new
     registration after the owner has switched to another app. *)
  register "AREPLACEMENT";
  register "ALUNA";
  let current = control_registration keeper_name in
  check bool "the original registration ended" false (String.equal current original);
  check bool "the original waiter no longer has permission" false (before ());
  check bool "the same owner's old observation no longer qualifies" false (observed ());
  check bool "the new registration still admits its owner" true
    (permitted (bind_control current route) ());
  let guest_source =
    Keeper_continuation_channel.slack_direct_message ~sender_team_id:team_id
      ~direct_messages_team_id:"T123" ~team_id ~channel_id ~thread_ts:(Some thread_ts)
      ~user_id:"UOTHER" |> expect_value
  in
  let guest =
    guest_source
    |> bind_control (guest_registration ~keeper:"sol" ~user_id:"UOTHER" ~sender_team_id:team_id ~channel_id)
  in
  check bool "an invited guest's turn may ask on the dashboard" true
    (permitted ~keeper_name:"sol" guest ());
  check bool "an invited guest receives no Slack approval buttons" false
    (Slack_sender_access.may_post_approval (Runtime_account_access.keeper_access_environment ())
       ~keeper:"sol" ~app_workspace:team_id guest);
  check bool "an invited guest cannot inherit the owner's permission" false
    (permitted ~keeper_name:"sol" (bind_control (control_registration "sol") guest_source) ());
  queue "kmsg-current" (bind_control current route);
  let submit event =
    Server_slack_event_intake.submit_event ~context_cache:(fresh_context_cache ()) ~app:luna_app
      ~user_directory:(stop_directory team_id)
      ~deliver:(fun () -> fail "a control starts no turn")
      ~approval_registry:(Keeper_tool_approval_registry.create ())
      ~approval_late_store:(Keeper_late_approval.create ())
      ~edit_message:(fun ~channel_id:_ ~ts:_ ~text:_ ~blocks:_ -> fail "stale edit")
      ~post_ephemeral:(fun ~authorize:_ ~channel_id:_ ~user_id:_ ?thread_ts:_ ~text:_ () -> Ok ())
      ingress ~dispatch_for_delivery:unused_approval_dispatch ~clock ~base_dir:base event
  in
  expect_ingress (submit (Gw.Agent_session_stopped
    { user_id; channel_id; thread_ts; event_ts = "1765400010.000000"; team_id }));
  check (list string) "only the turn of this registration can stop"
    [ "kmsg-legacy"; "kmsg-before-replacement" ] (queued_ids base ~keeper_name);
  let approval_id = "ap-before-replacement" and message_ts = "1765400001.000100" in
  let press = Gw.Tool_approval_action
    { channel_id; message_ts; thread_ts = Some thread_ts; user_id; keeper_name; approval_id
    ; decision = Slack_tool_approval.Approve; team_id; user_team_id = team_id }
  in
  let refused registration =
    Slack_tool_approval.register_prompt ~approval_id ~keeper_name ~channel_id ~message_ts
      ~thread_ts ?registration ~tool_call_id:"tc-old" ~tool_call_name:"keeper_shell" ();
    let intact () =
      let find () = Slack_tool_approval.find_prompt ~now:(Eio.Time.now clock) ~approval_id in
      let prior = find () |> Option.get in
      (match submit press with
       | Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed) -> ()
       | _ -> fail "a replaced or missing registration cannot settle");
      check bool "the press did not claim the pending prompt" true (find () = Some prior)
    in
    intact ();
    let now = Eio.Time.now clock in
    ignore (Slack_tool_approval.mark_timed_out ~approval_id ~now
        ~expires_at:(Some (now +. Keeper_late_approval.configured_window_sec ())));
    intact ()
  in
  Fun.protect ~finally:(fun () -> Slack_tool_approval.remove_prompt ~approval_id)
    (fun () -> refused None; refused (Some original))
;;

(* A person's Keeper shows no approval buttons in Slack. Its owner answers in
   the dashboard, so the question has to get that far. *)
let test_a_persons_keeper_asks_about_a_held_call () =
  with_control_fixture @@ fun env sw base fixture ->
  let keeper_name = "worker-keeper" and owner_account = "U0MEMBER1" and team = "T123" in
  let bot : Slack_app.bot_identity =
    { bot_user_id = "BWORKER"; bot_app_id = "AWORKER"; team_id = team; bot_name = None
    ; team_name = None }
  in
  Masc_test_rbac_fixture.create_person_keeper fixture ~owner:fixture.worker_user_id
    ~keeper_id:"keeper-w" ~engine_name:keeper_name;
  ignore (Masc_test_rbac_fixture.register_slack_owner fixture ~keeper:keeper_name
      ~app_id:bot.bot_app_id ~owner:fixture.worker_user_id ~team ~user:owner_account);
  let start () =
    Slack_apps.upsert_keeper_app ~keeper_name
      (Slack_apps.Starting { bot_token = "worker-credential" })
  in
  let verified () =
    match Slack_apps.claim_keeper_hello ~keeper_name ~bot ~app_id:(Some bot.bot_app_id) with
    | Ok () -> ()
    | Error _ -> fail "could not open the person's app"
  in
  start ();
  verified ();
  let registration =
    Authz_record.Hash.to_hex
      (Masc_test_rbac_fixture.slack_owner_link fixture ~keeper:keeper_name)
  in
  let registry = Keeper_tool_approval_registry.create () and asked = ref 0 in
  let settlements = ref [] in
  let held_call ?timeout_sec ?(bound = true) ?(before_answer = Fun.id)
      ?(on_answer = Fun.id) ?(on_settle = Fun.id) ~from answer =
    let route =
      Keeper_continuation_channel.slack_direct_message ~sender_team_id:(Some team)
        ~direct_messages_team_id:team ~team_id:(Some team) ~channel_id:"D0WORKER"
        ~thread_ts:None ~user_id:from
      |> expect_value
    in
    let route = if bound then bind_control registration route else route in
    let publish = function
      | Keeper_chat_events.Tool_approval_requested { tool_call_id; approval_id; _ } ->
        incr asked;
        before_answer ();
        let answer_as person =
          Keeper_tool_approval_registry.settle registry ~base_path:base ~keeper_name
            ~reviewer:(Outside_text_laws.Masc_person person) ~tool_call_id ~approval_id answer
        in
        check bool "another person cannot decide" false (answer_as fixture.admin_user_id);
        check bool "the owner reaches the waiting call" true (answer_as fixture.worker_user_id);
        (* Start the reload after the decision, before the waiting call resumes. *)
        on_answer ()
      | Keeper_chat_events.Tool_approval_settled { outcome; _ } ->
        settlements := outcome :: !settlements;
        on_settle ()
      | _ -> ()
    in
    let gate =
      Keeper_tool_approval_gate.create ~occurrence_for:(Fun.const None)
        ~origin:(Keeper_tool_approval_gate.origin_of_channel ~keeper_name route)
        ~registry ~late_approvals:(Keeper_late_approval.create ()) ~publish
        ~redact_text:Fun.id ~clock:(Eio.Stdenv.clock env) ~base_path:base ~keeper_name
        ~timeout_sec:(fun () -> timeout_sec)
    in
    match
      gate.Keeper_tool_approval_gate.tool_approval
        { Agent_core.Hooks.prompt =
            { question = "Run it?"; because = "this call reaches outside masc" }
        ; invocation =
            Agent_core.Tool_contract.Invocation.create ~tool_use_id:"tc-held" ~turn:1
              ~schedule:
                { Agent_core.Tool_contract.planned_index = 0
                ; batch_index = 0
                ; batch_size = 1
                ; execution_mode = Agent_core.Tool_contract.Serial
                }
              ~completion:Agent_core.Tool_contract.Continue_after_success
        ; tool_name = "keeper_shell"
        ; input = `Assoc []
        }
    with
    | Agent_core.Hooks.Approved -> "approved"
    | Agent_core.Hooks.Denied -> "denied"
    | Agent_core.Hooks.Timed_out -> "timed out"
  in
  check string "the owner approves" "approved"
    (held_call ~from:owner_account Keeper_tool_approval_registry.Approve);
  check string "the owner declines" "denied"
    (held_call ~from:owner_account Keeper_tool_approval_registry.Deny);
  check int "each call was asked about" 2 !asked;
  check string "a turn of another account" "denied"
    (held_call ~from:"UOTHER" Keeper_tool_approval_registry.Approve);
  check string "an old unbound turn cannot borrow today's registration" "denied"
    (held_call ~bound:false ~from:owner_account Keeper_tool_approval_registry.Approve);
  check int "neither turn opened a question" 2 !asked;
  let pending phase =
    settlements := [];
    let started, signal = Eio.Promise.create () in
    let verifying () = start (); Eio.Promise.resolve signal () in
    let call = Eio.Fiber.fork_promise ~sw (fun () ->
      let approve = held_call ~from:owner_account in
      match phase with
      | `Before_question -> verifying (); approve Keeper_tool_approval_registry.Approve
      | `During_review -> approve ~before_answer:verifying Keeper_tool_approval_registry.Approve
      | `On_answer -> approve ~on_answer:verifying Keeper_tool_approval_registry.Approve
      | `On_settle -> approve ~on_settle:verifying Keeper_tool_approval_registry.Approve)
    in
    Eio.Promise.await started;
    Eio.Fiber.yield ();
    check bool "no decision while verifying" false (Eio.Promise.is_resolved call);
    check int "only the unanswered question remains pending"
      (if phase = `During_review then 1 else 0)
      (List.length (Keeper_tool_approval_registry.pending registry));
    call
  in
  let resume call =
    verified ();
    check string "same registration" "approved" (Eio.Promise.await_exn call);
    check bool "one approval settlement" true
      (!settlements = [ Keeper_chat_events.Answered_approve ])
  in
  let before_question = pending `Before_question in
  check int "no question before verification" 2 !asked;
  resume before_question;
  resume (pending `During_review);
  resume (pending `On_answer);
  resume (pending `On_settle);
  let failed = pending `On_answer in
  let stopped reason = Keeper_chat_events.Stopped_after_approval (Live_answer, reason) in
  Slack_apps.set_startup_error (Some "verification failed");
  check string "a failed startup cannot release the call" "denied" (Eio.Promise.await_exn failed);
  check bool "a failed check closes the question" true
    (!settlements = [ stopped Recheck_denied ]);
  Slack_apps.set_startup_error None;
  verified ();
  let removed = pending `On_answer in
  Slack_apps.remove_keeper_app ~keeper_name;
  check string "removal stops the approved call" "denied" (Eio.Promise.await_exn removed);
  check bool "the disclosed question is closed once" true
    (!settlements = [ stopped Recheck_denied ]);
  start ();
  verified ();
  settlements := [];
  check string "a human denial needs no verification wait" "denied"
    (held_call ~from:owner_account ~on_answer:start Keeper_tool_approval_registry.Deny);
  check bool "the actual denial is retained" true
    (!settlements = [ Keeper_chat_events.Answered_deny ]);
  verified ();
  settlements := [];
  check string "an app verification deadline is not a human denial" "timed out"
    (held_call ~from:owner_account ~timeout_sec:0.01 ~on_answer:start Keeper_tool_approval_registry.Approve);
  check bool "no second chance to answer an already settled request" true
    (!settlements = [ stopped Recheck_timed_out ]);
  verified ();
  let finished = ref false and started, signal = Eio.Promise.create () in
  let on_answer () = start (); Eio.Promise.resolve signal () in
  settlements := [];
  Eio.Fiber.first
    (fun () ->
      ignore (held_call ~from:owner_account ~on_answer Keeper_tool_approval_registry.Approve);
      finished := true)
    (fun () -> Eio.Promise.await started; Eio.Fiber.yield ());
  check bool "the pending check propagates cancellation" false !finished;
  check bool "cancellation closes the question once" true
    (!settlements = [ stopped Recheck_cancelled ]);
  verified ();
  let changed = pending `On_answer in
  ignore (Masc_test_rbac_fixture.register_slack_owner fixture ~keeper:keeper_name
      ~app_id:"ANEW" ~owner:fixture.worker_user_id ~team ~user:owner_account);
  ignore (Masc_test_rbac_fixture.register_slack_owner fixture ~keeper:keeper_name
      ~app_id:bot.bot_app_id ~owner:fixture.worker_user_id ~team ~user:owner_account);
  verified ();
  check string "a different registration cannot inherit the answer" "denied"
    (Eio.Promise.await_exn changed);
  check bool "the revoked call closes exactly once" true
    (!settlements = [ stopped Recheck_denied ])
;;

let test_tool_approval_previous_registration () =
  with_control_fixture @@ fun env sw base fixture ->
  let keeper_name = "luna" and owner = "U0OPERATOR" and team_id = Some "T123" in
  let channel_id = "D777" and thread_ts = "1765400000.000100" in
  let approval_id = "ap-earlier" and message_ts = "1765400001.000100" in
  let clock = Eio.Stdenv.clock env in
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let original = control_registration keeper_name in
  let reconnect () =
    List.iter (fun app_id ->
      ignore (Masc_test_rbac_fixture.register_slack_owner fixture ~keeper:keeper_name
        ~app_id ~owner:fixture.admin_user_id ~team:"T123" ~user:owner))
      [ "AREPLACEMENT"; "ALUNA" ]
  in
  let notices = ref [] and edits = ref 0 in
  let click user_id decision =
    notices := [];
    let find () = Slack_tool_approval.find_prompt ~now:(Eio.Time.now clock) ~approval_id in
    let prior = find () |> Option.get in
    let outcome =
      Server_slack_event_intake.submit_event ~context_cache:(fresh_context_cache ()) ~app:luna_app
        ~deliver:(fun () -> fail "approval must not start a turn")
        ~approval_registry:(Keeper_tool_approval_registry.create ())
        ~approval_late_store:(Keeper_late_approval.create ())
        ~edit_message:(fun ~channel_id:_ ~ts:_ ~text:_ ~blocks:_ -> incr edits; Ok ())
        ~post_ephemeral:(fun ~authorize ~channel_id ~user_id ?thread_ts ~text () ->
          if authorize () then notices := (channel_id, user_id, thread_ts, text, authorize) :: !notices;
          Ok ())
        ingress ~dispatch_for_delivery:unused_approval_dispatch ~clock ~base_dir:base
        (Gw.Tool_approval_action
          { channel_id; message_ts; thread_ts = None; user_id; keeper_name; approval_id
          ; decision; team_id; user_team_id = team_id })
    in
    drain_keeper_lane ingress ~keeper_name;
    check bool "the pending prompt survives" true (find () = Some prior);
    check int "the button was not replaced" 0 !edits;
    outcome
  in
  let refused () =
    match click owner Slack_tool_approval.Approve with
    | Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed) -> ()
    | _ -> fail "a replaced or missing registration cannot settle"
  in
  let explain () =
    refused ();
    match !notices with
    | [ (channel, recipient, thread, text, authorize) ] ->
      check (triple string string (option string)) "only the owner, on the original message"
        (channel_id, owner, Some thread_ts) (channel, recipient, thread);
      check bool "the reason is a change of registration" true (contains_substring text "이전 Slack 앱 연결");
      reconnect ();
      check bool "even this notice cannot pass a second reconnect" false (authorize ())
    | _ -> fail "expected one private explanation"
  in
  let register ?registration () =
    Slack_tool_approval.register_prompt ~approval_id ~keeper_name ~channel_id ~message_ts
      ~thread_ts ?registration ~tool_call_id:"tc-earlier" ~tool_call_name:"keeper_shell" ()
  in
  Fun.protect ~finally:(fun () -> Slack_tool_approval.remove_prompt ~approval_id) @@ fun () ->
  reconnect ();
  register ();
  refused ();
  check int "no registration is not evidence of a reconnect" 0 (List.length !notices);
  register ~registration:original ();
  explain ();
  (match click "UOTHER" Slack_tool_approval.Deny with
   | Ok (Gw.Intentionally_ignored Gw.Observational_event) -> ()
   | _ -> fail "a bystander was not refused");
  List.iter (fun (_, _, _, text, _) ->
    check bool "a bystander learns no approval state" false (contains_substring text "이전 Slack 앱 연결"))
    !notices;
  let now = Eio.Time.now clock in
  ignore (Slack_tool_approval.mark_timed_out ~approval_id ~now
      ~expires_at:(Some (now +. Keeper_late_approval.configured_window_sec ())));
  explain ()
;;

let test_tool_approval_authorized_approve_and_deny () =
  with_control_owner @@ fun env sw base ->
  let clock = Eio.Stdenv.clock env in
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let run_case decision expected_outcome expected_label approval_id =
    let registry = Keeper_tool_approval_registry.create () in
    let late = Keeper_late_approval.create () in
    let module Registry = Keeper_tool_approval_registry in
    let review = ref Registry.Unauthorized in
    let check_reviewer = function
      | Outside_text_laws.Slack_account (Some "T123", "U0OPERATOR") -> !review
      | _ -> Keeper_tool_approval_registry.Unauthorized
    in
    let edits = ref [] in
    let ephemerals = ref [] in
    let registered_p, registered_r = Eio.Promise.create () in
    let outcome_p, outcome_r = Eio.Promise.create () in
    Eio.Fiber.fork ~sw (fun () ->
      let outcome =
        Keeper_tool_approval_registry.await_reviewed ~check_reviewer ~base_path:base registry ~clock
          ~on_registered:(fun () -> Eio.Promise.resolve registered_r ())
          ~keeper_name:"luna" ~tool_call_id:"tc-1" ~approval_id
          ~tool_name:"keeper_shell" ~args:{|{"cmd":"ls"}|}
          ~question:"Allow?" ~because:"policy" ~timeout_sec:5.0
      in
      Eio.Promise.resolve outcome_r outcome);
    Eio.Promise.await registered_p;
    Slack_tool_approval.register_prompt ~approval_id ~tool_call_id:"tc-1"
      ~registration:(control_registration "luna")
      ~keeper_name:"luna" ~tool_call_name:"keeper_shell" ~channel_id:"C123"
      ~thread_ts:"1765400000.000001" ~message_ts:"1765400020.000100" ();
    Fun.protect
      ~finally:(fun () -> Slack_tool_approval.remove_prompt ~approval_id)
      (fun () ->
         let click () =
           Server_slack_event_intake.submit_event ~context_cache:(fresh_context_cache ()) ~app:luna_app
             ~deliver:(fun () -> fail "tool approval delivers no reply")
             ~approval_registry:registry ~approval_late_store:late
             ~approval_operator_keeper_authorized:true
             ~edit_message:(fun ~channel_id ~ts ~text ~blocks ->
               edits := (channel_id, ts, text, blocks) :: !edits;
               Ok ())
             ~post_ephemeral:(fun ~authorize:_ ~channel_id ~user_id ?thread_ts ~text () ->
               ephemerals := (channel_id, user_id, thread_ts, text) :: !ephemerals;
               Ok ())
             ingress ~dispatch_for_delivery:unused_approval_dispatch ~clock
             ~base_dir:base
             (Gw.Tool_approval_action
                { channel_id = "C123"
                ; message_ts = "1765400020.000100"
                ; thread_ts = Some "1765400000.000001"
                ; user_id = "U0OPERATOR"
                ; keeper_name = "luna"
                ; approval_id
                ; decision
                ; team_id = Some "T123"; user_team_id = Some "T123"
                })
         in
         List.iter (fun why ->
           review := Registry.Verification_pending why;
           match click () with
           | Error (Gw.Retryable_refusal _) -> ()
           | Ok _ -> fail "a pending authority check cannot acknowledge the Slack envelope")
           [ Registry.Slack_verification; Registry.Authority_snapshot ];
         drain_keeper_lane ingress ~keeper_name:"luna";
         check int "verification neither edits nor refuses the prompt" 0
           (List.length !edits + List.length !ephemerals);
         review := Registry.Unauthorized;
         (* This account can use the Keeper but cannot yet review this call. *)
         (match click () with
          | Ok (Gw.Intentionally_ignored Gw.Observational_event) -> ()
          | Ok _ | Error _ -> fail "the question's reviewer check must still apply");
         drain_keeper_lane ingress ~keeper_name:"luna";
         check int "no shared edit on a rejected review" 0 (List.length !edits);
         (match !ephemerals with
          | [ ("C123", "U0OPERATOR", Some "1765400000.000001", text) ] ->
            check bool "a private permission notice" true (contains_substring text "권한")
          | _ -> fail "only the presser gets the reviewer refusal");
         ephemerals := [];
         check int "the same question is pending" 1
           (List.length (Keeper_tool_approval_registry.pending ~base_path:base registry));
         (match Slack_tool_approval.find_prompt ~now:(Eio.Time.now clock) ~approval_id with
          | Some { settlement = Open; _ } -> ()
          | _ -> fail "the same Slack buttons must remain open");
         review := Registry.Authorized;
         expect_ingress (click ());
         let outcome, reviewer = Eio.Promise.await outcome_p in
         check bool "registry wait settled with expected decision" true
           (outcome = expected_outcome);
         check bool "the decision carries the Slack account that clicked" true
           (reviewer = Some (Outside_text_laws.Slack_account (Some "T123", "U0OPERATOR")));
         (* Second click on already-claimed prompt must not emit a duplicate update. *)
         (match click () with
          | Ok (Gw.Intentionally_ignored Gw.Observational_event) -> ()
          | Ok _ | Error _ -> fail "duplicate click must be ignored");
         drain_keeper_lane ingress ~keeper_name:"luna";
         check int "one ephemeral notice for duplicate click" 1
           (List.length !ephemerals);
         match !edits with
         | [ (ch, ts, _text, blocks) ] ->
           check string "updated channel" "C123" ch;
           check string "updated message_ts" "1765400020.000100" ts;
           let wire = Yojson.Safe.to_string (`List blocks) in
           check bool "buttons removed on chat.update" false
             (contains_substring wire "\"actions\"");
           check bool "outcome label rendered" true
             (contains_substring wire expected_label);
           check bool "operator actor mention rendered" true
             (contains_substring wire "<@U0OPERATOR>")
         | _ -> fail "expected exactly one chat.update after settlement")
  in
  run_case Slack_tool_approval.Approve
    (Keeper_tool_approval_registry.Answered Keeper_tool_approval_registry.Approve)
    "승인됨" "ap-auth-approve";
  run_case Slack_tool_approval.Deny
    (Keeper_tool_approval_registry.Answered Keeper_tool_approval_registry.Deny)
    "거절됨" "ap-auth-deny"

let test_tool_approval_bystander_refused_and_requester_still_settles () =
  with_control_owner @@ fun env sw base ->
  let clock = Eio.Stdenv.clock env in
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let registry = Keeper_tool_approval_registry.create () in
  let late = Keeper_late_approval.create () in
  let approval_id = "ap-bystander-guard" in
  let edits = ref [] in
  let ephemerals = ref [] in
  let registered_p, registered_r = Eio.Promise.create () in
  let outcome_p, outcome_r = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    let outcome =
      Keeper_tool_approval_registry.await ~base_path:base registry ~clock
        ~on_registered:(fun () -> Eio.Promise.resolve registered_r ())
        ~keeper_name:"luna" ~tool_call_id:"tc-priv" ~approval_id
        ~tool_name:"keeper_shell" ~args:{|{"cmd":"rm -rf /tmp/x"}|}
        ~question:"Allow?" ~because:"policy" ~timeout_sec:5.0
    in
    Eio.Promise.resolve outcome_r outcome);
  Eio.Promise.await registered_p;
  Slack_tool_approval.register_prompt ~approval_id ~tool_call_id:"tc-priv"
    ~registration:(control_registration "luna")
    ~keeper_name:"luna" ~tool_call_name:"keeper_shell" ~channel_id:"C123"
    ~thread_ts:"1765400000.000010" ~message_ts:"1765400020.000200" ();
  Fun.protect
    ~finally:(fun () -> Slack_tool_approval.remove_prompt ~approval_id)
    (fun () ->
       let click ?(app = luna_app) ?(team_id = Some "T123") ~operator_keeper_authorized ~user_id decision =
         Server_slack_event_intake.submit_event ~context_cache:(fresh_context_cache ()) ~app
           ~deliver:(fun () -> fail "tool approval delivers no reply")
           ~approval_registry:registry ~approval_late_store:late
           ~approval_operator_keeper_authorized:operator_keeper_authorized
           ~edit_message:(fun ~channel_id ~ts ~text ~blocks ->
             edits := (channel_id, ts, text, blocks) :: !edits;
             Ok ())
           ~post_ephemeral:(fun ~authorize:_ ~channel_id ~user_id ?thread_ts ~text () ->
             ephemerals := (channel_id, user_id, thread_ts, text) :: !ephemerals;
             Ok ())
           ingress ~dispatch_for_delivery:unused_approval_dispatch ~clock
           ~base_dir:base
           (Gw.Tool_approval_action
              { channel_id = "C123"
              ; message_ts = "1765400020.000200"
              ; thread_ts = Some "1765400000.000010"
              ; user_id
              ; keeper_name = "luna"
              ; approval_id
              ; decision
              ; team_id; user_team_id = Some "T123"
              })
       in
       List.iter (fun (app, team_id) ->
         match click ~app ~team_id ~operator_keeper_authorized:true
                 ~user_id:"U0OPERATOR" Slack_tool_approval.Approve with
         | Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed) -> ()
         | Ok _ | Error _ -> fail "an old app or foreign team cannot resolve this approval")
         [ { luna_app with bot_token = "retired" }, Some "T123"; luna_app, Some "T456" ];
       (* External requester under Mention_or_thread MUST NOT self-approve. *)
       (match
          click ~operator_keeper_authorized:true
            ~user_id:"U_REQ" Slack_tool_approval.Approve
        with
        | Ok (Gw.Intentionally_ignored Gw.Observational_event) -> ()
        | Ok _ | Error _ -> fail "external user self-approval must fail closed");
       (* A bystander MUST NOT settle. *)
       (match
          click ~operator_keeper_authorized:true
            ~user_id:"U_BYSTANDER" Slack_tool_approval.Approve
        with
        | Ok (Gw.Intentionally_ignored Gw.Observational_event) -> ()
        | Ok _ | Error _ -> fail "bystander click must be ignored");
       (* Registered owner MUST NOT settle a Person Keeper. *)
       (match
          click ~operator_keeper_authorized:false
            ~user_id:"U0OPERATOR" Slack_tool_approval.Approve
        with
        | Ok (Gw.Intentionally_ignored Gw.Observational_event) -> ()
        | Ok _ | Error _ -> fail "a Person Keeper takes no approval from Slack");
       drain_keeper_lane ingress ~keeper_name:"luna";
       check int "wait remains pending after all unauthorized clicks" 1
         (List.length (Keeper_tool_approval_registry.pending ~base_path:base registry));
       check int "the prompt message is not changed on unauthorized refusals" 0
         (List.length !edits);
       check int "ephemeral refusal sent to each unauthorized clicker" 3
         (List.length !ephemerals);
       (* Registered owner on Operator Keeper settles the wait. *)
       expect_ingress
         (click ~operator_keeper_authorized:true
            ~user_id:"U0OPERATOR" Slack_tool_approval.Approve);
       check bool "configured operator settles the wait" true
         (Eio.Promise.await outcome_p
          = Keeper_tool_approval_registry.Answered
              Keeper_tool_approval_registry.Approve);
       drain_keeper_lane ingress ~keeper_name:"luna";
       check int "chat.update ran once for authorized operator" 1 (List.length !edits))

let test_tool_approval_uses_registered_owner () =
  with_control_owner @@ fun env sw base ->
  let clock = Eio.Stdenv.clock env in
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let registry = Keeper_tool_approval_registry.create () in
  let late = Keeper_late_approval.create () in
  let approval_id = "ap-unattributed" in
  let edits = ref [] in
  let ephemerals = ref [] in
  let registered_p, registered_r = Eio.Promise.create () in
  let outcome_p, outcome_r = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    let outcome =
      Keeper_tool_approval_registry.await ~base_path:base registry ~clock
        ~on_registered:(fun () -> Eio.Promise.resolve registered_r ())
        ~keeper_name:"luna" ~tool_call_id:"tc-u" ~approval_id
        ~tool_name:"keeper_shell" ~args:"{}" ~question:"Allow?" ~because:"policy"
        ~timeout_sec:5.0
    in
    Eio.Promise.resolve outcome_r outcome);
  Eio.Promise.await registered_p;
  (* Only the registered owner of an Operator Keeper can approve. A
     trigger policy decides which messages start turns, never who approves. *)
  Slack_tool_approval.register_prompt ~approval_id ~tool_call_id:"tc-u"
    ~registration:(control_registration "luna")
    ~keeper_name:"luna" ~tool_call_name:"keeper_shell" ~channel_id:"C123"
    ~message_ts:"1765400020.000300" ();
  Fun.protect
    ~finally:(fun () -> Slack_tool_approval.remove_prompt ~approval_id)
    (fun () ->
       let click ?(operator_keeper_authorized = true) ~user_id () =
         Server_slack_event_intake.submit_event ~context_cache:(fresh_context_cache ()) ~app:luna_app
           ~deliver:(fun () -> fail "no reply")
           ~approval_registry:registry ~approval_late_store:late
           ~approval_operator_keeper_authorized:operator_keeper_authorized
           ~edit_message:(fun ~channel_id ~ts ~text ~blocks ->
             edits := (channel_id, ts, text, blocks) :: !edits;
             Ok ())
           ~post_ephemeral:(fun ~authorize:_ ~channel_id ~user_id ?thread_ts ~text () ->
             ephemerals := (channel_id, user_id, thread_ts, text) :: !ephemerals;
             Ok ())
           ingress ~dispatch_for_delivery:unused_approval_dispatch ~clock
           ~base_dir:base
           (Gw.Tool_approval_action
              { channel_id = "C123"
              ; message_ts = "1765400020.000300"
              ; thread_ts = None
              ; user_id
              ; keeper_name = "luna"
              ; approval_id
              ; decision = Slack_tool_approval.Approve
              ; team_id = Some "T123"; user_team_id = Some "T123"
              })
       in
       (match click ~user_id:"UUNKNOWN" () with
        | Ok (Gw.Intentionally_ignored Gw.Observational_event) -> ()
        | Ok _ | Error _ -> fail "an unknown sender cannot approve");
       (match click ~user_id:"U_ANY" () with
        | Ok (Gw.Intentionally_ignored Gw.Observational_event) -> ()
        | Ok _ | Error _ -> fail "a channel participant cannot approve");
       (match click ~user_id:"U_OTHER" () with
        | Ok (Gw.Intentionally_ignored Gw.Observational_event) -> ()
        | Ok _ | Error _ -> fail "a different sender cannot approve");
       (match
          click ~operator_keeper_authorized:false
            ~user_id:"U0OPERATOR" ()
        with
        | Ok (Gw.Intentionally_ignored Gw.Observational_event) -> ()
        | Ok _ | Error _ -> fail "Person Keeper must fail closed");
       drain_keeper_lane ingress ~keeper_name:"luna";
       check int "still pending after all unauthorized attempts" 1
         (List.length (Keeper_tool_approval_registry.pending ~base_path:base registry));
       check int "no chat.update while unauthorized" 0 (List.length !edits);
       check int "ephemeral refusal sent for every unauthorized click" 4
         (List.length !ephemerals);
       expect_ingress (click ~user_id:"U0OPERATOR" ());
       check bool "registered owner settles the wait" true
         (Eio.Promise.await outcome_p
          = Keeper_tool_approval_registry.Answered
              Keeper_tool_approval_registry.Approve);
       drain_keeper_lane ingress ~keeper_name:"luna";
       check int "chat.update ran once for operator" 1 (List.length !edits))

let test_tool_approval_app_channel_keeper_and_spoof_guards () =
  with_control_owner @@ fun env sw base ->
  let clock = Eio.Stdenv.clock env in
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let registry = Keeper_tool_approval_registry.create () in
  let late = Keeper_late_approval.create () in
  let approval_id = "ap-spoof-guard" in
  let edits = ref [] in
  let ephemerals = ref [] in
  let registered_p, registered_r = Eio.Promise.create () in
  let outcome_p, outcome_r = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    let outcome =
      Keeper_tool_approval_registry.await ~base_path:base registry ~clock
        ~on_registered:(fun () -> Eio.Promise.resolve registered_r ())
        ~keeper_name:"sol" ~tool_call_id:"tc-sol" ~approval_id
        ~tool_name:"keeper_shell" ~args:"{}" ~question:"Allow?" ~because:"policy"
        ~timeout_sec:5.0
    in
    Eio.Promise.resolve outcome_r outcome);
  Eio.Promise.await registered_p;
  Slack_tool_approval.register_prompt ~approval_id ~tool_call_id:"tc-sol"
    ~registration:(control_registration "sol")
    ~keeper_name:"sol" ~tool_call_name:"keeper_shell" ~channel_id:"D777"
    ~message_ts:"1765400020.000400" ();
  Fun.protect
    ~finally:(fun () -> Slack_tool_approval.remove_prompt ~approval_id)
    (fun () ->
       let send ?(app = sol_app) ~channel_id ~message_ts ~keeper_name
           ~approval_id ~user_id () =
         Server_slack_event_intake.submit_event ~context_cache:(fresh_context_cache ()) ~app ~deliver:(fun () -> fail "no reply")
           ~approval_registry:registry ~approval_late_store:late
           ~approval_operator_keeper_authorized:true
           ~edit_message:(fun ~channel_id ~ts ~text ~blocks ->
             edits := (channel_id, ts, text, blocks) :: !edits;
             Ok ())
           ~post_ephemeral:(fun ~authorize:_ ~channel_id ~user_id ?thread_ts ~text () ->
             ephemerals := (channel_id, user_id, thread_ts, text) :: !ephemerals;
             Ok ())
           ingress ~dispatch_for_delivery:unused_approval_dispatch ~clock
           ~base_dir:base
           (Gw.Tool_approval_action
              { channel_id
              ; message_ts
              ; thread_ts = None
              ; user_id
              ; keeper_name
              ; approval_id
              ; decision = Slack_tool_approval.Approve
              ; team_id = Some "T123"; user_team_id = Some "T123"
              })
       in
       (* A click naming sol from another channel -> rejected. *)
       (match
          send ~channel_id:"C123" ~message_ts:"1765400020.000400"
            ~keeper_name:"sol" ~approval_id ~user_id:"U0OPERATOR" ()
        with
        | Ok (Gw.Intentionally_ignored Gw.Observational_event) -> ()
        | Ok _ | Error _ -> fail "cross-keeper click on another channel must be ignored");
       (* Forged message_ts in the right channel -> rejected. *)
       (match
          send ~channel_id:"D777" ~message_ts:"1765400099.999999"
            ~keeper_name:"sol" ~approval_id ~user_id:"U0OPERATOR" ()
        with
        | Ok (Gw.Intentionally_ignored Gw.Observational_event) -> ()
        | Ok _ | Error _ -> fail "forged message_ts must be ignored");
       (* Unknown approval_id -> ephemeral notice, never calls edit_message. *)
       (match
          send ~channel_id:"D777" ~message_ts:"1765400020.000400"
            ~keeper_name:"sol" ~approval_id:"ap-unknown" ~user_id:"U0OPERATOR" ()
        with
        | Ok (Gw.Intentionally_ignored Gw.Observational_event) -> ()
        | Ok _ | Error _ -> fail "unknown approval_id must be ignored");
       drain_keeper_lane ingress ~keeper_name:"sol";
       check int "no chat.update for spoofed or unknown clicks" 0
         (List.length !edits);
       check int "ephemeral sent for unknown/expired approval_id" 1
         (List.length !ephemerals);
       (* Only sol's app settles sol's prompt: another Keeper's app is
          refused, and so is a click naming another Keeper. *)
       (match
          send ~app:luna_app ~channel_id:"D777"
            ~message_ts:"1765400020.000400" ~keeper_name:"sol" ~approval_id
            ~user_id:"U0OPERATOR" ()
        with
        | Ok (Gw.Intentionally_ignored Gw.Observational_event) -> ()
        | Ok _ | Error _ -> fail "another Keeper's app must not settle sol's prompt");
       (match
          send ~channel_id:"D777"
            ~message_ts:"1765400020.000400" ~keeper_name:"luna" ~approval_id
            ~user_id:"U0OPERATOR" ()
        with
        | Ok (Gw.Intentionally_ignored Gw.Observational_event) -> ()
        | Ok _ | Error _ -> fail "an app must reject another keeper name");
       expect_ingress
         (send ~channel_id:"D777" ~message_ts:"1765400020.000400"
            ~keeper_name:"sol" ~approval_id ~user_id:"U0OPERATOR" ());
       check bool "the Keeper's app settles its own wait" true
         (Eio.Promise.await outcome_p
          = Keeper_tool_approval_registry.Answered
              Keeper_tool_approval_registry.Approve);
       drain_keeper_lane ingress ~keeper_name:"sol";
       check int "chat.update ran once via the Keeper's app" 1 (List.length !edits))

let test_tool_approval_late_answer_remembered () =
  with_control_owner @@ fun env sw base ->
  let clock = Eio.Stdenv.clock env in
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let registry = Keeper_tool_approval_registry.create () in
  let late = Keeper_late_approval.create () in
  let approval_id = "ap-late-1" in
  let args_json = `Assoc [ "cmd", `String "status" ] in
  let now = Eio.Time.now clock in
  let slack_registration = control_registration "luna" in
  Keeper_late_approval.note_timed_out late ~now ~slack_registration
    ~slack_owner_registration:slack_registration
    ~base_path:base ~keeper_name:"luna" ~tool_call_id:"tc-late" ~approval_id
    ~tool_name:"keeper_shell" ~args:args_json ();
  Slack_tool_approval.register_prompt ~approval_id ~tool_call_id:"tc-late"
    ~registration:slack_registration
    ~keeper_name:"luna" ~tool_call_name:"keeper_shell" ~channel_id:"C123"
    ~message_ts:"1765400020.000500" ~now ();
  (* Simulate Keeper_chat_slack processing Tool_approval_settled { Timed_out }. *)
  ignore
    (Slack_tool_approval.mark_timed_out ~now ~approval_id
       ~expires_at:(Keeper_late_approval.pending_deadline late
         ~base_path:base ~keeper_name:"luna" ~tool_call_id:"tc-late" ~approval_id)
     : Slack_tool_approval.active_prompt option);
  let edits = ref [] in
  Fun.protect
    ~finally:(fun () -> Slack_tool_approval.remove_prompt ~approval_id)
    (fun () ->
       let send_click () =
         Server_slack_event_intake.submit_event ~context_cache:(fresh_context_cache ()) ~app:luna_app
           ~deliver:(fun () -> fail "no reply")
           ~approval_registry:registry ~approval_late_store:late
           ~approval_operator_keeper_authorized:true
           ~edit_message:(fun ~channel_id ~ts ~text ~blocks ->
             edits := (channel_id, ts, text, blocks) :: !edits;
             Ok ())
           ~post_ephemeral:(fun ~authorize:_ ~channel_id:_ ~user_id:_ ?thread_ts:_ ~text:_ () ->
             Ok ())
           ingress ~dispatch_for_delivery:unused_approval_dispatch ~clock
           ~base_dir:base
           (Gw.Tool_approval_action
              { channel_id = "C123"
              ; message_ts = "1765400020.000500"
              ; thread_ts = None
              ; user_id = "U0OPERATOR"
              ; keeper_name = "luna"
              ; approval_id
              ; decision = Slack_tool_approval.Approve
              ; team_id = Some "T123"; user_team_id = Some "T123"
              })
       in
       let keeper_name = luna_app.keeper_name in
       let bot, token = Option.get (Slack_apps.open_keeper_bot ~keeper_name) in
       let pending bot_token bot =
         Slack_apps.upsert_keeper_app ~keeper_name (Slack_apps.Bot_checked { bot_token; bot })
       in
       let raw_socket app =
         Server_slack_gateway_app.from_current_socket ~app (fun () -> fail "an unverified socket submitted work")
       in
       let ignored = function
         | Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed) -> ()
         | Ok _ | Error _ -> fail "a displaced app must not keep this click pending"
       in
       let retry = function
         | Error (Gw.Retryable_refusal _) -> ()
         | Ok _ -> fail "the current socket must retry after verification"
       in
       pending token { bot with team_id = "TREPLACEMENT" };
       ignored (raw_socket luna_app);
       pending "other-credential" bot;
       ignored (raw_socket luna_app);
       ignored (send_click ());
       pending token bot;
       retry (raw_socket luna_app);
       retry (send_click ());
       check int "no edit before verification" 0 (List.length !edits);
       check bool "the late question remains available" true
         (Option.is_some (Slack_tool_approval.find_prompt ~now ~approval_id));
       (match Slack_apps.claim_keeper_hello ~keeper_name ~bot ~app_id:(Some bot.bot_app_id) with
        | Ok () -> ()
        | Error _ -> fail "the original app did not reopen");
       expect_ingress (send_click ());
       (* A second late click is consumed and ignored. *)
       (match send_click () with
        | Ok (Gw.Intentionally_ignored Gw.Observational_event) -> ()
        | Ok _ | Error _ -> fail "second late click must be ignored");
       drain_keeper_lane ingress ~keeper_name:"luna";
       check int "chat.update replaced buttons once on late approval" 1
         (List.length !edits);
       check bool "a Slack decision cannot authorize an ordinary call" true
         (Keeper_late_approval.take late ~now:(Eio.Time.now clock)
            ~base_path:base ~keeper_name:"luna" ~tool_name:"keeper_shell"
            ~args:args_json () = None);
       let retry () =
         Keeper_late_approval.take_reviewed late ~now:(Eio.Time.now clock) ~slack_registration
           ~base_path:base ~keeper_name:"luna" ~tool_name:"keeper_shell"
           ~args:args_json ()
       in
       check bool "the retry carries the Slack account that approved" true
         (retry ()
          = Some (Keeper_tool_approval_registry.Approve,
                  Some (Outside_text_laws.Slack_account (Some "T123", "U0OPERATOR"))));
       check bool "the same approval cannot be used twice" true (retry () = None))

let suites =
  [ ( "approvals and stops"
    , [ test_case "viewing context metadata and observational agent_view events" `Quick
            test_viewing_context_metadata_and_observational_agent_events
      ; test_case "viewing context cache populated by app_context_changed/app_home_opened and consulted on inbound" `Quick
            test_viewing_context_cache_populated_and_consulted_on_inbound
      ; test_case "a feedback click is counted" `Quick test_a_feedback_click_is_counted
      ; test_case "authorized Slack click settles Approve and Deny" `Quick
            test_tool_approval_authorized_approve_and_deny
      ; test_case "only the current owner can see why an earlier approval button was refused" `Quick
            test_tool_approval_previous_registration
      ; test_case "controls stay with the original Slack registration" `Quick
            test_controls_stay_with_the_original_registration
      ; test_case "a person's Keeper asks about a held call" `Quick
            test_a_persons_keeper_asks_about_a_held_call
      ; test_case "unauthorized bystander in a channel cannot settle" `Quick
            test_tool_approval_bystander_refused_and_requester_still_settles
      ; test_case "only the registered owner approves" `Quick
            test_tool_approval_uses_registered_owner
      ; test_case "app, channel, keeper, and message_ts spoof guards" `Quick
            test_tool_approval_app_channel_keeper_and_spoof_guards
      ; test_case "late Slack click after timeout remembers once for retry" `Quick
            test_tool_approval_late_answer_remembered
      ; test_case "the stop button stops only its thread's work" `Quick
            test_the_stop_button_stops_only_its_threads_work
      ; test_case "a Slack Connect guest stops only their current invitation" `Quick
            test_a_guest_stops_only_their_own_invitation
      ; test_case "a stop checks every running and requeued batch member" `Quick
            test_a_stop_checks_every_frozen_member
      ; test_case "a running stop requires live authority" `Quick
            test_a_stop_rechecks_before_interrupting
      ; test_case "a deferred stop rechecks after the publisher finishes" `Quick
            test_a_stop_rechecks_after_the_publisher_finishes
      ] )
  ]
