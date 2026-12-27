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
          turn. If switch teardown raises after a failure was returned,
          the stop supplies the cause while the returned turn reference
          and evidence of committed or uncertain effects survive. The
          store also considers native call evidence when recording the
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
    [operations] is every batch that settlement failed, read back from this
    Owner's store, one after another: every row is Failed, none Running. It
    is never an older Failed row: those are in {!failed_operations_at_start}.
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

(** What stands where the conversation of a Keeper keeps the answer of a
    request. There is one such place, and the line that says a request failed
    goes there too. *)
type answer_place =
  | Empty
  | Answered of
      { outcome_ref : string
      ; tell_the_asker : unit -> (unit, string) result
          (** When another Keeper asked, puts the answer in that Keeper's
              queue, once, however often it is called. *)
      }
  | Not_an_answer
      (** A failure line, an answer that is not known to have reached the one
          who asked, or a conversation that does not read. *)

val settle_concluded :
  Keeper_chat_operation_store.t ->
  keeper_name:string ->
  stored_answer:(Chat_operation.t list -> answer_place) ->
  cause:Keeper_chat_operation_settlement.running_settlement ->
  now:float ->
  (Chat_operation.t list, Keeper_chat_operation_store.error) result
(** Ends the Running operation when [stored_answer] finds the place of its
    answer taken ({!Keeper_owner.start_supervised}): run again, it could not
    store an answer there. An answer that was given settles it as succeeded.
    Anything else fails it as [cause] says, and so does an answer whose
    success the store refuses, because the native call is still open or of
    unknown effect, and one that the Keeper that asked cannot be told. Returns
    what it failed. For a store in which no child runs, before
    {!Keeper_chat_operation_settlement} judges what is still Running there. An
    operation whose place is empty stays as it is. *)

val settled_execution : reported:operation_execution -> Chat_operation.t -> operation_execution option
(** {!accepted_execution} of a row that this settlement has just written.
    [reported] is what the child returned. It is [Operation_handed_over] when
    the child said so and the row was accepted under the same reference. *)

val read_pending_projection : Keeper_chat_operation_store.t -> Keeper_chat_operation_store.Operation.Operation_id.t -> ((Keeper_chat_operation_store.Operation.Operation_id.t * Keeper_chat_operation_store.Operation.t list * operation_execution) option, Keeper_chat_operation_store.error) result
