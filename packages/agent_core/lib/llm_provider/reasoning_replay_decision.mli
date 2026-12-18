(** The typed replay vocabulary of Agent Core, mapped onto the decision core
    extracted from [proofs/reasoning_replay/ReasoningReplayLaws.v]
    ([Reasoning_replay_laws]). The callers decide with these functions and
    the proofs speak about the same functions. *)

module Laws = Reasoning_replay_laws

(** The request-tools gate: a row that replays only on tools requests sends
    no reasoning text without tools. *)
val effective_policy
  :  request_tools_gate:bool
  -> tools_present:bool
  -> Reasoning_replay_contract.replay_policy
  -> Reasoning_replay_contract.replay_policy

val policy : Reasoning_replay_contract.replay_policy -> Laws.replay_policy
val obligation : Reasoning_replay_contract.replay_obligation -> Laws.replay_obligation

(** Where a message sits relative to the latest caller query. A message at
    the query's own index is the query, which is never an assistant message,
    so it reads as closed. *)
val position : message_index:int -> latest_user_message_index:int option -> Laws.position

(** A present source the target's rotation policy admits is compatible; any
    other present source is incompatible and keeps its identity. *)
val stored_source
  :  rotation_policy:Reasoning_replay_contract.rotation_policy
  -> target:Types.Reasoning_source.t
  -> Types.Reasoning_source.classification
  -> Types.Reasoning_source.t Laws.stored_source
