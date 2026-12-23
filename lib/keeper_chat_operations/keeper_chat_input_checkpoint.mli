(** The checkpoint a conversation's next input starts from, and what clearing its history does to it. *)

type input_checkpoint_update =
  | Input_checkpoint_updated
  | Input_checkpoint_source_changed of Keeper_chat_operation_store.input_checkpoint_observation

val input_checkpoint : Keeper_chat_operation_store.t -> trace_id:Keeper_id.Trace_id.t ->
  (Keeper_chat_operation_store.input_checkpoint_observation, Keeper_chat_operation_store.error) result
(** Input_unobserved is only available in a fresh journal. A missing trace in
    a journal with unresolved prior input history is Prior_input_unavailable,
    never Unobserved. Input_observed points to exact retained bytes, including
    consumed pending_input=None. None of these grants dispatch authority. *)

val update_input_checkpoint : ?allow_turn_reset:bool -> Keeper_chat_operation_store.t ->
  observed:Keeper_checkpoint_ref.t option ->
  checkpoint:Keeper_checkpoint_ref.t -> (input_checkpoint_update, Keeper_chat_operation_store.error) result
(** Owner-serialized predecessor CAS for the trace in checkpoint. The caller
    retains and validates the exact payload first. A stale predecessor returns
    the actual reference without writing. Uncertain commit remains an error;
    reread the actual relation to reconcile it, never blindly retry.
    This relation survives immutable operation/semantic terminal settlement. *)

val register_created_input_checkpoint : Keeper_chat_operation_store.t -> checkpoint:Keeper_checkpoint_ref.t ->
  (input_checkpoint_update, Keeper_chat_operation_store.error) result
(** Explicit new-trace registration, called only after the Owner validates the
    producer-owned creation seed for an empty actor. Registers this one exact
    retained reference even when prior history is unavailable; never changes
    the global floor. A different existing reference is refused. An exact
    existing reference is an idempotent observation, not permission to replay
    metadata or dispatch. This low-level storage function cannot validate the
    creation capability or filesystem evidence; the Owner must do so first. *)

val history_clear_input_checkpoint : Keeper_chat_operation_store.t -> trace_id:Keeper_id.Trace_id.t ->
  (Keeper_checkpoint_ref.t option, Keeper_chat_operation_store.error) result
(** Maintenance admission in a journal transaction. Refuse unavailable prior
    input, running operations and nonterminal semantic executions, whatever
    native call they hold. A settled execution never resumes, so the native
    receipt it keeps does not refuse the clear. Neither does a direct
    [Interrupted_execution] whose operation already ended and which names no
    native call, checkpoint or Gate approval. None is a genuinely unobserved
    input, never a forgotten consumed request. *)

val commit_history_clear_input_checkpoint : ?allow_turn_reset:bool -> Keeper_chat_operation_store.t ->
  trace_id:Keeper_id.Trace_id.t ->
  observed:Keeper_checkpoint_ref.t option -> checkpoint:Keeper_checkpoint_ref.t option ->
  (input_checkpoint_update, Keeper_chat_operation_store.error) result
(** Recheck the same unsettled-state guard and exact input predecessor in one
    transaction before publishing a confirmed operator clear. None revalidates
    genuinely fresh no-payload clears only; it cannot remove an observed input.
    The Owner must validate its original maintenance capability and the actual
    retained/canonical installation receipt. Filesystem and journal commits are
    separate. An uncertain commit remains Error and does not authorize replay. *)

val input_predecessor_matches : Keeper_checkpoint_ref.t option -> Keeper_chat_operation_store.input_checkpoint_observation -> bool

val install_input_checkpoint_with_db : Keeper_chat_operation_store.t -> previous:Keeper_checkpoint_ref.t option -> Keeper_checkpoint_ref.t -> (unit, Keeper_chat_sqlite.Store_error.t) result

val check_input_predecessor : allow_turn_reset:bool -> observed:Keeper_checkpoint_ref.t option -> checkpoint:Keeper_checkpoint_ref.t -> (unit, Keeper_chat_operation_store.error) result
