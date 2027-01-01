(** The Keeper's current history, for a direct operation that stopped at a
    checkpoint and goes on from what the Keeper's history has become since.

    The operation goes on only when that history still begins with every
    message it stopped at. The history is read back to where the turn's
    requests start, not whole: the head it stopped at names the chain over its
    messages, and the stored chain of the current history shows the same
    prefix without reading the messages. When it does not show it, the whole
    history is read and the messages decide. *)

type t = private
  { source : Keeper_turn_history.snapshot  (** The canonical, as it was read. *)
  ; checkpoint : Agent_core.Checkpoint.t
      (** [source]'s checkpoint with the operation's execution scope restored
          and active. It is not stored until {!install}. *)
  ; scope_was_active : bool
      (** The operation's scope was the active one already: no other work ran
          on this history after the operation stopped. *)
  }

type refusal =
  | Current_unavailable of Keeper_checkpoint_store.checkpoint_ref_load_error
  | Stopped_at_unavailable of Keeper_checkpoint_store.checkpoint_cas_error
      (** The messages the operation stopped at could not be read, and the
          stored chain did not show them. *)
  | Not_continued
      (** The current history no longer begins with the messages the operation
          stopped at. *)
  | Scope_unrestored of Keeper_repetition_snapshot.error

(** [read ~from ~operation_id ~stopped_in ~stopped_at ~scope] reads the
    canonical of [session_id] back to [from ()], which is asked once.
    [stopped_at] is the head the operation retained under [stopped_in], and
    [scope] its repetition frame. *)
val read :
  session_dir:string ->
  session_id:string ->
  from:(unit -> int) ->
  operation_id:Keeper_chat_operation.Operation_id.t ->
  stopped_in:string ->
  stopped_at:Keeper_checkpoint_store.retained_head ->
  scope:Keeper_repetition_snapshot.t ->
  (t, refusal) result

(** Store the read [checkpoint], followed by [adds], over the canonical it was
    read from. The turn that goes on continues the stored turn. *)
val install :
  keeper_name:string ->
  session_dir:string ->
  adds:Agent_core.Types.message list ->
  t ->
  (Keeper_turn_history.installed, Keeper_checkpoint_store.checkpoint_installation) result

(** As {!install}, also retaining the exact checkpoint identity returned
    by the successful write. *)
val install_with_reference :
  keeper_name:string ->
  session_dir:string ->
  adds:Agent_core.Types.message list ->
  t ->
  (Keeper_turn_history.installed * Keeper_checkpoint_ref.t,
   Keeper_checkpoint_store.checkpoint_installation) result
