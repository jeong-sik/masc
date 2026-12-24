open Alcotest
open Masc

module Broadcast = Server_dashboard_observation_broadcast
module Commit = Dashboard_observation_commit

let with_workspace f =
  Eio_main.run (fun env ->
    Masc_test_deps.ensure_rng_initialized ();
    let previous_fs = Fs_compat.get_fs_opt () in
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    let base_path = Masc_test_deps.setup_test_workspace () in
    Fun.protect ~finally:(fun () ->
      Dashboard_cache.invalidate_all ();
      Masc_test_deps.cleanup_test_workspace base_path;
      match previous_fs with
      | Some fs -> Fs_compat.set_fs fs
      | None -> Fs_compat.clear_fs ()) (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path in
        (* Fixture deadlock watchdog only; no product observation cadence. *)
        Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 10.0
          (fun () -> f env state)))
;;

let observation (event : Sse.external_event) =
  match event.ext_payload with
  | `Assoc fields ->
      (match Workspace_dataset_event.of_fields fields with
       | Ok (Dashboard_observation payload) -> Some payload
       | Ok (Repositories | Candle_ledger | Candle_shop_receipts | Backlog | Verification_requests | Harness_verdicts | Goals
           | Runtime_config | Keeper_metrics _
           | Clients | Account_emails | Provider_usage | Provider_standing
           | Keeper_costs | Runtime_probe | Runtime_metrics | Lanes
           | Machine_live _ | Play_room _ | Lane_addons _ | Browser_observation _
           | Keeper_oauth_attempts _ | Memory_health _ | World_memory | Play_seats | Patchbay
           | Runtime_alerts)
       | Error _ -> None)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None
;;

let subscribe ~sw callback =
  let id = "dashboard-commit-test:" ^ Random_id.uuid_v7 () in
  Sse.subscribe_external ~may_read:(fun _ -> true) ~id ~callback ();
  Eio.Switch.on_release sw (fun () -> Sse.unsubscribe_external id)
;;

let test_actual_leaf_commit_visible_on_notice () =
  let module Api = Server_dashboard_http_agent_api in
  with_workspace (fun env state ->
    let config = Mcp_server.workspace_config state in
    let tool_name = "isolated-observed-tool" in
    let request : Api.tool_series_request =
      { since_hours = 1.; width = Tool_metrics_series.Hour; utc_offset_min = 0; tool_name = Some tool_name }
    in
    let calls () =
      match Api.tool_series_snapshot ~config ~request
              ~clock:(fun () -> Float.succ (Time_compat.now ())) with
      | Error detail -> fail detail
      | Ok snapshot -> Yojson.Safe.Util.(snapshot.json |> member "total" |> member "call_count" |> to_int)
    in
    Fun.protect ~finally:Tool_metrics_persist.reset_for_testing (fun () ->
      check int "the filtered window starts empty" 0 (calls ());
      let delivered = Eio.Stream.create 1 in
      Eio.Switch.run (fun sw ->
        subscribe ~sw (fun event ->
          match observation event with
          | Some { topic = `Tool_metrics; scope = `Workspace } -> Eio.Stream.add delivered ()
          | Some _ | None -> ());
        Broadcast.install ~state ~sw ~mono_clock:(Eio.Stdenv.mono_clock env);
        Tool_metrics_persist.enqueue ~base_path:config.base_path
          (Tool_result.Completed
             { retained_artifacts = []; content_blocks = None; tool_name
             ; data = `Null; metadata = None; duration_ms = 1. });
        Eio.Stream.take delivered;
        check int "the consumer sees the committed call" 1 (calls ()))))
;;

let test_blocked_fanout_preserves_writer_and_trailing_change () =
  with_workspace (fun env state ->
    let release, resolve = Eio.Promise.create () in
    let started = Eio.Stream.create 1 and other = Eio.Stream.create 1 in
    let metric_notices = ref 0 and attribution_notices = ref 0 in
    Eio.Switch.run (fun sw ->
      subscribe ~sw (fun event ->
        match observation event with
        | Some { topic = `Tool_metrics; scope = `Workspace } ->
            incr metric_notices;
            Eio.Stream.add started ();
            if !metric_notices = 1 then Eio.Promise.await release
        | Some { topic = `Attribution; scope = `Workspace } ->
            incr attribution_notices;
            Eio.Stream.add other ()
        | Some _ | None -> ());
      Broadcast.install ~state ~sw ~mono_clock:(Eio.Stdenv.mono_clock env);
      Tool_metrics.clear ();
      Eio.Stream.take started;
      (* This returns while the first delivery is still suspended. *)
      Tool_metrics.clear ();
      Dashboard_attribution.record
        (Attribution.passed ~origin:Det ~gate:"isolated-observation" ~evidence:`Null);
      Eio.Stream.take other;
      check int "another read model publishes independently" 1 !attribution_notices;
      Eio.Promise.resolve resolve ();
      Eio.Stream.take started;
      check int "an in-flight change is still published" 2 !metric_notices);
    (* Normal return retires both source listeners and quiet workers. *)
    Tool_metrics.clear ();
    Commit.process_written `Attribution;
    check int "released source cannot publish" 2 !metric_notices)
;;

let test_actual_activity_and_runtime_sample_wake_their_readers () =
  with_workspace (fun env state ->
    let config = Mcp_server.workspace_config state in
    let notices = Eio.Stream.create 2 in
    Eio.Switch.run (fun sw ->
      subscribe ~sw (fun event ->
        match observation event with
        | Some { topic = (`Activity | `Runtime_observables) as topic; scope = `Workspace } ->
            Eio.Stream.add notices topic
        | Some _ | None -> ());
      Broadcast.install ~state ~sw ~mono_clock:(Eio.Stdenv.mono_clock env);
      let value = Activity_graph.emit config ~kind:"isolated.source-commit"
          ~payload:(`Assoc ["fixture", `Bool true]) () in
      check bool "the real activity writer precedes its invalidation" true
        (Eio.Stream.take notices = `Activity);
      let rows = Activity_graph.list_events config ~after_seq:0 ~limit:1 ~keep:(fun _ -> true) () in
      check bool "the event consumer can read the actual durable row" true
        (List.exists (fun (row : Activity_graph.event) -> row.seq = value.seq) rows);
      ignore (Otel_runtime_observables.For_testing.write_samples_to_store
        ~masc_root:(Workspace.masc_dir config) ());
      check bool "a completed runtime sample wakes its own reader" true
        (Eio.Stream.take notices = `Runtime_observables)))
;;

let test_canonical_keeper_commit_keeps_its_reader_scope () =
  with_workspace (fun env state ->
    let config = Mcp_server.workspace_config state in
    let composite = Server_dashboard_http_keeper_api_types.keeper_composite_cache_key
        ~base_path:config.base_path "exact-keeper" in
    let trace filter limit = Server_dashboard_http_keeper_api_types.keeper_runtime_trace_cache_key
        config "exact-keeper" ~trace_id:filter ~limit () in
    let traces = [trace "one" 1; trace "two" 2] in
    List.iter (fun key -> ignore (Dashboard_cache.get_or_compute key ~ttl:60.0
      (Pool_work.cpu ~name:__FUNCTION__ (fun () -> `String "old selection"))))
      (composite :: traces);
    let notices = Eio.Stream.create 2 in
    Eio.Switch.run (fun sw ->
      subscribe ~sw (fun event ->
        match observation event with
        | Some { topic = (`Keeper_row | `Keeper_runtime_trace) as topic; _ } as payload ->
            let keys = if topic = `Keeper_row then [composite] else traces in
            List.iter (fun key -> check bool "every affected cache selection is retired first"
              true (Option.is_none (Dashboard_cache.peek key))) keys;
            Eio.Stream.add notices payload
        | Some _ | None -> ());
      Broadcast.install ~state ~sw ~mono_clock:(Eio.Stdenv.mono_clock env);
      Keeper_row_broadcast.changed ~keeper_name:"exact-keeper";
      let first = Eio.Stream.take notices in
      let second = Eio.Stream.take notices in
      check bool "canonical row publication preserves the exact Keeper" true
        (List.for_all (function
          | Some { Sse_event.Types.scope = `Keeper "exact-keeper"; _ } -> true
          | Some _ | None -> false) [first; second])))
;;

(* A queue write sends no row notice (RFC a-notice-names-the-read-that-changed
   §3.5), and the composite holds the queue depth, so the queue notice is the
   one that retires the Keeper's composite before its reader wakes. *)
let test_queue_notice_retires_the_composite_first () =
  with_workspace (fun env state ->
    let config = Mcp_server.workspace_config state in
    let composite = Server_dashboard_http_keeper_api_types.keeper_composite_cache_key
        ~base_path:config.base_path "exact-keeper" in
    ignore (Dashboard_cache.get_or_compute composite ~ttl:60.0
      (Pool_work.cpu ~name:__FUNCTION__ (fun () -> `String "old queue depth")));
    let notices = Eio.Stream.create 1 in
    Eio.Switch.run (fun sw ->
      subscribe ~sw (fun event ->
        match observation event with
        | Some { topic = `Keeper_queue; scope = `Keeper "exact-keeper" } ->
            check bool "the composite is retired before the queue notice" true
              (Option.is_none (Dashboard_cache.peek composite));
            Eio.Stream.add notices ()
        | Some _ | None -> ());
      Broadcast.install ~state ~sw ~mono_clock:(Eio.Stdenv.mono_clock env);
      Option.iter
        (fun about ->
          Sse.broadcast_to ~about Sse.Observers
            (Keeper_event_queue_changed_event.to_json ~keeper_name:"exact-keeper"))
        (Keeper_event_topic.of_keeper_name "exact-keeper");
      Eio.Stream.take notices))
;;

let test_only_scheduled_writes_publish_schedule_notice () =
  with_workspace (fun env state ->
    let module Queue = Keeper_event_queue_persistence in
    let base_path = (Mcp_server.workspace_config state).base_path in
    let keeper_name = "scheduled-keeper" in
    let occurrence_id = "schedule-due:fixture" in
    let stimulus : Keeper_event_queue.stimulus =
      { post_id = occurrence_id
      ; urgency = Keeper_event_queue.Normal
      ; arrived_at = 1234.5
      ; payload = Schedule_due
          { occurrence_id; schedule_instance_id = "fixture-instance"
          ; schedule_id = "fixture-schedule"; due_at = 1200.0
          ; payload_digest = "fixture-digest"; title = None
          ; message = "Scheduled test wake"; result_delivery = None }
      }
    in
    let enqueue stimulus =
      match Queue.enqueue_stimulus_if_absent_result ~base_path ~keeper_name stimulus with
      | Ok Enqueued -> ()
      | Ok Already_present -> fail "test stimulus was already present"
      | Error message -> fail message
    in
    let pending_selection ~keeper_name stimulus =
      let selections = match Queue.pending_selections_result ~base_path ~keeper_name with
        | Ok selections -> selections
        | Error message -> fail message
      in
      match List.find_opt
          (fun (item : Keeper_event_queue_state.pending_selection) -> item.source = stimulus)
          selections with
      | Some item -> item
      | None -> fail "could not select the pending stimulus"
    in
    let fresh_transition = function
      | Ok (Queue.Transition_applied receipt) -> receipt
      | Ok (Queue.Transition_already_applied _) -> fail "test transition was already applied"
      | Ok (Queue.Transition_committed_followup_failed { detail; _ }) | Error detail -> fail detail
    in
    let cancel ~keeper_name stimulus =
      let selection = pending_selection ~keeper_name stimulus in
      let cancellation : Queue.accepted_cancellation =
        { source = stimulus
        ; source_incarnation = selection.admitted_revision
        ; operator_operation_id = "cancel-" ^ stimulus.post_id
        ; reason = "test cancellation"
        }
      in
      Queue.cancel_pending_accepted_result ~base_path ~keeper_name
        ~applied_at:1237.0 ~cancellation ()
      |> fresh_transition
    in
    let retire ~keeper_name (receipt : Keeper_event_queue_state.transition_receipt) =
      match Keeper_reaction_ledger.project_event_queue_transition_outbox_result
              ~base_path ~keeper_name ~expected_transition_id:receipt.transition_id with
      | Ok () -> ()
      | Error detail -> fail detail
    in
    (* An unrelated write can happen on the same Keeper while its scheduled
       stimulus is still pending. That must not restart the Inbox page scan. *)
    enqueue stimulus;
    let ordinary : Keeper_event_queue.stimulus =
      { post_id = "ordinary-stimulus"
      ; urgency = Keeper_event_queue.Normal
      ; arrived_at = 1235.0
      ; payload = Bootstrap
      }
    in
    let keys = List.map
      (fun active_only ->
        Server_dashboard_http_core_cache.scheduled_automation_cache_key ~base_path ~active_only)
      [false; true] in
    let delivered = Eio.Stream.create 1 in
    Eio.Switch.run (fun sw ->
      let notices = ref 0 in
      let unsubscribe_commits = Commit.subscribe (function
        | Workspace { payload = { topic = `Scheduled_automation; _ }; _ }
        | Process `Scheduled_automation -> incr notices
        | Workspace _ | Process _ -> ())
      in
      Eio.Switch.on_release sw unsubscribe_commits;
      subscribe ~sw (fun event ->
        match observation event with
        | Some { topic = `Scheduled_automation; scope = `Workspace } ->
            Eio.Stream.add delivered
              (List.for_all (fun key -> Option.is_none (Dashboard_cache.peek key)) keys)
        | Some _ | None -> ());
      Broadcast.install ~state ~sw ~mono_clock:(Eio.Stdenv.mono_clock env);
      Server_keeper_event_queue_broadcast.install ~sw;
      Eio.Switch.on_release sw (fun () ->
        Queue.install_state_change_observer (fun ~base_path:_ ~keeper_name:_ -> ());
        Keeper_reaction_ledger.install_state_change_observer
          (fun ~base_path:_ ~keeper_name:_ _ -> ()));
      enqueue ordinary;
      Keeper_reaction_ledger.record_event_queue_stimulus ~base_path ~keeper_name ordinary;
      Keeper_reaction_ledger.record_event_queue_turn_started ~base_path ~keeper_name ordinary;
      Keeper_reaction_ledger.record_event_queue_turn_finished ~base_path ~keeper_name
        ~disposition:Keeper_reaction_ledger.Turn_disposition.Failed ordinary;
      retire ~keeper_name (cancel ~keeper_name ordinary);
      check int "ordinary queue and reaction writes do not publish a schedule notice" 0 !notices;
      let expect_notice label write =
        List.iter (fun key -> ignore (Dashboard_cache.get_or_compute key ~ttl:60.0
          (Pool_work.cpu ~name:__FUNCTION__ (fun () -> `String "old schedule list")))) keys;
        let result = write () in
        check bool "both owner cache entries retire synchronously" true
          (List.for_all (fun key -> Option.is_none (Dashboard_cache.peek key)) keys);
        check bool label true (Eio.Stream.take delivered);
        result
      in
      let alias = Common.masc_dir_from_base_path ~base_path in
      expect_notice "scheduled stimulus retires both lists before the workspace notice"
        (fun () -> Keeper_reaction_ledger.record_event_queue_stimulus ~base_path:alias ~keeper_name stimulus);
      expect_notice "a scheduled turn started through an alias retires both owner lists"
        (fun () -> Keeper_reaction_ledger.record_event_queue_turn_started
            ~base_path:alias ~keeper_name stimulus);
      expect_notice "scheduled turn finish retires both lists before the workspace notice"
        (fun () -> Keeper_reaction_ledger.record_event_queue_turn_finished ~base_path:alias ~keeper_name
          ~disposition:Keeper_reaction_ledger.Turn_disposition.Failed stimulus);
      let target_keeper = "schedule-transfer-target" in
      let selection = pending_selection ~keeper_name stimulus in
      let target_trace_id = match Keeper_id.Trace_id.of_string "fixture-transfer-trace" with
        | Ok trace_id -> trace_id
        | Error message -> fail message
      in
      let transfer : Queue.accepted_transfer =
        { source = stimulus
        ; source_incarnation = selection.admitted_revision
        ; operator_operation_id = "transfer-scheduled-stimulus"
        ; from_keeper = keeper_name
        ; to_keeper = target_keeper
        ; target_trace_id
        }
      in
      let transfer_receipt = expect_notice "scheduled transfer retires both lists at WAL commit"
          (fun () ->
            Queue.transfer_pending_accepted_result ~base_path ~keeper_name
              ~applied_at:1236.0 ~transfer ()
            |> fresh_transition) in
      expect_notice "scheduled transfer publishes after the source outbox retires"
        (fun () -> retire ~keeper_name transfer_receipt);
      let project_transfer () =
        match Queue.project_accepted_transfer_guarded_result
                ~history:(Keeper_reaction_ledger.transfer_history ~base_path ~keeper_name:target_keeper)
                ~authorize_first_projection:(fun () -> Ok ())
                ~after_commit:ignore ~base_path ~keeper_name:target_keeper ~transfer with
        | Ok (Transfer_projection_result result) -> result
        | Ok (First_projection_rejected _) -> fail "test transfer authorization was rejected"
        | Error detail -> fail detail
      in
      let projected = expect_notice "first target admission retires both lists" project_transfer in
      check bool "the first target admission projected the source" true (projected = Transfer_projected);
      check bool "the same target binding is already projected" true (project_transfer () = Transfer_already_projected);
      check int "a target admission replay stays quiet" 6 !notices;
      let receipt = expect_notice "scheduled cancellation retires both lists at WAL commit"
          (fun () -> cancel ~keeper_name:target_keeper stimulus) in
      expect_notice "scheduled cancellation wakes readers again after ledger projection"
        (fun () -> retire ~keeper_name:target_keeper receipt);
      retire ~keeper_name:target_keeper receipt;
      check int "each scheduled change publishes once and replay remains quiet" 8 !notices))
;;

(* A lane's mode decides which queued rows wait for a person, so a mode change
   names the queue read as well as the policy read. A rule change does not. *)
let test_gate_mode_names_the_queue_read () =
  let names change =
    List.map
      (fun (payload : Sse_event.Types.dashboard_observation_changed_payload) -> payload.topic)
      (Broadcast.observations (Server_observation_input.Gate change))
  in
  List.iter
    (fun (label, change) ->
      check bool (label ^ " names the queue read") true (List.mem `Gate_queue (names change));
      check bool (label ^ " names the policy read") true (List.mem `Gate_policy (names change)))
    [ ("the workspace lane's mode", Server_observation_input.Mode);
      ("the external lane's mode", Server_observation_input.External_mode) ];
  check bool "a rule change leaves the queue read alone" false
    (List.mem `Gate_queue (names Server_observation_input.Rules))
;;

(* Every tool call the Gate allows at once writes [Gate_allowed]. The call never
   waited, so the queue read has nothing new. *)
let test_an_allowed_call_leaves_the_queue_read_alone () =
  let names event =
    List.map
      (fun (payload : Sse_event.Types.dashboard_observation_changed_payload) -> payload.topic)
      (Broadcast.observations
         (Server_observation_input.Keeper_approval_audit { keeper = "piano"; event }))
  in
  check bool "an allowed call does not name the queue read" false
    (List.mem `Gate_queue (names Keeper_approval.Audit.Gate_allowed));
  check bool "an allowed call names the Gate's tool events" true
    (List.mem `Gate_tool_events (names Keeper_approval.Audit.Gate_allowed));
  List.iter
    (fun event ->
      check bool
        (Keeper_approval.Audit.event_to_string event ^ " names the queue read") true
        (List.mem `Gate_queue (names event)))
    Keeper_approval.Audit.[ Pending; Resolved; Summary_updated; Grant_consumed ]
;;

(* The runtime document lists lanes for the Keeper names, the Tools read
   answers one Keeper's tools through its runtime, the Shell counts the Keepers
   and lists their groups, and the MCP client list has a row for each Keeper.
   Nothing else tells their readers that the roster moved. *)
let names_for_the_workspace input topic =
  List.exists
    (fun (payload : Sse_event.Types.dashboard_observation_changed_payload) ->
       payload.topic = topic && payload.scope = `Workspace)
    (Broadcast.observations input)
;;

let test_roster_change_names_every_read_that_lists_keepers () =
  let names = names_for_the_workspace Server_observation_input.Every_keeper_row in
  check bool "a roster change names the runtime document" true (names `Runtime_resolved);
  check bool "a roster change names the Tools read" true (names `Tools);
  check bool "a roster change names the Shell" true (names `Shell);
  check bool "a roster change names the MCP client list" true (names `Ide_presence);
  let phase =
    names_for_the_workspace
      (Server_observation_input.Keeper
         { keeper = "piano"
         ; change =
             Phase
               { previous = Keeper_state_machine.Running
               ; current = Keeper_state_machine.Paused
               }
         })
  in
  check bool "a phase change names the Shell" true (phase `Shell);
  check bool "a phase change names the MCP client list" true (phase `Ide_presence)
;;

(* The publisher here never suspends. *)
let test_a_change_joins_a_key_that_still_waits () =
  let module Notices = Server_workspace_invalidation.Make (String) in
  Eio_main.run (fun env ->
    Eio.Switch.run (fun sw ->
      let order = ref [] in
      let note entry = order := entry :: !order in
      let enqueue =
        Notices.start ~sw ~mono_clock:(Eio.Stdenv.mono_clock env)
          ~publish:(fun key -> note ("publish " ^ key))
      in
      List.iter enqueue [ "a"; "b"; "c" ];
      Eio.Fiber.fork ~sw (fun () ->
        Eio.Fiber.yield ();
        note "write b";
        enqueue "b");
      Eio.Time.sleep (Eio.Stdenv.clock env) 0.05;
      check (list string) "the writer runs between two publications, and its key goes out once"
        [ "publish a"; "write b"; "publish b"; "publish c" ] (List.rev !order)))
;;

let () = run "dashboard commit observation"
  ["production paths", [
    test_case "leaf commit is visible when its notice arrives" `Quick
      test_actual_leaf_commit_visible_on_notice;
    test_case "blocked fanout preserves writer and read debt" `Quick
      test_blocked_fanout_preserves_writer_and_trailing_change;
    test_case "real activity and sample commits wake their readers" `Quick
      test_actual_activity_and_runtime_sample_wake_their_readers;
    test_case "canonical Keeper row retains its scope" `Quick
      test_canonical_keeper_commit_keeps_its_reader_scope;
    test_case "a queue notice retires the Keeper's composite first" `Quick
      test_queue_notice_retires_the_composite_first;
    test_case "scheduled writes alone wake Inbox after cache invalidation" `Quick
      test_only_scheduled_writes_publish_schedule_notice];
   "notice names", [
    test_case "a Gate mode change names the queue read" `Quick
      test_gate_mode_names_the_queue_read;
    test_case "an allowed call leaves the queue read alone" `Quick
      test_an_allowed_call_leaves_the_queue_read_alone;
    test_case "a roster change names every read that lists Keepers" `Quick
      test_roster_change_names_every_read_that_lists_keepers;
    test_case "a change joins a key that still waits" `Quick
      test_a_change_joins_a_key_that_still_waits]]
;;
