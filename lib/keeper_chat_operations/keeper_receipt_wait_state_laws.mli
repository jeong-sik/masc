
val negb : bool -> bool

val app : 'a1 list -> 'a1 list -> 'a1 list

val existsb : ('a1 -> bool) -> 'a1 list -> bool

type obligation_state =
| Obs_pending
| Obs_in_outbox
| Obs_source_lost

type awaiting =
| Aw_no_receipts
| Aw_receipt_pending
| Aw_receipts_arrived

type op_row_state =
| Op_queued
| Op_running
| Op_succeeded
| Op_failed
| Op_cancelled

type task_state =
| Tk_queued
| Tk_waiting
| Tk_ready
| Tk_running
| Tk_succeeded
| Tk_failed
| Tk_cancelled

type receipt_presence =
| Rp_written
| Rp_not_written

type wait_event =
| Ev_claim
| Ev_wait of receipt_presence
| Ev_resolve
| Ev_complete
| Ev_fail
| Ev_cancel
| Ev_restart

type step_outcome =
| Out_moves_to of task_state
| Out_stays
| Out_rejected

val all_tasks : task_state list

val all_events : wait_event list

val has_pending_obligation : obligation_state list -> bool

val derive_awaiting : obligation_state list -> awaiting

val derive_task : op_row_state -> awaiting -> task_state

val step : task_state -> wait_event -> step_outcome

val visible_to : ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 option -> bool

type 'scope access =
| Inspect
| Carry of 'scope option

val may_retire :
  ('a1 -> 'a1 -> bool) -> 'a1 access -> 'a1 option -> 'a1 option -> bool

type ('scope, 'request) owner_index = 'request -> 'scope option

val first_conflict :
  ('a1 -> 'a1 -> bool) -> ('a1, 'a2) owner_index -> 'a1 -> 'a2 list -> 'a2
  option

val register_once : ('a1 -> bool) -> 'a1 -> 'a1 list -> 'a1 list

val resolve_matching :
  ('a1 -> bool) -> ('a1 -> bool) -> ('a1 -> 'a1) -> 'a1 -> 'a1

type dispatch_decision =
| Dispatch_block
| Dispatch_admit
| Dispatch_phase

val dispatch : awaiting -> bool option -> dispatch_decision

val requeue_on_restart : bool -> bool -> bool -> bool -> bool

module Admission :
 sig
  type phase =
  | Plain
  | Saved
  | Preparing
  | Binding
  | Await_input
  | Gate of bool
  | Retry of bool
  | Restart_input of bool

  val verdict : phase -> bool option

  val open_phase : phase -> bool

  val claimable : awaiting -> phase -> bool

  val release_at_tail : bool -> bool -> bool

  val retain : phase -> bool

  val observe :
    ('a1 -> 'a1 -> bool) -> (bool -> phase) -> 'a1 -> 'a1 -> 'a1 ->
    phase * bool

  type placement =
  | Blocked
  | In_place
  | Join_tail

  val place : awaiting -> phase -> bool -> placement

  val move : placement -> placement -> bool

  type choice =
  | Discard
  | Prior
  | Replacement

  val witness :
    ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 option -> 'a1 option -> choice
 end

module Restart :
 sig
  type cause =
  | Process_ended
  | Store_lost

  type call =
  | Unread
  | Still_open
  | Settled
  | Called_off
  | Effect_unknown

  type start =
  | Input
  | Stored of Admission.phase
  | Nowhere

  type verdict =
  | Left_running
  | Comes_back
  | Fails

  val verdict_of : cause -> call -> start -> verdict
 end

module Approvals :
 sig
  type 'kept reading =
  | Undecided
  | Decided of 'kept
  | Lost of 'kept

  val first_decided : 'a1 reading list -> 'a1 option

  val first_lost : 'a1 reading list -> 'a1 option

  val still_undecided : 'a1 reading list -> bool

  val answer : 'a1 reading list -> 'a1 option
 end

module Place :
 sig
  type 'turn conversation =
  | No_conversation
  | Not_settled
  | Another_conversation
  | Its_conversation of bool * 'turn

  type rule =
  | At_its_own_turn
  | At_the_latest_turn

  type ending =
  | Conversation_gone
  | Conversation_not_settled
  | Conversation_replaced
  | Conversation_moved_on
  | Tools_changed

  type 'turn verdict =
  | Goes_on of 'turn
  | Ends of ending

  val still_there : ('a1 -> 'a1 -> bool) -> rule -> 'a1 -> 'a1 -> bool

  val resume :
    ('a1 -> 'a1 -> bool) -> rule -> 'a1 -> 'a1 conversation -> 'a1 verdict
 end
