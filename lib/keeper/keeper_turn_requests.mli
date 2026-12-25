(** What the provider requests of one Keeper turn carried.

    The turn driver reports each request here as it goes out. When the turn
    ends, whichever way it ends, its record, its receipt and the saved copy of
    its model input are read from here. Only the turn's own fiber uses it. *)

type t

val create :
  config:Workspace.config ->
  keeper_name:string ->
  trace_id:Keeper_id.Trace_id.t ->
  keeper_turn_id:int ->
  accumulator:Keeper_run_tools_hook_accumulator.hook_accumulator ->
  built_tools:Agent_core.Tool.t list ->
  agent_cell:Agent_core.Agent.t option ref ->
  stage_skill_delivery:
    (runtime_id:string ->
     agent_core_turn:int ->
     Agent_core.Types.message list ->
     unit) ->
  t
(** [built_tools] is every tool the turn was built with, and [agent_cell] the
    running agent, which can have loaded more. [stage_skill_delivery] hears the
    conversation of each request that masc sends itself. *)

(** {1 While the turn runs} *)

val begin_attempt : t -> Keeper_turn_driver.runtime_attempt -> unit
(** Another runtime is about to be called. What the one before it sent is
    dropped, except for the last window and the starts that a provider answered
    or refused. *)

val project : t -> Keeper_history_projection.t -> Keeper_history_projection.t
(** Applies the projection to one request's messages, takes out a fleet list
    that the conversation already shows, and keeps what is left as this
    request's conversation. The messages are the range this request carries, so
    the fleet list is looked for again on every shorter retry. *)

val note_sent :
  t ->
  runtime_id:string ->
  body_bytes:int ->
  serialized:Llm_provider.Request_wire_observer.observation option ->
  projected_messages:Agent_core.Types.message list option ->
  unit
(** masc wrote the body of a request to a model API. *)

val note_handed_to_client :
  t ->
  runtime_id:string ->
  tools:Agent_core.Tool.t list ->
  transmitted:Keeper_official_client_host.transmitted_model_input ->
  unit
(** An official client was handed its input and writes the request itself. A
    client that resumed its own session holds the earlier turns, so what the
    model read is recorded as unknown and not as zero bytes. *)

val note_journal : t -> Request_observation.t -> unit
(** What the call journal says about an attempt's requests. *)

val note_window :
  t ->
  measurement:Turn_record.model_input_measurement ->
  Runtime_model_input_tail_window.window_observation ->
  unit
(** How much of the history a request takes. It is known before the body is
    written, so a request refused at that point still has one. *)

val note_answered_start : t -> Turn_record.response_observed_model_input -> unit
val note_refused_start : t -> Turn_record.refused_model_input -> unit

val note_reply :
  t ->
  runtime_id:string ->
  attempt:int ->
  node_id:string ->
  provider_turn:int ->
  wire:Llm_provider.Request_wire_observer.observation ->
  unit
(** The request whose response was accepted as a completion. *)

(** {1 When it ends} *)

val checkpoint_owner : t -> Runtime_execution.checkpoint_owner option
(** The owner of the last runtime the turn called. *)

val attribution : t -> Keeper_agent_prompt_metrics.ctx_attribution
(** The bytes of the last request, part by part, or why they are not known. *)

val input_components : t -> Turn_record.input_component list option
(** {!attribution}, as a turn record keeps it. *)

val prompt_blocks : t -> Turn_record.prompt_block list
(** The blocks the last request carried, or the ones prepared for it when none
    is known to have gone out. *)

val wire_observation : t -> Turn_record.request_wire_observation option
val model_input_window : t -> Turn_record.model_input_window option
val answered_start : t -> Turn_record.response_observed_model_input option
val refused_start : t -> Turn_record.refused_model_input option

val journal : t -> Request_observation.t list
(** In the order they were noted. *)

val save_tool_surface : t -> string option
(** Stores the names and schema sizes of the last request's tools, and returns
    the reference a turn record keeps. [None] when no request is known, or the
    list could not be stored. The list hardly changes from turn to turn, so the
    records share one stored copy. *)

(** The reply a turn shows its reader, named by the request that wrote it. *)
type visible_reply =
  { runtime_id : string
  ; lane_attempt : int option
  ; provider_turn : int
  }

val save_input : t -> visible_reply option -> Keeper_reply_capture.availability
(** Stores the last request whole, when masc wrote it. [Captured] and
    [Storage_failed] say that this very request wrote the visible reply. *)

val prompt_context_presence_for_owner :
  checkpoint_owner:Runtime_execution.checkpoint_owner option ->
  Keeper_context_assembly.t option ->
  Keeper_context_assembly.split_request_context_presence
(** Which carriers of the turn's own context a request is expected to have.
    [Masc_agent_core] splits host state ([System_context]) from outside text
    ([Outside_context]). [Official_client] has one [System_context] carrier at
    most: {!Keeper_official_client_host.prepare_turn} moves the Completion
    Authority and Goals Awaiting Proof blocks out of it, so a carrier that held
    only those is absent
    ({!Keeper_official_client_host.transmitted_carrier_receipt}). *)
