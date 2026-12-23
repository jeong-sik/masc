module Commit = Dashboard_observation_commit
module Input = Server_observation_input

let observation scope topic : Sse_event.Types.dashboard_observation_changed_payload =
  { topic; scope }
let workspace topics = List.map (observation `Workspace) topics
let keeper name topics = List.map (observation (`Keeper name)) topics

let observations = function
  | Input.Chat_operation { keeper = keeper_name; operation_id } ->
      [observation (`Operation { keeper_name; operation_id }) `Chat_operation]
  (* The Shell counts the Keepers that run, and the MCP client list shows
     each registered Keeper with a status its phase decides. *)
  | Keeper { keeper = name; change = Phase _ } ->
      keeper name [`Keeper_row; `Keeper_sandbox; `Keeper_runtime_trace]
      @ workspace [`Shell; `Ide_presence]
  | Keeper { keeper = name; change = Composite | Row } ->
      keeper name [`Keeper_row; `Keeper_sandbox; `Keeper_runtime_trace]
  (* The Shell counts the turns of the last 24 hours. A turn is counted before
     its slot closes, and the slot closing is what sends this. *)
  | Keeper { keeper = name; change = Turn } ->
      keeper name [`Keeper_turns; `Keeper_row; `Keeper_runtime_trace]
      @ workspace [`Telemetry; `Shell]
  | Keeper { change = Turn_preview; _ } -> []
  | Keeper { keeper = name; change = Native_tasks | Child_content } ->
      keeper name [`Keeper_runtime_trace; `Keeper_sandbox]
  | Keeper { keeper = name; change = Memory_journal } ->
      keeper name [`Keeper_memory_health]
  | Keeper { keeper = name; change = Async_requests } ->
      keeper name [`Async_requests]
  (* The Keeper row reads none of these (Keeper_tool_surface_ops.keeper_row_json),
     so each names only its own read. *)
  | Keeper { keeper = name; change = Asks } -> keeper name [`Keeper_asks]
  | Keeper { keeper = name; change = Tool_approval_waits } -> keeper name [`Tool_approval_waits]
  (* The Tools read answers the native tools a Keeper's client offers, and the
     approval mode decides those (Keeper_native_posture). *)
  | Keeper { keeper = name; change = Tool_approval_mode } ->
      keeper name [`Tool_approval_mode] @ workspace [`Tools]
  | Keeper { keeper = name; change =
      Event_queue
      | Waiting_inventory Keeper_waiting_inventory_broadcast.(Event_queue | Chat_operation) } ->
      keeper name [`Keeper_queue]
  (* The Gate queue lists every Keeper's waiting approvals in one read. *)
  | Keeper { keeper = _; change =
      Waiting_inventory Keeper_waiting_inventory_broadcast.(Approval_count | Approval_detail) } ->
      workspace [`Gate_queue]
  | Keeper { change = Chat; _ } -> []
  (* The runtime document lists each Keeper's lanes and the runtimes on offer
     (Runtime_resolved_view.load). A Keeper made or removed, or a runtime
     catalogue change, moves it. The Shell lists the Keeper groups. The Tools
     read answers one Keeper's tools through the runtime it is assigned. The
     MCP client list has a row for each registered Keeper. *)
  | Every_keeper_row ->
      workspace [`Keeper_row; `Runtime_resolved; `Shell; `Tools; `Ide_presence]
  | Gate Approvals -> workspace [`Gate_queue; `Gate_tool_events]
  | Gate Rules -> workspace [`Gate_policy; `Gate_tool_events]
  (* A lane's mode decides which queued rows wait for a person
     (Keeper_gate_person.waits_for_person), so the queue read changes too. *)
  | Gate (Mode | External_mode) -> workspace [`Gate_policy; `Gate_queue; `Gate_tool_events]
  | Gate (Installation_asks _) -> workspace [`Installation_asks; `Gate_tool_events]
  | Connector _ -> workspace [`Gate_connector]
  | Store Schedule -> workspace [`Scheduled_automation]
  | Store Runtime_config -> workspace [`Runtime_resolved; `Skills; `Tools; `Shell]
  | Store Skill_catalog -> workspace [`Skills; `Skill_usage; `Tools; `Tool_metrics]
  | Store (Tools | Lane_addon_exports) -> workspace [`Tools; `Tool_metrics]
  | Store Goals -> workspace [`Telemetry]
  (* An agent record written again, its last signal included, which the MCP
     client list shows. *)
  | Workspace_agent_signal _ -> workspace [`Ide_presence]
  | Agent_core { keeper = name } ->
      workspace [`Telemetry] @ keeper name [`Keeper_runtime_trace]
  | Telemetry_sample -> workspace [`Telemetry; `Model_metrics]
  | Telemetry_gap -> workspace [`Telemetry; `Tool_metrics]
  | Keeper_tool_call { keeper = name } ->
      keeper name [`Keeper_runtime_trace]
      @ workspace [`Tool_metrics; `Gate_tool_events; `Ide_events; `Activity; `Telemetry]
  (* A call the Gate allows at once never enters the queue, and the decision
     history lists only [Resolved] records. Every allowed tool call writes this
     record, so naming the queue here would read it again on each one. *)
  | Keeper_approval_audit { keeper = _; event = Gate_allowed } ->
      workspace [`Gate_tool_events; `Telemetry]
  | Keeper_approval_audit { keeper = _; event =
      ( Pending | Resolved | Summary_updated | Rule_created | Rule_renewed
      | Rule_deleted | Grant_consumed | Gate_exact_rule_expired
      | Gate_exact_rule_store_degraded | Gate_grant_unavailable
      | Auto_judge_operator_retry_started | Auto_judge_block_observation_superseded
      | Auto_judge_restart_worker_recovered | Auto_judge_restart_judgment_recovered ) } ->
      workspace [`Gate_queue; `Gate_tool_events; `Telemetry]
  | Dataset (Keeper_metrics { keeper = name }) ->
      keeper name [`Keeper_turns]
      @ workspace [`Model_metrics; `Telemetry]
  | Dataset (Memory_health { keeper = name }) ->
      keeper name [`Keeper_memory_health]
  | Dataset Verification_requests -> workspace [`Verification_requests]
  | Dataset Runtime_probe -> workspace [`Runtime_probe]
  | Dataset Runtime_config -> workspace [`Runtime_resolved; `Tools; `Skills]
  | Dataset (Provider_usage | Provider_standing | Account_emails) ->
      workspace [`Runtime_resolved]
  | Dataset (Runtime_metrics | Keeper_costs) -> workspace [`Model_metrics; `Telemetry]
  (* The Shell counts the agents, the Tasks and the rejections nobody
     answered. *)
  | Dataset (Clients | Backlog) -> workspace [`Shell]
  | Dataset Repositories -> workspace [`Ide_events]
  | Dataset (Candle_ledger | Candle_shop_receipts | Goals | Harness_verdicts | Machine_live _ | Play_room _
      | Lane_addons _ | Lane_addon_declarations | Browser_observation _ | Keeper_oauth_attempts _
      | World_memory | Play_seats | Patchbay | Runtime_alerts | Dashboard_observation _) -> []
;;

module Changes = Server_workspace_invalidation.Make (struct
  type t = Commit.change
  let compare = Stdlib.compare
end)

let install ~state ~sw ~mono_clock =
  let ready, resolve_ready = Eio.Promise.create () in
  let initial = ref true in
  Server_observation_refresh.install_scoped ~state ~sw
    ~install:(fun ~scope ~sw ~is_current ->
      let base_path = scope.Mcp_server.config.base_path in
      let publish payload =
        if is_current () then (
          if payload.Sse_event.Types.topic = `Activity || payload.topic = `Ide_events
          then Server_dashboard_http_core_cache.invalidate_ide_file_activity ~base_path;
          if payload.topic = `Activity then
            Public_activity_window.invalidate ~base_path;
          (match payload.scope with
           | `Keeper name ->
               (* The composite holds the Keeper's queue depth
                  (Keeper_composite_observer.run_state), which no row notice
                  follows. *)
               if payload.topic = `Keeper_row || payload.topic = `Keeper_queue then
                 Server_dashboard_http_keeper_api_types.invalidate_keeper_composite_cache
                   ~base_path ~name;
               if payload.topic = `Keeper_runtime_trace then
                 Server_dashboard_http_keeper_api_types.invalidate_keeper_runtime_traces
                   ~base_path ~name
           | `Workspace ->
               if payload.topic = `Keeper_row then
                 Server_dashboard_http_keeper_api_types.invalidate_workspace_keeper_composites ~base_path
           | `Operation _ | `Artifact _ -> ());
          if is_current () then
            Workspace_dataset_event.announce_dashboard_observation
              ~scope:payload.scope payload.topic)
      in
      let enqueue = Changes.start ~sw ~mono_clock ~publish:(function
        | Commit.Process topic -> publish { Sse_event.Types.topic; scope = `Workspace }
        | Commit.Workspace { base_path = written_owner; payload } ->
            (* A writer may use a symlink or a relative spelling. Resolving
               that owner is deferred until this switch-owned publication;
               it must not suspend an already-committed store mutation. *)
            if is_current () && Fs_compat.same_path written_owner base_path
            then publish payload)
      in
      let unsubscribe_commits = Commit.subscribe enqueue in
      let unsubscribe_metrics = Tool_metrics.subscribe_written
          (fun () -> enqueue (Commit.Process `Tool_metrics)) in
      let unsubscribe_activity = Activity_graph.subscribe_written (fun ~base_path ->
        enqueue (Commit.Workspace {
          base_path; payload = observation `Workspace `Activity })) in
      (* The list of provider accounts is a person's own, so every list in
         the workspace reads itself again (RFC
         a-notice-names-the-read-that-changed 3.7). *)
      let unsubscribe_accounts = Provider_accounts_view.subscribe_changed
          (fun () -> enqueue (Commit.Process `Provider_accounts)) in
      Eio.Switch.on_release sw (fun () ->
        unsubscribe_commits ();
        unsubscribe_metrics ();
        unsubscribe_activity ();
        unsubscribe_accounts ());
      Input.subscribe ~sw ~base_path
        ~observer_instance_id:(Server_observer_scope.instance_id scope)
        (fun input ->
          List.iter (fun payload -> enqueue (Commit.Workspace { base_path; payload }))
            (observations input));
      if !initial && is_current () then (
        initial := false;
        Eio.Promise.resolve resolve_ready ()));
  Eio.Promise.await ready
;;
