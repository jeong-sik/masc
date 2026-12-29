open Result.Syntax
module Host = Keeper_official_client_host

type turn =
  { runtime_label : string
  ; keeper_name : string
  ; keeper_turn_id : int option
  ; runtime_id : string
  ; ordinal : int
  ; turns_used : int
  ; started_at : float
  ; hooks : Agent_core.Hooks.hooks
  }

type answer =
  { id : string
  ; model : string
  ; session_id : string
  ; resumed : bool
  ; stop_reason : Agent_core.Types.stop_reason
  ; content : Llm_provider.Types.content_block list
  ; usage : Agent_core.Types.api_usage option
  ; cache : Agent_core.Types.reported_cache_usage option
  ; usage_scope : Runtime_usage_scope.t
  ; request_context : Runtime_observation.request_context option
  ; opening_request : Runtime_observation.opening_request option
  ; context_window : int option
  }

let content ~text ~images =
  let images =
    List.map
      (fun (media_type, bytes) ->
         Agent_core.Types.Image
           { media_type; source = Llm_provider.Types.Base64 (Base64.encode_string bytes) })
      images
  in
  match text, images with
  | "", _ :: _ -> images
  | _, _ -> Agent_core.Types.Text text :: images
;;

let response ~latency_ms answer : Agent_core.Types.api_response =
  { id = answer.id
  ; model = answer.model
  ; unreadable_tool_uses = []
  ; stop_reason = answer.stop_reason
  ; content = answer.content
  ; usage = answer.usage
  ; telemetry =
      Some
        { Agent_core.Types.default_inference_telemetry with
          request_latency_ms = Some latency_ms
        ; canonical_model_id = Some answer.model
        ; reported_cache_usage = answer.cache
        }
  }
;;

let recorded_attempt ~keeper_name ~keeper_turn_id ~runtime_id ~latency_ms error =
  let capture =
    Runtime_observation.create_attempt_capture ~keeper_name ?turn_id:keeper_turn_id ~runtime_id ()
  in
  Runtime_observation.record_attempt_terminal capture ~latency_ms ~error;
  capture
;;

(* The client owns its loop and its session, so what Agent Core would name
   (a checkpoint, a trace, a tool boundary) is absent. *)
let run_result ~session_id ~session_resumed ~turns ~stop_reason ~runtime_observation response =
  { Runtime_agent.response
  ; checkpoint = None
  ; session_id
  ; session_resumed
  ; turns
  ; trace_ref = None
  ; run_validation = None
  ; runtime_observation = Some runtime_observation
  ; cooperative_boundary = None
  ; stop_reason
  }
;;

let host_stop_result
      ~keeper_name
      ?keeper_turn_id
      ~runtime_id
      ~model
      ~session_id
      ~turn_id
      ~provider_turn_ordinal
      ~turns_used
      ~latency_ms
      ~request_context
      (stop : Host.host_stop)
  =
  let stopped stop_reason =
    let capture =
      recorded_attempt ~keeper_name ~keeper_turn_id ~runtime_id ~latency_ms None
    in
    let runtime_observation =
      Runtime_observation.runtime_observation_of_capture
        ~selected_model:(Some model)
        ~capture
        ~attempt_details_source:"official_client_host_stop"
        ?request_context
        ()
    in
    Ok
      (run_result ~session_id ~session_resumed:None ~turns:turns_used ~stop_reason
         ~runtime_observation
         { Agent_core.Types.id = turn_id
         ; model
         ; unreadable_tool_uses = []
         ; stop_reason = EndTurn
         ; content = []
         ; usage = None
         ; telemetry =
             Some
               { Agent_core.Types.default_inference_telemetry with
                 canonical_model_id = Some model
               }
         })
  in
  match stop with
  | Terminal_tool_boundary
      { outcome = Terminal_failed { failure_class; effect_disposition; detail }; _ } ->
    Error
      (Keeper_internal_error.core_error_of_masc_internal_error
         (Keeper_internal_error.Terminal_effect_failed
            { failure_class; effect_disposition; detail }))
  | Terminal_tool_boundary { outcome = Terminal_completed; _ } ->
    stopped (Runtime_agent.Completed { provider_turn_ordinal })
  | Terminal_tool_boundary { outcome = Durable_stimulus_deferred; _ } ->
    stopped (Runtime_agent.Yielded_to_durable_stimulus { turns_used; provider_turn_ordinal })
;;

(* The wall clock can be set back while the client runs. *)
let latency_ms turn =
  Int.of_float (Float.max 0.0 ((Time_compat.now () -. turn.started_at) *. 1000.0))
;;

let completion_hooks { runtime_label; keeper_name; ordinal; hooks; _ } response =
  Host.invoke_turn_completion_hooks ~runtime_label ~keeper_name ~turn_count:ordinal ~hooks response
;;

let completed ?client_session turn ~source ~settle answer =
  let latency_ms = latency_ms turn in
  let response = response ~latency_ms answer in
  let* () = completion_hooks turn response in
  let+ () = settle () in
  let { keeper_name; keeper_turn_id; runtime_id; ordinal; turns_used; _ } = turn in
  let capture =
    recorded_attempt ~keeper_name ~keeper_turn_id ~runtime_id
      ~latency_ms:(Some latency_ms) None
  in
  let runtime_observation =
    Runtime_observation.runtime_observation_of_capture
      ~selected_model:(Some answer.model)
      ~capture
      ~attempt_details_source:source
      ~usage_scope:answer.usage_scope
      ?request_context:answer.request_context
      ?opening_request:answer.opening_request
      ?client_session
      ?reported_context_window:answer.context_window
      ()
  in
  run_result ~session_id:answer.session_id ~session_resumed:(Some answer.resumed)
    ~turns:turns_used
    ~stop_reason:(Runtime_agent.Completed { provider_turn_ordinal = ordinal })
    ~runtime_observation response
;;

let stopped turn ~model ~session_id ~turn_id ~request_context ~settle stop =
  let { keeper_name; keeper_turn_id; runtime_id; ordinal; turns_used; _ } = turn in
  let result =
    host_stop_result ~keeper_name ?keeper_turn_id ~runtime_id ~model ~session_id ~turn_id
      ~provider_turn_ordinal:ordinal ~turns_used ~latency_ms:(Some (latency_ms turn))
      ~request_context stop
  in
  let* () =
    match result with
    | Error _ -> Ok ()
    | Ok { Runtime_agent.response; _ } -> completion_hooks turn response
  in
  let* () = settle () in
  result
;;

let refused_over_http turn ~source ~status ~sent ~received =
  let { runtime_label; keeper_name; keeper_turn_id; runtime_id; _ } = turn in
  let latency_ms = Int.of_float (Mtime.Span.to_float_ns (Mtime.span sent received) /. 1e6) in
  let capture =
    recorded_attempt ~keeper_name ~keeper_turn_id ~runtime_id
      ~latency_ms:(Some latency_ms)
      (Some (Printf.sprintf "%s reported HTTP %d" runtime_label status))
  in
  Runtime_observation.runtime_observation_of_capture
    ~selected_model:None
    ~capture
    ~attempt_details_source:source
    ()
;;
