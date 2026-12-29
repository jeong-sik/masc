(** The last steps of a turn on an official client, the same for every client.

    The client answers ({!completed}), MASC stops it at a tool ({!stopped}),
    or its provider refuses the request ({!refused_over_http}). Each leaves one
    recorded attempt, so the turn's receipt names what ran. *)

type turn =
  { runtime_label : string
  ; keeper_name : string
  ; keeper_turn_id : int option
  ; runtime_id : string
  ; ordinal : int  (** The number the turn's hooks were given. *)
  ; turns_used : int
      (** The turns the client's session counts. It starts over with a new
          session, which the hooks may have caused, so it is not [ordinal]. *)
  ; started_at : float
  ; hooks : Agent_core.Hooks.hooks
  }

type answer =
  { id : string  (** The client's name for this turn. *)
  ; model : string
  ; session_id : string
  ; resumed : bool
  ; stop_reason : Agent_core.Types.stop_reason
  ; content : Llm_provider.Types.content_block list
  ; usage : Agent_core.Types.api_usage option
  ; cache : Agent_core.Types.reported_cache_usage option
  ; usage_scope : Runtime_usage_scope.t  (** What [usage] adds up. *)
  ; request_context : Runtime_observation.request_context option
      (** What the newest request held, which [usage] does not say. *)
  ; opening_request : Runtime_observation.opening_request option
      (** First reported root input with its counter when applicable. *)
  ; context_window : int option  (** The window the client reports. *)
  }

val content :
  text:string -> images:(string * string) list -> Llm_provider.Types.content_block list
(** [images] are media types with their bytes. An answer of images alone has
    no empty text beside them. *)

val response : latency_ms:int -> answer -> Agent_core.Types.api_response

val completed :
  ?client_session:Runtime_observation.client_session ->
  turn ->
  source:string ->
  settle:(unit -> (unit, Agent_core.Error.t) result) ->
  answer ->
  (Runtime_agent.run_result, Agent_core.Error.t) result
(** Runs the completion hooks, then [settle], which ends the session's claim,
    and records the attempt last. A hook or a settlement that fails is the
    turn's error and leaves no attempt here. [source] names the client in the
    recorded attempt. *)

val stopped :
  turn ->
  model:string ->
  session_id:string ->
  turn_id:string ->
  request_context:Runtime_observation.request_context option ->
  settle:(unit -> (unit, Agent_core.Error.t) result) ->
  Keeper_official_client_host.host_stop ->
  (Runtime_agent.run_result, Agent_core.Error.t) result
(** {!host_stop_result} with the same steps as {!completed}. A stop for a
    failed tool runs no completion hook, and still settles: the client did
    run that turn. *)

val refused_over_http :
  turn ->
  source:string ->
  status:int ->
  sent:Mtime.t ->
  received:Mtime.t ->
  Runtime_observation.runtime_observation

val host_stop_result :
  keeper_name:string ->
  ?keeper_turn_id:int ->
  runtime_id:string ->
  model:string ->
  session_id:string ->
  turn_id:string ->
  provider_turn_ordinal:int ->
  turns_used:int ->
  latency_ms:int option ->
  request_context:Runtime_observation.request_context option ->
  Keeper_official_client_host.host_stop ->
  (Runtime_agent.run_result, Agent_core.Error.t) result
(** The result of a turn MASC stopped at a tool. A failed terminal tool is the
    turn's error. Any other stop is a result whose session the client holds, so
    it names no Agent Core checkpoint.

    The turn's spend is not observed: no client sends a terminal usage frame
    after a stop, so the response carries no usage and the scope is
    unavailable. The attempt is recorded all the same. The client's loop did
    run, and a result without one reached the operator as
    "unmapped_runtime_state" (masc#31312). *)
