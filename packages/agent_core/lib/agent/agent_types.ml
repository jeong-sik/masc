open Types

let _log = Log.create ~module_name:"agent_types" ()

type periodic_callback =
  { interval_sec : float
  ; callback : unit -> unit
  }

type checkpoint_stage = Checkpoint_snapshot.stage =
  | After_input_wait_changed
  | After_assistant_collected
  | After_tool_results_appended
  | After_context_injection
  | After_rejected_response_dropped

let checkpoint_stage_to_string = Checkpoint_snapshot.stage_to_string
;;

type checkpoint_snapshot =
  { stage : checkpoint_stage
  ; turn : int
  ; checkpoint : Checkpoint.t
  ; timestamp : float
  }

type checkpoint_sink = checkpoint_snapshot -> (unit, string) result

type input_response_error =
  | Input_not_current of Agent_input_request.settlement_error
  | Input_checkpoint_failed of Error.t

type context_fit_admission =
  | Body_only
  | Require_exact_fit

type narrower_model_input =
  Error.t -> (Llm_provider.Types.message list option, Error.t) result

type model_input_candidates =
  { request : Llm_provider.Types.message list
  ; narrower : narrower_model_input list
  }

type model_input_projection = message list -> (model_input_candidates, Error.t) result

let one_request request = { request; narrower = [] }

type pre_dispatch_serialization_observer = Llm_provider.Request_wire_observer.try_observe

(* Runs the serialisation of an admitted provider body. The closure reads
   immutable request values and returns a value; a caller whose scheduler
   must stay responsive supplies one that runs it on another domain. *)
type serialization_executor = { run : 'a. (unit -> 'a) -> 'a }

type options =
  { provider_config : Llm_provider.Provider_config.t option
  ; deferred_tools : Tool.t list
  ; reasoning_source_change : Llm_provider.Reasoning_history_projection.source_change_policy
  ; stream_idle_timeout_s : float option
  ; first_event_timeout_s : float option
    (** Agent Core contract: separate bound for the time-to-first-event (TTFT /
        prefill) wait, distinct from [stream_idle_timeout_s] which bounds
        inter-token idle only AFTER the first event. When [None] the
        first-event wait is not bounded by the short idle value; when unset it
        falls back to [body_timeout_s], then to [stream_idle_timeout_s], and a
        slow silent prefill is guarded by inter-token idle once the stream
        produces. *)
  ; body_timeout_s : float option
  ; call_timeout_s : float option
  ; admission_timeout_s : float option
  ; permit_wait : Llm_provider.Provider_admission.permit_wait Atomic.t option
  ; hooks : Hooks.hooks
  ; tracer : Tracing.t
  ; trace_link : (string * string) option
    (** Optional (trace_id, span_id) of a parent span to link to.
        Used to connect AGENT_CORE agent turns to an external trace root. *)
  ; raw_trace : Raw_trace.t option
  ; context_injector : Hooks.context_injector option
  ; event_bus : Event_bus.t option
  ; elicitation : Hooks.elicitation_callback option
  ; tool_approval : Hooks.tool_approval_callback option
  ; description : string option
  ; periodic_callbacks : periodic_callback list
  ; on_run_complete : (bool -> unit) option
    (** Optional callback invoked when a run finishes.  Receives [true]
        on success, [false] on error.  Runs before lifecycle state is
        updated.  Intended for emitting eval metrics, flushing OTel
        spans, or other end-of-run side effects.  The callback must
        not raise; exceptions are caught and logged. *)
  ; transport : Llm_provider.Llm_transport.t option
    (** Optional non-HTTP transport override.  Required for CLI provider
        kinds ([Claude_code], [Codex], [Gemini], [Kimi]) which cannot be
        reached over HTTP.  When [Some t], {!Pipeline.stage_route}
        dispatches via {!Llm_provider.Complete.complete} with this
        transport; when [None], the HTTP path is used.
        @since 0.156.0 *)
  }

(* Re-export lifecycle types from Agent_lifecycle.
   Type equations make these structurally identical so existing code
   using Agent.Accepted, Agent.lifecycle_snapshot, etc. still works. *)
type lifecycle_status = Agent_lifecycle.lifecycle_status =
  | Accepted
  | Ready
  | Running
  | Completed
  | Failed
[@@deriving show, yojson]

type lifecycle_snapshot = Agent_lifecycle.lifecycle_snapshot =
  { current_run_id : string option
  ; agent_name : string
  ; worker_id : string option
  ; runtime_actor : string option
  ; status : lifecycle_status
  ; requested_provider : string option
  ; requested_model : string option
  ; resolved_provider : string option
  ; resolved_model : string option
  ; last_error : string option
  ; accepted_at : float option
  ; ready_at : float option
  ; first_progress_at : float option
  ; started_at : float option
  ; last_progress_at : float option
  ; finished_at : float option
  }
[@@deriving yojson]

let default_options =
  { provider_config = None
  ; deferred_tools = []
  ; reasoning_source_change = Llm_provider.Reasoning_history_projection.Reject_incompatible
  ; stream_idle_timeout_s = None
  ; first_event_timeout_s = None
  ; body_timeout_s = None
  ; call_timeout_s = None
  ; admission_timeout_s = None
  ; permit_wait = None
  ; hooks = Hooks.empty
  ; tracer = Tracing.null
  ; trace_link = None
  ; raw_trace = None
  ; context_injector = None
  ; event_bus = None
  ; elicitation = None
  ; tool_approval = None
  ; description = None
  ; periodic_callbacks = []
  ; on_run_complete = None
  ; transport = None
  }
;;

(* A fresh token for one run. The worker ID becomes available only after
   the trace sink has accepted its start. *)
type invocation =
  { worker_run : string option Atomic.t
  ; handoffs : Tool_set.t Atomic.t
  }

type fork_state =
  Types.agent_state * Agent_input_request.pending option * Tool_set.t * Tool_set.t

type t =
  { mu : Eio.Mutex.t
  ; invocation : invocation option Atomic.t
  ; completed_trace : Raw_trace.run_ref option Atomic.t
  ; saving_input : fork_state option Atomic.t
  ; mutable state : agent_state
  ; mutable lifecycle : lifecycle_snapshot option
  ; mutable pending_input : Agent_input_request.pending option
  ; mutable tools : Tool_set.t
      (** Callable tools for the selected request. Widened by {!extend_tools};
          native reference placement can narrow it again when that request's
          projection drops a reference. *)
  ; mutable eager_tools : Tool_set.t
      (** Tools admitted independently of history references. *)
  ; net : [ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
  ; context : Context.t
  ; options : options
  ; media_store : History.media_store
  ; context_fit_admission : context_fit_admission
  ; model_input_projection : model_input_projection option
  ; pre_dispatch_serialization_observer : pre_dispatch_serialization_observer option
  ; serialization_executor : serialization_executor option
  ; checkpoint_sink : checkpoint_sink option
  }

(* Public accessors — .mli exposes Agent.t as abstract *)
let state t = t.state
let lifecycle t = t.lifecycle
let pending_input t = t.pending_input
(* Delegates close over the switch of one invocation. They are callable
   in that request, never carried forward in the stored tool sets. *)
let handoffs t =
  match Atomic.get t.invocation with
  | None -> Tool_set.empty
  | Some token -> Atomic.get token.handoffs
;;

let with_handoffs t base =
  let extra = handoffs t in
  if Tool_set.size extra = 0 then base else Tool_set.merge base extra
;;

let tools t = with_handoffs t t.tools
let eager_tools t = with_handoffs t t.eager_tools
let context t = t.context
let options t = t.options
let provider_config t = t.options.provider_config
let media_store t = t.media_store
let net t = t.net

(** Mutex-protected write to [state].  All mutations of [t.state] should
    go through this function to prevent lost-update races when parallel
    tool-execution fibers or periodic callbacks yield between read and
    write. *)
let set_state t s = Eio.Mutex.use_rw ~protect:true t.mu (fun () -> t.state <- s)

(** Read-modify-write [state] under the mutex.  Callers pass a pure
    function [f : agent_state -> agent_state]; the read + write happen
    inside a single critical section so no concurrent update is lost. *)
let update_state t f =
  Eio.Mutex.use_rw ~protect:true t.mu (fun () -> t.state <- f t.state)
;;

let rank_in order name =
  let rec find index = function
    | [] -> None
    | candidate :: rest ->
      if String.equal candidate name then Some index else find (index + 1) rest
  in
  find 0 order
;;

(* Each ranked tool goes right after the last held tool [order] ranks before
   it; with none, right before the first it ranks after; with neither, at the
   end. An unranked tool goes at the end. Tools already held never move. *)
let insert_ranked ~order held fresh =
  let rank (tool : Tool.t) = rank_in order tool.schema.name in
  let insert tools (tool : Tool.t) =
    match rank tool with
    | None -> tools @ [ tool ]
    | Some position ->
      let indexed = List.mapi (fun index held -> index, rank held) tools in
      let last_before =
        List.fold_left
          (fun found (index, held_rank) ->
             match held_rank with
             | Some held_position when held_position < position -> Some index
             | Some _ | None -> found)
          None
          indexed
      in
      let first_after =
        List.find_map
          (fun (index, held_rank) ->
             match held_rank with
             | Some held_position when held_position > position -> Some index
             | Some _ | None -> None)
          indexed
      in
      let at =
        match last_before, first_after with
        | Some index, (Some _ | None) -> index + 1
        | None, Some index -> index
        | None, None -> List.length tools
      in
      List.filteri (fun index _ -> index < at) tools
      @ (tool :: List.filteri (fun index _ -> index >= at) tools)
  in
  List.fold_left insert held fresh
;;

(** Widen the callable tool set, under the same mutex as [state].

    Only widening is offered. A turn that removed a tool would leave any
    [tool_use] the model had already emitted for it to be dropped by
    [Agent_tools.admit_tool_use_names], which cuts the call out before history
    and reports it only as a count — the model would see its call vanish
    rather than fail. Widening has no such edge: a name that was callable
    stays callable.

    A name the agent already holds is dropped rather than merged.
    [Tool_set.merge] is last-occurrence-wins ([Tool_set.of_list]), so merging
    it would rebind an existing name to a new closure in the middle of a turn
    — the model would have called the old definition and been answered by the
    new one. Filtering inside the critical section is what makes that
    impossible rather than unlikely: [Tool_set.mem] is read against the same
    set the write publishes.

    Where a widened tool goes matters to a provider that caches the request's
    tool array as a prefix: the array a caller composes for the next turn puts
    it in its own order, and one appended here at the end differs from that
    array, so the turn boundary changes the prefix a second time. [order]
    names that order; see [insert_ranked]. *)
let extend_tools ?order t added =
  match added with
  | [] -> ()
  | _ :: _ ->
    Eio.Mutex.use_rw ~protect:true t.mu (fun () ->
      let active = tools t in
      let fresh =
        List.filter
          (fun (tool : Tool.t) -> not (Tool_set.mem tool.schema.name active))
          added
      in
      let fresh_eager =
        List.filter
          (fun (tool : Tool.t) ->
             not
               (List.exists
                  (fun (deferred : Tool.t) -> String.equal tool.schema.name deferred.schema.name)
                  t.options.deferred_tools))
          fresh
      in
      (match fresh_eager, order with
       | [], (Some _ | None) -> ()
       | _ :: _, None ->
         t.eager_tools <- Tool_set.merge t.eager_tools (Tool_set.of_list fresh_eager)
       | _ :: _, Some order ->
         let fresh_eager = Tool_set.to_list (Tool_set.of_list fresh_eager) in
         t.eager_tools <-
           Tool_set.of_list
             (insert_ranked ~order (Tool_set.to_list t.eager_tools) fresh_eager));
      match fresh, order with
      | [], (Some _ | None) -> ()
      | _ :: _, None -> t.tools <- Tool_set.merge t.tools (Tool_set.of_list fresh)
      | _ :: _, Some order ->
        (* Deduplicated first, so a name given twice keeps its last tool as
           [Tool_set.merge] would. *)
        let fresh = Tool_set.to_list (Tool_set.of_list fresh) in
        t.tools <-
          Tool_set.of_list (insert_ranked ~order (Tool_set.to_list t.tools) fresh))
;;

let set_request_tools t selected =
  Eio.Mutex.use_rw ~protect:true t.mu (fun () ->
    let extra = handoffs t in
    t.tools <-
      if Tool_set.size extra = 0 then selected
      else
        Tool_set.to_list selected
        |> List.filter (fun (tool : Tool.t) -> not (Tool_set.mem tool.schema.name extra))
        |> Tool_set.of_list)
;;

let description t = t.options.description
let agent_core_version = Version.version

let typed_provider_name (cfg : Llm_provider.Provider_config.t) =
  Provider_runtime_binding.provider_id_of_provider_config cfg
;;

let card ~supported_interfaces t =
  let supported_providers =
    match t.options.provider_config with
    | Some config -> [ typed_provider_name config ]
    | None -> []
  in
  let skills = [] in
  Agent_card.of_info
    { agent_name = t.state.config.name
    ; agent_description = t.options.description
    ; version = agent_core_version
    ; config = t.state.config
    ; tool_schemas =
        List.map (fun (tool : Tool.t) -> tool.schema) (Tool_set.to_list t.tools)
    ; supported_providers
    ; has_elicitation =
        Option.is_some t.options.elicitation || Option.is_some t.options.tool_approval
    ; skills
    ; supported_interfaces
    }
;;

(** Mutex-protected lifecycle update.  Multiple parallel tool-execution
    fibers call this concurrently via [on_tool_execution_started] /
    [on_tool_execution_finished] callbacks.  Without the mutex the
    read of [agent.lifecycle] (for [?previous]) and the subsequent
    write could interleave, losing an update.

    Validates the transition against {!Agent_lifecycle.valid_transitions}.
    Invalid transitions are rejected: the state is not updated and a
    structured error record is logged. *)
let set_lifecycle
      agent
      ?current_run_id
      ?worker_id
      ?runtime_actor
      ?last_error
      ?accepted_at
      ?ready_at
      ?first_progress_at
      ?started_at
      ?last_progress_at
      ?finished_at
      status
  =
  Eio.Mutex.use_rw ~protect:true agent.mu (fun () ->
    let allowed =
      match agent.lifecycle with
      | Some prev ->
        (match Agent_lifecycle.transition ~from:prev.status ~to_:status with
         | Error e ->
           Log.error
             _log
             "invalid lifecycle transition"
             [ Log.S ("agent", agent.state.config.name)
             ; Log.S ("error", Agent_lifecycle.transition_error_to_string e)
             ];
           false
         | Ok _ -> true)
      | None -> true
    in
    if allowed
    then
      agent.lifecycle
      <- Some
           (Agent_lifecycle.build_snapshot
              ~agent_name:agent.state.config.name
              ~model:agent.state.config.model
              ?provider_config:agent.options.provider_config
              ?previous:agent.lifecycle
              ?current_run_id
              ?worker_id
              ?runtime_actor
              ?last_error
              ?accepted_at
              ?ready_at
              ?first_progress_at
              ?started_at
              ?last_progress_at
              ?finished_at
              status))
;;

let create
      ~net
      ~media_store
      ~config
      ?(tools = [])
      ?context
      ?(options = default_options)
      ?(context_fit_admission = Body_only)
      ?model_input_projection
      ?pre_dispatch_serialization_observer
      ?serialization_executor
      ?checkpoint_sink
      ()
  =
  let all_tools = Tool_set.of_list tools in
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
  let state =
    { config; provider_binding = None; messages = config.initial_messages; turn_count = 0; usage = empty_usage }
  in
  let ctx =
    match context with
    | Some c -> c
    | None -> Context.create ()
  in
  { mu = Eio.Mutex.create ()
  ; invocation = Atomic.make None
  ; completed_trace = Atomic.make None
  ; saving_input = Atomic.make None
  ; state
  ; lifecycle = None
  ; pending_input = None
  ; tools = all_tools
  ; eager_tools
  ; net
  ; context = ctx
  ; options
  ; media_store
  ; context_fit_admission
  ; model_input_projection
  ; pre_dispatch_serialization_observer
  ; serialization_executor
  ; checkpoint_sink
  }
;;

let fork_state agent =
  agent.state, agent.pending_input, agent.tools, agent.eager_tools
;;

let clone ?(copy_context = false) agent =
  let ctx = if copy_context then Context.copy agent.context else Context.create () in
  (* A checkpoint and a fork must observe the same pairing of messages
     and input owner, even while a response is being persisted. *)
  let state, pending_input, tools, eager_tools =
    Agent_lifecycle_laws.Fork.view (Atomic.get agent.saving_input) (fun () ->
      Eio.Mutex.use_ro agent.mu (fun () -> fork_state agent))
  in
  { mu = Eio.Mutex.create ()
  ; invocation = Atomic.make None
  ; completed_trace = Atomic.make None
  ; saving_input = Atomic.make None
  ; state
  ; lifecycle = None
  ; pending_input
  ; tools
  ; eager_tools
  ; net = agent.net
  ; context = ctx
  ; options = agent.options
  ; media_store = agent.media_store
  ; context_fit_admission = agent.context_fit_admission
  ; model_input_projection = agent.model_input_projection
  ; pre_dispatch_serialization_observer = agent.pre_dispatch_serialization_observer
  ; serialization_executor = agent.serialization_executor
  ; checkpoint_sink = agent.checkpoint_sink
  }
;;

let last_raw_trace_run agent =
  let current = Option.bind agent.lifecycle (fun s -> s.current_run_id) in
  Agent_lifecycle_laws.Fork.evidence
    (fun (r : Raw_trace.run_ref) -> r.worker_run_id) String.equal
    current (Atomic.get agent.completed_trace)
;;

let lifecycle_snapshot agent = agent.lifecycle
