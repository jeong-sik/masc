(** The arguments of tool calls from turns that ended, which leave as
    references for a Keeper that can read them back. *)

type t

val create :
  keeper_name:string ->
  whole_when_unbound:string ->
  seed:Agent_core.Types.message list ->
  completed_before:int ->
  replay_prefix:Keeper_replay_prefix.projection ->
  t
(** [seed] is the history before this turn's admission: only calls closed
    there, below atom [completed_before], count as finished.
    [whole_when_unbound] names, for the log, what the caller sends whole when
    the set does not match its request. *)

val for_request :
  t -> Agent_core.Types.message list -> Keeper_model_input_demotion.completed_arguments option
(** The set is taken from the first request and stays: a call that closes later
    in the turn does not join it. [None] when it does not match that request,
    which then goes out whole; the log says why. *)

val narrow_to : t -> Keeper_model_input_demotion.completed_arguments option -> unit
(** The part of the set the last request could send. *)
