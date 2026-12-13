(** Input checkpoint publication by one already executing Owner child. *)
type t

(** Why a tail cannot decide what the whole history decides: that its
    messages keep the retained input checkpoint as a prefix. *)
type whole_history_required =
  | Retained_prefix_not_shown of { retained_messages : int; first_message : int }
      (** The tail's stored chain over the first [retained_messages]
          messages differs from the retained head's. Bytes another build
          wrote differ while the values are the same, and the tail holds no
          values before message [first_message] to compare. *)
  | Retained_prefix_unread of Keeper_checkpoint_store.prefix_error
      (** The tail's stored chain over those messages could not be read. *)

type error =
  | Owner_failed of Keeper_owner_registry.command_error
  | Source_missing
  | Source_changed
  | Source_read_failed of Keeper_checkpoint_store.checkpoint_cas_error
  | Snapshot_failed of Keeper_turn_history.snapshot_error
  | Retention_unconfirmed of Keeper_checkpoint_store.checkpoint_installation
  | Whole_history_required of whole_history_required
      (** Only for a tail source; {!prepare} over the whole history decides. *)

val error_to_string : error -> string
val prepare : base_path:string -> keeper_name:string -> session_dir:string ->
  trace_id:Keeper_id.Trace_id.t -> source:Keeper_turn_history.t option -> (t, error) result
(** Capture the child and predecessor before dispatch. If input ownership is
    observed, read its retained head and compare the source's entire
    canonical pending request (including run, identity and question). Missing
    source or a consumed-versus-waiting mismatch refuses dispatch. Ordinary
    checkpoint progress need not have identical bytes to the last input change,
    but its messages must retain the exact input checkpoint as a prefix. The
    chain the source's stored bytes give over its first messages shows it
    without decoding the retained messages
    ({!Keeper_turn_history.shows_prefix}); when it does not, the retained
    messages are decoded and compared with a whole history's, also when the
    stored chain cannot be read. A tail whose chain does not show it, or
    cannot be read, is [Whole_history_required]. An
    unproven history cut requires explicit reconciliation before
    dispatch; two pending=None states alone cannot establish consumed-answer
    lineage. *)
val bind_retired_input_cut : t -> cut:Keeper_input_history_cut.t ->
  seed:Keeper_checkpoint_store.exact_checkpoint_snapshot ->
  operation_id:Keeper_chat_operation.Operation_id.t -> execution_digest:string ->
  observed:Keeper_native_call.state -> call:Keeper_native_call.t -> (t, error) result
(** Retain the verified cut, bind its actual seed, then atomically publish input
    ownership and the next native call. Failure never grants replay authority. *)
val publish_autonomous : t -> Keeper_turn_history.t -> (t, error) result
(** Retain [history]'s checkpoint and publish it as the autonomous input
    wait's reference. A tail is retained as the whole history it continues. *)
val publish_direct : t -> operation_id:Keeper_chat_operation.Operation_id.t ->
  execution_digest:string -> call_id:string -> observed:Keeper_checkpoint_ref.t ->
  Agent_core.Checkpoint.t -> (t * Keeper_checkpoint_ref.t, error) result
(** Retain exact bytes durably, then publish with the captured Owner witness.
    An installation whose durability is unknown remains an error carrying the
    installation; neither uncertain retention nor uncertain Owner commit permits
    replay.
    Session locks are released before entering the Owner mailbox. *)
