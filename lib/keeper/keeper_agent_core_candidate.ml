module Effect_cell = Keeper_official_client_attempt.Effect_cell

type undeclared =
  { temperature : float option
  ; thinking : bool option
  }

type turn =
  { request : Keeper_attempt_context.turn
  ; admission : Keeper_attempt_admission.turn
  ; reads : Keeper_turn_reads.t
  ; this_turn_opening : Keeper_turn_continuity.this_turn_opening
  ; candidates : Keeper_lane_walk.runtime_attempt_candidate list
  ; attempted : string list ref
  ; undeclared : undeclared
  ; continue_from_checkpoint : bool
  ; checkpoint_sink : Agent_core.Agent.checkpoint_sink option
  ; prepare_media :
      needs_projection:(Keeper_media_reading.kind -> bool) ->
      Agent_core.Types.content_block list list ->
      Keeper_media_reading.prepared
  ; emit_runtime_manifest :
      ?status:string -> ?decision:Yojson.Safe.t -> Keeper_runtime_manifest.event_kind -> unit
  ; consume_deferred_lane : unit -> unit
  ; on_checkpoint_prepared : (unit -> (unit, Agent_core.Error.t) result) option
  ; on_memory_capacity_refusal : Keeper_memory_delivery_reprojection.t option
  ; on_request_wire_observation :
      (runtime_id:string ->
       body_bytes:int ->
       serialized:Llm_provider.Request_wire_observer.observation option ->
       projected_messages:Agent_core.Types.message list option ->
       unit)
        option
  ; on_reply_request :
      (runtime_id:string ->
       attempt:int ->
       node_id:string ->
       provider_turn:int ->
       wire:Llm_provider.Request_wire_observer.observation ->
       unit)
        option
  }

type candidate =
  { runtime : Runtime_instance.t
  ; lane_attempt_index : int
  ; has_remaining_candidates : bool
  ; surface : Keeper_attempt_admission.surface
  ; hooks : Agent_core.Hooks.hooks option
  ; admit_input : unit -> Keeper_turn_media.attempt_input
  ; eager_images : Agent_core.Types.content_block list
  ; project_images :
      mode:Keeper_vision_ingest.mode ->
      Agent_core.Types.content_block list ->
      Keeper_vision_ingest.image_projection
  ; request_runtime_id : unit -> string
  ; on_retry_runtime : Runtime_instance.t -> unit
  ; on_request_evidence : (Request_observation.evidence -> unit) option
  ; on_event : (Agent_core.Types.sse_event -> unit) option
  ; effect_cell : Keeper_official_client_attempt.Effect_cell.t
  }

type finished =
  { result : (Runtime_agent.run_result, Agent_core.Error.t) result
  ; answered_by : Runtime_instance.t
  ; checkpoint_after : Agent_core.Checkpoint.t option
  ; effect_disposition : Keeper_provider_attempt_effect.t
  ; dispatch : Keeper_attempt_dispatch.t
  ; returned_at : float option
  ; composed : Keeper_composed_request.t
  }

(* Whether any request of this attempt reached a provider. The pre-dispatch
   serialization observer fires just before a request leaves, after the
   pipeline's own checks, so when it never fired no provider saw the attempt.
   The shape then only says who refused it: the pipeline's route stage refuses
   a request it will not send with [Attempt_rejected] (no output ceiling, an
   invalid prepared request), [InputCapacity] (a serving constraint it can
   judge locally), [ContextOverflow] (a window it counted locally) or
   [InvalidConfig] (no or an invalid declared context limit), and the media
   store refuses one whose history media it cannot read or keep ([Media]: a
   local store, so no provider saw it). A provider gives
   the same capacity shapes only after a request went out, so they pair with a
   fired observer. Any other error with no request out, such as a failed
   token-count round trip, may have reached the provider and stays dispatched.
   One attempt can send several requests, so a refusal after an earlier one
   went out is dispatched too. *)
let dispatch_of_result ~request_serialized result =
  match request_serialized, result with
  | ( false
    , Error
        ( Agent_core.Error.Api
            ( Llm_provider.Retry.InvalidRequest
                { reason = Llm_provider.Retry.Attempt_rejected; _ }
            | Llm_provider.Retry.InputCapacity _
            | Llm_provider.Retry.ContextOverflow _ )
        | Agent_core.Error.Config (Agent_core.Error.InvalidConfig _)
        | Agent_core.Error.Media _ ) ) ->
    Keeper_attempt_dispatch.Rejected_before_dispatch
  | ( (true | false)
    , ( Ok _
      | Error
          (Agent_core.Error.Api
             ( Llm_provider.Retry.RateLimited _
             | Llm_provider.Retry.Overloaded _
             | Llm_provider.Retry.ServerError _
             | Llm_provider.Retry.AuthError _
             | Llm_provider.Retry.AuthorizationError _
             | Llm_provider.Retry.PaymentRequired _
             | Llm_provider.Retry.NotFound _
             | Llm_provider.Retry.NetworkError _ | Llm_provider.Retry.Connect_failed _
             | Llm_provider.Retry.Timeout _ )) ) )
  | ( true
    , Error
        (Agent_core.Error.Api
           ( Llm_provider.Retry.InvalidRequest _
           | Llm_provider.Retry.InputCapacity _
           | Llm_provider.Retry.ContextOverflow _ )) )
  | ( false
    , Error
        (Agent_core.Error.Api
           (Llm_provider.Retry.InvalidRequest
              { reason =
                  ( Llm_provider.Retry.Json_parse_error
                  | Llm_provider.Retry.Request_body_refused_by_provider _
                  | Llm_provider.Retry.Refusal_body_not_received
                  | Llm_provider.Retry.Unknown_invalid_request
                  | Llm_provider.Retry.Unclassified_status _ )
              ; _
              })) )
  | ((true | false), Error (Agent_core.Error.Provider _))
  | ((true | false), Error (Agent_core.Error.Agent _))
  | ((true | false), Error (Agent_core.Error.Mcp _))
  | ( (true | false)
    , Error
        (Agent_core.Error.Config
           ( Agent_core.Error.MissingEnvVar _
           | Agent_core.Error.UnsupportedProvider _
           | Agent_core.Error.CredentialUnavailable _
           | Agent_core.Error.SensitiveValueInConfig _ )) )
  | (true, Error (Agent_core.Error.Config (Agent_core.Error.InvalidConfig _)))
  | ((true | false), Error (Agent_core.Error.Serialization _))
  | ((true | false), Error (Agent_core.Error.Io _))
  | ((true | false), Error (Agent_core.Error.Orchestration _))
  | (true, Error (Agent_core.Error.Media _))
  | ((true | false), Error (Agent_core.Error.Internal _))
  | ((true | false), Error (Agent_core.Error.Internal_carried _)) -> Keeper_attempt_dispatch.Dispatched

(* The provider saw the probe. The native turn never began, so it has no
   execution journal to read. A wait learned by another attempt during the
   probe rejects this attempt before dispatching the turn. *)
let probe_dispatch error =
  match Keeper_internal_error.carried_masc_internal_error error with
  | Some (Keeper_internal_error.Provider_paths_waiting _) ->
    Keeper_attempt_dispatch.Rejected_before_dispatch
  | Some
      ( Keeper_internal_error.Runtime_exhausted _
      | Resumable_cli_session _
      | Accept_rejected _
      | Internal_unhandled_exception _
      | Internal_bridge_exception _
      | Internal_contract_rejected _
      | Incomplete_tool_transcript _
      | Terminal_effect_failed _
      | Provider_attempt_effect_fenced _
      | Tool_correction_lost _
      | Host_stopped_turn _
      | Runtime_connection_closed _
      | Receipt_persistence_failed _
      | Gate_replay_repair_required _ )
  | None -> Keeper_attempt_dispatch.Dispatched
;;

let live_progress ~base_path ~keeper_name () =
  try
    match Keeper_registry.get ~base_path keeper_name with
    | Some { current_turn_observation = Some obs; _ } ->
      Some
        { Keeper_provider_stall.last_progress_at = obs.last_progress_at
        ; active_tool_count = obs.active_tool_count
          (* The approval registry owns this fact. Read it in the same probe
             call instead of maintaining another copy on the observation. *)
        ; awaiting_approval =
            List.exists
              (fun (p : Keeper_tool_approval_registry.pending) ->
                 String.equal p.keeper_name keeper_name)
              (Keeper_tool_approval_registry.pending
                 (Keeper_tool_approval_registry.shared ()))
        }
    | Some _ | None -> None
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | exn ->
    Log.Keeper.warn
      "progress probe read failed for %s: %s (deadline falls back to elapsed)"
      keeper_name
      (Printexc.to_string exn);
    None
;;

(* The candidate never reached its provider. *)
let refused_before_dispatch (candidate : candidate) error =
  { result = Error error
  ; answered_by = candidate.runtime
  ; checkpoint_after = None
  ; effect_disposition = Keeper_provider_attempt_effect.No_effect_observed
  ; dispatch = Keeper_attempt_dispatch.Rejected_before_dispatch
  ; returned_at = None
  ; composed = Keeper_composed_request.Not_composed
  }
;;

let refuse turn candidate error =
  turn.consume_deferred_lane ();
  refused_before_dispatch candidate error
;;

(* What one attempt learns while its requests go out. *)
type progress =
  { returned_at : float option ref
  ; mutable request_serialized : bool
  ; mutable composed : Keeper_composed_request.t
  }

let temperature_of turn runtime =
  match Runtime_instance.temperature_of_runtime runtime with
  | Some _ as own -> own
  | None -> turn.undeclared.temperature
;;

let model_retry turn (candidate : candidate) =
  Keeper_model_retry.create
    ~walk_owner:turn.admission.walk_owner
    ~tool_requirement:turn.admission.tool_requirement
    ~candidates:turn.candidates
    ~attempted:turn.attempted
    ~temperature_of:(temperature_of turn)
    ~on_start:candidate.on_retry_runtime
    candidate.runtime
;;

(* Another model goes on from saved tool results. It takes the request as it
   stands, so not one that a transform wrote for this runtime. *)
let model_retry_failover turn retry =
  match
    ( turn.request.saved_tool_boundary_is_current
    , turn.admission.provider_config_transform
    , turn.admission.output_contract )
  with
  | Some _, None, Keeper_attempt_admission.Provider_default ->
    Some (Keeper_model_retry.failover retry)
  | None, _, _ | Some _, Some _, _ | Some _, None, Keeper_attempt_admission.Tool_verdict -> None
;;

let report_prepared_media turn (runtime : Runtime_instance.t) ~required ~projected =
  let report ~status decision =
    turn.emit_runtime_manifest ~status ~decision Keeper_runtime_manifest.Runtime_routed
  in
  report
    ~status:"prepared"
    (Keeper_runtime_manifest.with_payload_role
       ~payload_role:Keeper_runtime_manifest.Operator_evidence
       (`Assoc
           [ "routing_action", `String "selected_request_media_prepared"
           ; "runtime_id", `String runtime.id
           ; ( "required_modalities"
             , `List
                 (List.map
                    (fun kind -> `String (Runtime_agent.required_modality_to_string kind))
                    required) )
           ]));
  match projected with
  | [] -> ()
  | _ :: _ ->
    report
      ~status:"degraded"
      (Keeper_turn_media.degradation_decision
         ~runtime_id:runtime.id
         (Keeper_turn_media.Projected projected))
;;

let context turn (candidate : candidate) progress ~provider_config ~retry (input : Keeper_turn_media.attempt_input)
  : Keeper_attempt_context.try_provider_ctx
  =
  let runtime = candidate.runtime in
  let surface = candidate.surface in
  let thinking = Runtime_thinking_seed.of_model runtime.model in
  { turn = turn.request
  ; runtime
  ; request_runtime_id = candidate.request_runtime_id
  ; request_input = Keeper_turn_reads.request_input turn.reads
  ; turn_boundary = Keeper_turn_reads.boundary turn.reads
  ; this_turn_start =
      (match turn.this_turn_opening with
       | Keeper_turn_continuity.Opened_before_its_input -> Keeper_turn_reads.this_turn turn.reads
       | Keeper_turn_continuity.Opened_after_its_input -> None)
  ; continues = Keeper_turn_reads.continues turn.reads
  ; goal_blocks = input.attempt_goal_blocks
  ; initial_messages = input.attempt_initial_messages
  ; agent_core_checkpoint = input.attempt_agent_core_checkpoint
  ; argument_replay_prefix = input.attempt_replay_prefix_projection
  ; prepare_request_media =
      Keeper_turn_media.prepare_request
        ~eager_images:candidate.eager_images
        ~on_prepared:(report_prepared_media turn runtime)
        ~prepare_media:turn.prepare_media
        ~project_images:candidate.project_images
        runtime
  ; tools = surface.agent_core_tools
  ; deferred_tools =
      Keeper_agent_tool_surface.deferred_for_native
        ~supports:(Llm_provider.Provider_config.supports_deferred_tool_loading provider_config)
        ~loader_present:surface.has_loader
        ~full_tools:surface.tools
        ~callable_tools:surface.agent_core_tools
  ; (* The model can load a reader that is behind the listing. *)
    image_reader = Keeper_model_input_image_handle.image_reader_of_tools surface.tools
  ; stream_idle_timeout_s = Keeper_runtime_resolved.stream_idle_timeout_sec ()
  ; first_event_timeout_s = Keeper_runtime_resolved.first_event_timeout_sec ()
  ; body_timeout_s = Keeper_runtime_resolved.body_timeout_override_sec ()
  ; provider_call_deadline_sec = Keeper_runtime_resolved.provider_call_deadline_sec ()
  ; provider_progress_probe =
      live_progress ~base_path:turn.request.base_path ~keeper_name:turn.request.keeper_name
  ; temperature = temperature_of turn runtime
  ; enable_thinking =
      Runtime_thinking_seed.enable_thinking thinking ~undeclared:turn.undeclared.thinking
  ; preserve_thinking = thinking.preserve_thinking
  ; hooks = candidate.hooks
  ; checkpoint_sink =
      Option.map
        (Keeper_attempt_checkpoint.canonical_sink
           ~projection:input.attempt_replay_prefix_projection)
        turn.checkpoint_sink
  ; model_retry_failover = model_retry_failover turn retry
  ; on_model_retry_attempt = (fun () -> Keeper_model_retry.started retry)
  ; native_retired_history_cut = None
  ; provider_returned_at = progress.returned_at
  ; on_request_evidence = candidate.on_request_evidence
  ; on_event = candidate.on_event
  ; effect_reading = (fun () -> Effect_cell.read candidate.effect_cell)
  ; on_request_wire_observation =
      Some
        (fun ~runtime_id ~body_bytes ~serialized ~projected_messages ->
          progress.request_serialized <- true;
          Option.iter
            (fun observe -> observe ~runtime_id ~body_bytes ~serialized ~projected_messages)
            turn.on_request_wire_observation)
  ; on_reply_request =
      Option.map
        (fun observe ~node_id ~provider_turn ~wire ->
           observe
             ~runtime_id:(candidate.request_runtime_id ())
             ~attempt:candidate.lane_attempt_index
             ~node_id
             ~provider_turn
             ~wire)
        turn.on_reply_request
  ; on_request_composed =
      (fun ~transmitted_bytes ->
        progress.composed <- Keeper_composed_request.Composed { transmitted_bytes })
  }
;;

(* A fork asks again right before each request leaves, and before a request that
   goes out on a new connection. *)
let send_authorized turn ~admit ctx provider_config =
  let continuation_checkpoint =
    if turn.continue_from_checkpoint
    then ctx.Keeper_attempt_context.agent_core_checkpoint
    else None
  in
  let send ?on_reconnect_admission () =
    Keeper_turn_driver_try_provider.run_try_provider_with_truncation_recovery
      ?on_reconnect_admission
      ?on_memory_capacity_refusal:turn.on_memory_capacity_refusal
      ?continuation_checkpoint
      ctx
      provider_config
  in
  match Keeper_request_source.before_fork_write turn.admission.input_source admit with
  | None -> send ()
  | Some authorize ->
    Llm_provider.Http_client.with_post_guard authorize (send ~on_reconnect_admission:admit)
;;

let send turn (candidate : candidate) progress ~sealed ~retry provider_config =
  progress.returned_at := None;
  let input = candidate.admit_input () in
  let ctx = context turn candidate progress ~provider_config ~retry input in
  let admit () =
    match turn.on_checkpoint_prepared with
    | None -> Ok ()
    | Some admit -> admit ()
  in
  match admit () with
  | Error error -> refused_before_dispatch candidate error
  | Ok () ->
    turn.consume_deferred_lane ();
    let result, checkpoint_after =
      send_authorized turn ~admit ctx provider_config
    in
    let { Keeper_attempt_checkpoint.turn_result; checkpoint_after } =
      Keeper_attempt_checkpoint.project
        ?checkpoint_after
        ~projection:input.attempt_replay_prefix_projection
        result
    in
    let result =
      Keeper_turn_account.translate_api_result
        ~sealed
        ~provider:candidate.runtime.provider.id
        turn_result
    in
    { result
    ; answered_by = Keeper_model_retry.answered_by retry
    ; checkpoint_after
    ; effect_disposition = Effect_cell.read candidate.effect_cell
    ; dispatch = dispatch_of_result ~request_serialized:progress.request_serialized result
    ; returned_at = !(progress.returned_at)
    ; composed = progress.composed
    }
;;

let probe turn (runtime : Runtime_instance.t) progress provider_config () =
  let outcome =
    Keeper_scope_probe.probe
      ~sw:turn.request.sw
      ~net:turn.request.net
      ~provider:runtime.provider.id
      provider_config
  in
  progress.returned_at := Some (Unix.gettimeofday ());
  turn.emit_runtime_manifest
    ~status:"probed"
    ~decision:
      (`Assoc
          [ "routing_action", `String "smallest_request_sent"
          ; "runtime_id", `String runtime.id
          ; "routing_reason", `String (Keeper_scope_probe.outcome_label outcome)
          ])
    Keeper_runtime_manifest.Runtime_routed;
  outcome
;;

(* The turn itself was not sent: the small request said that the account still
   refuses, or another attempt learned meanwhile how long it does. *)
let skipped turn (candidate : candidate) progress error =
  turn.consume_deferred_lane ();
  Option.iter
    (fun observe -> observe Request_observation.Not_dispatched)
    candidate.on_request_evidence;
  { (refused_before_dispatch candidate error) with
    dispatch = probe_dispatch error
  ; returned_at = !(progress.returned_at)
  ; composed = Keeper_composed_request.Scope_probe_only
  }
;;

let run sealed turn (candidate : candidate) =
  let runtime = candidate.runtime in
  let refuse = refuse turn candidate in
  Keeper_turn_account.with_call_slot
    ~has_remaining_candidates:candidate.has_remaining_candidates
    ~runtime
    ~on_busy:refuse
  @@ fun () ->
  match Keeper_attempt_admission.provider_config turn.admission runtime sealed with
  | Error error -> refuse error
  | Ok provider_config ->
    let progress =
      { returned_at = ref None
      ; request_serialized = false
      ; composed = Keeper_composed_request.Not_composed
      }
    in
    let retry = model_retry turn candidate in
    (* An account that refused without a reason, or with an unpaid bill and no
       date, is asked with a small request before the turn is put together. A
       wait learned meanwhile holds (RFC-provider-path-rest §6.1 K1). *)
    Keeper_scope_probe.around_attempt
      ~now:Unix.gettimeofday
      ~result_time:(fun () ->
        match !(progress.returned_at) with
        | Some at -> at
        | None -> Unix.gettimeofday ())
      ~scope:(Runtime_instance.quota_scope_of_runtime runtime)
      ~candidate:runtime.candidate_backpressure
      ~waiting_error:(fun ~release_at ->
        Keeper_internal_error.core_error_of_masc_internal_error
          (Keeper_internal_error.Provider_paths_waiting { runtime_id = runtime.id; release_at }))
      ~probe:(probe turn runtime progress provider_config)
      ~error_of:(fun finished ->
        match finished.result with
        | Ok (_ : Runtime_agent.run_result) -> None
        | Error error -> Some error)
      ~skipped:(skipped turn candidate progress)
      ~send:(fun () -> send turn candidate progress ~sealed ~retry provider_config)
;;
