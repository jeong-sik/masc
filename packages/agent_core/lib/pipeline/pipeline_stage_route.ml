open Agent_types

let _log = Log.create ~module_name:"pipeline_stage_route" ()

(* The admitted body's serialisation walks every message in the request. An
   agent may carry an executor that runs it elsewhere: the closure reads
   immutable request values and returns a result, and nothing in it needs
   this fiber. *)
let run_serialization agent f =
  match agent.serialization_executor with
  | Some executor -> executor.run f
  | None -> f ()
;;

let notify_attribution callback attribution =
  Option.iter (fun notify -> notify attribution) callback
;;

let binding_identity_error ?on_provider_failure detail =
  let error = Error.Config (InvalidConfig { field = "model_id"; detail }) in
  let detailed = Provider_failure_attribution.of_provider_configuration_error error in
  notify_attribution on_provider_failure detailed.provider_failure;
  detailed.error
;;

(* This stage refuses a request it will not dispatch: a missing output
   ceiling or reservation, an unsupported measurement, an invalid prepared
   request, a history the target must receive and cannot read. No provider
   read it, so it is not an unknown provider refusal -- a consumer that
   answers those by sending less would cut history for a request that never
   left. [Attempt_rejected] says what happened: this binding cannot take it,
   and another declared one may. *)
let rejected_before_dispatch message =
  Error.Api
    (Llm_provider.Retry.InvalidRequest
       { message; reason = Llm_provider.Retry.Attempt_rejected })
;;

(* A target that must receive foreign reasoning it cannot read refuses the
   history, not its configuration: the producing source can still send it, so
   the refusal is [Attempt_rejected] for this binding. The other refusals name
   corrupt provenance or a strict caller policy and stay configuration
   errors. *)
let validate_replay_continuity
      ?on_provider_failure ~on_reasoning_replay_exclusion ~binding ~source_change_policy
      ~tools_present ~provider_config messages =
  let module Projection = Llm_provider.Reasoning_history_projection in
  let boundary = Projection.Provider_dispatch {tools_present} in
  match Projection.validate_replay_continuity_for_provider_config
      ~source_change_policy ~boundary provider_config messages with
  | Ok {capability; disposition=Source_change_admitted drops} ->
    on_reasoning_replay_exclusion
      {Projection.boundary; target=capability.target; drops};
    Ok ()
  | Ok {disposition=(Preserve_reasoning | Caller_excluded_reasoning);_} -> Ok ()
  | Error (Projection.Required_reasoning_unreadable _ as refusal) ->
    let detailed = Provider_failure_attribution.of_request_validation_error ~binding
        (rejected_before_dispatch (Projection.error_to_string refusal)) in
    notify_attribution on_provider_failure detailed.provider_failure;
    Error detailed.error
  | Error (( Projection.Invalid_control_lowering _
           | Projection.Invalid_reasoning_target _
           | Projection.Invalid_reasoning_source _
           | Projection.Reasoning_source_on_non_assistant _
           | Projection.Invalid_response_replay _
           | Projection.Unbound_reasoning_artifact _
           | Projection.Incompatible_reasoning_artifact _
           | Projection.Invalid_reasoning_artifact_role _
           | Projection.Unsupported_reasoning_block _ ) as refusal) ->
    let error = Error.Config (InvalidConfig
      {field="reasoning_replay";
       detail=Projection.error_to_string refusal}) in
    let detailed = Provider_failure_attribution.of_provider_configuration_error error in
    notify_attribution on_provider_failure detailed.provider_failure;
    Error detailed.error
;;

let binding_identity_for_call agent provider_config =
  let transport =
    Binding_identity.transport_for_call ~injected:(Option.is_some agent.options.transport)
  in
  Binding_identity.of_provider_config ~transport provider_config
;;

let input_capacity_error ~binding ~message ~constraint_ ~reason =
  Provider_failure_attribution.of_request_validation_error
    ~binding
    (Error.Api (Llm_provider.Retry.InputCapacity { message; constraint_; reason }))
;;

let measurement_error ~binding ~constraint_ ~provider = function
  | Llm_provider.Count_tokens_sync.Input_count_failed
      (Llm_provider.Input_token_count.Transport http_error) ->
    Provider_failure_attribution.of_http_error ~binding ~provider http_error
  | Llm_provider.Count_tokens_sync.Input_count_failed
      (Llm_provider.Input_token_count.Unsupported { protocol; model_id }) ->
    (match constraint_ with
     | Some constraint_ ->
       input_capacity_error
         ~binding
         ~message:
           (Printf.sprintf
              "provider-native input measurement %s is unavailable for constrained model \
               %s"
              (Llm_provider.Input_token_count.show_protocol protocol)
              model_id)
         ~constraint_
         ~reason:(Llm_provider.Retry.Token_measurement_unavailable protocol)
     | None ->
       Provider_failure_attribution.of_request_validation_error
         ~binding
         (rejected_before_dispatch
            (Printf.sprintf
               "provider-native input measurement %s is unsupported for model %s"
               (Llm_provider.Input_token_count.show_protocol protocol)
               model_id)))
  | Llm_provider.Count_tokens_sync.Input_count_failed
      (Llm_provider.Input_token_count.Invalid_response { protocol; model_id; detail }) ->
    Provider_failure_attribution.of_response_parse_error
      ~binding
      (Error.Api
         (Llm_provider.Retry.InvalidRequest
            { message =
                Printf.sprintf
                  "invalid %s input measurement for model %s: %s"
                  (Llm_provider.Input_token_count.show_protocol protocol)
                  model_id
                  detail
            ; reason = Llm_provider.Retry.Json_parse_error
            }))
  | Llm_provider.Count_tokens_sync.Output_token_resolution_failed
      Llm_provider.Types.Required_output_token_ceiling_missing ->
    Provider_failure_attribution.of_request_validation_error
      ~binding
      (rejected_before_dispatch "prepared request has no effective output-token ceiling")
  | Llm_provider.Count_tokens_sync.Invalid_completion_request detail ->
    Provider_failure_attribution.of_request_validation_error
      ~binding
      (rejected_before_dispatch ("invalid prepared completion request: " ^ detail))
;;

let fit_error ~binding = function
  | Llm_provider.Complete.Context_limit_unknown { model_id } ->
    Provider_failure_attribution.of_request_validation_error
      ~binding
      (Error.Config
         (InvalidConfig
            { field = "max_context"
            ; detail = Printf.sprintf "model %s has no declared context limit" model_id
            }))
  | Llm_provider.Complete.Invalid_context_limit { model_id; max_context_tokens } ->
    Provider_failure_attribution.of_request_validation_error
      ~binding
      (Error.Config
         (InvalidConfig
            { field = "max_context"
            ; detail =
                Printf.sprintf
                  "model %s declares invalid context limit %d"
                  model_id
                  max_context_tokens
            }))
  | Llm_provider.Complete.Output_reservation_unknown { model_id } ->
    Provider_failure_attribution.of_request_validation_error
      ~binding
      (rejected_before_dispatch
         (Printf.sprintf "model %s has no effective output-token reservation" model_id))
  | Llm_provider.Complete.Context_window_exceeded
      { input_tokens; reserved_output_tokens; max_context_tokens } ->
    Provider_failure_attribution.of_request_validation_error
      ~binding
      (Error.Api
         (Llm_provider.Retry.ContextOverflow
            { message =
                Printf.sprintf
                  "prepared request requires %d input + %d reserved output tokens, limit \
                   %d"
                  input_tokens
                  reserved_output_tokens
                  max_context_tokens
            ; limit = Some max_context_tokens
            }))
  | Llm_provider.Complete.Serving_constraint_rejected { constraint_; reason } ->
    input_capacity_error
      ~binding
      ~message:"prepared request rejected by resolved serving constraint"
      ~constraint_
      ~reason:(Llm_provider.Retry.Serving_constraint_rejected reason)
;;

(* Probe validity uses calendar time. Counting may suspend across expiry,
   so each admission checks the evidence at its own boundary. *)
let now_unix_s clock = int_of_float (Pipeline_common.timestamp_now ?clock ())

let preflight_serving_constraint ~binding ~clock prepared =
  match Llm_provider.Complete.serving_constraint prepared with
  | None -> Ok ()
  | Some constraint_ ->
    (match Llm_provider.Serving_constraint.check_evidence ~now_unix_s:(now_unix_s clock) constraint_ with
     | Ok () -> Ok ()
     | Error reason ->
       Error
         (input_capacity_error
            ~binding
            ~message:"resolved serving-constraint evidence is not current"
            ~constraint_
            ~reason:(Llm_provider.Retry.Serving_constraint_rejected reason)))
;;

let finish_call ?on_provider_failure = function
  | Ok response ->
    notify_attribution on_provider_failure None;
    Ok response
  | Error (detailed : Provider_failure_attribution.detailed_error) ->
    notify_attribution on_provider_failure detailed.provider_failure;
    Error detailed.error
;;

let admit_provider_attempt callback binding =
  match callback with
  | None -> Ok ()
  | Some callback -> callback binding
;;

let provider_config_for_turn ?on_provider_failure ~turn_config agent =
  match agent.options.provider_config with
  | Some provider_config ->
    Ok (Agent_turn.provider_config_with_agent_config ~config:turn_config provider_config
        |> Llm_provider.Provider_config.freeze_for_request)
  | None ->
    let error =
      Error.Config
        (Error.InvalidConfig
           { field = "provider_config"
           ; detail = "an exact provider configuration is required"
           })
    in
    let detailed = Provider_failure_attribution.of_provider_configuration_error error in
    notify_attribution on_provider_failure detailed.provider_failure;
    Error detailed.error
;;

(* The measurement spent the caller's whole window; the next stage is not
   sent. *)
let window_spent_by_the_measurement ~operation ~parameter ~seconds ~phase ~next_stage =
  Llm_provider.Http_error.TimeoutError
    { message =
        Printf.sprintf
          "%s deadline exceeded after %.17gs in the count-tokens request, before the %s \
           was sent (Pipeline_stage_route.%s)"
          parameter
          seconds
          next_stage
          operation
    ; phase
    }
;;

(* Local failures before any returned transport outcome retain only a known
   native body. An injected transport owns its own projection. *)
let before_completion agent serialized result =
  match agent.options.transport with
  | None -> Llm_provider.Complete.serialized_outcome serialized result
  | Some _ -> Llm_provider.Completion_outcome.before_serialization result
;;

(* Pre-generation HTTP size refusals eligible for in-run request narrowing.
   Only typed context-overflow and provider body-size refusals qualify; every
   other API, provider, config, or internal error answers immediately. *)
let is_pre_generation_size_refusal = function
  | Error.Api (Llm_provider.Retry.ContextOverflow _)
  | Error.Api
      (Llm_provider.Retry.InvalidRequest
         { reason = Llm_provider.Retry.Request_body_refused_by_provider _; _ }) -> true
  | Error.Api
      ( Llm_provider.Retry.InvalidRequest
          { reason =
              ( Llm_provider.Retry.Json_parse_error
              | Llm_provider.Retry.Attempt_rejected
              | Llm_provider.Retry.Refusal_body_not_received
              | Llm_provider.Retry.Unknown_invalid_request
              | Llm_provider.Retry.Unclassified_status _ )
          ; _
          }
      | Llm_provider.Retry.InputCapacity _
      | Llm_provider.Retry.RateLimited _
      | Llm_provider.Retry.Overloaded _
      | Llm_provider.Retry.ServerError _
      | Llm_provider.Retry.AuthError _
      | Llm_provider.Retry.AuthorizationError _
      | Llm_provider.Retry.PaymentRequired _
      | Llm_provider.Retry.NotFound _
      | Llm_provider.Retry.NetworkError _
      | Llm_provider.Retry.Connect_failed _
      | Llm_provider.Retry.Timeout _ )
  | Error.Provider _
  | Error.Agent _
  | Error.Mcp _
  | Error.Config _
  | Error.Serialization _
  | Error.Io _
  | Error.Orchestration _
  | Error.Media _
  | Error.Internal _
  | Error.Internal_carried _ -> false
;;

let serialized_body_equal left right =
  let prov s = (Llm_provider.Complete.serialized_outcome s ()).request_provenance in
  Llm_provider.Completion_outcome.equal_request_provenance (prov left) (prov right)
;;

type stream_event_class =
  | Generation_event
  | Keepalive_event
  | Deferred_pre_generation_event

(* Narrowing on a live HTTP overflow is only safe before any generated content
   or tool output is emitted. Side-effect-free keepalives ([Connected], [Ping], [PromptProgress])
   forward immediately; pre-generation envelope/error frames ([MessageStart],
   [MessageDelta], [MessageStop], [SSEError], [NDJSONError], etc.) are buffered
   until either generation begins (flushing in exact order), the attempt answers
   (flushing in exact order), or a narrowed retry replaces this attempt
   (discarding the stale refusal frames so downstream stream bridges stay clean). *)
let classify_stream_event = function
  | Llm_provider.Types.ContentBlockStart _
  | Llm_provider.Types.ContentBlockDelta _
  | Llm_provider.Types.ContentBlockStop _
  | Llm_provider.Types.InlineContentReplay _
  | Llm_provider.Types.ResponsesOutputItems _ -> Generation_event
  | Llm_provider.Types.Connected
  | Llm_provider.Types.Ping
  | Llm_provider.Types.PromptProgress _ -> Keepalive_event
  | Llm_provider.Types.MessageStart _
  | Llm_provider.Types.MessageDelta _
  | Llm_provider.Types.MessageStop
  | Llm_provider.Types.SSEError _
  | Llm_provider.Types.NDJSONError _
  | Llm_provider.Types.SSEParseFailed _
  | Llm_provider.Types.SSEUndeclaredReasoningMember _
  | Llm_provider.Types.NDJSONParseFailed _
  | Llm_provider.Types.SSEUnknownEventType _
  | Llm_provider.Types.SSEUnsupportedPart _
  | Llm_provider.Types.SSEUnsupportedResponse _
  | Llm_provider.Types.Timeout _
  | Llm_provider.Types.StreamIncomplete _ -> Deferred_pre_generation_event
;;

(* Where a request stands among the turn's requests. The first opens the
   provider attempt and the caller's windows. A narrower one is compared in
   that attempt, spends from the windows the first one opened (when exact-fit
   opened them), and carries the refusal before it with that refusal's body,
   provenance outcome, and any deferred pre-generation stream frames to flush
   if that prior refusal ends up answering the turn. *)
type 'window position =
  | First
  | Narrower of
      { window : 'window option
      ; refused : Llm_provider.Complete.serialized_request
      ; refusal_outcome :
          ( Llm_provider.Types.api_response
            , Provider_failure_attribution.detailed_error )
            result
            Llm_provider.Completion_outcome.t
      ; flush_refusal_events : unit -> unit
      }

(* What one request's way to the provider ended with. [Does_not_fit] is a
   request refused as larger than the input limit before any output or effect
   was produced -- either locally by [admit_request] or by a pre-generation
   HTTP [ContextOverflow] / [Request_body_refused_by_provider] refusal.
   [window] carries what an earlier exact-fit measurement left of the caller's
   windows, or [None] on the body-only path. [flush_refusal_events] flushes any
   buffered pre-generation stream frames from that refused attempt only if its
   [refusal_outcome] ends up answering the route. Every other ending answers
   the route. *)
type ('answer, 'window) request_ending =
  | Answered of 'answer
  | Does_not_fit of
      { refusal : Provider_failure_attribution.detailed_error
      ; serialized : Llm_provider.Complete.serialized_request
      ; refusal_outcome :
          ( Llm_provider.Types.api_response
            , Provider_failure_attribution.detailed_error )
            result
            Llm_provider.Completion_outcome.t
      ; flush_refusal_events : unit -> unit
      ; window : 'window option
      }

(* A narrower request is asked only after the request before it ended as
   [Does_not_fit], front to back, each at most once
   ({!Agent_types.model_input_candidates}). [None] passes the same refusal
   to the next one. *)
let rec next_narrower refusal = function
  | [] -> Ok None
  | (narrow : Agent_turn.narrower_turn_request) :: rest ->
    (match narrow refusal with
     | Error _ as error -> error
     | Ok None -> next_narrower refusal rest
     | Ok (Some request) -> Ok (Some (request, rest)))
;;

(* The turn's requests, compared front to back in the one provider attempt
   the first opened. The answer pairs a response with the request that was
   sent. When the narrower requests run out the last refusal is the answer
   with its original provenance outcome, and a step that fails answers with
   its own error, which no provider made; both keep the refused body as the
   outcome's provenance. A narrower request that fails before it is sent or
   serializes to the identical refused body answers with the refusal before
   it ([send]) and terminates immediately. *)
let rec route_requests ?on_provider_failure ~send position
          (request : Agent_turn.turn_request) narrower =
  match send position request with
  | Answered answer ->
    Llm_provider.Completion_outcome.map_result
      (Result.map (fun response -> response, request))
      answer
  | Does_not_fit { refusal; serialized; refusal_outcome; flush_refusal_events; window } ->
    let finish_outcome outcome =
      Llm_provider.Completion_outcome.map_result
        (fun result ->
           finish_call ?on_provider_failure result
           |> Result.map (fun response -> response, request))
        outcome
    in
    (match next_narrower refusal.Provider_failure_attribution.error narrower with
     | Ok (Some (request, narrower)) ->
       route_requests ?on_provider_failure ~send
         (Narrower { window; refused = serialized; refusal_outcome; flush_refusal_events })
         request
         narrower
     | Ok None ->
       flush_refusal_events ();
       finish_outcome refusal_outcome
     | Error error ->
       (* The step failed locally. The refused request already has its own
          evidence, including any observation supplied by a transport. *)
       finish_outcome
         (Llm_provider.Completion_outcome.map_result
            (fun _ -> Error { Provider_failure_attribution.error; provider_failure = None })
            refusal_outcome))
;;

module Complete = Llm_provider.Complete
module Deadline = Llm_provider.Deadline_window
module Http_error = Llm_provider.Http_error
module Http_client = Llm_provider.Http_client
module Outcome = Llm_provider.Completion_outcome
module Failure = Provider_failure_attribution

(* A single wall-clock window covers the permit waits and counts of every
   measured candidate. Only the count round-trips spend first-event time. *)
type 'clock spent =
  { window : 'clock Deadline.t
  ; counted_s : float
  }

let first_event_spent seconds =
  window_spent_by_the_measurement ~operation:"dispatch_stream"
    ~parameter:"first_event_timeout_s" ~seconds ~phase:Http_error.First_token
    ~next_stage:"stream"
;;

let first_event_left timeout counted_s =
  match timeout with
  | None -> Ok None
  | Some budget_s ->
    let left = budget_s -. counted_s in
    if Float.compare left 0.0 <= 0
    then Error (first_event_spent budget_s)
    else Ok (Some left)
;;

let start_measurement ~clock agent (strategy : Pipeline_common.api_strategy) position =
  let open Result.Syntax in
  let* spent =
    match position with
    | Narrower { window = Some spent; _ } -> Ok spent
    | First | Narrower { window = None; _ } ->
      let operation, parameter, timeout_s =
        match strategy with
        | Sync -> "Pipeline_stage_route.dispatch_sync", "call_timeout_s", agent.options.call_timeout_s
        | Stream _ ->
          "Pipeline_stage_route.dispatch_stream", "admission_timeout_s", agent.options.admission_timeout_s
      in
      let* deadline = Http_client.resolve_explicit_deadline ~operation ~parameter ~clock ~timeout_s in
      Ok { window = Deadline.open_ deadline; counted_s = 0.0 }
  in
  match strategy with
  | Sync -> Ok (spent, Complete.Completion { call_window = spent.window })
  | Stream _ ->
    let* first_event_timeout_s =
      match position with
      | First | Narrower { window = None; _ } -> Ok agent.options.first_event_timeout_s
      | Narrower { window = Some _; _ } ->
        first_event_left agent.options.first_event_timeout_s spent.counted_s
    in
    Ok (spent, Complete.Stream { admission_window = spent.window; first_event_timeout_s })
;;

let finish_measurement agent (strategy : Pipeline_common.api_strategy) spent counted admitted =
  let open Result.Syntax in
  let* admitted =
    match strategy, counted with
    | Sync, _ | Stream _, None -> Ok admitted
    | Stream _, Some _ ->
      let* left = first_event_left agent.options.first_event_timeout_s spent.counted_s in
      (match left with
       | None -> Ok admitted
       | Some seconds -> Ok (Complete.with_first_event_timeout_s seconds admitted))
  in
  match Deadline.remaining spent.window with
  | `Remaining _ | `Unbounded -> Ok admitted
  | `Spent seconds ->
    let operation, parameter, phase, next_stage =
      match strategy with
      | Sync -> "dispatch_sync", "call_timeout_s", Http_error.Non_streaming_body, "completion"
      | Stream _ -> "dispatch_stream", "admission_timeout_s", Http_error.Queue, "stream"
    in
    Error (window_spent_by_the_measurement ~operation ~parameter ~seconds ~phase ~next_stage)
;;

type 'clock fit =
  | Fits of Complete.admitted_request * 'clock spent
  | Too_large of Failure.detailed_error * 'clock spent

let measure ~sw ~clock ~binding ~provider ~strategy
      agent position prepared serialized =
  let open Result.Syntax in
  let from_http answer = Result.map_error (Failure.of_http_error ~binding ~provider) answer in
  let* max_context_tokens =
    Complete.resolve_context_limit prepared |> Result.map_error (fit_error ~binding)
  in
  let* spent, next_stage = start_measurement ~clock agent strategy position |> from_http in
  let* measured =
    Complete.measure_request ~sw ~net:agent.net ?clock
      ?timeout_s:agent.options.body_timeout_s ~next_stage
      ?permit_wait:agent.options.permit_wait serialized
    |> Result.map_error
         (measurement_error ~binding ~constraint_:(Complete.serving_constraint prepared) ~provider)
  in
  let counted = Complete.count_round_trip_s measured in
  let spent = { spent with counted_s = spent.counted_s +. Option.value counted ~default:0.0 } in
  (* Fit takes precedence even if counting exhausted a deadline. Only a typed
     overflow may advance to a narrower candidate. *)
  match Complete.admit_request ~now_unix_s:(now_unix_s clock) ~max_context_tokens measured with
  | Error (Complete.Context_window_exceeded _ as error) ->
    Ok (Too_large (fit_error ~binding error, spent))
  | Error
      (( Complete.Context_limit_unknown _
       | Complete.Invalid_context_limit _
       | Complete.Output_reservation_unknown _
       | Complete.Serving_constraint_rejected _ ) as error) ->
    Error (fit_error ~binding error)
  | Ok admitted ->
    let* admitted = finish_measurement agent strategy spent counted admitted |> from_http in
    Ok (Fits (admitted, spent))
;;

let observe_stream (strategy : Pipeline_common.api_strategy) =
  match strategy with
  | Sync -> strategy, (fun () -> false), (fun () -> ())
  | Stream { on_event; on_telemetry } ->
    let generating = ref false in
    let pending = ref [] in
    let flush () =
      let events = List.rev !pending in
      pending := [];
      (* A flush may run outside the transport, or just before the first
         generated event. Isolate each observer call so a failed header
         cannot hide that event from the retry guard. *)
      List.iter (Llm_provider.Complete_stream.emit_stream_event on_event) events
    in
    let observe event =
      if !generating then on_event event
      else
        match classify_stream_event event with
        | Keepalive_event -> on_event event
        | Deferred_pre_generation_event -> pending := event :: !pending
        | Generation_event ->
          generating := true;
          flush ();
          on_event event
    in
    Pipeline_common.Stream { on_event = observe; on_telemetry },
    (fun () -> !generating), flush
;;

type 'clock payload =
  | Serialized of Complete.serialized_request
  | Admitted of Complete.admitted_request * 'clock spent

let complete ~sw ~clock agent (strategy : Pipeline_common.api_strategy) payload =
  let net = agent.net in
  let { transport; body_timeout_s; permit_wait; _ } = agent.options in
  let request_wire_observer = agent.pre_dispatch_serialization_observer in
  match strategy, payload with
  | Sync, Serialized serialized ->
    Complete.complete_serialized ~sw ~net ?clock ?transport serialized
      ?body_timeout_s ?call_timeout_s:agent.options.call_timeout_s
      ?permit_wait ?request_wire_observer ()
  | Sync, Admitted (admitted, spent) ->
    Complete.complete_admitted ~sw ~net ?clock ?transport admitted
      ?body_timeout_s ~call_window:spent.window ?permit_wait ?request_wire_observer ()
  | Stream { on_event; on_telemetry }, Serialized serialized ->
    Complete.complete_stream_serialized ~sw ~net ?clock
      ?admission_timeout_s:agent.options.admission_timeout_s ?permit_wait
      ?transport serialized ~on_event ?on_telemetry ?request_wire_observer ()
  | Stream { on_event; on_telemetry }, Admitted (admitted, spent) ->
    Complete.complete_stream_admitted ~sw ~net ?clock ~admission_window:spent.window
      ?permit_wait ?transport admitted ~on_event ?on_telemetry ?request_wire_observer ()
;;

let dispatch
      ~sw
      ?clock
      ~(strategy : Pipeline_common.api_strategy)
      ?capture_id
      ~trace_context
      ?on_provider_failure
      ~on_reasoning_replay_exclusion
      ?before_provider_attempt
      ~provider_config
      agent
      (prep : Agent_turn.turn_preparation)
  =
  let ( let* ) result next =
    match result with
    | Ok value -> next value
    | Error error -> Outcome.before_serialization (Error error)
  in
  let* binding =
    binding_identity_for_call agent provider_config
    |> Result.map_error (binding_identity_error ?on_provider_failure)
  in
  let provider = Llm_provider.Provider_config.capability_provider_label provider_config in
  let finish outcome = Outcome.map_result (finish_call ?on_provider_failure) outcome in
  let stream, stream_idle_timeout_s, first_event_timeout_s, body_timeout_s =
    match strategy with
    | Sync -> false, None, None, None
    | Stream _ ->
      true, agent.options.stream_idle_timeout_s,
      agent.options.first_event_timeout_s, agent.options.body_timeout_s
  in
  let send position (request : Agent_turn.turn_request) =
    (match position, strategy with
     | Narrower _, Stream { on_event; _ } ->
       Llm_provider.Complete_stream.emit_stream_event on_event
         (Llm_provider.Types.PromptProgress Prompt_progress_superseded)
     | First, _ | Narrower _, Sync -> ());
    Agent_types.set_request_tools agent request.tools;
    let tools = Option.value request.tools_json ~default:[] in
    (* An unsent narrower request cannot replace the refusal or its original
       provenance. Only the first request can open a provider attempt. *)
    let not_sent ~own error =
      match position with
      | First -> Answered (own ())
      | Narrower { refusal_outcome; flush_refusal_events; _ } ->
        Log.warn _log "narrower request failed before it was sent; the refusal before it answers"
          [ Log.S ("error", Error.to_string error) ];
        flush_refusal_events ();
        Answered (finish refusal_outcome)
    in
    let validate () =
      let open Result.Syntax in
      let* () =
        validate_replay_continuity
          ?on_provider_failure:(match position with First -> on_provider_failure | Narrower _ -> None)
          ~on_reasoning_replay_exclusion ~binding ~provider_config
          ~tools_present:(Llm_provider.Complete_common.request_tools_present ~config:provider_config ~tools)
          ~source_change_policy:agent.options.reasoning_source_change
          request.effective_messages
      in
      match position with
      | First -> admit_provider_attempt before_provider_attempt binding
      | Narrower _ -> Ok ()
    in
    match validate () with
    | Error error ->
      not_sent error ~own:(fun () -> Outcome.before_serialization (Error error))
    | Ok () ->
      let prepared =
        Complete.prepare_request ~config:provider_config ~messages:request.effective_messages
          ~tools ~trace_context ?capture_id ?stream_idle_timeout_s ?first_event_timeout_s ?body_timeout_s ()
      in
      let requires_exact_fit =
        match agent.context_fit_admission with
        | Body_only -> Complete.requires_token_measurement prepared
        | Require_exact_fit -> true
      in
      match run_serialization agent (fun () -> Complete.admit_request_body ~stream prepared) with
      | Error error ->
        let failure = Failure.of_http_error ~binding ~provider error in
        not_sent failure.error ~own:(fun () -> finish (Outcome.before_serialization (Error failure)))
      | Ok serialized ->
        match position with
        | Narrower { refused; refusal_outcome; flush_refusal_events; _ }
          when serialized_body_equal serialized refused ->
          Log.warn _log "narrower request produced an identical body; terminating narrowing with prior refusal" [];
          flush_refusal_events ();
          Answered (finish refusal_outcome)
        | First | Narrower _ ->
          let failed failure =
            not_sent failure.Failure.error ~own:(fun () ->
              finish (before_completion agent serialized (Error failure)))
          in
          let sent payload =
            let strategy, generating, flush = observe_stream strategy in
            let mapped =
              complete ~sw ~clock agent strategy payload
              |> Outcome.map_result (Result.map_error (Failure.of_http_error ~binding ~provider))
            in
            match mapped.result with
            | Error refusal
              when not (generating ()) && is_pre_generation_size_refusal refusal.Failure.error ->
              let window = match payload with Serialized _ -> None | Admitted (_, spent) -> Some spent in
              Does_not_fit
                { refusal; serialized; refusal_outcome = mapped; flush_refusal_events = flush; window }
            | Ok _ | Error _ ->
              flush ();
              Answered (finish mapped)
          in
          match preflight_serving_constraint ~binding ~clock prepared with
          | Error failure -> failed failure
          | Ok () when not requires_exact_fit -> sent (Serialized serialized)
          | Ok () ->
            match measure ~sw ~clock ~binding ~provider ~strategy
                    agent position prepared serialized with
            | Error failure -> failed failure
            | Ok (Fits (admitted, spent)) -> sent (Admitted (admitted, spent))
            | Ok (Too_large (refusal, spent)) ->
              Does_not_fit
                { refusal; serialized; refusal_outcome = before_completion agent serialized (Error refusal)
                ; flush_refusal_events = (fun () -> ()); window = Some spent }
  in
  route_requests ?on_provider_failure ~send First prep.request prep.narrower
;;

let%test "a refusal this stage makes before dispatch is Attempt_rejected" =
  let config =
    Llm_provider.Provider_config.make
      ~kind:Llm_provider.Provider_config.Anthropic
      ~model_id:"model"
      ~base_url:"https://example.test"
      ()
  in
  match
    Binding_identity.of_provider_config
      ~transport:(Binding_identity.transport_for_call ~injected:false)
      config
  with
  | Error _ -> false
  | Ok binding ->
    (match
       (fit_error ~binding
          (Llm_provider.Complete.Output_reservation_unknown { model_id = "model" }))
         .Provider_failure_attribution.error
     with
     | Error.Api
         (Llm_provider.Retry.InvalidRequest
            { reason = Llm_provider.Retry.Attempt_rejected; _ }) -> true
     | Error.Api
         Llm_provider.Retry.(
           InvalidRequest
             { reason =
                 Json_parse_error
                 | Request_body_refused_by_provider _
                 | Refusal_body_not_received
                 | Unknown_invalid_request
                 | Unclassified_status _
             ; _
             }
           | RateLimited _
           | Overloaded _
           | ServerError _
           | AuthError _
           | AuthorizationError _
           | PaymentRequired _
           | NotFound _
           | ContextOverflow _
           | InputCapacity _
           | NetworkError _ | Connect_failed _
           | Timeout _)
     | Error.Provider _
     | Error.Agent _
     | Error.Mcp _
     | Error.Config _
     | Error.Serialization _
     | Error.Io _
     | Error.Orchestration _
     | Error.Media _
     | Error.Internal _
     | Error.Internal_carried _ -> false)
;;
