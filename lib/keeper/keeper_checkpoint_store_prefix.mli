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

(** {!value_shows_prefix} for a tail, by its own read proof, whose head holds
    the messages before the base as well. *)
val tail_shows_prefix :
  session_dir:string ->
  tail ->
  messages:int ->
  chain:Agent_core.Checkpoint_objects.chain ->
  (bool, prefix_error) result
