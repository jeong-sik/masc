(** The states of a chat task that ends its turn to wait for a background
    receipt, and the transition between them for every event.

    The model is RFC-keeper-turn-ends-while-waiting-for-a-receipt-state-machine
    section 3.2 and [ReceiptWaitStateLaws] in the Rocq suite. A task's state is
    derived from its operation row and its owner record, so nothing here is
    stored. [step] is the table written down; the store tests drive each cell
    against the real store and compare. *)

(** What the owner record says about a task's requests. *)
type awaiting =
  | No_receipts  (** The task never waited, or its record holds no entry. *)
  | Receipt_pending  (** An entry whose receipt is not in the outbox yet. *)
  | Receipts_arrived  (** Every entry arrived. *)

val awaiting : Keeper_semantic_execution.receipt_obligation list -> awaiting

(** A turn sees free requests and those it owns. [None] is a patrol
    with no execution. Administrative inspection uses a separate path. *)
val visible_to :
  viewer:Keeper_execution_scope_id.t option -> owner:Keeper_execution_scope_id.t option -> bool

(** First request already held by another active execution. A retransmission
    by the same owner can keep its original receipt state. *)
val first_conflict :
  owner:(string -> Keeper_execution_scope_id.t option) ->
  scope:Keeper_execution_scope_id.t -> string list -> string option

type placement = Blocked | In_place | Join_tail

(** [Join_tail] is eligible with a timer that has not yet been consumed.
    A pending receipt or closed phase still blocks a claim. *)
val placement : now:float -> Keeper_semantic_execution.t -> placement

(** A transition to an eligible place from a wait joins the queue tail once. *)
val release_at_tail : before:placement -> after:placement -> bool

(** What took the run of a request away. *)
type lost_to =
  | Process_ended
  | Store_lost  (** The process lives on, and only its store was lost. *)

(** What becomes of a request whose run is gone. *)
type lost_run =
  | Left_running  (** Only the journal of its open call can tell. *)
  | Comes_back
      (** It is queued again where it stood, with its input and its receipts.
          A stored wait and an open call go on from there. *)
  | Fails
      (** A person stopped its call, nobody knows what one of its tools did,
          or the lost run alone had what a person answered. *)

(** [Restart.verdict_of] in [ReceiptWaitStateLaws], read off the record of the
    request. [None] is a request that left no record: it has its input.
    [journal_read] is whether the journal of an open call was read and holds
    no end of the call; an end that it does hold is written into the record
    first. *)
val lost_run :
  lost_to -> journal_read:bool -> now:float -> Keeper_semantic_execution.t option -> lost_run

type task =
  | Queued  (** No receipts. Other waits can still block a claim. *)
  | Waiting  (** Turn ended and a receipt is pending; not claimable. *)
  | Ready  (** Every awaited receipt arrived. Check the phase before a claim. *)
  | Running  (** Holds the slot. *)
  | Succeeded
  | Failed
  | Cancelled

val task : Keeper_chat_operation.state -> awaiting -> task
(** [Waiting] and [Ready] are [Queued] operation rows. Entries on a running or
    ended task do not change its state. *)

type receipt_presence =
  | Receipt_written  (** The request's receipt is already in the outbox. *)
  | Receipt_not_written  (** The worker is still running. *)

type event =
  | Claim
  | Wait of receipt_presence
  | Resolve
  | Complete
  | Fail
  | Cancel
  | Restart

type outcome =
  | Moves_to of task
  | Stays  (** Normal; nothing changes. *)
  | Rejected  (** The caller learns the event did not happen; nothing changes. *)

val step : task -> event -> outcome
(** Total over every task and event. A task that waits again is a [Running]
    task that [Wait]s, so its earlier entries are not removed until it ends. *)

val all_tasks : task list
val all_events : event list
(** Every task and every event, for tests that must reach each pair. *)

val task_to_string : task -> string
val event_to_string : event -> string
