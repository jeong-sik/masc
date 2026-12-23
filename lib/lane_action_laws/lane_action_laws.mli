
val existsb : ('a1 -> bool) -> 'a1 list -> bool

val find : ('a1 -> bool) -> 'a1 list -> 'a1 option

type state =
| Queued
| Running
| Confirmed
| Failed_before_effect
| Outcome_unknown

type package_status =
| Package_confirmed
| Package_failed_before_effect
| Package_outcome_unknown

type transfer =
| Not_attempted
| Started
| Completed

val worker_status : transfer -> bool -> package_status

type event =
| Dispatch_recorded
| Dispatch_record_failed
| Package_answered of package_status
| Result_not_kept
| Owner_gone
| Asked_again
| Withdrawn

val state_of_package : package_status -> state

val settled : state -> bool

val next : state -> event -> state option

type admission =
| Take_new
| Return_kept
| Refuse_other_caller
| Refuse_other_input

val admission_of : bool -> bool -> bool -> admission

val may_have_started : state -> bool -> bool

val waits_in_a_queue : state -> bool

type 'worker installation =
| Unread
| Not_declared
| Switched_off
| Without_worker
| With_worker of 'worker

type wait =
| Until_declarations_are_read
| Until_a_worker_attaches
| Until_its_turn

type ending =
| Declaration_missing
| Declaration_off
| Start_not_recorded

type ('receipt, 'worker) due_act =
| Over of 'receipt
| Wait of wait
| Give_to of 'worker
| Give_up of ending

val began : ('a1 -> state) -> ('a1 -> bool) -> 'a1 -> bool

val in_a_queue : ('a1 -> state) -> 'a1 -> bool

val due_act_of :
  ('a1 -> state) -> ('a1 -> bool) -> ('a2 -> 'a1 -> bool) -> 'a1 list -> 'a2
  installation -> ('a1, 'a2) due_act
