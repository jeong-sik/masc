type try_provider_ctx =
  { (* Runtime identity *)
    runtime_id : string
  ; request_runtime_id : unit -> string
  ; input_runtime : Runtime_instance.t option
  ; error_runtime_id : string
  ; (* Where the carried range starts when the process holds no ledger for
       this (keeper, runtime) pair: the range the newest completed Agent Core
       turn record on the trace measured, whichever runtime ran it. Read once
       per attempt, on that path only. *)
    carried_front_seed : Keeper_carried_front.seed_reader
  ; request_input : Keeper_turn_continuity.request_input
  ; turn_boundary : Keeper_carried_front.turn_start
  ; this_turn_start : int option
  ; history_front : Keeper_turn_history.front
      (* Where [messages] starts in the stored history: its message number
         names the atoms the ledger, the seed and the forecast count, and a
         compaction producer reads what comes before it from here. *)
  ; carried_front_after_refusal : unit -> Keeper_carried_front.seed option
  ; (* Where a front moved after a refusal is kept for the rest of the
       turn. The position is a fact about the history, not about the
       candidate that was refused, so the lane's next candidate composes
       from it instead of starting over from the turn start. *)
    hold_carried_front : Keeper_carried_front.seed -> unit
  ; restore_carried_front : Keeper_carried_front.seed option -> unit
  ; base_path : string
  ; outbox_viewer : Keeper_client_tool_outbox.viewer
      (** Which retained receipts this attempt's run may carry. *)
  ; media_store : Agent_core.History.media_store
  ; keeper_name : string
  ; name : string
  ; (* Agent config — fields passed through the runtime candidate boundary. *)
    goal : string
  ; goal_blocks : Agent_core.Types.content_block list option
  ; (* Metadata AGENT_CORE stamps on the User message it creates for the goal:
       the input speaker (RFC-0468 §3.2). *)
    goal_metadata : Agent_core.Types.metadata
  ; system_prompt : string
  ; tools : Agent_core.Tool.t list
  ; deferred_tools : Agent_core.Tool.t list
  ; image_reader : Keeper_model_input_image_handle.image_reader
  ; initial_messages : Agent_core.Types.message list
  ; argument_demotion_seed : Agent_core.Types.message list option
  ; argument_replay_prefix : Keeper_replay_prefix.projection
  ; prepare_request_media : Keeper_history_projection.preparation
  ; read_retained_media : Keeper_client_tool_outbox.media_reader option
  ; model_input_projection : Keeper_history_projection.t option
  ; stream_idle_timeout_s : float
    (* Bound on the silent gap between two streamed lines. It re-arms after
       every line, so it detects a stalled stream, not a long turn. The keeper
       always has one: the operator's value or the RFC-0345 floor. AGENT_CORE
       reads it as an option; that [Some] is built once, where this record is
       projected onto [Runtime_agent.config]. *)
  ; first_event_timeout_s : float
    (* Bound on the silent wait for the FIRST streaming provider event
       (TTFT/prefill), distinct from [stream_idle_timeout_s] which arms only
       after that event (RFC-AC-037). Always set, for the same reason. *)
  ; body_timeout_s : float option
  ; (* #27349, axis changed by #28417: the ceiling for THIS provider call
       attempt. Distinct from [stream_idle_timeout_s] (streaming inter-line
       gap) and [body_timeout_s] (non-streaming body read only): both of
       those are AGENT_CORE-internal and observe the transport only, which is
       why they left the non-streaming and pre-first-token (Queue)
       stalls of #27355 unprotected.

       #27349 measured this against total elapsed wall-clock. Elapsed cannot
       separate "a turn that stopped" from "a turn that is taking a while",
       and on 2026-08-12 the same 900s value did both at once: it correctly
       rotated 4 wedged attempts (65 minutes with zero trajectory
       events) and killed a healthy Keeper attempt 6 seconds after a
       successful tool call (30+ tool calls inside the window, longest
       progress gap 120s). #28417 moves the measurement onto the progress
       signal, which is the distinction #27355's own observation side always
       documented -- see the OTel help text emitted for
       [InFlightElapsedSeconds]: "a supervising consumer judges staleness
       against progress, not against this value alone."

       Always set: the operator's value or the resolved layer's failsafe
       floor. There is no "off" (an attempt this could not end would be one
       only an operator could end). *)
    provider_call_deadline_sec : float
  ; (* #28417: reads the keeper's live turn progress signal. Injected as a
       callback instead of calling [Keeper_registry] from here so the stall
       decision stays a pure function of its inputs (unit-testable with no
       registry on disk) and this module keeps its current dependency set.

       [None] disables progress-awareness and the deadline degrades to the
       pre-#28417 elapsed ceiling. That is the conservative direction: it can
       fire early on a healthy turn, never late on a wedged one. *)
    provider_progress_probe : (unit -> Keeper_provider_stall.provider_progress_sample option) option
  ; temperature : float option
  ; accept : Agent_core.Types.api_response -> bool
  ; hooks : Agent_core.Hooks.hooks option
  (* Installed on the config below when present: its pre_tool_use composes
     over [hooks] as the outer set, and its callback is what AGENT_CORE calls
     to settle an ElicitToolApproval. Absent means no call is held. *)
  ; approval_gate : Keeper_tool_approval_gate.t option
  ; raw_trace : Agent_core.Raw_trace.t option
  ; trace_link : (string * string) option
  ; (* Session / checkpoint *)
    checkpoint_sidecar : Yojson.Safe.t option
  ; cache_system_prompt : bool
  ; checkpoint_sink : Agent_core.Agent.checkpoint_sink option
  ; checkpoint_progress : Keeper_checkpoint_progress.t
  ; saved_tool_boundary_is_current : (turn:int -> bool) option
  ; model_retry_failover : Agent_core.Agent.Advanced.model_retry_failover option
  ; on_model_retry_attempt : unit -> unit
  ; context_injector : Agent_core.Hooks.context_injector option
  ; context : Agent_core.Context.t option
  ; enable_thinking : bool option
  ; preserve_thinking : bool option
  ; cooperative_yield_probe : Runtime_agent.cooperative_yield_probe option
  ; past_input_limit : Keeper_turn_input_limit.past_input_limit
  ; continues : Keeper_turn_log_store.continuation
  ; agent_core_checkpoint : Agent_core.Checkpoint.t option
  ; provider_returned_at : float option ref
        (** Only the winning attempt or watchdog supplies the observation time. *)
  ; on_request_evidence : (Request_observation.evidence -> unit) option
  ; on_request_execution_ready : (runtime_id:string -> execution:Types_core.verifier_execution_reference -> (unit, string) result) option
  ; native_binding : Keeper_direct_native_continuation.binding option
  ; native_retired_history_cut : Keeper_direct_native_continuation.retired_history_cut option
  ; (* Eio concurrency *)
    sw : Eio.Switch.t
  ; net : [ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
  ; (* Callbacks *)
    on_event : (Agent_core.Types.sse_event -> unit) option
  ; effect_reading : unit -> Keeper_provider_attempt_effect.t
  ; on_yield : (unit -> unit) option
  ; on_resume : (unit -> unit) option
  ; agent_ref : Agent_core.Agent.t option ref option
  ; on_runtime_observation :
      (Runtime_observation.runtime_observation -> unit) option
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
  ; on_model_input_window_observation :
      (measurement:Turn_record.model_input_measurement
       -> Runtime_model_input_tail_window.window_observation
       -> unit)
        option
  ; on_response_observed_model_input :
      (Turn_record.response_observed_model_input -> unit) option
  ; on_request_composed : transmitted_bytes:int -> unit
        (* Every Keeper composition's [composed.transmitted_bytes], the value
           [state.last_composed_bytes] holds (RFC-0521 §4.3). *)
  ; (* Event bus *)
    event_bus : Agent_core.Event_bus.t option
  ; runtime_manifest_context : Keeper_runtime_manifest.turn_context option
  ; runtime_manifest_append : (Keeper_runtime_manifest.t -> unit) option
  ; turn_start : Mtime.t
  ; seq_ref : int ref
  }

let emit_runtime_manifest
      (ctx : try_provider_ctx)
      ?status
      ?decision
      event
  =
  match ctx.runtime_manifest_context, ctx.runtime_manifest_append with
  | Some manifest_ctx, Some append ->
    let decision =
      (* RFC-0206: the runtime-engine manifest base fields are gone; the
         decision payload carries only its own fields now. *)
      match decision with
      | None -> Some (`Assoc [])
      | Some (`Assoc _) as d -> d
      | Some other -> Some (`Assoc [ ("decision", other) ])
    in
    ctx.seq_ref := !(ctx.seq_ref) + 1;
    let elapsed_ms =
      let ns =
        Mtime.Span.to_uint64_ns
          (Mtime.span ctx.turn_start (Mtime_clock.now ()))
      in
      Some (Int64.to_int (Int64.div ns 1_000_000L))
    in
    let decision =
      let decision =
        match decision with
        | Some value -> value
        | None -> `Assoc []
      in
      Some
        (Keeper_runtime_manifest.with_clock_refs
           ~clock_refs:
             (Keeper_runtime_manifest.clock_refs_for_context manifest_ctx ~event
                ?elapsed_ms ~logical_seq:!(ctx.seq_ref) ())
           decision)
    in
    Keeper_runtime_manifest.make_for_context manifest_ctx ~event
      ~runtime_id:ctx.runtime_id ?logical_seq:(Some !(ctx.seq_ref))
      ?status ?decision ()
    |> append
  | _ -> ()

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

let active_input_limit_of_ctx
      ~(fallback : Llm_provider.Input_budget.t option Lazy.t)
      (ctx : try_provider_ctx)
  =
  match
    Option.bind ctx.model_retry_failover
      (fun (failover : Agent_core.Agent.Advanced.model_retry_failover) ->
         failover.active_provider ())
  with
  | Some active_provider -> Keeper_turn_input_limit.input_limit_of_provider_config active_provider
  | None -> Lazy.force fallback
;;
