(** Agent implementation using Eio structured concurrency.

    Supports hooks, context, and content validators as optional features.

    Lifecycle logic lives in {!Agent_lifecycle}, checkpoint logic in
    {!Agent_checkpoint}.  Sync and streaming turns share a single
    {!run_turn_core} with an [api_strategy] parameter. *)

module Retry = Llm_provider.Retry
open Types
include Agent_types
open Agent_trace
open Agent_run_loop_support

let _log = Log.create ~module_name:"agent" ()

(* ── Unified turn execution (delegated to Pipeline) ──────────── *)

type api_strategy = Pipeline.api_strategy =
  | Sync
  | Stream of
      { on_event : Types.sse_event -> unit
      ; on_telemetry : (Llm_provider.Telemetry_event.t -> unit) option
      }

type detailed_error = Provider_failure_attribution.detailed_error =
  { error : Error.t
  ; provider_failure : Provider_failure_attribution.t option
  }

let detailed_error_of_core_error = Provider_failure_attribution.of_core_error

type execution_runtime = Agent_execution_runner.runtime
type execution_store = Agent_execution_runner.store
type execution_locator = Agent_execution_runner.locator

type execution_resume = Agent_execution_runner.resume =
  | Resume_writer_exit_unproven of execution_locator
  | Resume_after_writer_exit of execution_locator

type execution_terminal_outcome = Agent_execution_runner.terminal_outcome =
  | Terminal_succeeded
  | Terminal_failed
  | Terminal_cancelled

type execution_operator_repair_reason = Agent_execution_runner.operator_repair_reason =
  | Effect_outcome_unknown

type execution_recovery_action = Agent_execution_runner.recovery_action =
  | Retire
  | Operator_repair_required of execution_operator_repair_reason

type execution_terminal_disposition = Agent_execution_runner.terminal_disposition =
  { outcome : execution_terminal_outcome
  ; recovery : execution_recovery_action
  }

type execution_terminal_evidence =
  { disposition : execution_terminal_disposition
  ; has_tool_attempts : bool
  ; settled_tool_results : Llm_provider.Types.content_block list
  }

type execution_observation =
  | Execution_awaiting
  | Execution_owner_lost of execution_recovery_action
  | Execution_terminal of execution_terminal_evidence

module Execution_projection = Agent_execution_projection

let create_execution_runtime = Agent_execution_runner.create_runtime
let execution_store = Agent_execution_runner.store
let execution_locator_to_yojson = Agent_execution_runner.locator_to_yojson
let execution_locator_of_yojson = Agent_execution_runner.locator_of_yojson

let open_execution_projection ~runtime ~dir locator =
  Execution_projection.open_durable
    ~codec:(Agent_execution_runner.runtime_codec runtime)
    ~dir
    ~locator_run_id:(Agent_execution_runner.locator_run_id locator)
    ()
;;

let execution_terminal_evidence (terminal, (evidence : Execution_agent_scope.recovery_evidence)) =
    let outcome = match terminal with
      | Execution_event.Succeeded -> Terminal_succeeded
      | Execution_event.Failed _ -> Terminal_failed
      | Execution_event.Cancelled _ -> Terminal_cancelled in
    {disposition={outcome; recovery=evidence.recovery};
     has_tool_attempts=evidence.has_tool_attempts;
     settled_tool_results=evidence.settled_tool_results}
;;

let read_execution_terminal projection =
  Execution_projection.terminal_recovery projection
  |> Result.map (Option.map execution_terminal_evidence)
;;

let observe_execution projection =
  Execution_projection.observe_ownership projection
  |> Result.map (function
    | Execution_projection.Owner_awaiting -> Execution_awaiting
    | Owner_lost evidence -> Execution_owner_lost evidence.recovery
    | Terminal_observed (terminal, evidence) ->
      Execution_terminal (execution_terminal_evidence (terminal, evidence)))
;;

type uncollected_turn_retirement =
  | Not_uncollected
  | Retired of execution_terminal_evidence

type uncollected_turn_error = Agent_uncollected_turn.error

let uncollected_turn_error_to_string = Agent_uncollected_turn.error_to_string

let retire_uncollected_turn ~runtime ~dir locator ~agent_name ~checkpoint_turn_count =
  Agent_uncollected_turn.retire
    ~codec:(Agent_execution_runner.runtime_codec runtime)
    ~dir
    (Agent_execution_runner.locator_scope locator)
    ~agent_name
    ~checkpoint_turn_count
  |> Result.map (function
    | Agent_uncollected_turn.Not_uncollected -> Not_uncollected
    | Agent_uncollected_turn.Retired (terminal, evidence) ->
      Retired (execution_terminal_evidence (terminal, evidence)))
;;

(* The operator-facing record of an admitted source change. Restore and
   dispatch both write it from the typed value their admission returned, so
   the record names each excluded message instead of counting them. *)
let record_reasoning_replay_exclusion exclusion =
  Log.info _log "reasoning replay exclusion admitted locally"
    [ Log.J
        ( "reasoning_replay_exclusion"
        , Llm_provider.Reasoning_history_projection.replay_exclusion_to_json exclusion )
    ]
;;

let project_detailed_error result =
  Result.map_error (fun detailed -> detailed.error) result
;;

(** Run a single turn via the 6-stage pipeline, converting [Pipeline.turn_outcome]
    to the polymorphic variant interface expected by [run_loop] and the public API. *)
let run_turn_core_detailed
      ?allow_model_retry
      ?model_retry_failover
      ?on_model_retry_attempt
      ~sw
      ?clock
      ~api_strategy
      ?raw_trace_run
      ?before_tool_execution
      ~frontier
      agent
  =
  let provider_failure = ref None in
  Tracing.with_span
    agent.options.tracer
    { kind = Agent_run
    ; name = "agent_turn"
    ; agent_name = agent.state.config.name
    ; turn = Pipeline.turn_frontier_ordinal frontier
    ; extra = []
    ; links =
        (match agent.options.trace_link with
         | Some (tid, sid) -> [ tid, sid ]
         | None -> [])
    }
    (fun _tracer ->
       let api_strat =
         match api_strategy with
         | Sync -> Pipeline.Sync
         | Stream { on_event; on_telemetry } -> Pipeline.Stream { on_event; on_telemetry }
       in
       match
         Pipeline.run_turn
           ~sw
           ?clock
           ~api_strategy:api_strat
           ?allow_model_retry
           ?model_retry_failover
           ?on_model_retry_attempt
           ?raw_trace_run
           ?before_tool_execution
           ~on_provider_failure:(fun attribution -> provider_failure := attribution)
           ~on_reasoning_replay_exclusion:record_reasoning_replay_exclusion
           ~frontier
           agent
       with
       | Ok (Pipeline.Complete response) -> Ok (`Complete response)
       | Ok (Pipeline.ToolsExecuted checkpoint_stage) ->
         Ok (`ToolsExecuted checkpoint_stage)
       | Ok (Pipeline.TerminalToolCompleted completion) ->
         Ok (`TerminalToolCompleted completion)
       | Error error -> Error { error; provider_failure = !provider_failure })
;;

(* Original run_turn_core implementation removed — now in Pipeline.run_turn.
   See git history for the previous 240-line monolithic version. *)

let provide_input agent pending response =
  Agent_elicitation.apply_response ~metadata:[] agent pending response
;;

(* ── Unified run loop ────────────────────────────────────────── *)

let base_messages = Agent_input.base_messages
let trace_prompt_of_blocks = Agent_input.trace_prompt_of_blocks
let validate_user_input_blocks = Agent_input.validate_user_input_blocks
let append_user_input = Agent_input.append_user_input
let validate_user_input_metadata = Agent_input.validate_user_input_metadata

let validate_user_input ~input_metadata user_blocks =
  Result.bind (validate_user_input_blocks user_blocks) (fun () ->
    validate_user_input_metadata input_metadata)
;;
let resume_user_input = Agent_input.resume_user_input

(** Per-turn timing observability helper. Emits one structured record
    per turn so operators diagnosing wall-clock timeouts can see
    whether time was spent on many moderate turns or a single
    slow one.  Goes through {!Log.info} rather than [Printf.eprintf]
    so [ppx_inline_test] does not capture the line as an unexpected
    stderr diff (raw eprintf during tests makes CI fail even when every
    test asserts green; see #799).  When no sink is registered the
    enabled emit attempt is counted by {!Log.dropped_without_sink_count}
    and dropped without allocating a record, so hosts can detect missing
    telemetry wiring without forcing stderr output. Disabled records below
    the global log level are filtered before this counter is considered. *)
let run_loop_turns_detailed
      ~sw
      ?clock
      ~api_strategy
      ?on_yield
      ?on_resume
      ?raw_trace_run
      agent
  =
  let yield_enabled = agent.state.config.yield_on_tool in
  let run_start = Unix.gettimeofday () in
  (* Rounds the model has continued after executing tools. The loop used to
     recurse on [`ToolsExecuted] without counting, so a run ended by exhausting
     wall clock or context rather than by any bound the config declared. When a
     ceiling is declared, exceeding it fails the run with a typed error instead
     of returning the last response as if the model had finished: a truncated
     run that reads as a completed one is the worse outcome. [None] keeps the
     old unbounded behaviour. *)
  let tool_rounds = ref 0 in
  let rec loop lease =
    let lease = acquire_provider_lease ~yield_enabled ~on_resume lease in
    let release = plan_provider_lease_release ~yield_enabled ~on_yield lease in
    match Pipeline.resolve_turn_frontier agent with
    | Error error -> Error (detailed_error_of_core_error error)
    | Ok frontier ->
      let turn_index = Pipeline.turn_frontier_ordinal frontier in
      let turn_start = Unix.gettimeofday () in
      let result =
        run_turn_core_detailed
          ~sw
          ?clock
          ~api_strategy
          ?raw_trace_run
          ?before_tool_execution:release.before_tool_execution
          ~frontier
          agent
      in
      (match result with
      | Error e ->
        log_turn
          ~run_start
          ~turn_start
          ~turn_index
          ~model:agent.state.config.model
          ~stop:("error:" ^ Error.to_string e.error);
        Error e
      | Ok (`Complete response) ->
        log_turn
          ~run_start
          ~turn_start
          ~turn_index
          ~model:response.model
          ~stop:(Types.stop_reason_to_string response.stop_reason);
        Ok response
      | Ok (`ToolsExecuted _) ->
        incr tool_rounds;
        log_tool_round
          ~run_start
          ~turn_start
          ~turn_index
          ~model:agent.state.config.model
          ~rounds:!tool_rounds
          ~ceiling:agent.state.config.max_tool_rounds;
        (match agent.state.config.max_tool_rounds with
         | Some limit when !tool_rounds >= limit ->
           log_tool_round_ceiling_reached
             ~turn_index
             ~model:agent.state.config.model
             ~rounds:!tool_rounds
             ~limit;
           Error
             (detailed_error_of_core_error
                (Error.Agent (Error.ToolRoundLimitExceeded { rounds = !tool_rounds; limit })))
         | Some _ | None -> loop (release.after ()))
      | Ok (`TerminalToolCompleted completion) ->
        log_turn
          ~run_start
          ~turn_start
          ~turn_index
          ~model:completion.response.model
          ~stop:"terminal_tool_completed";
        Ok completion.response)
  in
  loop Held
;;

let ambient_execution_scope_factory agent =
  Execution_context.child_scope_factory ()
  |> Option.map (fun start_child () -> start_child ~agent_name:agent.state.config.name)
;;

let run_with_execution_scope ~sw ?execution_store agent run =
  let execution_scope_factory = ambient_execution_scope_factory agent in
  match execution_store, execution_scope_factory with
  | None, None -> run ~sw
  | Some store, None ->
    Agent_execution_runner.with_store store agent (fun ~sw _execution_scope -> run ~sw)
  | None, Some start_scope ->
    (match start_scope () with
     | Error error ->
       Error
         (detailed_error_of_core_error
            (Error.Internal
               ("durable child scope: " ^ Execution_agent_scope.error_to_string error)))
     | Ok execution_scope ->
       Agent_execution_runner.with_scope ~event_bus:agent.options.event_bus execution_scope (fun () -> run ~sw))
  | Some _, Some _ ->
    Error
      (detailed_error_of_core_error
         (Error.Internal "execution store and child scope factory are mutually exclusive"))
;;

let run_loop_detailed
      ~sw
      ?clock
      ~api_strategy
      ?on_yield
      ?on_resume
      ?execution_store
      ~input_metadata
      agent
      user_blocks
  =
  let open Result_syntax in
  let resuming =
    match execution_store with
    | Some store -> Agent_execution_runner.is_resume store
    | None -> false
  in
  let* user_blocks =
    if resuming
    then
      resume_user_input agent user_blocks |> Result.map_error detailed_error_of_core_error
    else Ok (append_user_input agent ~metadata:input_metadata user_blocks)
  in
  let trace_prompt = trace_prompt_of_blocks user_blocks in
  with_raw_trace_run_result
    ~error_to_string:(fun detailed -> Error.to_string detailed.error)
    agent
    trace_prompt
  @@ fun raw_trace_run ->
  let run ~sw =
    run_loop_turns_detailed
      ~sw
      ?clock
      ~api_strategy
      ?on_yield
      ?on_resume
      ?raw_trace_run
      agent
  in
  run_with_execution_scope ~sw ?execution_store agent run
;;

(* Start periodic callback fibers, return a stop function *)
let start_periodic_callbacks ~sw ?clock (cbs : periodic_callback list) =
  match clock with
  | None -> fun () -> ()
  | Some clock ->
    let stops =
      List.map
        (fun cb ->
           let stop_p, stop_r = Eio.Promise.create () in
           Eio.Fiber.fork ~sw (fun () ->
             let rec tick () =
               if not (Eio.Promise.is_resolved stop_p)
               then (
                 match
                   Eio.Fiber.first
                     (fun () ->
                        Eio.Time.sleep clock cb.interval_sec;
                        `Tick)
                     (fun () ->
                        Eio.Promise.await stop_p;
                        `Stopped)
                 with
                 | `Stopped -> ()
                 | `Tick ->
                   if not (Eio.Promise.is_resolved stop_p)
                   then (
                     try cb.callback () with
                     | (Eio.Cancel.Cancelled _ | Out_of_memory | Stack_overflow | Sys.Break)
                       as ex -> raise ex
                     | exn ->
                       Log.warn
                         _log
                         "periodic callback raised"
                         [ Log.S ("error", Printexc.to_string exn) ]);
                   tick ())
             in
             try tick () with
             | (Eio.Cancel.Cancelled _ | Out_of_memory | Stack_overflow | Sys.Break) as ex
               -> raise ex
             | exn ->
               Log.warn
                 _log
                 "periodic tick crashed"
                 [ Log.S ("error", Printexc.to_string exn) ]);
           fun () ->
             if not (Eio.Promise.is_resolved stop_p) then Eio.Promise.resolve stop_r ())
        cbs
    in
    fun () -> List.iter (fun stop -> stop ()) stops
;;

let stop_once stop =
  let stopped = Atomic.make false in
  fun () -> if Atomic.compare_and_set stopped false true then stop ()
;;

let with_periodic_callbacks ~sw ?clock agent f =
  match agent.options.periodic_callbacks with
  | [] -> f ~sw
  | callbacks ->
    Eio.Switch.run
    @@ fun callback_sw ->
    let stop = start_periodic_callbacks ~sw:callback_sw ?clock callbacks |> stop_once in
    (match f ~sw with
     | result ->
       stop ();
       result
     | exception exn ->
       stop ();
       raise exn)
;;

let lifecycle_outcome_of_error error =
  match error with
  | Error.Agent (Error.InputRequired request) ->
    Agent_lifecycle_events.Input_required request
  | ( Error.Agent
        ( Error.UnrecognizedStopReason _
        | Error.ToolRoundLimitExceeded _
        | Error.HookExecutionFailed _
        | Error.TerminalToolEffectFailed _
        | Error.TerminalToolDurabilityFailed _ )
    | Error.Api _
    | Error.Provider _
    | Error.Mcp _
    | Error.Config _
    | Error.Serialization _
    | Error.Io _
    | Error.Orchestration _
    | Error.Media _
    | Error.Internal _
    | Error.Internal_carried _ ) as error -> Agent_lifecycle_events.Failed error
;;

let with_classified_run_lifecycle_events agent ~classify_success f =
  let observe current_run_id run =
    Agent_lifecycle_events.with_run_lifecycle_events
      ~event_bus:agent.options.event_bus
      ~agent_name:agent.state.config.name
      ~raw_trace:agent.options.raw_trace
      ~current_run_id
      ~classify:(function
        | Ok success -> classify_success success
        | Error detailed ->
          lifecycle_outcome_of_error detailed.Provider_failure_attribution.error)
      run
  in
  Agent_invocation.with_scope agent
    ~busy:(fun () ->
      observe (fun () -> None) (fun () ->
        Error (detailed_error_of_core_error
          (Error.Config (Error.InvalidConfig
            { field = "agent"; detail = "this agent already has an active execution" })))))
    (fun current_run_id -> observe current_run_id f)
;;

let with_run_lifecycle_events agent f =
  with_classified_run_lifecycle_events
    agent
    ~classify_success:(fun response -> Agent_lifecycle_events.Completed response)
    f
;;

let run_blocks_detailed
      ~sw
      ?clock
      ?on_yield
      ?on_resume
      ?execution_store
      ?(input_metadata = [])
      agent
      user_blocks
  =
  with_run_lifecycle_events agent (fun () ->
    match validate_user_input ~input_metadata user_blocks with
    | Error error -> Error (detailed_error_of_core_error error)
    | Ok () ->
      (match Agent_lifecycle_events.validate_run_callbacks ~on_yield ~on_resume with
       | Error error -> Error (detailed_error_of_core_error error)
       | Ok () ->
         with_periodic_callbacks ~sw ?clock agent (fun ~sw ->
           run_loop_detailed
             ~sw
             ?clock
             ~api_strategy:Sync
             ?on_yield
             ?on_resume
             ?execution_store
             ~input_metadata
             agent
             user_blocks)))
;;

let run_blocks ~sw ?clock ?on_yield ?on_resume ?execution_store ?input_metadata agent
  user_blocks =
  run_blocks_detailed ~sw ?clock ?on_yield ?on_resume ?execution_store ?input_metadata
    agent user_blocks
  |> project_detailed_error
;;

let run_detailed ~sw ?clock ?on_yield ?on_resume ?execution_store agent user_prompt =
  run_blocks_detailed
    ~sw
    ?clock
    ?on_yield
    ?on_resume
    ?execution_store
    agent
    [ Text user_prompt ]
;;

let run ~sw ?clock ?on_yield ?on_resume ?execution_store agent user_prompt =
  run_detailed ~sw ?clock ?on_yield ?on_resume ?execution_store agent user_prompt
  |> project_detailed_error
;;

let run_stream_blocks_detailed
      ~sw
      ?clock
      ~on_event
      ?on_yield
      ?on_resume
      ?execution_store
      ?(input_metadata = [])
      agent
      user_blocks
  =
  with_run_lifecycle_events agent (fun () ->
    match validate_user_input ~input_metadata user_blocks with
    | Error error -> Error (detailed_error_of_core_error error)
    | Ok () ->
      (match Agent_lifecycle_events.validate_run_callbacks ~on_yield ~on_resume with
       | Error error -> Error (detailed_error_of_core_error error)
       | Ok () ->
         let on_telemetry =
           Option.map
             (fun bus -> Telemetry_bus.publish (Telemetry_bus.of_event_bus bus))
             agent.options.event_bus
         in
         with_periodic_callbacks ~sw ?clock agent (fun ~sw ->
           run_loop_detailed
             ~sw
             ?clock
             ~api_strategy:(Stream { on_event; on_telemetry })
             ?on_yield
             ?on_resume
             ?execution_store
             ~input_metadata
             agent
             user_blocks)))
;;

let run_stream_blocks
      ~sw
      ?clock
      ~on_event
      ?on_yield
      ?on_resume
      ?execution_store
      ?input_metadata
      agent
      user_blocks
  =
  run_stream_blocks_detailed
    ~sw
    ?clock
    ~on_event
    ?on_yield
    ?on_resume
    ?execution_store
    ?input_metadata
    agent
    user_blocks
  |> project_detailed_error
;;

let run_stream_detailed
      ~sw
      ?clock
      ~on_event
      ?on_yield
      ?on_resume
      ?execution_store
      agent
      user_prompt
  =
  run_stream_blocks_detailed
    ~sw
    ?clock
    ~on_event
    ?on_yield
    ?on_resume
    ?execution_store
    agent
    [ Text user_prompt ]
;;

let run_stream
      ~sw
      ?clock
      ~on_event
      ?on_yield
      ?on_resume
      ?execution_store
      agent
      user_prompt
  =
  run_stream_detailed
    ~sw
    ?clock
    ~on_event
    ?on_yield
    ?on_resume
    ?execution_store
    agent
    user_prompt
  |> project_detailed_error
;;

let validate_handoff_targets agent (targets : Handoff.handoff_target list) =
  let rec loop seen (remaining : Handoff.handoff_target list) =
    match remaining with
    | [] -> Ok ()
    | (target : Handoff.handoff_target) :: rest ->
      if target.name = ""
      then
        Error
          (Error.Config
             (Error.InvalidConfig
                { field = "handoff targets"; detail = "target name must not be empty" }))
      else if List.mem target.name seen
      then
        Error
          (Error.Config
             (Error.InvalidConfig
                { field = "handoff targets"
                ; detail = Printf.sprintf "duplicate target name: %s" target.name
                }))
      else if Tool_set.mem target.name agent.tools
      then
        Error
          (Error.Config
             (Error.InvalidConfig
                { field = "handoff targets"
                ; detail =
                    Printf.sprintf
                      "target name conflicts with an existing tool: %s"
                      target.name
                }))
      else loop (target.name :: seen) rest
  in
  loop [] targets
;;

let publish_handoff_requested agent (target : Handoff.handoff_target) prompt =
  match agent.options.event_bus with
  | None -> None
  | Some bus ->
    let run_id = Event_bus.fresh_id () in
    (try
       Event_bus.publish
         bus
         (Event_bus.mk_event
            ~run_id
            (HandoffRequested
               { from_agent = agent.state.config.name
               ; to_agent = target.name
               ; reason = prompt
               }))
     with
     | exn ->
       Llm_provider.Reserved_exn.reraise_if_reserved exn;
       Log.warn
         _log
         "Event_bus.publish failed (HandoffRequested)"
         [ Log.S ("error", Printexc.to_string exn) ]);
    Some run_id
;;

let publish_handoff_completed agent (target : Handoff.handoff_target) ~caused_by ~elapsed =
  match agent.options.event_bus with
  | None -> ()
  | Some bus ->
    (try
       Event_bus.publish
         bus
         (Event_bus.mk_event
            ?caused_by
            (HandoffCompleted
               { from_agent = agent.state.config.name; to_agent = target.name; elapsed }))
     with
     | exn ->
       Llm_provider.Reserved_exn.reraise_if_reserved exn;
       Log.warn
         _log
         "Event_bus.publish failed (HandoffCompleted)"
         [ Log.S ("error", Printexc.to_string exn) ])
;;

let run_handoff_target ~sw ?clock agent (target : Handoff.handoff_target) prompt =
  let caused_by = publish_handoff_requested agent target prompt in
  let started_at = Unix.gettimeofday () in
  let sub =
    create
      ~net:agent.net
      ~media_store:agent.media_store
      ~config:target.config
      ~tools:target.tools
      ~context_fit_admission:agent.context_fit_admission
      ?model_input_projection:agent.model_input_projection
      ?pre_dispatch_serialization_observer:agent.pre_dispatch_serialization_observer
      ?serialization_executor:agent.serialization_executor
      ~options:
        { default_options with
          transport = agent.options.transport
        ; provider_config = agent.options.provider_config
        }
      ()
  in
  let result = run ~sw ?clock sub prompt in
  publish_handoff_completed
    agent
    target
    ~caused_by
    ~elapsed:(Unix.gettimeofday () -. started_at);
  match result with
  | Ok response ->
    Ok { Types.content = Types.visible_text_of_response response; content_blocks = None; _meta = None }
  | Error error ->
    Error
      { message =
          Printf.sprintf "Handoff to %s failed: %s" target.name (Error.to_string error)
      ; recoverable = false
      ; error_class = Some Unknown
      }
;;

let run_with_handoffs_blocks_detailed
      ~sw
      ?clock
      ?execution_store
      agent
      ~targets
      user_blocks
  =
  match validate_user_input_blocks user_blocks with
  | Error error -> Error (detailed_error_of_core_error error)
  | Ok () ->
    (match validate_handoff_targets agent targets with
     | Error error -> Error (detailed_error_of_core_error error)
     | Ok () ->
       let handoff_tools =
         List.map
           (fun target ->
              Handoff.make_handoff_tool
                ~delegate:(run_handoff_target ~sw ?clock agent target)
                target)
           targets
       in
       let all_tools = Tool_set.merge agent.tools (Tool_set.of_list handoff_tools) in
       let agent_with_handoffs = { agent with tools = all_tools } in
       run_blocks_detailed ~sw ?clock ?execution_store agent_with_handoffs user_blocks)
;;

let run_with_handoffs_detailed ~sw ?clock ?execution_store agent ~targets user_prompt =
  run_with_handoffs_blocks_detailed
    ~sw
    ?clock
    ?execution_store
    agent
    ~targets
    [ Text user_prompt ]
;;

let run_with_handoffs ~sw ?clock ?execution_store agent ~targets user_prompt =
  run_with_handoffs_detailed ~sw ?clock ?execution_store agent ~targets user_prompt
  |> project_detailed_error
;;

let run_with_handoffs_blocks ~sw ?clock ?execution_store agent ~targets user_blocks =
  run_with_handoffs_blocks_detailed ~sw ?clock ?execution_store agent ~targets user_blocks
  |> project_detailed_error
;;

let resume
      ~net
      ~media_store
      ~(checkpoint : Checkpoint.t)
      ?(tools = [])
      ?context
      ?(options = default_options)
      ?(context_fit_admission = Body_only)
      ?model_input_projection
      ?pre_dispatch_serialization_observer
      ?serialization_executor
      ?checkpoint_sink
      ?config
      ()
  =
  let open Result.Syntax in
  let* { Agent_checkpoint.state; context = ctx; provider_config; binding_disposition } =
    Agent_checkpoint.build_resume ~checkpoint ~eio_context:true ?config
      ~source_change_policy:options.reasoning_source_change
      ?provider_config:options.provider_config ?context ()
  in
  Log.debug _log "checkpoint resume admitted"
    [Log.S ("binding_disposition", Agent_checkpoint.binding_disposition_to_string binding_disposition)];
  let eager_tools =
    Tool_set.of_list
      (List.filter
         (fun (tool : Tool.t) ->
            not
              (List.exists
                 (fun (deferred : Tool.t) -> String.equal tool.schema.name deferred.schema.name)
                 options.deferred_tools))
         tools)
  in
  (match binding_disposition with
   | Agent_checkpoint.Rebound_pending_dispatch exclusion ->
     record_reasoning_replay_exclusion exclusion
   | Unconfigured_target | Unrecorded_producer | Identical_source
   | Declared_endpoint_rotation | Rebound_without_replay_loss
   | Replay_disabled_by_caller -> ());
  Ok { mu = Eio.Mutex.create ()
  ; invocation = Atomic.make None
  ; state
  ; lifecycle = None
  ; pending_input = checkpoint.pending_input
  ; tools = Tool_set.of_list tools
  ; eager_tools
  ; net
  ; context = ctx
  ; options = {options with provider_config}
  ; media_store
  ; context_fit_admission
  ; model_input_projection
  ; pre_dispatch_serialization_observer
  ; serialization_executor
  ; checkpoint_sink
  }
;;

let checkpoint ?(session_id = "") ?working_context agent =
  let state, pending_input = Eio.Mutex.use_ro agent.mu (fun () ->
    agent.state, agent.pending_input) in
  Agent_checkpoint.build_checkpoint
    ~session_id
    ?working_context
    ~pending_input
    ~state
    ~tools:agent.tools
    ~context:agent.context
    ()
;;

module Advanced = struct
  type model_retry_failover = Pipeline.model_retry_failover =
    { active_provider : unit -> Llm_provider.Provider_config.t option
    ; next_provider : current:Llm_provider.Provider_config.t ->
        messages:Llm_provider.Types.message list -> tool_names:string list ->
        Llm_provider.Provider_config.t option
    ; select_provider : Llm_provider.Provider_config.t -> unit
    }

  type tool_boundary =
    { turn : int
    ; checkpoint_stage : checkpoint_stage
    }

  type boundary_decision =
    | Continue
    | Yield

  type yielded =
    { turn : int
    ; provider_turn_ordinal : int
    ; checkpoint_stage : checkpoint_stage
    ; checkpoint : Checkpoint.t
    }

  type terminal_tool_completed =
    { turn : int
    ; provider_turn_ordinal : int
    ; receipt : Terminal_tool_receipt.t
    ; checkpoint : Checkpoint.t
    }

  type completed =
    { response : Types.api_response
    ; provider_turn_ordinal : int
    }

  type run_outcome =
    | Completed of completed
    | Yielded of yielded
    | Terminal_tool_completed of terminal_tool_completed

  let raw_trace_yield_stop_reason = "cooperative_tool_boundary_yield"

  let completed_tool_boundary agent checkpoint_stage =
    { turn = agent.state.turn_count; checkpoint_stage }
  ;;

  let classify_trace_success = function
    | Completed { response; _ } ->
      Run_completed
        { final_text = final_text_of_response response
        ; stop_reason = Some (Types.show_stop_reason response.stop_reason)
        }
    | Yielded _ -> Run_yielded { stop_reason = raw_trace_yield_stop_reason }
    | Terminal_tool_completed completion ->
      Run_completed
        { final_text = final_text_of_response completion.receipt.response
        ; stop_reason = Some "terminal_tool_completed"
        }
  ;;

  let run_loop_turns_detailed
        ?allow_model_retry
        ?model_retry_failover
        ?on_model_retry_attempt
        ~sw
        ?clock
        ~api_strategy
        ?on_yield
        ?on_resume
        ?raw_trace_run
        ~on_tool_boundary
        agent
    =
    let yield_enabled = agent.state.config.yield_on_tool in
    let run_start = Unix.gettimeofday () in
    let tool_rounds = ref 0 in
    let rec loop lease =
      let lease = acquire_provider_lease ~yield_enabled ~on_resume lease in
      let release = plan_provider_lease_release ~yield_enabled ~on_yield lease in
      match Pipeline.resolve_turn_frontier agent with
      | Error error -> Error (detailed_error_of_core_error error)
      | Ok frontier ->
        let turn_index = Pipeline.turn_frontier_ordinal frontier in
        let turn_start = Unix.gettimeofday () in
        (match
          run_turn_core_detailed
            ~sw
            ?clock
            ~api_strategy
            ?raw_trace_run
            ?before_tool_execution:release.before_tool_execution
            ?allow_model_retry:(if !tool_rounds > 0 then allow_model_retry else None)
            ?model_retry_failover
            ?on_model_retry_attempt
            ~frontier
            agent
        with
        | Error error ->
          log_turn
            ~run_start
            ~turn_start
            ~turn_index
            ~model:agent.state.config.model
            ~stop:("error:" ^ Error.to_string error.error);
          Error error
        | Ok (`Complete response) ->
          log_turn
            ~run_start
            ~turn_start
            ~turn_index
            ~model:response.model
            ~stop:(Types.stop_reason_to_string response.stop_reason);
          Ok (Completed { response; provider_turn_ordinal = turn_index })
        | Ok (`ToolsExecuted checkpoint_stage) ->
          incr tool_rounds;
          log_tool_round
            ~run_start
            ~turn_start
            ~turn_index
            ~model:agent.state.config.model
            ~rounds:!tool_rounds
            ~ceiling:agent.state.config.max_tool_rounds;
          let boundary = completed_tool_boundary agent checkpoint_stage in
          (match on_tool_boundary boundary with
           | Continue ->
             (match agent.state.config.max_tool_rounds with
              | Some limit when !tool_rounds >= limit ->
                log_tool_round_ceiling_reached
                  ~turn_index
                  ~model:agent.state.config.model
                  ~rounds:!tool_rounds
                  ~limit;
                Error
                  (detailed_error_of_core_error
                     (Error.Agent
                        (Error.ToolRoundLimitExceeded { rounds = !tool_rounds; limit })))
              | Some _ | None -> loop (release.after ()))
           | Yield ->
             let checkpoint = checkpoint agent in
             Ok
               (Yielded
                  { turn = boundary.turn
                  ; provider_turn_ordinal = turn_index
                  ; checkpoint_stage = boundary.checkpoint_stage
                  ; checkpoint
                  }))
        | Ok (`TerminalToolCompleted receipt) ->
          log_turn
            ~run_start
            ~turn_start
            ~turn_index
            ~model:receipt.response.model
            ~stop:"terminal_tool_completed";
          Ok
            (Terminal_tool_completed
               { turn = agent.state.turn_count
               ; provider_turn_ordinal = turn_index
               ; receipt
               ; checkpoint = checkpoint agent }))
    in
    loop Held
  ;;

  let run_loop_detailed
        ?allow_model_retry
        ?model_retry_failover
        ?on_model_retry_attempt
        ~sw
        ?clock
        ~api_strategy
        ?on_yield
        ?on_resume
        ?execution_store
        ~on_tool_boundary
        ~input_metadata
        agent
        user_blocks
    =
    let open Result_syntax in
    let resuming =
      match execution_store with
      | Some store -> Agent_execution_runner.is_resume store
      | None -> false
    in
    let* user_blocks =
      if resuming
      then
        resume_user_input agent user_blocks
        |> Result.map_error detailed_error_of_core_error
      else Ok (append_user_input agent ~metadata:input_metadata user_blocks)
    in
    let trace_prompt = trace_prompt_of_blocks user_blocks in
    with_raw_trace_run_classified_result
      ~error_to_string:(fun detailed -> Error.to_string detailed.error)
      ~classify_success:classify_trace_success
      agent
      trace_prompt
    @@ fun raw_trace_run ->
    let run ~sw =
      run_loop_turns_detailed
        ~sw
        ?clock
        ~api_strategy
        ?on_yield
        ?on_resume
        ?raw_trace_run
        ?allow_model_retry
        ?model_retry_failover
        ?on_model_retry_attempt
        ~on_tool_boundary
        agent
    in
    run_with_execution_scope ~sw ?execution_store agent run
  ;;

  let run_blocks_detailed
        ~sw
        ?clock
        ?on_yield
        ?on_resume
        ?execution_store
        ?(input_metadata = [])
        ?allow_model_retry
        ?model_retry_failover
        ?on_model_retry_attempt
        ~api_strategy
        ~on_tool_boundary
        agent
        user_blocks
    =
    with_classified_run_lifecycle_events
      agent
      ~classify_success:(function
        | Completed { response; _ } -> Agent_lifecycle_events.Completed response
        | Yielded { turn; _ } -> Agent_lifecycle_events.Yielded { turn }
        | Terminal_tool_completed { receipt; _ } ->
          Agent_lifecycle_events.Completed receipt.response)
    @@ fun () ->
      match validate_user_input ~input_metadata user_blocks with
      | Error error -> Error (detailed_error_of_core_error error)
      | Ok () ->
        (match Agent_lifecycle_events.validate_run_callbacks ~on_yield ~on_resume with
         | Error error -> Error (detailed_error_of_core_error error)
         | Ok () ->
           with_periodic_callbacks ~sw ?clock agent (fun ~sw ->
             run_loop_detailed
               ~sw
               ?clock
               ~api_strategy
               ?on_yield
               ?on_resume
               ?execution_store
               ?allow_model_retry
               ?model_retry_failover
               ?on_model_retry_attempt
               ~on_tool_boundary
               ~input_metadata
               agent
               user_blocks))
  ;;

  let run_blocks
        ~sw
        ?clock
        ?on_yield
        ?on_resume
        ?execution_store
        ?input_metadata
        ?allow_model_retry
        ?model_retry_failover
        ?on_model_retry_attempt
        ~api_strategy
        ~on_tool_boundary
        agent
        user_blocks
    =
    run_blocks_detailed
      ~sw
      ?clock
      ?on_yield
      ?on_resume
      ?execution_store
      ?input_metadata
      ?allow_model_retry
      ?model_retry_failover
      ?on_model_retry_attempt
      ~api_strategy
      ~on_tool_boundary
      agent
      user_blocks
    |> project_detailed_error
  ;;

  let continue_loop_detailed
        ~sw
        ?clock
        ~api_strategy
        ?on_yield
        ?on_resume
        ?execution_store
        ~on_tool_boundary
        agent
    =
    with_raw_trace_run_classified_result
      ~error_to_string:(fun detailed -> Error.to_string detailed.error)
      ~classify_success:classify_trace_success
      agent
      ""
    @@ fun raw_trace_run ->
    let run ~sw =
      run_loop_turns_detailed
        ~sw
        ?clock
        ~api_strategy
        ?on_yield
        ?on_resume
        ?raw_trace_run
        ~on_tool_boundary
        agent
    in
    run_with_execution_scope ~sw ?execution_store agent run
  ;;

  let continue_detailed
        ~sw
        ?clock
        ?on_yield
        ?on_resume
        ?execution_store
        ~api_strategy
        ~on_tool_boundary
        agent
    =
    with_classified_run_lifecycle_events
      agent
      ~classify_success:(function
        | Completed { response; _ } -> Agent_lifecycle_events.Completed response
        | Yielded { turn; _ } -> Agent_lifecycle_events.Yielded { turn }
        | Terminal_tool_completed { receipt; _ } ->
          Agent_lifecycle_events.Completed receipt.response)
    @@ fun () ->
    match Agent_lifecycle_events.validate_run_callbacks ~on_yield ~on_resume with
    | Error error -> Error (detailed_error_of_core_error error)
    | Ok () ->
      with_periodic_callbacks ~sw ?clock agent (fun ~sw ->
        continue_loop_detailed
          ~sw
          ?clock
          ~api_strategy
          ?on_yield
          ?on_resume
          ?execution_store
          ~on_tool_boundary
          agent)
  ;;

  let continue
        ~sw
        ?clock
        ?on_yield
        ?on_resume
        ?execution_store
        ~api_strategy
        ~on_tool_boundary
        agent
    =
    continue_detailed
      ~sw
      ?clock
      ?on_yield
      ?on_resume
      ?execution_store
      ~api_strategy
      ~on_tool_boundary
      agent
    |> project_detailed_error
  ;;
end

let run_turn_stream_detailed ~sw ?clock ~on_event ?on_telemetry ?execution_store agent =
  with_classified_run_lifecycle_events agent
    ~classify_success:(function
      | `Complete response -> Agent_lifecycle_events.Completed response
      | `TerminalToolCompleted receipt -> Agent_lifecycle_events.Completed receipt.Terminal_tool_receipt.response
      | `ToolsExecuted -> Agent_lifecycle_events.Yielded {turn=agent.state.turn_count})
  @@ fun () ->
  Agent_invocation.single_turn agent @@ fun () ->
  let run ~sw () =
    match Pipeline.resolve_turn_frontier agent with
    | Error error -> Error (detailed_error_of_core_error error)
    | Ok frontier ->
      run_turn_core_detailed
        ~sw
        ?clock
        ~api_strategy:(Stream { on_event; on_telemetry })
        ~frontier
        agent
  in
  run_with_execution_scope ~sw ?execution_store agent (fun ~sw -> run ~sw ())
  |> Result.map (function
    | `Complete response -> `Complete response
    | `ToolsExecuted _ -> `ToolsExecuted
    | `TerminalToolCompleted receipt -> `TerminalToolCompleted receipt)
;;

let run_turn_stream ~sw ?clock ~on_event ?on_telemetry ?execution_store agent =
  run_turn_stream_detailed ~sw ?clock ~on_event ?on_telemetry ?execution_store agent
  |> project_detailed_error
;;
