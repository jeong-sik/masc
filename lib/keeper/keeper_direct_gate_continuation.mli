(** Gate-specific direct continuation. Original ownership is checked against a
    retained exact snapshot; newer canonical history is preserved. *)
type admission
val checkpoint : admission -> Agent_core.Checkpoint.t option
val official_client : admission -> Keeper_semantic_execution.official_client_checkpoint option
val resolution : admission -> Keeper_event_queue.hitl_resolution

(** Why a request that waited for an approval does not go on, and who does. *)
type not_resumed =
  | Decision_unusable of string  (** nobody: the approval can no longer be used *)
  | Request_ended of string
      (** the Keeper's next turn: the decision is left to it *)

val not_resumed_to_string : not_resumed -> string
(** For the person who sent the request. It says whether to send it again. *)

val load : config:Workspace.config -> meta:Keeper_meta_contract.keeper_meta ->
  operation_id:Keeper_chat_operation.Operation_id.t -> session_dir:string ->
  (admission option, not_resumed) result
(** Where a claimed request goes on once its approval is decided. [Error] ends
    the request. *)
val reload : config:Workspace.config -> keeper_name:string ->
  operation_id:Keeper_chat_operation.Operation_id.t -> checkpoint:Agent_core.Checkpoint.t ->
  (admission option, string) result
(** The admission of a run that a server stop cut, when its open native call
    goes on from [checkpoint]. The model has the decision already. [Some] while
    the request owes the approval, so the run can still make the approved call
    and {!finish_run} settles it. *)
val runtime_lane : admission -> Keeper_turn_driver.deferred_runtime_lane option
type yield_source =
  | Captured_agent_core of Keeper_turn_history.snapshot
  | Returned_agent_core of Keeper_turn_history.t
  | Returned_official_client of { settled_session : Keeper_official_client_session_store.t; frame : Keeper_repetition_snapshot.t }
val suspend : source:(yield_source, string) result -> ?runtime_lane:Keeper_turn_driver.deferred_runtime_lane -> config:Workspace.config -> keeper_name:string ->
  operation_id:Keeper_chat_operation.Operation_id.t -> session_dir:string -> session_id:string ->
  approval_ids:string list -> unit -> (bool, string) result
val reconcile : config:Workspace.config -> meta:Keeper_meta_contract.keeper_meta -> (unit, string) result
(** Give each waiting request the answer to its approvals, whether or not it can
    still go on. A failure stays with its own request: the others are settled,
    and the failures come back together. *)
val discharge : config:Workspace.config -> keeper_name:string -> operation_id:Keeper_chat_operation.Operation_id.t ->
  user_message:string -> checkpoint:Agent_core.Checkpoint.t -> admission -> (unit, string) result
(** The evidence of the decision is in [checkpoint], so the request has it. The
    approval's continuation slot is settled first and the request stops naming
    the approval after that. While the request runs, no turn takes a decision
    that has either.

    An approved call that the host does not make stays open: the model makes it
    again in this run, and {!finish_run} settles it. Nothing is left to do for
    an admission of {!reload}. *)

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
(** Discharge only after transmitted input and a later native turn settled in the original session.
    The order is that of {!discharge}. For an Agent Core run it settles the
    approved call that {!discharge} left open, and nothing else. *)
val complete_native : config:Workspace.config -> keeper_name:string -> operation_id:Keeper_chat_operation.Operation_id.t ->
  admission -> (unit, string) result

(** The cause a failed official-client continuation ends its operation with.
    Such a continuation cannot be suspended again: its lane returns no Agent
    Core checkpoint and the failed resume left its session unsettled. The cause
    is [Gate_session_full] when the session is durably [Vendor_session_full]
    from this Gate's own resume, and the cause that [run_error] names otherwise.
    An Agent Core admission ends with that cause while the request still names
    its decided approval, because a wait for it would be over at once. After that
    it is [None]: the failed attempt's checkpoint is what the caller suspends
    from. When the client refused to go on before it read the decision, the cause
    says what {!Request_ended} says. *)
val failed_run_end : config:Workspace.config -> keeper_name:string ->
  operation_id:Keeper_chat_operation.Operation_id.t ->
  run_error:Agent_core.Error.t -> admission ->
  (Keeper_request_failure.cause option, string) result

(** The full-session decision {!failed_run_end} makes once the session is
    loaded: [Some] only
    for a [Vendor_session_full] recovery on the checkpoint's own client kind and
    runtime whose failed claim resumed the checkpoint's own session and turn. *)
val session_full_cause : checkpoint:Keeper_semantic_execution.official_client_checkpoint ->
  approval_id:string -> Keeper_official_client_session_store.t option ->
  Keeper_request_failure.cause option

val finish_run : config:Workspace.config -> keeper_name:string ->
  operation_id:Keeper_chat_operation.Operation_id.t -> model_answered:bool -> admission ->
  ('a, Agent_core.Error.t) result -> ('a, Agent_core.Error.t) result
(** Settle delivered native Gate input even when output acceptance failed.
    [model_answered] says whether any model request of this run was answered. An
    Agent Core run that failed without an answer settles nothing: the model did
    not read the decision, so the request still owes the approval and
    {!failed_run_end} ends it. An admission of {!reload} was answered before the
    stop.
    The original output error is retained; an untransmitted or unsettled input
    does not discharge its obligation. A completed run whose input cannot be
    settled ends with that error. *)

module For_testing : sig
  val resume_runtime_lane : keeper_name:string -> Keeper_semantic_execution.runtime_retry ->
    (Keeper_turn_driver.deferred_runtime_lane, string) result
end
