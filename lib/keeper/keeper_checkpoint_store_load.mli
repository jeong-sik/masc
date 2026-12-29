(** Loading the canonical AGENT_CORE checkpoint of a session.

    [load_agent_core] reads the checkpoint. [load_agent_core_for_save] also
    keeps the proof of the head it read for the Keeper that saves next
    ({!Keeper_checkpoint_store_proofs}). [load_agent_core_tail_for_save]
    reads only a tail of it and keeps the proof of the head for that tail. [turn_history_of_load] reads a load result as a
    [turn_history]: a missing checkpoint is [No_saved_history], a superseded
    version is [Saved_history_superseded], and every other failure stays an
    error. [canonical_message_count] answers from the cached summary or the
    head on disk, and [canonical_byte_count] from the cached summary or the
    size of the file; neither loads the history, and [Ok None] means there is
    no checkpoint. [Keeper_checkpoint_store] includes this module. *)

open Keeper_checkpoint_store_decode

type 'history turn_history =
  | Saved_history of 'history
  | No_saved_history
  | Saved_history_superseded of { expected : int; got : int }

val turn_history_of_load :
  ('history, checkpoint_load_error) result ->
  ('history turn_history, checkpoint_load_error) result

val load_agent_core :
  session_dir:string ->
  session_id:string ->
  (Agent_core.Checkpoint.t,
   checkpoint_load_error)
  result

(** {!load_agent_core} with the proof of the head it read. The proof is the
    caller's alone: no save is given it, so the proof the turn's next save
    plans from does not change. *)
val load_agent_core_proven :
  session_dir:string ->
  session_id:string ->
  (Agent_core.Checkpoint.t * Agent_core.Checkpoint_objects.proof,
   checkpoint_load_error)
  result

val load_agent_core_for_save :
  keeper_name:string ->
  session_dir:string ->
  session_id:string ->
  (Agent_core.Checkpoint.t,
   checkpoint_load_error)
  result

(** A checkpoint read from a closed-turn boundary to its end. Its messages
    follow the stored head's first [base.base_messages]. Only
    {!load_agent_core_tail_for_save} gives a tail its base;
    {!tail_with_checkpoint} keeps it. [proof] is that read's: it holds the
    tail's first messages as read, so a checkpoint that begins with them is
    named as the whole stored history from it ({!Agent_core.Checkpoint_objects.content_digest_onto}),
    whatever proof the store keeps by then. *)
type tail = private
  { checkpoint : Agent_core.Checkpoint.t
  ; base : Agent_core.Checkpoint_objects.tail_base
  ; proof : Agent_core.Checkpoint_objects.proof
  }

(** What {!Agent_core.Checkpoint_objects.load_tail} gave, as a tail. For the
    store's own reads: any other pair is not one. *)
val tail_of_read : Agent_core.Checkpoint.t -> Agent_core.Checkpoint_objects.proof -> tail

(** [tail] with [checkpoint] in place of its checkpoint, at the same base. *)
val tail_with_checkpoint : tail -> Agent_core.Checkpoint.t -> tail

(** [tail] as its save stored it: the stored checkpoint, which can be a
    recovery copy with new message values, and the save's written proof
    ({!Saved}'s [written]), which holds those messages at the tail's base. *)
val tail_as_saved :
  tail -> Agent_core.Checkpoint.t -> Agent_core.Checkpoint_objects.proof -> tail

val load_agent_core_tail_for_save :
  keeper_name:string ->
  session_dir:string ->
  session_id:string ->
  from:int ->
  (tail, checkpoint_load_error) result

val canonical_message_count :
  session_dir:string ->
  session_id:string ->
  (int option, checkpoint_load_error)
  result

val canonical_byte_count :
  session_dir:string ->
  session_id:string ->
  (int option, checkpoint_load_error)
  result
