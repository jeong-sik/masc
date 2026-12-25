(** Runs one lane candidate whose runtime is a model API that masc calls
    itself, through Agent Core.

    {!Keeper_official_client_candidate} runs the other kind. An Agent Core
    candidate sends the turn's own history, so it can go on from the saved
    checkpoint, answer a size refusal with a shorter request, and pass the
    running turn to another model of the same account. *)

(** What a request sends where nothing speaks for its own model. *)
type undeclared =
  { temperature : float option  (** Neither the runtime nor the model's card. *)
  ; thinking : bool option  (** Not the runtime's row. *)
  }

(** What every candidate of the turn is asked. *)
type turn =
  { request : Keeper_attempt_context.turn
  ; admission : Keeper_attempt_admission.turn
  ; reads : Keeper_turn_reads.t
  ; this_turn_opening : Keeper_turn_continuity.this_turn_opening
  ; candidates : Keeper_lane_walk.runtime_attempt_candidate list
  ; attempted : string list ref
        (** The runtimes the walk has called ({!Keeper_model_retry.create}). *)
  ; undeclared : undeclared
  ; continue_from_checkpoint : bool
        (** The checkpoint already holds this turn's input. *)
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

(** The candidate, with the tools shaped for its runtime. *)
type candidate =
  { runtime : Runtime_instance.t
  ; lane_attempt_index : int
  ; has_remaining_candidates : bool
        (** Whether to try a busy account at once instead of waiting for it. *)
  ; surface : Keeper_attempt_admission.surface
  ; hooks : Agent_core.Hooks.hooks option
  ; admit_input : unit -> Keeper_turn_media.attempt_input
        (** Asked once the turn is to be sent whole: a candidate whose account
            is being checked gets a small request first. *)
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
  ; returned_at : float option  (** When the provider answered, if it did. *)
  ; composed : Keeper_lane_walk.composed_request
        (** The last request this candidate composed. *)
  }

val run : Runtime_account_access.api_sealed -> turn -> candidate -> finished

val dispatch_of_result :
  request_serialized:bool ->
  (Runtime_agent.run_result, Agent_core.Error.t) result ->
  Keeper_attempt_dispatch.t
(** [Rejected_before_dispatch] when no request of the attempt was serialized
    for sending and it ended with a refusal the pipeline's route stage makes
    before sending ([Attempt_rejected], [InputCapacity], [ContextOverflow],
    [InvalidConfig]); [Dispatched] otherwise. *)

val live_progress :
  base_path:string ->
  keeper_name:string ->
  unit ->
  Keeper_provider_stall.provider_progress_sample option
(** The Keeper's progress, read from the registry. A missing observation and a
    failed read return [None]. Eio cancellation propagates. Approval waits are
    read from the shared approval registry, not copied onto the turn. *)
