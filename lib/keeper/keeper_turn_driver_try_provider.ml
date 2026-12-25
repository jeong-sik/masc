module Message_indices = Set.Make (Int)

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

(* #52969: what the attempt can say about its own execution. A failure the
   runtime classified as undispatched is the only one without a capture. *)
type attempt_execution =
  | Execution_captured of Runtime_observation.runtime_observation
  | Execution_not_reported
  | Execution_not_dispatched

let run_try_provider_attempt ?continuation_checkpoint ~(state : Keeper_attempt_state.attempt_state) (ctx : Keeper_attempt_context.try_provider_ctx) candidate =
  (* A history retry, reconnect or continuation has its own result.
     A previous call's timestamp cannot date an early local failure. *)
  ctx.Keeper_attempt_context.provider_returned_at := None;
  (* The dispatch-wide progress also protects retries. Acceptance needs a
     narrower fact: this attempt wrote a tool-result checkpoint. Earlier
     attempts and context-only saves do not authorize a quiet terminal. *)
  let tool_result_saves_before = Keeper_checkpoint_progress.tool_result_saves ctx.Keeper_attempt_context.turn.checkpoint_progress in
  (* This cell belongs to this SDK invocation only. It is a witness for the
     saved-tool empty-terminal normalization, never normal success authority.
     A replay that emitted no new AfterTurn leaves it empty and stays failed. *)
  let observed_provider_turn_ordinal = ref None in
  let saved_provider_turn_ordinal = ref None in
  let retained_results_projected = ref false in
  let prepared_input = ref None in
  let request_invocation_evidence = ref None in
  let preparing_provider_turn = ref None in
  let serialized_request = ref None in
  let observe_requests =
    Option.is_some ctx.Keeper_attempt_context.on_request_evidence || Option.is_some ctx.Keeper_attempt_context.on_reply_request in
  let capture_provider_ordinal (config : Runtime_agent.config) =
    let capture = { Agent_core.Hooks.empty with after_turn = Some (function
      | Agent_core.Hooks.AfterTurn { turn; _ } ->
        observed_provider_turn_ordinal := Some turn;
        (* The provider accepted a request: one a refusal step sent instead
           keeps the front it moved. Settle the summary against its base
           (RFC a-refused-request-commits-no-summary-until-its-resend-is-accepted,
           R3 and R5). *)
        state.Keeper_attempt_state.in_run_answer := None;
        Keeper_refusal_compaction.settle_refusal_anchor ~history_front:ctx.Keeper_attempt_context.turn.history_front ~keeper_name:ctx.Keeper_attempt_context.turn.keeper_name
          ~committed:state.Keeper_attempt_state.compaction_anchor ~pending:state.Keeper_attempt_state.pending_anchor Keeper_refusal_compaction.Front_stays;
        Agent_core.Hooks.Continue
      (* A restored turn is a replay: it emits no new AfterTurn witness. *)
      | Agent_core.Hooks.AfterRestoredTurn _
      | Agent_core.Hooks.BeforeTurn _ | Agent_core.Hooks.BeforeTurnParams _
      | Agent_core.Hooks.PreToolUse _ | Agent_core.Hooks.PostToolUse _
      | Agent_core.Hooks.PostToolUseFailure _ | Agent_core.Hooks.OnStop _
      | Agent_core.Hooks.OnError _ | Agent_core.Hooks.OnToolError _ ->
        Agent_core.Hooks.Continue) } in
    let hooks = match config.hooks with
      | None -> capture
      | Some outer -> Agent_core.Hooks.compose ~outer ~inner:capture in
    let before_turn = { Agent_core.Hooks.empty with before_turn = Some (function
      | Agent_core.Hooks.BeforeTurn { turn; _ } ->
        preparing_provider_turn := Some turn;
        Agent_core.Hooks.Continue
      | Agent_core.Hooks.BeforeTurnParams _ | Agent_core.Hooks.AfterTurn _
      | Agent_core.Hooks.AfterRestoredTurn _
      | Agent_core.Hooks.PreToolUse _ | Agent_core.Hooks.PostToolUse _
      | Agent_core.Hooks.PostToolUseFailure _ | Agent_core.Hooks.OnStop _
      | Agent_core.Hooks.OnError _ | Agent_core.Hooks.OnToolError _ ->
        Agent_core.Hooks.Continue) } in
    (* Observe the pipeline's own ordinal before the hooks may adjust its input. *)
    { config with hooks = Some (Agent_core.Hooks.compose ~outer:before_turn ~inner:hooks) }
  in
  let last_request = state.Keeper_attempt_state.last_request in
  (* Named so the trace attributes runs during the provider attempt (request
     assembly, streaming, tool loop) to [turn:provider]. *)
  Eio_guard.with_named_switch "turn:provider" @@ fun () ->
  let resolved_lane =
    match ctx.Keeper_attempt_context.tools with
    | [] -> "none"
    | _ :: _ -> "inline"
  in
  Keeper_attempt_context.emit_runtime_manifest ctx
    ~status:"resolved"
    ~decision:(`Assoc [ "resolved_lane", `String resolved_lane ])
    Keeper_runtime_manifest.Provider_lane_resolved;
  let checkpoint_sink =
    fun (snapshot : Agent_core.Agent.checkpoint_snapshot) ->
      let assistant_saves_before = Keeper_checkpoint_progress.assistant_saves ctx.Keeper_attempt_context.turn.checkpoint_progress in
      let saved = Keeper_checkpoint_progress.observe_sink ctx.Keeper_attempt_context.turn.checkpoint_progress ctx.Keeper_attempt_context.checkpoint_sink snapshot in
      (match saved, snapshot.stage with
       | Ok (), Agent_core.Agent.After_assistant_collected
         when Keeper_checkpoint_progress.assistant_saves ctx.Keeper_attempt_context.turn.checkpoint_progress > assistant_saves_before ->
         (* Only the caller's classified Saved branch advances this witness.
            A stale/no-op sink may also return Ok, but has no saved authority.
            Pair the save in this exact callback with this SDK invocation's
            actual AfterTurn ordinal; checkpoint counters are not ordinals. *)
         saved_provider_turn_ordinal := !observed_provider_turn_ordinal
       | (Ok () | Error _),
         (Agent_core.Agent.After_input_wait_changed | After_tool_results_appended
         | After_context_injection | After_rejected_response_dropped | After_assistant_collected) -> ());
      saved
  in
  (* The attempt's bounded wait for the binding's admission permit, as Agent
     Core writes it: on while the wait is on, then the instant it settled.
     The stall watchdog reads it on each poll. *)
  let permit_wait = Atomic.make Llm_provider.Provider_admission.Before_any_wait in
  let config_result =
    let base_config =
      Runtime_agent.default_config
        ~media_store:ctx.Keeper_attempt_context.turn.media_store
        ~name:("agent_core-" ^ ctx.Keeper_attempt_context.runtime.id)
        ~provider_cfg:candidate
        ~system_prompt:ctx.Keeper_attempt_context.turn.system_prompt
        ~tools:ctx.Keeper_attempt_context.tools
    in
    (* The gate's pre_tool_use runs before whatever hooks the turn brought:
       composed as [outer], so a call it holds never reaches them, and a call
       it lets through is still theirs to decide on. *)
    let hooks_with_gate =
      match ctx.Keeper_attempt_context.turn.approval_gate with
      | None -> ctx.Keeper_attempt_context.hooks
      | Some (gate : Keeper_tool_approval_gate.t) ->
        let gate_hooks =
          { Agent_core.Hooks.empty with pre_tool_use = Some (gate.pre_tool_use ~identity_tool_index:gate.identity_tool_index) }
        in
        Some
          (match ctx.Keeper_attempt_context.hooks with
           | None -> gate_hooks
           | Some hooks ->
             Agent_core.Hooks.compose ~outer:gate_hooks ~inner:hooks)
    in
    (* Usage observation (RFC keeper-context-window-in-tokens): the
       provider's inclusive prompt total for the request the composition just
       built. The ledger records the request's carried range against the
       count, one line per provider call, so the accepted range and tail
       changes remain observations of the provider's actual input. Composed
       outermost and always [Continue], so it neither delays nor decides anything the
       turn's own hooks do. *)
    let ledger_hooks =
      { Agent_core.Hooks.empty with
        after_turn =
          Some
            (function
              | Agent_core.Hooks.AfterTurn { response; _ } ->
                (match !last_request with
                 | Some { Keeper_carried_range.request; openings; opens_turn; _ } ->
                   let runtime_id = ctx.Keeper_attempt_context.request_runtime_id () in
                   let observe_response ~transmitted_atoms model_input_front =
                     Option.iter
                       (fun observe ->
                          observe
                            { Turn_record.runtime_profile = runtime_id
                            ; window =
                                { transmitted_atoms
                                ; measurement = Turn_record.Wire_shape
                                ; model_input_front
                                }
                            })
                       ctx.Keeper_attempt_context.turn.on_response_observed_model_input
                   in
                   (* The record names the front by the message that opens
                      it: the ledger's atom position counts from this
                      history and the record outlives it. *)
                   (match request.Keeper_model_input_ledger.ends with
                    | Keeper_model_input_ledger.Carried_atoms _ ->
                      (match
                         Runtime_model_input_tail_window.carried_front
                           openings
                           ~first_atom:request.first_atom
                       with
                       | Some front ->
                         observe_response
                           ~transmitted_atoms:(request.atom_count - request.first_atom)
                           front
                       | None ->
                         (* [ends] was read off the same openings, so a
                            carried front always has its opener; the line
                            says so if that ever stops holding. *)
                         Log.Keeper.warn
                           ~keeper_name:ctx.Keeper_attempt_context.turn.keeper_name
                           "model input response window not recorded runtime=%s \
                            first_atom=%d atom_count=%d: the history the request \
                            composed from opens no atom at its front"
                           runtime_id
                           request.first_atom
                           request.atom_count)
                    | Keeper_model_input_ledger.No_atom_carried ->
                      (* The floor (#39013) is an answer: the response
                         carried none of its history, so the scan must meet
                         this record and drop it, not walk past it and
                         resurrect an older front the floor made untenable.
                         The read drops a [Floor] whatever the history
                         holds. *)
                      observe_response
                        ~transmitted_atoms:0
                        (if request.atom_count = 0
                         then Model_input_front.Stored.Empty_history
                         else Model_input_front.Stored.Floor));
                   let usage =
                     Option.bind response.Agent_core.Types.usage
                       (fun (u : Agent_core.Types.api_usage) ->
                          Keeper_model_input_ledger.usage_of_counts
                            ~input_tokens:u.input_tokens
                            ~cache_read_input_tokens:
                              (Agent_core.Types.reported_cache_read_input_tokens response))
                   in
                   let observation =
                     Keeper_model_input_ledger.Table.observe_with_opens_turn
                       ~opens_turn
                       ~keeper_name:ctx.Keeper_attempt_context.turn.keeper_name
                       ~runtime_id
                       ~session_id:(Keeper_attempt_context.ledger_session ctx)
                       ~openings
                       ~request
                       ~usage
                   in
                   state.Keeper_attempt_state.ledger := Some observation.Keeper_model_input_ledger.ledger;
                   Keeper_turn_input_limit.watch_answered state.Keeper_attempt_state.rollover
                     ~input_tokens:
                       (Keeper_model_input_ledger.last_input_tokens
                          observation.Keeper_model_input_ledger.ledger);
                   let line =
                     Yojson.Safe.to_string
                       (Keeper_model_input_ledger.observation_to_json observation)
                   in
                   (* The routine step is one line per provider call, so it
                      goes out at debug like the rest of this projection's
                      per-request narration; the events that change what the
                      ledger can attribute are rare and go out at info. *)
                   (match observation.Keeper_model_input_ledger.event with
                    | Keeper_model_input_ledger.Appended _
                    | Keeper_model_input_ledger.Repeated ->
                      Log.Keeper.debug
                        ~keeper_name:ctx.Keeper_attempt_context.turn.keeper_name
                        "model input ledger runtime=%s %s"
                        runtime_id
                        line
                    | Keeper_model_input_ledger.Started
                    | Keeper_model_input_ledger.Front_moved _
                    | Keeper_model_input_ledger.Front_cut_through_block _
                    | Keeper_model_input_ledger.Front_widened
                    | Keeper_model_input_ledger.Prefix_changed
                    | Keeper_model_input_ledger.History_reset ->
                      Log.Keeper.info
                        ~keeper_name:ctx.Keeper_attempt_context.turn.keeper_name
                        "model input ledger runtime=%s %s"
                        runtime_id
                        line)
                 (* A response to no request this attempt composed: its count
                    is not the boundary's, and the boundary closes nothing. *)
                 | None -> Keeper_turn_input_limit.watch_answered state.Keeper_attempt_state.rollover ~input_tokens:None);
                Agent_core.Hooks.Continue
              | Agent_core.Hooks.AfterRestoredTurn _
              | Agent_core.Hooks.BeforeTurn _
              | Agent_core.Hooks.BeforeTurnParams _
              | Agent_core.Hooks.PreToolUse _
              | Agent_core.Hooks.PostToolUse _
              | Agent_core.Hooks.PostToolUseFailure _
              | Agent_core.Hooks.OnStop _
              | Agent_core.Hooks.OnError _
              | Agent_core.Hooks.OnToolError _ -> Agent_core.Hooks.Continue)
      }
    in
    let hooks_with_gate =
      Some
        (match hooks_with_gate with
         | None -> ledger_hooks
         | Some hooks -> Agent_core.Hooks.compose ~outer:ledger_hooks ~inner:hooks)
    in
    (* Runtime/model configuration is authoritative; the run-level value only
       fills an omitted provider temperature. *)
    let temperature =
      match base_config.temperature with
      | Some _ as configured -> configured
      | None -> ctx.Keeper_attempt_context.temperature
    in
    Ok
      { base_config with
        deferred_tools = ctx.Keeper_attempt_context.deferred_tools
        (* AGENT_CORE boundary: the keeper's two stream floors are always set,
           so the option AGENT_CORE reads is built here and nowhere else. *)
      ; stream_idle_timeout_s = Some ctx.Keeper_attempt_context.stream_idle_timeout_s
          ; first_event_timeout_s = Some ctx.Keeper_attempt_context.first_event_timeout_s
          ; body_timeout_s = ctx.Keeper_attempt_context.body_timeout_s
          ; (* The wait for the binding's admission permit is time in which
               this attempt makes no progress, so the no-progress threshold
               is its bound too. Ended here it is a typed [Queue] timeout
               with nothing sent and the same rotation; left to the attempt
               watchdog it was "made no progress" with the queue invisible. *)
            admission_timeout_s = Some ctx.Keeper_attempt_context.provider_call_deadline_sec
          ; (* The same wait on a non-streaming completion is bounded by
               [call_timeout_s], not [admission_timeout_s] (the streaming
               path never reads it, so this changes nothing there). Without
               it a queued [Complete.complete] had no whole-call window, so
               the 30s no-progress watchdog ended it as [wall_clock] before
               the keeper's deadline could end it as [Queue]. *)
            call_timeout_s = Some ctx.Keeper_attempt_context.provider_call_deadline_sec
          ; permit_wait = Some permit_wait
          ; temperature
          ; hooks = hooks_with_gate
          ; tool_approval =
              Option.map
                (fun (gate : Keeper_tool_approval_gate.t) -> gate.tool_approval)
                ctx.Keeper_attempt_context.turn.approval_gate
          ; description =
              Some (Printf.sprintf "runtime:%s/runtime" ctx.Keeper_attempt_context.runtime.id)
          ; runtime_id = Some ctx.Keeper_attempt_context.runtime.id
          ; input_runtime = Some ctx.Keeper_attempt_context.runtime
          ; execution_actor = (if String.trim ctx.Keeper_attempt_context.turn.keeper_name = "" then None else Some ctx.Keeper_attempt_context.turn.keeper_name)
          ; checkpoint_sidecar = ctx.Keeper_attempt_context.turn.checkpoint_sidecar
          ; session_id = (Keeper_turn_continuity.input_trace_id ctx.Keeper_attempt_context.request_input)
          ; cache_system_prompt = ctx.Keeper_attempt_context.turn.cache_system_prompt
          ; provider_cfg =
              { base_config.provider_cfg with
                system_prompt_cache_prefix = Some ctx.Keeper_attempt_context.turn.system_prompt
              }
          ; checkpoint_sink = Some checkpoint_sink
          ; context_injector = ctx.Keeper_attempt_context.turn.context_injector
          ; context = ctx.Keeper_attempt_context.turn.context
          ; enable_thinking = ctx.Keeper_attempt_context.enable_thinking
          ; preserve_thinking = ctx.Keeper_attempt_context.preserve_thinking
          ; event_bus = ctx.Keeper_attempt_context.turn.event_bus
          ; initial_messages = ctx.Keeper_attempt_context.initial_messages
            (* AGENT_CORE's provider-specific serialization boundary reports
               every request's exact body size; the canonical checkpoint's
               bytes cannot stand in for it — they cover
               [{system_prompt, messages}] and exclude tool schemas and every
               provider-specific stream field. AGENT_CORE runs this observer
               after those are injected, so the value is the exact byte count
               that reaches the provider. Diagnostic only: AGENT_CORE reports a
               raised callback as typed failure evidence and does not rewrite
               the provider result. *)
            (* Serialising the admitted body walks every message in the request,
               on every provider request of the turn; on a live keeper that held
               the main domain for 168-229 ms at a time (RFC
               main-domain-scheduler-latency section 8.8). The pool runs it; the
               closure reads immutable request values only. *)
          ; serialization_executor =
              Some { Agent_core.Agent.run = (fun f -> Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ f) }
          ; pre_dispatch_serialization_observer =
              Some
                (fun observation ->
                   serialized_request :=
                     Option.map (fun turn -> turn, observation) !preparing_provider_turn;
                   Option.iter
                     (Keeper_request_start.record
                        ~config:(Workspace.default_config ctx.Keeper_attempt_context.turn.base_path)
                        ~keeper_name:ctx.Keeper_attempt_context.turn.keeper_name)
                     !(state.Keeper_attempt_state.request_start);
                   state.Keeper_attempt_state.request_start := None;
                   Option.iter
                     (fun observe ->
                        observe
                          ~runtime_id:(ctx.Keeper_attempt_context.request_runtime_id ())
                          ~body_bytes:
                            observation
                              .Llm_provider.Request_wire_observer.body_bytes
                          ~serialized:(Some observation)
                          ~projected_messages:
                            (Option.bind !prepared_input (fun (archive, input) ->
                               match observation.Llm_provider.Request_wire_observer.message_rows with
                               | None -> Some archive
                               | Some _ when
                                   Llm_provider.Request_wire_observer.matches_input observation input ->
                                 Some archive
                               | Some _ -> None)))
                     ctx.Keeper_attempt_context.on_request_wire_observation;
                   Ok ())
          ; raw_trace = ctx.Keeper_attempt_context.turn.raw_trace
          ; trace_link = ctx.Keeper_attempt_context.turn.trace_link
          ; (* An AGENT_CORE run releases the provider lease before the tools
               it executes and takes it back for the next model turn, so the
               attempt watchdog below measures each model turn from its own
               resumption and never counts that tool time as provider
               silence. A completion review has no registry progress to read;
               on this runtime the lease is what bounds each of its model
               turns. An official client runs its tools inside one provider
               call, so its attempt has no such boundary. *)
            yield_on_tool = true
          }
  in
  (* The caller's cell when it has one, because the turn's tools captured it
     and [Runtime_agent.run] fills it at agent creation -- before any of them
     can execute. Not reset between attempts: a tool only runs inside an
     attempt that already filled it, and the value this leaves behind is the
     same one [checkpoint_after_attempt] wrote before. *)
  let attempt_agent_ref : Agent_core.Agent.t option ref =
    match ctx.Keeper_attempt_context.turn.agent_ref with
    | Some cell -> cell
    | None -> ref None
  in
  let agent_before_attempt = !attempt_agent_ref in
  let config_result =
    Result.bind config_result (fun config ->
      let retained = match ctx.Keeper_attempt_context.request_input with
        | Keeper_turn_continuity.Sessionless _ -> Ok None
        | Keeper_turn_continuity.Keeper_history _ ->
          Keeper_client_tool_outbox.run_carrier_load state.Keeper_attempt_state.retained_results
          |> Result.map Option.some
          |> Result.map_error (fun detail -> Agent_core.Error.Internal detail) in
      Result.map (fun retained -> config, retained) retained)
  in
  match config_result with
  | Error err -> Error err, None, None
  | Ok (config, retained) ->
    let retained_results = Option.map fst retained in
    (* Installed here rather than on the record above because the projection
       needs the provider config that record is still producing: it measures
       the history that config's serializer will carry, and asking a config
       that does not exist yet would mean measuring something else. *)
    let media_store = config.Runtime_agent.media_store in
    let resolved_history = ref None in
    let project = Keeper_request_composition.bounded_model_input_projection ctx ~state
        ~on_resolved:(fun history -> resolved_history := Some history)
        ~agent_cell:attempt_agent_ref ~media_store
        ~provider_config:config.Runtime_agent.provider_cfg in
    (* Read on every composition: an in-run candidate can switch the carrier
       to its address form between two compositions of one request. Each form
       is measured once. *)
    let retained_carrier =
      match retained with
      | None -> fun () -> None
      | Some (_, carrier) ->
        let measured () =
          Option.map
            (fun message ->
               ( message
               , Keeper_message_measurement.offload_model_input_cpu (fun () ->
                   let measure = Keeper_context_core.message_measurer () in
                   measure message) ))
            (Keeper_client_tool_outbox.carrier_message carrier)
        in
        let inline = lazy (measured ()) and by_address = lazy (measured ()) in
        fun () ->
          match Keeper_client_tool_outbox.carrier_form carrier with
          | Keeper_client_tool_outbox.Inline -> Lazy.force inline
          | Keeper_client_tool_outbox.By_address -> Lazy.force by_address
    in
    let compose messages =
      prepared_input := None;
      resolved_history := None;
      let open Result.Syntax in
      let retained_message = retained_carrier () in
      let* retained_wire =
        match retained_message with
        | None -> Ok None
        | Some (message, retained_bytes) ->
          Agent_core.History.to_wire_message media_store message
          |> Result.map (fun wire -> Some (wire, retained_bytes))
          |> Result.map_error (fun error -> Agent_core.Error.Media error)
      in
      Result.map (fun messages ->
        let messages = match retained_wire with
          | None -> messages
          | Some (message, retained_bytes) ->
            retained_results_projected := true;
            (* This is mandatory per-request data, not another history
               atom. Keep the ledger's tail honest even when the caller
               supplied no custom projection. The bounded projection resets
               it on every request. *)
            state.Keeper_attempt_state.last_request := Option.map (fun request ->
              {request with Keeper_carried_range.request={request.Keeper_carried_range.request with
                tail_bytes=request.Keeper_carried_range.request.tail_bytes + retained_bytes}}) !(state.Keeper_attempt_state.last_request);
            Keeper_client_tool_outbox.place_carrier message messages in
        (* Both lists come from the same composition. Media resolution keeps
           positions, and each list gets the retained-result carrier at the
           same position. The observer checks the prepared list's identity. *)
        prepared_input := Option.map (fun history ->
          let archive =
            match retained_message with
            | None -> history
            | Some (retained, (_ : int)) ->
              Keeper_client_tool_outbox.place_carrier retained history
          in
          archive, messages) !resolved_history;
        messages) (project messages)
    in
    let rungs =
      match ctx.Keeper_attempt_context.request_input with
      | Keeper_turn_continuity.Keeper_history { continuity; _ } -> Some (Keeper_size_refusal_ladder.history_rungs ctx ~state ~continuity)
      | Keeper_turn_continuity.Sessionless _ -> None
    in
    (* A request before the run's checkpoint stage has no next candidate: the
       ladder answers its refusal by sending the attempt again. A request
       after it cannot be sent again from the start, so the rungs answer in
       the run. An in-run candidate sends nothing again, so the ladder's
       same-run authority does not gate its steps. *)
    let in_run_authorized () = true in
    (* A front an in-run step held waits for the answer to the narrower
       request it composed ([settle_in_run_answer]). *)
    let held_in_run step refusal =
      match step refusal with
      | Keeper_size_refusal_ladder.Front_held { before } as held ->
        Keeper_attempt_state.note_in_run_answer state (Keeper_attempt_state.In_run_front_held { before });
        held
      | Keeper_size_refusal_ladder.Front_kept -> Keeper_size_refusal_ladder.Front_kept
    in
    let reader_available = Result.is_ok (Keeper_recovery_transmission.require_reader ctx.Keeper_attempt_context.tools) in
    let candidates rungs messages request =
      if Keeper_checkpoint_progress.same_run_retry_allowed ctx.Keeper_attempt_context.turn.checkpoint_progress
      then Agent_core.Agent.one_request request
      else
        let rec drop_steps_needed n =
          if n <= 0 then 0 else 1 + drop_steps_needed (n - max 1 (n / 2))
        in
        let drop_exhausted = ref false in
        let drop_step refusal =
          if !drop_exhausted || not (Keeper_size_refusal_ladder.is_size_refusal refusal)
          then Ok None
          else (
            let first_atom =
              match !(state.Keeper_attempt_state.last_request) with
              | Some (sent : Keeper_carried_range.sent_request) -> sent.Keeper_carried_range.request.Keeper_model_input_ledger.first_atom
              | None -> 0
            in
            let to_drop =
              Keeper_carried_range.droppable_current_turn_tool_atoms
                ~first_atom
                ~already_dropped:(Message_indices.elements !(state.Keeper_attempt_state.dropped_current_turn_atoms))
                messages
            in
            match to_drop with
            | [] ->
              drop_exhausted := true;
              Ok None
            | _ :: _ ->
              state.Keeper_attempt_state.dropped_current_turn_atoms :=
                List.fold_left
                  (fun acc atom -> Message_indices.add atom acc)
                  !(state.Keeper_attempt_state.dropped_current_turn_atoms)
                  to_drop;
              (* Dropped atoms before [first_atom] are part of the evicted prefix. *)
              let later =
                List.filter
                  (fun atom -> atom >= first_atom)
                  (Message_indices.elements !(state.Keeper_attempt_state.dropped_current_turn_atoms))
              in
              Keeper_refusal_compaction.prepare_refusal_anchor
                ~base_path:ctx.Keeper_attempt_context.turn.base_path
                ~keeper_name:ctx.Keeper_attempt_context.turn.keeper_name
                ~history_front:ctx.Keeper_attempt_context.turn.history_front
                ~trigger:
                  (Keeper_compaction.Provider_context_overflow
                     { provider_limit_tokens = !(state.Keeper_attempt_state.last_input_limit) })
                ~pending:state.Keeper_attempt_state.pending_anchor
                ~eviction:{ Keeper_compaction_atom.prefix = first_atom; later }
                messages;
              Keeper_attempt_state.note_in_run_answer state Keeper_attempt_state.In_run_rounds_dropped;
              Log.Keeper.info ~keeper_name:ctx.Keeper_attempt_context.turn.keeper_name
                "model input oldest current-turn tool rounds dropped after overflow \
                 runtime=%s dropped_count=%d total_dropped_current_turn=%d error=%s"
                ctx.Keeper_attempt_context.runtime.id
                (List.length to_drop)
                (Message_indices.cardinal !(state.Keeper_attempt_state.dropped_current_turn_atoms))
                (Agent_core.Error.to_string refusal);
              Result.map Option.some (compose messages))
        in
        let drop_current_turn_rounds =
          List.init (drop_steps_needed (List.length messages)) (fun _ -> drop_step)
        in
        { Agent_core.Agent.request
        ; narrower =
            Keeper_size_refusal_ladder.in_run_narrower
              ~carrier:(fun refusal ->
                let reduction =
                  Keeper_client_tool_outbox.run_carrier_reprojection state.Keeper_attempt_state.retained_results
                    ~then_:Keeper_size_refusal_ladder.memory_unchanged ~refusal
                in
                (match reduction with
                 | Error detail ->
                   Log.Keeper.warn ~keeper_name:ctx.Keeper_attempt_context.turn.keeper_name
                     "model input retained results stay inline runtime=%s: %s"
                     ctx.Keeper_attempt_context.runtime.id detail
                 | Ok (Keeper_memory_delivery_reprojection.Reprojected | Unchanged) -> ());
                reduction)
              ~boundary:
                (held_in_run
                   (Keeper_size_refusal_ladder.turn_boundary_step ~authorized:in_run_authorized
                      ~refused_range:rungs.Keeper_size_refusal_ladder.refused_range ~turn_start_front:rungs.Keeper_size_refusal_ladder.turn_start_front
                      ~held_front:(fun () -> Keeper_turn_front.moved ctx.Keeper_attempt_context.turn.front)
                      ~hold_front:(Keeper_turn_front.move_to ctx.Keeper_attempt_context.turn.front)
                      ~on_turn_start:rungs.Keeper_size_refusal_ladder.on_turn_start))
              ~demotion:
                (Keeper_size_refusal_ladder.current_turn_demotion_step ~authorized:in_run_authorized
                   ~demotable:rungs.Keeper_size_refusal_ladder.demotable ~demote:rungs.Keeper_size_refusal_ladder.demote)
              ~this_turn:
                (held_in_run
                   (Keeper_size_refusal_ladder.this_turn_start_step ~authorized:in_run_authorized
                      ~refused_first_atom:rungs.Keeper_size_refusal_ladder.refused_first_atom
                      ~this_turn_front:rungs.Keeper_size_refusal_ladder.this_turn_front
                      ~held_front:(fun () -> Keeper_turn_front.moved ctx.Keeper_attempt_context.turn.front)
                      ~hold_front:(Keeper_turn_front.move_to ctx.Keeper_attempt_context.turn.front)
                      ~on_this_turn_start:rungs.Keeper_size_refusal_ladder.on_this_turn_start))
              ~current_turn_tools_blob:(fun refusal ->
                let current_atom_count =
                  snd (Runtime_model_input_tail_window.annotate messages)
                in
                let can_escalate =
                  match !(state.Keeper_attempt_state.in_turn_demotion) with
                  | Keeper_carried_range.No_in_turn_demotion -> true
                  | Keeper_carried_range.Demote_closed_current_turn_tools { refused_atom_count } ->
                    current_atom_count > refused_atom_count
                  | Keeper_carried_range.Demote_and_preview_closed_current_turn_tools _ -> false
                in
                if not (Keeper_size_refusal_ladder.is_size_refusal refusal)
                   || not can_escalate
                   || current_atom_count <= 0
                   || not reader_available
                   || String.equal ctx.Keeper_attempt_context.turn.base_path ""
                then Ok None
                else (
                  let previous = !(state.Keeper_attempt_state.in_turn_demotion) in
                  let before_bytes = !(state.Keeper_attempt_state.last_composed_bytes) in
                  state.Keeper_attempt_state.in_turn_demotion :=
                    Keeper_carried_range.Demote_closed_current_turn_tools
                      { refused_atom_count = current_atom_count };
                  match compose messages with
                  | Error _ as err ->
                    state.Keeper_attempt_state.in_turn_demotion := previous;
                    err
                  | Ok next_request ->
                    (match before_bytes, !(state.Keeper_attempt_state.last_composed_bytes) with
                     | Some before, Some after when after < before ->
                       Log.Keeper.info ~keeper_name:ctx.Keeper_attempt_context.turn.keeper_name
                         "model input closed current-turn tool bodies demoted after overflow \
                          runtime=%s refused_atom_count=%d before_bytes=%d after_bytes=%d error=%s"
                         ctx.Keeper_attempt_context.runtime.id current_atom_count before after
                         (Agent_core.Error.to_string refusal);
                       Ok (Some next_request)
                     | Some _, Some _ | None, _ | _, None ->
                       state.Keeper_attempt_state.in_turn_demotion := previous;
                       Ok None)))
              ~current_turn_tools_preview:(fun refusal ->
                let current_atom_count =
                  snd (Runtime_model_input_tail_window.annotate messages)
                in
                let can_escalate =
                  match !(state.Keeper_attempt_state.in_turn_demotion) with
                  | Keeper_carried_range.No_in_turn_demotion | Keeper_carried_range.Demote_closed_current_turn_tools _ -> true
                  | Keeper_carried_range.Demote_and_preview_closed_current_turn_tools { refused_atom_count } ->
                    current_atom_count > refused_atom_count
                in
                if not (Keeper_size_refusal_ladder.is_size_refusal refusal)
                   || not can_escalate
                   || current_atom_count <= 0
                then Ok None
                else (
                  let previous = !(state.Keeper_attempt_state.in_turn_demotion) in
                  let before_bytes = !(state.Keeper_attempt_state.last_composed_bytes) in
                  state.Keeper_attempt_state.in_turn_demotion :=
                    Keeper_carried_range.Demote_and_preview_closed_current_turn_tools
                      { refused_atom_count = current_atom_count };
                  match compose messages with
                  | Error _ as err ->
                    state.Keeper_attempt_state.in_turn_demotion := previous;
                    err
                  | Ok next_request ->
                    (match before_bytes, !(state.Keeper_attempt_state.last_composed_bytes) with
                     | Some before, Some after when after < before ->
                       Log.Keeper.info ~keeper_name:ctx.Keeper_attempt_context.turn.keeper_name
                         "model input closed current-turn tool bodies preview-compacted after \
                          overflow runtime=%s refused_atom_count=%d before_bytes=%d after_bytes=%d error=%s"
                         ctx.Keeper_attempt_context.runtime.id current_atom_count before after
                         (Agent_core.Error.to_string refusal);
                       Ok (Some next_request)
                     | Some _, Some _ | None, _ | _, None ->
                       state.Keeper_attempt_state.in_turn_demotion := previous;
                       Ok None)))
              ~drop_current_turn_rounds
              ~compose:(fun () -> compose messages)
        }
    in
    let config =
      { config with
        model_input_projection =
          Some
            (fun messages ->
               Result.map
                 (fun request ->
                    match rungs with
                    | Some rungs -> candidates rungs messages request
                    | None -> Agent_core.Agent.one_request request)
                 (compose messages))
      }
    in
    (* The ledger's AfterTurn hook tells the watch the provider's count of
       each request before its tools run, so at a tool boundary the watch holds
       the count of the request the boundary follows. Each invocation starts
       with no answer: a boundary it reaches before an AfterTurn of its own
       follows a restored response and closes nothing. *)
    let base_input_limit =
      lazy (Keeper_turn_input_limit.input_limit_of_provider_config config.Runtime_agent.provider_cfg)
    in
    let cooperative_yield_probe =
      Keeper_turn_input_limit.closing_at_input_limit ~keeper_name:ctx.Keeper_attempt_context.turn.keeper_name ~runtime_id:ctx.Keeper_attempt_context.runtime.id
        ~active_runtime_id:ctx.Keeper_attempt_context.request_runtime_id
        ~request_input:ctx.Keeper_attempt_context.request_input ~past_input_limit:ctx.Keeper_attempt_context.turn.past_input_limit
        ~continues:ctx.Keeper_attempt_context.continues
        ~input_limit:(fun () -> Keeper_attempt_context.active_input_limit_of_ctx ~fallback:base_input_limit ctx)
        ~watch:state.Keeper_attempt_state.rollover ctx.Keeper_attempt_context.turn.cooperative_yield_probe
    in
    (* Explicit stream stall detection is handled by AGENT_CORE's
       [stream_idle_timeout_s]. No separate liveness FSM for the common
       case — provider stall is primarily an AGENT_CORE-level concern.
       #27349/#28417: [ctx.provider_call_deadline_sec] is the MASC-side
       no-progress ceiling on this whole attempt, armed below on every
       attempt. No per-lane capacity gate — provider load is managed by
       operator adjusting keeper count. *)
    (* Tools and recovery judgment run after the main provider releases its
       inference lease. Observe that boundary synchronously: direct chat can
       lack the unified turn's asynchronous tool-count mirror. Its absence
       must not turn a running image subcall into a main-provider timeout.
       Delegated calls retain their own configured transport boundaries. *)
    let lease_phase, on_yield, on_resume =
      Keeper_provider_stall.observe_provider_lease ~now:Time_compat.now
        ~on_yield:ctx.Keeper_attempt_context.turn.on_yield ~on_resume:ctx.Keeper_attempt_context.turn.on_resume
    in
    let manifest_turn_id =
      Keeper_dispatch_manifest.keeper_turn_id ctx.Keeper_attempt_context.turn.manifest
    in
    (* Owned here, not inside the run: the stall watchdog below cancels the
       run, and the attempts it made must still reach the observation. *)
    let execution_capture =
      Runtime_agent.execution_capture ~keeper_name:ctx.Keeper_attempt_context.turn.keeper_name
        ?turn_id:manifest_turn_id config
    in
    let run_attempt_switch () =
      Eio.Switch.run (fun attempt_sw ->
        let run_fn () =
          Eio_guard.check_if_ready ();
          let module Native = Keeper_direct_native_continuation in
          let boundary = match ctx.Keeper_attempt_context.turn.native_binding with
            | Some binding when observe_requests -> Some (Native.capture_request_boundary binding)
            | Some _ | None -> None in
          let input, checkpoint = match continuation_checkpoint with
            | Some checkpoint -> Native.Continue_from_checkpoint, Some checkpoint
            | None ->
              let blocks = match ctx.Keeper_attempt_context.goal_blocks with
                | Some blocks -> blocks
                | None -> [Agent_core.Types.Text ctx.Keeper_attempt_context.turn.goal] in
              Native.New_input { blocks; metadata = ctx.Keeper_attempt_context.turn.goal_metadata }, ctx.Keeper_attempt_context.agent_core_checkpoint in
          let allow_model_retry =
            match ctx.Keeper_attempt_context.turn.native_binding, input, ctx.Keeper_attempt_context.on_event with
            | None, Native.New_input _, Some _ ->
              Option.map
                (fun is_current ~turn ->
                   !preparing_provider_turn = Some turn
                   && Keeper_checkpoint_progress.tool_result_saves ctx.Keeper_attempt_context.turn.checkpoint_progress
                      > tool_result_saves_before
                   && is_current ~turn)
                ctx.Keeper_attempt_context.turn.saved_tool_boundary_is_current
            | (Some _, _, _ | None, Native.Continue_from_checkpoint, _
              | None, Native.New_input _, None) -> None
          in
          let journal_required =
            observe_requests || Option.is_some ctx.Keeper_attempt_context.turn.on_request_execution_ready
            || Option.is_some allow_model_retry in
          let prepared, request_execution = match ctx.Keeper_attempt_context.turn.native_binding, journal_required with
            | None, false -> Ok (config, checkpoint, input), None
            | None, true ->
              (match Keeper_request_execution.prepare
                  ~first_message:(Keeper_turn_history.front_first_message ctx.Keeper_attempt_context.turn.history_front)
                  ?on_scope_ready:(Option.map (fun ready ~call_id ->
                    ready ~runtime_id:ctx.Keeper_attempt_context.runtime.id ~execution:(Types_core.Native_execution {call_id})) ctx.Keeper_attempt_context.turn.on_request_execution_ready)
                  ~base_path:ctx.Keeper_attempt_context.turn.base_path
                  ~keeper_name:ctx.Keeper_attempt_context.turn.keeper_name ~config () with
               | Ok (execution, config) -> Ok (config, checkpoint, input), Some (Ok execution)
               | Error detail -> Error (Agent_core.Error.Internal detail), Some (Error detail))
            | Some binding, _ ->
              (Native.prepare ~binding ~front:ctx.Keeper_attempt_context.turn.history_front ~runtime_id:ctx.Keeper_attempt_context.runtime.id ~config
                ~agent_core_checkpoint:checkpoint ~input ~agent_ref:attempt_agent_ref
                ?retired_history_cut:ctx.Keeper_attempt_context.native_retired_history_cut ()
              |> Result.map (fun prepared ->
                Native.config prepared, Native.prepared_checkpoint prepared,
                Native.prepared_input prepared)
              |> Result.map_error (fun detail -> Agent_core.Error.Internal detail)), None in
          let prepared = Result.map
            (fun (config, checkpoint, input) ->
              observed_provider_turn_ordinal := None;
              Keeper_turn_input_limit.watch_invocation_started state.Keeper_attempt_state.rollover;
              saved_provider_turn_ordinal := None;
              preparing_provider_turn := None;
              serialized_request := None;
              retained_results_projected := false;
              capture_provider_ordinal config, checkpoint, input)
            prepared in
          let result, observed_at = match prepared with
          | Error error ->
            Error (Runtime_agent.run_failure_of_capture execution_capture error), Unix.gettimeofday ()
          | Ok (config, checkpoint, input) ->
            (* The one place a Keeper turn hands its request to AGENT_CORE.
               The operator snapshot's inference_inflight counts the calls
               inside this callback. *)
            Inference_inflight_observation.with_observation
              ~keeper_name:ctx.Keeper_attempt_context.turn.keeper_name ~runtime_id:ctx.Keeper_attempt_context.runtime.id
            @@ fun () ->
            let result = match input with
            | Native.Continue_from_checkpoint ->
              (match checkpoint with
               | None ->
                 Error
                   (Runtime_agent.run_failure_of_capture execution_capture
                      (Agent_core.Error.Internal "native continuation has no exact checkpoint"))
               | Some checkpoint ->
                Runtime_agent.continue_from_checkpoint
                  ~sw:attempt_sw
                  ~net:ctx.Keeper_attempt_context.turn.net
                  ~config
                  ~checkpoint
                  ?on_event:ctx.Keeper_attempt_context.on_event
                  ~on_yield
                  ~on_resume
                  ~agent_ref:attempt_agent_ref
                  ?cooperative_yield_probe
                  ~execution_capture
                  ())
            | Native.New_input { blocks; metadata } ->
                Runtime_agent.run_blocks
                  ~sw:attempt_sw
                  ~net:ctx.Keeper_attempt_context.turn.net
                  ~config
                  ?agent_core_checkpoint:checkpoint
                  ?on_event:ctx.Keeper_attempt_context.on_event
                  ~on_yield
                  ~on_resume
                  ~agent_ref:attempt_agent_ref
                  ?cooperative_yield_probe
                  ?allow_model_retry
                  ?model_retry_failover:ctx.Keeper_attempt_context.model_retry_failover
                  ~on_model_retry_attempt:ctx.Keeper_attempt_context.on_model_retry_attempt
                  ~input_metadata:metadata
                  ~execution_capture
                  blocks
            in
            (* NDT-OK: the result owns this timestamp before releasing
               the inflight counter or reading the request journal. *)
            result, Unix.gettimeofday ()
          in
          let evidence =
            if not observe_requests then None
            else
              match ctx.Keeper_attempt_context.turn.native_binding, request_execution with
              | Some binding, _ ->
                Some
                  (match boundary with
                   | Some (Ok boundary) ->
                     Native.request_evidence binding ~boundary ~runtime_id:ctx.Keeper_attempt_context.runtime.id
                   | Some (Error detail) -> Request_observation.Read_failed detail
                   | None -> Request_observation.Read_failed "native request boundary was not captured")
              | None, Some (Ok execution) ->
                Some (Keeper_request_execution.request_evidence execution)
              | None, Some (Error detail) -> Some (Request_observation.Read_failed detail)
              | None, None -> None in
          request_invocation_evidence := evidence;
          Option.iter (fun observe -> Option.iter observe evidence) ctx.Keeper_attempt_context.on_request_evidence;
          result, observed_at
        in
        run_fn ())
    in
    (* #28417: the attempt races a stall watchdog through [Eio.Fiber.first],
       which cancels whichever fiber loses. This replaces #27349's
       [Eio.Time.with_timeout_exn] wrap because that primitive can only count
       elapsed time, while the verdict now depends on the keeper's progress
       signal — something only a polling fiber can observe.

       Cancellation semantics are unchanged: the attempt's own
       [Eio.Switch.run] still unwinds when it loses the race, and
       [Eio.Cancel.Cancelled] raised by an OUTER cancellation (switch
       shutdown, etc.) still propagates unmodified because neither branch
       catches it. AGENT_CORE's internal
       [stream_idle_timeout_s]/[body_timeout_s] firing remains a typed RETURN
       VALUE inside [Runtime_agent.run]'s result rather than an exception, so
       it still cannot be misclassified as this deadline firing. *)
    let threshold_sec = ctx.Keeper_attempt_context.provider_call_deadline_sec in
    let result =
      match Eio_context.get_clock_opt () with
      | Some clock ->
        (* A queued person's message does not cancel an admitted provider
           attempt. The turn may yield after a settled tool result; its
           configured no-progress bounds and explicit shutdown still apply. *)
        (* Same clock as [last_progress_at] (see [await_attempt_stall]): the
           elapsed fallback and the progress comparison must not read two
           different clocks. *)
        let attempt_started_at = Time_compat.now () in
        let attempt_fiber () = `Attempt_finished (run_attempt_switch ()) in
        let stall_fiber () =
          Keeper_provider_stall.await_attempt_stall
            ~clock
            ~threshold_sec
            ~attempt_started_at
            ~lease_phase
            ~probe:(Some ctx.Keeper_attempt_context.provider_progress_probe)
            ~permit_wait;
          `Attempt_stalled (Unix.gettimeofday ())
        in
        (match
           Eio.Fiber.first
             ~combine:(fun a b ->
               (* Keep a completed answer when the stall watchdog and the
                  provider resolve in the same scheduler pass. *)
               match a, b with
               | `Attempt_finished _, _ -> a
               | _, `Attempt_finished _ -> b
               | `Attempt_stalled _, `Attempt_stalled _ -> a)
             attempt_fiber stall_fiber
         with
         | `Attempt_finished (attempt_result, at) ->
           ctx.Keeper_attempt_context.provider_returned_at := Some at;
           attempt_result
         | `Attempt_stalled at ->
           ctx.Keeper_attempt_context.provider_returned_at := Some at;
           Error
             (Runtime_agent.run_failure_of_capture execution_capture
             @@ Agent_core.Error.Api
                (Llm_provider.Retry.Timeout
                   { message =
                       Printf.sprintf
                         "provider call made no progress for %.0fs \
                          (runtime_id=%s)"
                         threshold_sec
                         ctx.Keeper_attempt_context.runtime.id
                       (* [Wall_clock] is kept deliberately: the existing
                          classifiers
                          ([Runtime_attempt_fsm.should_try_next],
                          [Keeper_provider_runtime_boundary.is_provider_timeout_error])
                          already route this phase to declared-lane candidate
                          rotation, and this is still a wall-clock-derived
                          verdict. Introducing a new phase would change retry
                          policy, which #28417 does not intend to touch. *)
                   ; phase = Some Llm_provider.Http_error.Wall_clock
                   })))
      | None ->
        (* A process with no clock in [Eio_context] cannot count the
           threshold down. It could not run the attempt either:
           [Runtime_agent.build] reads the same [Eio_context.get_clock_opt]
           and refuses a stream-idle budget it has no clock to arm, and the
           driver always declares one. This arm refuses that condition one
           layer earlier, in the name of the deadline it could not set; the
           two read one clock source, so neither can run what the other
           refuses. The server installs its clock at boot before any turn,
           so a turn that gets here is a wiring fault; typed, and nothing
           was sent. *)
        Error
          (Runtime_agent.run_failure_of_capture execution_capture
          @@ Agent_core.Error.Config
             (Agent_core.Error.InvalidConfig
                { field = "provider_call_deadline_sec"
                ; detail =
                    Printf.sprintf
                      "provider call attempt refused: this process has no \
                       clock to bound the %.0fs no-progress threshold with; \
                       nothing was sent (runtime_id=%s)"
                      threshold_sec
                      ctx.Keeper_attempt_context.runtime.id
                }))
    in
    let checkpoint_after =
      Keeper_turn_driver_helpers.checkpoint_after_attempt
        ?agent_before_attempt ?session_id:(Keeper_turn_continuity.input_trace_id ctx.Keeper_attempt_context.request_input) ?working_context:ctx.Keeper_attempt_context.turn.checkpoint_sidecar
        ?agent_ref:ctx.Keeper_attempt_context.turn.agent_ref
        !attempt_agent_ref
    in
    (* A replay may complete from an already-terminal checkpoint without
       sending any new request. An error can also be normalized below from a
       saved effect. Neither proves that this receipt snapshot was consumed. *)
    let completed_received_result = match result with
      | Ok ({ Runtime_agent.stop_reason = Completed {provider_turn_ordinal}; _ }) ->
        !retained_results_projected
        && !observed_provider_turn_ordinal = Some provider_turn_ordinal
        && !saved_provider_turn_ordinal = Some provider_turn_ordinal
      | Ok {Runtime_agent.stop_reason=(Yielded_to_durable_stimulus _
          | Rolled_over _ | InputRequired _);_}
      | Error _ -> false in
    (* [Completed] identifies the provider turn that actually returned this
       response. Earlier refused requests, tool rounds, restored responses
       without a fresh wire capture, and separate retries do not stand in for
       that request, even when their serialized bodies happen to match. *)
    let reply_request =
      match result, !serialized_request, !request_invocation_evidence with
      | Ok { Runtime_agent.stop_reason; response; _ },
        Some (observed_turn, wire), Some evidence ->
        (match stop_reason with
         | Completed { provider_turn_ordinal } ->
           if observed_turn = provider_turn_ordinal
              && response.stop_reason <> Agent_core.Types.StopToolUse
           then
             Keeper_attempt_request_evidence.reply_request
               ~provider_turn:provider_turn_ordinal ~wire evidence
           else None
         | Yielded_to_durable_stimulus _ | Rolled_over _ | InputRequired _ -> None)
      | Ok _, _, _ | Error _, _, _ -> None in
    let execution =
      match result with
      | Ok (run_result : Runtime_agent.run_result) ->
        (match run_result.runtime_observation with
         | Some observation -> Execution_captured observation
         | None -> Execution_not_reported)
      | Error (Runtime_agent.Failed_after_dispatch { runtime_observation; error = _ }) ->
        Execution_captured runtime_observation
      | Error (Runtime_agent.Failed_before_dispatch _) -> Execution_not_dispatched
    in
    let result = Result.map_error Runtime_agent.run_failure_error result in
    let result =
      match result with
      | Ok run_result ->
        (match
           apply_accept
             ~runtime_id:ctx.Keeper_attempt_context.runtime.id
             ~accept:ctx.Keeper_attempt_context.turn.accept
             run_result
         with
         | Ok _ as accepted -> accepted
         | Error _ as rejected ->
           (* Keep the reasoning observation for a rejected thinking-only
              response. This records evidence after the provider finished;
              it writes nothing for other response shapes. *)
           Keeper_wire_capture.capture_rejected_reasoning
             ~base_path:ctx.Keeper_attempt_context.turn.base_path
             ~keeper_name:ctx.Keeper_attempt_context.turn.keeper_name
             ?turn_id:
               (Keeper_dispatch_manifest.keeper_turn_id ctx.Keeper_attempt_context.turn.manifest)
             ?trace_id:(Keeper_turn_continuity.input_trace_id ctx.Keeper_attempt_context.request_input)
             ~runtime_id:ctx.Keeper_attempt_context.runtime.id
             run_result.response;
           rejected)
      | Error _ as err ->
        complete_saved_tool_terminal
          ~observed_provider_turn_ordinal:!observed_provider_turn_ordinal
          ~tool_results_saved_in_attempt:
            (Keeper_checkpoint_progress.tool_result_saves ctx.Keeper_attempt_context.turn.checkpoint_progress > tool_result_saves_before)
          ~checkpoint:checkpoint_after
          err
    in
    let observation =
      match execution, result with
      | Execution_captured observation, result ->
        let acceptance = match result with
          | Ok _ -> Runtime_observation.Accepted
          | Error error -> Runtime_observation.Rejected (Agent_core.Error.to_string error) in
        Some (Runtime_observation.record_host_acceptance
          ~keeper_name:ctx.Keeper_attempt_context.turn.keeper_name
          ?turn_id:manifest_turn_id
          observation acceptance)
      | (Execution_not_reported | Execution_not_dispatched), Ok run_result ->
        run_result.Runtime_agent.runtime_observation
      | (Execution_not_reported | Execution_not_dispatched), Error err ->
        Option.map (fun _emit ->
          Runtime_observation.observe_uncaptured_failure
            ~runtime_id:ctx.Keeper_attempt_context.runtime.id ~keeper_name:ctx.Keeper_attempt_context.turn.keeper_name
            ?turn_id:manifest_turn_id
            ~error:(Agent_core.Error.to_string err) ())
          ctx.Keeper_attempt_context.turn.on_runtime_observation
    in
    Option.iter (fun emit -> Option.iter emit observation) ctx.Keeper_attempt_context.turn.on_runtime_observation;
    let result = Result.map (fun (run_result : Runtime_agent.run_result) ->
      { run_result with runtime_observation = observation }) result in
    let result = Result.bind result (fun run_result ->
      match retained_results with
      | Some snapshot when completed_received_result ->
        Keeper_client_tool_outbox.settle_after_turn snapshot ~stop_reason:run_result.Runtime_agent.stop_reason
        |> Result.map (fun () -> run_result)
        |> Result.map_error (fun detail -> Agent_core.Error.Internal detail)
      | Some _ | None -> Ok run_result) in
    (match result, reply_request, ctx.Keeper_attempt_context.on_reply_request with
     | Ok _, Some { node_id; provider_turn; wire }, Some observe ->
       observe ~node_id ~provider_turn ~wire
     | Ok _, None, _ | Ok _, Some _, None | Error _, _, _ -> ());
    result, checkpoint_after, None
;;

(* What the binding's own store knows of the attempt. The answer can take a
   read of the whole history. *)
let binding_reading (ctx : Keeper_attempt_context.try_provider_ctx) =
  match ctx.Keeper_attempt_context.turn.native_binding with
  | None -> Keeper_provider_attempt_effect.No_effect_observed
  | Some binding -> Keeper_direct_native_continuation.binding_effect_observation ~binding
;;

(* The binding is asked last, and only when what the attempt reported permits
   the resend. *)
let may_resend (ctx : Keeper_attempt_context.try_provider_ctx) what =
  let permits reading =
    Runtime_walk_laws.may_resend what
      { Runtime_walk_laws.callers_own_input =
          (match ctx.Keeper_attempt_context.request_input with
           | Keeper_turn_continuity.Sessionless _ -> true
           | Keeper_turn_continuity.Keeper_history _ -> false)
        (* No client keeps this conversation: every request carries it. *)
      ; goes_on = false
      ; step_saved =
          not (Keeper_checkpoint_progress.same_run_retry_allowed ctx.Keeper_attempt_context.turn.checkpoint_progress)
      ; reading
      }
  in
  permits (ctx.Keeper_attempt_context.effect_reading ()) && permits (binding_reading ctx)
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
    Keeper_client_tool_outbox.run_carrier_reprojection state.Keeper_attempt_state.retained_results
      ~then_:on_memory_capacity_refusal in
  match ctx.Keeper_attempt_context.request_input with
  | Keeper_turn_continuity.Sessionless _ ->
    run_try_provider_attempt ?continuation_checkpoint ~state ctx candidate
  | Keeper_turn_continuity.Keeper_history { continuity; _ } ->
  let checkpoint_after = ref None in
  let success_sample = ref None in
  let attempt_once () =
    let attempt_result, attempt_checkpoint_after, attempt_success_sample =
      run_try_provider_attempt ?continuation_checkpoint ~state ctx candidate
    in
    Keeper_size_refusal_ladder.settle_in_run_answer ctx ~state attempt_result;
    checkpoint_after := attempt_checkpoint_after;
    success_sample := attempt_success_sample;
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
    Keeper_refusal_compaction.settle_refusal_anchor ~history_front:ctx.Keeper_attempt_context.turn.history_front ~keeper_name:ctx.Keeper_attempt_context.turn.keeper_name
      ~committed:state.Keeper_attempt_state.compaction_anchor ~pending:state.Keeper_attempt_state.pending_anchor
  in
  (* The lane's own answer to a size refusal, which depends on where the
     range started; what is left after it is the current turn's demotion. *)
  let range_answer () =
    Keeper_size_refusal_ladder.turn_boundary_resend_sequence
      ~same_run_retry_authorized
      ~refused_range:rungs.Keeper_size_refusal_ladder.refused_range
      ~turn_start_front:rungs.Keeper_size_refusal_ladder.turn_start_front
      ~held_front:(fun () -> Keeper_turn_front.moved ctx.Keeper_attempt_context.turn.front)
      ~restore_front:(Keeper_turn_front.restore ctx.Keeper_attempt_context.turn.front)
      ~settle_anchor
      ~hold_front:(Keeper_turn_front.move_to ctx.Keeper_attempt_context.turn.front)
      ~on_turn_start:rungs.Keeper_size_refusal_ladder.on_turn_start
      ~attempt
      ()
  in
  let demotion_ladder () =
    Keeper_size_refusal_ladder.current_turn_demotion_sequence
      ~same_run_retry_authorized
      ~demotable:rungs.Keeper_size_refusal_ladder.demotable
      ~demote:rungs.Keeper_size_refusal_ladder.demote
      ~first:range_answer
      ~resend:attempt
      ()
  in
  let result =
    Keeper_size_refusal_ladder.this_turn_start_resend_sequence
      ~same_run_retry_authorized
      ~refused_first_atom:rungs.Keeper_size_refusal_ladder.refused_first_atom
      ~this_turn_front:rungs.Keeper_size_refusal_ladder.this_turn_front
      ~held_front:(fun () -> Keeper_turn_front.moved ctx.Keeper_attempt_context.turn.front)
      ~restore_front:(Keeper_turn_front.restore ctx.Keeper_attempt_context.turn.front)
      ~settle_anchor
      ~hold_front:(Keeper_turn_front.move_to ctx.Keeper_attempt_context.turn.front)
      ~on_this_turn_start:rungs.Keeper_size_refusal_ladder.on_this_turn_start
      ~first:demotion_ladder
      ~attempt
      ()
  in
  result, !checkpoint_after, !success_sample
;;

let connection_recovery_sequence ~same_run_retry_authorized ~on_reconnect
    ~reconnect ~attempt () =
  match attempt () with
  | (Ok _, _, _) as completed -> completed
  | (Error error, _, _) as failed ->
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

let run_try_provider_with_truncation_recovery
      ?on_reconnect_admission
      ?on_memory_capacity_refusal
      ?continuation_checkpoint
      (ctx : Keeper_attempt_context.try_provider_ctx)
      candidate
  =
  (* One state for the run, the continuation below included ([attempt_state]). *)
  let state = Keeper_attempt_state.new_attempt_state ctx in
  let answer_started = ref false in
  let attempt_ctx = {ctx with Keeper_attempt_context.on_event = Option.map (fun observe event ->
    if Agent_core.Types.sse_event_starts_answer event then answer_started := true;
    observe event) ctx.Keeper_attempt_context.on_event} in
  let attempt () =
    run_try_provider_with_history_recovery ~state ?on_memory_capacity_refusal
      ?continuation_checkpoint attempt_ctx candidate
  in
  let first_result, checkpoint_after, success_sample =
    match ctx.Keeper_attempt_context.runtime.execution with
    | Runtime_execution.Agent_core _ ->
      connection_recovery_sequence
        ~same_run_retry_authorized:(fun () ->
          not !answer_started && may_resend ctx Runtime_walk_laws.Same_request)
        ~on_reconnect:(fun kind ->
          Keeper_attempt_context.emit_runtime_manifest ctx ~status:"provider_connection_reconnect"
            ~decision:(`Assoc
              [ "network_error_kind", `String (Llm_provider.Http_error.network_error_kind_to_string kind)
              ; "connection_reuse", `String "disabled"
              ])
            Keeper_runtime_manifest.Provider_lane_resolved)
        ~reconnect:(fun () ->
          let admitted = match on_reconnect_admission with
            | None -> Ok ()
            | Some recheck -> recheck () in
          match admitted with
          | Ok () -> Llm_provider.Http_connection.with_new_connections attempt
          | Error error -> Error error,None,None)
        ~attempt ()
    | Runtime_execution.Codex_app_server _
    | Runtime_execution.Claude_code _
    | Runtime_execution.Acp _ -> attempt ()
  in
  let thinking_can_be_disabled = Keeper_truncation_recovery.retry_without_thinking_admitted candidate in
  match
    Keeper_truncation_recovery.truncation_recovery
      ~enable_thinking:ctx.Keeper_attempt_context.enable_thinking
      ~thinking_can_be_disabled
      ~result:first_result
      ~checkpoint:checkpoint_after
  with
  | Keeper_truncation_recovery.Recovery_not_applicable -> first_result, checkpoint_after, success_sample
  (* Asked last: the answer can take a read of the whole history. *)
  | (Keeper_truncation_recovery.Retry_without_thinking _ | Keeper_truncation_recovery.Drop_rejected_response _)
    when not (Keeper_provider_attempt_effect.allows_same_turn_retry (binding_reading ctx)) ->
    first_result, checkpoint_after, success_sample
  | Keeper_truncation_recovery.Retry_without_thinking continuation_checkpoint ->
    let cut = match ctx.Keeper_attempt_context.turn.native_binding with
      | None -> Ok None
      | Some binding ->
        Keeper_direct_native_continuation.authorize_incomplete_response_cut
          ~binding ~front:ctx.Keeper_attempt_context.turn.history_front ~checkpoint:continuation_checkpoint ()
        |> Result.map Option.some in
    (match cut with
     | Error detail ->
       Log.Keeper.warn ~keeper_name:ctx.Keeper_attempt_context.turn.keeper_name
         "the answer cut at max_tokens is not asked again without thinking: %s" detail;
       first_result, checkpoint_after, success_sample
     | Ok native_retired_history_cut ->
    Keeper_attempt_context.emit_runtime_manifest ctx
      ~status:"max_tokens_continuation"
      ~decision:
        (`Assoc
          [ "continuation", `String "post_tool_checkpoint"
          ; "thinking", `String "disabled"
          ])
      Keeper_runtime_manifest.Provider_lane_resolved;
    run_try_provider_attempt ~state
      ~continuation_checkpoint
      { ctx with Keeper_attempt_context.enable_thinking = Some false; preserve_thinking = Some false;
                 native_retired_history_cut }
      (Keeper_truncation_recovery.candidate_without_reasoning_effort candidate))
  | Keeper_truncation_recovery.Drop_rejected_response cut ->
    let persisted =
      Keeper_truncation_recovery.persist_dropped_response
        ~checkpoint_sink:ctx.Keeper_attempt_context.checkpoint_sink
        ~now:(Unix.gettimeofday ())
        cut
    in
    (match persisted with
     | Ok () -> ()
     | Error reason ->
       Log.Keeper.warn
         ~keeper_name:ctx.Keeper_attempt_context.turn.keeper_name
         "rejected response could not be dropped from the checkpoint and returns as \
          input next turn: %s"
         reason);
    Keeper_attempt_context.emit_runtime_manifest ctx
      ~status:"max_tokens_rejected_response_dropped"
      ~decision:
        (`Assoc
          ([ "continuation", `String "none"
           ; ( "thinking"
             , `String
                 (if thinking_can_be_disabled
                  then "already_disabled"
                  else "cannot_be_disabled") )
           ; ( "checkpoint_write"
             , `String
                 (match persisted with
                  | Ok () -> "installed"
                  | Error _ -> "refused") )
           ]
           @
           match persisted with
           | Ok () -> []
           | Error reason -> [ "refusal", `String reason ]))
      Keeper_runtime_manifest.Provider_lane_resolved;
    first_result, Some cut, success_sample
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
