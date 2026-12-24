(** What an official client was shown of the history, reported to the turn.

    The client assembles its own request, so masc can report only the list it
    handed over, and only once the client says that it sent it. A resumed
    session holds the earlier input itself and names no range. *)

type t

val watch :
  keeper_name:string ->
  runtime_id:string ->
  ?on_window:
    (measurement:Turn_record.model_input_measurement ->
     Runtime_model_input_tail_window.window_observation ->
     unit) ->
  ?on_response:(Turn_record.response_observed_model_input -> unit) ->
  ?on_refused:(Turn_record.refused_model_input -> unit) ->
  unit ->
  t
(** One candidate's watch. [on_window] sees each range as the client is handed
    it, [on_response] the range a completed response answered, and [on_refused]
    the range a typed refusal answered. *)

val restart : t -> unit
(** Forgets what an earlier call of the same candidate handed over. *)

val handed_over :
  t -> (Runtime_model_input_tail_window.window_observation -> unit) option
(** What the client's runtime calls with the range it measured. [None] when
    nobody reads one. *)

val transmitted : t -> Keeper_official_client_host.transmitted_model_input -> unit
val sent_at : t -> float option
(** When the client last said that it sent its input. *)

val refused : t -> Turn_record.model_input_refusal -> unit

val hooks : t -> Agent_core.Hooks.hooks option -> Agent_core.Hooks.hooks option
(** The turn's hooks, with one around them that reports the answered range
    after each turn when [on_response] reads it. *)
