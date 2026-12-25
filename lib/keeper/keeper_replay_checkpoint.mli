(** Canonical replay checkpoint projection. *)

type replay_suffix_prune_reason

val replay_suffix_prune_reason_to_string :
  replay_suffix_prune_reason -> string

val checkpoint_for_replay_persistence :
  history_messages:Agent_core.Types.message list ->
  session_id:string ->
  response_text:string ->
  ?suppress_visible_response:bool ->
  stop_reason:Runtime_agent.stop_reason ->
  Agent_core.Checkpoint.t ->
  (Agent_core.Checkpoint.t * replay_suffix_prune_reason option, string) result
(** The messages the next turn reads. A turn of any kind keeps its input, its
    tool calls and results, and what it said last. Two things leave: a last
    response whose effect already reached the reader
    ([suppress_visible_response]), and a last response with no visible text.
    The stored context just before such a response leaves with it. The reason
    names which of the two was dropped. *)

val select_finalization_checkpoint :
  last_persisted_checkpoint:Agent_core.Checkpoint.t option ->
  Agent_core.Checkpoint.t ->
  Agent_core.Checkpoint.t
(** The last persisted checkpoint when it holds the same message values and
    equal serialized replay state, including Context and execution
    configuration, so the turn's closing save writes messages the store has
    already encoded; otherwise the result checkpoint. Only checkpoint creation
    time may differ. Unencodable replay metadata never matches; creation time
    and messages are excluded from metadata encoding. *)
