(** What one provider attempt saw its own Agent Core run do.

    An attempt makes one run. The run composes a request, serializes it, gets
    an answer and saves a checkpoint, then goes round again after its tools.
    Each step leaves its latest value here, so the end of the attempt can say
    which request the final answer belongs to. A retry has a witness of its
    own: what an earlier attempt saw never dates or proves this one. *)

type t

val create : Keeper_checkpoint_progress.t -> t
(** Call before the attempt starts: tool results saved from here on are the
    attempt's own. *)

(** {1 What the run reports} *)

val composing : t -> unit
(** A new request is being composed; the one before it is forgotten. *)

val composed : t -> Keeper_request_composition.composed -> unit
val carried_retained_results : t -> unit

val serialized : t -> Llm_provider.Request_wire_observer.observation -> unit
(** The body about to go out for the turn being prepared. *)

val watch_run : t -> on_answered:(unit -> unit) -> Runtime_agent.config -> Runtime_agent.config
(** Listen to the turns of a run of [config]. The turn's number is read before
    any other hook can change its input, and an answer after every other hook
    has heard it. *)

val watch_saves :
  t -> Agent_core.Agent.checkpoint_sink option -> Agent_core.Agent.checkpoint_sink
(** The attempt's checkpoint sink. *)

(** {1 What the attempt asks} *)

val history_behind :
  t -> Llm_provider.Request_wire_observer.observation -> Agent_core.Types.message list option
(** Only a live observation bound to the exact composed list identifies
    its history. Whether a codec supplied message positions is independent. *)

val answered_turn : t -> int option
(** The provider turn this run last got an answer for. A replay that got no new
    answer leaves [None]. *)

val tool_results_saved : t -> bool
(** Whether this attempt wrote a checkpoint with tool results. A context-only
    save does not count. *)

val may_ask_again_after_tools :
  t -> is_current:(turn:int -> bool) -> turn:int -> bool
(** Whether [turn], the one being prepared, follows tool results this attempt
    saved and [is_current] still finds on disk. *)

val answered_with_retained_results :
  t -> (Runtime_agent.run_result, 'error) result -> bool
(** Whether a request carrying the retained results got the answer that
    completed the run, and that answer was saved. A replay can complete from a
    checkpoint that was already terminal, without sending any request; it does
    not show that the results were read. *)

val reply_request :
  t ->
  evidence:Request_observation.evidence option ->
  (Runtime_agent.run_result, 'error) result ->
  Keeper_attempt_request_evidence.reply_request option
(** The request the completed run's response answers. Refused requests, tool
    rounds and restored answers do not stand in for it, even when their bytes
    are the same. *)
