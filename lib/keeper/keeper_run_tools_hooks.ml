(* keeper_run_tools_hooks — hooks assembly for prepare_agent_setup.
   Extracted from keeper_run_tools.ml. *)

open Keeper_meta_contract
open Keeper_types_profile
open Keeper_agent_tool_surface
open Keeper_agent_result
open Keeper_agent_prompt_metrics

type hook_accumulator = Keeper_run_tools_hook_accumulator.hook_accumulator

type tool_observer_serialization = (unit -> unit) -> unit

let create_tool_observer_serialization () : tool_observer_serialization =
  let mutex = Eio.Mutex.create () in
  fun observe ->
    Eio.Mutex.lock mutex;
    (* The enclosing Agent-core hook reports a failed observer and continues.
       [use_rw] would poison the per-run mutex on that reported exception and
       reject every later completion. [Fun.protect] keeps the non-suspending
       unlock exception-safe without masking cancellation across the observer's
       file locks and durable writes. *)
    (* fun-protect-finally-ok: [Eio.Mutex.unlock] is non-suspending and releases
       only the observer-serialization mutex acquired immediately above. *)
    Fun.protect
      ~finally:(fun () -> Eio.Mutex.unlock mutex)
      observe
;;

type agent_setup =
  { tools : Agent_core.Tool.t list
  ; agent_core_tools : Agent_core.Tool.t list
  ; identity_tool_index : Keeper_identity_tool_index.t
  ; tool_reach : string -> Keeper_tool_reach.t option
  ; on_demand_tool_names : string list
  ; result_bounds : (string * int) list
  ; project_for_runtime : Keeper_tools_agent_core.model_tool_projection
  ; agent_cell : Agent_core.Agent.t option ref
        (** The cell the turn's tools captured, so the AGENT_CORE call site
            fills the one they read rather than a second one of its own. *)
  ; cleanup : unit -> unit
  ; terminal_effect_state : unit -> Keeper_tools_agent_core.terminal_effect_state
  ; model_message : Keeper_gate_replay.model_message
  ; hooks : Agent_core.Hooks.hooks
  ; on_runtime_attempt : Keeper_turn_driver.runtime_attempt -> unit
  ; on_memory_capacity_refusal : Keeper_memory_delivery_reprojection.t
  ; fork_history : Keeper_request_tool_access.fork_history
  ; observe_tool_round : unit -> unit
  ; model_input_projection : Keeper_history_projection.t
  ; media_readers : Keeper_media_reading.source_readers
  ; stage_skill_delivery_on_wire :
      runtime_id:string ->
      agent_core_turn:int ->
      Agent_core.Types.message list ->
      unit
  ; observe_official_client_result_handoff :
      runtime_id:string ->
      invocation:Agent_core.Tool_contract.Invocation.t ->
      content:string ->
      unit
  ; observe_official_client_native_action :
      runtime_id:string -> official_turn:int ->
      identity:Runtime_native_tools.action_identity -> tool_name:string -> unit
  ; observe_official_client_usage_report :
      Keeper_client_usage_report.t -> unit
  ; spend_attempts : unit -> Keeper_turn_spend.attempt list
      (** What every dispatched attempt so far reported about its spend. *)
  ; acc : hook_accumulator
  ; skill_projection_diagnostics : Keeper_skill_catalog.projection_diagnostic list
  ; receipt_agent_core_turn_count_ref : int option ref
  ; receipt_model_used_ref : string option ref
  ; receipt_stop_reason_ref : Runtime_agent.stop_reason option ref
  ; receipt_runtime_observation_ref : Runtime_observation.runtime_observation option ref
  ; receipt_lane_attempt_index_ref : int option ref
  ; receipt_response_text_present_ref : bool ref
  }

type ctx =
  { workspace_root : string
  ; acc : hook_accumulator
  ; agent_cell : Agent_core.Agent.t option ref
  ; tool_reach : string -> Keeper_tool_reach.t option
        (** Where a call of this model-facing tool name reaches, from the
            descriptor the turn offers under that name. [None] for a name no
            descriptor offers. *)
  ; deferred_tool_names : string list
        (** Built tools held back from the request until [keeper_tool_search]
            names them. Empty when the turn places no listing. *)
  ; current_model_surface : unit -> Keeper_tools_agent_core.model_tool_surface option
  ; project_for_runtime : Keeper_tools_agent_core.model_tool_projection
  ; compute_tool_surface :
      turn:int -> current_tool_choice:Agent_core.Types.tool_choice option -> unit ->
      string list * turn_lane
  ; record_tool_assignment :
      turn:int -> tool_list:string list -> lane:turn_lane -> unit
  ; config : Workspace.config
  ; media_readers : Keeper_media_reading.source_readers
  ; keeper_tools_cleanup : unit -> unit
  ; terminal_effect_state : unit -> Keeper_tools_agent_core.terminal_effect_state
  ; keeper_turn_id : int
  ; turn_kind : Turn_record.turn_kind
  ; meta : Keeper_meta_contract.keeper_meta
  ; profile_defaults : Keeper_types_profile.keeper_profile_defaults
    (* The TOML the turn was admitted with. Post-tool observers re-adopt the
       registry projection's meta, and that projection omits TOML-owned
       fields on purpose -- re-applying this overlay is what keeps a keeper
       whose TOML says microvm from dispatching Execute as docker (#31178
       drift, observer site). *)
  ; turn_ctx_cell : Keeper_tool_call_log.turn_ctx_cell
    (* per-run carrier; written by the pre-request hook
       below, read by the post-tool hooks in Keeper_hooks_agent_core. *)
  ; answer_source_ids : string list
  ; receipt_agent_core_turn_count_ref : int option ref
  ; receipt_model_used_ref : string option ref
  ; receipt_stop_reason_ref : Runtime_agent.stop_reason option ref
  ; receipt_runtime_observation_ref : Runtime_observation.runtime_observation option ref
  ; receipt_lane_attempt_index_ref : int option ref
  ; receipt_response_text_present_ref : bool ref
  ; on_runtime_attempt : Keeper_turn_driver.runtime_attempt -> unit
  ; tool_result_commit_required : unit -> bool
  ; on_tool_result_ready :
      (tool_call_id:string -> turn:int -> planned_index:int -> execution_id:Ids.Execution_id.t -> is_error:bool option -> unit) option
  ; on_tool_stream_observation :
      (Keeper_hooks_agent_core.tool_stream_observation -> unit) option
  ; tools : Agent_core.Tool.t list
  ; agent_core_tools : Agent_core.Tool.t list
  ; identity_tool_index : Keeper_identity_tool_index.t
  ; on_demand_tool_names : string list
  ; result_bounds : (string * int) list
  }

let relax_strict_tool_choice_for_keeper = function
  | Some (Agent_core.Types.Any | Agent_core.Types.Tool _) ->
    Some Agent_core.Types.Auto
  | (Some (Agent_core.Types.Auto | Agent_core.Types.None_) | None) as other -> other

let project_model_input ~base_path ~gate_replay_evidence messages =
  Keeper_gate_replay.project_model_inputs ~base_path gate_replay_evidence messages
;;

(* Sandbox path boundary.
   Returns where the tool fact belongs. A call that names no file is
   [Pathless], a keeper-timeline fact with no document; a call that names one
   gets the resolver's attribution, minted once here. The resolver asks
   where the Keeper's tree is: the host's Git for a Docker Keeper, the
   endpoint's Git for a microVM or remote_ssh one (#57318).

   The file is the one the tool opened (#52082). The tools turn the cwd a
   Keeper names into a host directory with
   [Keeper_tool_shared_runtime.host_path_of_keeper_visible_path], then join
   the file path to it through the same function; a blank cwd leaves the
   Keeper's playground root. The observation asks that function the same two
   questions, so a relative [repos/…] path under a [cwd] lands where the tool
   read it, and a Docker container path maps onto the same mount. *)
let observation_attribution_for_tool_input ~config ~meta ~tool_name input =
  let host_path ?host_cwd visible =
    Keeper_tool_shared_runtime.host_path_of_keeper_visible_path
      ~config
      ~meta
      ?host_cwd
      visible
  in
  match
    Keeper_tool_call_endpoint.named_by_logged_call ~base_path:config.Workspace.base_path
      ~keeper_name:meta.Keeper_meta_contract.name ~tool_name input
    , Tool_input_path.tool_input_file_path input
  with
  (* A call that named another endpoint works in the copy of the Keeper's
     tree that endpoint holds, so it names no document of this workspace. *)
  | Some (_ : string), (Some _ | None) | None, None -> Agent_observation.Pathless
  | None, Some visible ->
    let host_cwd = host_path (Safe_ops.json_string ~default:"" "cwd" input) in
    (match host_path ?host_cwd visible with
     | None -> Agent_observation.Pathless
     | Some file_path ->
       Agent_observation.File
         (Keeper_write_attribution.resolve_for_keeper ~config ~meta
            ~base_dir:(Keeper_alerting_path.project_root_of_config config)
            ~file_path))
;;

(* The registry projection is durable keeper JSON, which omits the
   TOML-owned fields on purpose; adopting it whole reverts sandbox_profile
   to the decoder placeholder, so the turn's Execute dispatches as docker
   while the TOML says microvm (#31178 drift, observer site). Re-apply the
   TOML the turn was admitted with -- never a re-read, so two reads inside
   one turn cannot disagree. A projection that cannot be made effective is
   not a reason to run the rest of the turn under the placeholder: keep
   the admitted meta. *)
let adopt_projection_meta
      ~(profile_defaults : keeper_profile_defaults)
      ~(admitted : keeper_meta)
      ~(projection : keeper_meta)
      : keeper_meta =
  match effective_meta_of_profile_defaults profile_defaults projection with
  | Ok effective -> effective
  | Error detail ->
    Log.Keeper.warn
      ~keeper_name:admitted.name
      "kept the admitted meta: the registry projection could not be made \
       effective: %s"
      detail;
    admitted

let guard_repetition_before_turn_params repetition_execution hook event =
  match Option.bind repetition_execution Keeper_repetition_scope.Execution.failure with
  | Some error ->
    Agent_core.Hooks.HookFailed
      { stage = Agent_core.Hooks.Before_turn_params
      ; detail = Keeper_repetition_snapshot.error_to_string error
      }
  | None -> hook event
;;

(* The source prepared before tool selection may contain an unavailable-reader
   placeholder. Measure the request's projection only after its offered tools
   are known. Defer publication until the caller finishes assembling the hook:
   a failed projection/assembly must not publish that placeholder as a request.
   These gauges describe prepared input, not successful provider delivery. *)
let prepare_request_dynamic_context
      ~meta ~turn_kind ~system_prompt ~user_message ~post_tool_round
      ~dynamic_context ~dynamic_context_for_tools
      ?(deferred_names = []) ?(loader_alive = false) ?(request_only_context = false) ?host_recall
      (tools : Agent_core.Tool.t list) =
  let access =
    Keeper_request_tool_access.create ~offered:tools ~deferred_names ~loader_alive
    |> Keeper_request_tool_access.with_request_only_context request_only_context
  in
  let dynamic_context =
    match dynamic_context_for_tools with
    | Some project when not post_tool_round -> project access
    | Some _ | None -> Keeper_context_layers.unattributed Unprojected_input dynamic_context
  in
  let dynamic_context =
    match post_tool_round, Keeper_request_tool_access.route access
        ~name:"keeper_workspace_memory_read", host_recall with
    | false, Unavailable, Some recall -> Keeper_context_layers.append_unattributed dynamic_context Host_workspace_recall
        (recall ~context:(Keeper_context_layers.text dynamic_context))
    | true, _, _ | false, (Direct | Discoverable), _ | false, Unavailable, None -> dynamic_context
  in
  let emit_metrics () =
    match turn_kind with
    | Turn_record.Autonomous when not post_tool_round ->
      Keeper_unified_prompt.emit_prompt_metrics ~meta ~system_prompt
        { world_state = Keeper_context_layers.text dynamic_context; world_partition = dynamic_context; user_message }
    | Autonomous | Direct -> ()
  in
  dynamic_context, emit_metrics
;;

(* Prompt assembly may run more than once before a model accepts any
   input. Only an observed response establishes a tool follow-up. *)
module Request_round = struct
  module Laws = Keeper_fork_laws
  let start () = ref Laws.Before_response

  let observe position event = position := Laws.observe_round !position event
  let received position = observe position Received
  let restored position = observe position Restored

  let post_tool position messages =
    observe position Preparing;
    Keeper_run_prompt.is_later_round_of_this_turn
      ~injected_this_turn:(!position = Laws.After_response) messages
  ;;
end

let assemble_hooks
      ?preview
      ?observation_token
      ~(ctx : ctx)
      ~(session : Keeper_types.session_context)
      ~(turn_system : Keeper_turn_system.t)
      ~(model_message : Keeper_gate_replay.model_message)
      ~(dynamic_context : string)
      ~(history_messages : Agent_core.Types.message list)
      ~(prompt_metrics : Keeper_agent_prompt_metrics.prompt_metrics)
      ~(shared_context : Agent_core.Context.t)
      ~(start_turn_count : int)
      ~(runtime_id_string : string)
      ~(config_root : string)
      ~(runtime_config_path : string option)
      ~(trajectory_acc : Trajectory.accumulator option)
      ~(skill_projection_diagnostics : Keeper_skill_catalog.projection_diagnostic list)
      ?dynamic_context_for_tools
      ?repetition_execution
      ?runtime_manifest_context
      ?runtime_manifest_append
      ()
  : (agent_setup, Agent_core.Error.t) result
  =
  let user_message = model_message.text in
  let workspace_root = ctx.workspace_root in
  let gate_replay_evidence = model_message.replay_evidence in
  let acc = ctx.acc in
  let compute_tool_surface = ctx.compute_tool_surface in
  let record_tool_assignment = ctx.record_tool_assignment in
  let config = ctx.config in
  let working_context_keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path
      ~base_path:config.Workspace.base_path
  in
  let keeper_tools_cleanup = ctx.keeper_tools_cleanup in
  let terminal_effect_state = ctx.terminal_effect_state in
  let keeper_turn_id = ctx.keeper_turn_id in
  let turn_kind = ctx.turn_kind in
  let meta = ctx.meta in
  let profile_defaults = ctx.profile_defaults in
  let turn_ctx_cell = ctx.turn_ctx_cell in
  let answer_source_ids = ctx.answer_source_ids in
  let receipt_agent_core_turn_count_ref = ctx.receipt_agent_core_turn_count_ref in
  let receipt_model_used_ref = ctx.receipt_model_used_ref in
  let receipt_stop_reason_ref = ctx.receipt_stop_reason_ref in
  let receipt_runtime_observation_ref = ctx.receipt_runtime_observation_ref in
  let receipt_lane_attempt_index_ref = ctx.receipt_lane_attempt_index_ref in
  let receipt_response_text_present_ref = ctx.receipt_response_text_present_ref in
  (* The surface for the lanes that cannot defer. Naming it apart from the one
     a request actually carried keeps an observation point from punning [~tools]
     onto the wrong list. *)
  let built_tools = ctx.tools in
  let turn_agent_cell = ctx.agent_cell in
  let deferred_tool_names = ctx.deferred_tool_names in
  let initial_schema_filter, initial_turn_lane =
    compute_tool_surface
      ~turn:(start_turn_count + 1)
      ~current_tool_choice:None
      ()
  in
  acc.tool_surface
  <- { turn_lane = initial_turn_lane
     ; config_root
     ; runtime_config_path
     };
  Keeper_run_tools_hook_accumulator.record_requested_tool_names
      acc
      initial_schema_filter;
    let meta_ref = ref acc.meta in
    (* Explicitly concurrent tools complete in sibling fibers. Their tool bodies
       stay concurrent, but the post-tool observer is one transaction: it
       refreshes [acc.meta], appends the receipt detail, derives the fallback
       turn identity, and emits the observation/activity pair. A per-run Eio
       mutex gives those effects one order without introducing a process-global
       gate or serializing tool execution itself. *)
    let serialize_tool_observer = create_tool_observer_serialization () in
    let stage_skill_delivery_on_wire ~runtime_id:_ ~agent_core_turn:_ _messages = () in
    let observe_official_client_result_handoff ~runtime_id:_ ~invocation:_ ~content:_ = () in
    let observe_official_client_native_action
          ~runtime_id:_ ~official_turn:_ ~identity:_ ~tool_name:_ = () in
    let active_tool_surface_enabled = ref false in
    let active_checkpoint_owner = ref None in
    let request_only_context = ref false in
    let host_memory = ref None in
    (* The queue is read when a turn starts, so a row that arrives while this
       run goes on waits for it to end. A round that follows tool results lists
       the rows that arrived since the run began, once each
       ([Keeper_arrived_stimuli]); the rows stay queued. A chat request waits
       in the owner's operation queue, which no round reads, so the same round
       also says how many are queued when that count rises
       ([Keeper_waiting_operations]); they start after this run. Both are built
       with the run: a run that starts again for the same turn tells what it
       sees since it started. *)
    let arrived_tracker =
      Keeper_arrived_stimuli.create_tracker ~run_started_at:(Time_compat.now ())
    in
    let waiting_tracker = Keeper_waiting_operations.create_tracker () in
    let arrived_stimuli_text () =
      let arrived =
        Keeper_arrived_stimuli.block
          ~receipt:
            (Keeper_client_tool_outbox.summary_reader
               ~base_path:config.base_path
               ~keeper_name:meta.name
               ~viewer:Keeper_client_tool_outbox.Unowned_only
               ~on_unavailable:(fun detail ->
                 Log.Keeper.warn ~keeper_name:meta.name
                   "tool outbox unavailable; this round lists arrived tool results without \
                    their receipts: %s" detail))
          arrived_tracker
          ~now:(Time_compat.now ())
          ~read:(Keeper_arrived_stimuli_reader.read ~config ~keeper_name:meta.name)
          ~on_unavailable:(fun detail ->
            Log.Keeper.warn ~keeper_name:meta.name
              "arrived stimuli unavailable; this round carries none: %s" detail)
      in
      let waiting =
        Keeper_waiting_operations.block
          waiting_tracker
          ~read:(fun () ->
            match
              Keeper_owner_registry.operation_projection
                ~base_path:config.base_path
                ~keeper_name:meta.name
            with
            | Error error -> Error (Keeper_owner_registry.lookup_error_to_string error)
            | Ok (projection : Keeper_operation_inventory.operation_projection) ->
              Keeper_waiting_operations.waiting_of_projection
                ~store_unavailable:projection.Keeper_operation_inventory.store_unavailable
                ~queued_count:projection.Keeper_operation_inventory.queued_count
                ~has_claimable_queued:projection.Keeper_operation_inventory.has_claimable_queued)
          ~on_unavailable:(fun detail ->
            Log.Keeper.warn ~keeper_name:meta.name
              "waiting chat requests unavailable; this round carries none: %s" detail)
      in
      match List.filter_map Fun.id [ arrived; waiting ] with
      | [] -> None
      | blocks -> Some (String.concat "\n\n" blocks)
    in
    let fork_history = Keeper_request_tool_access.fork_history () in
    let on_memory_capacity_refusal ~refusal =
      if Keeper_context_overflow.is_size_refusal refusal
         && Keeper_request_tool_access.omit_previous fork_history
      then Ok Keeper_memory_delivery_reprojection.Reprojected
      else match !host_memory with
      | None -> Ok Keeper_memory_delivery_reprojection.Unchanged
      | Some prepared -> Keeper_workspace_memory_host_recall.defer_for_capacity prepared ~refusal
    in
    let usage_attempt = ref None in
    let usage_report_of_attempt = ref None in
    let client_reported_in_attempt = ref false in
    let spend = ref Keeper_turn_spend.empty in
    (* A reading belongs to the attempt that produced it. One that arrives
       before any attempt started has no attempt to name, so it is logged
       and left out of the turn's spend. *)
    let record_spend reading_name placed =
      match placed with
      | Ok next -> spend := next
      | Error Keeper_turn_spend.No_attempt_started ->
        Log.Keeper.warn
          ~keeper_name:(!meta_ref).name
          "turn spend: %s arrived before any attempt started and is left out of the turn's spend"
          reading_name
    in
    let on_runtime_attempt (attempt : Keeper_turn_driver.runtime_attempt) =
      host_memory := None;
      Keeper_run_tools_hook_accumulator.clear_delivered_source_invalidations acc;
      active_tool_surface_enabled := attempt.tool_surface_enabled;
      active_checkpoint_owner := Some attempt.checkpoint_owner;
      request_only_context := attempt.supports_request_only_context;
      usage_attempt := Some (attempt.routing_run_id, attempt.runtime_id, attempt.lane_attempt_index);
      usage_report_of_attempt := Some attempt.usage_report;
      client_reported_in_attempt := false;
      spend :=
        Keeper_turn_spend.start_attempt
          !spend
          ~routing_run_id:attempt.routing_run_id
          ~runtime_id:attempt.runtime_id
          ~lane_attempt_index:attempt.lane_attempt_index;
      ctx.on_runtime_attempt attempt
    in
    (* [client_reported_in_attempt] says the attempt's client reported on its
       stream; the completion hook reads it to leave its row to the stream. *)
    let operation_id =
      Option.bind repetition_execution (fun execution ->
        Keeper_execution_scope_id.direct_operation_id
          (Keeper_repetition_scope.Execution.scope execution))
    in
    let observe_official_client_usage_report report =
      client_reported_in_attempt := true;
      let task_id = Keeper_hooks_agent_core.task_for_usage ~meta:!meta_ref in
      record_spend "an official client report" (Keeper_turn_spend.observe_client_report ?task_id !spend report);
      Keeper_hooks_agent_core.emit_client_usage_report
        ?operation_id
        ~trajectory_acc
        ~task_id
        ~agent_name:(!meta_ref).name
        ~trace_id:(Keeper_id.Trace_id.to_string meta.runtime.trace_id)
        ~keeper_turn_id
        ?runtime_attempt:!usage_attempt
        report
    in
    let base_hooks =
      Keeper_hooks_agent_core.make_hooks
        ?operation_id
        ?preview
        ~tool_reach:ctx.tool_reach
        ?observation_token
        ~config
        ~meta_ref
        ~turn_ctx_cell
        ~trace_id:(Keeper_id.Trace_id.to_string meta.runtime.trace_id)
        ~keeper_turn_id
        ?on_tool_stream_observation:ctx.on_tool_stream_observation
        ~current_runtime_attempt:(fun () -> !usage_attempt)
        ~current_attempt_usage:(fun () ->
          Option.map
            (function
              | Runtime_execution.Each_agent_core_response ->
                Keeper_hooks_agent_core.Agent_core_attempt
              | Runtime_execution.Client_usage_stream ->
                Keeper_hooks_agent_core.Client_stream_attempt
                  { reported = !client_reported_in_attempt })
            !usage_report_of_attempt)
        ~on_agent_core_response_usage:(fun ~task_id ~response_id ~ordinal ~model usage ->
          (* The meter reads the same request-scope reading as the turn's
             spend. Only an Agent Core attempt calls this, so an official
             client's own usage scope never adds to it. *)
          Keeper_run_tools_hook_accumulator.record_meter_response acc ~model usage;
          record_spend
            "an Agent Core response"
            (Keeper_turn_spend.observe_agent_core_response
               ?task_id
               !spend
               ~response_id
               ~ordinal
               ~model
               usage))
        ~on_after_turn_response:
          (fun ~response ->
             Keeper_run_tools_hook_accumulator.record_wire_prompt_tokens
               acc
               response)
        ~tool_result_commit_required:ctx.tool_result_commit_required
        ?on_tool_result_ready:ctx.on_tool_result_ready
        ?trajectory_acc
        ~attribute_tool_input:(fun ~tool_name input ->
          observation_attribution_for_tool_input ~config ~meta:!meta_ref ~tool_name input)
        ~on_tool_executed:
          (fun
            ~tool_name ~input ~output_text ~progress_io_fingerprints ~execution_evidence ~observation:_ ~success ~duration_ms
            ~provider ~typed_outcome ->
            serialize_tool_observer (fun () ->
              let route_evidence =
                Keeper_tool_call_log.route_evidence_json_of_tool_io
                  ~tool_name
                  ~input
                  ~output_text
                  ~execution_evidence
              in
              (* Reuse the same raw fingerprints as the ledger. The
                 observer only receives output safe for route evidence. *)
              (match Keeper_registry.get ~base_path:config.base_path meta.name with
               | Some entry ->
                 let adopted =
                   adopt_projection_meta ~profile_defaults ~admitted:meta
                     ~projection:entry.meta
                 in
                 acc.meta <- adopted;
                 meta_ref := adopted
               | None -> ());
              let execution_outcome =
                if success then Tool_result.Ok else Tool_result.Error
              in
              let task_id =
                Keeper_run_tools_task_scope.task_id_scope_of_tool_call
                  ~tool_name
                  ~input
                  ~meta:acc.meta
              in
              acc.tool_calls
              <- { tool_name
                 ; provider
                 ; execution_outcome
                 ; typed_outcome
                 ; latency_ms = duration_ms
                 ; task_id
                 ; route_evidence
                 ; input_fingerprint =
                     Option.map
                       (fun (d : Keeper_tool_progress_identity.io_fingerprints) ->
                          d.input_fingerprint)
                       progress_io_fingerprints
                 ; output_fingerprint =
                     Option.map
                       (fun (d : Keeper_tool_progress_identity.io_fingerprints) ->
                          d.output_fingerprint)
                       progress_io_fingerprints
                 }
                 :: acc.tool_calls;
              (match repetition_execution, acc.tool_calls with
               | Some execution, call :: _ ->
                 Keeper_repetition_scope.Execution.observe execution
                   ~target:shared_context call
               | None, _ | Some _, [] -> ());
              (* #23540: keeper in-turn tool executions never reached the
                 activity log ([tool.called] is emitted only by the external MCP
                 path), so the agent timeline reported tool_calls = 0 for any
                 keeper working through its own turn. *)
              Keeper_tool_activity.emit_tool_exec
                ~config
                ~meta:acc.meta
                ~tool_name
                ~success
                ~duration_ms:(int_of_float (Float.round duration_ms))
                ~typed_outcome
                ~provider
                ~keeper_turn_id:(Some keeper_turn_id)
                ~agent_core_turn:acc.current_turn
                ~task_id
                ()))
        ()
    in
    let position = Request_round.start () in
    let before_turn_hook : Agent_core.Hooks.hooks =
      { Agent_core.Hooks.empty with
        after_turn =
          Some
            (fun event ->
              match event with
              | Agent_core.Hooks.AfterTurn _ ->
                Request_round.received position;
                Keeper_arrived_stimuli.confirm arrived_tracker;
                Keeper_waiting_operations.confirm waiting_tracker;
                Agent_core.Hooks.Continue
              | Agent_core.Hooks.AfterRestoredTurn _ ->
                Request_round.restored position;
                Agent_core.Hooks.Continue
              | Agent_core.Hooks.BeforeTurn _
              | BeforeTurnParams _
              | PreToolUse _
              | PostToolUse _
              | PostToolUseFailure _
              | OnStop _
              | OnError _
              | OnToolError _ -> Agent_core.Hooks.Continue)
      ; before_turn_params =
          Some
            (guard_repetition_before_turn_params repetition_execution (fun event ->
              match event with
              | Agent_core.Hooks.BeforeTurnParams
                  { turn; current_params; messages; last_tool_results; _ } ->
                acc.issued_ordinary_digest <- None;
                acc.issued_world_recall <- None;
                (match !active_checkpoint_owner with
                 | None -> Agent_core.Hooks.HookFailed
                     { stage = Before_turn_params
                     ; detail = "context assembly has no resolved runtime attempt owner" }
                 | Some checkpoint_owner ->
                let hook_t0 = Time_compat.now () in
                acc.current_turn <- turn;
                (* Reset the in-turn FSM before this hook writes the next agent-core
                   turn's runtime, policy, and prompt phases. *)
                Keeper_registry.mark_agent_core_turn_started
                  ~observation_token
                  ~base_path:config.base_path
                  meta.name;
                (* [enable_thinking] and [preserve_thinking] are not rewritten
                   here. The turn driver resolves them per dispatched candidate
                   ([Keeper_turn_driver.attempt_inference_policy] from the
                   candidate's own runtime seed) and they reach the agent config,
                   which [Pipeline_stage_prepare] reads whenever the turn
                   parameter is [None]. This hook is assembled once per keeper
                   turn with [runtime_id_string] = the assignment id, so a seed
                   taken here was the lane head's, not the candidate's: a
                   glm-5.3 head declaring [preserve-thinking = false] sent
                   [Some false] into a claude_code candidate, whose host refuses
                   any explicit value, and every glm rate limit ended the turn
                   with a config_error instead of failing over (#34899). *)
                (* Every append below also records its
                   (block id, raw text) pair; the snapshot lands in the
                   hook accumulator just before AdjustParams so the
                   receipt/TurnRecord writer can persist typed
                   provenance. The closed Prompt_block_id sum makes a
                   new injection site without a recording a compile
                   error at the snapshot below. *)
                let recorded_blocks = ref [] in
                let ordinary_recall_evidence = ref None in
                let record_block block text =
                  recorded_blocks := (block, text) :: !recorded_blocks
                in
                (* A round that follows tool results must read to the model as
                   "the tools returned", not "someone spoke again": the
                   assembly rides the wire as a trailing User-role message,
                   and re-broadcasting the world state there made models
                   re-answer it on every round of a tool loop (task-514,
                   2026-08-24 one keeper — 36 single-call rounds restating one
                   answer). Which blocks still ride a post-tool round is the
                   typed declaration [Prompt_block_id.injected_on_post_tool_round];
                   request assembly below enforces it. The renderer's Goal
                   observation uses a separate stable system suffix, so a tool
                   result remains the newest message in ordinary tool rounds.

                   The predicate is the position of the conversation's last
                   message, not [last_tool_results]: that hook payload reports
                   the last Tool message anywhere in history, so it is
                   non-empty for almost every turn of a keeper that has ever
                   used a tool, and gating on it suppressed the world state on
                   the first round of ordinary turns (live: one keeper's turn 15,
                   2026-08-24 08:08Z). *)
                (* The accumulator already contains a frame when a provider
                   refuses its first input. Re-preparing that same attempt
                   still needs the current world, even on a Tool tail. *)
                let post_tool_round = Request_round.post_tool position messages in
                record_block
                  Prompt_block_id.Temporal_summary
                  (Masc_context_injector.render_temporal_summary shared_context);
                (* Deferred tool names follow the current execution owner.
                   A prior Agent Core cell can survive official-client
                   failover; it cannot describe that client's tools or loader. *)
                let built_tools, deferred_tool_names =
                  match ctx.current_model_surface () with
                  | None -> built_tools, deferred_tool_names
                  | Some view ->
                    let deferred = match view.listing with
                      | Keeper_tools_agent_core.No_listing -> []
                      | Listing {deferred_builtin_names} -> deferred_builtin_names in
                    view.tools, deferred
                in
                let attempt_surface = Keeper_agent_tool_surface.for_attempt
                    ~checkpoint_owner:!active_checkpoint_owner
                    ~agent_cell:turn_agent_cell ~built:built_tools in
                let schema_filter, computed_turn_lane =
                  compute_tool_surface
                    ~turn
                    ~current_tool_choice:current_params.tool_choice
                    ()
                in
                let offered_tools = Keeper_agent_tool_surface.for_request
                    ~checkpoint_owner:!active_checkpoint_owner
                    ~enabled:!active_tool_surface_enabled
                    ~tool_choice:current_params.tool_choice ~schema_names:schema_filter
                    ~agent_cell:turn_agent_cell ~built:built_tools in
                let personal_recall_access = Keeper_request_tool_access.create
                    ~offered:offered_tools ~deferred_names:deferred_tool_names
                    ~loader_alive:attempt_surface.loader_alive in
                let recall_tool_available name =
                  List.exists (fun (tool : Agent_core.Tool.t) ->
                    String.equal tool.schema.name name) offered_tools
                in
                let host_world_recall = ref None in
                let host_recall ~context =
                    let purpose = `Assoc
                      ["current_input",`String user_message;
                       "request_context",`String context;
                       "keeper_instructions",`String meta.instructions;
                       "turn_ref",Ids.Turn_ref.to_yojson (Ids.Turn_ref.make
                         ~trace_id:(Keeper_id.Trace_id.to_string meta.runtime.trace_id)
                         ~absolute_turn:ctx.keeper_turn_id)] in
                    let prepared = match !host_memory with
                      | Some prepared -> prepared
                      | None ->
                        let prepared = Keeper_workspace_memory_host_recall.prepare
                            ~config ~keeper_id:meta.name ~purpose in
                        host_memory := Some prepared;
                        prepared in
                    let rendered =
                      Keeper_workspace_memory_host_recall.render_prepared_with_evidence prepared in
                    host_world_recall := Some rendered;
                    rendered.text in
                let recall_permitted =
                  Keeper_masc_tools.is_full (Keeper_meta_contract.masc_tools meta)
                in
                Keeper_request_tool_access.begin_request fork_history;
                let dynamic_context_for_tools =
                  Option.map (fun render access ->
                    render (Keeper_request_tool_access.with_fork_history fork_history access))
                    dynamic_context_for_tools in
                let dynamic_context, emit_request_prompt_metrics =
                  prepare_request_dynamic_context
                    ~meta ~turn_kind ~system_prompt:turn_system.Keeper_turn_system.text ~user_message
                    ~post_tool_round ~dynamic_context ~dynamic_context_for_tools
                    ~deferred_names:deferred_tool_names
                    ~loader_alive:attempt_surface.loader_alive
                    ~request_only_context:!request_only_context
                    ?host_recall:(if recall_permitted then Some host_recall else None)
                    offered_tools in
                let dynamic_context_partition = dynamic_context in
                let dynamic_context = Keeper_context_layers.text dynamic_context in
                (if String.trim dynamic_context <> ""
                 then record_block Prompt_block_id.Dynamic_context dynamic_context);
                (* The Librarian publishes this small index in its own lane.
                   Ordinary recall reads this index without scanning the queue;
                   damaged derived artifacts are repaired on this IO worker
                   from authoritative context. Only offer a reference when
                   its in-process reader is on this surface. *)
                let working_context_recall = if not post_tool_round && recall_permitted
                 then
                   Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                     Keeper_librarian_context_recall.render ~base_path:config.base_path
                       ~artifact_reader_available:
                         (recall_tool_available Keeper_runtime_schemas_toml.artifact_read.name)
                       ~keepers_dir:working_context_keepers_dir ~keeper_name:meta.name ())
                 else Ok None in
                (if not post_tool_round && recall_permitted
                 then
                   let ordinary_recall =
                     (* Search-capable recall injects store availability and
                        lookup guidance only. Source claims are revalidated at
                        retrieval, not while preparing every turn. Artifact-only
                        surfaces use a retained paged projection instead.
                        On by default; [memory_os] recall = false in
                        runtime.toml turns it off.
                        The work is skipped, not just filtered, on post-tool
                        rounds: the block would be dropped at assembly anyway. *)
                     (* Off-main: ordinary recall and source revalidation use
                        synchronous file I/O. The source snapshot writer is
                        file-locked and has no module-level mutable state, so
                        concurrent first-round assemblies serialize at that
                        file instead of starving the main Eio domain. *)
                     Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                       Keeper_memory_os_recall.render_if_enabled_for_workspace_with_delivered
                         ~memory_select_route:(Keeper_request_tool_access.route personal_recall_access
                           ~name:"keeper_memory_select")
                         ~memory_search_available:(recall_tool_available "keeper_memory_search")
                         ~artifact_reader_available:
                           (recall_tool_available Keeper_runtime_schemas_toml.artifact_read.name)
                         ~config
                         ~meta
                         ~keeper_id:meta.name
                         ~now:(Time_compat.now ())
                         ()) in
                   match ordinary_recall with
                   | None ->
                     Keeper_run_tools_hook_accumulator.clear_delivered_source_invalidations acc
                   | Some (keepers_dir, rendered) ->
                     ordinary_recall_evidence := Some rendered;
                     Keeper_run_tools_hook_accumulator.set_delivered_source_invalidations
                       acc
                       ~keepers_dir
                       rendered.Keeper_memory_os_recall.delivered_invalidations;
                     record_block Prompt_block_id.Memory_os_recall rendered.text);
                (* The Librarian index changes independently of ordinary facts.
                   Keeping separate identities avoids replaying every fact when
                   only the working-context revision or artifact changed. *)
                (match working_context_recall with
                 | Ok context ->
                   Option.iter (record_block Prompt_block_id.Librarian_working_context) context
                 | Error detail ->
                   Log.Keeper.warn ~keeper_name:meta.name
                     "working context guidance unavailable; original intake continues: %s" detail;
                   record_block Prompt_block_id.Librarian_working_context
                     (Yojson.Safe.to_string (`Assoc
                        ["status", `String "unavailable"; "guidance_error", `String detail])));
                (* Last in assembly order. It is the most recent fact
                   the keeper has, and when it disagrees with an earlier block
                   the later text is the one that reads as current. Stamped
                   consumed only after the block is assembled, so a turn that
                   fails before this point does not burn the note. *)
                (* News the first round could not carry: what reached the queue
                   after this run began, and how many chat requests wait for it
                   to end. Only a round that follows tool results asks. The
                   first round's own assembly is built from the queue as it
                   stands, and the owner's queue of chat requests is not part
                   of it. *)
                (if post_tool_round
                 then Option.iter (record_block Prompt_block_id.Arrived_stimuli) (arrived_stimuli_text ()));
                (* The Keeper's own readings for this turn, on every request,
                   when its TOML sets [meter = true]. Only an Agent Core
                   attempt carries the line: an official client takes this
                   assembly once and runs its own tool loop on it, so the line
                   would hold one stale reading, and that client's usage
                   arrives in its own scope. *)
                (match profile_defaults.Keeper_types_profile_defaults.meter, !usage_report_of_attempt with
                 | Some true, Some Runtime_execution.Each_agent_core_response ->
                   record_block
                     Prompt_block_id.Meter
                     (Keeper_turn_meter.render
                        acc.Keeper_run_tools_hook_accumulator.meter
                        ~now:(Mtime_clock.now ()))
                 | Some true, (Some Runtime_execution.Client_usage_stream | None)
                 | (Some false | None), (Some _ | None) -> ());
                let consumed_operator_note =
                  match Keeper_operator_note.pending ~config ~keeper:meta.name with
                  | None -> false
                  | Some note ->
                    (match Keeper_operator_note.render note with
                     | None -> false
                     | Some block ->
                       record_block Prompt_block_id.Operator_note block;
                       true)
                in
                let system = match current_params.system_prompt_override with
                  | None -> turn_system
                  | Some text -> Keeper_turn_system.with_bytes ~issued:turn_system text in
                let base_system_prompt = system.Keeper_turn_system.text in
                let extra_system_context_assembly =
                  Keeper_run_prompt.assemble_request_context
                    ~checkpoint_owner
                    ~system
                    ~post_tool_round
                    ~previous_assembly:acc.extra_system_context_assembly
                    ~dynamic_context_partition:(Some dynamic_context_partition)
                    ~existing_extra_system_context:
                      current_params.extra_system_context
                    ~blocks:(List.rev !recorded_blocks)
                  |> Keeper_context_assembly.with_memory_block
                       (Option.bind !ordinary_recall_evidence
                          (fun (rendered : Keeper_memory_os_recall.rendered_recall) ->
                             rendered.memory_block))
                in
                (* The writers of the System's world articles and of every
                   block this request sends go on the
                   session record before it is sent; a request whose writers
                   cannot go on it is not sent (RFC
                   a-turn-that-read-others-text-asks-before-acting-outward §3.5). *)
                match
                  Keeper_tool_entry.record_input_writers ~config ~meta
                    (Keeper_request_writers.system_writers system
                     @ Keeper_request_writers.of_assembly extra_system_context_assembly)
                with
                | Error error ->
                  Agent_core.Hooks.HookFailed
                    { stage = Before_turn_params
                    ; detail = Agent_core.Error.to_string error }
                | Ok () ->
                let carries_personal_memory =
                  Keeper_context_assembly.has_connector_personal_memory extra_system_context_assembly
                in
                let ctx = extra_system_context_assembly.extra_system_context in
                let effective_system_prompt = Keeper_context_assembly.effective_system_prompt
                    ~base_text:base_system_prompt extra_system_context_assembly in
                let recorded_blocks_for_receipt =
                  Keeper_context_assembly.logical_blocks extra_system_context_assembly
                in
                (* The assembled text exists only here. The turn record keeps
                   each block's bytes and digest, which answers "how much" but
                   never "what", so an operator asking what this keeper is being
                   told had no answer short of the provider's wire log. Capture
                   overwrites one file per keeper: the blocks are stable turn to
                   turn, so the turn that just assembled is what the next one
                   will assemble, and keeping only the last bounds the store. *)
                (* Only a request that does not follow this turn's tool results
                   writes the capture. That request carries every block. One
                   that follows tool results carries only the System
                   observations and the blocks
                   [Prompt_block_id.injected_on_post_tool_round] keeps, and
                   writing it replaced the record of what this keeper was told
                   with the tool loop's remainder (#53551). An empty block list
                   cannot mark that request: the System observations ride it
                   too. *)
                (if not post_tool_round
                 then (
                   let capture_assembly = Keeper_context_assembly.without_connector_personal_memory
                     extra_system_context_assembly in
                   let blocks = Keeper_context_assembly.logical_blocks capture_assembly in
                   let ordinary_memory_ids =
                     match List.assoc_opt Prompt_block_id.Memory_os_recall blocks, !ordinary_recall_evidence with
                     | None, _ -> Some []
                     | Some text, Some rendered when String.equal text rendered.text ->
                       Some rendered.inline_memory_ids
                     | Some _, _ -> None
                   in
                   Keeper_prompt_capture.write
                     ~ordinary_memory_ids
                     ~config
                     ~keeper:meta.name
                     ~trace_id:(Keeper_id.Trace_id.to_string meta.runtime.trace_id)
                     (* [turn] is the cumulative AGENT_CORE provider round.
                        The TurnRecord join key uses the admitted keeper turn,
                        which is stable across every provider round in this
                        run. Stamping the provider round here made one request
                        read as #721 in last-prompt and #13 in turn-records. *)
                     ~absolute_turn:keeper_turn_id
                     ~blocks:(match capture_assembly.system_prompt with
                       | None -> blocks
                       | Some issued -> (Prompt_block_id.Keeper_instructions, issued.base_text)
                           :: blocks)
                     ~assembled:capture_assembly.extra_system_context
                     ~system_prompt:capture_assembly.system_prompt));
                if consumed_operator_note
                then
                  Keeper_operator_note.mark_consumed
                    ~config
                    ~keeper:meta.name
                    ~absolute_turn:keeper_turn_id;
                (* AGENT_CORE treats [None] in AdjustParams as "keep the base
                   config", so strict choices must be explicitly relaxed.
                   Tools remain available, but the model may finish without
                   another forced tool call. *)
                let tool_choice =
                  relax_strict_tool_choice_for_keeper current_params.tool_choice
                in
                let lane = computed_turn_lane in
                record_tool_assignment ~turn ~tool_list:schema_filter ~lane;
                Keeper_run_tools_hook_accumulator.record_requested_tool_names
                  acc
                  schema_filter;
                acc.tool_surface
                <- { turn_lane = lane
                   ; config_root
                   ; runtime_config_path
                   };
                let thinking_enabled_effective =
                  match current_params.enable_thinking with
                  | Some b -> Some b
                  | None -> Keeper_config.keeper_enable_thinking ()
                in
                Keeper_tool_call_log.set_turn_context
                  ~cell:turn_ctx_cell
                  ~answer_source_ids
                  ~agent_name:meta.name
                  ~turn_kind
                  ~lane:
                    (Keeper_agent_tool_surface.turn_lane_to_string lane)
                  ?tool_choice:
                    (Option.map
                       (fun choice ->
                          Yojson.Safe.to_string
                            (Agent_core.Types.tool_choice_to_json choice))
                       tool_choice)
                  ?thinking_enabled:thinking_enabled_effective
                  ~prompt_fingerprint:prompt_metrics.fingerprint
                  ~trace_id:(Keeper_id.Trace_id.to_string meta.runtime.trace_id)
                  ~session_id:(Keeper_id.Trace_id.to_string meta.runtime.trace_id)
                  ~turn
                  ~keeper_turn_id
                  ?task_id:
                    (Option.map Keeper_id.Task_id.to_string acc.meta.current_task_id)
                  ~sandbox_profile:meta.sandbox_profile
                  ~sandbox_root:workspace_root
                  ~sandbox_roots:(Keeper_alerting_path.sandbox_roots ~meta)
                  ~network_mode:meta.network_mode
                  ~runtime_profile:runtime_id_string
                  ();
                (ignore hook_t0;
                 Keeper_registry.set_turn_decision_stage
                   ~observation_token
                   ~base_path:config.base_path
                   meta.name
                   Keeper_registry.Decision_active_tool_policy_selected;
                 Keeper_registry.set_turn_phase
                   ~observation_token
                   ~base_path:config.base_path
                   meta.name
                   (Keeper_registry.Packed Keeper_registry.Turn_routing);
                 (* [mark_turn_provider_attempt_started] writes the
                   decision stage and then the executing phase
                   ([proofs/turn_phase/TurnPhaseLaws.v]:
                   Ktc_select_tool_policy, Ktc_enter_executing).
                   The stage and the routing phase are also written
                   above, so a reader between the two calls sees
                   routing with the policy already selected.  The
                   [ktc_step] composite sub-model does not model
                   transitions through the routing phase. *)
                 Keeper_registry.mark_turn_provider_attempt_started
                   ~observation_token
                   ~base_path:config.base_path
                   meta.name);
                (* #20936: snapshot this agent-core turn's
                   assembly into the accumulator the receipt/TurnRecord
                   writer reads. Appended blocks hash their raw appended
                   text; Keeper instructions reuse the prompt-metrics fingerprint
                   (sha256 of the sanitized rendered system prompt) —
                   the digest the prompt store already records. *)
                let sha256_hex text =
                  Agent_core_sha256.(digest_string text |> to_hex)
                in
                let keeper_instruction_blocks =
                  match Inference_utils.sanitize_text_utf8 base_system_prompt with
                  | "" -> []
                  | text ->
                    [ { Turn_record.block = Prompt_block_id.Keeper_instructions
                      ; bytes = String.length text
                      ; digest = sha256_hex text
                      }
                    ]
                in
                acc.prompt_blocks
                <- keeper_instruction_blocks
                   @ List.map
                       (fun (block, text) ->
                          { Turn_record.block
                          ; bytes = String.length text
                          ; digest = sha256_hex text
                          })
                       recorded_blocks_for_receipt;
                acc.extra_system_context_assembly <- Some extra_system_context_assembly;
                let extra_context_receipt = extra_system_context_assembly.receipt in
                (match runtime_manifest_context, runtime_manifest_append with
                 | Some manifest_context, Some append_manifest ->
                   let post_tool_context = post_tool_round in
                   append_manifest
                     (Keeper_runtime_manifest.make_for_context
                        manifest_context
                        ~event:Keeper_runtime_manifest.Context_injected
                        ~agent_core_turn_count:turn
                        ~runtime_id:runtime_id_string
                        ~status:
                          (if post_tool_context
                           then "post_tool_context_injection"
                           else "pre_tool_context_injection")
                        ~decision:
                          (Keeper_runtime_manifest.with_payload_role
                             ~payload_role:Keeper_runtime_manifest.Model_input
                             (`Assoc
                               [ ( "agent_core_turn", `Int turn )
                               ; ( "post_tool_context_injection",
                                   `Bool post_tool_context )
                               ; ( "last_tool_result_count",
                                   `Int (List.length last_tool_results) )
                               ; ( "prompt_block_count",
                                   `Int (List.length acc.prompt_blocks) )
                               ; ( "extra_system_context_digest",
                                   Json_encode.string_opt
                                     (Option.map
                                        (fun (receipt : Keeper_context_assembly.receipt) -> receipt.sha256)
                                        extra_context_receipt) )
                               ; ( "extra_system_context_computed_size",
                                   Json_encode.int_opt
                                     (Option.map
                                        (fun (receipt : Keeper_context_assembly.receipt) -> receipt.bytes)
                                        extra_context_receipt) )
                               ; ( "extra_system_context_partition",
                                   match extra_system_context_assembly.receipt with
                                   | None -> `Null
                                   | Some receipt -> Keeper_context_assembly.receipt_to_json receipt )
                               ; ( "system_prompt_partition",
                                   match extra_system_context_assembly.system_prompt with
                                   | None -> `Null
                                   | Some issued -> Keeper_context_assembly.system_prompt_receipt_to_json issued )
                               ]))
                        ())
                 | _ -> ());
                (* Phase O observability: capture the effective AGENT_CORE request
                   boundary after keeper-owned context injection has finalized
                   [extra_system_context]. *)
                (if not carries_personal_memory then Keeper_wire_capture.capture_request
                  ~base_path:config.base_path
                  ~keeper_name:meta.name
                  ~turn_id:keeper_turn_id
                  ~trace_id:meta.runtime.trace_id
                  ~agent_core_turn:turn
                  ~system_prompt:effective_system_prompt
                  ~extra_system_context:ctx
                  ~user_message
                  ~history_messages:messages
                  ~tools:offered_tools
                  ());
                Eio.Fiber.yield ();
                emit_request_prompt_metrics ();
                let extra_system_context, extra_outside_context =
                  match checkpoint_owner with
                  | Runtime_execution.Masc_agent_core ->
                    Keeper_context_assembly.split_outside_context
                      extra_system_context_assembly
                  | Runtime_execution.Official_client -> ctx, None
                in
                acc.issued_ordinary_digest <-
                  (let ordinary_digest =
                     Option.bind !ordinary_recall_evidence
                       (fun (rendered : Keeper_memory_os_recall.rendered_recall) ->
                          Option.map (fun proof -> rendered.text, proof) rendered.ordinary_digest)
                   in
                   match ordinary_digest, extra_outside_context with
                   | Some (text, proof), Some outside
                     when not carries_personal_memory
                          && List.exists
                               (fun (id, block) ->
                                  Prompt_block_id.equal id Prompt_block_id.Memory_os_recall
                                  && String.equal block text)
                               extra_system_context_assembly.blocks ->
                     Some (outside, proof)
                   | Some _, Some _ | None, _ | Some _, None -> None);
                acc.issued_world_recall <-
                  (match !host_world_recall, extra_system_context,
                         extra_system_context_assembly.dynamic_context_partition with
                   | Some { world_facts = (_ :: _ as facts); text }, Some system_text, Some partition
                     when not carries_personal_memory && checkpoint_owner = Runtime_execution.Masc_agent_core ->
                     let sections = Keeper_context_layers.sections partition
                       |> List.filter (fun (section : Keeper_context_layers.section) ->
                            section.section_source = Unattributed Host_workspace_recall) in
                     (match sections with
                      | [ section ] when String.equal section.section_text text -> Some (system_text, facts)
                      | _ -> None)
                   | _, _, _ -> None);
                Agent_core.Hooks.AdjustParams
                  { current_params with
                    extra_system_context
                  ; extra_outside_context
                  ; system_prompt_override = Keeper_context_assembly.system_prompt_override
                      ~previous:current_params.system_prompt_override extra_system_context_assembly
                  ; tool_choice
                  })
              | (Agent_core.Hooks.BeforeTurn _ | Agent_core.Hooks.AfterTurn _ | Agent_core.Hooks.AfterRestoredTurn _ | Agent_core.Hooks.PreToolUse _ | Agent_core.Hooks.PostToolUse _ | Agent_core.Hooks.PostToolUseFailure _ | Agent_core.Hooks.OnStop _ | Agent_core.Hooks.OnError _ | Agent_core.Hooks.OnToolError _) as _event -> Agent_core.Hooks.Continue))
      }
    in
    let composed_hooks = Agent_core.Hooks.compose ~outer:before_turn_hook ~inner:base_hooks in
    (* Clear any open preview entry when a pre_tool_use hook blocks execution,
       since neither PostToolUse nor PostToolUseFailure runs for blocked calls. *)
    let hooks =
      match composed_hooks.pre_tool_use with
      | None -> composed_hooks
      | Some pre_hook ->
        { composed_hooks with
          pre_tool_use =
            Some
              (fun event ->
                let decision = pre_hook event in
                (match decision with
                 | Agent_core.Hooks.Block _ ->
                   (match event with
                    | Agent_core.Hooks.PreToolUse { invocation; tool_name; _ } ->
                      Keeper_turn_preview.note_tool_finished
                        ~writer:preview
                        ~now:(Time_compat.now ())
                        ~tool_use_id:
                          (Some (Agent_core.Tool_contract.Invocation.tool_use_id invocation))
                        ~tool_name
                    | Agent_core.Hooks.BeforeTurn _
                    | Agent_core.Hooks.BeforeTurnParams _
                    | Agent_core.Hooks.AfterTurn _
                    | Agent_core.Hooks.AfterRestoredTurn _
                    | Agent_core.Hooks.PostToolUse _
                    | Agent_core.Hooks.PostToolUseFailure _
                    | Agent_core.Hooks.OnStop _
                    | Agent_core.Hooks.OnError _
                    | Agent_core.Hooks.OnToolError _ -> ())
                 | Agent_core.Hooks.Continue
                 | Agent_core.Hooks.AdjustParams _
                 | Agent_core.Hooks.ElicitInput _
                 | Agent_core.Hooks.ElicitToolApproval _
                 | Agent_core.Hooks.Nudge _
                 | Agent_core.Hooks.HookFailed _ -> ());
                decision)
        }
    in
    let model_input_projection messages =
      (* Stored Tool results are already the canonical provider-bound
         representation. Fetching their bytes here would undo externalization
         and make one large result expand every later provider request. *)
      project_model_input
        ~base_path:ctx.config.base_path
        ~gate_replay_evidence
        messages
    in
    Ok
      { tools = built_tools
      ; agent_core_tools = ctx.agent_core_tools
      ; identity_tool_index = ctx.identity_tool_index
      ; tool_reach = ctx.tool_reach
      ; on_demand_tool_names = ctx.on_demand_tool_names
      ; result_bounds = ctx.result_bounds
      ; project_for_runtime = ctx.project_for_runtime
      ; agent_cell = ctx.agent_cell
      ; cleanup = keeper_tools_cleanup
      ; terminal_effect_state
      ; model_message
      ; hooks
      ; on_runtime_attempt
      ; on_memory_capacity_refusal
      ; fork_history
      ; observe_tool_round = (fun () -> Request_round.restored position)
      ; model_input_projection
      ; media_readers = ctx.media_readers
      ; stage_skill_delivery_on_wire
      ; observe_official_client_result_handoff
      ; observe_official_client_native_action
      ; observe_official_client_usage_report
      ; spend_attempts = (fun () -> Keeper_turn_spend.attempts !spend)
      ; acc
      ; skill_projection_diagnostics
      ; receipt_agent_core_turn_count_ref
      ; receipt_model_used_ref
      ; receipt_stop_reason_ref
      ; receipt_runtime_observation_ref
      ; receipt_lane_attempt_index_ref
      ; receipt_response_text_present_ref
      }
;;
