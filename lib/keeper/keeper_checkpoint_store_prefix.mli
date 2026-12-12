(** Whether a turn's checkpoint begins with the messages a head holds up to a
    count, told by the chain over them
    ({!Agent_core.Checkpoint_objects.chain_at}) instead of by decoding the
    head. [Keeper_checkpoint_store] includes this module. *)

open Keeper_checkpoint_store_load
open Keeper_checkpoint_store_ref_errors

type prefix_error =
  | Prefix_not_proven
      (** The tail does not begin with the messages its read proved, by
          identity, or the count is past them. *)
  | Prefix_unreadable of checkpoint_ref_load_error
  | Prefix_unencodable of Agent_core.Error.t

val prefix_error_to_string : prefix_error -> string

(** [value_begins_with ~session_dir checkpoint ~messages ~chain]: whether the
    first [messages] messages of [checkpoint] are the ones whose chain is
    [chain]. With the turn's kept proof covering [checkpoint] it is the chain
    the stored bytes give, read from the head the proof names and at most one
    bundle; when that disagrees and the proof is over stored bytes, and with
    no proof, this build's encoding of those messages decides. [false] when
    [checkpoint] holds fewer messages. *)
val value_begins_with :
  session_dir:string ->
  Agent_core.Checkpoint.t ->
  messages:int ->
  chain:Agent_core.Checkpoint_objects.chain ->
  (bool, prefix_error) result

(** {!value_begins_with} for a tail, by its own read proof: before its base
    only the stored chain decides, since the tail holds none of those
    messages to encode; after it a disagreeing stored chain over stored
    bytes is decided by the base's chain and this build's encoding of the
    tail's messages. *)
val tail_begins_with :
  session_dir:string ->
  tail ->
  messages:int ->
  chain:Agent_core.Checkpoint_objects.chain ->
  (bool, prefix_error) result
