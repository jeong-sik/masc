type turn =
  { keeper_name : string
  ; base_path : string
  ; front : Keeper_turn_front.t
  ; history_front : Keeper_turn_history.front
  ; argument_demotion_seed : Agent_core.Types.message list option
  ; goal : string
  ; goal_metadata : Agent_core.Types.metadata
  ; system_prompt : string
  ; model_input_projection : Keeper_history_projection.t option
  ; media_store : Agent_core.History.media_store
  ; outbox_viewer : Keeper_client_tool_outbox.viewer
  ; read_retained_media : Keeper_client_tool_outbox.media_reader option
  ; accept : Agent_core.Types.api_response -> bool
  ; approval_gate : Keeper_tool_approval_gate.t option
  ; raw_trace : Agent_core.Raw_trace.t option
  ; checkpoint_sidecar : Yojson.Safe.t option
  ; cache_system_prompt : bool
  ; checkpoint_progress : Keeper_checkpoint_progress.t
  ; saved_tool_boundary_is_current : (turn:int -> bool) option
  ; context_injector : Agent_core.Hooks.context_injector option
  ; context : Agent_core.Context.t option
  ; cooperative_yield_probe : Runtime_agent.cooperative_yield_probe option
  ; past_input_limit : Keeper_turn_input_limit.past_input_limit
  ; on_request_execution_ready : (runtime_id:string -> execution:Types_core.verifier_execution_reference -> (unit, string) result) option
  ; native_binding : Keeper_direct_native_continuation.binding option
  ; sw : Eio.Switch.t
  ; net : [ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
  ; on_yield : (unit -> unit) option
  ; on_resume : (unit -> unit) option
  ; agent_ref : Agent_core.Agent.t option ref option
  ; on_runtime_observation :
      (Runtime_observation.runtime_observation -> unit) option
  ; on_model_input_window_observation :
      (measurement:Turn_record.model_input_measurement
       -> Runtime_model_input_tail_window.window_observation
       -> unit)
        option
  ; on_response_observed_model_input :
      (Turn_record.response_observed_model_input -> unit) option
  ; event_bus : Agent_core.Event_bus.t option
  ; manifest : Keeper_dispatch_manifest.t
  }

type try_provider_ctx =
  { turn : turn
  ; runtime : Runtime_instance.t
  ; request_runtime_id : unit -> string
  ; request_input : Keeper_turn_continuity.request_input
  ; turn_boundary : Keeper_carried_front.turn_start
  ; this_turn_start : int option
  ; goal_blocks : Agent_core.Types.content_block list option
  ; tools : Agent_core.Tool.t list
  ; deferred_tools : Agent_core.Tool.t list
  ; image_reader : Keeper_model_input_image_handle.image_reader
  ; initial_messages : Agent_core.Types.message list
  ; argument_replay_prefix : Keeper_replay_prefix.projection
  ; prepare_request_media : Keeper_history_projection.preparation
  ; stream_idle_timeout_s : float
  ; first_event_timeout_s : float
  ; body_timeout_s : float option
  ; provider_call_deadline_sec : float
  ; provider_progress_probe : unit -> Keeper_provider_stall.provider_progress_sample option
  ; temperature : float option
  ; hooks : Agent_core.Hooks.hooks option
  ; checkpoint_sink : Agent_core.Agent.checkpoint_sink option
  ; model_retry_failover : Agent_core.Agent.Advanced.model_retry_failover option
  ; on_model_retry_attempt : unit -> unit
  ; enable_thinking : bool option
  ; preserve_thinking : bool option
  ; continues : Keeper_turn_log_store.continuation
  ; agent_core_checkpoint : Agent_core.Checkpoint.t option
  ; refusal_if_busy : unit -> Agent_core.Error.t option
  ; native_dispatch : Keeper_attempt_dispatch.Native.t
  ; provider_returned_at : float option ref
  ; on_request_evidence : (Request_observation.evidence -> unit) option
  ; native_retired_history_cut : Keeper_direct_native_continuation.retired_history_cut option
  ; on_event : (Agent_core.Types.sse_event -> unit) option
  ; effect_reading : unit -> Keeper_provider_attempt_effect.t
  ; on_request_wire_observation :
      (runtime_id:string ->
       body_bytes:int ->
       serialized:Llm_provider.Request_wire_observer.observation option ->
       projected_messages:Agent_core.Types.message list option ->
       unit)
        option
  ; on_reply_request :
      (node_id:string ->
       provider_turn:int ->
       wire:Llm_provider.Request_wire_observer.observation ->
       unit) option
  ; on_request_composed : transmitted_bytes:int -> unit
  }

let emit_runtime_manifest (ctx : try_provider_ctx) =
  Keeper_dispatch_manifest.emit ctx.turn.manifest ~runtime_id:ctx.runtime.id
;;

(* Records a same-runtime retry after a refusal moved the carried front, on
   the existing per-attempt manifest channel (the same [Provider_lane_resolved]
   event this module already emits for the ordinary "resolved" case) rather
   than a new [event_kind] for one narrow signal. *)
let emit_carried_range_retry_manifest (ctx : try_provider_ctx) ~retry decision =
  emit_runtime_manifest ctx
    ~status:"context_overflow_eviction_retry"
    ~decision:(`Assoc (("retry", `Int retry) :: decision))
    Keeper_runtime_manifest.Provider_lane_resolved
;;

(* The ledger's session: the history the carried positions belong to. The
   turn's trace id on the keeper's own turns; an attempt without one has no
   durable history and shares nothing. *)
let ledger_session (ctx : try_provider_ctx) =
  match (Keeper_turn_continuity.input_trace_id ctx.request_input) with
  | Some session -> session
  | None -> "-"
;;

let went_on_with (ctx : try_provider_ctx) =
  Option.bind ctx.model_retry_failover
    (fun (failover : Agent_core.Agent.Advanced.model_retry_failover) ->
       failover.active_provider ())
;;

let active_input_limit_of_ctx
      ~(fallback : Llm_provider.Input_budget.t option Lazy.t)
      (ctx : try_provider_ctx)
  =
  match went_on_with ctx with
  | Some active_provider -> Keeper_turn_input_limit.input_limit_of_provider_config active_provider
  | None -> Lazy.force fallback
;;
