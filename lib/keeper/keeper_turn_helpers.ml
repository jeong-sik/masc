(* Keeper_turn_helpers — string matching, event reporting, trajectory/receipt
   helpers, FSM guard post-actions, and local discovery readiness.

   Extracted from keeper_unified_turn.ml (L21-326) during the god-file split. *)

open Keeper_meta_contract

let side_effect_metric_label side_effect =
  let trimmed = String.trim side_effect in
  let normalized =
    String.map
      (function
        | ' ' | ':' | '/' -> '_'
        | c -> c)
      trimmed
  in
  if String.equal normalized "" then "unknown" else normalized
;;

let report_keeper_cycle_side_effect_issue
      ~(config : Workspace.config)
      ~(keeper_name : string)
      ~(side_effect : string)
      ?(severity = `Warn)
      (detail : string)
  : unit
  =
  let message = Printf.sprintf "keeper cycle %s failed: %s" side_effect detail in
  Keeper_registry_error_recording.record ~base_path:config.base_path keeper_name message;
  Otel_metric_store.inc_counter
    Keeper_metrics.(to_string DispatchEventFailures)
    ~labels:[ "keeper", keeper_name; "site", side_effect_metric_label side_effect ]
    ();
  match severity with
  | `Warn -> Log.Keeper.warn "%s: %s" keeper_name message
  | `Error -> Log.Keeper.error "%s: %s" keeper_name message
;;

let open_trajectory ~config ~(meta : keeper_meta) =
  Trajectory.create_accumulator
    ~masc_root:(Workspace.masc_dir config)
    ~keeper_name:meta.name ~trace_id:(Keeper_id.Trace_id.to_string meta.runtime.trace_id)
    ?task_id:(Option.map Keeper_id.Task_id.to_string meta.current_task_id) ()
;;

let seal_trajectory
      ~(config : Workspace.config)
      ~(keeper_name : string)
      (trajectory : Trajectory.accumulator)
      (outcome : Trajectory.trajectory_outcome)
  : unit
  =
  try
    match Trajectory.finalize trajectory outcome with
    | Trajectory.Finalized trajectory -> Log.Keeper.debug
      "%s: trajectory finalized outcome=%s total_tool_calls=%d"
      keeper_name
      (Trajectory.outcome_to_string trajectory.outcome)
      trajectory.total_tool_calls
    | Trajectory.Finalization_pending pending ->
      report_keeper_cycle_side_effect_issue
        ~config ~keeper_name ~side_effect:"trajectory finalize" ~severity:`Error
        ("trajectory persistence remains pending: " ^ Trajectory_buffer.outcome_label pending)
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | e when Keeper_owner_signals.is_owner_cancel_reason e -> raise e
  | exn ->
    report_keeper_cycle_side_effect_issue
      ~config
      ~keeper_name
      ~side_effect:"trajectory finalize"
      ~severity:`Error
      (Printexc.to_string exn)
;;

let trajectory_outcome_of_result = function
  | Ok (_ : Keeper_agent_result.run_result) -> Trajectory.Completed
  | Error error when Keeper_error_classify.is_input_required_error error ->
    Trajectory.Gated "input_required"
  | Error error -> Trajectory.Failed (Agent_core.Error.to_string error)
;;

let with_trajectory ~config ~(meta : keeper_meta) run =
  let trajectory = open_trajectory ~config ~meta in
  (* A stop must not leave the record open, nor may it take the result of a
     run that is already over. *)
  let seal outcome =
    Eio.Cancel.protect (fun () ->
      seal_trajectory ~config ~keeper_name:meta.name trajectory outcome)
  in
  match run trajectory with
  | (settlement : Keeper_agent_result.turn_settlement) ->
    seal (trajectory_outcome_of_result settlement.result);
    settlement
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    seal (Trajectory.Failed (Printexc.to_string exn));
    Printexc.raise_with_backtrace exn backtrace
;;

let record_execution_receipt_gap
      ~(config : Workspace.config)
      ~(meta : keeper_meta)
      ~(stale_reason : string)
      ~(error : string)
      ()
  : unit
  =
  try
    let masc_root = Workspace.masc_dir config in
    Telemetry_coverage_gap.record
      ~masc_root
      ~source:"execution_receipt"
      ~producer:"keeper_unified_turn.pre_dispatch"
      ~durable_store:
        (Filename.concat
           (Filename.concat
              (Filename.concat masc_root Common.keepers_runtime_dirname)
              meta.name)
           Keeper_types_support.execution_receipts_dirname)
      ~dashboard_surface:"/graphql"
      ~stale_reason
      ~keeper_name:meta.name
      ~trace_id:(Keeper_id.Trace_id.to_string meta.runtime.trace_id)
      ~error
      ()
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | e when Keeper_owner_signals.is_owner_cancel_reason e -> raise e
  | exn ->
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string WriteMetaFailures)
      ~labels:[ "keeper", meta.name; "phase", "receipt_coverage_gap" ]
      ();
    Log.Keeper.warn ~keeper_name:meta.name
      "pre-dispatch execution_receipt coverage gap append failed: %s"
      (Printexc.to_string exn)
;;

let pre_dispatch_tool_surface : Keeper_execution_receipt.tool_surface =
  { turn_lane = Keeper_agent_tool_surface.Lane_pre_dispatch }
;;

let record_pre_dispatch_terminal_observation
      ~(config : Workspace.config)
      ~(meta : keeper_meta)
      ~(runtime_id : string)
      ~(outcome : [ `Cancelled | `Error | `Skipped ])
      ~(terminal_reason : Keeper_terminal_reason.t)
      ~(trajectory_outcome : Trajectory.trajectory_outcome)
      ~(keeper_turn_id : int)
      ?error_kind
      ?error_message
      ()
  : unit
  =
  let turn_kind : Activity_event_kind.keeper_turn =
    match outcome with
    | `Cancelled -> Cancelled
    | `Error -> Blocked
    | `Skipped -> Skipped
  in
  let activity_kind = Activity_event_kind.to_string (Keeper_turn turn_kind) in
  let outcome = (outcome :> Keeper_execution_receipt.outcome_kind) in
  let runtime_id_string =
    runtime_id
  in
  let terminal_reason_code = Keeper_terminal_reason.to_wire terminal_reason in
  let trace_id = Keeper_id.Trace_id.to_string meta.runtime.trace_id in
  Keeper_turn_finish.with_run ~config ~keeper_name:meta.name ~trace_id ~keeper_turn_id
  @@ fun finish ->
  let started_at = now_iso () in
  seal_trajectory ~config ~keeper_name:meta.name (open_trajectory ~config ~meta)
    trajectory_outcome;
  let ended_at = now_iso () in
  let receipt : Keeper_execution_receipt.t =
    { keeper_name = meta.name
    ; trace_id
    ; turn_count = Some keeper_turn_id
    ; agent_core_turn_count = None
    ; current_task_id = Option.map Keeper_id.Task_id.to_string meta.current_task_id
    ; outcome
    ; terminal_reason
    ; response_text_present = false
    ; completion_contract_result = Keeper_execution_receipt.Completion_not_dispatched
    ; actionable_signal = None
      (* Pre-dispatch receipt: the turn never ran, so no world observation was
         captured. Completion evidence remains observation-only. *)
    ; tool_surface = pre_dispatch_tool_surface
    ; sandbox_kind = Keeper_execution_receipt.sandbox_kind_of_meta meta
    ; sandbox_root = Some (Keeper_sandbox.host_root_abs_of_meta ~config meta)
    ; network_mode = meta.network_mode
    ; runtime_id
    ; runtime_selected_model = None
    ; runtime_attempt_count = 0
    ; runtime_lane_attempt_count = 0
    ; runtime_lane_evidence = None
    ; runtime_fallback_applied = false
    ; runtime_outcome = Keeper_execution_receipt.Runtime_not_dispatched
      (* A pre-dispatch receipt never reached a provider, so it took up no
         deferred lane, and it ends before the walk that could defer one. *)
    ; degraded_retry_applied = None
    ; degraded_retry_deferred = None
    ; stop_reason = None
    ; error_kind
    ; error_message
    ; started_at
    ; ended_at
    ; extra_system_context_digest = None
    ; extra_system_context_injected_size = None
    ; extra_system_context_computed_size = None
    ; agent_core_internal_runtime_allowed = false
    }
  in
  let receipt_path = ref None in
  let append_manifest ?status ?decision ~site event =
    let status =
      match status with
      | Some status -> status
      | None -> Keeper_execution_receipt.outcome_kind_to_string outcome
    in
    Keeper_runtime_manifest.make ~ts:ended_at ~keeper_name:meta.name
      ~trace_id ~keeper_turn_id ~event
      ~runtime_id:runtime_id_string ~status ?decision ?receipt_path:!receipt_path ()
    |> Keeper_runtime_manifest.append_best_effort ~site config
  in
  append_manifest
    ~site:"pre_dispatch_blocked"
    ~decision:
      (`Assoc
        [
          ("activity_kind", `String activity_kind);
          ( "outcome",
            `String (Keeper_execution_receipt.outcome_kind_to_string outcome)
          );
          ("terminal_reason_code", `String terminal_reason_code);
          ("runtime_id", `String runtime_id_string);
          ( "error_message",
            match error_message with
            | None -> `Null
            | Some message -> `String message );
        ])
    Keeper_runtime_manifest.Pre_dispatch_blocked;
  let receipt_append_ok =
    try
      ignore
        (Keeper_execution_receipt.append_notifying_commit config receipt
           ~on_committed:(fun path ->
             receipt_path := Some path;
             Keeper_turn_finish.published finish ~runtime_id ~receipt_path:path)
         : Keeper_execution_receipt.operator_disposition);
      true
    with
    | Eio.Cancel.Cancelled _ as e -> raise e
    | e when Keeper_owner_signals.is_owner_cancel_reason e -> raise e
    | exn ->
      let error = Printexc.to_string exn in
      Otel_metric_store.inc_counter
        Keeper_metrics.(to_string WriteMetaFailures)
        ~labels:[ "keeper", meta.name; "phase", "receipt_append" ]
        ();
      Log.Keeper.warn ~keeper_name:meta.name
        "pre-dispatch execution_receipt append failed: %s"
        error;
      record_execution_receipt_gap
        ~config
        ~meta
        ~stale_reason:"pre_dispatch_execution_receipt_append_failed"
        ~error
        ();
      false
  in
  if receipt_append_ok then
    append_manifest
      ~site:"pre_dispatch_receipt_appended"
      Keeper_runtime_manifest.Receipt_appended;
  Keeper_turn_finish.finish finish (fun () ->
    append_manifest
      ~site:"pre_dispatch_turn_finished"
      ~decision:
        (`Assoc
          [
            ( "outcome",
              `String (Keeper_execution_receipt.outcome_kind_to_string outcome)
            );
            ("terminal_reason_code", `String terminal_reason_code);
            ("receipt_append_ok", `Bool receipt_append_ok);
          ])
      Keeper_runtime_manifest.Turn_finished);
  try
    let event =
      Activity_graph.emit
        config
        ~actor:{ kind = "agent"; id = meta.name }
        ~kind:activity_kind
        ~payload:
          (`Assoc
              [ "keeper_name", `String meta.name
              ; "trace_id", `String trace_id
              ; ( "outcome"
                , `String (Keeper_execution_receipt.outcome_kind_to_string outcome)
                )
              ; "terminal_reason_code", `String terminal_reason_code
              ; "runtime_id", `String runtime_id_string
              ])
        ()
    in
    Log.Keeper.debug
      "%s: activity graph %s emitted seq=%d"
      meta.name
      activity_kind
      event.seq
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | e when Keeper_owner_signals.is_owner_cancel_reason e -> raise e
  | exn ->
    report_keeper_cycle_side_effect_issue
      ~config
      ~keeper_name:meta.name
      ~side_effect:(activity_kind ^ " emit")
      (Printexc.to_string exn)
;;
