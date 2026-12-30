(** Success-path post-processing for [Keeper_unified_turn]. *)

module KEC = Keeper_context_runtime
module KUM = Keeper_unified_metrics
open Keeper_meta_contract

(* success-path keeper-facing metric label = external boundary; redact via SSOT. *)
let runtime_lane_label = Boundary_redaction.to_string Boundary_redaction.runtime_lane_label

(* cost_usd is accounted independently of token-count trust (token⊥cost), so the
   turn cost no longer needs a usage-trust classification. *)
let turn_cost (resolution : Keeper_usage_resolution.t) =
  match resolution.delta with
  | Some delta -> Keeper_usage_resolution.reported_cost_usd delta
  | None -> 0.0
;;

let apply_lifecycle
      ~config
      ~meta
      (result : Keeper_agent_run.run_result)
  =
  let lifecycle : KEC.post_turn_lifecycle =
    KEC.apply_post_turn_lifecycle ~config ~meta
      ~checkpoint:(Option.map Keeper_turn_history.checkpoint result.history)
  in
  lifecycle
;;

type terminal_outcome =
  | Terminal_done
  | Terminal_checkpoint
  | Terminal_input_required

type handle_result =
  | Completed of Keeper_meta_contract.keeper_meta

(* An autonomous turn moves the message lane's cursor past the rows it was
   shown. A turn that rolled over leaves the cursor where it was: the turn
   that takes the work up is shown the same rows, and the mention text lives
   only in those rows (RFC turn-rolls-over-when-one-turn-overflows-the-window,
   R6). That turn moves the cursor when it ends. *)
let acknowledge_pending_messages
      ~(stop_reason : Runtime_agent.stop_reason)
      (meta : Keeper_meta_contract.keeper_meta)
      (pending_messages : Keeper_world_observation_message_scope.pending_message list)
  =
  match stop_reason, List.rev pending_messages with
  | Runtime_agent.Rolled_over _, ([] | _ :: _)
  | ( ( Runtime_agent.Completed _
      | Runtime_agent.Yielded_to_durable_stimulus _
      | Runtime_agent.InputRequired _ )
    , [] ) -> meta
  | ( ( Runtime_agent.Completed _
      | Runtime_agent.Yielded_to_durable_stimulus _
      | Runtime_agent.InputRequired _ )
    , latest :: (_ : Keeper_world_observation_message_scope.pending_message list) ) ->
    { meta with
      runtime =
        { meta.runtime with message_scope_ack_id = Some latest.message_id }
    }
;;

let terminal_outcome_of_result result =
  match result.Keeper_agent_run.stop_reason with
  | Runtime_agent.Completed _ -> Terminal_done
  | Runtime_agent.InputRequired _ -> Terminal_input_required
  | Runtime_agent.Yielded_to_durable_stimulus _
  | Runtime_agent.Rolled_over _ ->
    Terminal_checkpoint
;;

let terminal_outcome_to_activity_kind outcome : Activity_event_kind.t =
  Keeper_turn
    (match outcome with
     | Terminal_done | Terminal_checkpoint -> Completed
     | Terminal_input_required -> Input_required)

let terminal_outcome_to_label = function
  | Terminal_done -> "done"
  | Terminal_checkpoint -> "checkpoint"
  | Terminal_input_required -> "input_required"

let terminal_outcome_to_log_label = function
  | Terminal_done -> "OK"
  | Terminal_checkpoint -> "checkpoint"
  | Terminal_input_required -> "input_required"

let append_metrics_snapshot
      ~config
      ~meta
      ~updated_meta
      ~observation
      ~keeper_turn_id
      ~channel
      ~result
      ~latency_ms
      ~usage_resolution
      ~cache_window
      ~turn_cost
      ~(lifecycle : KEC.post_turn_lifecycle)
  =
  (* Single typed channel for the whole cycle: post helpers + the metrics
     snapshot + the failure-path label all derive from one value, so the
     reactive/autonomous decision can no longer drift between sites. *)
  let channel_tag = Keeper_world_observation.channel_to_string channel in
  Cancel_safe.observe
    ~on_exn:(fun exn ->
      Otel_metric_store.inc_counter
        Keeper_metrics.(to_string MetricEmitDropped)
        ~labels:
          [ "keeper", updated_meta.name
          ; "channel", channel_tag
          ; "site", Keeper_metric_emit_dropped_site.(to_label Keeper_unified_turn)
          ]
        ();
      Log.Keeper.error
        ~keeper_name:updated_meta.name
        "write metrics snapshot failed after keeper cycle: %s"
        (Printexc.to_string exn);
      Otel_metric_store.inc_counter
        Keeper_metrics.(to_string TurnMetricsSnapshotFailures)
        ~labels:
          [ "keeper", meta.Keeper_meta_contract.name
          ; "site", "post_cycle"
          ]
        ())
    (fun () ->
       KUM.append_metrics_snapshot
         ~config
         ~meta:updated_meta
         ~observation
         ~keeper_turn_id
         ~result
         ~latency_ms
         ~usage_resolution
         ?cache_window
         ~turn_cost
         ~channel
         ~checkpoint_bytes:lifecycle.checkpoint_bytes
         ~message_count:lifecycle.message_count
         ())
;;

let emit_activity_graph
      ~config
      ~updated_meta
      ~(result : Keeper_agent_run.run_result)
      ~usage_resolution
      ~latency_ms
      ~turn_cost
      ~usage_trust
      ~turn_mode_label
      ~(lifecycle : KEC.post_turn_lifecycle)
      ~wall_tokens_per_second
      ~terminal_outcome
  =
  Cancel_safe.observe
    ~on_exn:(fun exn ->
      Keeper_turn_helpers.report_keeper_cycle_side_effect_issue
        ~config
        ~keeper_name:updated_meta.name
        ~side_effect:"activity_graph"
        (Printexc.to_string exn))
    (fun () ->
       let activity_kind =
         Activity_event_kind.to_string (terminal_outcome_to_activity_kind terminal_outcome)
       in
       let delta = usage_resolution.Keeper_usage_resolution.delta in
       let delta_field f =
         match delta with Some usage -> `Int (f usage) | None -> `Null
       in
       (* A cache count the runtime did not report is null, as with no
          delta. *)
       let cache_field f =
         match delta with
         | Some usage -> Json_encode.int_opt (f usage)
         | None -> `Null
       in
       (* The turn's cost row reads a cache miss the same way: it needs a
          reported cache read, and an unreported cache write adds none. *)
       let cache_miss_input_tokens =
         Option.bind delta (fun (usage : Keeper_usage_resolution.sample) ->
           Option.map
             (fun cache_read_input_tokens ->
                Keeper_hooks_agent_core.cache_miss_input_tokens
                  ~input_tokens:usage.input_tokens
                  ~cache_creation_input_tokens:
                    (Option.value usage.cache_creation_input_tokens ~default:0)
                  ~cache_read_input_tokens)
             usage.cache_read_input_tokens)
       in
       let event =
         Activity_graph.emit
        config
        ~actor:{ kind = "agent"; id = updated_meta.Keeper_meta_contract.name }
        ~kind:activity_kind
        ~payload:
          (`Assoc
              ([ "keeper_name", `String updated_meta.name
               ; "terminal_outcome", `String (terminal_outcome_to_label terminal_outcome)
               ; ( "input_tokens"
                 , delta_field (fun usage -> usage.Keeper_usage_resolution.input_tokens) )
               ; ( "output_tokens"
                 , delta_field (fun usage -> usage.Keeper_usage_resolution.output_tokens) )
               ; ( "cache_creation_tokens"
                 , cache_field (fun usage -> usage.Keeper_usage_resolution.cache_creation_input_tokens) )
               ; ( "cache_read_tokens"
                 , cache_field (fun usage -> usage.Keeper_usage_resolution.cache_read_input_tokens) )
               ; ( "cache_miss_input_tokens"
                 , Option.fold ~none:`Null ~some:(fun value -> `Int value) cache_miss_input_tokens )
               ; ( "cost_usd"
                 , match delta with
                   | Some { cost_usd = Some _; _ } -> `Float turn_cost
                   | Some { cost_usd = None; _ } | None -> `Null )
               ; "usage_resolution", Keeper_usage_resolution.to_json usage_resolution
               ; "latency_ms", `Int latency_ms
               ; "model_used", `Null
               ; "resolved_model_id", `Null
               ; "usage_trust", `String (KUM.usage_trust_to_string usage_trust)
               ; ( "usage_anomaly_reasons"
                 , `List
                     (List.map
                        (fun reason -> `String reason)
                        (KUM.usage_trust_reasons usage_trust)) )
               ; "turn_mode", `String turn_mode_label
               ; "checkpoint_bytes", Json_encode.int_opt lifecycle.KEC.checkpoint_bytes
               ]
               @ (match wall_tokens_per_second with
                  | Some v -> [ "tokens_per_second", `Float v ]
                  | None -> [])
               @
               match result.inference_telemetry with
               | Some t ->
                 (match t.reasoning_tokens with
                  | Some n -> [ "reasoning_tokens", `Int n ]
                  | None -> [])
                 @
                   (match t.timings with
                   | Some ti ->
                     (match ti.prompt_per_second with
                      | Some v -> [ "prompt_per_second", `Float v ]
                      | None -> [])
                     @
                       (match ti.predicted_per_second with
                       | Some v -> [ "hw_decode_tokens_per_second", `Float v ]
                       | None -> [])
                   | None -> [])
               | None -> []))
        ~tags:[ "keeper"; "turn"; "metrics" ]
        ()
       in
       Log.Keeper.debug
         "%s: activity graph %s emitted seq=%d"
         updated_meta.name
         activity_kind
         event.seq)
;;

let emit_usage_metrics_and_log
      ~updated_meta
      ~result
      ~usage_resolution
      ~latency_ms
      ~usage_trust
      ~turn_mode_label
      ~terminal_outcome
  =
  let outcome_str =
    match result.Keeper_agent_run.stop_reason with
    | Runtime_agent.Completed _ -> "completed"
    | Runtime_agent.Yielded_to_durable_stimulus { turns_used; _ } ->
      Printf.sprintf "yielded_to_durable_stimulus(%d)" turns_used
    | Runtime_agent.Rolled_over { turns_used; _ } ->
      Printf.sprintf "rolled_over(%d)" turns_used
    | Runtime_agent.InputRequired { turns_used; _ } ->
      Printf.sprintf "input_required(%d)" turns_used
  in
  let outcome_label =
    match terminal_outcome with
    | Terminal_done -> "success"
    | Terminal_input_required -> "input_required"
     | Terminal_checkpoint ->
      (match result.stop_reason with
       | Runtime_agent.Yielded_to_durable_stimulus _ ->
         "yielded_to_durable_stimulus"
       | Runtime_agent.Rolled_over _ -> "rolled_over"
       | Runtime_agent.InputRequired _ -> "input_required"
       | Runtime_agent.Completed _ -> "success")
  in
  Otel_metric_store.inc_counter
    Keeper_metrics.(to_string Turns)
    ~labels:[ "keeper", updated_meta.name; "outcome", outcome_label ]
    ();
  (match usage_resolution.Keeper_usage_resolution.delta with
   | Some usage ->
    (* Otel counters are monotonic. Invalid negative provider counters remain
       in JSONL/meta/log evidence and are described by [usage_trust]; they are
       not submitted as negative counter deltas. *)
    if usage.input_tokens >= 0
    then
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string InputTokens)
      ~labels:[ "keeper", updated_meta.name; "model", runtime_lane_label ]
      ~delta:(float_of_int usage.input_tokens)
      ();
    if usage.output_tokens >= 0
    then
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string OutputTokens)
      ~labels:[ "keeper", updated_meta.name; "model", runtime_lane_label ]
      ~delta:(float_of_int usage.output_tokens)
      ();
    (* A cache count the runtime did not report adds nothing to the
       counter, as a reported 0 does. *)
    (match usage.cache_creation_input_tokens with
     | Some count when count > 0 ->
       Otel_metric_store.inc_counter
         Keeper_metrics.(to_string CacheCreationTokens)
         ~labels:[ "keeper", updated_meta.name; "model", runtime_lane_label ]
         ~delta:(float_of_int count)
         ()
     | Some _ | None -> ());
    (match usage.cache_read_input_tokens with
     | Some count when count > 0 ->
       Otel_metric_store.inc_counter
         Keeper_metrics.(to_string CacheReadTokens)
         ~labels:[ "keeper", updated_meta.name; "model", runtime_lane_label ]
         ~delta:(float_of_int count)
         ()
     | Some _ | None -> ())
   | None -> ());
  (match usage_trust with
   | Keeper_usage_trust.Usage_untrusted reasons ->
    List.iter
      (fun reason ->
         Otel_metric_store.inc_counter
           Keeper_metrics.(to_string UsageAnomalies)
           ~labels:
             [ "keeper", updated_meta.name
             ; "model", runtime_lane_label
             ; "reason", reason
             ]
           ())
      reasons;
    let log_usage =
      if Keeper_usage_trust.warns_operator usage_trust
      then Log.Keeper.warn
      else Log.Keeper.info
    in
    log_usage
      ~keeper_name:updated_meta.name
      "%s: keeper usage telemetry %s runtime_lane=%s reasons=%s input=%d output=%d"
      updated_meta.name
      (if Keeper_usage_trust.warns_operator usage_trust
       then "untrusted"
       else "unavailable")
      runtime_lane_label
      (String.concat "," reasons)
      result.usage.input_tokens
      result.usage.output_tokens
   | Keeper_usage_trust.Usage_missing ->
     Log.Keeper.info
       ~keeper_name:updated_meta.name
       "%s: keeper usage telemetry missing runtime_lane=%s"
       updated_meta.name
       runtime_lane_label
   | Keeper_usage_trust.Usage_trusted -> ());
  let logged_total_tokens =
    match usage_resolution.delta with
    | Some usage -> usage.input_tokens + usage.output_tokens
    | None -> 0
  in
  Log.Keeper.info
    ~keeper_name:updated_meta.name
    ~category:Log.Turn
    "%s: keeper cycle %s runtime_lane=%s tokens=%d latency=%dms mode=%s stop=%s"
    updated_meta.name
    (terminal_outcome_to_log_label terminal_outcome)
    runtime_lane_label
    logged_total_tokens
    latency_ms
    turn_mode_label
    outcome_str
;;

let emit_resolved_cost_event
      ~config
      ~meta
      ~task_id
      ~keeper_turn_id
      ~agent_core_turn_ordinal
      ~(result : Keeper_agent_run.run_result)
      ~(usage_resolution : Keeper_usage_resolution.t)
      ~usage_trust
  =
  let usage, usage_missing =
    match usage_resolution.delta with
    | Some usage -> usage, false
    | None ->
      ( { Keeper_usage_resolution.input_tokens = 0
        ; output_tokens = 0
        ; cache_creation_input_tokens = None
        ; cache_read_input_tokens = None
        ; cost_usd = None
        }
      , true )
  in
  Keeper_hooks_agent_core.emit_cost_event
    ~masc_root:(Common.masc_dir_from_base_path ~base_path:config.Workspace.base_path)
    ~agent_name:meta.Keeper_meta_contract.name
    ~task_id
    ~trace_id:(Keeper_id.Trace_id.to_string meta.runtime.trace_id)
    ~keeper_turn_id
    ~agent_core_turn_ordinal
    ~model:result.model_used
    ~input_tokens:usage.input_tokens
    ~output_tokens:usage.output_tokens
    ~cost_usd:usage.cost_usd
    ?cache_creation_input_tokens:usage.cache_creation_input_tokens
    ?cache_read_input_tokens:usage.cache_read_input_tokens
    ~usage_missing
    ~usage_projection:Cost_ledger.Resolved_delta
    ~usage_trust
    ?telemetry:result.inference_telemetry
    ()
;;

let turn_end_of_terminal_outcome = function
  | Terminal_done -> Keeper_unified_metrics_decision.Ended_success
  | Terminal_checkpoint -> Keeper_unified_metrics_decision.Ended_checkpoint
  | Terminal_input_required -> Keeper_unified_metrics_decision.Ended_input_required

let terminal_reason_of_result (result : Keeper_agent_run.run_result) =
  match Keeper_execution_receipt.disposition_of_stop_reason result.stop_reason with
  | Keeper_turn_disposition.Success -> Keeper_turn_terminal.success ()
  | ( Keeper_turn_disposition.Checkpoint
    | Keeper_turn_disposition.External_cancel
    | Keeper_turn_disposition.Input_required
    | Keeper_turn_disposition.Effect_review_required _
    | Keeper_turn_disposition.Provider_error _
    | Keeper_turn_disposition.Unknown _ ) as disposition ->
    Keeper_turn_terminal.of_disposition ~source:"runtime_stop_reason" disposition

exception Owner_meta_commit_failed of string

let persist_terminal_turn_meta ~config ~original_meta ~updated_meta =
  match
    Keeper_owner_registry.commit_turn_runtime
      ~base_path:config.Workspace.base_path
      ~keeper_name:original_meta.name
      ~before:original_meta
      ~after:updated_meta
  with
  | Ok (Some committed) -> committed
  | Ok None ->
    raise
      (Owner_meta_commit_failed
         "Keeper Owner removed metadata during terminal turn commit")
  | Error error ->
    let detail = Keeper_owner_registry.command_error_to_string error in
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string WriteMetaFailures)
      ~labels:[ "keeper", original_meta.name; "phase", "keeper_cycle" ]
      ();
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string WriteMetaCycleFailures)
      ~labels:
        [ "keeper", original_meta.name
        ; "site", Keeper_write_meta_cycle_failure_site.(to_label Keeper_cycle)
        ]
      ();
    raise (Owner_meta_commit_failed detail)
;;

let reset_turn_failures_for_stop_reason ~config ~updated_meta result =
  let reset_failure_state () =
    (* A reset that did not commit is logged where it failed. *)
    ignore
      (Keeper_turn_failure_streak.reset
         ~base_path:config.Workspace.base_path
         ~keeper_name:updated_meta.name
       : bool)
  in
  match result.Keeper_agent_run.stop_reason with
  | Runtime_agent.Yielded_to_durable_stimulus { turns_used; _ } ->
    Log.Keeper.info ~keeper_name:updated_meta.name
      "yielded autonomous run for a pending durable stimulus after %d turn(s), \
       checkpoint saved — will resume next cycle"
      turns_used;
    reset_failure_state ()
  (* The probe that closed the turn logged the rollover with its runtime
     (RFC turn-rolls-over-when-one-turn-overflows-the-window, R9). *)
  | Runtime_agent.Rolled_over _ -> reset_failure_state ()
  | Runtime_agent.InputRequired { turns_used; request } ->
    Log.Keeper.info ~keeper_name:updated_meta.name
      "typed input required after %d turn(s), checkpoint saved request_id=%s"
      turns_used
      request.Agent_core.Error.request_id;
    reset_failure_state ()
  | Runtime_agent.Completed _ -> reset_failure_state ()
;;

module For_testing = struct
  let acknowledge_pending_messages = acknowledge_pending_messages
  let persist_terminal_turn_meta = persist_terminal_turn_meta
  let reset_turn_failures_for_stop_reason = reset_turn_failures_for_stop_reason
end

let handle
      ?(pending_tool_count = 0)
      ~config
      ~meta
      ~turn_ctx_cell
      ~observation
      ~latency_ms
      ~(degraded_retry_applied : Keeper_error_classify.degraded_retry option)
      ~(degraded_retry_deferred : Keeper_error_classify.degraded_retry option)
      ~keeper_turn_id
      ~(spend : Keeper_turn_spend.attempt list)
      ~(settled_start : Keeper_unsettled_spend.settled_start option)
      execution_outcome
  =
  (* Named so post-turn work (checkpoint, metrics, memory, projections)
     reads as [turn:post] in the trace. *)
  Eio_guard.with_named_switch "turn:post" @@ fun () ->
  let result = Keeper_execution_outcome.result execution_outcome in
  let channel = Keeper_execution_outcome.metrics_channel execution_outcome in
  (* The turn is already committed. A projection of it that raises is
     reported and leaves the turn successful. *)
  let run_projection side_effect f =
    Cancel_safe.observe
      ~on_exn:(fun exn ->
        Keeper_turn_helpers.report_keeper_cycle_side_effect_issue
          ~config
          ~keeper_name:meta.name
          ~side_effect
          (Printexc.to_string exn))
      f
  in
  let run_usage_projection f = run_projection "usage_metrics" f in
  let lifecycle =
    apply_lifecycle
      ~config
      ~meta
      result
  in
  (* Every reading of every attempt is resolved in the order they ran. The
     one the result reports is the turn's resolution; an earlier thread or
     response of the winner, and every attempt that lost to it, is spend
     beside it. *)
  let observed_at = Time_compat.now () in
  let starting_cursor = lifecycle.KEC.updated_meta.runtime.usage_cursor in
  let turn_spend =
    Keeper_turn_spend.resolve_turn
      ~cursor:starting_cursor
      ~observed_at
      spend
  in
  let usage_cursor =
    Keeper_turn_spend.confirm_counter turn_spend
      ~settlement:result.official_client_settlement
      ~terminal_usage:(if result.usage_reported then Some result.usage else None)
  in
  let usage_resolution =
    match turn_spend.turn_reading with
    | Some turn_reading -> turn_reading.resolution
    | None ->
      (* The attempt the result came from counted nothing. *)
      fst
        (Keeper_usage_resolution.resolve
           ~cursor:None
           ~basis:Keeper_usage_resolution.Unavailable
           ~observation:None
           ~observed_at)
  in
  (* #32463: the cursor re-baselines on a regressed counter, so the
     regression shows as Counter_regressed for that reading only. The
     activity event keeps the turn's resolution; this line is the
     operator-visible record of each. *)
  List.iter
    (fun (resolved : Keeper_turn_spend.resolved) ->
       match resolved.resolution.status with
       | Keeper_usage_resolution.Counter_regressed ->
         Log.Keeper.warn ~keeper_name:meta.name
           "conversation usage counter went backwards (runtime=%s attempt=%d \
            observed input=%s); this reading adds no usage and the cursor \
            re-baselines on the observed value"
           resolved.runtime_id
           resolved.lane_attempt_index
           (match resolved.resolution.observation with
            | Some sample -> string_of_int sample.Keeper_usage_resolution.input_tokens
            | None -> "none")
       | Keeper_usage_resolution.(
           ( Exact
           | Usage_missing
           | Scope_unavailable
           | Invalid_observation
           | Exact_cost_unavailable
           | Baseline_missing )) -> ())
    (Option.to_list turn_spend.turn_reading @ turn_spend.other_readings);
  let turn_cost = turn_cost usage_resolution in
  let updated_meta =
    KUM.update_metrics_from_result
      lifecycle.KEC.updated_meta
      ~latency_ms
      ~observation
      ~usage_resolution
      ~usage_cursor
      ~is_autonomous_turn:(Keeper_execution_outcome.is_autonomous execution_outcome)
      result
  in
  let updated_meta =
    KUM.with_attempt_spend
      updated_meta
      ~resolved:turn_spend.other_readings
      ~usage_cursor
  in
  (* Cost coverage consumes only actual readings, once, after token updates.
     The synthetic winner usage resolution is not a provider reading. *)
  let updated_meta =
    let open Result.Syntax in
    let cost =
      let* delta = Keeper_turn_spend.cost_coverage
        ~resolved:(turn_spend.other_readings @ Option.to_list turn_spend.turn_reading) spend in
      Keeper_cost_coverage.add updated_meta.runtime.usage.total_cost_usd delta
    in
    match cost with
    | Ok total_cost_usd ->
      Keeper_meta_contract.map_usage (fun usage -> {usage with total_cost_usd}) updated_meta
    | Error error -> raise (Owner_meta_commit_failed (Keeper_cost_coverage.error_to_string error))
  in
  let updated_meta =
    if Keeper_execution_outcome.is_autonomous execution_outcome
    then
      acknowledge_pending_messages ~stop_reason:result.Keeper_agent_run.stop_reason updated_meta
        observation.pending_messages
    else updated_meta
  in
  (* The no-progress loop detector is retired, so the
     metrics-updated meta flows through unchanged (no loop-detection rebind). *)
  let terminal_outcome = terminal_outcome_of_result result in
  let cache_window =
    Keeper_prompt_cache_window.capture ~starting_cursor
      ~attempt_count:(List.length spend)
      ~resolved:turn_spend
      ~runtime:result.runtime_observation
  in
  append_metrics_snapshot
    ~config
    ~meta
    ~updated_meta
    ~observation
    ~keeper_turn_id
    ~channel
    ~result
    ~latency_ms
    ~usage_resolution
    ~cache_window
    ~turn_cost
    ~lifecycle;
  let turn_mode = KUM.turn_mode_of_result result in
  let turn_mode_label = KUM.turn_mode_to_string turn_mode in
  let usage_trust =
    KUM.classify_usage_trust
      ~usage_reported:result.Keeper_agent_run.usage_reported
      ~usage:result.usage
  in
  let wall_tokens_per_second =
    match usage_resolution.delta with
    | Some delta when delta.output_tokens >= 0 && latency_ms > 0 ->
      Some (float_of_int delta.output_tokens /. (float_of_int latency_ms /. 1000.0))
    | Some _ | None -> None
  in
  emit_activity_graph
    ~config
    ~updated_meta
    ~result
    ~latency_ms
    ~usage_resolution
    ~turn_cost
    ~usage_trust
    ~turn_mode_label
    ~lifecycle
    ~wall_tokens_per_second
    ~terminal_outcome;
  run_projection "decision_record" (fun () ->
    KUM.append_decision_record
      ~config
      ~meta
      ~keeper_turn_id
      ~turn_ctx_cell
      ~observation
      ~latency_ms
      ~turn_end:(turn_end_of_terminal_outcome terminal_outcome)
      ~lane:(Keeper_execution_outcome.lane execution_outcome)
      ~degraded_retry_applied
      ~degraded_retry_deferred
      ~turn_mode
      ~terminal_reason:(terminal_reason_of_result result)
      ~result:(Some result)
      ~usage_resolution:(Some usage_resolution)
      ());
  (match terminal_outcome with
   | Terminal_done | Terminal_checkpoint ->
     Keeper_turn_pulse.note_answer
       ~base_path:config.Workspace.base_path
       ~keeper_name:meta.name
       ~at:(Time_compat.now ())
       ~runtime_id:result.Keeper_agent_run.runtime_id
   | Terminal_input_required -> ());
  (* A direct turn counts in the pulse right after its decision row, so a
     later step that raises cannot leave a row the seed counts but the live
     pulse missed. A failed direct request writes no decision row (#49984),
     so only this success path counts one. An autonomous cycle counts where
     the heartbeat loop knows the inputs that started it. *)
  (match Keeper_execution_outcome.lane execution_outcome with
   | Keeper_execution_outcome.Direct ->
     Keeper_turn_pulse.record
       ~base_path:config.Workspace.base_path
       ~keeper_name:meta.name
       ~at:(Time_compat.now ())
       ~cause:Keeper_turn_pulse.Chat
       Keeper_turn_pulse.Turn_ok
   | Keeper_execution_outcome.Autonomous _ -> ());
  run_usage_projection (fun () ->
    emit_usage_metrics_and_log
      ~updated_meta
      ~result
      ~usage_resolution
      ~latency_ms
      ~usage_trust
      ~turn_mode_label
      ~terminal_outcome);
  Keeper_hooks_agent_core.broadcast_resolved_turn_complete
    ~keeper_name:updated_meta.name
    ~turn:keeper_turn_id
    ~tool_calls_made:(Keeper_agent_result.tool_call_count result)
    ~total_turns:updated_meta.runtime.usage.total_turns
    ~usage_resolution
    ~wire_prompt_tokens:
      (Option.map
         (fun (tokens : Keeper_agent_result.wire_prompt_tokens) ->
           tokens.cache_n, tokens.prompt_n)
         result.wire_prompt_tokens);
  (* Every terminal outcome has consumed a keeper turn id. *)
  let updated_meta =
    persist_terminal_turn_meta
      ~config
      ~original_meta:meta
      ~updated_meta
  in
  Keeper_unified_metrics_support.record_keeper_total_cost_usd
    ~keeper_name:updated_meta.name
    ~total_cost_usd:updated_meta.runtime.usage.total_cost_usd.known_cost_usd;
  (* The spend rows follow the commit that moved the cursor. Written before
     it, a failed commit left rows whose spend the next turn resolved again
     from the old cursor.

     The turn's start goes back only when every reading the turn holds has a
     resolved row in the file. Otherwise the next execution reads the ledger.
     That read settles raw rows only above the Keeper's newest resolved row,
     so a reading whose row failed beside one that landed stays unsettled
     (#47973). *)
  let row_written write =
    let written = ref false in
    run_usage_projection (fun () ->
      match write () with
      | Ok () -> written := true
      | Error (_ : Keeper_hooks_agent_core.append_failure) -> ());
    !written
  in
  let turn_reading_recorded =
    match result.final_agent_core_turn_ordinal, turn_spend.turn_reading with
    | Some agent_core_turn_ordinal, reading ->
      let task_id = match reading with
        | Some resolved -> Keeper_turn_spend.task_id resolved.reading
        | None -> Option.map Keeper_id.Task_id.to_string meta.current_task_id in
      row_written (fun () ->
        emit_resolved_cost_event
          ~config
          ~meta
          ~task_id
          ~keeper_turn_id
          ~agent_core_turn_ordinal
          ~result
          ~usage_resolution
          ~usage_trust)
    (* No provider turn ended the run, so no turn row is written. A turn that
       read nothing leaves nothing to settle. A reading with no row is held
       only by its raw row, which the next execution's read settles. *)
    | None, None -> true
    | None, Some (_ : Keeper_turn_spend.resolved) -> false
  in
  let other_readings_recorded =
    row_written (fun () ->
      Keeper_turn_spend_ledger.write
        ~masc_root:(Common.masc_dir_from_base_path ~base_path:config.Workspace.base_path)
        ~agent_name:meta.name
        ~trace_id:(Keeper_id.Trace_id.to_string meta.runtime.trace_id)
        ~keeper_turn_id
        turn_spend.other_readings)
  in
  (match settled_start with
   | Some start when turn_reading_recorded && other_readings_recorded ->
     Keeper_unsettled_spend.record_committed start
   | Some _ | None -> ());
  (* Single source of truth for success-path terminal FSM transitions.
     Completion-contract observations never rewrite a successful runtime turn
     into a failed Keeper lifecycle transition. *)
  run_projection "terminal_fsm_projection" (fun () ->
    Keeper_turn_fsm.emit_success ~keeper_name:meta.name ~turn_id:keeper_turn_id
      ~pending:pending_tool_count);
  (* Turn success is product state, not a best-effort FSM projection. Keep the
     failure counter and health reset outside [run_projection] so an exception
     from either transition emitter cannot leave a completed turn marked as
     failed on the next heartbeat. *)
  reset_turn_failures_for_stop_reason ~config ~updated_meta result;
  Completed updated_meta
;;
