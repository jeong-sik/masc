(** Saving a checkpoint to the canonical file.

    [save_agent_core_for_keeper] saves a Keeper's own checkpoint onto the
    stored head from the Keeper's proof and keeps the proof of what it wrote;
    [save_agent_core_classified] plans from every message and keeps nothing.
    Both return a [save_agent_core_outcome] and give the error as text.
    [save_agent_core_classified_typed] is the path they share. It takes the
    canonical writer ([write_canonical_durably] in both saves), the
    [save_owner] and the payload writer as arguments and keeps the error
    typed. It checks the transcript, reads what the canonical already holds
    and writes nothing when the incoming turn count is below it
    ([Stale_noop]). Otherwise it plans the objects, writes them and then the
    head, and, when the payload cannot be encoded, retries once with the
    offending JSON dropped. [save_agent_core_tail_for_keeper] saves a tail
    read by [load_agent_core_tail_for_save]: onto the stored head from the
    proof, or else after its base in the stored head, never from its own
    messages alone.
    [Keeper_checkpoint_store] includes this module. *)

open Keeper_checkpoint_store_history_files
open Keeper_checkpoint_store_session

(* Who a save plans from and keeps a proof for. Only a Keeper's own saves
   do; a save by a tool or a test plans from every message and keeps
   nothing. *)
type save_owner =
  | Save_for_keeper of string
  | Save_unowned

(* What a save writes: a whole checkpoint, or a tail whose messages follow
   the stored head's first [base.base_messages]. *)
type saved_value =
  | Save_whole of Agent_core.Checkpoint.t
  | Save_tail of Keeper_checkpoint_store_load.tail

val write_canonical_durably :
  ownership_root:string ->
  string ->
  string -> (Unix.stats, Keeper_fs.durable_write_error) result

val save_agent_core_classified_typed :
  write_canonical:(ownership_root:string ->
                   string ->
                   string ->
                   (Unix.stats, Keeper_fs.durable_write_error) result) ->
  save_owner:save_owner ->
  payload_writer:Checkpoint_payload_writer.t ->
  session_dir:string ->
  history_retained:int ->
  boundary:Agent_core.Checkpoint_objects.boundary ->
  saved_value ->
  (save_agent_core_outcome,
   save_agent_core_error)
  result

val save_agent_core_classified :
  session_dir:string ->
  history_retained:int ->
  boundary:Agent_core.Checkpoint_objects.boundary ->
  Agent_core.Checkpoint.t ->
  (save_agent_core_outcome, string)
  result

val save_agent_core_for_keeper :
  keeper_name:string ->
  session_dir:string ->
  history_retained:int ->
  boundary:Agent_core.Checkpoint_objects.boundary ->
  Agent_core.Checkpoint.t ->
  (save_agent_core_outcome, string)
  result

val save_agent_core_tail_for_keeper :
  keeper_name:string ->
  session_dir:string ->
  history_retained:int ->
  boundary:Agent_core.Checkpoint_objects.boundary ->
  Keeper_checkpoint_store_load.tail ->
  (save_agent_core_outcome, string)
  result
