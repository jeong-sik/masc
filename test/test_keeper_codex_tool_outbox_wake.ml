open Alcotest
open Masc

let get = function Ok value -> value | Error detail -> fail detail
let keeper_name = "result-owner"

(* Taken before any case loads a file: a server that runs no settings. *)
let no_settings = Runtime_config_commit.For_testing.snapshot ()

let with_workspace f =
  let base_path = Filename.temp_file "masc_tool_result_wake_" "" in
  Unix.unlink base_path;
  Unix.mkdir base_path 0o700;
  let config = Workspace.default_config base_path in
  let runtime_snapshot = Runtime_config_commit.For_testing.snapshot () in
  let catalog_snapshot = Llm_provider.Catalog_snapshot.current () in
  let path = Filename.concat base_path "runtime.toml" in
  let toml = {|[providers.codex]
protocol = "codex-app-server"
command = "/bin/false"
[runtime]
default = "main"
[runtime.orders.main]
steps = [{ service = "codex", model = "gpt-fixture", accounts = ["codex"] }]
[runtime.services.codex.models.gpt-fixture]
max-context = 400000
|} in
  Fun.protect
    ~finally:(fun () ->
      Runtime_config_commit.For_testing.restore runtime_snapshot;
      (Llm_provider.Catalog_snapshot.publish catalog_snapshot);
      Keeper_registry.For_testing.unregister ~base_path keeper_name;
      ignore (Workspace.reset config))
    (fun () -> Eio_main.run (fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      Fun.protect ~finally:Fs_compat.clear_fs (fun () ->
        Fs_compat.save_file path toml;
        get (Runtime.init_default ~config_path:path);
        Masc_test_deps.declare_fixture_keeper ~base_path ~sandbox_image:"base"
          ~sandbox_profile:(Some Keeper_types_profile.Docker) keeper_name;
        let meta = get (Masc_test_deps.meta_of_json_fixture
          (`Assoc ["name",`String keeper_name])) in
        let meta = get (Keeper_meta_contract.effective_meta_result ~base_path meta) in
        ignore (get (Keeper_meta_store.replace_snapshot config meta));
        ignore (Keeper_registry.register_offline ~base_path keeper_name meta);
        f config meta env)))

let receipt turn_id : Keeper_client_tool_outbox.receipt =
  {thread_id="thread-original";turn_id;call_id="call-original";
   tool_name="Execute";arguments=Keeper_client_tool_outbox.Known (`Assoc ["command",`String "effect-already-completed"]);
   response=`String "private-completed-result"}

let retain config result =
  get (Keeper_client_tool_outbox.retain ~origin:(Keeper_continuation_channel.unrouted "test receipt") ~base_path:config.Workspace.base_path ~keeper_name result)
let snapshot config =
  get (Keeper_client_tool_outbox.load ~base_path:config.Workspace.base_path ~keeper_name ~viewer:Keeper_client_tool_outbox.Unowned_only)
let pending config =
  get (Keeper_registry_event_queue.pending_selections_result
    ~base_path:config.Workspace.base_path keeper_name)
let only_selection config =
  match pending config with [selection] -> selection | _ -> fail "expected one pending receipt hint"
let notify config =
  get (Keeper_client_tool_outbox_wake.notify ~base_path:config.Workspace.base_path ~keeper_name
       |> Result.map_error Keeper_client_tool_outbox_wake.notify_error_to_string)
let pulse config =
  Eio.Switch.run (fun sw ->
    let recovery =
      Keeper_client_tool_outbox_wake.create ~config
        ~settle_open_runs:Keeper_execute_background.settle_open_runs
        ~settle_lost_waits:Keeper_receipt_wait_sweep.settle_lost in
    Keeper_client_tool_outbox_wake.pulse ~sw recovery;
    Keeper_client_tool_outbox_wake.pulse ~sw recovery)

let test_restart_discovers_and_deduplicates () =
  with_workspace (fun config _ _ ->
    retain config (receipt "turn-1");
    check int "persisting a result is not notification" 0 (List.length (pending config));
    pulse config;
    let selection = only_selection config in
    let receipt_id = match Keeper_client_tool_outbox.receipt_ids (snapshot config) with
      | [id] -> id | _ -> fail "expected one durable result" in
    (match selection.source.payload with
     | Keeper_event_queue.Tool_result_ready { tr_receipt_id = id; _ } -> check string "exact pointer" receipt_id id
     | Board_signal _ | Board_routing_pending _ | Board_attention _ | Bootstrap
     | Schedule_due _ | Connector_attention _ | Hitl_resolved _ | Ask_answered _
     | Completion_authority_rejected _ | Task_cancelled _ | Workspace_message _
     | Delegate_completed _ | Check_run_finished _ | Fork_completed _
     | Task_outcome _ | Patchbay_event _ ->
       fail "recovery must enqueue a typed result pointer");
    let encoded = Keeper_event_queue.stimulus_to_yojson selection.source in
    let decoded = get (Keeper_event_queue.stimulus_of_yojson encoded) in
    check bool "typed pointer survives durable queue wire format" true
      (Keeper_event_queue.stimulus_identity_equal selection.source decoded);
    let public = Yojson.Safe.to_string encoded in
    check bool "result body is not copied to the queue" false
      (String_util.contains_substring public "private-completed-result");
    notify config;
    pulse config;
    check int "fresh supervisor and repeated notify share one pending event" 1
      (List.length (pending config));
    check int "notification is not receipt ACK" 1
      (List.length (Keeper_client_tool_outbox.receipt_ids (snapshot config))))

(* #57328: the wake carries the channel the receipt's call came from, read
   from the receipt itself, and a woken turn continues on it. *)
let test_wake_carries_the_receipt_origin () =
  with_workspace (fun config _ _ ->
    let channel =
      get
        (Keeper_continuation_channel.discord ~guild_id:(Some "guild-1")
           ~channel_id:"channel-1" ~parent_channel_id:None ~thread_id:None
           ~reply_to_message_id:"message-1" ~user_id:"user-1" ())
    in
    get
      (Keeper_client_tool_outbox.retain ~origin:channel
         ~base_path:config.Workspace.base_path ~keeper_name (receipt "turn-discord"));
    notify config;
    let selection = only_selection config in
    (match selection.source.payload with
     | Keeper_event_queue.Tool_result_ready { tr_channel; _ } ->
       check bool "the wake names the receipt's channel" true
         (Keeper_continuation_channel.same_route channel tr_channel)
     | Board_signal _ | Board_routing_pending _ | Board_attention _ | Bootstrap
     | Schedule_due _ | Connector_attention _ | Hitl_resolved _ | Ask_answered _
     | Completion_authority_rejected _ | Task_cancelled _ | Workspace_message _
     | Delegate_completed _ | Check_run_finished _ | Fork_completed _
     | Task_outcome _ | Patchbay_event _ -> fail "the wake must point at the receipt");
    (match Keeper_event_queue.continuation_channel_of_payload selection.source.payload with
     | Some continued ->
       check bool "the woken turn continues on that channel" true
         (Keeper_continuation_channel.same_route channel continued)
     | None -> fail "a tool result wake must carry its channel");
    let decoded =
      get (Keeper_event_queue.stimulus_of_yojson
             (Keeper_event_queue.stimulus_to_yojson selection.source)) in
    check bool "the channel survives the queue wire" true
      (Keeper_event_queue.stimulus_identity_equal selection.source decoded);
    notify config;
    check int "a second notify of the same receipt adds no row" 1
      (List.length (pending config)))

let test_discovery_publishes_one_revision () =
  with_workspace (fun config meta _ ->
    let module State = Keeper_event_queue_state in
    let base_path = config.Workspace.base_path in
    Keeper_registry.For_testing.unregister ~base_path keeper_name;
    let entry = Keeper_registry.For_testing.register ~base_path keeper_name meta in
    Keeper_wake_flag.set entry.fiber_wakeup false;
    let durable () =
      match Keeper_event_queue_persistence.observe_state_result ~base_path ~keeper_name with
      | Ok state -> state
      | Error _ -> fail "failed to observe the committed result queue"
    in
    List.iter (fun id -> retain config (receipt id)) ["result-a"; "result-b"; "result-c"];
    let ids = Keeper_client_tool_outbox.receipt_ids (snapshot config) in
    let before = durable () in
    Eio.Fiber.both (fun () -> notify config) (fun () -> notify config);
    let live = Atomic.get entry.event_queue |> Keeper_event_queue.to_list in
    check bool "signal only after publication" true (Keeper_wake_flag.get entry.fiber_wakeup);
    let after = durable () in
    check int64 "one durable publication across both sweeps"
      (Int64.succ (State.revision before)) (State.revision after);
    let selected = State.pending_selections after in
    check (list string) "the committed order is the outbox order" ids
      (List.filter_map Keeper_client_tool_outbox_wake.selected_result selected);
    check bool "the live projection matches the same committed batch" true
      (live = Keeper_event_queue.to_list (State.pending after));
    Keeper_wake_flag.set entry.fiber_wakeup false;
    pulse config;
    check bool "a replay repairs a lost signal" true (Keeper_wake_flag.get entry.fiber_wakeup);
    let replay = durable () in
    check int64 "replay requires no new revision" (State.revision after) (State.revision replay);
    check bool "every admission fence survives the replay" true
      (State.pending_selections replay = selected);
    check (list string) "publication is not a consumer ACK" ids
      (Keeper_client_tool_outbox.receipt_ids (snapshot config)))

let test_invalid_result_does_not_damage_queue () =
  with_workspace (fun config _ _ ->
    retain config (receipt "preserved");
    notify config;
    let base_path = config.Workspace.base_path in
    let selection = only_selection config in
    let invalid =
      { selection.source with post_id = "unrelated"
      ; payload = Tool_result_ready
          { tr_receipt_id = "invalid"
          ; tr_channel = Keeper_continuation_channel.unrouted "no route" } } in
    let outcome =
      Keeper_registry_event_queue.enqueue_durable_result ~base_path keeper_name invalid in
    Keeper_event_queue_persistence.For_testing.reset_snapshot_cache_for_testing ();
    check bool "the last selection reopens intact" true (only_selection config = selection);
    get (Keeper_registry_event_queue.ack_pending_result ~base_path keeper_name ~selection);
    check bool "the writer refused the malformed receipt" true (Result.is_error outcome);
    check int "the original hint could still be consumed" 0 (List.length (pending config)))

let test_repeated_hint_keeps_operator_priority () =
  with_workspace (fun config _ _ ->
    retain config (receipt "prioritized");
    notify config;
    let original = only_selection config in
    let base_path = config.Workspace.base_path in
    ignore (get (Keeper_registry_event_queue.reprioritize_pending_result
      ~base_path keeper_name ~selection:original ~urgency:Keeper_event_queue.Low));
    let changed = only_selection config in
    check bool "a stale selection cannot acknowledge the changed source" true
      (Result.is_error
         (Keeper_registry_event_queue.ack_pending_result ~base_path keeper_name
            ~selection:original));
    notify config;
    check int "renotification cannot append a competing urgent copy" 1 (List.length (pending config));
    let after = only_selection config in
    check bool "the producer preserves the chosen priority" true
      (after.source.urgency = Keeper_event_queue.Low);
    check int64 "retry kept the exact selection" changed.admitted_revision after.admitted_revision;
    check bool "the same arrival stays pending" true (Keeper_event_queue_state.same_entry changed after);
    check int "the result remains unread" 1
      (List.length (Keeper_client_tool_outbox.receipt_ids (snapshot config))))

let test_confirmed_receipts_define_every_lookup () =
  let module Outbox = Keeper_client_tool_outbox in
  with_workspace (fun config _ _ ->
    let producer =
      get (Outbox.host_producer ~base_path:config.Workspace.base_path ~keeper_name
        ~runtime_label:"fixture" ~turn_count:1
        ~origin:(Keeper_continuation_channel.unrouted "fixture"))
    in
    let send invocation_index call_id =
      get (Outbox.retain_host_result_with_delivery producer ~invocation_index ~call_id
        ~tool_name:"Execute" ~arguments:Outbox.Unknown ~response:(`String call_id))
      |> Outbox.mark_response_sent
    in
    send 1 "confirmed";
    send 2 "unconfirmed";
    let frontier = Outbox.close_delivery_frontier producer in
    let ids = Outbox.receipt_ids frontier in
    let committed = get (Outbox.inspect_committed ~base_path:config.Workspace.base_path ~keeper_name) in
    let filenames =
      List.map (fun (path, status) ->
        get status;
        Filename.remove_extension (Filename.basename path)) committed
    in
    check (list string) "frontier follows the committed filenames" filenames ids;
    check (list string) "host and reloaded snapshot order agree" ids
      (Outbox.receipt_ids (snapshot config));
    let filtered = Outbox.retain_confirmed_calls frontier ~call_ids:["confirmed"] in
    let call snapshot receipt_id =
      Option.map (fun (row : Outbox.Summary.t) -> row.call_id)
        (Outbox.receipt_summary snapshot ~receipt_id)
    in
    let only_id = function [id] -> id | _ -> fail "expected one receipt" in
    let confirmed = only_id (Outbox.receipt_ids filtered) in
    let unconfirmed = only_id (List.filter (fun id -> not (String.equal id confirmed)) ids) in
    check (option string) "confirmation kept the intended call" (Some "confirmed")
      (call filtered confirmed);
    check bool "no membership outside the filtered snapshot" false
      (Outbox.contains_receipt filtered ~receipt_id:unconfirmed);
    check (option string) "no summary" None (call filtered unconfirmed);
    check bool "no origin" true
      (Result.is_error (Outbox.receipt_origin filtered ~receipt_id:unconfirmed));
    get (Outbox.acknowledge filtered);
    check (list string) "ACK kept the unconfirmed call" [unconfirmed]
      (Outbox.receipt_ids (snapshot config));
    check (option string) "the original frontier is immutable" (Some "unconfirmed")
      (call frontier unconfirmed))

let registered ~base_path =
  match Keeper_registry.get ~base_path keeper_name with
  | Some entry -> entry
  | None -> fail "missing fixture registration"

(* What [f] returned, and what the Keeper log said about tool results. *)
let with_log f =
  let since_seq =
    match Log.Ring.recent ~limit:1 () with
    | newest :: _ -> newest.Log.Ring.seq
    | [] -> -1
  in
  let result = f () in
  ( result
  , Log.Ring.recent ~module_filter:"Keeper" ~since_seq ~order:`Oldest_first ()
    |> List.filter_map (fun (entry : Log.Ring.entry) ->
      if String_util.contains_substring entry.message "tool result" then Some entry.message
      else None) )

let receipt_id selection =
  Option.get (Keeper_client_tool_outbox_wake.selected_result selection)

let held_line ~(entry : Keeper_registry.registry_entry) ~failure selections =
  Printf.sprintf
    "turn failure: held tool result wakes keeper=%s lane=%s failure=%s receipts=%s"
    keeper_name
    (Keeper_lane.Id.to_string (Keeper_lane.id entry.lane))
    failure
    (String.concat "," (List.map receipt_id selections))

let retired_line ~reason selection =
  Printf.sprintf "turn entry: retired inactive tool result hint keeper=%s receipt=%s reason=%s"
    keeper_name (receipt_id selection) reason

let test_observed_effect_holds_only_selected_wakes () =
  with_workspace (fun config _ _ ->
    let module Wake = Keeper_client_tool_outbox_wake in
    let module Intake = Keeper_heartbeat_stimulus_intake in
    let module Route = Keeper_runtime_failure_route in
    let base_path = config.Workspace.base_path in
    let entry = registered ~base_path in
    let settle route selections = get (Wake.after_failure ~entry ~route ~selections) in
    let reconcile selection =
      get (Intake.reconcile_spent_selection ~config ~keeper_name selection)
    in
    let ids () = Keeper_client_tool_outbox.receipt_ids (snapshot config) in
    retain config (receipt "selected");
    notify config;
    let selected = only_selection config in
    let originals = ids () in
    let fenced displacement = Route.Exhausted_visible_alive
        { terminal = Provider_attempt_effect_fenced displacement } in
    let kept, lines = with_log (fun () ->
      settle (fenced Fenced_observation_unavailable) [ selected ]; reconcile selected) in
    check bool "an unobserved response cannot settle this wake" true
      (kept = Intake.Selection_actionable);
    check (list string) "nothing stopped, nothing logged" [] lines;
    retain config (receipt "outside-batch");
    let retired, lines = with_log (fun () ->
      settle (fenced Fenced_effect_attempted) [ selected ]; reconcile selected) in
    check bool "the failed turn retires only its hint on the next intake" true
      (retired = Intake.Tool_result_hint_retired);
    check (list string) "the log names the stopped result, the failure and the retired hint"
      [ held_line ~entry ~failure:"provider_attempt_effect_fenced" [ selected ]
      ; retired_line ~reason:"held_after_failure" selected ] lines;
    check int "neither result was acknowledged" 2 (List.length (ids ()));
    pulse config;
    let fresh = only_selection config in
    check bool "the other result can still open a turn" true
      (not (Keeper_event_queue.stimulus_identity_equal selected.source fresh.source)
       && reconcile fresh = Intake.Selection_actionable);
    let (), lines = with_log (fun () ->
      settle (Route.Exhausted_visible_alive
        { terminal = Tool_correction_lost Fenced_effect_attempted }) [ selected; fresh ]) in
    check (list string) "one line names every stopped result"
      [ held_line ~entry ~failure:"tool_correction_lost" [ selected; fresh ] ] lines;
    check bool "a lost correction retires the remaining hint" true
      (reconcile fresh = Intake.Tool_result_hint_retired);
    pulse config;
    check int "recovery does not reinsert a held result" 0 (List.length (pending config));
    let all = snapshot config in
    check bool "an independent turn still sees the originals" true
      (List.for_all (fun receipt_id -> Keeper_client_tool_outbox.contains_receipt all ~receipt_id)
         originals && List.length (ids ()) = 2);
    get (Keeper_client_tool_outbox.settle_after_turn all
       ~stop_reason:(Yielded_to_durable_stimulus {turns_used=1;provider_turn_ordinal=1}));
    pulse config;
    check int "checkpoint preserves the review" 0 (List.length (pending config));
    check int "checkpoint keeps both original receipts" 2 (List.length (ids ()));
    retain config (receipt "new-input");
    get (Keeper_client_tool_outbox.settle_after_turn all
       ~stop_reason:(Completed {provider_turn_ordinal=2}));
    check bool "a stopped result that was read is no longer called stopped" true
      (Wake.eligibility (get (Wake.automatic_wakes ~base_path ~keeper_name))
         ~receipt_id:(receipt_id selected)
       = Wake.No_unowned_result);
    pulse config;
    check bool "consumed receipts leave no holds in this lane" true
      (Set_util.StringSet.is_empty (Atomic.get (registered ~base_path).held_result_wakes));
    check int "only the consumed snapshot was acknowledged" 1 (List.length (ids ()));
    check bool "a later result still opens a turn" true
      (reconcile (only_selection config) = Intake.Selection_actionable))

let test_closing_tool_failure_stops_only_after_the_effect_boundary () =
  with_workspace (fun config _ _ ->
    let module Wake = Keeper_client_tool_outbox_wake in
    let module Intake = Keeper_heartbeat_stimulus_intake in
    let entry = registered ~base_path:config.Workspace.base_path in
    let cases =
      let open Tool_result in
      [ Dependency_unavailable; Policy_rejection; Runtime_failure; Workflow_rejection;
        Operator_cancelled ]
      |> List.concat_map (fun failure_class ->
        [failure_class, Proven_post_effect; failure_class, Effect_outcome_unknown])
    in
    List.iteri (fun index (failure_class, disposition) ->
      retain config (receipt (Printf.sprintf "terminal-%d" index));
      notify config;
      let selection = only_selection config in
      let settle effect_disposition =
        let error =
          Keeper_internal_error.core_error_of_masc_internal_error
            (Terminal_effect_failed { failure_class; effect_disposition;
              detail = Agent_core_terminal_effect { detail = "closing tool failed" } })
        in
        let route = Keeper_runtime_failure_route.route_of_error ~boundary:Masc_execution error in
        get (Wake.after_failure ~entry ~route ~selections:[selection]);
        get (Intake.reconcile_spent_selection ~config ~keeper_name selection)
      in
      check bool "pre-effect refusal keeps the original wake" true
        (settle Proven_pre_effect = Intake.Selection_actionable);
      check bool "a closing effect cannot retry its own input" true
        (settle disposition = Intake.Tool_result_hint_retired)) cases;
    pulse config;
    check int "discovery respects every effect review" 0 (List.length (pending config));
    check int "the consumer still owns every ACK" (List.length cases)
      (List.length (Keeper_client_tool_outbox.receipt_ids (snapshot config))))

let test_failed_turn_can_be_notified_again () =
  with_workspace (fun config _ _ ->
    retain config (receipt "turn-1");
    notify config;
    let selection = only_selection config in
    (* Starting/consuming the queue signal is weaker than actual client ACK.
       This is the state left by a refused provider turn with unread receipts. *)
    Keeper_reaction_ledger.record_event_queue_turn_started
      ~base_path:config.Workspace.base_path ~keeper_name selection.source;
    get (Keeper_registry_event_queue.ack_pending_result
      ~base_path:config.Workspace.base_path keeper_name ~selection);
    check int "first queue hint consumed" 0 (List.length (pending config));
    pulse config;
    let repeated = only_selection config in
    check bool "same durable receipt may be delivered after a failed turn" true
      (Keeper_event_queue.stimulus_identity_equal selection.source repeated.source);
    check int "failed delivery retains the result" 1
      (List.length (Keeper_client_tool_outbox.receipt_ids (snapshot config)));
    let loaded = snapshot config in
    retain config (receipt "turn-2");
    get (Keeper_client_tool_outbox.acknowledge loaded);
    let retired, lines = with_log (fun () ->
      get (Keeper_heartbeat_stimulus_intake.reconcile_spent_selection
        ~config ~keeper_name repeated)) in
    (match retired with
     | Keeper_heartbeat_stimulus_intake.Tool_result_hint_retired -> ()
     | Selection_actionable | Spent_grant_replay_acknowledged | Absent_grant_retired _ ->
       fail "delivered hint must retire before another model turn");
    check (list string) "a result that was read is not reported as stopped"
      [ retired_line ~reason:"no_unowned_result" repeated ] lines;
    pulse config;
    let remaining = only_selection config in
    check bool "a newer unread receipt remains independently recoverable" false
      (Keeper_event_queue.stimulus_identity_equal repeated.source remaining.source);
    check int "exact snapshot ACK retains newer result" 1
      (List.length (Keeper_client_tool_outbox.receipt_ids (snapshot config)));
    get (Keeper_client_tool_outbox.acknowledge (snapshot config));
    ignore (get (Keeper_heartbeat_stimulus_intake.reconcile_spent_selection
      ~config ~keeper_name remaining));
    pulse config;
    check int "receipt ACK ends automatic recovery" 0 (List.length (pending config)))

(* Turn entry reads the outbox once for all its rows. A reader shared across
   rows keeps the receipts it read; a new reader sees the acknowledgement. *)
let test_turn_entry_reads_the_outbox_once () =
  with_workspace (fun config _ _ ->
    retain config (receipt "turn-1");
    notify config;
    let selection = only_selection config in
    let reconcile reader =
      fst (get (Keeper_heartbeat_stimulus_intake.reconcile_spent_selection_with
             ~tool_result_outbox:reader ~config ~keeper_name ~behind:[] selection)) in
    let shared = Keeper_heartbeat_stimulus_intake.tool_result_outbox_reader ~config ~keeper_name in
    (match reconcile shared with
     | Keeper_heartbeat_stimulus_intake.Selection_actionable -> ()
     | Tool_result_hint_retired | Spent_grant_replay_acknowledged | Absent_grant_retired _ ->
       fail "a pending receipt keeps its row");
    get (Keeper_client_tool_outbox.acknowledge (snapshot config));
    (match reconcile shared with
     | Keeper_heartbeat_stimulus_intake.Selection_actionable -> ()
     | Tool_result_hint_retired | Spent_grant_replay_acknowledged | Absent_grant_retired _ ->
       fail "the shared reader keeps the outbox it read first");
    check int "the shared reader retired nothing" 1 (List.length (pending config));
    (match reconcile (Keeper_heartbeat_stimulus_intake.tool_result_outbox_reader ~config ~keeper_name) with
     | Keeper_heartbeat_stimulus_intake.Tool_result_hint_retired -> ()
     | Selection_actionable | Spent_grant_replay_acknowledged | Absent_grant_retired _ ->
       fail "a new reader sees the acknowledged receipt and retires the row");
    check int "the row is retired" 0 (List.length (pending config)))

(* The next turn reads that a call was interrupted. That is no reason to start one: the
   person who stopped the call would see its work begin again. *)
let test_word_of_a_call_without_a_result_opens_no_turn () =
  with_workspace (fun config _ _ ->
    let module Outbox = Keeper_client_tool_outbox in
    let producer =
      get (Outbox.host_producer ~origin:(Keeper_continuation_channel.unrouted "test receipt")
             ~base_path:config.Workspace.base_path ~keeper_name ~runtime_label:"host"
             ~turn_count:1) in
    get (Outbox.retain_word producer ~invocation_index:0 ~call_id:"interrupted"
           ~tool_name:"Execute" ~arguments:(Outbox.Known (`Assoc [])) "its effect is unknown");
    notify config;
    check int "the word opens no turn" 0 (List.length (pending config));
    retain config (receipt "turn-1");
    notify config;
    check int "a result opens one" 1 (List.length (pending config));
    check int "which reads both" 2 (List.length (Outbox.receipt_ids (snapshot config))))

(* A run whose switch has closed, as a turn's does when it ends or is cut off. *)
let ended_run config ~results ~words =
  let module Outbox = Keeper_client_tool_outbox in
  Eio.Switch.run (fun sw ->
    let producer =
      get (Outbox.start_host_producer ~sw ~base_path:config.Workspace.base_path ~keeper_name
             ~runtime_label:"host" ~turn_count:1
             ~origin:(Keeper_continuation_channel.unrouted "ended run")) in
    let arguments = Outbox.Known (`Assoc []) in
    List.iteri (fun invocation_index call_id ->
      get (Outbox.retain_host_result producer ~invocation_index ~call_id ~tool_name:"press"
             ~arguments ~response:(`String call_id))) results;
    List.iteri (fun index call_id ->
      get (Outbox.retain_word producer ~invocation_index:(List.length results + index) ~call_id
             ~tool_name:"press" ~arguments "its effect is unknown")) words)

let calls prefix count = List.init count (Printf.sprintf "%s-%d" prefix)

let test_an_ended_run_takes_one_place_in_the_queue () =
  with_workspace (fun config _ _ ->
    let module Intake = Keeper_heartbeat_stimulus_intake in
    let unread () = List.length (Keeper_client_tool_outbox.receipt_ids (snapshot config)) in
    ended_run config ~results:(calls "first" 5) ~words:(calls "cut" 3);
    ended_run config ~results:(calls "second" 4) ~words:[];
    notify config;
    let rows = pending config in
    check int "one place for each run" 2 (List.length rows);
    pulse config;
    check bool "a later pass adds none" true (pending config = rows);
    check int "every result and word waits for the next turn" 12 (unread ());
    let reconcile selection = get (Intake.reconcile_spent_selection ~config ~keeper_name selection) in
    check bool "each row can open that turn" true
      (List.for_all (fun row -> reconcile row = Intake.Selection_actionable) rows);
    get (Keeper_client_tool_outbox.settle_after_turn (snapshot config)
           ~stop_reason:(Completed {provider_turn_ordinal=1}));
    check int "the turn that completes has read them all" 0 (unread ());
    check bool "and leaves neither row anything to tell" true
      (List.for_all (fun row -> reconcile row = Intake.Tool_result_hint_retired) rows);
    pulse config;
    check int "the queue is empty" 0 (List.length (pending config)))

(* A Keeper was cut off in turn after turn. Its results filled every batch and
   every place of the queue: posts and schedules waited behind them for hours,
   and an answer a person sent was refused. *)
let test_results_of_one_run_do_not_hold_back_other_work () =
  with_workspace (fun config meta env ->
    let base_path = config.Workspace.base_path in
    ended_run config ~results:(calls "press" (Env_config_keeper.KeeperAdmissionBounds.max_events () + 1))
      ~words:[];
    let enqueue source =
      get (Keeper_registry_event_queue.enqueue_durable_result ~base_path keeper_name source) in
    let unread = snapshot config in
    List.iter (fun receipt_id ->
      enqueue
        { post_id = "keeper-tool-result:" ^ receipt_id; urgency = Immediate
        ; arrived_at = Time_compat.now ()
        ; payload = Tool_result_ready
            { tr_receipt_id = receipt_id
            ; tr_channel = get (Keeper_client_tool_outbox.receipt_origin unread ~receipt_id) } })
      (Keeper_client_tool_outbox.receipt_ids unread);
    enqueue
      { post_id = "other-work"; urgency = Normal; arrived_at = Time_compat.now ()
      ; payload = Bootstrap };
    let intake = Eio.Switch.run (fun sw ->
      let ctx : _ Keeper_types_profile.context =
        {config;agent_name="ended-run-test";sw;
         clock=Eio.Stdenv.clock env;proc_mgr=None;net=None;
         publication_recovery_provider=Masc_test_deps.non_runtime_publication_recovery_provider} in
      Keeper_heartbeat_stimulus_intake.heartbeat_event_intake ~ctx ~meta_after_triage:meta) in
    let wake = match Keeper_client_tool_outbox.wake_receipts unread with
      | [ receipt_id ] -> "keeper-tool-result:" ^ receipt_id
      | _ -> fail "one run has one wake" in
    check (list string) "the turn takes the run's wake and the other work" [ wake; "other-work" ]
      (List.map (fun (source : Keeper_event_queue.stimulus) -> source.post_id)
         (Keeper_heartbeat_source_batch.stimuli intake.source_batch));
    check int "the run gave the other places back" 2 (List.length (pending config));
    check int "and no result was lost" (List.length (Keeper_client_tool_outbox.receipt_ids unread))
      (List.length (Keeper_client_tool_outbox.receipt_ids (snapshot config))))

let test_a_failed_turn_holds_the_whole_run () =
  with_workspace (fun config _ _ ->
    let base_path = config.Workspace.base_path in
    ended_run config ~results:(calls "held" 4) ~words:[];
    notify config;
    let selection = only_selection config in
    get (Keeper_client_tool_outbox_wake.after_failure ~entry:(registered ~base_path)
           ~route:(Keeper_runtime_failure_route.Exhausted_visible_alive
             { terminal = Provider_attempt_effect_fenced Fenced_effect_attempted })
           ~selections:[ selection ]);
    check bool "the row that opened the failed turn retires" true
      (get (Keeper_heartbeat_stimulus_intake.reconcile_spent_selection ~config ~keeper_name selection)
       = Keeper_heartbeat_stimulus_intake.Tool_result_hint_retired);
    pulse config;
    check int "no other result of the run repeats the turn" 0 (List.length (pending config));
    ended_run config ~results:(calls "later" 2) ~words:[];
    pulse config;
    check int "a later run still opens one" 1 (List.length (pending config)))

let test_paused_owner_keeps_its_result () =
  with_workspace (fun config meta _ ->
    let paused = {meta with Keeper_meta_contract.paused=true} in
    ignore (get (Keeper_meta_store.replace_snapshot config paused));
    let entry = Keeper_registry.register_offline
      ~base_path:config.Workspace.base_path keeper_name paused in
    retain config (receipt "turn-paused");
    pulse config;
    check bool "recovery does not unpause" true entry.meta.paused;
    check bool "recovery does not start an owner fiber" false (Keeper_wake_flag.get entry.fiber_wakeup);
    check int "paused owner keeps its unread receipt" 1
      (List.length (Keeper_client_tool_outbox.receipt_ids (snapshot config)));
    check int "one durable notification waits for normal admission" 1 (List.length (pending config)))

let test_unreadable_result_is_not_consumed () =
  with_workspace (fun config _ _ ->
    let result = receipt "turn-corrupt" in
    retain config result;
    let receipt_id = match Keeper_client_tool_outbox.receipt_ids (snapshot config) with
      | [id] -> id | _ -> fail "expected one receipt" in
    let session_path = get (Keeper_official_client_session_store.path
      ~base_path:config.Workspace.base_path ~keeper_name) in
    let receipt_path = Filename.concat (Filename.concat (Filename.dirname session_path)
      "undelivered-tools") (receipt_id ^ ".json") in
    Fs_compat.save_file receipt_path "{unreadable";
    (* Intake must cover the snapshot itself. Nothing may read an old
       route and carry it across removal into a newly opened queue. *)
    let module Fence = Keeper_shutdown_intake_fence in
    let base_path = config.Workspace.base_path in
    let operation_id = Keeper_shutdown_types.Operation_id.generate () in
    (match Fence.begin_shutdown ~base_path ~keeper_name ~operation_id with
     | Fence.Reserved _ -> ()
     | Already_reserved _ -> fail "fixture intake is already held");
    Fun.protect
      ~finally:(fun () -> ignore (Fence.rollback_shutdown ~base_path ~keeper_name ~operation_id))
      (fun () ->
        match Keeper_client_tool_outbox_wake.notify ~base_path ~keeper_name with
        | Error (Intake_shutdown_reserved _) -> ()
        | Error (Notify_failed _) | Ok () -> fail "receipt was read while intake was closed");
    (match Keeper_client_tool_outbox_wake.notify
       ~base_path:config.Workspace.base_path ~keeper_name with
     | Error (Keeper_client_tool_outbox_wake.Notify_failed _) -> ()
     | Error (Keeper_client_tool_outbox_wake.Intake_shutdown_reserved _) ->
       fail "unreadable receipt was reported as a shutdown hold"
     | Ok () -> fail "unreadable receipt must remain an explicit recovery failure");
    check int "no hint is committed from unreadable state" 0 (List.length (pending config));
    check string "bad evidence remains available for diagnosis" "{unreadable"
      (Fs_compat.load_file receipt_path);
    (* Repairing the fixture's original owner permits the existing pulse to
       recover; no new operator message is needed. *)
    retain config result;
    pulse config;
    check int "original result is discovered after storage repair" 1 (List.length (pending config)))

(* A shutdown that holds the owner's intake refuses the receipt's hint. That is
   a hold, not a failure: notify names the operation, the receipt stays in the
   outbox, a pass during the hold adds nothing, and the first pass after the
   shutdown releases the intake notifies the receipt. *)
let test_shutdown_hold_waits_then_notifies () =
  with_workspace (fun config _ _ ->
    let module Fence = Keeper_shutdown_intake_fence in
    let base_path = config.Workspace.base_path in
    retain config (receipt "turn-held");
    let operation_id = Keeper_shutdown_types.Operation_id.generate () in
    (match Fence.begin_shutdown ~base_path ~keeper_name ~operation_id with
     | Fence.Reserved _ -> ()
     | Fence.Already_reserved _ -> fail "the fixture Keeper already held a shutdown");
    (match Keeper_client_tool_outbox_wake.notify ~base_path ~keeper_name with
     | Error (Keeper_client_tool_outbox_wake.Intake_shutdown_reserved held_by) ->
       check string "notify names the holding shutdown"
         (Keeper_shutdown_types.Operation_id.to_string operation_id)
         (Keeper_shutdown_types.Operation_id.to_string held_by)
     | Error (Keeper_client_tool_outbox_wake.Notify_failed detail) ->
       fail ("a shutdown hold was reported as a failure: " ^ detail)
     | Ok () -> fail "a held intake accepted the receipt hint");
    pulse config;
    check int "a pass during the hold adds nothing" 0 (List.length (pending config));
    check int "the held receipt stays unread" 1
      (List.length (Keeper_client_tool_outbox.receipt_ids (snapshot config)));
    (match Fence.rollback_shutdown ~base_path ~keeper_name ~operation_id with
     | Fence.Rolled_back -> ()
     | Fence.Not_reserved | Fence.Reserved_by_other _ ->
       fail "the test's own shutdown did not roll back");
    pulse config;
    let receipt_id = match Keeper_client_tool_outbox.receipt_ids (snapshot config) with
      | [id] -> id | _ -> fail "expected the original receipt" in
    check string "the first pass after the release notifies the original receipt"
      ("keeper-tool-result:" ^ receipt_id) (only_selection config).source.post_id)

let test_no_route_preserves_unrelated_work_and_receipt ?(corrupt=false) () =
  with_workspace (fun config meta env ->
    let result = receipt "turn-route-change" in
    retain config result;
    notify config;
    let original = only_selection config in
    let receipt_id = match original.source.payload with
      | Keeper_event_queue.Tool_result_ready { tr_receipt_id = id; _ } -> id
      | Board_signal _ | Board_routing_pending _ | Board_attention _ | Bootstrap
      | Schedule_due _ | Connector_attention _ | Hitl_resolved _ | Ask_answered _
      | Completion_authority_rejected _ | Task_cancelled _ | Workspace_message _
      | Delegate_completed _ | Check_run_finished _ | Fork_completed _
      | Task_outcome _ | Patchbay_event _ -> fail "expected original result pointer" in
    let session_path = get (Keeper_official_client_session_store.path
      ~base_path:config.Workspace.base_path ~keeper_name) in
    let receipt_path = Filename.concat (Filename.concat (Filename.dirname session_path)
      "undelivered-tools") (receipt_id ^ ".json") in
    if corrupt then Fs_compat.save_file receipt_path "{unreadable";
    let loaded = Runtime_config_commit.For_testing.snapshot () in
    Runtime_config_commit.For_testing.restore no_settings;
    check bool "nobody can consume the receipt" false
      (Keeper_client_tool_outbox_wake.route_can_consume meta);
    let unrelated : Keeper_event_queue.stimulus =
      {post_id="independent-bootstrap";urgency=Normal;
       arrived_at=Time_compat.now ();payload=Bootstrap} in
    get (Keeper_registry_event_queue.enqueue_durable_result
      ~base_path:config.base_path keeper_name unrelated);
    let intake, lines = with_log @@ fun () -> Eio.Switch.run (fun sw ->
      let ctx : _ Keeper_types_profile.context =
        {config;agent_name="tool-result-route-test";sw;
         clock=Eio.Stdenv.clock env;proc_mgr=None;net=None;
         publication_recovery_provider=Masc_test_deps.non_runtime_publication_recovery_provider} in
      Keeper_heartbeat_stimulus_intake.heartbeat_event_intake
        ~ctx ~meta_after_triage:meta) in
    check bool "unavailable receipt does not poison actual intake" true
      (Option.is_none intake.event_queue_intake_error);
    check (list string) "turn entry logs the retired hint once"
      [ retired_line ~reason:"route_not_ready" original ] lines;
    (match Keeper_heartbeat_source_batch.stimuli intake.source_batch with
     | [source] -> check string "actual intake advances to unrelated work"
         unrelated.post_id source.post_id
     | _ -> fail "exactly the unrelated source must be admitted");
    let next = only_selection config in
    check string "unrelated work can be selected" unrelated.post_id next.source.post_id;
    pulse config;
    check int "nobody is woken for the unread result" 1 (List.length (pending config));
    if corrupt then
      check string "the unreadable result is left as it is" "{unreadable"
        (Fs_compat.load_file receipt_path)
    else
      check int "receipt still belongs to its durable owner" 1
        (List.length (Keeper_client_tool_outbox.receipt_ids (snapshot config)));
    get (Keeper_registry_event_queue.ack_pending_result
      ~base_path:config.base_path keeper_name ~selection:next);
    Runtime_config_commit.For_testing.restore loaded;
    if corrupt then retain config result;
    pulse config;
    let resumed = only_selection config in
    check bool "with the settings back, a pass recovers the same original result" true
      (Keeper_event_queue.stimulus_identity_equal original.source resumed.source))

let test_multiple_codex_candidates_remain_recoverable () =
  with_workspace (fun config meta _ ->
    let path = Filename.concat config.Workspace.base_path "runtime.toml" in
    Fs_compat.save_file path (Fs_compat.load_file path ^ {|[providers.backup]
protocol = "codex-app-server"
command = "/bin/false"
[runtime.orders.recovery]
steps = [{ service = "codex", model = "gpt-fixture", accounts = ["codex", "backup"] }]
[runtime.assignments]
result-owner = "recovery"
|});
    get (Runtime.init_default ~config_path:path);
    check bool "all-Codex fallback preserves automatic recovery" true
      (Keeper_client_tool_outbox_wake.route_can_consume meta);
    retain config (receipt "turn-codex-fallback");
    pulse config;
    check int "Codex-only fallback route receives its unread result" 1
      (List.length (pending config)))

let test_mixed_route_changes_can_consume_the_original_receipt () =
  with_workspace (fun config meta _ ->
    let catalog = get (Llm_provider.Model_catalog.of_toml_string ~source:"outbox-mixed-runtime-route"
      "[[models]]\nmodel_id = \"gpt-fixture\"\nprovider_name = \"http\"\nbase = \"openai_chat\"\nmax_context_tokens = 400000\nmax_output_tokens = 128\nsupports_native_streaming = false\n") in
    (Llm_provider.Catalog_snapshot.publish (Masc_test_deps.admit_catalogs ~models:(Some (catalog))));
    let path = Filename.concat config.Workspace.base_path "runtime.toml" in
    let original_config = Fs_compat.load_file path in
    let oauth_path = Filename.concat config.base_path "synthetic-antigravity-oauth" in
    Fs_compat.save_file oauth_path (Masc_test_deps.antigravity_oauth_fixture "outbox-route-fixture");
    let additional =
      Printf.sprintf {|[providers.http]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"
[providers.claude]
protocol = "claude-code"
command = "/bin/false"
[providers.antigravity]
protocol = "acp"
driver = "antigravity"
command = "/bin/false"
args = ["acp"]
[providers.antigravity.credentials]
type = "file"
path = %S
[runtime.services.http.models.gpt-fixture]
max-context = 400000
tools-support = false
[runtime.services.claude-code.models.gpt-fixture]
max-context = 400000
[runtime.services.antigravity.models.gpt-fixture]
max-context = 400000
[runtime.orders.recovery]
steps = [
  { service = "codex", model = "gpt-fixture", accounts = ["codex"] },
  { service = "http", model = "gpt-fixture" },
  { service = "claude-code", model = "gpt-fixture" },
  { service = "antigravity", model = "gpt-fixture" },
]
[runtime.assignments]
result-owner = "recovery"
|} oauth_path in
    Fs_compat.save_file path (original_config ^ additional);
    get (Runtime.init_default ~config_path:path);
    check bool "every declared runtime candidate has original result delivery" true
      (Keeper_client_tool_outbox_wake.route_can_consume meta);
    retain config (receipt "original-codex-result");
    pulse config;
    let selection = only_selection config in
    (match get (Keeper_heartbeat_stimulus_intake.reconcile_spent_selection
       ~config ~keeper_name selection) with
     | Selection_actionable -> ()
     | Tool_result_hint_retired | Spent_grant_replay_acknowledged | Absent_grant_retired _ ->
       fail "a mixed-runtime fallback must keep the original receipt actionable"))

let test_receipt_carrier_has_independent_held_identity () =
  with_workspace (fun config _ _ ->
    retain config (receipt "original-result");
    let original = snapshot config in
    let carried = match Keeper_client_tool_outbox.context_message ~read_media:None original with
      | Some message -> message | None -> fail "retained original has no context message" in
    let ordinary : Agent_core.Types.message =
      {origin=System_context;role=System;content=[Text "ordinary world state"];
       name=None;tool_call_id=None;metadata=[]} in
    let module Host = Keeper_official_client_host in
    let held = Host.start_held_context ~turn_observation:None [ordinary;carried] in
    check int "receipt and ordinary carrier have separate held identities" 2 (List.length held);
    check bool "receipt uses the closed result context identity" true
      (List.exists (fun (item : Keeper_official_client_session_store.held_context) ->
         item.context=Tool_result_receipts) held);
    let fresh = Host.resume_prompt ~turn_observation:None ~goal:"continue original work" ~held:[] [ordinary;carried] in
    List.iter (fun text -> check bool "a replacement session receives original receipt bytes" true
      (String_util.contains_substring fresh.prompt text))
      ["effect-already-completed";"private-completed-result"];
    let changed = {ordinary with content=[Text "revised world state"]} in
    let resumed = Host.resume_prompt ~turn_observation:None ~goal:"continue original work" ~held [changed;carried] in
    check bool "an independent context update remains deliverable" true
      (String_util.contains_substring resumed.prompt "revised world state");
    check bool "already-held receipt is not duplicated on resume" false
      (String_util.contains_substring resumed.prompt "private-completed-result");
    get (Keeper_client_tool_outbox.settle_after_turn original
      ~stop_reason:(Yielded_to_durable_stimulus {turns_used=1;provider_turn_ordinal=1}));
    check int "context carriage alone does not consume the receipt" 1
      (List.length (Keeper_client_tool_outbox.receipt_ids (snapshot config)));
    retain config (receipt "newer-result");
    get (Keeper_client_tool_outbox.settle_after_turn original
      ~stop_reason:(Completed {provider_turn_ordinal=2}));
    check int "completed original consumption preserves a newer result" 1
      (List.length (Keeper_client_tool_outbox.receipt_ids (snapshot config))))

let test_quiet_result_enters_the_actual_cycle_decision () =
  with_workspace (fun config meta env ->
    let meta = {meta with Keeper_meta_contract.activation_mode=Keeper_activation_mode.Autonomous} in
    retain config (receipt "turn-quiet-owner");
    notify config;
    Eio.Switch.run (fun sw ->
      let ctx : _ Keeper_types_profile.context =
        {config;agent_name="tool-result-recovery-test";sw;
         clock=Eio.Stdenv.clock env;proc_mgr=None;net=None;
         publication_recovery_provider=Masc_test_deps.non_runtime_publication_recovery_provider} in
      let intake = Keeper_heartbeat_stimulus_intake.heartbeat_event_intake
        ~ctx ~meta_after_triage:meta in
      check int "the real intake admits exactly the result pointer" 1
        (Keeper_heartbeat_source_batch.count intake.source_batch);
      check int "receipt continuation does not fabricate Board activity" 0
        (List.length intake.pending_board_events);
      check bool "source authority is available" true
        (Option.is_none intake.event_queue_intake_error);
      let observation : Keeper_world_observation.world_observation =
        {pending_messages=[];pending_board_events=[];idle_seconds=0;active_goals=Ok [];
         unclaimed_task_count=0;claimable_tasks=[];
         scheduled_automation=Keeper_world_observation.empty_scheduled_automation_observation;
         approval_authority={revision=1;state=Keeper_world_observation.Approval_authority_complete;pending=[]};
         backlog_revision=Some { version = 1; assignments = Counts { claimed = 0; in_progress = 0; awaiting_verification = 0 } };running_keeper_fiber_count=1;connected_surfaces=[];
         connected_surface_failures=[];own_recent_board_posts=[];fleet_messages=[];
         own_recent_actions=Ok []} in
      let scheduling = Keeper_heartbeat_loop.decide_keepalive_scheduling
        ~wake:Keeper_world_observation.Attention_wake
        ~event_queue_triggers:intake.event_queue_triggers
        ~stop:(Atomic.make false) ~meta observation in
      check bool "a quiet owner actually reaches a model turn" true scheduling.should_run_turn;
      check bool "cycle decision itself authorizes the continuation" true
        scheduling.turn_decision.should_run;
      check string "result delivery uses the reactive channel" "turn" scheduling.channel;
      check (list string) "the original result owns the turn reason"
        ["tool_result_ready_pending"] scheduling.verdict_reasons;
      check bool "no downstream intake error suppresses the model turn" true
        (Keeper_heartbeat_loop.should_run_turn_after_event_intake
          ~scheduled:scheduling.should_run_turn
          ~event_queue_intake_error:intake.event_queue_intake_error)))

let scheduled_wake_without_delivery () : Keeper_event_queue.stimulus =
  let occurrence_id = "occurrence-no-delivery" in
  let now = Time_compat.now () in
  { Keeper_event_queue.post_id = occurrence_id
  ; urgency = Keeper_event_queue.Normal
  ; arrived_at = now
  ; payload =
      Keeper_event_queue.Schedule_due
        { occurrence_id
        ; schedule_instance_id = "instance-no-delivery"
        ; schedule_id = "schedule-no-delivery"
        ; due_at = now
        ; payload_digest = "digest-no-delivery"
        ; title = Some "scheduled work"
        ; message = "a wake that replies nowhere"
        ; result_delivery = None
        }
  }

let read_intake config meta env =
  Eio.Switch.run (fun sw ->
    let ctx : _ Keeper_types_profile.context =
      {config;agent_name="tool-result-batch-test";sw;
       clock=Eio.Stdenv.clock env;proc_mgr=None;net=None;
       publication_recovery_provider=Masc_test_deps.non_runtime_publication_recovery_provider} in
    Keeper_heartbeat_stimulus_intake.heartbeat_event_intake
      ~ctx ~meta_after_triage:meta)

let admitted_post_ids config meta env =
  let intake = read_intake config meta env in
  check bool "intake reports no error" true
    (Option.is_none intake.event_queue_intake_error);
  List.map (fun (source : Keeper_event_queue.stimulus) -> source.post_id)
    (Keeper_heartbeat_source_batch.stimuli intake.source_batch)

let test_broken_carrier_holds_the_batch () =
  with_workspace (fun config meta env ->
    let module Wake = Keeper_client_tool_outbox_wake in
    let base_path = config.Workspace.base_path in
    retain config (receipt "unreadable");
    notify config;
    let receipt_id = match Wake.selected_result (only_selection config) with
      | Some id -> id | None -> fail "missing receipt id" in
    let directory = get (Keeper_official_client_paths.outbox_dir ~base_path ~keeper_name) in
    let path = Filename.concat directory (receipt_id ^ ".json") in
    let original = Fs_compat.load_file path in
    Fs_compat.save_file path "{broken";
    check bool "do not republish from an unreadable result" true
      (Result.is_error (Wake.notify ~base_path ~keeper_name));
    let scheduled = scheduled_wake_without_delivery () in
    get (Keeper_registry_event_queue.enqueue_durable_result ~base_path keeper_name scheduled);
    let intake = read_intake config meta env in
    check bool "the whole carrier is required before provider dispatch" false
      (Keeper_heartbeat_loop.should_run_turn_after_event_intake ~scheduled:true
         ~event_queue_intake_error:intake.event_queue_intake_error);
    check int "no hint retired on read failure" 2 (List.length (pending config));
    check string "bad evidence survives a failed read" "{broken" (Fs_compat.load_file path);
    Fs_compat.save_file path original;
    let repaired = read_intake config meta env in
    check bool "the schedule can run after repair" true
      (Keeper_heartbeat_loop.should_run_turn_after_event_intake ~scheduled:true
         ~event_queue_intake_error:repaired.event_queue_intake_error);
    check int "both original sources are admitted after repair" 2
      (List.length (Keeper_heartbeat_source_batch.selections repaired.source_batch));
    check int "explicit consumption remains possible after repair" 1
      (List.length (Keeper_client_tool_outbox.receipt_ids (snapshot config))))

(* A turn that read many results leaves one row for each. The next turn entry
   takes them out of the queue together, and the row of a result that nobody
   read reaches the turn. *)
let test_spent_results_leave_in_one_commit () =
  with_workspace (fun config meta env ->
    let base_path = config.Workspace.base_path in
    let revision () =
      match Keeper_event_queue_persistence.observe_state_result ~base_path ~keeper_name with
      | Ok state -> Keeper_event_queue_state.revision state
      | Error _ -> fail "failed to observe the queue"
    in
    let read_by_a_turn = List.init 5 (Printf.sprintf "read-%d") in
    List.iter (fun id -> retain config (receipt id)) read_by_a_turn;
    let read = snapshot config in
    retain config (receipt "unread");
    notify config;
    check int "one row for each result" 6 (List.length (pending config));
    get (Keeper_client_tool_outbox.acknowledge read);
    let unread = Keeper_client_tool_outbox.receipt_ids (snapshot config) in
    let spent =
      List.filter (fun row -> not (List.mem (receipt_id row) unread)) (pending config) in
    let before = revision () in
    let intake, lines = with_log (fun () -> read_intake config meta env) in
    check bool "intake reports no error" true (Option.is_none intake.event_queue_intake_error);
    let sorted = List.sort String.compare in
    check (list string) "the log names every row that left"
      (sorted (List.map (retired_line ~reason:"no_unowned_result") spent)) (sorted lines);
    let results selections =
      List.filter_map Keeper_client_tool_outbox_wake.selected_result selections in
    check (list string) "only the unread result reaches the turn" unread
      (results (Keeper_heartbeat_source_batch.selections intake.source_batch));
    check (list string) "and only its row stays queued" unread (results (pending config));
    check int64 "the spent rows left in one commit" (Int64.succ before) (revision ()))

let test_new_registration_recovers_the_same_unread_result () =
  with_workspace (fun config meta _ ->
    let module Wake = Keeper_client_tool_outbox_wake in
    let base_path = config.Workspace.base_path in
    let entry = registered ~base_path in
    retain config (receipt "recover");
    notify config;
    let selected = only_selection config in
    let hold () =
      get (Wake.after_failure ~entry ~selections:[selected]
        ~route:(Exhausted_visible_alive
          { terminal = Provider_attempt_effect_fenced Fenced_effect_attempted }))
    in
    hold ();
    check bool "next intake retires only the old lane's hint" true
      (get (Keeper_heartbeat_stimulus_intake.reconcile_spent_selection
              ~config ~keeper_name selected) = Tool_result_hint_retired);
    pulse config;
    check int "one registration cannot loop" 0 (List.length (pending config));
    Keeper_registry.For_testing.unregister ~base_path keeper_name;
    let replacement = Keeper_registry.register_offline ~base_path keeper_name meta in
    check bool "the registration changed" false
      (Keeper_lane.Id.equal (Keeper_lane.id entry.lane) (Keeper_lane.id replacement.lane));
    hold ();
    pulse config;
    let next = only_selection config in
    check (option string) "the new lane sees exactly the original receipt"
      (Wake.selected_result selected) (Wake.selected_result next);
    check bool "late settlement by the old lane cannot fence the new one" true
      (get (Keeper_heartbeat_stimulus_intake.reconcile_spent_selection
              ~config ~keeper_name next) = Selection_actionable);
    check int "recovery still owes a consumer ACK" 1
      (List.length (Keeper_client_tool_outbox.receipt_ids (snapshot config))))

let test_concurrent_holds_leave_the_next_source_ready () =
  with_workspace (fun config meta env ->
    let base_path = config.Workspace.base_path in
    List.iter (fun id -> retain config (receipt id)) ["first"; "second"];
    notify config;
    let left, right =
      match pending config with
      | [left; right] -> left, right
      | _ -> fail "expected two receipt hints"
    in
    let hold selection =
      let module Wake = Keeper_client_tool_outbox_wake in
      get (Wake.after_failure ~entry:(registered ~base_path) ~selections:[selection]
        ~route:(Exhausted_visible_alive
          { terminal = Provider_attempt_effect_fenced Fenced_effect_attempted }))
    in
    let alternate = { config with Workspace.base_path = Filename.concat base_path "." } in
    Eio.Fiber.both (fun () -> notify alternate)
      (fun () -> Eio.Fiber.both (fun () -> hold left) (fun () -> hold right));
    let scheduled = scheduled_wake_without_delivery () in
    get (Keeper_registry_event_queue.enqueue_durable_result ~base_path keeper_name scheduled);
    check (list string) "held hints make room for the next input"
      [scheduled.post_id] (admitted_post_ids config meta env);
    pulse config;
    check (list string) "an independent pulse cannot restore either hint" [scheduled.post_id]
      (List.map (fun (selection : Keeper_event_queue_state.pending_selection) ->
         selection.source.post_id) (pending config));
    check int "the original client results are still pending" 2
      (List.length (Keeper_client_tool_outbox.receipt_ids (snapshot config))))

(* A launch or a purge can keep the intake while it waits for this lane. The
   lane's failed turn records its hold first, even when a discovery is already
   waiting for the same intake. *)
let test_a_hold_does_not_wait_for_the_intake () =
  with_workspace (fun config _ env ->
    let module Wake = Keeper_client_tool_outbox_wake in
    let base_path = config.Workspace.base_path in
    retain config (receipt "failed");
    notify config;
    let selection = only_selection config in
    let recorded =
      Eio.Switch.run (fun sw ->
        let opened, open_intake = Eio.Promise.create () in
        Eio.Fiber.fork ~sw (fun () ->
          ignore
            (Keeper_shutdown_intake_fence.run_durable_intake_observing ~base_path ~keeper_name
               (fun _ -> Eio.Promise.await opened)));
        Eio.Fiber.fork ~sw (fun () -> notify config);
        let recorded =
          Eio.Time.with_timeout (Eio.Stdenv.clock env) 2.0 (fun () ->
            Ok (get (Wake.after_failure ~entry:(registered ~base_path) ~selections:[selection]
              ~route:(Exhausted_visible_alive
                { terminal = Provider_attempt_effect_fenced Fenced_effect_attempted }))))
        in
        Eio.Promise.resolve open_intake ();
        recorded)
    in
    check bool "the failed turn did not wait for the intake" true (Result.is_ok recorded);
    check bool "the discovery that waited leaves the hold in place" true
      (get (Keeper_heartbeat_stimulus_intake.reconcile_spent_selection
              ~config ~keeper_name selection) = Tool_result_hint_retired))

(* A result started by a turn with no channel replies nowhere, like scheduled
   work that has no result delivery: one turn reads both. Until this held, a
   Keeper with such a result pending skipped its scheduled wakes turn after
   turn. *)
let test_result_without_a_channel_shares_the_turn_with_scheduled_work () =
  with_workspace (fun config meta env ->
    retain config (receipt "turn-no-channel");
    notify config;
    let result = only_selection config in
    let scheduled = scheduled_wake_without_delivery () in
    get (Keeper_registry_event_queue.enqueue_durable_result
      ~base_path:config.Workspace.base_path keeper_name scheduled);
    check (list string) "the result and the scheduled wake reach one turn"
      [result.source.post_id; scheduled.post_id]
      (admitted_post_ids config meta env))

let test_result_of_a_conversation_leaves_scheduled_work_for_its_own_turn () =
  with_workspace (fun config meta env ->
    let channel =
      get
        (Keeper_continuation_channel.discord ~guild_id:(Some "guild-1")
           ~channel_id:"channel-1" ~parent_channel_id:None ~thread_id:None
           ~reply_to_message_id:"message-1" ~user_id:"user-1" ())
    in
    get
      (Keeper_client_tool_outbox.retain ~origin:channel
         ~base_path:config.Workspace.base_path ~keeper_name (receipt "turn-discord"));
    notify config;
    let result = only_selection config in
    get (Keeper_registry_event_queue.enqueue_durable_result
      ~base_path:config.Workspace.base_path keeper_name
      (scheduled_wake_without_delivery ()));
    check (list string) "the conversation's result reaches its turn alone"
      [result.source.post_id]
      (admitted_post_ids config meta env);
    check int "the scheduled wake stays pending for its own turn" 2
      (List.length (pending config)))

let () =
  run "Keeper unread tool result recovery"
    ["durable continuation",[
      test_case "refused receipt leaves the queue readable after reopen" `Quick
        test_invalid_result_does_not_damage_queue;
      test_case "discovery commits the ordered results together" `Quick
        test_discovery_publishes_one_revision;
      test_case "closing tools respect the observed effect boundary" `Quick
        test_closing_tool_failure_stops_only_after_the_effect_boundary;
      test_case "mixed Agent Core and official fallback keeps original receipt actionable" `Quick
        test_mixed_route_changes_can_consume_the_original_receipt;
      test_case "result data is independent from the ordinary held carrier" `Quick
        test_receipt_carrier_has_independent_held_identity;
      test_case "restart discovery is durable and deduplicated" `Quick test_restart_discovers_and_deduplicates;
      test_case "the wake carries the receipt's origin" `Quick test_wake_carries_the_receipt_origin;
      test_case "repeated notification keeps the priority of the same receipt" `Quick
        test_repeated_hint_keeps_operator_priority;
      test_case "confirmed calls restrict lookup and ACK together" `Quick
        test_confirmed_receipts_define_every_lookup;
      test_case "an attempted effect holds only the admitted result wakes" `Quick
        test_observed_effect_holds_only_selected_wakes;
      test_case "provider failure retries result delivery until exact ACK" `Quick test_failed_turn_can_be_notified_again;
      test_case "turn entry reads the outbox once for all rows" `Quick test_turn_entry_reads_the_outbox_once;
      test_case "spent results leave the queue in one commit" `Quick
        test_spent_results_leave_in_one_commit;
      test_case "word of a call without a result opens no turn" `Quick
        test_word_of_a_call_without_a_result_opens_no_turn;
      test_case "an ended run takes one place in the queue" `Quick
        test_an_ended_run_takes_one_place_in_the_queue;
      test_case "results of one run do not hold back other work" `Quick
        test_results_of_one_run_do_not_hold_back_other_work;
      test_case "a failed turn holds the whole run" `Quick
        test_a_failed_turn_holds_the_whole_run;
      test_case "paused owner is preserved" `Quick test_paused_owner_keeps_its_result;
      test_case "unreadable result remains pending until owner repair" `Quick test_unreadable_result_is_not_consumed;
      test_case "a shutdown hold waits and the first pass after its release notifies" `Quick
        test_shutdown_hold_waits_then_notifies;
      test_case "a server with no settings keeps other work and the result" `Quick
        (test_no_route_preserves_unrelated_work_and_receipt ~corrupt:false);
      test_case "corrupt receipt cannot block a server with no settings" `Quick
        (test_no_route_preserves_unrelated_work_and_receipt ~corrupt:true);
      test_case "multiple Codex candidates remain recoverable" `Quick
        test_multiple_codex_candidates_remain_recoverable;
      test_case "quiet owner consumes result through actual heartbeat scheduling" `Quick
        test_quiet_result_enters_the_actual_cycle_decision;
      test_case "broken carrier prevents a scheduled dispatch until repair" `Quick
        test_broken_carrier_holds_the_batch;
      test_case "a new registration recovers the original receipt" `Quick
        test_new_registration_recovers_the_same_unread_result;
      test_case "concurrent holds let scheduled work advance" `Quick
        test_concurrent_holds_leave_the_next_source_ready;
      test_case "a failed turn records its hold while the intake is busy" `Quick
        test_a_hold_does_not_wait_for_the_intake;
      test_case "a result without a channel shares the turn with scheduled work" `Quick
        test_result_without_a_channel_shares_the_turn_with_scheduled_work;
      test_case "a conversation's result leaves scheduled work for its own turn" `Quick
        test_result_of_a_conversation_leaves_scheduled_work_for_its_own_turn]]
