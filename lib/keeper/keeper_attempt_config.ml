module Hooks = Agent_core.Hooks

(* The ledger hears an answer first and decides nothing. The approval gate
   comes next: a call it holds never reaches the hooks the turn brought, and a
   call it lets through is still theirs to decide on. *)
let hooks (ctx : Keeper_attempt_context.try_provider_ctx) ~state =
  let own = Option.value ctx.hooks ~default:Hooks.empty in
  let gated =
    match ctx.turn.approval_gate with
    | None -> own
    | Some gate ->
      let pre_tool_use = gate.pre_tool_use ~identity_tool_index:gate.identity_tool_index in
      Hooks.compose ~outer:{ Hooks.empty with pre_tool_use = Some pre_tool_use } ~inner:own
  in
  Hooks.compose ~outer:(Keeper_attempt_ledger.hooks ctx ~state) ~inner:gated
;;

(* Agent Core calls this with the exact body that goes to the provider, after
   the tool schemas and every provider-specific field are in it. The saved
   checkpoint's size cannot stand in for it. *)
let on_serialized
      (ctx : Keeper_attempt_context.try_provider_ctx)
      ~(state : Keeper_attempt_state.attempt_state)
      ~witness
      (body : Llm_provider.Request_wire_observer.observation)
  =
  Keeper_attempt_witness.serialized witness body;
  Option.iter
    (Keeper_request_start.record
       ~config:(Workspace.default_config ctx.turn.base_path)
       ~keeper_name:ctx.turn.keeper_name)
    !(state.request_start);
  state.request_start := None;
  Option.iter
    (fun observe ->
       observe
         ~runtime_id:(ctx.request_runtime_id ())
         ~body_bytes:body.body_bytes
         ~serialized:(Some body)
         ~projected_messages:(Keeper_attempt_witness.history_behind witness body))
    ctx.on_request_wire_observation;
  Ok ()
;;

let build
      (ctx : Keeper_attempt_context.try_provider_ctx)
      ~state
      ~witness
      ~permit_wait
      candidate
  =
  let turn = ctx.turn in
  let base =
    Runtime_agent.default_config
      ~media_store:turn.media_store
      ~name:("agent_core-" ^ ctx.runtime.id)
      ~provider_cfg:candidate
      ~system_prompt:turn.system_prompt
      ~tools:ctx.tools
  in
  { base with
    deferred_tools = ctx.deferred_tools
  ; provider_cfg =
      { base.provider_cfg with system_prompt_cache_prefix = Some turn.system_prompt }
  ; cache_system_prompt = turn.cache_system_prompt
    (* The catalog's temperature decides; the run's fills in one the catalog
       does not declare. *)
  ; temperature =
      (match base.temperature with
       | Some _ as configured -> configured
       | None -> ctx.temperature)
  ; enable_thinking = ctx.enable_thinking
  ; preserve_thinking = ctx.preserve_thinking
  ; stream_idle_timeout_s = Some ctx.stream_idle_timeout_s
  ; first_event_timeout_s = Some ctx.first_event_timeout_s
  ; body_timeout_s = ctx.body_timeout_s
    (* The wait for the binding's admission permit is time without progress, so
       the no-progress threshold bounds it too. Ended here, it is a typed
       [Queue] timeout with nothing sent and the walk goes on; left to the
       stall watchdog, it was "made no progress" and the queue was invisible.
       A streaming request reads [admission_timeout_s], any other
       [call_timeout_s]. *)
  ; admission_timeout_s = Some ctx.provider_call_deadline_sec
  ; call_timeout_s = Some ctx.provider_call_deadline_sec
  ; count_dispatch = Some (Keeper_attempt_dispatch.Native.count_dispatch ctx.native_dispatch)
  ; refusal_if_busy = ctx.refusal_if_busy
  ; permit_wait = Some permit_wait
    (* Agent Core gives the provider lease back before the tools it runs and
       takes it again for the next model turn, so the stall watchdog counts
       each model turn from its own start and never counts tool time as the
       provider's silence. An official client runs its tools inside one
       provider call and has no such boundary. *)
  ; yield_on_tool = true
  ; hooks = Some (hooks ctx ~state)
  ; tool_approval =
      Option.map
        (fun (gate : Keeper_tool_approval_gate.t) -> gate.tool_approval)
        turn.approval_gate
  ; runtime_id = Some ctx.runtime.id
  ; input_runtime = Some ctx.runtime
  ; execution_actor =
      (if String.trim turn.keeper_name = "" then None else Some turn.keeper_name)
  ; session_id = Keeper_turn_continuity.input_trace_id ctx.request_input
  ; initial_messages = ctx.initial_messages
  ; context_injector = turn.context_injector
  ; context = turn.context
  ; checkpoint_sidecar = turn.checkpoint_sidecar
  ; checkpoint_sink =
      Some (Keeper_attempt_witness.watch_saves witness ctx.checkpoint_sink)
  ; event_bus = turn.event_bus
  ; raw_trace = turn.raw_trace
    (* Serializing a body walks every message in the request, on every request
       of the turn; on a live Keeper that held the main domain for 168-229 ms
       at a time (RFC main-domain-scheduler-latency section 8.8). The closure
       reads immutable request values only. *)
  ; serialization_executor =
      Some
        { Agent_core.Agent.run =
            (fun f -> Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ f)
        }
  ; pre_dispatch_serialization_observer = Some (on_serialized ctx ~state ~witness)
  }
;;
