(** Whether a turn's checkpoint begins with the messages a head holds up to a
    count, shown by the chain over them
    ({!Agent_core.Checkpoint_objects.chain_at}) instead of by decoding the
    head. [Keeper_checkpoint_store] includes this module. *)

open Keeper_checkpoint_store_load
open Keeper_checkpoint_store_ref_errors

type prefix_error =
  | Prefix_not_proven
      (** The tail does not begin with the messages its read proved, by
          identity. A whole value without such a proof is only not shown. *)
  | Prefix_unreadable of checkpoint_ref_load_error

val prefix_error_to_string : prefix_error -> string

(** The proof the turn's last load for a save, or its last save, kept for the
    whole history of [checkpoint]'s session. It proves [checkpoint] only when
    it covers it ({!Agent_core.Checkpoint_objects.covers}): the caller asks,
    since the answer compares every message. Nothing is read. *)
val whole_history_proof :
  session_dir:string -> Agent_core.Checkpoint.t -> Agent_core.Checkpoint_objects.proof option

(** [value_shows_prefix ~session_dir checkpoint ~messages ~chain]: [true]
    when the turn's kept proof of the whole history covers [checkpoint] and
    the stored bytes it read give [chain] over the first [messages] messages,
    read from the head the proof names, its segments and at most one bundle.
    [false] says only that the chain does not show it: no such proof, a count
    past the proof, or bytes another build wrote for the same values. *)
val value_shows_prefix :
  session_dir:string ->
  Agent_core.Checkpoint.t ->
  messages:int ->
  chain:Agent_core.Checkpoint_objects.chain ->
  (bool, prefix_error) result

(** {!value_shows_prefix} for a snapshot, by the proof it holds: the
    canonical read's for {!Keeper_checkpoint_store_exact_snapshot.load_agent_core_exact_snapshot}. *)
val snapshot_shows_prefix :
  session_dir:string ->
  Keeper_checkpoint_store_exact_snapshot.exact_checkpoint_snapshot ->
  messages:int ->
  chain:Agent_core.Checkpoint_objects.chain ->
  (bool, prefix_error) result

(** {!value_shows_prefix} for a tail, by its own read proof, whose head holds
    the messages before the base as well. *)
val tail_shows_prefix :
  session_dir:string ->
  tail ->
  messages:int ->
  chain:Agent_core.Checkpoint_objects.chain ->
  (bool, prefix_error) result

type before_base_error =
  | Before_base_unreadable of Keeper_checkpoint_store_decode.checkpoint_load_error
  | Base_chain_unreadable of checkpoint_ref_load_error
  | Base_moved
      (** The stored head's chain at [base_messages] is not [base_chain]:
          another writer replaced or cut the messages before the base after
          the tail was read. *)

val before_base_error_to_string : before_base_error -> string

(** The stored head's first [base.base_messages] messages, checked by the
    chain at the base, with the read's proof dropped
    ({!Keeper_checkpoint_store_load.load_agent_core_proven}). [Ok []] for a
    base at message 0, with nothing read. *)
val load_agent_core_before_base :
  session_dir:string ->
  session_id:string ->
  base:Agent_core.Checkpoint_objects.tail_base ->
  (Agent_core.Types.message list, before_base_error) result
