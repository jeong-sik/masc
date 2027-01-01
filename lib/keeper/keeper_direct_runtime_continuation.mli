(** Direct-operation adapter over the Owner journal and retained exact checkpoint.
    Deferral retains immutable owned bytes before committing their reference.
    Resume preserves newer shared history only when the original input and
    effects remain its exact prefix, restores the original execution scope,
    and durably admits an explicit continuation if another scope intervened.
    A retry that already has no valid dispatch at admission leaves the
    current history alone. Dispatch is checked again after the write.
    Missing original bytes never authorize reconstruction or replay. *)
type admission
val installed : admission -> Keeper_turn_history.installed
(** The history the turn goes on from, as {!load} stored it. *)

val recovery_input : admission -> Keeper_checkpoint_ref.t option
(** The installed checkpoint if it ends in this operation's recovery
    instruction, including a second load before {!consume}. Only an
    instruction marked by the operation can qualify on a second load. *)

val lane : admission -> Keeper_walk_order.deferred_runtime_lane
val load : base_path:string -> keeper_name:string -> operation_id:Keeper_chat_operation.Operation_id.t ->
  session_dir:string -> session_id:string -> from:(unit -> int) -> (admission option, string) result
(** [from] is the message to read the current history back to
    ({!Keeper_continued_history.read}). It is asked only when a retry is
    pending. *)
val consume : base_path:string -> keeper_name:string -> operation_id:Keeper_chat_operation.Operation_id.t ->
  admission -> (unit, string) result
val defer : base_path:string -> keeper_name:string -> operation_id:Keeper_chat_operation.Operation_id.t ->
  session_dir:string -> session_id:string -> dispatch_snapshot:Runtime.keeper_dispatch_snapshot ->
  Keeper_walk_order.deferred_runtime_lane -> (unit, string) result

module For_testing : sig
  val validate_scope : operation_id:Keeper_chat_operation.Operation_id.t ->
    Agent_core.Checkpoint.t -> (unit, string) result

  (** When a deferred chat retry becomes claimable (RFC-provider-path-rest
      §3.4), and what holds it until then. [After_path_rest]: the walk head
      rests until then, and the Owner re-reads that rest while the retry
      cools. [After_stall_interval] applies to an unsent stall (including
      an interrupted input count) when the next walk would call the same
      runtime. No path standing releases this wait early. The walk here names no Keeper and keeps to the
      assignment; a deferred retry walks as its Keeper. *)
  type retry_start =
    | Claimable_now
    | After_path_rest of float
    | After_stall_interval of float

  val retry_start : now:float -> Keeper_walk_order.deferred_runtime_lane -> retry_start
  val restore_retry : keeper_name:string -> Keeper_semantic_execution.runtime_retry ->
    (Keeper_semantic_execution.runtime_retry, string) result
  val retry_wait : keeper_name:string -> dispatch_snapshot:Runtime.keeper_dispatch_snapshot ->
    lane:Keeper_walk_order.deferred_runtime_lane -> Keeper_owner.runtime_retry_wait
end
