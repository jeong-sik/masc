(** Gate-specific direct continuation. Original ownership is checked against a
    retained exact snapshot; newer canonical history is preserved. *)
type admission
val checkpoint : admission -> Agent_core.Checkpoint.t option
val official_client : admission -> Keeper_semantic_execution.official_client_checkpoint option
val resolution : admission -> Keeper_event_queue.hitl_resolution
val source_reference : admission -> Keeper_checkpoint_ref.t option
val load : config:Workspace.config -> meta:Keeper_meta_contract.keeper_meta ->
  operation_id:Keeper_chat_operation.Operation_id.t -> session_dir:string ->
  (admission option, string) result
val runtime_lane : admission -> Keeper_turn_driver.deferred_runtime_lane option
type yield_source =
  | Captured_agent_core of Keeper_turn_history.snapshot
  | Returned_agent_core of Keeper_turn_history.t
  | Returned_official_client of { settled_session : Keeper_official_client_session_store.t; frame : Keeper_repetition_snapshot.t }
val suspend : source:(yield_source, string) result -> ?runtime_lane:Keeper_turn_driver.deferred_runtime_lane -> config:Workspace.config -> keeper_name:string ->
  operation_id:Keeper_chat_operation.Operation_id.t -> session_dir:string -> session_id:string ->
  approval_ids:string list -> unit -> (bool, string) result
val reconcile : config:Workspace.config -> meta:Keeper_meta_contract.keeper_meta -> (unit, string) result
val discharge : config:Workspace.config -> keeper_name:string -> operation_id:Keeper_chat_operation.Operation_id.t ->
  user_message:string -> checkpoint:Agent_core.Checkpoint.t -> admission -> (unit, string) result

(** A checkpoint-less Gate reconciliation is nonterminal but cannot supply a
    resume reference. The original request and obligations remain durable. *)
type pending = Bound_checkpoint of Keeper_checkpoint_ref.t | Bound_official_client of Keeper_semantic_execution.official_client_checkpoint | Checkpoint_reconciliation
  | Input_wait of Keeper_semantic_execution.input_wait
  | Input_restart of Keeper_semantic_execution.input_restart
(** Input_wait and Input_restart are nonterminal original operations, not
    resumable checkpoints: the first awaits a person, the second runs again
    from its admitted input. *)
val pending : base_path:string -> keeper_name:string -> operation_id:Keeper_chat_operation.Operation_id.t ->
  (pending option, string) result

(** Called by the official adapter's post-write callback. The inputs are the
    prepared arguments passed to that adapter, not serialized wire bytes. The
    complete Gate message and stable replay identity must remain in those inputs:
    [transmitted] equals the prepared text, or [blocks] end with exactly the
    prepared [resolution_blocks] of {!Keeper_gate_replay.model_message}. *)
val observe_native_input : ?blocks:Agent_core.Types.content_block list -> prepared:Keeper_gate_replay.model_message -> config:Workspace.config -> user_message:string -> admission -> transmitted:string -> (unit, string) result
(** Discharge only after transmitted input and a later native turn settled in the original session. *)
val complete_native : config:Workspace.config -> keeper_name:string -> operation_id:Keeper_chat_operation.Operation_id.t ->
  admission -> (unit, string) result
(** After successful continuation, record completion for the existing spent-wake intake. *)
val record_completed : config:Workspace.config -> keeper_name:string -> admission ->
  (Keeper_approval_queue.continuation_projection_result, string) result

(** The cause a failed official-client continuation ends its operation with.
    Such a continuation cannot be suspended again: its lane returns no Agent
    Core checkpoint and the failed resume left its session unsettled. The cause
    is [Gate_session_full] when the session is durably [Vendor_session_full]
    from this Gate's own resume, and [run_failure], the cause the failed run
    names, otherwise. An Agent Core admission is [None]: its failed attempt's
    checkpoint is what the caller suspends from. *)
val failed_run_end : config:Workspace.config -> keeper_name:string ->
  run_failure:Keeper_request_failure.cause -> admission ->
  (Keeper_request_failure.cause option, string) result

(** The full-session decision {!failed_run_end} makes once the session is
    loaded: [Some] only
    for a [Vendor_session_full] recovery on the checkpoint's own client kind and
    runtime whose failed claim resumed the checkpoint's own session and turn. *)
val session_full_cause : checkpoint:Keeper_semantic_execution.official_client_checkpoint ->
  approval_id:string -> Keeper_official_client_session_store.t option ->
  Keeper_request_failure.cause option

val finish_run : config:Workspace.config -> keeper_name:string ->
  operation_id:Keeper_chat_operation.Operation_id.t -> admission ->
  ('a, Agent_core.Error.t) result -> ('a, Agent_core.Error.t) result
(** Settle delivered native Gate input even when output acceptance failed.
    The original output error is retained; an untransmitted or unsettled input
    does not discharge its obligation. *)

module For_testing : sig
  val resume_runtime_lane : keeper_name:string -> Keeper_semantic_execution.runtime_retry ->
    (Keeper_turn_driver.deferred_runtime_lane, string) result
end
