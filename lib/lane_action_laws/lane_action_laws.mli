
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

val state_of_package : package_status -> state

val settled : state -> bool

val next : state -> event -> state option

type admission =
| Take_new
| Return_kept
| Refuse_other_caller
| Refuse_other_input

val admission_of : bool -> bool -> bool -> admission
