(** Keeper_hooks_agent_core — the Agent Core hooks of a Keeper turn.

    Each hook event has one place here. What a response leaves behind is in
    {!Keeper_hooks_agent_core_response}, and what a tool call leaves behind in
    {!Keeper_hooks_agent_core_tool_call}. Cost is telemetry and never refuses a
    tool call. External effects are authorized at the normalized execution
    boundary and not here. *)

include Keeper_hooks_agent_core_types
include Keeper_hooks_agent_core_response_metrics
include Keeper_hooks_agent_core_cost_events
module Response = Keeper_hooks_agent_core_response
module Tool_call = Keeper_hooks_agent_core_tool_call

(* Resolvers and client counters supply only whole samples. Only the
   response hook can record a partial report from a provider frame. *)
let emit_cost_event ~masc_root ~agent_name ~task_id ~trace_id ~keeper_turn_id
      ~agent_core_turn_ordinal ~model ~usage =
  Keeper_hooks_agent_core_cost_events.emit_cost_event
    ~masc_root ~agent_name ~task_id ~trace_id ~keeper_turn_id ~agent_core_turn_ordinal
    ~model ~usage:(Sample usage) ?request_capture_id:None
;;

let sse_turn_complete = "keeper_turn_complete"

let broadcast_resolved_turn_complete
      ~keeper_name
      ~turn
      ~tool_calls_made
      ~total_turns
      ~(usage_resolution : Keeper_usage_resolution.t)
      ~wire_prompt_tokens
  =
  let wire_field pick =
    match wire_prompt_tokens with
    | Some tokens -> `Int (pick tokens)
    | None -> `Null
  in
  let usage_field field =
    match usage_resolution.delta with
    | Some usage -> `Int (field usage)
    | None -> `Null
  in
  (* A cache count the runtime did not report is null, as with no delta. *)
  let cache_field field =
    match usage_resolution.delta with
    | Some usage -> Json_encode.int_opt (field usage)
    | None -> `Null
  in
  let cost_usd =
    match usage_resolution.delta with
    | Some { cost_usd = Some cost; _ } -> `Float cost
    | Some { cost_usd = None; _ } | None -> `Null
  in
  Sse_announcement.send ~event:sse_turn_complete ~keeper_name (fun () ->
    Keeper_event_topic.of_keeper_name keeper_name
    |> Option.iter (fun about ->
      Sse.broadcast
        ~about
        (`Assoc
            [ key_type, `String sse_turn_complete
            ; key_name, `String keeper_name
            ; key_turn, `Int turn
            ; key_model_used, `Null
            ; ( key_input_tokens
              , usage_field (fun usage -> usage.Keeper_usage_resolution.input_tokens) )
            ; ( key_output_tokens
              , usage_field (fun usage -> usage.Keeper_usage_resolution.output_tokens) )
            ; key_cost_usd, cost_usd
            ; key_tool_calls_made, `Int tool_calls_made
            ; ( key_cache_read_tokens
              , cache_field (fun usage ->
                  usage.Keeper_usage_resolution.cache_read_input_tokens) )
            ; ( key_cache_creation_tokens
              , cache_field (fun usage ->
                  usage.Keeper_usage_resolution.cache_creation_input_tokens) )
            ; key_cache_n, wire_field fst
            ; key_prompt_n, wire_field snd
            ; key_total_turns, `Int total_turns
            ; "usage_resolution", Keeper_usage_resolution.to_json usage_resolution
            ; key_ts_unix, `Float (Time_compat.now ())
            ])))
;;

type tool_stream_observation =
  | Attempt_effect of Keeper_provider_attempt_effect.t
  | Runtime_attempt_started of
      { runtime_id : string
      ; lane_attempt_index : int
      ; checkpoint_owner : Runtime_execution.checkpoint_owner
      }
  | Turn_collected of
      { turn : int
      ; tool_source_map : Agent_core.Hooks.admitted_tool_source_map
      }
  | Turn_restored of
      { turn : int
      ; response : Agent_core.Types.api_response
      ; tool_source_map : Agent_core.Hooks.admitted_tool_source_map
      }
  | Client_reported of
      { attempt : Runtime_attempt.t
      ; event : Keeper_client_event.t
      }
  | Turn_closed_without_sources of { turn : int }

type tool_result_commit_policy = Require_commit | Observe_commit

let make_hooks
    ?operation_id
    ?preview
    ?(tool_reach = fun (_ : string) -> None)
    ?observation_token
    ~(config : Workspace.config)
    ~(meta_ref : Keeper_meta_contract.keeper_meta ref)
    ~(turn_ctx_cell : Keeper_tool_call_log.turn_ctx_cell)
    ~(trace_id : string)
    ~(keeper_turn_id : int)
    ?(on_tool_stream_observation : tool_stream_observation -> unit = fun _ -> ())
    ?(current_runtime_attempt = fun () -> None)
    ?(current_attempt_usage = fun () -> None)
    ?(reserve_response_capture = fun ~runtime_attempt:_ ~turn:_ -> None)
    ?(on_after_turn_response :
        response:Agent_core.Types.api_response -> unit =
        fun ~response:_ -> ())
    ?(on_agent_core_response_usage :
        task_id:string option -> response_id:string -> ordinal:int -> model:string ->
        Keeper_usage_resolution.sample option -> unit =
        fun ~task_id:_ ~response_id:_ ~ordinal:_ ~model:_ _ -> ())
    ?attribute_tool_input
    ?(on_tool_executed : Tool_call.on_executed =
        fun ~tool_name:_ ~input:_ ~output_text:_ ~progress_io_fingerprints:_ ~execution_evidence:_ ~observation:_ ~disposition:_
          ~duration_ms:_ ~provider:_ ~typed_outcome:_ -> ())
    ?tool_result_commit_required
    ?on_tool_result_ready
    ?(trajectory_acc : Trajectory.accumulator option)
    ()
  : Agent_core.Hooks.hooks =
  let responses : Response.t =
    { meta_ref
    ; operation_id
    ; trace_id
    ; keeper_turn_id
    ; trajectory = trajectory_acc
    ; current_runtime_attempt
    ; current_attempt_usage
    ; reserve_response_capture
    ; on_usage = on_agent_core_response_usage
    }
  in
  let tool_calls : Tool_call.t =
    { config
    ; meta_ref
    ; turn_ctx_cell
    ; trace_id
    ; keeper_turn_id
    ; trajectory = trajectory_acc
    ; attribute_input = attribute_tool_input
    ; row_required =
        Option.value
          tool_result_commit_required
          ~default:(fun () -> Option.is_some on_tool_result_ready)
    ; on_result_ready = on_tool_result_ready
    ; on_executed = on_tool_executed
    }
  in
  let keeper_name () = (!meta_ref).name in
  let record_progress event_kind =
    Keeper_registry.record_turn_progress
      ~observation_token
      ~base_path:config.base_path
      (keeper_name ())
      ~event_kind
  in
  let tool_use_id invocation =
    Some (Agent_core.Tool_contract.Invocation.tool_use_id invocation)
  in
  (* The preview is what a reader of a running turn sees at a glance. *)
  let preview_tool_finished ~invocation ~tool_name =
    Keeper_turn_preview.note_tool_finished
      ~writer:preview
      ~now:(Time_compat.now ())
      ~tool_use_id:(tool_use_id invocation)
      ~tool_name
  in
  (* Calls that ended since the last response, for the live event of the next. *)
  let tool_calls_made = ref 0 in
  let observe : Agent_core.Hooks.hook_event -> unit = function
    | BeforeTurn _ ->
      record_progress "agent_core_before_turn";
      (* Every agent-core turn sends one provider request. Without this the
         preview kept the previous turn's tool as its activity for the whole
         wait. *)
      Keeper_turn_preview.note_request ~writer:preview ~now:(Unix.gettimeofday ())
    | BeforeTurnParams _ -> ()
    | AfterTurn { turn; response; tool_source_map } ->
      on_tool_stream_observation
        (match tool_source_map with
         | Some tool_source_map -> Turn_collected { turn; tool_source_map }
         | None -> Turn_closed_without_sources { turn });
      on_after_turn_response ~response;
      record_progress "agent_core_after_turn";
      Keeper_turn_preview.note_text
        ~writer:preview
        ~now:(Unix.gettimeofday ())
        (Response.visible_text response.content);
      Response.record responses ~turn ~tool_calls_made:!tool_calls_made response;
      tool_calls_made := 0
    | AfterRestoredTurn { turn; response; tool_source_map } ->
      (* A turn resumed in a new process. Its usage, cost and preview were
         recorded when it was collected; what this process lacks is where each
         admitted ToolUse stood among the provider's calls, which the stream
         projection needs before the turn's tools report their executions
         (#30728). No stream is replayed, so the journaled admission seals the
         turn, not streamed blocks. *)
      on_tool_stream_observation (Turn_restored { turn; response; tool_source_map })
    | PreToolUse { invocation; tool_name; _ } ->
      (* Hooks composed around these run first and a refused call never
         reaches this one, so this is where the tool's execution starts. *)
      Keeper_turn_preview.note_tool_started
        ~writer:preview
        ~now:(Time_compat.now ())
        ~tool_use_id:(tool_use_id invocation)
        ~tool_name
        ~cohort:(Some (Agent_core.Tool_contract.Invocation.schedule invocation))
        ~reach:(tool_reach tool_name)
    | PostToolUse { invocation; tool_name; input; output; duration_ms; _ } ->
      (* The preview is written beside the progress stamp, so the two facts
         cannot drift apart. *)
      record_progress ("tool_completed:" ^ tool_name);
      preview_tool_finished ~invocation ~tool_name;
      incr tool_calls_made;
      Tool_call.answered tool_calls ~invocation ~tool_name ~input ~output ~duration_ms
    | PostToolUseFailure { invocation; tool_name; input; stage; duration_ms; error } ->
      Log.Keeper.debug ~keeper_name:(keeper_name ()) "tool_use_failure: %s" tool_name;
      (match stage with
       | Execution ->
         (* [PostToolUse] fired for this call. It closed the preview's
            activity, where a second close could end an anonymous sibling of
            the same tool, and wrote the row. *)
         record_tool_use_failure ~keeper_name:(keeper_name ()) ~tool_name
       | Validation_before_execution ->
         preview_tool_finished ~invocation ~tool_name;
         Tool_call.refused tool_calls ~invocation ~tool_name ~input ~error ~duration_ms
       | Cancelled_during_execution ->
         preview_tool_finished ~invocation ~tool_name;
         Tool_call.cancelled tool_calls ~invocation ~tool_name ~input ~error ~duration_ms)
    | OnStop { reason; _ } ->
      Otel_metric_store.inc_counter
        Keeper_metrics.(to_string Agent_coreOnStop)
        ~labels:
          [ label_keeper, keeper_name (); label_stop_reason, stop_reason_to_label reason ]
        ()
    | OnError { detail; context; _ } ->
      let keeper_name = keeper_name () in
      record_callback_failure ~keeper_name ~callback:callback_label_on_error;
      Log.Keeper.error ~keeper_name "on_error: %s (context: %s)" detail context
    | OnToolError { tool_name; _ } ->
      let keeper_name = keeper_name () in
      (* This event has opaque text and no failure class, so nothing is read
         out of a message that looks like JSON. The call's own line has the
         arguments and the class's level, and a second operator-facing line
         would add nothing. *)
      record_callback_failure ~keeper_name ~callback:callback_label_on_tool_error;
      Log.Keeper.debug ~keeper_name "tool_error: %s" tool_name
  in
  let hook =
    Some
      (fun event ->
         observe event;
         Agent_core.Hooks.Continue)
  in
  { before_turn = hook
  ; before_turn_params = None
  ; after_turn = hook
  ; pre_tool_use = hook
  ; post_tool_use = hook
  ; post_tool_use_failure = hook
  ; on_stop = hook
  ; on_error = hook
  ; on_tool_error = hook
  }
;;
