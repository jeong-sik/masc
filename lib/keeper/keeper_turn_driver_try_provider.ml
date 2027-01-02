let accept_rejected_error ~runtime_id ~(response : Agent_core.Types.api_response) =
  let rejection =
    Keeper_tooling.Response.accept_rejection_of_response ~runtime_id response
  in
  let reason_kind =
    match rejection.kind with
    | Keeper_tooling.Response.No_usable_progress ->
      Some Keeper_internal_error.Accept_no_usable_progress
    | Keeper_tooling.Response.Predicate_rejected ->
      Some Keeper_internal_error.Accept_predicate_rejected
  in
  Keeper_internal_error.core_error_of_masc_internal_error
    (Keeper_internal_error.Accept_rejected
       {
         scope = runtime_id;
         model =
           Some
             (Boundary_redaction.to_string
                Boundary_redaction.runtime_model_label);
         reason_kind;
         response_shape =
           Option.map
             Keeper_internal_error.accept_response_shape_of_agent_core
             rejection.response_shape;
         (* RFC-0271 §4.5: preserve the provider's typed stop_reason so the
            classifier can tell a [MaxTokens] truncation from a clean [EndTurn]
            no-progress terminal. *)
         stop_reason = Some response.stop_reason;
         reason = rejection.reason;
       })

let apply_accept
      ~runtime_id
      ~accept
      (run_result : Runtime_agent.run_result)
  =
  match run_result.stop_reason with
  | Runtime_agent.InputRequired _
  | Runtime_agent.Yielded_to_durable_stimulus _
  | Runtime_agent.Rolled_over _ ->
    (* These are typed host-control terminals, not model deliverables. Running
       the normal response accept predicate over their question/blank carrier
       would turn them into [Accept_rejected] and incorrectly rotate providers,
       discarding typed control evidence. *)
    Ok run_result
  | Runtime_agent.Completed _ ->
    if accept run_result.response
    then Ok run_result
    else
      Error
        (accept_rejected_error
           ~runtime_id
           ~response:run_result.response)

let is_end_turn_empty_completion (error : Agent_core.Error.t) =
  match error with
  | Agent_core.Error.Provider provider_error ->
    Llm_provider.Error.is_end_turn_empty_completion provider_error
  | Agent_core.Error.Api _
  | Agent_core.Error.Agent _
  | Agent_core.Error.Mcp _
  | Agent_core.Error.Config _
  | Agent_core.Error.Serialization _
  | Agent_core.Error.Io _
  | Agent_core.Error.Orchestration _ | Agent_core.Error.Media _
  | Agent_core.Error.Internal _
  | Agent_core.Error.Internal_carried _ -> false

let complete_saved_tool_terminal ~tool_results_saved_in_attempt
    ~observed_provider_turn_ordinal ~checkpoint result =
  match result, tool_results_saved_in_attempt, checkpoint, observed_provider_turn_ordinal with
  | Error error, true, Some (checkpoint : Agent_core.Checkpoint.t), Some provider_turn_ordinal
    when is_end_turn_empty_completion error ->
    (* The shared SDK still rejects empty completions. Only this Keeper owns
       proof that its tool results were saved in this attempt. The failure
       carries no provider response id or usage; do not invent either. *)
    Ok
      { Runtime_agent.response =
          { Agent_core.Types.id = ""
          ; model = checkpoint.model
          ; content = []
          ; unreadable_tool_uses = []
          ; stop_reason = Agent_core.Types.EndTurn
          ; usage = None
          ; telemetry = None
          }
      ; checkpoint = Some checkpoint
      ; cooperative_boundary = None
      ; session_id = checkpoint.session_id
      ; session_resumed = None
      ; turns = checkpoint.turn_count
      ; trace_ref = None
      ; run_validation = None
      ; runtime_observation = None
      ; stop_reason = Runtime_agent.Completed { provider_turn_ordinal }
      }
  | Ok _, _, _, _ | Error _, _, _, _ -> result
;;

(* {1 One attempt} *)

let announce_lane (ctx : Keeper_attempt_context.try_provider_ctx) =
  let resolved_lane =
    match ctx.tools with
    | [] -> "none"
    | _ :: _ -> "inline"
  in
  Keeper_attempt_context.emit_runtime_manifest ctx
    ~status:"resolved"
    ~decision:(`Assoc [ "resolved_lane", `String resolved_lane ])
    Keeper_runtime_manifest.Provider_lane_resolved
;;

(* The results of earlier calls that wait for this run. Nothing waits for a
   sessionless input: it carries only what its caller gave. *)
let waiting_results
      (ctx : Keeper_attempt_context.try_provider_ctx)
      ~(state : Keeper_attempt_state.attempt_state)
  =
  match ctx.request_input with
  | Keeper_turn_continuity.Sessionless _ -> Ok None
  | Keeper_turn_continuity.Keeper_history _ ->
    Keeper_client_tool_outbox.run_carrier_load state.retained_results
    |> Result.map Option.some
    |> Result.map_error (fun detail -> Agent_core.Error.Internal detail)
;;

(* [Wall_clock] sends the walk to the next declared candidate
   ([Runtime_attempt_fsm.should_try_next],
   [Keeper_provider_runtime_boundary.is_provider_timeout_error]). *)
let no_progress (ctx : Keeper_attempt_context.try_provider_ctx) =
  Agent_core.Error.Api
    (Llm_provider.Retry.Timeout
       { message =
           Printf.sprintf
             "provider call made no progress for %.0fs (runtime_id=%s)"
             ctx.provider_call_deadline_sec
             ctx.runtime.id
       ; phase = Some Llm_provider.Http_error.Wall_clock
       })
;;

(* [Runtime_agent.build] reads the same [Eio_context] and refuses a stream-idle
   budget it has no clock for, so this refuses nothing that could have run. The
   server installs its clock before any turn: a turn that gets here is a wiring
   fault. *)
let no_clock (ctx : Keeper_attempt_context.try_provider_ctx) =
  Agent_core.Error.Config
    (Agent_core.Error.InvalidConfig
       { field = "provider_call_deadline_sec"
       ; detail =
           Printf.sprintf
             "provider call attempt refused: this process has no clock to bound the %.0fs \
              no-progress threshold with; nothing was sent (runtime_id=%s)"
             ctx.provider_call_deadline_sec
             ctx.runtime.id
       })
;;

(* The turn may close at a tool boundary once a request passed the input limit.
   The limit is that of the binding answering now, which a failover inside the
   attempt can change. *)
let yield_probe
      (ctx : Keeper_attempt_context.try_provider_ctx)
      ~(state : Keeper_attempt_state.attempt_state)
      (config : Runtime_agent.config)
  =
  let fallback =
    lazy (Keeper_turn_input_limit.input_limit_of_provider_config config.provider_cfg)
  in
  Keeper_turn_input_limit.closing_at_input_limit
    ~keeper_name:ctx.turn.keeper_name
    ~runtime_id:ctx.runtime.id
    ~active_runtime_id:ctx.request_runtime_id
    ~request_input:ctx.request_input
    ~past_input_limit:ctx.turn.past_input_limit
    ~continues:ctx.continues
    ~input_limit:(fun () -> Keeper_attempt_context.active_input_limit_of_ctx ~fallback ctx)
    ~watch:state.rollover
    ctx.turn.cooperative_yield_probe
;;

(* Runs beside the stall watchdog. A queued person's message does not cancel a
   call the provider admitted: the turn may yield after a settled tool result,
   and an explicit shutdown still goes through.

   The lease is watched here because tools and recovery judgment run after the
   provider gives it back. A direct chat can lack the turn's own tool count, and
   that must not turn a running tool into a provider that went quiet. *)
let run_watched
      ?continuation_checkpoint
      (ctx : Keeper_attempt_context.try_provider_ctx)
      ~state
      ~witness
      ~agent_cell
      ~permit_wait
      config
  =
  let capture =
    Runtime_agent.execution_capture
      ~keeper_name:ctx.turn.keeper_name
      ?turn_id:(Keeper_dispatch_manifest.keeper_turn_id ctx.turn.manifest)
      config
  in
  let failed error = Error (Runtime_agent.run_failure_of_capture capture error), None in
  match Eio_context.get_clock_opt () with
  | None -> failed (no_clock ctx)
  | Some clock ->
    let lease_phase, on_yield, on_resume =
      Keeper_provider_stall.observe_provider_lease
        ~now:Time_compat.now
        ~on_yield:ctx.turn.on_yield
        ~on_resume:ctx.turn.on_resume
    in
    let host =
      { Keeper_attempt_run.agent_cell
      ; capture
      ; on_yield
      ; on_resume
      ; cooperative_yield_probe = yield_probe ctx ~state config
      }
    in
    let outcome =
      Keeper_provider_stall.run_unless_stalled
        ~clock
        ~threshold_sec:ctx.provider_call_deadline_sec
        ~probe:ctx.provider_progress_probe
        ~lease_phase
        ~permit_wait
        (fun () ->
           Keeper_attempt_run.run ?continuation_checkpoint ctx ~state ~witness ~host config)
    in
    (* The transport opens its entry before invoking either backend. A
       deadline may interrupt a call or replace its result, never its entry. *)
    if Runtime_agent.invoked_transport capture then
      Keeper_attempt_dispatch.Native.note_transport ctx.native_dispatch;
    (match outcome with
     | Finished { result; at; evidence } ->
       ctx.provider_returned_at := Some at;
       result, evidence
     | Stalled { at } ->
       ctx.provider_returned_at := Some at;
       failed (no_progress ctx))
;;

(* Whether the Keeper takes what the run returned. *)
let judge
      (ctx : Keeper_attempt_context.try_provider_ctx)
      ~witness
      ~checkpoint
      (result : (Runtime_agent.run_result, Agent_core.Error.t) result)
  =
  match result with
  | Error _ as failed ->
    complete_saved_tool_terminal
      ~tool_results_saved_in_attempt:(Keeper_attempt_witness.tool_results_saved witness)
      ~observed_provider_turn_ordinal:(Keeper_attempt_witness.answered_turn witness)
      ~checkpoint
      failed
  | Ok run_result ->
    let judged =
      apply_accept ~runtime_id:ctx.runtime.id ~accept:ctx.turn.accept run_result
    in
    (match judged with
     | Ok _ -> ()
     | Error _ ->
       (* Keeps the reasoning of a rejected answer that was only thinking; it
          writes nothing for any other answer. *)
       Keeper_wire_capture.capture_rejected_reasoning
         ~base_path:ctx.turn.base_path
         ~keeper_name:ctx.turn.keeper_name
         ?turn_id:(Keeper_dispatch_manifest.keeper_turn_id ctx.turn.manifest)
         ?trace_id:(Keeper_turn_continuity.input_trace_id ctx.request_input)
         ~runtime_id:ctx.runtime.id
         run_result.response);
    judged
;;

(* The record of the requests the run made. A failure before the first request
   has none (#52969). *)
let captured_requests : (Runtime_agent.run_result, Runtime_agent.run_failure) result -> _ =
  function
  | Ok { runtime_observation; _ } -> runtime_observation
  | Error (Runtime_agent.Failed_after_dispatch { runtime_observation; error = _ }) ->
    Some runtime_observation
  | Error (Runtime_agent.Failed_before_dispatch _) -> None
;;

(* The run's record with the Keeper's decision on it. A failure that left no
   record is written down as one only when somebody listens. *)
let observe_outcome (ctx : Keeper_attempt_context.try_provider_ctx) ~captured result =
  let keeper_name = ctx.turn.keeper_name in
  let turn_id = Keeper_dispatch_manifest.keeper_turn_id ctx.turn.manifest in
  let observation =
    match captured, result, ctx.turn.on_runtime_observation with
    | Some requests, Ok _, _ ->
      Some
        (Runtime_observation.record_host_acceptance ~keeper_name ?turn_id requests Accepted)
    | Some requests, Error error, _ ->
      Some
        (Runtime_observation.record_host_acceptance
           ~keeper_name
           ?turn_id
           requests
           (Rejected (Agent_core.Error.to_string error)))
    | None, Error error, Some _ ->
      Some
        (Runtime_observation.observe_uncaptured_failure
           ~handoff:Handoff_unobserved
           ~runtime_id:ctx.runtime.id
           ~keeper_name
           ?turn_id
           ~error:(Agent_core.Error.to_string error)
           ())
    | None, Error _, None | None, Ok _, (Some _ | None) -> None
  in
  Option.iter (fun emit -> Option.iter emit observation) ctx.turn.on_runtime_observation;
  observation
;;

let acknowledge manifest results (run_result : Runtime_agent.run_result) =
  Keeper_client_tool_outbox.settle_after_turn
    ?turn_id:(Keeper_dispatch_manifest.keeper_turn_id manifest)
    results ~stop_reason:run_result.stop_reason
  |> Result.map (fun () -> run_result)
  |> Result.map_error (fun detail -> Agent_core.Error.Internal detail)
;;

let report_reply_request
      (ctx : Keeper_attempt_context.try_provider_ctx)
      (reply : Keeper_attempt_request_evidence.reply_request option)
  =
  match reply, ctx.on_reply_request with
  | Some { node_id; provider_turn; wire }, Some observe ->
    observe ~node_id ~provider_turn ~wire
  | Some _, None | None, (Some _ | None) -> ()
;;

let run_try_provider_attempt
      ?continuation_checkpoint
      ~state
      (ctx : Keeper_attempt_context.try_provider_ctx)
      candidate
  =
  let open Result.Syntax in
  (* Each retry has a result of its own: the time an earlier call returned does
     not date a failure that happens before this one leaves. *)
  ctx.provider_returned_at := None;
  let witness = Keeper_attempt_witness.create ctx.turn.checkpoint_progress in
  (* The trace shows the whole attempt, tools included, under this name. *)
  Eio_guard.with_named_switch "turn:provider"
  @@ fun () ->
  announce_lane ctx;
  let permit_wait = Atomic.make Llm_provider.Provider_admission.Before_any_wait in
  let config = Keeper_attempt_config.build ctx ~state ~witness ~permit_wait candidate in
  (* The turn's tools hold the caller's cell, and the run fills it before any of
     them can start. It is not emptied between attempts. *)
  let agent_cell = Option.value ctx.turn.agent_ref ~default:(ref None) in
  let agent_before_attempt = !agent_cell in
  match waiting_results ctx ~state with
  | Error error -> Error error, None
  | Ok waiting ->
    let carrier = Option.map snd waiting in
    let config =
      { config with
        model_input_projection =
          Some
            (Keeper_attempt_projection.model_input ctx ~state ~witness ~agent_cell ~carrier
               config)
      }
    in
    let returned, evidence =
      run_watched ?continuation_checkpoint ctx ~state ~witness ~agent_cell ~permit_wait config
    in
    let checkpoint_after =
      Keeper_turn_driver_helpers.checkpoint_after_attempt
        ?agent_before_attempt
        ?session_id:(Keeper_turn_continuity.input_trace_id ctx.request_input)
        ?working_context:ctx.turn.checkpoint_sidecar
        ?agent_ref:ctx.turn.agent_ref
        !agent_cell
    in
    let judged =
      Result.map_error Runtime_agent.run_failure_error returned
      |> judge ctx ~witness ~checkpoint:checkpoint_after
    in
    let runtime_observation =
      observe_outcome ctx ~captured:(captured_requests returned) judged
    in
    let result =
      let* run_result = judged in
      let run_result = { run_result with runtime_observation } in
      (* Asked of what the run returned: [judge] can complete a turn whose last
         answer was empty, and that answer read nothing. *)
      match waiting with
      | Some (results, _)
        when Keeper_attempt_witness.answered_with_retained_results witness returned ->
        acknowledge ctx.turn.manifest results run_result
      | Some _ | None -> Ok run_result
    in
    if Result.is_ok result
    then
      report_reply_request
        ctx
        (Keeper_attempt_witness.reply_request witness ~evidence returned);
    result, checkpoint_after
;;

(* What the binding's own store knows of the attempt. The answer can take a
   read of the whole history. *)
let binding_reading (ctx : Keeper_attempt_context.try_provider_ctx) =
  match ctx.turn.native_binding with
  | None -> Keeper_provider_attempt_effect.No_effect_observed
  | Some binding -> Keeper_direct_native_continuation.binding_effect_observation ~binding
;;

(* The binding is asked last, and only when what the attempt reported permits
   the resend. *)
let may_resend (ctx : Keeper_attempt_context.try_provider_ctx) what =
  let permits reading =
    Runtime_walk_laws.may_resend what
      { Runtime_walk_laws.callers_own_input =
          (match ctx.request_input with
           | Keeper_turn_continuity.Sessionless _ -> true
           | Keeper_turn_continuity.Keeper_history _ -> false)
        (* No client keeps this conversation: every request carries it. *)
      ; goes_on = false
      ; step_saved =
          not (Keeper_checkpoint_progress.same_run_retry_allowed ctx.turn.checkpoint_progress)
      ; reading
      }
  in
  permits (ctx.effect_reading ()) && permits (binding_reading ctx)
;;

let run_try_provider_with_history_recovery
      ~(state : Keeper_attempt_state.attempt_state)
      ?(on_memory_capacity_refusal = Keeper_size_refusal_ladder.memory_unchanged)
      ?continuation_checkpoint
      (ctx : Keeper_attempt_context.try_provider_ctx)
      candidate
  =
  (* The carrier step answers a size refusal before memory and history do. *)
  let on_memory_capacity_refusal =
    Keeper_client_tool_outbox.run_carrier_reprojection state.retained_results
      ~then_:on_memory_capacity_refusal in
  match ctx.request_input with
  | Keeper_turn_continuity.Sessionless _ ->
    run_try_provider_attempt ?continuation_checkpoint ~state ctx candidate
  | Keeper_turn_continuity.Keeper_history { continuity; _ } ->
  let checkpoint_after = ref None in
  let attempt_once () =
    let attempt_result, attempt_checkpoint_after =
      run_try_provider_attempt ?continuation_checkpoint ~state ctx candidate
    in
    Keeper_size_refusal_ladder.settle_in_run_answer ctx ~state attempt_result;
    checkpoint_after := attempt_checkpoint_after;
    attempt_result
  in
  let projection_failed = ref false in
  let same_run_retry_authorized () =
    not !projection_failed && may_resend ctx Runtime_walk_laws.Smaller_request in
  let attempt () = Keeper_size_refusal_ladder.memory_capacity_retry_sequence
    ~same_run_retry_authorized ~on_memory_capacity_refusal
    ~on_projection_failure:(fun () -> projection_failed := true)
    ~attempt:attempt_once () in
  let rungs = Keeper_size_refusal_ladder.history_rungs ctx ~state ~continuity in
  let settle_anchor =
    Keeper_refusal_compaction.settle_refusal_anchor ~history_front:ctx.turn.history_front ~keeper_name:ctx.turn.keeper_name
      ~committed:state.compaction_anchor ~pending:state.pending_anchor
  in
  (* The lane's own answer to a size refusal, which depends on where the
     range started; what is left after it is the current turn's demotion. *)
  let range_answer () =
    Keeper_size_refusal_ladder.turn_boundary_resend_sequence
      ~same_run_retry_authorized
      ~refused_range:rungs.refused_range
      ~turn_start_front:rungs.turn_start_front
      ~held_front:(fun () -> Keeper_turn_front.moved ctx.turn.front)
      ~restore_front:(Keeper_turn_front.restore ctx.turn.front)
      ~settle_anchor
      ~hold_front:(Keeper_turn_front.move_to ctx.turn.front)
      ~on_turn_start:rungs.on_turn_start
      ~attempt
      ()
  in
  let demotion_ladder () =
    Keeper_size_refusal_ladder.current_turn_demotion_sequence
      ~same_run_retry_authorized
      ~demotable:rungs.demotable
      ~demote:rungs.demote
      ~first:range_answer
      ~resend:attempt
      ()
  in
  let result =
    Keeper_size_refusal_ladder.this_turn_start_resend_sequence
      ~same_run_retry_authorized
      ~refused_first_atom:rungs.refused_first_atom
      ~this_turn_front:rungs.this_turn_front
      ~held_front:(fun () -> Keeper_turn_front.moved ctx.turn.front)
      ~restore_front:(Keeper_turn_front.restore ctx.turn.front)
      ~settle_anchor
      ~hold_front:(Keeper_turn_front.move_to ctx.turn.front)
      ~on_this_turn_start:rungs.on_this_turn_start
      ~first:demotion_ladder
      ~attempt
      ()
  in
  result, !checkpoint_after
;;

let connection_recovery_sequence ~same_run_retry_authorized ~on_reconnect
    ~reconnect ~attempt () =
  match attempt () with
  | (Ok _, _) as completed -> completed
  | (Error error, _) as failed ->
    let kind =
      match Keeper_turn_driver_try_runtime.core_error_to_http_error error with
      | Some (Llm_provider.Http_error.NetworkError { kind; _ })
        when Llm_provider.Http_error.network_error_kind_loses_connection kind ->
        Some kind
      | Some (Llm_provider.Http_error.NetworkError _)
      (* Nothing was lost with a connection that never opened: the walk moves
         to the next candidate instead. *)
      | Some (Connect_failed _)
      | Some (HttpError _ | TimeoutError _ | AcceptRejected _ | ProviderTerminal _
             | ProviderFailure _)
      | None -> None
    in
    (match kind with
     | Some kind when same_run_retry_authorized () ->
       on_reconnect kind;
       reconnect ()
     | Some _ | None -> failed)
;;

(* The candidate's request, sent once more on new connections when the first
   connection was lost before the answer began. Only an Agent Core lane: an
   official client has its own recovery. *)
let run_reconnecting
      ?on_reconnect_admission
      ?on_memory_capacity_refusal
      ?continuation_checkpoint
      ~state
      (ctx : Keeper_attempt_context.try_provider_ctx)
      candidate
  =
  let answer_started = ref false in
  let watch_for_the_answer observe event =
    if Agent_core.Types.sse_event_starts_answer event then answer_started := true;
    observe event
  in
  let attempt () =
    run_try_provider_with_history_recovery
      ~state
      ?on_memory_capacity_refusal
      ?continuation_checkpoint
      { ctx with on_event = Option.map watch_for_the_answer ctx.on_event }
      candidate
  in
  let reconnect () =
    let admitted =
      match on_reconnect_admission with
      | None -> Ok ()
      | Some recheck -> recheck ()
    in
    match admitted with
    | Ok () -> Llm_provider.Http_connection.with_new_connections attempt
    | Error error -> Error error, None
  in
  let on_reconnect kind =
    Keeper_attempt_context.emit_runtime_manifest ctx
      ~status:"provider_connection_reconnect"
      ~decision:
        (`Assoc
          [ ( "network_error_kind"
            , `String (Llm_provider.Http_error.network_error_kind_to_string kind) )
          ; "connection_reuse", `String "disabled"
          ])
      Keeper_runtime_manifest.Provider_lane_resolved
  in
  match ctx.runtime.execution with
  | Runtime_execution.Agent_core _ ->
    connection_recovery_sequence
      ~same_run_retry_authorized:(fun () ->
        (not !answer_started) && may_resend ctx Runtime_walk_laws.Same_request)
      ~on_reconnect
      ~reconnect
      ~attempt
      ()
  | Runtime_execution.Codex_app_server _
  | Runtime_execution.Claude_code _
  | Runtime_execution.Acp _ -> attempt ()
;;

(* A direct operation's store has to agree that its history ends before the
   incomplete answer. *)
let authorize_cut (ctx : Keeper_attempt_context.try_provider_ctx) checkpoint =
  match ctx.turn.native_binding with
  | None -> Ok None
  | Some binding ->
    Keeper_direct_native_continuation.authorize_incomplete_response_cut
      ~binding
      ~front:ctx.turn.history_front
      ~checkpoint
      ()
    |> Result.map Option.some
;;

let continue_without_thinking
      (ctx : Keeper_attempt_context.try_provider_ctx)
      ~state
      ~native_retired_history_cut
      candidate
      checkpoint
  =
  Keeper_attempt_context.emit_runtime_manifest ctx
    ~status:"max_tokens_continuation"
    ~decision:
      (`Assoc
        [ "continuation", `String "post_tool_checkpoint"; "thinking", `String "disabled" ])
    Keeper_runtime_manifest.Provider_lane_resolved;
  run_try_provider_attempt
    ~state
    ~continuation_checkpoint:checkpoint
    { ctx with
      enable_thinking = Some false
    ; preserve_thinking = Some false
    ; native_retired_history_cut
    }
    (Keeper_truncation_recovery.candidate_without_reasoning_effort candidate)
;;

let save_without_rejected_response
      (ctx : Keeper_attempt_context.try_provider_ctx)
      ~thinking_can_be_disabled
      cut
  =
  let checkpoint_write, refusal =
    match
      Keeper_truncation_recovery.persist_dropped_response
        ~checkpoint_sink:ctx.checkpoint_sink
        ~now:(Unix.gettimeofday ())
        cut
    with
    | Ok () -> "installed", []
    | Error reason ->
      Log.Keeper.warn
        ~keeper_name:ctx.turn.keeper_name
        "rejected response could not be dropped from the checkpoint and returns as input \
         next turn: %s"
        reason;
      "refused", [ "refusal", `String reason ]
  in
  let thinking =
    if thinking_can_be_disabled then "already_disabled" else "cannot_be_disabled"
  in
  Keeper_attempt_context.emit_runtime_manifest ctx
    ~status:"max_tokens_rejected_response_dropped"
    ~decision:
      (`Assoc
        ([ "continuation", `String "none"
         ; "thinking", `String thinking
         ; "checkpoint_write", `String checkpoint_write
         ]
         @ refusal))
    Keeper_runtime_manifest.Provider_lane_resolved
;;

(* An answer is continued by the model that gave it, at that model's own
   temperature, also when the attempt went on with another model. *)
let after_the_answer (ctx : Keeper_attempt_context.try_provider_ctx) candidate =
  match Keeper_attempt_context.went_on_with ctx with
  | None -> ctx, candidate
  | Some (answering : Llm_provider.Provider_config.t) ->
    { ctx with temperature = answering.temperature }, answering
;;

let run_try_provider_with_truncation_recovery
      ?on_reconnect_admission
      ?on_memory_capacity_refusal
      ?continuation_checkpoint
      (ctx : Keeper_attempt_context.try_provider_ctx)
      candidate
  =
  (* One state for the run, the continuation below included ([attempt_state]). *)
  let state = Keeper_attempt_state.new_attempt_state ctx in
  let ((result, checkpoint) as first) =
    run_reconnecting
      ?on_reconnect_admission
      ?on_memory_capacity_refusal
      ?continuation_checkpoint
      ~state
      ctx
      candidate
  in
  let ctx, candidate = after_the_answer ctx candidate in
  let thinking_can_be_disabled =
    Keeper_truncation_recovery.retry_without_thinking_admitted candidate
  in
  let recovery =
    Keeper_truncation_recovery.truncation_recovery
      ~enable_thinking:ctx.enable_thinking
      ~thinking_can_be_disabled
      ~result
      ~checkpoint
  in
  (* Asked last: the answer can take a read of the whole history. *)
  let may_change_history () =
    Keeper_provider_attempt_effect.allows_same_turn_retry (binding_reading ctx)
  in
  match recovery with
  | Retry_without_thinking checkpoint when may_change_history () ->
    (match authorize_cut ctx checkpoint with
     | Ok native_retired_history_cut ->
       continue_without_thinking ctx ~state ~native_retired_history_cut candidate checkpoint
     | Error detail ->
       Log.Keeper.warn
         ~keeper_name:ctx.turn.keeper_name
         "the answer cut at max_tokens is not asked again without thinking: %s"
         detail;
       first)
  | Drop_rejected_response cut when may_change_history () ->
    save_without_rejected_response ctx ~thinking_can_be_disabled cut;
    result, Some cut
  | Recovery_not_applicable | Retry_without_thinking _ | Drop_rejected_response _ -> first
;;

module For_testing = struct
  let observe_provider_lease = Keeper_provider_stall.observe_provider_lease
  let apply_accept = apply_accept
  let checkpoint_before_incomplete_response = Keeper_truncation_recovery.checkpoint_before_incomplete_response
  let max_tokens_truncation_error = Keeper_truncation_recovery.max_tokens_truncation_error

  type nonrec truncation_recovery = Keeper_truncation_recovery.truncation_recovery =
    | Recovery_not_applicable
    | Retry_without_thinking of Agent_core.Checkpoint.t
    | Drop_rejected_response of Agent_core.Checkpoint.t

  let truncation_recovery = Keeper_truncation_recovery.truncation_recovery
  let persist_dropped_response = Keeper_truncation_recovery.persist_dropped_response
  let candidate_without_reasoning_effort = Keeper_truncation_recovery.candidate_without_reasoning_effort
  let retry_without_thinking_admitted = Keeper_truncation_recovery.retry_without_thinking_admitted
  let memoize_message_measurement = Keeper_message_measurement.memoize_message_measurement
  let memoize_wire_message = Keeper_message_measurement.memoize_wire_message
  let message_measurement_hash = Keeper_message_wire_value.hash
  let aged_result_min_bytes = Keeper_carried_range.aged_result_min_bytes
  type nonrec in_turn_overflow_demotion = Keeper_carried_range.in_turn_overflow_demotion =
    | No_in_turn_demotion
    | Demote_closed_current_turn_tools of { refused_atom_count : int }
    | Demote_and_preview_closed_current_turn_tools of { refused_atom_count : int }

  let compaction_bytes_of_tokens = Keeper_refusal_compaction.compaction_bytes_of_tokens
  let prepare_refusal_anchor = Keeper_refusal_compaction.prepare_refusal_anchor ~history_front:Keeper_turn_history.starts_whole
  let settle_refusal_anchor = Keeper_refusal_compaction.settle_refusal_anchor
  let droppable_current_turn_tool_atoms = Keeper_carried_range.droppable_current_turn_tool_atoms
  (* The suites compose whole histories, which start at message 0. *)
  let compose_carried_model_input = Keeper_carried_range.compose_carried_model_input ~first_message:0
  let request_view = Keeper_request_view.request_view ~first_message:0
  let current_turn_demotion = Keeper_carried_range.current_turn_demotion
  let offload_model_input_cpu = Keeper_message_measurement.offload_model_input_cpu
end
