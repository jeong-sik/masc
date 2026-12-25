open Result.Syntax
module Attempt = Keeper_official_client_attempt
module Host = Keeper_official_client_host
module Window = Keeper_official_client_window

type turn =
  { keeper_name : string
  ; base_path : string
  ; walk_owner : Keeper_walk_owner.walk_owner
  ; input_source : Keeper_request_source.t
  ; keeper_turn_ref : Ids.Turn_ref.t option
  ; keeper_turn_id : int option
  ; goal : string
  ; goal_metadata : Agent_core.Types.metadata
  ; system_prompt : string
  ; history_front : Keeper_turn_history.front
  ; model_input_projection : Keeper_history_projection.t option
  ; composed_context : (unit -> Keeper_official_client_host.composed_context option) option
  ; continuation_channel : Keeper_continuation_channel.t option
  ; client_continuation : Keeper_semantic_execution.official_client_checkpoint option
  ; task_reference : Keeper_official_task_reference.t option
  ; fork_history : Keeper_request_tool_access.fork_history option
  ; required_native_posture : Runtime_native_tools.posture option
  ; pre_tool_rejects : Keeper_official_client_host.rejected_tool_call list ref
  ; media_store : Agent_core.History.media_store
  ; outbox_viewer : Keeper_client_tool_outbox.viewer
  ; read_retained_media : Keeper_client_tool_outbox.media_reader option
  ; context_injector : Agent_core.Hooks.context_injector option
  ; context : Agent_core.Context.t option
  ; event_bus : Agent_core.Event_bus.t option
  ; raw_trace : Agent_core.Raw_trace.t option
  ; transforms_provider_config : bool
  ; accept : Agent_core.Types.api_response -> bool
  ; terminal_effect_state : unit -> Keeper_tools_agent_core.terminal_effect_state
  ; front : Keeper_turn_front.t
  ; reads : Keeper_turn_reads.t
  ; emit_runtime_manifest :
      ?status:string -> ?decision:Yojson.Safe.t -> Keeper_runtime_manifest.event_kind -> unit
  ; consume_deferred_lane : unit -> unit
  ; on_checkpoint_prepared : (unit -> (unit, Agent_core.Error.t) result) option
  ; on_request_execution_ready :
      (runtime_id:string ->
       execution:Types_core.verifier_execution_reference ->
       (unit, string) result)
        option
  ; on_request_attribution :
      (runtime_id:string ->
       tools:Agent_core.Tool.t list ->
       transmitted:Keeper_official_client_host.transmitted_model_input ->
       unit)
        option
  ; on_runtime_observation : (Runtime_observation.runtime_observation -> unit) option
  ; on_window :
      (measurement:Turn_record.model_input_measurement ->
       Runtime_model_input_tail_window.window_observation ->
       unit)
        option
  ; on_response : (Turn_record.response_observed_model_input -> unit) option
  ; on_refused : (Turn_record.refused_model_input -> unit) option
  ; on_memory_capacity_refusal : Keeper_memory_delivery_reprojection.t option
  ; on_tool_boundary :
      (tool_name:string ->
       (Keeper_official_client_host.host_stop option, Agent_core.Error.t) result)
        option
  ; on_tool_execution :
      (block_index:int -> tool_call_id:string -> execution_id:Ids.Execution_id.t -> unit)
        option
  ; on_result_handoff :
      (runtime_id:string ->
       invocation:Agent_core.Tool_contract.Invocation.t ->
       content:string ->
       unit)
        option
  ; on_native_action :
      (runtime_id:string ->
       official_turn:int ->
       identity:Runtime_native_tools.action_identity ->
       tool_name:string ->
       unit)
        option
  ; on_native_tool_progress :
      (block_index:int ->
       tool_call_id:string option ->
       Runtime_native_tools.progress ->
       unit)
        option
  ; on_native_tool_completion :
      (block_index:int ->
       tool_call_id:string option ->
       Runtime_native_tools.completion ->
       unit)
        option
  ; on_usage_report : (Keeper_client_usage_report.t -> unit) option
  ; on_provider_retry :
      (attempt:Runtime_native_tasks.attempt -> Runtime_claude_api_retry.t -> unit) option
  ; on_child_content_observation :
      (attempt:Runtime_native_tasks.attempt ->
       Keeper_claude_task_binding.child_observation ->
       unit)
        option
  ; on_native_task_observation :
      (attempt:Runtime_native_tasks.attempt -> Keeper_claude_task_binding.bound -> unit)
        option
  }

type candidate =
  { runtime : Runtime_instance.t
  ; routing_run_id : string
  ; lane_attempt_index : int
  ; has_remaining_candidates : bool
  ; accepts_image_input : bool
  ; tools : Agent_core.Tool.t list
  ; loading_plan : Keeper_official_client_host.loading_plan
  ; hooks : Agent_core.Hooks.hooks option
  ; goal_blocks : Agent_core.Types.content_block list option
  ; initial_messages : Agent_core.Types.message list
  ; argument_source : Keeper_official_client_host.argument_source option
  ; holds_agent_core_checkpoint : bool
  ; on_event : (Agent_core.Types.sse_event -> unit) option
  ; effect_cell : Keeper_official_client_attempt.Effect_cell.t
  }

type finished =
  { result : (Runtime_agent.run_result, Agent_core.Error.t) result
  ; settled_session : Keeper_official_client_session_store.t option
  ; effect_disposition : Keeper_provider_attempt_effect.t
  ; dispatch : Keeper_attempt_dispatch.t
  ; returned_at : float
  ; quota_reset_at : float option
  }

let runtime_id candidate = candidate.runtime.Runtime_instance.id

(* A native-client HTTP failure may come with execution from its own
   terminal. Otherwise a complete prompt handoff permits reporting the gap,
   while a pre-transmission refusal has no execution observation. *)
let observation ~keeper_name ?turn_id ~runtime_id
    ~prompt_sent_at ?failed_execution ~execution_result result =
  let accept observation =
    let acceptance = match result with
      | Ok _ -> Runtime_observation.Accepted
      | Error error -> Runtime_observation.Rejected (Agent_core.Error.to_string error) in
    Runtime_observation.record_host_acceptance ~keeper_name ?turn_id observation acceptance
  in
  match execution_result with
  | Ok (execution : Runtime_agent.run_result) ->
    Option.map accept execution.runtime_observation
  | Error error ->
    (match failed_execution with
     | Some observation -> Some (accept observation)
     | None ->
       Option.map (fun _ -> Runtime_observation.observe_uncaptured_failure
         ~runtime_id ~keeper_name ?turn_id ~error:(Agent_core.Error.to_string error) ())
         prompt_sent_at)
;;

let apply_accept ~runtime_id ~accept ~terminal_effect_state
    (run_result : Runtime_agent.run_result) =
  match run_result.stop_reason, terminal_effect_state () with
  | ( Runtime_agent.Completed _
    , Keeper_tools_agent_core.Terminal_effect_completed _ ) ->
    Ok run_result
  | (Runtime_agent.Completed _, (Keeper_tools_agent_core.Terminal_effect_open | (Keeper_tools_agent_core.Deferred_tool_result | (Keeper_tools_agent_core.External_effect_deferred | Keeper_tools_agent_core.Terminal_effect_failed _))))
  | ((Runtime_agent_context.Yielded_to_durable_stimulus _ | Runtime_agent_context.Rolled_over _ | Runtime_agent_context.InputRequired _), _) -> Keeper_turn_driver_try_provider.apply_accept
      ~runtime_id
      ~accept
      run_result
;;

let accept turn candidate run_result =
  apply_accept
    ~runtime_id:(runtime_id candidate)
    ~accept:turn.accept
    ~terminal_effect_state:turn.terminal_effect_state
    run_result
;;

let settle_accepted_results ~pending_result_receipts result =
  Result.bind result (fun (accepted : Runtime_agent.run_result) ->
    let settled = match pending_result_receipts with
      | None -> Ok ()
      | Some consumption -> Keeper_client_tool_outbox.settle_consumption consumption
          ~stop_reason:accepted.stop_reason
          |> Result.map_error Host.internal_error in
    Result.map (fun () -> accepted) settled)
;;

let observe turn candidate window (outcome : Attempt.outcome) result =
  let observation =
    observation
      ~keeper_name:turn.keeper_name
      ?turn_id:turn.keeper_turn_id
      ~runtime_id:(runtime_id candidate)
      ~prompt_sent_at:(Window.sent_at window)
      ?failed_execution:outcome.failed_execution
      ~execution_result:outcome.result
      result
  in
  Option.iter (fun observe -> Option.iter observe observation) turn.on_runtime_observation;
  Result.map
    (fun (run_result : Runtime_agent.run_result) ->
       { run_result with runtime_observation = observation })
    result
;;

(* The guidance the turn's owner admits right before the client is called. An
   error that comes after it no longer asks for that guidance again. *)
type guidance = { mutable prepared : bool }

let prepare_guidance turn guidance () =
  let* () =
    match turn.on_checkpoint_prepared with
    | None -> Ok ()
    | Some admit -> admit ()
  in
  guidance.prepared <- true;
  Ok ()
;;

let after_guidance guidance result =
  if guidance.prepared
  then Result.map_error Keeper_internal_error.without_guidance_preparation_authority result
  else result
;;

(* Tells the request's owner, once, that this client's session runs it. *)
let owner_binding turn candidate =
  let bound = ref false in
  fun () ->
    match turn.on_request_execution_ready with
    | Some ready when not !bound ->
      ready ~runtime_id:(runtime_id candidate) ~execution:Types_core.Official_session
      |> Result.map (fun () -> bound := true)
      |> Result.map_error (fun detail ->
        Keeper_review_admission_error.core_error
          (Review_execution_owner_unavailable { detail }))
    | Some _ | None -> Ok ()
;;

let note_checkpoint_not_replayed turn candidate =
  Log.Keeper.info
    ~keeper_name:turn.keeper_name
    "%s: official-client runtime %s resolves start-or-resume from its durable session \
     store; the Agent Core checkpoint payload is not replayed"
    turn.keeper_name
    (runtime_id candidate);
  turn.emit_runtime_manifest
    ~status:"checkpoint_not_replayed"
    ~decision:
      (`Assoc
          [ "routing_action", `String "official_client_checkpoint_not_replayed"
          ; "routing_reason", `String "official_client_session_store_owns_resume"
          ])
    Keeper_runtime_manifest.Runtime_routed
;;

let start turn candidate ~client ~refused call =
  if turn.transforms_provider_config
  then
    refused
      (Agent_core.Error.Config
         (Agent_core.Error.InvalidConfig
            { field = "provider_config_transform"
            ; detail = "provider config transforms cannot target " ^ client
            }))
  else (
    if candidate.holds_agent_core_checkpoint then note_checkpoint_not_replayed turn candidate;
    call ())
;;

(* The one way a client's answer becomes the candidate's: accept it, settle the
   tool results it carried, record the run, then report a size refusal. *)
let finish turn candidate window guidance ~accept ~publish (outcome : Attempt.outcome) =
  let returned_at = Attempt.result_time ~now:Unix.gettimeofday outcome in
  turn.consume_deferred_lane ();
  let result =
    Result.bind outcome.result accept
    |> settle_accepted_results ~pending_result_receipts:outcome.pending_result_receipts
    |> observe turn candidate window outcome
    |> after_guidance guidance
  in
  publish result;
  (match result with
   | Error error when Keeper_context_overflow.is_size_refusal error ->
     Window.refused window Turn_record.Model_error_not_retryable
   | Ok _ | Error _ -> ());
  { result
  ; settled_session = outcome.settled_session
  ; effect_disposition = outcome.effect_disposition
  ; dispatch = Attempt.dispatch_evidence outcome ~finalized:result
  ; returned_at
  ; quota_reset_at = outcome.quota_reset_at
  }
;;

let watch turn candidate =
  Window.watch
    ~keeper_name:turn.keeper_name
    ~runtime_id:(runtime_id candidate)
    ?on_window:turn.on_window
    ?on_response:turn.on_response
    ?on_refused:turn.on_refused
    ()
;;

let transmitted turn candidate window ~tools transmitted =
  Window.transmitted window transmitted;
  Option.iter
    (fun observe -> observe ~runtime_id:(runtime_id candidate) ~tools ~transmitted)
    turn.on_request_attribution
;;

let hand_off_result turn candidate ~invocation ~content =
  Option.iter
    (fun observe -> observe ~runtime_id:(runtime_id candidate) ~invocation ~content)
    turn.on_result_handoff
;;

let native_action turn candidate ~official_turn ~identity ~tool_name =
  Option.iter
    (fun observe ->
       observe ~runtime_id:(runtime_id candidate) ~official_turn ~identity ~tool_name)
    turn.on_native_action
;;

(* These clients cut their start from the history the Agent Core requests are
   built from, so a start measured or moved there names the same place here. An
   ACP host's own ledger can move it further. The others keep no ledger, so this
   is all they have. *)
let carried_front_seed turn = Keeper_turn_front.read turn.front

(* The Memory screen shows what every request started from (RFC
   librarian-call-only-proposes §11.3). An Agent Core request is recorded where
   its body is built. This is called for a range that was sent: a resumed Claude
   Code session sends none. *)
let record_start turn front ~transmitted_bytes:_ ~sends_from =
  let keeper_name = turn.keeper_name in
  Host.warn_if_sent_on_unknown_start ~keeper_name front;
  Option.iter
    (fun trace_id ->
       let config = Workspace.default_config turn.base_path in
       Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
         Keeper_request_start.of_request ~config ~keeper_name ~trace_id ~sends_from)
       |> Keeper_request_start.record ~config ~keeper_name)
    (Keeper_request_source.trace_id turn.input_source)
;;

(* Codex and Claude Code cut every start from the history. *)
let record_history_start turn front ~transmitted_bytes ~place =
  record_start turn front ~transmitted_bytes ~sends_from:(Keeper_request_start.From_message place)
;;

let account_request turn candidate =
  Keeper_walk_owner.account_request turn.walk_owner ~runtime_id:(runtime_id candidate)
;;

let supported_tools candidate =
  if candidate.runtime.model.tools_support then candidate.tools else []
;;

(* A turn that ended on a tool result may leave no text to accept. *)
let accept_codex turn candidate completion (run_result : Runtime_agent.run_result) =
  match completion with
  | Keeper_codex_runtime.No_successful_tool_completion -> accept turn candidate run_result
  | Keeper_codex_runtime.Successful_tool_completion ->
    (match run_result.stop_reason, run_result.response.content with
     | Runtime_agent.Completed _, [ Llm_provider.Types.Text text ] when String.trim text = "" ->
       Ok run_result
     | ( ( Runtime_agent.Completed _
         | Runtime_agent.Yielded_to_durable_stimulus _
         | Runtime_agent.Rolled_over _
         | Runtime_agent.InputRequired _ )
       , ( []
         | Llm_provider.Types.Text _ :: _
         | ( Llm_provider.Types.Thinking _
           | Llm_provider.Types.ReasoningDetails _
           | Llm_provider.Types.RedactedThinking _
           | Llm_provider.Types.ToolUse _
           | Llm_provider.Types.ToolResult _
           | Llm_provider.Types.ToolReference _
           | Llm_provider.Types.Image _
           | Llm_provider.Types.Document _
           | Llm_provider.Types.Audio _ )
           :: _ ) ) -> accept turn candidate run_result)
;;

let run_codex (config : Runtime_execution.codex_app_server) turn candidate =
  let runtime = candidate.runtime in
  let window = watch turn candidate in
  let guidance = { prepared = false } in
  let refused error =
    { Keeper_codex_runtime.outcome = Attempt.refused_before_dispatch error
    ; successful_tool_completion = Keeper_codex_runtime.No_successful_tool_completion
    }
  in
  let bind_owner = owner_binding turn candidate in
  let hooks = Window.hooks window candidate.hooks in
  let call () =
    Keeper_turn_account.with_call_slot
      ~has_remaining_candidates:candidate.has_remaining_candidates
      ~runtime
      ~on_busy:refused
      (fun () ->
         match
           Keeper_turn_account.authorize (account_request turn candidate) config.account_home
         with
         | Error error -> refused error
         | Ok account ->
           Keeper_codex_runtime.run
             ?continuation_channel:turn.continuation_channel
             ~on_guidance_prepared:(prepare_guidance turn guidance)
             ~on_official_execution_ready:bind_owner
             ~input_source:turn.input_source
             ~media_store:turn.media_store
             ?argument_source:candidate.argument_source
             ?on_memory_capacity_refusal:turn.on_memory_capacity_refusal
             ?official_task_reference:turn.task_reference
             ?composed_context:turn.composed_context
             ~accepts_image_input:candidate.accepts_image_input
             ?required_native_posture:turn.required_native_posture
             ?official_client_continuation:turn.client_continuation
             ~runtime_id:runtime.id
             ~context_window:(Some (Runtime_instance.max_context_of_runtime runtime))
             ~configured_reasoning_effort:runtime.model.reasoning_effort
             ~keeper_name:turn.keeper_name
             ?keeper_turn_id:turn.keeper_turn_id
             ~pre_tool_rejects:turn.pre_tool_rejects
             ~base_path:turn.base_path
             ~outbox_viewer:turn.outbox_viewer
             ~read_retained_media:turn.read_retained_media
             ~goal:turn.goal
             ~goal_blocks:candidate.goal_blocks
             ~system_prompt:turn.system_prompt
             ~tools:candidate.tools
             ~loading_plan:candidate.loading_plan
             ~initial_messages:candidate.initial_messages
             ~model_input_projection:turn.model_input_projection
             ~on_transmitted_model_input:
               (transmitted turn candidate window ~tools:candidate.tools)
             ~hooks
             ~context_injector:turn.context_injector
             ~context:turn.context
             ~terminal_effect_state:turn.terminal_effect_state
             ?on_model_input_window_observation:(Window.handed_over window)
             ~carried_front_seed:(carried_front_seed turn)
             ~librarian_front:(Keeper_turn_reads.official_client_continuity turn.reads)
             ~on_carried_front:(record_history_start turn)
             ~turn_start:(Keeper_turn_reads.official_client_boundary turn.reads)
             ~history_front:turn.history_front
             ?on_official_client_tool_boundary:turn.on_tool_boundary
             ?on_tool_execution:turn.on_tool_execution
             ~on_official_client_result_handoff:(hand_off_result turn candidate)
             ?on_native_tool_progress:turn.on_native_tool_progress
             ?on_native_tool_completion:turn.on_native_tool_completion
             ~on_native_action:(native_action turn candidate)
             ?on_usage_report:turn.on_usage_report
             ~event_bus:turn.event_bus
             ~raw_trace:turn.raw_trace
             ~on_event:candidate.on_event
             ~effect_cell:candidate.effect_cell
             ~account
             ~config
             ())
  in
  let attempt = start turn candidate ~client:"a codex-app-server runtime" ~refused call in
  finish
    turn
    candidate
    window
    guidance
    ~accept:(accept_codex turn candidate attempt.successful_tool_completion)
    ~publish:ignore
    attempt.outcome
;;

(* The speaker the turn's input message carries, kept with the canonical row
   a runtime that writes its own history records. A message without a
   readable speaker records none rather than a guessed one. *)
let input_speaker goal_metadata =
  match Keeper_input_speaker.classify goal_metadata with
  | Keeper_input_speaker.Present speaker -> Some speaker
  | Keeper_input_speaker.Absent | Keeper_input_speaker.Invalid _
  | Keeper_input_speaker.Duplicate -> None
;;

let run_acp (config : Runtime_execution.acp_client) turn candidate =
  let runtime = candidate.runtime in
  let window = watch turn candidate in
  let guidance = { prepared = false } in
  let bind_owner = owner_binding turn candidate in
  let hooks = Window.hooks window candidate.hooks in
  let pending_history = ref None in
  let call () =
    let admission =
      let* host =
        Keeper_turn_account.authorize_host
          (account_request turn candidate)
          (Runtime_account_access.Acp_client config.driver)
      in
      let* () = Runtime_acp_admission.check_quota ~now:(Time_compat.now ()) runtime in
      Ok host
    in
    match admission, Keeper_turn_input_limit.input_limit_of_runtime (Some runtime) with
    | Error error, (Some _ | None) -> Attempt.refused_before_dispatch error
    | Ok _, None ->
      (* Load rejects an ACP runtime without max-context
         (Runtime_config_validation.validate_runtime_max_context). *)
      Attempt.refused_before_dispatch
        (Host.config_error
           ~field:Runtime_number_key.(name Max_context)
           (Printf.sprintf "ACP runtime %s has no declared max-context" runtime.id))
    | Ok host, Some input_limit ->
      let tools = supported_tools candidate in
      Keeper_acp_runtime.run
        ?continuation_channel:turn.continuation_channel
        ~on_guidance_prepared:(prepare_guidance turn guidance)
        ~on_official_execution_ready:bind_owner
        ~input_limit
        ~input_source:turn.input_source
        ~keeper_turn_ref:turn.keeper_turn_ref
        ~input_speaker:(input_speaker turn.goal_metadata)
        ~on_history_ready:(fun update -> pending_history := Some update)
        ~media_store:turn.media_store
        ?argument_source:candidate.argument_source
        ?on_memory_capacity_refusal:turn.on_memory_capacity_refusal
        ?fork_history:turn.fork_history
        ?official_task_reference:turn.task_reference
        ?composed_context:turn.composed_context
        ~accepts_image_input:candidate.accepts_image_input
        ?required_native_posture:turn.required_native_posture
        ?official_client_continuation:turn.client_continuation
        ~runtime_id:runtime.id
        ~host
        ~configured_reasoning_effort:runtime.model.reasoning_effort
        ~keeper_name:turn.keeper_name
        ?keeper_turn_id:turn.keeper_turn_id
        ~pre_tool_rejects:turn.pre_tool_rejects
        ~base_path:turn.base_path
        ~outbox_viewer:turn.outbox_viewer
        ~read_retained_media:turn.read_retained_media
        ~goal:turn.goal
        ~goal_blocks:candidate.goal_blocks
        ~system_prompt:turn.system_prompt
        ~tools
        ~loading_plan:candidate.loading_plan
        ~initial_messages:candidate.initial_messages
        ~model_input_projection:turn.model_input_projection
        ~on_transmitted_model_input:(transmitted turn candidate window ~tools)
        ~hooks
        ~context_injector:turn.context_injector
        ~context:turn.context
        ~terminal_effect_state:turn.terminal_effect_state
        ?on_model_input_window_observation:(Window.handed_over window)
        ~carried_front_seed:(carried_front_seed turn)
        ~librarian_front:(Keeper_turn_reads.official_client_continuity turn.reads)
        ~on_carried_front:(record_start turn)
        ~turn_start:(Keeper_turn_reads.official_client_boundary turn.reads)
        ~history_front:turn.history_front
        ?on_official_client_tool_boundary:turn.on_tool_boundary
        ~on_official_client_result_handoff:(hand_off_result turn candidate)
        ?on_native_tool_completion:turn.on_native_tool_completion
        ~on_native_action:(native_action turn candidate)
        ?on_usage_report:turn.on_usage_report
        ?on_tool_execution:turn.on_tool_execution
        ~event_bus:turn.event_bus
        ~raw_trace:turn.raw_trace
        ~on_event:candidate.on_event
        ~effect_cell:candidate.effect_cell
        ~config
        ()
  in
  start turn candidate ~client:"an ACP runtime" ~refused:Attempt.refused_before_dispatch call
  |> finish turn candidate window guidance ~accept:(accept turn candidate) ~publish:(fun result ->
    Keeper_acp_runtime.publish_accepted_history ~update:!pending_history result)
;;

let run_claude_code (config : Runtime_execution.claude_code) turn candidate =
  let runtime = candidate.runtime in
  let window = watch turn candidate in
  let guidance = { prepared = false } in
  let refused = Attempt.refused_before_dispatch in
  let bind_owner = owner_binding turn candidate in
  let hooks = Window.hooks window candidate.hooks in
  let call () =
    Keeper_turn_account.with_call_slot
      ~has_remaining_candidates:candidate.has_remaining_candidates
      ~runtime
      ~on_busy:refused
      (fun () ->
         (* Runtime load refuses a declaration the client cannot take
            ([Runtime_config_validation.validate_runtime_max_context]), so an
            [Error] here is a runtime that skipped that load. *)
         match
           Runtime_claude_command.autocompact_window
             (Runtime_instance.max_context_of_runtime runtime)
         with
         | Error detail -> refused (Host.internal_error detail)
         | Ok autocompact_window ->
           (match
              Keeper_turn_account.authorize (account_request turn candidate) config.account_home
            with
            | Error error -> refused error
            | Ok account ->
              let tools = supported_tools candidate in
              let attempt : Runtime_native_tasks.attempt =
                { routing_run_id = candidate.routing_run_id
                ; runtime_id = runtime.id
                ; lane_attempt_index = candidate.lane_attempt_index
                }
              in
              Keeper_claude_code_runtime.run
                ?continuation_channel:turn.continuation_channel
                ~on_guidance_prepared:(prepare_guidance turn guidance)
                ~on_official_execution_ready:bind_owner
                ~input_source:turn.input_source
                ~media_store:turn.media_store
                ?argument_source:candidate.argument_source
                ?on_memory_capacity_refusal:turn.on_memory_capacity_refusal
                ?official_task_reference:turn.task_reference
                ?composed_context:turn.composed_context
                ~accepts_image_input:candidate.accepts_image_input
                ?required_native_posture:turn.required_native_posture
                ?official_client_continuation:turn.client_continuation
                ~runtime_id:runtime.id
                ~autocompact_window:(Some autocompact_window)
                ~configured_reasoning_effort:runtime.model.reasoning_effort
                ~keeper_name:turn.keeper_name
                ?keeper_turn_id:turn.keeper_turn_id
                ~pre_tool_rejects:turn.pre_tool_rejects
                ~base_path:turn.base_path
                ~outbox_viewer:turn.outbox_viewer
                ~read_retained_media:turn.read_retained_media
                ~goal:turn.goal
                ~goal_blocks:candidate.goal_blocks
                ~system_prompt:turn.system_prompt
                ~tools
                ~loading_plan:candidate.loading_plan
                ~initial_messages:candidate.initial_messages
                ~model_input_projection:turn.model_input_projection
                ~on_transmitted_model_input:(transmitted turn candidate window ~tools)
                ~hooks
                ~context_injector:turn.context_injector
                ~context:turn.context
                ~terminal_effect_state:turn.terminal_effect_state
                ?on_model_input_window_observation:(Window.handed_over window)
                ~carried_front_seed:(carried_front_seed turn)
                ~librarian_front:(Keeper_turn_reads.official_client_continuity turn.reads)
                ~on_carried_front:(record_history_start turn)
                ~turn_start:(Keeper_turn_reads.official_client_boundary turn.reads)
                ~history_front:turn.history_front
                ?on_official_client_tool_boundary:turn.on_tool_boundary
                ~on_official_client_result_handoff:(hand_off_result turn candidate)
                ?on_native_tool_progress:turn.on_native_tool_progress
                ?on_provider_retry:
                  (Option.map (fun observe -> observe ~attempt) turn.on_provider_retry)
                ?on_native_tool_completion:turn.on_native_tool_completion
                ?on_child_content_observation:
                  (Option.map (fun observe -> observe ~attempt) turn.on_child_content_observation)
                ?on_native_task_observation:
                  (Option.map (fun observe -> observe ~attempt) turn.on_native_task_observation)
                ~on_native_action:(native_action turn candidate)
                ?on_usage_report:turn.on_usage_report
                ?on_tool_execution:turn.on_tool_execution
                ~event_bus:turn.event_bus
                ~raw_trace:turn.raw_trace
                ~on_event:candidate.on_event
                ~effect_cell:candidate.effect_cell
                ~account
                ~config
                ()))
  in
  start turn candidate ~client:"a claude-code runtime" ~refused call
  |> finish turn candidate window guidance ~accept:(accept turn candidate) ~publish:ignore
;;
