(** Gate-specific direct continuation. Original ownership is checked against a
    retained exact snapshot; newer canonical history is preserved. *)
type admission
val installed : admission -> Keeper_turn_history.installed option
(** The history the turn goes on from, as {!load} stored it. [None] for an
    official client, which keeps its own, and for a {!reload}. *)
val official_client : admission -> Keeper_semantic_execution.official_client_checkpoint option
val resolution : admission -> Keeper_event_queue.hitl_resolution

(** Why the Keeper's next turn takes a decision over from its request. *)
type left_to_next_turn =
  | Conversation_elsewhere of string
      (** The conversation no longer stands where the request stopped in it, as
          when another turn went on with it. Nothing failed. *)
  | Could_not_go_on of string
      (** The conversation, or the runtime for it, could not be read or saved. *)

(** Why a request that waited for an approval does not go on, and who does. *)
type not_resumed =
  | Wait_unreadable of string
      (** not known: the store could not say whether the request waits at all *)
  | Decision_unusable of string
      (** nobody: the approval can no longer be used, so the person has to send
          the request again *)
  | Next_turn_goes_on of left_to_next_turn
      (** the Keeper's next turn: the decision is left to it, and the request
          ends without a failure *)

val load : config:Workspace.config -> meta:Keeper_meta_contract.keeper_meta ->
  operation_id:Keeper_chat_operation.Operation_id.t -> session_dir:string -> from:(unit -> int) ->
  (admission option, not_resumed) result
(** Where a claimed request goes on once its approval is decided. [Error] ends
    the request. [from] is the message to read the current history back to
    ({!Keeper_continued_history.read}). It is asked only when an Agent Core
    checkpoint waits for the decision. *)
val reload : config:Workspace.config -> keeper_name:string ->
  operation_id:Keeper_chat_operation.Operation_id.t ->
  (admission option, string) result
(** The approval that a request takes along when it goes on after an earlier run
    read the decision: from a checkpoint, on another runtime, or with the native
    call that a server stop cut. The admission has no checkpoint of its own.
    [Some] while the request owes the approval, so the run can still make the
    approved call and {!finish_run} settles it. *)
val runtime_lane : admission -> Keeper_walk_order.deferred_runtime_lane option
type yield_source =
  | Captured_agent_core of Keeper_turn_history.snapshot
  | Returned_agent_core of Keeper_turn_history.t
  | Returned_official_client of { settled_session : Keeper_official_client_session_store.t; frame : Keeper_repetition_snapshot.t }
val suspend : source:(yield_source, string) result -> ?runtime_lane:Keeper_walk_order.deferred_runtime_lane -> config:Workspace.config -> keeper_name:string ->
  operation_id:Keeper_chat_operation.Operation_id.t -> session_dir:string -> session_id:string ->
  approval_ids:string list -> unit -> (bool, string) result
(** [Owner_stopping]: the Owner no longer takes commands because the server or
    the Keeper is stopping. The Gate state is durable, so the next start
    reconciles it. *)
type reconcile_error = Owner_stopping | Not_reconciled of string
val reconcile : config:Workspace.config -> meta:Keeper_meta_contract.keeper_meta -> (unit, reconcile_error) result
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
    again in this run or in one that goes on from it, and {!finish_run} settles
    it. *)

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

(** What the end of a run did with the decision. *)
type run_end =
  | Received  (** The request is past the approval. *)
  | Taken_along
      (** The request goes on, and the unused approval with it. The request
          still names it, so no turn takes it. *)
  | Left
      (** The request does not go on, and no model is known to have read the
          decision: the Keeper's next turn has it. *)

val finish_run : config:Workspace.config -> keeper_name:string ->
  operation_id:Keeper_chat_operation.Operation_id.t -> model_answered:bool ->
  goes_on:bool -> admission ->
  ('a, Agent_core.Error.t) result -> ('a, Agent_core.Error.t) result * run_end
(** Settle the decision at the end of a run, also when output acceptance failed.
    [model_answered] says whether any model request of this run was answered.
    An official client counts as answered once a later native turn settled in
    the original session. [goes_on] says that the run left something to go on
    from and asked for no new approval. A request that still owes another
    approval does not go on, and neither does one whose official-client
    continuation failed.

    A used approval is settled. An unused one is closed when the model read it
    and the request does not go on. An unread or a taken along one stays open.
    The original output error is retained. A completed run whose decision cannot
    be settled ends with that error. *)

(** What a failed resumed run means for its request. *)
type request_end =
  | Stays_open  (** It goes on or ends like any other. *)
  | Ends_with of Keeper_request_failure.cause
  | Goes_to_next_turn of string
      (** The client refused to go on before it read the decision, for the
          reason given. As {!Conversation_elsewhere}: nothing failed at the
          work. *)

(** A failed official-client continuation cannot be suspended again: its lane
    returns no Agent Core checkpoint and the failed resume left its session
    unsettled. So it [Ends_with] [Gate_session_full] when the session is durably
    [Vendor_session_full] from this Gate's own resume, [Goes_to_next_turn] when
    the client refused it and {!Left} the decision, and otherwise [Ends_with]
    the cause that [run_error] names. Any other run ends its request in the same
    way when it {!Left} the decision, because a wait for a decided approval
    would be over at once. Otherwise the request [Stays_open]. *)
val failed_run_end : config:Workspace.config -> keeper_name:string ->
  run_error:Agent_core.Error.t -> admission * run_end ->
  (request_end, string) result

(** The full-session decision {!failed_run_end} makes once the session is
    loaded: [Some] only
    for a [Vendor_session_full] recovery on the checkpoint's own client kind and
    runtime whose failed claim resumed the checkpoint's own session and turn. *)
val session_full_cause : checkpoint:Keeper_semantic_execution.official_client_checkpoint ->
  approval_id:string -> Keeper_official_client_session_store.t option ->
  Keeper_request_failure.cause option

module For_testing : sig
  val resume_runtime_lane : keeper_name:string -> Keeper_semantic_execution.runtime_retry ->
    (Keeper_walk_order.deferred_runtime_lane, string) result
end
