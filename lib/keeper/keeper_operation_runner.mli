(** Runs a Keeper's queued operations for its Owner: the runner the host gives, how a child ended, and what a settlement hands back to it. *)

module Chat_operation = Keeper_chat_operation

type operation_execution =
  | Operation_deferred
  | Operation_succeeded of { outcome_ref : string }
  | Operation_handed_over of { outcome_ref : string }
      (** The request ended without an answer of its own, and the Keeper's next
          turn takes the decision it waited for. Its row is [Succeeded]
          ({!Keeper_chat_operation_settlement.hand_over_running}). *)
  | Operation_failed of Chat_operation.failure
      (** The same facts are read back from the accepted operation on
          settlement and recovery. Before committing them, the Owner fills
          an absent outcome reference from this invocation's unambiguous
          turn. The store considers native call evidence when recording the
          public issue for this operation. *)

type operation_executor =
  sw:Eio.Switch.t ->
  keeper_name:string ->
  claim:(unit -> (Chat_operation.t option, Keeper_owner_error.error) result) ->
  operation_execution
(** One Owner-owned child execution. The executor must not cache an operation
    body before [claim]: [claim] is the mailbox-linearized Queued-to-Running
    boundary and returns the latest edited input. The callback belongs to
    this child only and can return at most one row. Stop, interrupt or
    return closes it before switch teardown. A later child gets its own. *)

type operation_runner =
  { ready : keeper_name:string -> bool
  ; execute : operation_executor
  ; on_execution_settled :
      keeper_name:string ->
      claimed_operation_id:Chat_operation.Operation_id.t option ->
      operations:Chat_operation.t list ->
      execution:operation_execution ->
      unit
  ; on_queued_operation_cancelled :
      keeper_name:string -> operations:Chat_operation.t list -> unit
  ; on_interrupted_by_restart :
      keeper_name:string -> operations:Chat_operation.t list -> unit
  }
(** Typed admission for the durable operation drain. [ready] must be a
    non-yielding in-memory read. When it returns [false], the FIFO head remains
    Queued and no child is started. The producer that makes the dependency
    ready must call {!wake_operation_drain}. Cooling runtime continuations alone
    recheck their live dependency witness at the Keeper observation interval.

    [on_execution_settled] runs after the child's effects have ended and the
    Owner has committed its accepted settlement. [operations] is the complete,
    ordered batch read directly from this Owner's store, including immutable
    terminal facts and each member's original input digest (the execution
    owner's aggregate digest remains on the claimed operation). The callback
    must not re-enter this Owner or look up a new
    admission capability. It projects retained facts idempotently; its failure
    cannot undo them. Failed operations are available through
    {!failed_operations_at_start} for restart projection recovery. If a store
    outage obscures the commit or its readback, availability recovery keeps
    the leader's identity until it can read and project the accepted batch.
    Deferred
    executions may have no terminal and must not be projected as completed.

    [on_queued_operation_cancelled] runs after {!cancel_queued_operation}
    commits and before it answers. No child ran, so [on_execution_settled]
    never sees this settlement. [operations] is the cancelled operation's
    batch read back from this Owner's store: the operation alone, or every
    member the cancel settled with it. The same rules hold: no re-entry, no
    new admission, idempotent projection whose failure undoes nothing.

    [on_interrupted_by_restart] runs after a process restart settles the
    turns it cut off: at {!start} for those it fails at once, and in
    {!complete_restart_settlement} for those whose native-call journal it
    read. No child ran, so [on_execution_settled] never sees them.
    [operations] is every batch that settlement ended, read back from this
    Owner's store, one after another: every row is Failed, or Succeeded when
    its answer was already given, and none Running. It is never an older
    Failed row: those are in {!failed_operations_at_start}.
    At {!start} the hook runs before the Owner is returned or registered.
    The same rules hold. *)

type child_end =
  | Child_returned
  | Child_interrupted_by_operator
  | Child_stopped_by_owner
  | Child_raised

type native_call_at_settlement =
  | Native_call_settleable
  | Native_call_effect_unknown
  | Native_call_left_for_restart_recovery
  | Native_call_closed_without_disposition

type active_native_call_policy =
  | Close_active_call
  | Leave_active_call_for_restart

val native_call_unknown_effect_success_detail : string

val active_native_call_policy : owner_stopping:bool -> ended:child_end -> operation_execution -> active_native_call_policy

val project_interrupted_by_restart : operation_runner:operation_runner option -> keeper_name:string -> Chat_operation.t list -> unit

val project_interrupted_at_start : operation_runner:operation_runner option -> keeper_name:string -> Keeper_chat_operation_store.t -> Chat_operation.t list -> unit

val accepted_execution : Chat_operation.t -> operation_execution option

type settleable
(** The Running batch and what its record says about sending its answer. *)

val settleable :
  Keeper_chat_operation_store.t -> (settleable option, Keeper_chat_operation_store.error) result
(** [None] when nothing runs, and when the native call of what runs is still
    open or of unknown effect: an operation cannot succeed over either. *)

type told =
  | Answered of { outcome_ref : string }
  | Delivery_unknown of Chat_operation.failure
      (** The answer began to go out to its channel and nothing says how that
          ended. [Delivery_failed] with the answer's turn as its outcome
          reference and [Check_effect] as its issue. *)

val told : stored_answer:(Chat_operation.t list -> string option) -> settleable -> told option
(** Whether the people asking have the answer of a batch whose turn is gone.
    The record of the send decides once a send began. Before that,
    [stored_answer] does ({!Keeper_owner.start_supervised}). *)

val settle_told :
  Keeper_chat_operation_store.t ->
  keeper_name:string ->
  stored_answer:(Chat_operation.t list -> string option) ->
  now:float ->
  (Chat_operation.t list, Keeper_chat_operation_store.error) result
(** Settles the {!settleable} batch by what {!told} says, and returns the
    operation it settled. For a store in which no child runs, before what is
    still Running there is requeued or failed. A batch that told nobody stays
    as it is, and so does one whose settlement the store refuses, which is
    logged. A store that cannot be read or written is an error. *)

val settled_execution : reported:operation_execution -> Chat_operation.t -> operation_execution option
(** {!accepted_execution} of a row that this settlement has just written.
    [reported] is what the child returned. It is [Operation_handed_over] when
    the child said so and the row was accepted under the same reference. *)

val read_pending_projection : Keeper_chat_operation_store.t -> Keeper_chat_operation_store.Operation.Operation_id.t -> ((Keeper_chat_operation_store.Operation.Operation_id.t * Keeper_chat_operation_store.Operation.t list * operation_execution) option, Keeper_chat_operation_store.error) result
